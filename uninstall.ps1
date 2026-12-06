# Agent Security Skills - uninstaller (Windows / PowerShell 5.1+).
#
# Only what the installation receipt can prove is removed.  A skill directory
# goes only when every file the receipt records for it still hashes to what
# the pack wrote and the directory holds nothing the receipt does not know
# about.  The routing block is cut only when the bytes between the markers
# still hash to what the receipt records.  A hook command goes only when its
# text is the pack's own command - by the pack's ownership marker or by an
# exact match with a command the pack shipped - never by a keyword, never by
# a file name and never a whole group at a time.  A file the user changed is
# kept and reported, never deleted.
#
# The receipt is the proof and the audit trail: it is kept and gains one
# history entry that says what was removed and what was preserved.  Backups
# are never deleted.
#
# A SKILL.md with a matching "name:" field is not evidence that the pack put
# the directory there, so without a receipt nothing is removed.  --legacy opts
# into the old name-based heuristic, loudly.
#
# Usage:
#   uninstall.ps1 [--target claude|agents|gemini|copilot] [--scope personal|project]
#                 [--root <pack root>] [--gates] [--legacy] [--dry-run] [--yes]
#                 [--allow-root] [--help]

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
if ([string]::IsNullOrWhiteSpace($ScriptDir)) { $ScriptDir = (Get-Location).Path }
$LibDir = Join-Path $ScriptDir 'lib'
if (-not (Test-Path -LiteralPath $LibDir -PathType Container)) {
    Write-Error "pack library not found: $LibDir" -ErrorAction Continue
    exit 1
}
. (Join-Path $LibDir 'common.ps1')
. (Join-Path $LibDir 'pack-paths.ps1')

$script:PackMarker = '# agent-security-skills:owned'

function Show-Usage {
    Write-Output @'
Agent Security Skills - uninstaller

Usage: uninstall.ps1 [options]

  --target <claude|agents|gemini|copilot>  Agent family to remove from.
  --scope <personal|project>               personal = the user's home agent
                                            directory; project = the repository.
                                            Default: project for every host -
                                            the same rule the installer uses.
  --root <path>                             Pack root (contains manifest.json).
  --gates                                  Accepted for symmetry with the installer.
  --legacy                                 Identify the skills by the name field
                                            instead of by the receipt. It can
                                            delete a skill you wrote yourself.
  --dry-run                                Print every action, change nothing.
  --yes, -y                                Do not prompt.
  --allow-root                             Permit running as root.
  --help, -h                               Show this help.
'@
}

# ------------------------------------------------------------------ options

$Target = ''
$Scope = ''
$Root = ''
$Gates = $false
$DryRun = $false
$Yes = $false
$AllowRoot = $false
$Legacy = $false

$argList = @($args)
$i = 0
while ($i -lt $argList.Count) {
    $a = [string]$argList[$i]
    switch -Regex ($a) {
        '^--?target=(.+)$'      { $Target = $Matches[1]; $i++; continue }
        '^--?scope=(.+)$'       { $Scope = $Matches[1]; $i++; continue }
        '^--?root=(.+)$'        { $Root = $Matches[1]; $i++; continue }
        '^--?target$'           { if ($i + 1 -ge $argList.Count) { Stop-WithError '--target needs a value' }; $Target = [string]$argList[$i+1]; $i += 2; continue }
        '^--?scope$'            { if ($i + 1 -ge $argList.Count) { Stop-WithError '--scope needs a value' }; $Scope = [string]$argList[$i+1]; $i += 2; continue }
        '^--?root$'             { if ($i + 1 -ge $argList.Count) { Stop-WithError '--root needs a value' }; $Root = [string]$argList[$i+1]; $i += 2; continue }
        '^--?gates$'            { $Gates = $true; $i++; continue }
        '^--?legacy$'           { $Legacy = $true; $i++; continue }
        '^--?dry-run$'          { $DryRun = $true; $i++; continue }
        '^--?yes$'              { $Yes = $true; $i++; continue }
        '^--?allow-root$'       { $AllowRoot = $true; $i++; continue }
        '^--?help$'             { Show-Usage; exit 0 }
        default                { Stop-WithError "unknown argument: $a (try --help)" }
    }
}

if (($env:USERNAME -eq 'root' -or $env:USER -eq 'root') -and -not $AllowRoot) {
    Stop-WithError @'
refusing to run as root: an uninstaller run as root would delete files as
root. Re-run as the owner, or pass --allow-root if you know that is what
you want.
'@
}

if ([string]::IsNullOrWhiteSpace($Root)) { $Root = $ScriptDir }
if (-not (Test-Path -LiteralPath $Root -PathType Container)) { Stop-WithError "pack root not found: $Root" }
$Root = ConvertTo-CanonicalPath ((Resolve-Path -LiteralPath $Root).Path)

# -------------------------------------------------------------- environment

if ($env:HOME) { $HomeDir = ConvertTo-CanonicalPath $env:HOME }
elseif ($env:USERPROFILE) { $HomeDir = ConvertTo-CanonicalPath $env:USERPROFILE }
else { $HomeDir = ConvertTo-CanonicalPath ([Environment]::GetFolderPath('UserProfile')) }

$RepoRoot = ConvertTo-CanonicalPath (Get-RepoRoot)
$ManifestPath = Join-Path $Root 'manifest.json'
if (-not (Test-Path -LiteralPath $ManifestPath -PathType Leaf)) {
    Stop-WithError "no manifest.json in the pack root: $Root"
}
$Manifest = Get-Content -LiteralPath $ManifestPath -Raw | ConvertFrom-Json

