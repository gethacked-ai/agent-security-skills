# settings.json merge for the pack's enforcement gates (Windows).
#
# Dot-sourced, never executed directly. The merge is a TEXT edit: only the
# hooks section of the user's settings file is rewritten, every other byte of
# it is left alone, and the user's indentation, newline and key order survive.
#
# Ownership of a hook command is EXACT. A command belongs to the pack only when
# it carries the pack's marker comment, "# agent-security-skills:owned", which
# the pack appends to every hook command it installs. Nothing is inferred from
# a file name, a path fragment or a keyword, so a user's own hook that merely
# mentions one of the pack's file names is never touched.
#
# Ownership is decided per command, never per group. Removal takes out the
# pack's command and leaves every other command of the same group alone; the
# merge rewrites the pack's own command in place instead of replacing the
# whole group. A group with no pack command is never touched at all.
#
# A command installed by an older version of the pack, before the marker
# existed, is recognised by a narrow migration rule: it names exactly one
# file, that file is a gate script under this pack's own gates directory, and
# it names nothing else.
#
# The POSIX twin is lib/settings-merge.sh. Both use the same marker and the
# same rules, so a pack installed on one platform is removable on the other.

$script:SettingsMarkerComment = '# agent-security-skills:owned'
$script:SettingsGateScripts = @('stop-gate.sh', 'stop-gate.ps1', 'secret-gate.sh', 'secret-gate.ps1')

# ------------------------------------------------------------------ files ---

function Get-SettingsText {
    # Read a file as text, byte for byte.
    param([string]$Path)
    return [System.Text.Encoding]::UTF8.GetString([System.IO.File]::ReadAllBytes($Path))
}

function Set-SettingsText {
    # Write a file as UTF-8 without a byte order mark.
    param([string]$Path, [string]$Text)
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}

