# Agent Security Skills - uninstaller (Windows / PowerShell 5.1+).
#
# The exact inverse of install.ps1, and reversible:
#   * only the skill directories named in manifest.json are removed, and only
#     when their SKILL.md identifies as that skill;
#   * only the routing block (begin marker .. end marker) is cut out of the
#     instruction file - every byte before and after it is preserved;
#   * only the entries this pack added to the settings file are removed;
#   * backups are never deleted - they are printed so the user can restore.
#
# Usage:
#   uninstall.ps1 [-Target claude|agents|gemini|copilot] [-Scope personal|project]
#                 [-Root <pack root>] [-Gates] [-DryRun] [-Yes] [-AllowRoot] [-Help]

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The shared tooling lives in lib/ next to this script and is located
# relative to the script, so a freshly cloned pack works without installation.
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
if ([string]::IsNullOrWhiteSpace($ScriptDir)) { $ScriptDir = (Get-Location).Path }
$LibDir = Join-Path $ScriptDir 'lib'
if (-not (Test-Path -LiteralPath $LibDir -PathType Container)) {
    Write-Error "pack library not found: $LibDir" -ErrorAction Continue
    exit 1
}
. (Join-Path $LibDir 'common.ps1')
. (Join-Path $LibDir 'pack-paths.ps1')
. (Join-Path $LibDir 'settings-merge.ps1')

function Show-Usage {
    Write-Output @'
Agent Security Skills - uninstaller

Usage:
  uninstall.ps1 [options]

Options:
  --target <claude|agents|gemini|copilot>  Agent family to remove from.
                                            Default: auto-detect.
  --scope <personal|project>               personal = the user's home agent
                                            directory; project = the current
                                            repository.
                                            Default: personal for claude,
                                            project for the others.
  --root <path>                             Pack root (contains manifest.json).
                                            Default: the directory of this
                                            script.
  --gates                                  Accepted for symmetry with the
                                            installer. The pack's own gate
                                            entries are always removed for
                                            Claude Code.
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
root. Re-run as the owner, or pass --allow-root if you know that is what you
want.
'@
}

if ([string]::IsNullOrWhiteSpace($Root)) { $Root = $ScriptDir }
if (-not (Test-Path -LiteralPath $Root -PathType Container)) { Stop-WithError "pack root not found: $Root" }
$Root = (Resolve-Path -LiteralPath $Root).Path

# -------------------------------------------------------------- environment

if ($env:HOME) { $HomeDir = $env:HOME }
elseif ($env:USERPROFILE) { $HomeDir = $env:USERPROFILE }
else { $HomeDir = [Environment]::GetFolderPath('UserProfile') }

$RepoRoot = Get-RepoRoot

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

$SkillsMeta = @(Get-Prop $Manifest 'skills')
if ($SkillsMeta.Count -eq 0) { Stop-WithError 'manifest lists no skills' }
$RoutingMeta = Get-Prop $Manifest 'routing'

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
    $Scope = 'personal'
    if ($Target -ne 'claude') { $Scope = 'project' }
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
        $ScopeNote = "personal scope is not supported for '$TARGET'; falling back to project scope."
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

# ----------------------------------------------------------------- the plan

$Timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'


$RoutingAction = 'none'
if (Test-Path -LiteralPath $InstructionFile -PathType Leaf) {
    $existingText = Get-ByteText ([System.IO.File]::ReadAllBytes($InstructionFile))
    $nBegin = Get-OccurrenceCount $existingText $script:MarkerBegin
    $nEnd = Get-OccurrenceCount $existingText $script:MarkerEnd
    if ($nBegin -gt 1) {
        Stop-WithError @"
the instruction file $InstructionFile contains $nBegin begin markers.
Refusing to guess which copy to remove; delete the extra copies by hand.
"@
    } elseif ($nBegin -eq 1) {
        if ($nEnd -lt 1) {
            Stop-WithError "the instruction file $InstructionFile has a begin marker but no end marker; refusing to guess where the block ends."
        }
        $RoutingAction = 'remove'
    }
}

# ---------------------------------------------------------------- dry run

if ($DryRun) {
    Write-Hdr 'DRY RUN - nothing will be changed'
    Write-Say "Pack        : $PackName $PackVersion"
    Write-Say "Target      : $Target ($script:DetectReason)"
    Write-Say "Scope       : $Scope"
    Write-Say "Skills dir  : $SkillsDir"
    Write-Say "Instruction : $InstructionFile"
    Write-Hdr 'Actions'
    foreach ($s in $SkillsMeta) {
        $dst = Join-Path $SkillsDir $s.name
        if (Test-Path -LiteralPath $dst -PathType Container) { Write-Say "remove skill    $dst" }
        else { Write-Say "keep skill      $dst (not installed)" }
    }
    if ($RoutingAction -eq 'remove') {
        Write-Say "remove routing  the block between the markers from $InstructionFile"
    } else {
        Write-Say "keep routing    no pack block found in $InstructionFile"
    }
    if ($Target -eq 'claude') { Write-Say "remove gates    the pack's own hook entries from $SettingsFile" }
    Write-Say 'keep backups    backups are never deleted'
    Write-Hdr 'Dry run complete - no file was created, changed or deleted'
    exit 0
}

