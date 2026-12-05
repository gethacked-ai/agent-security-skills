# settings.json merge for the pack's enforcement gates (Windows).
#
# Dot-sourced, never executed directly. The merge needs a real JSON parser,
# so it uses ConvertFrom-Json / ConvertTo-Json from the built-in engine.

function Merge-Settings {
    param([string]$SettingsPath, [string]$GatesJsonPath, [string]$GatesDirectory, [string]$PackRoot, [string]$Mode)
    $result = [ordered]@{ Changed = $false; Added = 0; Replaced = 0; Removed = 0; Error = '' }
    try {
        if (Test-Path -LiteralPath $SettingsPath -PathType Leaf) {
            $raw = Get-Content -LiteralPath $SettingsPath -Raw
            if ([string]::IsNullOrWhiteSpace($raw)) { $settings = New-Object psobject }
            else { $settings = $raw | ConvertFrom-Json }
        } else {
            $settings = New-Object psobject
        }
    } catch {
        $result.Error = "cannot parse the settings file as JSON: $($_.Exception.Message)"
        return $result
    }

    $gateNames = @()
    if (Test-Path -LiteralPath $GatesDirectory -PathType Container) {
        $gateNames = @(Get-ChildItem -LiteralPath $GatesDirectory -File | ForEach-Object { $_.Name.ToLower() })
    }
    $gatesFull = ''
    $packFull = ''
    try { $gatesFull = [System.IO.Path]::GetFullPath($GatesDirectory) } catch { }
    try { $packFull = [System.IO.Path]::GetFullPath($PackRoot) } catch { }

    function Test-PackCommand($Command) {
        if (-not ($Command -is [string])) { return $false }
        if ($Command.Contains($script:PackMarker)) { return $true }
        $norm = $Command.Replace('\', '/')
        foreach ($tok in ($norm -split '[\s"''`]+')) {
            if (-not $tok) { continue }
            $base = ($tok.Split('/')[-1]).ToLower()
            if ($base -and ($gateNames -contains $base)) { return $true }
        }
        return $false
    }
    function Test-PackEntry($Entry) {
        if ($null -eq $Entry) { return $false }
        $hooks = Get-Prop $Entry 'hooks'
        if ($null -eq $hooks) { return $false }
        foreach ($h in @($hooks)) {
            if ($null -ne $h -and (Test-PackCommand (Get-Prop $h 'command'))) { return $true }
        }
        return $false
    }
    function Get-Array($Value) {
        if ($null -eq $Value) { return ,@() }
        return ,@($Value | Where-Object { $null -ne $_ })
    }
    function Convert-Value($Value) {
        if ($Value -is [string]) {
            $s = $Value.Replace('{{GATES_DIR}}', $gatesFull).Replace('{{PACK_ROOT}}', $packFull)
            $s = [regex]::Replace($s, '(^|[\s"''=])((?:[A-Za-z0-9._-]+[\\/])*[A-Za-z0-9._-]+\.(?:sh|ps1|py|js|mjs|cmd|bat))', {
                param($m)
                $rel = $m.Groups[2].Value
                foreach ($baseDir in @($GatesDirectory, $PackRoot)) {
                    $cand = Join-Path $baseDir $rel
                    if (Test-Path -LiteralPath $cand -PathType Leaf) { return $m.Groups[1].Value + $cand }
                }
                return $m.Value
            })
            return $s
        }
        return $Value
    }
    function Convert-Deep($Value) {
        if ($null -eq $Value) { return $null }
        if ($Value -is [string]) { return Convert-Value $Value }
        if ($Value -is [System.Array]) {
            $list = New-Object System.Collections.ArrayList
            foreach ($item in $Value) { [void]$list.Add((Convert-Deep $item)) }
            return ,$list.ToArray()
        }
        if ($Value -is [System.Management.Automation.PSCustomObject]) {
            $out = New-Object psobject
            foreach ($p in $Value.PSObject.Properties) {
                $out | Add-Member -NotePropertyName $p.Name -NotePropertyValue (Convert-Deep $p.Value) -Force
            }
            return $out
        }
        if ($Value -is [System.Collections.IDictionary]) {
            $out = New-Object psobject
            foreach ($k in $Value.Keys) {
                $out | Add-Member -NotePropertyName ([string]$k) -NotePropertyValue (Convert-Deep $Value[$k]) -Force
            }
            return $out
        }
        return $Value
    }

    $hooksProp = Get-Prop $settings 'hooks'
    if ($null -eq $hooksProp -or -not ($hooksProp -is [psobject])) {
        $settings | Add-Member -NotePropertyName 'hooks' -NotePropertyValue (New-Object psobject) -Force
        $hooksProp = Get-Prop $settings 'hooks'
    }

    if ($Mode -eq 'remove') {
        foreach ($event in @($hooksProp.PSObject.Properties.Name)) {
            $list = Get-Array (Get-Prop $hooksProp $event)
            $kept = @()
            foreach ($e in $list) {
                if (Test-PackEntry $e) { $result.Removed++ } else { $kept += ,$e }
            }
            if ($kept.Count -eq 0) { $hooksProp.PSObject.Properties.Remove($event) }
            else { $hooksProp | Add-Member -NotePropertyName $event -NotePropertyValue $kept -Force }
        }
        if (@($hooksProp.PSObject.Properties.Name).Count -eq 0) { $settings.PSObject.Properties.Remove('hooks') }
    } else {
        try {
            $gatesRaw = Get-Content -LiteralPath $GatesJsonPath -Raw
            $gates = $gatesRaw | ConvertFrom-Json
        } catch {
            $result.Error = "cannot parse the gate definition as JSON: $($_.Exception.Message)"
            return $result
        }
        $gateHooks = Get-Prop $gates 'hooks'
        if ($null -ne $gateHooks) {
            foreach ($event in @($gateHooks.PSObject.Properties.Name)) {
                $incoming = Get-Array (Convert-Deep (Get-Prop $gateHooks $event))
                $existing = Get-Array (Get-Prop $hooksProp $event)
                $out = @()
                $placed = 0
                foreach ($e in $existing) {
                    if (Test-PackEntry $e) {
                        if ($placed -lt $incoming.Count) { $out += ,$incoming[$placed]; $placed++; $result.Replaced++ }
                        else { $result.Removed++ }
                    } else { $out += ,$e }
                }
                while ($placed -lt $incoming.Count) { $out += ,$incoming[$placed]; $placed++; $result.Added++ }
                $hooksProp | Add-Member -NotePropertyName $event -NotePropertyValue $out -Force
            }
        }
        foreach ($p in $gates.PSObject.Properties) {
            if ($p.Name -eq 'hooks') { continue }
            if ($null -eq (Get-Prop $settings $p.Name)) {
                $settings | Add-Member -NotePropertyName $p.Name -NotePropertyValue (Convert-Deep $p.Value) -Force
            }
        }
    }

    $before = ''
    if (Test-Path -LiteralPath $SettingsPath -PathType Leaf) { $before = Get-Content -LiteralPath $SettingsPath -Raw }
    $json = ConvertTo-Json -InputObject $settings -Depth 20
    $after = $json + "`n"
    $touched = if ($Mode -eq 'remove') { $result.Removed -gt 0 } else { ($result.Added + $result.Replaced + $result.Removed) -gt 0 }
    if ($touched -and $before -cne $after) {
        [System.IO.File]::WriteAllText($SettingsPath, $after, (New-Object System.Text.UTF8Encoding($false)))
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

    $settingsBefore = ''
    if (Test-Path -LiteralPath $SettingsFile -PathType Leaf) {
        $settingsBefore = Get-Content -LiteralPath $SettingsFile -Raw
    }
    $merge = Merge-Settings -SettingsPath $SettingsFile -GatesJsonPath $GatesJson `
        -GatesDirectory $GatesDirectory -PackRoot $Root -Mode 'merge'
    if ($merge.Error) {
        $result.Status = "NOT INSTALLED - $($merge.Error)"
        $result.Error = $merge.Error
        Write-Warn "Could not register the gates: $($merge.Error)"
        Write-Warn "The gates are NOT installed and $SettingsFile was not changed."
        return $result
    }
    if ($merge.Changed) {
        $bak = "$SettingsFile.bak-$Timestamp"
        if ($settingsBefore) {
            [System.IO.File]::WriteAllText($bak, $settingsBefore, (New-Object System.Text.UTF8Encoding($false)))
            $result.Backup = $bak
            $result.Messages = @($result.Messages) + "backup      : $bak"
        }
        $result.Messages = @($result.Messages) + "gates       : registered in $SettingsFile (added $($merge.Added), replaced $($merge.Replaced), removed $($merge.Removed))"
        $result.Status = "installed (added $($merge.Added), replaced $($merge.Replaced), removed $($merge.Removed))"
        return $result
    }
    $result.Messages = @($result.Messages) + "gates       : already registered in $SettingsFile - unchanged"
    $result.Status = 'already registered - unchanged'
    return $result
}