function ConvertTo-SettingsSlash {
    param([string]$Path)
    return $Path.Replace('\', '/')
}

function Resolve-SettingsPath {
    # The absolute form of a path, with the separators the pack prints.
    param([string]$Path)
    if ([string]::IsNullOrEmpty($Path)) { return $Path }
    try { return (ConvertTo-SettingsSlash ([System.IO.Path]::GetFullPath($Path))) } catch { return (ConvertTo-SettingsSlash $Path) }
}

# --------------------------------------------------------- JSON scanning ---
#
# The user's file is edited as text, so the scanner has to find the byte
# ranges of the values it touches.

function Skip-SettingsSpace {
    param([string]$Text, [int]$Index)
    $n = $Text.Length
    while ($Index -lt $n) {
        $c = $Text[$Index]
        if ($c -ne ' ' -and $c -ne "`t" -and $c -ne "`n" -and $c -ne "`r") { break }
        $Index++
    }
    return $Index
}

function Read-SettingsString {
    # The JSON string that starts at Index, and the index just after it.
    param([string]$Text, [int]$Index)
    $sb = New-Object System.Text.StringBuilder
    $i = $Index + 1
    $n = $Text.Length
    while ($i -lt $n) {
        $c = $Text[$i]
        if ($c -eq '"') {
            return [pscustomobject]@{ Value = $sb.ToString(); End = ($i + 1) }
        }
        if ($c -eq '\') {
            if ($i + 1 -ge $n) { break }
            $e = $Text[$i + 1]
            $i += 2
            if ($e -eq 'n') { [void]$sb.Append("`n") }
            elseif ($e -eq 't') { [void]$sb.Append("`t") }
            elseif ($e -eq 'r') { [void]$sb.Append("`r") }
            elseif ($e -eq 'b') { [void]$sb.Append([char]8) }
            elseif ($e -eq 'f') { [void]$sb.Append([char]12) }
            elseif ($e -eq 'u') {
                [void]$sb.Append([char][Convert]::ToInt32($Text.Substring($i, 4), 16))
                $i += 4
            }
            else { [void]$sb.Append($e) }
            continue
        }
        [void]$sb.Append($c)
        $i++
    }
    return [pscustomobject]@{ Value = $sb.ToString(); End = $i }
}

function Skip-SettingsValue {
    # The index just after the value that starts at Index.
    param([string]$Text, [int]$Index)
    $n = $Text.Length
    if ($Index -ge $n) { return $Index }
    $c = $Text[$Index]
    if ($c -eq '"') { return (Read-SettingsString $Text $Index).End }
    if ($c -eq '{' -or $c -eq '[') {
        $depth = 0
        $i = $Index
        while ($i -lt $n) {
            $ch = $Text[$i]
            if ($ch -eq '"') { $i = (Read-SettingsString $Text $i).End; continue }
            if ($ch -eq '{' -or $ch -eq '[') { $depth++ }
            elseif ($ch -eq '}' -or $ch -eq ']') { $depth--; if ($depth -eq 0) { return ($i + 1) } }
            $i++
        }
        return $i
    }
    $i = $Index
    while ($i -lt $n) {
        $ch = $Text[$i]
        if ($ch -eq ' ' -or $ch -eq "`t" -or $ch -eq "`n" -or $ch -eq "`r") { break }
        if ($ch -eq ',' -or $ch -eq '}' -or $ch -eq ']') { break }
        $i++
    }
    return $i
}

function Get-SettingsObject {
    # The properties of the JSON object that starts at ObjStart.
    param([string]$Text, [int]$ObjStart)
    $props = New-Object System.Collections.ArrayList
    $i = Skip-SettingsSpace $Text ($ObjStart + 1)
    $n = $Text.Length
    while ($i -lt $n -and $Text[$i] -ne '}') {
        if ($Text[$i] -eq ',') { $i = Skip-SettingsSpace $Text ($i + 1); continue }
        $keyStart = $i
        $key = Read-SettingsString $Text $i
        $i = Skip-SettingsSpace $Text $key.End
        $i++
        $i = Skip-SettingsSpace $Text $i
        $valStart = $i
        $valEnd = Skip-SettingsValue $Text $valStart
        [void]$props.Add([pscustomobject]@{
                Key = $key.Value; KeyStart = $keyStart; KeyEnd = $key.End
                ValStart = $valStart; ValEnd = $valEnd
            })
        $i = Skip-SettingsSpace $Text $valEnd
    }
    return [pscustomobject]@{ Props = $props; Close = $i; Start = $ObjStart }
}

function Get-SettingsArray {
    # The items of the JSON array that starts at ArrStart.
    param([string]$Text, [int]$ArrStart)
    $items = New-Object System.Collections.ArrayList
    $i = Skip-SettingsSpace $Text ($ArrStart + 1)
    $n = $Text.Length
    while ($i -lt $n -and $Text[$i] -ne ']') {
        if ($Text[$i] -eq ',') { $i = Skip-SettingsSpace $Text ($i + 1); continue }
        $start = $i
        $end = Skip-SettingsValue $Text $start
        [void]$items.Add([pscustomobject]@{ Start = $start; End = $end; KeyStart = $start; ValEnd = $end })
        $i = Skip-SettingsSpace $Text $end
    }
    return [pscustomobject]@{ Items = $items; Close = $i; Start = $ArrStart }
}

function Find-SettingsProperty {
    param($Props, [string]$Name)
    foreach ($p in $Props) { if ($p.Key -eq $Name) { return $p } }
    return $null
}

function Get-SettingsPropertyIndex {
    # The position of a property in an object.
    param($Props, $Property)
    for ($i = 0; $i -lt $Props.Count; $i++) { if ($Props[$i] -eq $Property) { return $i } }
    return -1
}

function Get-SettingsIndent {
    # The whitespace in front of the line that holds Index.
    param([string]$Text, [int]$Index)
    $start = 0
    if ($Index -gt 0) {
        $p = $Text.LastIndexOf("`n", $Index - 1)
        if ($p -ge 0) { $start = $p + 1 }
    }
    $i = $start
    while ($i -lt $Text.Length -and ($Text[$i] -eq ' ' -or $Text[$i] -eq "`t")) { $i++ }
    if ($i -ne $Index) { return '' }
    return $Text.Substring($start, $i - $start)
}

function Get-SettingsSpaceStart {
    # The start of the whitespace run that ends at Index.
    param([string]$Text, [int]$Index)
    $i = $Index
    while ($i -gt 0) {
        $c = $Text[$i - 1]
        if ($c -ne ' ' -and $c -ne "`t" -and $c -ne "`n" -and $c -ne "`r") { break }
        $i--
    }
    return $i
}

# ------------------------------------------------------------- ownership ---

function Test-SettingsMarked {
    # True when the command carries the pack's marker comment.
    param($Command)
    if ($Command -isnot [string]) { return $false }
    return $Command.Contains($script:SettingsMarkerComment)
}

function Get-SettingsFileRefs {
    # The file paths a command mentions.
    param([string]$Command)
    $refs = New-Object System.Collections.ArrayList
    foreach ($tok in ($Command -split '[\s"''`]+')) {
        if (-not $tok) { continue }
        $tok = ($tok -replace '[),;]+$', '')
        if (-not $tok) { continue }
        if ($tok.Contains('/') -or $tok.Contains('\') -or ($tok -match '\.[A-Za-z0-9]{1,8}$')) {
            [void]$refs.Add($tok)
        }
    }
    return ,$refs.ToArray()
}

function ConvertTo-SettingsNormPath {
    param([string]$Path)
    $s = $Path.Replace('\', '/')
    $prefix = ''
    if ($s -match '^([A-Za-z]:)/') {
        $prefix = $Matches[1].ToUpperInvariant()
        $s = $s.Substring($Matches[1].Length)
    }
    $absolute = $s.StartsWith('/')
    $parts = New-Object System.Collections.ArrayList
    foreach ($part in ($s -split '/')) {
        if ($part -eq '' -or $part -eq '.') { continue }
        if ($part -eq '..') { if ($parts.Count -gt 0) { $parts.RemoveAt($parts.Count - 1) }; continue }
        [void]$parts.Add($part)
    }
    $body = ($parts -join '/')
    if ($absolute) { return $prefix + '/' + $body }
    return $prefix + $body
}

function Test-SettingsLegacyPack {
    # True for a command an older pack version installed: it names exactly one
    # file, that file is a gate script under the pack's own gates directory,
    # and it names nothing else.
    param([string]$Command, [string]$GatesDirectory)
    if (-not $Command) { return $false }
    if (Test-SettingsMarked $Command) { return $false }
    $refs = Get-SettingsFileRefs $Command
    if ($refs.Count -ne 1) { return $false }
    $ref = $refs[0]
    if (-not $ref.Contains('/') -and -not $ref.Contains('\')) { return $false }
    $norm = ConvertTo-SettingsNormPath $ref
    $dir = ConvertTo-SettingsNormPath $GatesDirectory
    if (-not $dir) { return $false }
    if (-not $norm.StartsWith($dir + '/', [System.StringComparison]::Ordinal)) { return $false }
    $base = $norm.Split([char]'/')[-1]
    return $script:SettingsGateScripts -contains $base
}

# -------------------------------------------------------------- editing ---

function Add-SettingsEdit {
    param($State, [int]$Start, [int]$End, [string]$Text)
    $State.Order++
    [void]$State.Edits.Add([pscustomobject]@{ Start = $Start; End = $End; Text = $Text; Order = $State.Order })
}

function Merge-SettingsText {
    # Apply the edits to the text.
    param([string]$Text, $Edits)
    $sb = New-Object System.Text.StringBuilder
    $pos = 0
    foreach ($e in ($Edits | Sort-Object -Property @{Expression = { $_.Start }}, @{Expression = { $_.Order }})) {
        if ($e.Start -lt $pos) { continue }
        [void]$sb.Append($Text.Substring($pos, $e.Start - $pos))
        [void]$sb.Append($e.Text)
        $pos = $e.End
    }
    [void]$sb.Append($Text.Substring($pos))
    return $sb.ToString()
}

function Get-SettingsRemovalRanges {
    # The text ranges that drop the given items of an array, or the given
    # properties of an object, so that two dropped neighbours never overlap.
    # Both carry the same field names: KeyStart is where the item begins and
    # ValEnd is where it ends.
    param($Items, $Drop)
    $ranges = New-Object System.Collections.ArrayList
    $i = 0
    while ($i -lt $Items.Count) {
        if (-not $Drop.Contains($i)) { $i++; continue }
        $j = $i
        while ($j + 1 -lt $Items.Count -and $Drop.Contains($j + 1)) { $j++ }
        if ($j + 1 -lt $Items.Count) {
            [void]$ranges.Add([pscustomobject]@{ Start = $Items[$i].KeyStart; End = $Items[$j + 1].KeyStart })
        }
        elseif ($i -gt 0) {
            [void]$ranges.Add([pscustomobject]@{ Start = $Items[$i - 1].ValEnd; End = $Items[$j].ValEnd })
        }
        else {
            [void]$ranges.Add([pscustomobject]@{ Start = $Items[$i].KeyStart; End = $Items[$j].ValEnd })
        }
        $i = $j + 1
    }
    return ,$ranges.ToArray()
}

function Get-SettingsPropertyRange {
    # The text range that drops one property of an object.
    param($Obj, [int]$Index)
    $props = $Obj.Props
    if ($Index -lt $props.Count - 1) {
        return [pscustomobject]@{ Start = $props[$Index].KeyStart; End = $props[$Index + 1].KeyStart }
    }
    if ($Index -gt 0) {
        return [pscustomobject]@{ Start = $props[$Index - 1].ValEnd; End = $props[$Index].ValEnd }
    }
    return [pscustomobject]@{ Start = $Obj.Start + 1; End = $Obj.Close }
}

# -------------------------------------------------------------- writing ---

function ConvertTo-SettingsJsonString {
    # A JSON string, escaped the way JSON.stringify escapes it.
    param([string]$Value)
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    $i = 0
    $n = $Value.Length
    while ($i -lt $n) {
        $c = $Value[$i]
        if ($c -eq '"') { [void]$sb.Append('\"') }
        elseif ($c -eq '\') { [void]$sb.Append('\\') }
        elseif ($c -eq "`b") { [void]$sb.Append('\b') }
        elseif ($c -eq "`f") { [void]$sb.Append('\f') }
        elseif ($c -eq "`n") { [void]$sb.Append('\n') }
        elseif ($c -eq "`r") { [void]$sb.Append('\r') }
        elseif ($c -eq "`t") { [void]$sb.Append('\t') }
        else {
            $code = [int][char]$c
            if ($code -lt 32) { [void]$sb.Append('\u' + ('{0:x4}' -f $code)) }
            elseif ([char]::IsHighSurrogate($c) -and $i + 1 -lt $n -and [char]::IsLowSurrogate($Value[$i + 1])) {
                [void]$sb.Append($c); [void]$sb.Append($Value[$i + 1]); $i++
            }
            else { [void]$sb.Append($c) }
        }
        $i++
    }
    [void]$sb.Append('"')
    return $sb.ToString()
}

function ConvertTo-SettingsJsonNumber {
    param($Value)
    if ($Value -is [double] -or $Value -is [decimal] -or $Value -is [single]) {
        $d = [double]$Value
        if (-not [double]::IsInfinity($d) -and -not [double]::IsNaN($d) -and
            $d -eq [Math]::Floor($d) -and [Math]::Abs($d) -lt 1e15) {
            return ([long]$d).ToString([cultureinfo]::InvariantCulture)
        }
        return $d.ToString('R', [cultureinfo]::InvariantCulture)
    }
    return [System.Convert]::ToString($Value, [cultureinfo]::InvariantCulture)
}

function Write-SettingsJson {
    # Serialise a value the way JSON.stringify(value, null, unit) does.
    param([System.Text.StringBuilder]$Out, $Value, [string]$Unit, [int]$Depth)
    if ($null -eq $Value) { [void]$Out.Append('null'); return }
    if ($Value -is [string]) { [void]$Out.Append((ConvertTo-SettingsJsonString $Value)); return }
    if ($Value -is [bool]) { if ($Value) { [void]$Out.Append('true') } else { [void]$Out.Append('false') }; return }
    if ($Value -is [int] -or $Value -is [long] -or $Value -is [double] -or
        $Value -is [decimal] -or $Value -is [int16]) {
        [void]$Out.Append((ConvertTo-SettingsJsonNumber $Value)); return
    }

    $props = $null
    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        $props = @($Value.PSObject.Properties)
    }
    elseif ($Value -is [System.Collections.IDictionary]) {
        $list = New-Object System.Collections.ArrayList
        foreach ($k in $Value.Keys) { [void]$list.Add([pscustomobject]@{ Name = [string]$k; Value = $Value[$k] }) }
        $props = @($list.ToArray())
    }
    if ($null -ne $props) {
        if ($props.Count -eq 0) { [void]$Out.Append('{}'); return }
        $sep = ''
        if ($Unit -ne '') { $sep = "`n" + ($Unit * ($Depth + 1)) }
        [void]$Out.Append('{')
        for ($i = 0; $i -lt $props.Count; $i++) {
            if ($i -gt 0) { [void]$Out.Append(',') }
            [void]$Out.Append($sep)
            [void]$Out.Append((ConvertTo-SettingsJsonString $props[$i].Name))
            [void]$Out.Append(':')
            if ($Unit -ne '') { [void]$Out.Append(' ') }
            Write-SettingsJson $Out $props[$i].Value $Unit ($Depth + 1)
        }
        if ($Unit -ne '') { [void]$Out.Append("`n" + ($Unit * $Depth)) }
        [void]$Out.Append('}')
        return
    }

    if ($Value -is [System.Collections.IEnumerable]) {
        $items = @($Value)
        if ($items.Count -eq 0) { [void]$Out.Append('[]'); return }
        $sep = ''
        if ($Unit -ne '') { $sep = "`n" + ($Unit * ($Depth + 1)) }
        [void]$Out.Append('[')
        for ($i = 0; $i -lt $items.Count; $i++) {
            if ($i -gt 0) { [void]$Out.Append(',') }
            [void]$Out.Append($sep)
            Write-SettingsJson $Out $items[$i] $Unit ($Depth + 1)
        }
        if ($Unit -ne '') { [void]$Out.Append("`n" + ($Unit * $Depth)) }
        [void]$Out.Append(']')
        return
    }

    [void]$Out.Append('null')
}

function ConvertTo-SettingsJson {
    # The pack's own JSON, in the user's indentation style. Indent is the
    # indentation of the line the value sits on.
    param($Value, [string]$Unit, [string]$Indent, [string]$Newline)
    $raw = New-Object System.Text.StringBuilder
    Write-SettingsJson $raw $Value $Unit 0
    $lines = $raw.ToString().Split([char]10)
    $sb = New-Object System.Text.StringBuilder
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($i -gt 0) { [void]$sb.Append($Newline); [void]$sb.Append($Indent) }
        [void]$sb.Append($lines[$i])
    }
    return $sb.ToString()
}

function Get-SettingsStyle {
    # The user's newline and indentation, read off the file itself.
    param([string]$Text, [bool]$RootEmpty)
    $nl = "`n"
    if ($Text.Contains("`r`n")) { $nl = "`r`n" }
    $unit = $null
    $lines = $Text.Split([char]10)
    for ($i = 1; $i -lt $lines.Count; $i++) {
        $m = [regex]::Match($lines[$i], '^[ \t]+')
        if (-not $m.Success) { continue }
        $run = $m.Value
        if ($null -eq $unit -or $run.Length -lt $unit.Length) { $unit = $run }
    }
    if ($null -eq $unit) { $unit = '  '; if (-not $RootEmpty) { $unit = '' } }
    return [pscustomobject]@{ Newline = $nl; Unit = $unit }
}

# --------------------------------------------------------- substitution ---

function ConvertTo-SettingsSubstituted {
    # Replace the pack's placeholders and resolve the relative script names.
    param([string]$Value, [string]$GatesFull, [string]$PackFull, [string]$GatesDirectory, [string]$PackRoot)
    if ($null -eq $Value) { return $Value }
    $s = $Value.Replace('{{GATES_DIR}}', $GatesFull).Replace('{{PACK_ROOT}}', $PackFull)
    $rx = [regex]'(^|[\s"''=])((?:[A-Za-z0-9._-]+/)*[A-Za-z0-9._-]+\.(?:sh|ps1|py|js|mjs|cmd|bat))'
    $sb = New-Object System.Text.StringBuilder
    $pos = 0
    foreach ($m in $rx.Matches($s)) {
        [void]$sb.Append($s.Substring($pos, $m.Index - $pos))
        $pre = $m.Groups[1].Value
        $rel = $m.Groups[2].Value
        $replacement = $m.Value
        foreach ($base in @($GatesDirectory, $PackRoot)) {
            if ([string]::IsNullOrEmpty($base)) { continue }
            $cand = Resolve-SettingsPath (Join-Path $base $rel)
            if (Test-Path -LiteralPath $cand -PathType Leaf) {
                $replacement = $pre + (ConvertTo-SettingsSlash $cand)
                break
            }
        }
        [void]$sb.Append($replacement)
        $pos = $m.Index + $m.Length
    }
    [void]$sb.Append($s.Substring($pos))
    return $sb.ToString()
}

function ConvertTo-SettingsDeep {
    # Substitute every string of a parsed value, keeping the key order.
    param($Value, [string]$GatesFull, [string]$PackFull, [string]$GatesDirectory, [string]$PackRoot)
    if ($null -eq $Value) { return $null }
    if ($Value -is [string]) {
        return ConvertTo-SettingsSubstituted $Value $GatesFull $PackFull $GatesDirectory $PackRoot
    }
    if ($Value -is [System.Collections.IDictionary]) {
        $out = New-Object psobject
        foreach ($k in $Value.Keys) {
            $out | Add-Member -NotePropertyName ([string]$k) -NotePropertyValue (ConvertTo-SettingsDeep $Value[$k] $GatesFull $PackFull $GatesDirectory $PackRoot) -Force
        }
        return $out
    }
    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        $out = New-Object psobject
        foreach ($p in $Value.PSObject.Properties) {
            $out | Add-Member -NotePropertyName $p.Name -NotePropertyValue (ConvertTo-SettingsDeep $p.Value $GatesFull $PackFull $GatesDirectory $PackRoot) -Force
        }
        return $out
    }
    if ($Value -is [System.Collections.IEnumerable]) {
        $list = New-Object System.Collections.ArrayList
        foreach ($item in $Value) { [void]$list.Add((ConvertTo-SettingsDeep $item $GatesFull $PackFull $GatesDirectory $PackRoot)) }
        return ,$list.ToArray()
    }
    return $Value
}

# ------------------------------------------------------------- the merge ---

function Merge-Settings {
    # Merge the pack's gate hooks into a settings file, or take them out.
    # Returns Changed, Added, Replaced, Removed, LegacyRemoved and Error.
    param([string]$SettingsPath, [string]$GatesJsonPath, [string]$GatesDirectory, [string]$PackRoot, [string]$Mode)

    $result = [ordered]@{ Changed = $false; Added = 0; Replaced = 0; Removed = 0; LegacyRemoved = 0; Error = '' }

    $before = ''
    if (Test-Path -LiteralPath $SettingsPath -PathType Leaf) {
        try { $before = Get-SettingsText $SettingsPath }
        catch { $result.Error = "cannot read the settings file: $($_.Exception.Message)"; return $result }
    }
    $text = $before
    $fresh = [string]::IsNullOrWhiteSpace($text)

    $settings = $null
    if ($fresh) {
        $settings = New-Object psobject
    }
    else {
        try { $settings = ConvertFrom-Json -InputObject $text }
        catch { $result.Error = "cannot parse the settings file as JSON: $($_.Exception.Message)"; return $result }
        if (-not ($settings -is [System.Management.Automation.PSCustomObject])) {
            $result.Error = 'the settings file is not a JSON object'
            return $result
        }
    }

    $rootStart = 0
    if (-not $fresh) {
        $rootStart = Skip-SettingsSpace $text 0
        if ($text[$rootStart] -ne '{') {
            $result.Error = 'the settings file is not a JSON object'
            return $result
        }
    }
    $root = $null
    if ($fresh) { $root = [pscustomobject]@{ Props = (New-Object System.Collections.ArrayList); Close = 0; Start = 0 } }
    else { $root = Get-SettingsObject $text $rootStart }

    $style = Get-SettingsStyle $text ($root.Props.Count -eq 0)
    $unit = $style.Unit
    $nl = $style.Newline
    $rootIndent = ''
    if (-not $fresh) { $rootIndent = Get-SettingsIndent $text $root.Start }

    $hooksProp = Find-SettingsProperty $root.Props 'hooks'
    $hooks = $null
    if ($null -ne $hooksProp) { $hooks = Get-SettingsObject $text $hooksProp.ValStart }

    $state = @{ Edits = (New-Object System.Collections.ArrayList); Order = 0 }
    $document = $null

    # ---- the pack's own gate definition
    $incoming = New-Object System.Collections.ArrayList
    $gateRaw = $null
    $gatesFull = ''
    $packFull = ''
    if ($Mode -ne 'remove') {
        $gateText = ''
        try { $gateText = Get-SettingsText $GatesJsonPath }
        catch { $result.Error = "cannot parse the gate definition as JSON: $($_.Exception.Message)"; return $result }
        try { $gateRaw = ConvertFrom-Json -InputObject $gateText }
        catch { $result.Error = "cannot parse the gate definition as JSON: $($_.Exception.Message)"; return $result }
        if (-not ($gateRaw -is [System.Management.Automation.PSCustomObject])) {
            $result.Error = 'the gate definition is not a JSON object'
            return $result
        }
        $gatesFull = Resolve-SettingsPath $GatesDirectory
        $packFull = Resolve-SettingsPath $PackRoot
        $gateHooks = $null
        $hookProp = $gateRaw.PSObject.Properties['hooks']
        if ($null -ne $hookProp -and $hookProp.Value -is [System.Management.Automation.PSCustomObject]) { $gateHooks = $hookProp.Value }
        if ($null -ne $gateHooks) {
            foreach ($event in $gateHooks.PSObject.Properties) {
                $groups = New-Object System.Collections.ArrayList
                foreach ($raw in @($event.Value)) {
                    if ($null -eq $raw) { continue }
                    $group = ConvertTo-SettingsDeep $raw $gatesFull $packFull $GatesDirectory $PackRoot
                    if (-not ($group -is [System.Management.Automation.PSCustomObject])) { continue }
                    $commands = New-Object System.Collections.ArrayList
                    $groupHooks = $group.PSObject.Properties['hooks']
                    $rawCommands = @()
                    if ($null -ne $groupHooks -and $groupHooks.Value -is [System.Collections.IEnumerable] -and
                        $groupHooks.Value -isnot [string]) { $rawCommands = @($groupHooks.Value) }
                    foreach ($c in $rawCommands) {
                        if ($null -eq $c) { continue }
                        $cmd = New-Object psobject
                        foreach ($p in $c.PSObject.Properties) {
                            $v = $p.Value
                            if ($v -is [string]) { $v = ConvertTo-SettingsSubstituted $v $gatesFull $packFull $GatesDirectory $PackRoot }
                            $cmd | Add-Member -NotePropertyName $p.Name -NotePropertyValue $v -Force
                        }
                        $commandProp = $cmd.PSObject.Properties['command']
                        if ($null -ne $commandProp -and $commandProp.Value -is [string]) {
                            $cmd.command = $commandProp.Value + ' ' + $script:SettingsMarkerComment
                        }
                        [void]$commands.Add($cmd)
                    }
                    $group | Add-Member -NotePropertyName 'hooks' -NotePropertyValue $commands.ToArray() -Force
                    [void]$groups.Add($group)
                }
                [void]$incoming.Add([pscustomobject]@{ Event = $event.Name; Groups = $groups })
            }
        }
    }

    # ---- helpers over the user's file

    function Get-SettingsGroupInfo {
        # The command objects of one hook group.
        param([int]$GroupStart)
        $obj = Get-SettingsObject $text $GroupStart
        $gh = Find-SettingsProperty $obj.Props 'hooks'
        $arr = $null
        if ($null -ne $gh) { $arr = Get-SettingsArray $text $gh.ValStart }
        else { $arr = [pscustomobject]@{ Items = (New-Object System.Collections.ArrayList); Close = $GroupStart; Start = $GroupStart } }
        $cmds = New-Object System.Collections.ArrayList
        foreach ($item in $arr.Items) {
            $props = (Get-SettingsObject $text $item.Start).Props
            $cp = Find-SettingsProperty $props 'command'
            $value = ''
            if ($null -ne $cp) { $value = (Read-SettingsString $text $cp.ValStart).Value }
            [void]$cmds.Add([pscustomobject]@{ Start = $item.Start; End = $item.End; Command = $value })
        }
        return [pscustomobject]@{ Start = $GroupStart; Arr = $arr; Cmds = $cmds }
    }

    function Test-SettingsMultiline {
        param($Obj)
        return $text.Substring($Obj.Start, $Obj.Close - $Obj.Start).Contains("`n")
    }

    function Get-SettingsItemIndent {
        param($Arr, [string]$Fallback)
        if ($Arr.Items.Count -gt 0) {
            $ind = Get-SettingsIndent $text $Arr.Items[$Arr.Items.Count - 1].Start
            if ($ind) { return $ind }
        }
        return $Fallback
    }

    function Get-SettingsSeparator {
        param($Arr, [string]$Indent)
        if (-not (Test-SettingsMultiline $Arr)) { return ' ' }
        return $nl + $Indent
    }

    function Get-SettingsPropertyIndent {
        param($Obj)
        $objIndent = Get-SettingsIndent $text $Obj.Start
        if ($Obj.Props.Count -gt 0) {
            return Get-SettingsIndent $text $Obj.Props[$Obj.Props.Count - 1].KeyStart
        }
        return $objIndent + $unit
    }

    function Add-SettingsProperty {
        # Add one property to an object, in the file's own style.
        param($Obj, [string]$Name, [string]$ValueText)
        $objIndent = Get-SettingsIndent $text $Obj.Start
        $propIndent = Get-SettingsPropertyIndent $Obj
        $body = (ConvertTo-SettingsJsonString $Name) + ': ' + $ValueText
        if ($Obj.Props.Count -gt 0) {
            $sep = ' '
            if (Test-SettingsMultiline $Obj) { $sep = $nl + $propIndent }
            $at = Get-SettingsSpaceStart $text $Obj.Close
            Add-SettingsEdit $state $at $at (',' + $sep + $body)
        }
        else {
            if (Test-SettingsMultiline $Obj) {
                Add-SettingsEdit $state ($Obj.Start + 1) $Obj.Close ($nl + $propIndent + $body + $nl + $objIndent)
            }
            else {
                Add-SettingsEdit $state ($Obj.Start + 1) $Obj.Close $body
            }
        }
    }

    if ($Mode -eq 'remove') {
        if ($null -ne $hooks) {
            $dropEvents = [System.Collections.Generic.HashSet[int]]::new()
            $innerEdits = New-Object System.Collections.ArrayList
            for ($e = 0; $e -lt $hooks.Props.Count; $e++) {
                $event = $hooks.Props[$e]
                $arr = Get-SettingsArray $text $event.ValStart
                $dropGroups = [System.Collections.Generic.HashSet[int]]::new()
                $cmdEdits = New-Object System.Collections.ArrayList
                for ($g = 0; $g -lt $arr.Items.Count; $g++) {
                    $info = Get-SettingsGroupInfo $arr.Items[$g].Start
                    $drop = [System.Collections.Generic.HashSet[int]]::new()
                    for ($c = 0; $c -lt $info.Cmds.Count; $c++) {
                        $command = $info.Cmds[$c].Command
                        if (Test-SettingsMarked $command) {
                            [void]$drop.Add($c); $result.Removed++
                        }
                        elseif (Test-SettingsLegacyPack $command $GatesDirectory) {
                            [void]$drop.Add($c); $result.Removed++; $result.LegacyRemoved++
                        }
                    }
                    if ($drop.Count -eq 0) { continue }
                    if ($info.Cmds.Count -gt 0 -and $drop.Count -eq $info.Cmds.Count) {
                        # Every command in this group is the pack's: the group goes with them.
                        [void]$dropGroups.Add($g)
                    }
                    else {
                        foreach ($r in (Get-SettingsRemovalRanges $info.Arr.Items $drop)) { [void]$cmdEdits.Add($r) }
                    }
                }
                if ($arr.Items.Count -gt 0 -and $dropGroups.Count -eq $arr.Items.Count) {
                    [void]$dropEvents.Add($e)
                    continue
                }
                foreach ($r in $cmdEdits) { [void]$innerEdits.Add($r) }
                foreach ($r in (Get-SettingsRemovalRanges $arr.Items $dropGroups)) { [void]$innerEdits.Add($r) }
            }
            if ($dropEvents.Count -gt 0 -and $dropEvents.Count -eq $hooks.Props.Count) {
                # The whole hooks section is the pack's: it goes in one piece.
                $r = Get-SettingsPropertyRange $root (Get-SettingsPropertyIndex $root.Props $hooksProp)
                Add-SettingsEdit $state $r.Start $r.End ''
            }
            else {
                foreach ($r in $innerEdits) { Add-SettingsEdit $state $r.Start $r.End '' }
                foreach ($r in (Get-SettingsRemovalRanges $hooks.Props $dropEvents)) { Add-SettingsEdit $state $r.Start $r.End '' }
            }
        }
    }
    else {
        $newEvents = New-Object System.Collections.ArrayList
        foreach ($spec in $incoming) {
            $eventProp = $null
            if ($null -ne $hooks) { $eventProp = Find-SettingsProperty $hooks.Props $spec.Event }
            if ($null -eq $eventProp) {
                [void]$newEvents.Add([pscustomobject]@{ Name = $spec.Event; Groups = $spec.Groups })
                $result.Added += $spec.Groups.Count
                continue
            }
            $arr = Get-SettingsArray $text $eventProp.ValStart
            $placed = 0
            for ($g = 0; $g -lt $arr.Items.Count; $g++) {
                $info = Get-SettingsGroupInfo $arr.Items[$g].Start
                $own = New-Object System.Collections.ArrayList
                for ($c = 0; $c -lt $info.Cmds.Count; $c++) {
                    $command = $info.Cmds[$c].Command
                    if (Test-SettingsMarked $command) {
                        [void]$own.Add([pscustomobject]@{ Index = $c; Legacy = $false })
                    }
                    elseif (Test-SettingsLegacyPack $command $GatesDirectory) {
                        [void]$own.Add([pscustomobject]@{ Index = $c; Legacy = $true })
                    }
                }
                if ($own.Count -eq 0) { continue }
                $group = $null
                if ($placed -lt $spec.Groups.Count) { $group = $spec.Groups[$placed] }
                if ($null -eq $group) {
                    $drop = [System.Collections.Generic.HashSet[int]]::new()
                    foreach ($o in $own) {
                        [void]$drop.Add($o.Index); $result.Removed++
                        if ($o.Legacy) { $result.LegacyRemoved++ }
                    }
                    foreach ($r in (Get-SettingsRemovalRanges $info.Arr.Items $drop)) { Add-SettingsEdit $state $r.Start $r.End '' }
                    continue
                }
                $indent = Get-SettingsItemIndent $info.Arr ((Get-SettingsIndent $text $info.Start) + $unit)
                $sep = Get-SettingsSeparator $info.Arr $indent
                $texts = @()
                foreach ($c in $group.PSObject.Properties['hooks'].Value) {
                    $texts += (ConvertTo-SettingsJson $c $unit $indent $nl)
                }
                $first = $own[0].Index
                Add-SettingsEdit $state $info.Cmds[$first].Start $info.Cmds[$first].End ($texts -join (',' + $sep))
                $result.Replaced++
                if ($own[0].Legacy) { $result.LegacyRemoved++ }
                $drop = [System.Collections.Generic.HashSet[int]]::new()
                for ($k = 1; $k -lt $own.Count; $k++) {
                    [void]$drop.Add($own[$k].Index); $result.Removed++
                    if ($own[$k].Legacy) { $result.LegacyRemoved++ }
                }
                if ($drop.Count -gt 0) {
                    foreach ($r in (Get-SettingsRemovalRanges $info.Arr.Items $drop)) { Add-SettingsEdit $state $r.Start $r.End '' }
                }
                $placed++
            }
            # Groups the pack defines that no group in the file carries yet.
            if ($placed -lt $spec.Groups.Count) {
                $indent = Get-SettingsItemIndent $arr ((Get-SettingsIndent $text $eventProp.ValStart) + $unit)
                $sep = Get-SettingsSeparator $arr $indent
                $texts = @()
                for ($k = $placed; $k -lt $spec.Groups.Count; $k++) {
                    $texts += (ConvertTo-SettingsJson $spec.Groups[$k] $unit $indent $nl)
                }
                $at = Get-SettingsSpaceStart $text $arr.Close
                $lead = ''
                if ($arr.Items.Count -gt 0) { $lead = ',' }
                Add-SettingsEdit $state $at $at ($lead + $sep + ($texts -join (',' + $sep)))
                $result.Added += ($spec.Groups.Count - $placed)
            }
        }
        # The hooks section itself, when it is not there yet.
        $extra = @()
        foreach ($p in $gateRaw.PSObject.Properties) { if ($p.Name -ne 'hooks') { $extra += $p } }
        if ($fresh) {
            $built = New-Object psobject
            if ($newEvents.Count -gt 0) {
                $hooksValue = New-Object psobject
                foreach ($p in $newEvents) {
                    $hooksValue | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Groups.ToArray() -Force
                }
                $built | Add-Member -NotePropertyName 'hooks' -NotePropertyValue $hooksValue -Force
            }
            foreach ($key in $extra) { $built | Add-Member -NotePropertyName $key.Name -NotePropertyValue $key.Value -Force }
            if ($built.PSObject.Properties.Count -gt 0) {
                $document = (ConvertTo-SettingsJson $built $unit $rootIndent $nl) + $nl
            }
        }
        else {
            if ($newEvents.Count -gt 0) {
                if ($null -eq $hooks) {
                    $built = New-Object psobject
                    foreach ($p in $newEvents) {
                        $built | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Groups.ToArray() -Force
                    }
                    Add-SettingsProperty $root 'hooks' (ConvertTo-SettingsJson $built $unit (Get-SettingsPropertyIndent $root) $nl)
                }
                else {
                    $propIndent = Get-SettingsPropertyIndent $hooks
                    foreach ($p in $newEvents) {
                        Add-SettingsProperty $hooks $p.Name (ConvertTo-SettingsJson $p.Groups $unit $propIndent $nl)
                    }
                }
            }
            # Any other top-level key the gate definition carries.
            foreach ($key in $extra) {
                if ($null -ne (Find-SettingsProperty $root.Props $key.Name)) { continue }
                Add-SettingsProperty $root $key.Name (ConvertTo-SettingsJson $key.Value $unit (Get-SettingsPropertyIndent $root) $nl)
            }
        }
    }

    # ---- write it out
    $after = $document
    if ($null -eq $after) { $after = Merge-SettingsText $text $state.Edits }
    $touched = $false
    if ($Mode -eq 'remove') { $touched = $result.Removed -gt 0 }
    else { $touched = ($result.Added + $result.Replaced + $result.Removed) -gt 0 }
    if ($touched -and $after -cne $before) {
        try { Set-SettingsText $SettingsPath $after }
        catch { $result.Error = "cannot write the settings file: $($_.Exception.Message)"; return $result }
        $result.Changed = $true
    }
    return $result
}

# Register-Gates - add the pack's gate hooks to the agent's settings file.
# Returns a result object with Status, Backup and Error. The caller owns the
# receipt line and the failure bookkeeping.
function Register-Gates {
    param(
        [bool]$Enabled,
        [string]$Target,
        [string]$GatesJson,
        [string]$GatesDirectory,
        [string]$SettingsFile,
        [string]$Root,
        [string]$Timestamp
    )
    # The result carries its own receipt lines: writing them here would put
    # them on the output stream and corrupt the return value.
    $result = [pscustomobject]@{ Status = 'not requested'; Backup = ''; Error = ''; Messages = @() }
    if (-not $Enabled) { return $result }

    if ($Target -ne 'claude') {
        $result.Status = 'skipped - gates are currently implemented for Claude Code only'
        Write-Warn 'Gates are currently implemented for Claude Code only; the skills and routing block were installed anyway.'
        return $result
    }
    if (-not (Test-Path -LiteralPath $GatesJson -PathType Leaf)) {
        $result.Status = "NOT INSTALLED - no gate definition found at $GatesJson"
        $result.Error = "no gate definition found at $GatesJson"
        Write-Warn "No gate definition found at $GatesJson; the gates are NOT installed."
        Write-Warn 'The skills and routing block were installed anyway.'
        return $result
    }

    $originalBytes = $null
    $created = $false
    $hadSettings = Test-Path -LiteralPath $SettingsFile -PathType Leaf
    if ($hadSettings) {
        # The backup must hold the user's original bytes, not the merged result.
        $originalBytes = [System.IO.File]::ReadAllBytes($SettingsFile)
    }
    else {
        # The merge reads the settings file as JSON, so a user who has none yet
        # gets an empty one to merge into. If the merge does not run, it goes
        # away again: the pack must not leave a file behind it did not fill.
        $created = $true
        $dir = Split-Path -Parent $SettingsFile
        if ($dir -and -not (Test-Path -LiteralPath $dir -PathType Container)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        Set-SettingsText $SettingsFile ("{}`n")
    }
    $merge = Merge-Settings -SettingsPath $SettingsFile -GatesJsonPath $GatesJson `
        -GatesDirectory $GatesDirectory -PackRoot $Root -Mode 'merge'
    if ($merge.Error) {
        if ($created) { Remove-Item -LiteralPath $SettingsFile -Force -ErrorAction SilentlyContinue }
        $result.Status = "NOT INSTALLED - $($merge.Error)"
        $result.Error = $merge.Error
        Write-Warn "Could not register the gates: $($merge.Error)"
        Write-Warn "The gates are NOT installed and $SettingsFile was not changed."
        return $result
    }
    $legacyNote = ''
    if ($merge.LegacyRemoved -gt 0) { $legacyNote = ", $($merge.LegacyRemoved) legacy entries migrated" }
    if ($merge.Changed) {
        $bak = "$SettingsFile.bak-$Timestamp"
        if ($hadSettings) {
            # The backup holds the user's original bytes, not the merged result.
            [System.IO.File]::WriteAllBytes($bak, $originalBytes)
            $result.Backup = $bak
            $result.Messages = @($result.Messages) + "backup      : $bak"
        }
        $result.Messages = @($result.Messages) + "gates       : registered in $SettingsFile (added $($merge.Added), replaced $($merge.Replaced), removed $($merge.Removed)$legacyNote)"
        $result.Status = "installed (added $($merge.Added), replaced $($merge.Replaced), removed $($merge.Removed)$legacyNote)"
        return $result
    }
    $result.Messages = @($result.Messages) + "gates       : already registered in $SettingsFile - unchanged"
    $result.Status = 'already registered - unchanged'
    return $result
}