$PackMeta = Get-Prop $Manifest 'pack'
$PackName = Get-Prop $PackMeta 'name'
if (-not $PackName) { $PackName = Get-Prop $Manifest 'name' }
$PackVersion = Get-Prop $PackMeta 'version'
if (-not $PackVersion) { $PackVersion = Get-Prop $Manifest 'version' }
if (-not $PackName) { $PackName = 'agent-security-skills' }
if (-not $PackVersion) { $PackVersion = 'unknown' }

$GatesMeta = Get-Prop $Manifest 'gates'
$GatesRel = Get-Prop $GatesMeta 'claude_hooks'
if (-not $GatesRel) { $GatesRel = 'gates/claude-hooks.json' }
$GatesJson = Resolve-Against $Root $GatesRel
$GatesDir = Split-Path -Parent $GatesJson
$RoutingMeta = Get-Prop $Manifest 'routing'
$SkillsMeta = @(Get-Prop $Manifest 'skills')

# ----------------------------------------------------------- target resolve

$script:DetectReason = ''
if ([string]::IsNullOrWhiteSpace($Target)) {
    $Target = Detect-Target 'Which agent family should this pack be removed from? [claude/agents/gemini/copilot]'
    if (-not $Target) { $Target = 'claude' }
} else {
    if (-not (Test-Target $Target)) { Stop-WithError "unknown --target '$Target' (claude|agents|gemini|copilot)" }
    $script:DetectReason = 'given on the command line'
}

# ------------------------------------------------------------- scope resolve

if ([string]::IsNullOrWhiteSpace($Scope)) {
    # The scope is resolved the way the installer resolves it, so the round
    # trip finds the receipt where the installer wrote it.  The shared rule
    # lives in lib/pack-paths.sh, which is owned by another agent and still
    # resolves an empty scope to personal for the claude target; the
    # uninstaller therefore resolves the empty scope itself and does not
    # depend on that copy.  When the shared copy is fixed, this agrees with
    # it.
    # One rule for the installer and the uninstaller: project scope for
    # every host.  A global install silently changes the behaviour of every
    # repository the user opens, so it is never the silent default;
    # personal scope is an explicit choice.
    $Scope = 'project'
}
if ($Scope -notin @('personal', 'project')) { Stop-WithError "unknown --scope '$Scope' (personal|project)" }

$ScopeNote = ''
$PSkillDir = Get-RouteField $Target 'personal_skill_dir'
$PInstrFile = Get-RouteField $Target 'personal_instruction_file'

if ($Scope -eq 'personal') {
    if ($PSkillDir -and $PInstrFile) {
        $SkillsDir = Resolve-Against $HomeDir $PSkillDir
        $InstructionFile = Resolve-Against $HomeDir $PInstrFile
    } else {
        $ScopeNote = "personal scope is not supported for '$Target' (the manifest sets no personal paths); falling back to project scope."
        $Scope = 'project'
        $SkillsDir = Resolve-Against $RepoRoot (Get-RouteField $Target 'skill_dir')
        $InstructionFile = Resolve-Against $RepoRoot (Get-RouteField $Target 'instruction_file')
    }
} else {
    $SkillsDir = Resolve-Against $RepoRoot (Get-RouteField $Target 'skill_dir')
    $InstructionFile = Resolve-Against $RepoRoot (Get-RouteField $Target 'instruction_file')
}

if ($Scope -eq 'personal') { $SettingsBase = $HomeDir } else { $SettingsBase = $RepoRoot }
$SettingsFile = Get-RouteField $Target 'personal_settings_file'
if (-not $SettingsFile) { $SettingsFile = Get-RouteField $Target 'settings_file' }
if ($SettingsFile) { $SettingsFile = Resolve-Against $SettingsBase $SettingsFile }
else { $SettingsFile = Join-Path $SettingsBase '.claude/settings.json' }

# The scope fell back to project because the manifest carries no personal
# path for this target.  That is a change of place, so it is reported out
# loud here - before anything is looked up - and not only in the receipt.
if ($ScopeNote) { Write-Warning $ScopeNote }

# ------------------------------------------------------------- the receipt