if (-not $Yes) {
    Write-Hdr 'Plan'
    Write-Say "Pack        : $PackName $PackVersion"
    Write-Say "Target      : $Target"
    Write-Say "Scope       : $Scope"
    Write-Say "Skills dir  : $SkillsDir"
    Write-Say "Instruction : $InstructionFile"
    Write-Say ("Routing     : " + $(if ($RoutingAction -eq 'remove') { 'block found - will be removed' } else { 'no block found' }))
    if ($ScopeNote) { Write-Say "Note        : $ScopeNote" }
    $reply = ''
    try { $reply = Read-Host 'Remove the pack from these locations? [y/N]' } catch { $reply = '' }
    if ($reply -notmatch '^(y|yes)$') { Write-Say 'Aborted - nothing was changed.'; exit 0 }
}

# ------------------------------------------------------------------ removal

Write-Hdr "Removing $PackName $PackVersion"
Write-Act "target      : $Target"
Write-Act "scope       : $Scope"
Write-Act "skills dir  : $SkillsDir"
Write-Act "instruction : $InstructionFile"
if ($ScopeNote) { Write-Warn $ScopeNote }

$RemovedSkills = New-Object System.Collections.Generic.List[string]
$KeptSkills = New-Object System.Collections.Generic.List[string]

foreach ($s in $SkillsMeta) {
    $dst = Join-Path $SkillsDir $s.name
    if (-not (Test-Path -LiteralPath $dst -PathType Container)) {
        $KeptSkills.Add("$($s.name) (not installed)")
        continue
    }
    $skillFile = Join-Path $dst 'SKILL.md'
    if (-not (Test-Path -LiteralPath $skillFile -PathType Leaf)) {
        $KeptSkills.Add("$($s.name) (no SKILL.md - left in place)")
        Write-Act "kept        : $dst (no SKILL.md - not ours to delete)"
        continue
    }
    $skillText = Get-Content -LiteralPath $skillFile -Raw
    $pattern = '(?m)^\s*name:\s*["'']?' + [regex]::Escape($s.name) + '["'']?\s*$'
    if (-not [regex]::IsMatch($skillText, $pattern)) {
        $KeptSkills.Add("$($s.name) (SKILL.md does not identify as this skill - left in place)")
        Write-Act "kept        : $dst (SKILL.md does not identify as '$($s.name)')"
        continue
    }
    Remove-Item -LiteralPath $dst -Recurse -Force
    $RemovedSkills.Add($s.name)
    Write-Act "removed     : $dst"
}

# ---- routing block
$RoutingRemoved = 'no block was present'
if ($RoutingAction -eq 'remove') {
    $existing = Get-ByteText ([System.IO.File]::ReadAllBytes($InstructionFile))
    $bOff = $existing.IndexOf($script:MarkerBegin)
    $eOff = $existing.IndexOf($script:MarkerEnd, $bOff)
    $regionEnd = $eOff + $script:MarkerEnd.Length
    $newText = $existing.Substring(0, $bOff) + $existing.Substring($regionEnd)
    [System.IO.File]::WriteAllBytes($InstructionFile, (Set-ByteText $newText))
    if ($newText.Length -eq 0) {
        $RoutingRemoved = 'yes (the file is now empty and was left in place, not deleted)'
        Write-Act "routing     : removed the block; the file is now empty and was kept"
    } else {
        $RoutingRemoved = 'yes'
        Write-Act "routing     : removed the block from $InstructionFile"
    }
} else {
    Write-Act 'routing     : no pack block found - nothing removed'
}

$GatesRemoved = 'not requested'
if ($Target -ne 'claude') {
    $GatesRemoved = 'skipped - gates are implemented for Claude Code only'
    Write-Warn 'Gates are implemented for Claude Code only; nothing to remove.'
} elseif (-not (Test-Path -LiteralPath $SettingsFile -PathType Leaf)) {
    $GatesRemoved = "no settings file at $SettingsFile"
} else {
    $merge = Merge-Settings -SettingsPath $SettingsFile -GatesJsonPath '' -GatesDirectory $GatesDir -PackRoot $Root -Mode 'remove'
    if ($merge.Error) {
        $GatesRemoved = "failed - $($merge.Error)"
        Write-Warn "Could not remove the gate entries: $($merge.Error)"
    } else {
        $GatesRemoved = "yes ($($merge.Removed) pack entries removed from $SettingsFile)"
        Write-Act "gates       : removed $($merge.Removed) pack entries from $SettingsFile"
    }
}

# ----------------------------------------------------------------- receipt

Write-Hdr 'Receipt'
Write-Say "Pack              : $PackName $PackVersion"
Write-Say "Target            : $Target"
Write-Say "Scope             : $Scope"
Write-Say "Skills directory  : $SkillsDir"
Write-Say "Instruction file  : $InstructionFile"
Write-Say "Routing block     : $RoutingRemoved"
Write-Say "Gates             : $GatesRemoved"
Write-Say 'Skills removed    :'
if ($RemovedSkills.Count -gt 0) { foreach ($r in $RemovedSkills) { Write-Say "  $r" } } else { Write-Say '  (none)' }
Write-Say 'Skills left in place:'
if ($KeptSkills.Count -gt 0) { foreach ($r in $KeptSkills) { Write-Say "  $r" } } else { Write-Say '  (none)' }

Write-Hdr 'Backups (not deleted - restore from these by hand)'
$foundBackup = $false
foreach ($dir in @($SkillsDir, (Split-Path -Parent $InstructionFile))) {
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { continue }
    foreach ($b in @(Get-ChildItem -LiteralPath $dir -Filter '*.bak-*' -File -ErrorAction SilentlyContinue)) {
        Write-Say "  $($b.FullName)"
        $foundBackup = $true
    }
}
if (-not $foundBackup) { Write-Say '  (none found)' }

Write-Hdr 'Verdict'
Write-Say 'Uninstall         : COMPLETE'
exit 0