$parent = $SkillsDir -replace '[\\/]+$', ''
$lastSlash = $parent.LastIndexOfAny([char[]]@('/', '\'))
$StateRoot = ConvertTo-CanonicalPath ($parent.Substring(0, $lastSlash) + '/.agent-security-skills')
$PackSafe = ($PackName -replace '[^A-Za-z0-9._-]', '_')
$Receipt = ConvertTo-CanonicalPath "$StateRoot/receipts/$PackSafe-$Target-$Scope.json"
$Timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$NowIso = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
$Backups = New-Object System.Collections.Generic.List[string]
$Units = New-Object System.Collections.Generic.List[object]
$Actions = New-Object System.Collections.Generic.List[string]
$Removed = New-Object System.Collections.Generic.List[string]
$Kept = New-Object System.Collections.Generic.List[string]
$Failed = $false
$Verb = 'removed'
if ($DryRun) { $Verb = 'remove' }

function Get-Sha256([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '' }
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

# Get-Sha256Info - the digest of a byte string (Latin-1 keeps the bytes).
function Get-Sha256Info([string]$Text) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $bytes = $script:Latin1.GetBytes($Text)
    return ([System.BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLowerInvariant()
}

# ConvertTo-PackJsonString - the JSON string form of a value.
function ConvertTo-PackJsonString([string]$Text) {
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('"')
    foreach ($ch in $Text.ToCharArray()) {
        $code = [int][char]$ch
        if ($ch -eq '"') { [void]$sb.Append('\"') }
        elseif ($ch -eq '\') { [void]$sb.Append('\\') }
        elseif ($code -eq 10) { [void]$sb.Append('\n') }
        elseif ($code -eq 13) { [void]$sb.Append('\r') }
        elseif ($code -eq 9) { [void]$sb.Append('\t') }
        elseif ($code -eq 8) { [void]$sb.Append('\b') }
        elseif ($code -eq 12) { [void]$sb.Append('\f') }
        elseif ($code -lt 0x20) { [void]$sb.Append('\u' + ('{0:x4}' -f $code)) }
        else { [void]$sb.Append($ch) }
    }
    [void]$sb.Append('"')
    return $sb.ToString()
}

# ConvertTo-PackJson - the settings file is written with two-space indent,
# the same shape the POSIX twin writes.
function ConvertTo-PackJson($Value, [int]$Depth) {
    $pad = ' ' * (2 * $Depth)
    $pad2 = ' ' * (2 * ($Depth + 1))
    if ($null -eq $Value) { return 'null' }
    if ($Value -is [bool]) { if ($Value) { return 'true' } else { return 'false' } }
    if ($Value -is [string]) { return (ConvertTo-PackJsonString $Value) }
    if ($Value -is [int] -or $Value -is [long] -or $Value -is [double] -or $Value -is [decimal]) { return [string]$Value }
    if ($Value -is [System.Collections.IDictionary]) {
        $names = @($Value.Keys)
        if ($names.Count -eq 0) { return '{}' }
        $parts = @()
        foreach ($n in $names) {
            $parts += ($pad2 + (ConvertTo-PackJsonString ([string]$n)) + ': ' + (ConvertTo-PackJson $Value[$n] ($Depth + 1)))
        }
        return "{`n" + ($parts -join ",`n") + "`n$pad}"
    }
    if ($Value -is [System.Collections.IEnumerable]) {
        $items = @($Value)
        if ($items.Count -eq 0) { return '[]' }
        $parts = @()
        foreach ($it in $items) { $parts += ($pad2 + (ConvertTo-PackJson $it ($Depth + 1))) }
        return "[`n" + ($parts -join ",`n") + "`n$pad]"
    }
    $props = @($Value.PSObject.Properties.Name)
    if ($props.Count -eq 0) { return '{}' }
    $parts = @()
    foreach ($p in $props) {
        $parts += ($pad2 + (ConvertTo-PackJsonString $p) + ': ' + (ConvertTo-PackJson $Value.PSObject.Properties[$p].Value ($Depth + 1)))
    }
    return "{`n" + ($parts -join ",`n") + "`n$pad}"
}

# -------------------------------------------------------------- json spans

function Test-JsonSpace([char]$C) {
    return ($C -eq ' ' -or $C -eq "`t" -or $C -eq "`r" -or $C -eq "`n")
}

function Get-JsonStringEnd([string]$Text, [int]$Start) {
    $i = $Start + 1
    while ($i -lt $Text.Length) {
        $c = $Text[$i]
        if ($c -eq '\') { $i += 2; continue }
        if ($c -eq '"') { return $i + 1 }
        $i++
    }
    return -1
}

function Get-JsonValueEnd([string]$Text, [int]$Start) {
    $c = $Text[$Start]
    if ($c -eq '"') { return (Get-JsonStringEnd $Text $Start) }
    if ($c -eq '{' -or $c -eq '[') {
        $depth = 0
        $i = $Start
        while ($i -lt $Text.Length) {
            $c = $Text[$i]
            if ($c -eq '"') { $i = Get-JsonStringEnd $Text $i; continue }
            if ($c -eq '{' -or $c -eq '[') { $depth++ }
            elseif ($c -eq '}' -or $c -eq ']') {
                $depth--
                if ($depth -eq 0) { return $i + 1 }
            }
            $i++
        }
        return -1
    }
    $i = $Start
    while ($i -lt $Text.Length) {
        $c = $Text[$i]
        if ($c -eq ',' -or $c -eq '}' -or $c -eq ']' -or (Test-JsonSpace $c)) { break }
        $i++
    }
    return $i
}

# Get-JsonMemberSpan - where the top-level member $Key lives in the text.
function Get-JsonMemberSpan([string]$Text, [string]$Key) {
    $len = $Text.Length
    $i = 0
    while ($i -lt $len -and (Test-JsonSpace $Text[$i])) { $i++ }
    if ($i -ge $len -or $Text[$i] -ne '{') { return $null }
    $i++
    while ($true) {
        while ($i -lt $len -and (Test-JsonSpace $Text[$i])) { $i++ }
        if ($i -ge $len -or $Text[$i] -ne '"') { return $null }
        $keyStart = $i
        $keyEnd = Get-JsonStringEnd $Text $i
        if ($keyEnd -lt 0) { return $null }
        $name = [string](ConvertFrom-Json ($Text.Substring($keyStart, $keyEnd - $keyStart)))
        $i = $keyEnd
        while ($i -lt $len -and (Test-JsonSpace $Text[$i])) { $i++ }
        if ($i -ge $len -or $Text[$i] -ne ':') { return $null }
        $i++
        while ($i -lt $len -and (Test-JsonSpace $Text[$i])) { $i++ }
        $valueStart = $i
        $valueEnd = Get-JsonValueEnd $Text $i
        if ($valueEnd -lt 0) { return $null }
        if ($name -eq $Key) {
            return [pscustomobject]@{ KeyStart = $keyStart; ValueStart = $valueStart; ValueEnd = $valueEnd }
        }
        $i = $valueEnd
        while ($i -lt $len -and (Test-JsonSpace $Text[$i])) { $i++ }
        if ($i -lt $len -and $Text[$i] -eq ',') { $i++; continue }
        return $null
    }
}

# Read-Receipt - the units and the files the receipt records.
#
# The newest history entry that mentions a unit governs the unit itself, so a
# unit a later install dropped keeps the file list the older entry recorded.
# The files are merged across every entry that mentions the unit: a file the
# pack installed and a later version dropped is still the pack's file, so it
# is still removed.  For one path the newest entry that records it governs -
# its hash is the one the file is checked against - and a null
# sha256_installed in that entry means the pack wrote nothing there, so that
# path is never touched.
function Read-Receipt([string]$Path) {
    $script:Units.Clear()
    $doc = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    $history = @(Get-Prop $doc 'history')
    $units = @{}
    $files = @{}
    $seenRel = @{}
    for ($h = $history.Count - 1; $h -ge 0; $h--) {
        $entry = $history[$h]
        foreach ($u in @(Get-Prop $entry 'units')) {
            if ($null -eq $u) { continue }
            $path = [string](Get-Prop $u 'path')
            $key = Get-PathComparisonKey $path
            if (-not $units.ContainsKey($key)) {
                $region = ''
                if ($u.PSObject.Properties.Name -contains 'region_sha256') { $region = [string]$u.region_sha256 }
                $units[$key] = [PSCustomObject]@{
                    Key = $key
                    Kind = [string](Get-Prop $u 'kind')
                    Name = [string](Get-Prop $u 'name')
                    Path = $path
                    StateBefore = [string](Get-Prop $u 'state_before')
                    ShaBefore = [string](Get-Prop $u 'sha256_before')
                    Region = $region
                    Files = @()
                }
                $files[$key] = New-Object System.Collections.Generic.List[object]
                $seenRel[$key] = @{}
            }
            # The newest entry that records a path governs it: the first time
            # a path is seen wins, and the entries are walked newest first.
            foreach ($f in @(Get-Prop $u 'files')) {
                if ($null -eq $f) { continue }
                $rel = [string](Get-Prop $f 'rel')
                if ($seenRel[$key].ContainsKey($rel)) { continue }
                $seenRel[$key][$rel] = $true
                $files[$key].Add(@{
                    Rel = $rel
                    Inst = [string](Get-Prop $f 'sha256_installed')
                    Before = [string](Get-Prop $f 'sha256_before')
                    Size = [int](Get-Prop $f 'size')
                })
            }
        }
    }
    foreach ($key in $units.Keys) {
        $units[$key].Files = @(Sort-ByOrdinal $files[$key] 'Rel')
    }
    foreach ($key in $units.Keys) { $script:Units.Add($units[$key]) }
    $sorted = Sort-ByOrdinal $script:Units 'Path'
    $script:Units.Clear()
    foreach ($u in $sorted) { $script:Units.Add($u) }
}

# Sort-ByOrdinal - the POSIX twin sorts with LC_ALL=C, so the order is by
# byte value and not by the culture rules.
function Sort-ByOrdinal($Items, [string]$Property) {
    # An ArrayList, not @($Items): Windows PowerShell 5.1 throws "argument
    # type mismatch" when a List[object] of PSCustomObjects is wrapped in an
    # array subexpression.
    $arr = New-Object System.Collections.ArrayList
    foreach ($it in $Items) { [void]$arr.Add($it) }
    for ($i = 1; $i -lt $arr.Count; $i++) {
        $x = $arr[$i]
        $j = $i - 1
        while ($j -ge 0 -and [string]::CompareOrdinal($arr[$j].$Property, $x.$Property) -gt 0) {
            $arr[$j + 1] = $arr[$j]
            $j--
        }
        $arr[$j + 1] = $x
    }
    return $arr.ToArray()
}

# record <kind> <path> <action> <reason>
function Record([string]$Kind, [string]$Path, [string]$Action, [string]$Reason) {
    $script:Actions.Add("$Kind`t$Path`t$Action`t$Reason")
    if ($Action -eq 'removed') { $script:Removed.Add($Path) }
    if ($Action -eq 'keep') { $script:Kept.Add("$Path - $Reason") }
}

# -------------------------------------------------------------- the removal

# Do-Skill <path> <name>
function Do-Skill([string]$Dir, [string]$Name) {
    if (-not ((Get-PathComparisonKey $Dir).StartsWith((Get-PathComparisonKey $SkillsDir) + '/'))) {
        Write-Act "kept        : $Dir (outside the skills directory)"
        Record 'skill' $Dir 'keep' 'outside the skills directory'
        return
    }
    if (-not (Test-Path -LiteralPath $Dir -PathType Container)) {
        Write-Act "kept        : $Dir (not installed)"
        Record 'skill' $Dir 'absent' 'not installed'
        return
    }
    if ($Legacy) {
        $skillFile = Join-Path $Dir 'SKILL.md'
        $matches = $false
        if (Test-Path -LiteralPath $skillFile -PathType Leaf) {
            $text = Get-Content -LiteralPath $skillFile -Raw
            $matches = [regex]::IsMatch($text, '(?m)^\s*name:\s*["'']?' + [regex]::Escape($Name) + '["'']?\s*$')
        }
        if ($matches) {
            if (-not $DryRun) { Remove-Item -LiteralPath $Dir -Recurse -Force }
            Write-Act "$Verb     : $Dir"
            Record 'skill' $Dir 'removed' 'legacy'
        } else {
            Write-Act "kept        : $Dir (legacy: no name field matched)"
            Record 'skill' $Dir 'keep' 'legacy'
        }
        return
    }
    $unit = $null
    foreach ($u in $script:Units) { if ((Get-PathComparisonKey $u.Path) -eq (Get-PathComparisonKey $Dir)) { $unit = $u } }
    if ($null -eq $unit -or $unit.Files.Count -eq 0) {
        Write-Act "kept        : $Dir (the receipt records no file for it)"
        Record 'skill' $Dir 'keep' 'no file recorded'
        return
    }
    $changed = @()
    $userFiles = @()
    $recorded = @{}
    foreach ($f in $unit.Files) {
        if (-not $f.Rel) { continue }
        $recorded[$f.Rel] = $true
        if (-not $f.Inst) {
            # The pack wrote nothing here: the bytes on disk are the user's.
            if (Test-Path -LiteralPath (Join-Path $Dir $f.Rel) -PathType Leaf) { $userFiles += $f.Rel }
            continue
        }
        $full = Join-Path $Dir $f.Rel
        if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { continue }
        if ((Get-Sha256 $full) -ne $f.Inst) { $changed += $f.Rel }
    }
    $extra = @()
    $rootFull = (Resolve-Path -LiteralPath $Dir).Path
    foreach ($f in @(Get-ChildItem -LiteralPath $Dir -Recurse -File -Force -ErrorAction SilentlyContinue)) {
        $rel = $f.FullName.Substring($rootFull.Length).TrimStart('\', '/').Replace('\', '/')
        if (-not $recorded.ContainsKey($rel)) { $extra += $rel }
    }
    if ($changed.Count -gt 0) {
        Write-Act "kept        : $Dir (changed: $($changed -join ', '))"
        Write-Act "              to move it aside: mv `"$Dir`" `"$Dir.pack-save`""
        Record 'skill' $Dir 'keep' ("changed: " + ($changed -join ', '))
        return
    }
    if ($userFiles.Count -gt 0) {
        Write-Act "kept        : $Dir (the user's own file was kept: $($userFiles -join ', '))"
        Record 'skill' $Dir 'keep' ("the user's own file was kept: " + ($userFiles -join ', '))
        return
    }
    if ($extra.Count -gt 0) {
        Write-Act "kept        : $Dir (not owned by the pack: $($extra -join ', '))"
        Write-Act "              to move it aside: mv `"$Dir`" `"$Dir.pack-save`""
        Record 'skill' $Dir 'keep' ("not owned by the pack: " + ($extra -join ', '))
        return
    }
    if (-not $DryRun) { Remove-Item -LiteralPath $Dir -Recurse -Force }
    Write-Act "$Verb     : $Dir"
    Record 'skill' $Dir 'removed' 'unmodified'
}

# Do-Instruction <path> <name> <region-sha256>
function Do-Instruction([string]$File, [string]$Name, [string]$RegionSha) {
    if (-not (Test-Path -LiteralPath $File -PathType Leaf)) {
        Write-Act "kept        : $File (not installed)"
        Record 'instruction' $File 'absent' 'not installed'
        return
    }
    $existing = Get-ByteText ([System.IO.File]::ReadAllBytes($File))
    $nBegin = Get-OccurrenceCount $existing $script:MarkerBegin
    $nEnd = Get-OccurrenceCount $existing $script:MarkerEnd
    if ($nBegin -eq 0) {
        Write-Act "kept        : $File (no pack block)"
        Record 'instruction' $File 'absent' 'no block'
        return
    }
    if ($nBegin -ne 1 -or $nEnd -lt 1) {
        Write-Act "kept        : $File ($nBegin begin markers, $nEnd end markers)"
        Record 'instruction' $File 'keep' 'ambiguous markers'
        return
    }
    $bOff = $existing.IndexOf($script:MarkerBegin)
    # The end marker is looked for after the begin marker, so a marker in the
    # user's own text before the block cannot end it early.
    $eOff = $existing.IndexOf($script:MarkerEnd, $bOff)
    if ($eOff -lt 0) {
        Write-Act "kept        : $File (the begin marker has no end marker)"
        Record 'instruction' $File 'keep' 'no end marker'
        return
    }
    $regionEnd = $eOff + $script:MarkerEnd.Length
    $region = $existing.Substring($bOff, $regionEnd - $bOff)
    $h = Get-Sha256Info $region
    if (-not $Legacy) {
        if (-not $RegionSha) {
            Write-Act "kept        : $File (the receipt records no hash for the pack block)"
            Record 'instruction' $File 'keep' 'no region hash'
            return
        }
        if ($h -ne $RegionSha) {
            Write-Act "kept        : $File (the pack block was changed after the install)"
            Record 'instruction' $File 'keep' 'the pack block was changed after the install'
            return
        }
    }
    if ($DryRun) {
        Write-Act "$Verb     : the routing block from $File"
        Record 'instruction' $File 'removed' 'unmodified'
        return
    }
    $bak = "$File.bak-$Timestamp"
    Copy-Item -LiteralPath $File -Destination $bak -Force
    $script:Backups.Add($bak)
    $newText = $existing.Substring(0, $bOff) + $existing.Substring($regionEnd)
    # The bytes are built here and not through a helper: a helper that
    # returns a byte array hands back nothing at all when the array is empty.
    $newBytes = $script:Latin1.GetBytes($newText)
    [System.IO.File]::WriteAllBytes($File, $newBytes)
    if ($newText.Length -eq 0) {
        Write-Act "$Verb     : the routing block from $File (the file is now empty and was kept)"
    } else {
        Write-Act "$Verb     : the routing block from $File"
    }
    Write-Act "backup      : $bak"
    Record 'instruction' $File 'removed' 'unmodified'
}

# Get-PackCommands - the hook commands the pack ships, with the paths filled
# in.  Both spellings of the path are tried, so a settings file written by
# either twin is recognised.
function Get-PackCommands {
    $ids = New-Object System.Collections.Generic.List[string]
    if (-not (Test-Path -LiteralPath $GatesJson -PathType Leaf)) { return $ids }
    try {
        $gates = Get-Content -LiteralPath $GatesJson -Raw | ConvertFrom-Json
    } catch {
        return $ids
    }
    $gatesHooks = Get-Prop $gates 'hooks'
    if ($null -eq $gatesHooks) { return $ids }
    $native = [System.IO.Path]::GetFullPath($GatesDir)
    $canonical = ConvertTo-CanonicalPath $GatesDir
    $events = @()
    if (@($gatesHooks.PSObject.Properties).Count -gt 0) { $events = @($gatesHooks.PSObject.Properties.Name) }
    foreach ($ev in $events) {
        foreach ($group in @(Get-Prop $gatesHooks $ev)) {
            if ($null -eq $group) { continue }
            foreach ($hook in @(Get-Prop $group 'hooks')) {
                if ($null -eq $hook) { continue }
                $cmd = [string](Get-Prop $hook 'command')
                if (-not $cmd) { continue }
                foreach ($dir in @($native, $canonical)) {
                    $filled = $cmd.Replace('{{GATES_DIR}}', $dir).Replace('{{PACK_ROOT}}', $Root)
                    if (-not $ids.Contains($filled)) { $ids.Add($filled) }
                }
            }
        }
    }
    return $ids
}

# Remove-PackHooks - the pack's own hook commands go, one by one.  Every
# other command, every other group and every byte outside the hooks section
# stays.
function Remove-PackHooks([string]$Path, $Ids) {
    $text = [System.IO.File]::ReadAllText($Path)
    $doc = ConvertFrom-Json $text
    $removed = New-Object System.Collections.Generic.List[string]
    $hooks = Get-Prop $doc 'hooks'
    if ($null -ne $hooks -and $hooks -is [psobject]) {
        # An empty member collection has no .Name, so the count is read first.
        $events = @()
        if (@($hooks.PSObject.Properties).Count -gt 0) { $events = @($hooks.PSObject.Properties.Name) }
        foreach ($event in $events) {
            $groups = @(Get-Prop $hooks $event)
            $keptGroups = @()
            foreach ($group in $groups) {
                $entries = $null
                if ($null -ne $group -and $null -ne $group.PSObject.Properties['hooks']) { $entries = @(Get-Prop $group 'hooks') }
                if ($null -eq $entries) { $keptGroups += ,$group; continue }
                $keptEntries = @()
                foreach ($entry in $entries) {
                    $cmd = $null
                    if ($null -ne $entry -and $null -ne $entry.PSObject.Properties['command']) { $cmd = [string](Get-Prop $entry 'command') }
                    if ($cmd -and (($cmd.Contains($script:PackMarker)) -or ($Ids -ccontains $cmd))) {
                        $removed.Add($cmd)
                        continue
                    }
                    $keptEntries += ,$entry
                }
                if ($keptEntries.Count -eq 0) { continue }
                $group.hooks = $keptEntries
                $keptGroups += ,$group
            }
            if ($keptGroups.Count -eq 0) { $hooks.PSObject.Properties.Remove($event) }
            else { $hooks | Add-Member -NotePropertyName $event -NotePropertyValue $keptGroups -Force }
        }
        if (@($hooks.PSObject.Properties).Count -eq 0) { $doc.PSObject.Properties.Remove('hooks') }
    }
    $span = Get-JsonMemberSpan $text 'hooks'
    $newText = $text
    if ($null -ne $span) {
        if ($null -ne (Get-Prop $doc 'hooks')) {
            $value = ConvertTo-PackJson (Get-Prop $doc 'hooks') 0
            $newText = $text.Substring(0, $span.ValueStart) + $value + $text.Substring($span.ValueEnd)
        } else {
            $keyStart = $span.KeyStart
            $end = $span.ValueEnd
            $j = $end
            while ($j -lt $text.Length -and (Test-JsonSpace $text[$j])) { $j++ }
            if ($j -lt $text.Length -and $text[$j] -eq ',') { $end = $j + 1 }
            else {
                $k = $keyStart - 1
                while ($k -ge 0 -and (Test-JsonSpace $text[$k])) { $k-- }
                if ($k -ge 0 -and $text[$k] -eq ',') { $keyStart = $k }
            }
            $newText = $text.Substring(0, $keyStart) + $text.Substring($end)
        }
    }
    try { [void](ConvertFrom-Json $newText) } catch { throw 'the rewritten settings file is not valid JSON' }
    return [pscustomobject]@{ Text = $newText; Removed = $removed }
}

# Do-Settings <path> <name>
function Do-Settings([string]$File, [string]$Name) {
    if (-not (Test-Path -LiteralPath $File -PathType Leaf)) {
        Write-Act "kept        : $File (not installed)"
        Record 'settings' $File 'absent' 'not installed'
        return
    }
    $ids = @(Get-PackCommands)
    if ($ids.Count -eq 0) {
        Write-Act "kept        : $File (the pack's hook commands are not known)"
        Record 'settings' $File 'keep' "the pack's hook commands are not known"
        return
    }
    try {
        $result = Remove-PackHooks $File $ids
    } catch {
        Write-Warning ($_.Exception.Message + ' @ ' + $_.InvocationInfo.ScriptLineNumber)
        $script:Failed = $true
        Record 'settings' $File 'keep' $_.Exception.Message
        return
    }
    $n = $result.Removed.Count
    if ($n -eq 0) {
        Write-Act "kept        : $File (the pack's hook commands are not registered)"
        Record 'settings' $File 'absent' 'nothing registered'
        return
    }
    if ($DryRun) {
        Write-Act "$Verb     : $n pack hook command(s) from $File"
        Record 'settings' $File 'removed' 'unmodified'
        return
    }
    $bak = "$File.bak-$Timestamp"
    Copy-Item -LiteralPath $File -Destination $bak -Force
    $script:Backups.Add($bak)
    [System.IO.File]::WriteAllText($File, $result.Text, (New-Object System.Text.UTF8Encoding($false)))
    Write-Act "$Verb     : $n pack hook command(s) from $File"
    Write-Act "backup      : $bak"
    Record 'settings' $File 'removed' 'unmodified'
}

# --------------------------------------------------------------- the audit

# ConvertTo-AuditString - the escaping the receipt renderer uses.
function ConvertTo-AuditString([string]$Text) {
    if ($null -eq $Text) { return '' }
    return $Text.Replace('\', '\\').Replace('"', '\"').Replace("`t", ' ').Replace("`r", ' ').Replace("`n", '\n')
}

# Write-Audit - append the uninstall record to the receipt.  The receipt is
# the audit trail: it is kept, never deleted, and it gains one history entry.
function Write-Audit([string]$InstallId) {
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append("    {`n")
    [void]$sb.Append('      "install_id": "' + (ConvertTo-AuditString $InstallId) + '",' + "`n")
    [void]$sb.Append('      "timestamp": "' + (ConvertTo-AuditString $NowIso) + '",' + "`n")
    [void]$sb.Append('      "pack_version": "' + (ConvertTo-AuditString $PackVersion) + '",' + "`n")
    [void]$sb.Append('      "status": "uninstalled",' + "`n")
    [void]$sb.Append('      "units": [' + "`n")
    for ($u = 0; $u -lt $script:Units.Count; $u++) {
        $unit = $script:Units[$u]
        $action = 'absent'
        $reason = ''
        foreach ($a in $script:Actions) {
            $f = $a -split "`t"
            if ($f[0] -eq $unit.Kind -and (Get-PathComparisonKey $f[1]) -eq $unit.Key) { $action = $f[2]; $reason = $f[3] }
        }
        $before = 'null'
        if ($unit.ShaBefore) { $before = '"' + (ConvertTo-AuditString $unit.ShaBefore) + '"' }
        [void]$sb.Append('        {"kind": "' + (ConvertTo-AuditString $unit.Kind) + '", "name": "' + (ConvertTo-AuditString $unit.Name) + '", "path": "' + (ConvertTo-AuditString $unit.Path) + '", "state_before": "' + (ConvertTo-AuditString $unit.StateBefore) + '", "sha256_before": ' + $before)
        if ($unit.Region) { [void]$sb.Append(', "region_sha256": "' + (ConvertTo-AuditString $unit.Region) + '"') }
        [void]$sb.Append(', "action": "' + (ConvertTo-AuditString $action) + '", "reason": "' + (ConvertTo-AuditString $reason) + '", "files": [')
        $files = @(Sort-ByOrdinal $unit.Files 'Rel')
        for ($f = 0; $f -lt $files.Count; $f++) {
            $inst = 'null'
            if ($files[$f].Inst) { $inst = '"' + (ConvertTo-AuditString $files[$f].Inst) + '"' }
            $fb = 'null'
            if ($files[$f].Before) { $fb = '"' + (ConvertTo-AuditString $files[$f].Before) + '"' }
            [void]$sb.Append($(if ($f -gt 0) { ', ' } else { '' }))
            [void]$sb.Append('{"rel": "' + (ConvertTo-AuditString $files[$f].Rel) + '", "sha256_installed": ' + $inst + ', "sha256_before": ' + $fb + ', "size": ' + $files[$f].Size + '}')
        }
        [void]$sb.Append(']}')
        if ($u -lt $script:Units.Count - 1) { [void]$sb.Append(',') }
        [void]$sb.Append("`n")
    }
    [void]$sb.Append("      ]`n")
    [void]$sb.Append("    }")
    $entry = $sb.ToString()

    $text = [System.IO.File]::ReadAllText($Receipt)
    $key = $text.IndexOf('"history":')
    if ($key -lt 0) { throw 'the receipt has no history array' }
    $open = $text.IndexOf('[', $key)
    if ($open -lt 0) { throw 'the history array of the receipt was not found' }
    $cls = $text.LastIndexOf(']')
    if ($cls -lt 0) { throw 'the history array of the receipt was not found' }
    if ($text.Substring($cls + 1) -notmatch '^[\s]*\}[\s]*$') { throw 'the history array of the receipt was not found' }
    $core = $text.Substring($open + 1, $cls - $open - 1)
    $trimmed = $core.TrimEnd(' ', "`t", "`r", "`n")
    $tailWs = $core.Substring($trimmed.Length)
    $comma = ''
    if ($trimmed -ne '') { $comma = ',' }
    $newText = $text.Substring(0, $open + 1) + $trimmed + $comma + "`n" + $entry + $tailWs + $text.Substring($cls)
    try { [void](ConvertFrom-Json $newText) } catch { throw 'the rewritten receipt is not valid JSON' }
    $bak = "$Receipt.bak-$Timestamp"
    Copy-Item -LiteralPath $Receipt -Destination $bak -Force
    $script:Backups.Add($bak)
    [System.IO.File]::WriteAllText($Receipt, $newText, (New-Object System.Text.UTF8Encoding($false)))
}

# --------------------------------------------------------------- the driver

if ($Legacy) {
    Write-Warning 'LEGACY MODE: the skills are identified by the name field in SKILL.md.'
    Write-Warning 'LEGACY MODE: a skill you wrote yourself with the same name WILL BE DELETED.'
    Write-Warning 'LEGACY MODE: the routing block is cut without checking that it still matches the pack.'
}

if (-not $Legacy -and -not (Test-Path -LiteralPath $Receipt -PathType Leaf)) {
    Write-Hdr 'Nothing to remove'
    Write-Say "No installation receipt was found for target '$Target' in scope '$Scope' at:"
    Write-Say "  $Receipt"
    Write-Say 'The receipt is the only proof that this pack installed anything, and it'
    Write-Say 'lives in the scope the pack was installed into.'
    Write-Say 'Nothing was removed and nothing was changed.'
    Write-Say 'Re-run with --legacy to use the old name-based heuristic. It can delete a'
    Write-Say 'skill you wrote yourself.'
    Write-Hdr 'Verdict'
    Write-Say 'Uninstall         : INCOMPLETE - no receipt, so no removal could be proven'
    exit 1
}

if (-not $Legacy) {
    Read-Receipt $Receipt
    if ($script:Units.Count -eq 0) {
        Write-Hdr 'Nothing to remove'
        Write-Say "The receipt $Receipt records no installed unit."
        Write-Say 'Nothing was removed and nothing was changed.'
        Write-Hdr 'Verdict'
        Write-Say 'Uninstall         : INCOMPLETE - the receipt records nothing to remove'
        exit 1
    }
}

Write-Hdr 'Pack'
Write-Say "Pack        : $PackName $PackVersion"
Write-Say "Target      : $Target ($script:DetectReason)"
Write-Say "Scope       : $Scope"
Write-Say "Skills dir  : $SkillsDir"
Write-Say "Instruction : $InstructionFile"
Write-Say "Receipt     : $Receipt"
# The scope fell back to project: the note was already reported as a warning
# above, so it is only listed here.
if ($ScopeNote) { Write-Say "Note        : $ScopeNote" }

if ($DryRun) {
    Write-Hdr 'DRY RUN - nothing will be changed'
} else {
    Write-Hdr "Removing $PackName $PackVersion"
    if (-not $Yes) {
        $reply = ''
        try { $reply = Read-Host 'Remove the pack from these locations? [y/N]' } catch { $reply = '' }
        if ($reply -notmatch '^(y|yes)$') { Write-Say 'Aborted - nothing was changed.'; exit 0 }
    }
}

if ($Legacy) {
    foreach ($s in $SkillsMeta) {
        $dst = Join-Path $SkillsDir $s.name
        if (Test-Path -LiteralPath $dst -PathType Container) { Do-Skill $dst $s.name }
    }
    Do-Instruction $InstructionFile (Split-Path -Leaf $InstructionFile) ''
    Do-Settings $SettingsFile (Split-Path -Leaf $SettingsFile)
} else {
    foreach ($u in $script:Units) {
        switch ($u.Kind) {
            'skill' { Do-Skill $u.Path $u.Name }
            'instruction' { Do-Instruction $u.Path $u.Name $u.Region }
            'settings' { Do-Settings $u.Path $u.Name }
            default { Write-Act "kept        : $($u.Path) (unknown unit kind)"; Record $u.Kind $u.Path 'keep' 'unknown unit kind' }
        }
    }
}

if ($DryRun) {
    Write-Hdr 'Dry run complete - no file was created, changed or deleted'
    exit 0
}

if (-not $Legacy -and (Test-Path -LiteralPath $Receipt -PathType Leaf) -and ($Removed.Count -gt 0 -or $Kept.Count -gt 0)) {
    try {
        Write-Audit "uninstall-$NowIso-$PID"
        Write-Act "receipt     : $Receipt (kept, marked uninstalled)"
    } catch {
        Write-Warning "the receipt $Receipt could not be updated with the uninstall record: $($_.Exception.Message)"
        $script:Failed = $true
    }
}

# ----------------------------------------------------------------- receipt

Write-Hdr 'Receipt'
Write-Say 'Removed           :'
if ($Removed.Count -gt 0) { foreach ($r in $Removed) { Write-Say "  $r" } } else { Write-Say '  (nothing)' }
Write-Say 'Kept in place     :'
if ($Kept.Count -gt 0) { foreach ($r in $Kept) { Write-Say "  $r" } } else { Write-Say '  (nothing)' }
Write-Say 'To move a kept skill aside (the pacman convention):'
Write-Say '  mv "<skill directory>" "<skill directory>.pack-save"'

Write-Hdr 'Backups (never deleted - restore from these by hand)'
$allBackups = New-Object System.Collections.Generic.List[string]
foreach ($b in $script:Backups) { $allBackups.Add($b) }
foreach ($dir in @($SkillsDir, (Split-Path -Parent $InstructionFile), (Split-Path -Parent $SettingsFile))) {
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { continue }
    foreach ($b in @(Get-ChildItem -LiteralPath $dir -Filter '*.bak-*' -File -ErrorAction SilentlyContinue)) {
        $allBackups.Add($b.FullName)
    }
}
$seen = @{}
$printed = @()
foreach ($b in $allBackups) {
    $key = Get-PathComparisonKey $b
    if ($seen.ContainsKey($key)) { continue }
    $seen[$key] = $true
    $printed += (ConvertTo-CanonicalPath $b)
}
if ($printed.Count -gt 0) {
    foreach ($b in @($printed | Sort-Object -Property { $_ })) { Write-Say "  $b" }
} else {
    Write-Say '  (none found)'
}

Write-Hdr 'Verdict'
if ($Failed) {
    Write-Say 'Uninstall         : INCOMPLETE - something the pack installed is still in place'
    exit 1
}
if ($Kept.Count -gt 0) {
    Write-Say 'Uninstall         : INCOMPLETE - the files you changed were kept'
    exit 1
}
Write-Say 'Uninstall         : COMPLETE'
exit 0
