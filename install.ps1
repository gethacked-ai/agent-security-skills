# Agent Security Skills - installer (Windows / PowerShell 5.1+).
#
# Installs the pack's skills into an agent's skill directory and merges the
# pack's routing block into that agent's instruction file.
#
# Safety contract:
#   * the only paths ever written are the resolved skills directory, the
#     resolved instruction file, the settings file (only with -Gates) and the
#     timestamped backups next to them;
#   * no package is installed, no network connection is opened, no build or
#     test command of the host project is run, no git remote is touched;
#   * the user's own instruction bytes are never rewritten - only the region
#     between the pack markers is replaced.
#
# Usage:
#   install.ps1 [-Target claude|agents|gemini|copilot] [-Scope personal|project]
#               [-Root <pack root>] [-Gates] [-DryRun] [-Yes] [-Uninstall]
#               [-AllowRoot] [-Help]
#
# The long option names (--target, --scope, ...) and the short PowerShell
# names (-Target, -Scope, ...) are both accepted.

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
Agent Security Skills - installer

Usage:
  install.ps1 [options]

Options:
  --target <claude|agents|gemini|copilot>  Agent family to install for.
                                            Default: auto-detect.
  --scope <personal|project>               personal = the user's home agent
                                            directory; project = the current
                                            repository.
                                            Default: personal for claude,
                                            project for the others.
  --root <path>                             Pack root (contains manifest.json).
                                            Default: the directory of this
                                            script.
  --gates                                  Also install and register the
                                            enforcement gates (Claude Code
                                            only). Default: off.
  --dry-run                                Print every action, change nothing.
  --yes, -y                                Do not prompt.
  --uninstall                              Delegate to uninstall.ps1.
  --allow-root                             Permit running as root.
  --help, -h                               Show this help.

Everything the installer writes is listed in the receipt at the end.
'@
}

# ------------------------------------------------------------------ options

$Target = ''
$Scope = ''
$Root = ''
$Gates = $false
$DryRun = $false
$Yes = $false
$Uninstall = $false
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
        '^--?uninstall$'        { $Uninstall = $true; $i++; continue }
        '^--?allow-root$'       { $AllowRoot = $true; $i++; continue }
        '^--?help$'             { Show-Usage; exit 0 }
        default                { Stop-WithError "unknown argument: $a (try --help)" }
    }
}

if (($env:USERNAME -eq 'root' -or $env:USER -eq 'root') -and -not $AllowRoot) {
    Stop-WithError @'
refusing to run as root: an installer run as root would write files with root
ownership into the user's home. Re-run as the owner, or pass --allow-root if
you know that is what you want.
'@
}

if ([string]::IsNullOrWhiteSpace($Root)) { $Root = $ScriptDir }
if (-not (Test-Path -LiteralPath $Root -PathType Container)) { Stop-WithError "pack root not found: $Root" }
$Root = (Resolve-Path -LiteralPath $Root).Path
$Root = ConvertTo-CanonicalPath $Root

if ($Uninstall) {
    $uninstaller = Join-Path $ScriptDir 'uninstall.ps1'
    if (-not (Test-Path -LiteralPath $uninstaller -PathType Leaf)) {
        Stop-WithError "uninstaller not found next to this script: $uninstaller"
    }
    $pass = @('--root', $Root)
    if ($Target) { $pass += @('--target', $Target) }
    if ($Scope) { $pass += @('--scope', $Scope) }
    if ($Gates) { $pass += '--gates' }
    if ($DryRun) { $pass += '--dry-run' }
    if ($Yes) { $pass += '--yes' }
    if ($AllowRoot) { $pass += '--allow-root' }
    & $uninstaller @pass
    exit $LASTEXITCODE
}

# -------------------------------------------------------------- environment

if ($env:HOME) { $HomeDir = $env:HOME }
elseif ($env:USERPROFILE) { $HomeDir = $env:USERPROFILE }
else { $HomeDir = [Environment]::GetFolderPath('UserProfile') }
$HomeDir = ConvertTo-CanonicalPath $HomeDir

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

$VerifierMeta = Get-Prop $Manifest 'verifier'
$VerifierRel = Get-Prop $VerifierMeta 'windows'
if (-not $VerifierRel) { $VerifierRel = 'verify.ps1' }
$Verifier = Resolve-Against $Root $VerifierRel

$SkillsMeta = @(Get-Prop $Manifest 'skills')
if ($SkillsMeta.Count -eq 0) { Stop-WithError 'manifest lists no skills' }

$RoutingMeta = Get-Prop $Manifest 'routing'

# ----------------------------------------------------------- target resolve

$script:DetectReason = ''
if ([string]::IsNullOrWhiteSpace($Target)) {
    $Target = Detect-Target 'Which agent family should this pack target? [claude/agents/gemini/copilot]'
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
else { $SettingsFile = ConvertTo-CanonicalPath (Join-Path $SettingsBase '.claude/settings.json') }

$RoutingRel = Get-RouteField $Target 'file'
if (-not $RoutingRel) { Stop-WithError "manifest has no routing.$Target.file" }
$RoutingTemplate = Resolve-Against $Root $RoutingRel
if (-not (Test-Path -LiteralPath $RoutingTemplate -PathType Leaf)) {
    Stop-WithError "routing template not found: $RoutingTemplate"
}

# ----------------------------------------------------------------- the plan

$Timestamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$Backups = New-Object System.Collections.Generic.List[string]

$TemplateText = Get-ByteText ([System.IO.File]::ReadAllBytes($RoutingTemplate))
$BeginCount = ([regex]::Matches($TemplateText, [regex]::Escape($script:MarkerBegin))).Count
$EndCount = ([regex]::Matches($TemplateText, [regex]::Escape($script:MarkerEnd))).Count
if ($BeginCount -ne 1) { Stop-WithError "routing template $RoutingTemplate must contain the begin marker exactly once (found $BeginCount)" }
if ($EndCount -ne 1) { Stop-WithError "routing template $RoutingTemplate must contain the end marker exactly once (found $EndCount)" }
if ($TemplateText.IndexOf($script:MarkerEnd) -lt $TemplateText.IndexOf($script:MarkerBegin)) {
    Stop-WithError "routing template $RoutingTemplate has the end marker before the begin marker"
}

# Keep the installed block's version line in step with the manifest.
$BlockFull = $TemplateText
if ($BlockFull -match '<!--\s*pack-version:') {
    $BlockFull = [regex]::Replace($BlockFull, '<!--\s*pack-version:[^>]*-->', "<!-- pack-version: $PackVersion -->")
}
$BlockCore = $BlockFull.TrimEnd("`r", "`n")

$RoutingAction = 'append'
if (-not (Test-Path -LiteralPath $InstructionFile -PathType Leaf)) {
    $RoutingAction = 'create'
} elseif (Test-Path -LiteralPath $InstructionFile -PathType Container) {
    Stop-WithError "instruction file path is a directory: $InstructionFile"
} else {
    $existingText = Get-ByteText ([System.IO.File]::ReadAllBytes($InstructionFile))
    $nBegin = Get-OccurrenceCount $existingText $script:MarkerBegin
    $nEnd = Get-OccurrenceCount $existingText $script:MarkerEnd
    if ($nBegin -gt 1) {
        Stop-WithError @"
the instruction file $InstructionFile contains $nBegin begin markers.
A previous run duplicated the routing block; the installer will not guess which
copy to replace. Remove the extra copies by hand and re-run.
"@
    }
    if ($nBegin -eq 1) {
        if ($nEnd -lt 1) {
            Stop-WithError "the instruction file $InstructionFile has a begin marker but no end marker; refusing to guess where the block ends."
        }
        $bOff = $existingText.IndexOf($script:MarkerBegin)
        $eOff = $existingText.IndexOf($script:MarkerEnd, $bOff)
        $region = $existingText.Substring($bOff, ($eOff + $script:MarkerEnd.Length) - $bOff)
        if ($region -ceq $BlockCore) { $RoutingAction = 'unchanged' } else { $RoutingAction = 'update' }
    }
}

$RoutingStatus = switch ($RoutingAction) {
    'create' { 'created (file did not exist)' }
    'append' { 'appended' }
    'update' { 'updated in place' }
    'unchanged' { 'unchanged (already current)' }
}

# ---------------------------------------------------------------- dry run

if ($DryRun) {
    Write-Hdr 'DRY RUN - nothing will be changed'
    Write-Say "Pack        : $PackName $PackVersion"
    Write-Say "Root        : $Root"
    Write-Say "Target      : $Target ($script:DetectReason)"
    Write-Say "Scope       : $Scope"
    Write-Say "Skills dir  : $SkillsDir"
    Write-Say "Instruction : $InstructionFile"
    Write-Say ("Gates       : " + $(if ($Gates) { 'requested' } else { 'not requested' }))
    Write-Hdr 'Actions'
    Write-Say "create directory  $SkillsDir (if missing)"
    foreach ($s in $SkillsMeta) {
        Write-Say ("copy skill        " + $s.name + "  ->  " + (Join-Path $SkillsDir $s.name) + "  (replaces the directory as a unit)")
    }
    Write-Say "merge routing     $RoutingAction  ->  $InstructionFile"
    if ($RoutingAction -in @('append', 'update')) { Write-Say "backup            $InstructionFile.bak-$Timestamp" }
    if ($Gates) {
        if ($Target -eq 'claude') { Write-Say "register gates    merge pack hooks into $SettingsFile (backup $SettingsFile.bak-$Timestamp)" }
        else { Write-Say 'register gates    SKIPPED - gates are implemented for Claude Code only' }
    }
    Write-Say "verify            run the pack verifier for target $Target"
    Write-Hdr 'Dry run complete - no file was created, changed or deleted'
    exit 0
}

# --------------------------------------------------------------- confirmation

if (-not $Yes) {
    Write-Hdr 'Plan'
    Write-Say "Pack        : $PackName $PackVersion"
    Write-Say "Target      : $Target"
    Write-Say "Scope       : $Scope"
    Write-Say "Skills dir  : $SkillsDir"
    Write-Say "Instruction : $InstructionFile"
    Write-Say "Routing     : $RoutingStatus"
    if ($ScopeNote) { Write-Say "Note        : $ScopeNote" }
    $reply = ''
    try { $reply = Read-Host 'Proceed? [y/N]' } catch { $reply = '' }
    if ($reply -notmatch '^(y|yes)$') { Write-Say 'Aborted - nothing was changed.'; exit 0 }
}

# ------------------------------------------------------------------ install

Write-Hdr "Installing $PackName $PackVersion"
Write-Act "target      : $Target"
Write-Act "scope       : $Scope"
Write-Act "skills dir  : $SkillsDir"
Write-Act "instruction : $InstructionFile"
if ($ScopeNote) { Write-Warn $ScopeNote }

if (-not (Test-Path -LiteralPath $SkillsDir -PathType Container)) {
    New-Item -ItemType Directory -Path $SkillsDir -Force | Out-Null
}

foreach ($s in $SkillsMeta) {
    $src = Join-Path $Root $s.dir
    $dst = Join-Path $SkillsDir $s.name
    if (-not (Test-Path -LiteralPath $src -PathType Container)) {
        Stop-WithError "skill source directory missing: $src"
    }
    if (Test-Path -LiteralPath $dst) {
        Remove-Item -LiteralPath $dst -Recurse -Force
    }
    Copy-Item -LiteralPath $src -Destination $dst -Recurse -Force
    Write-Act "skill       : $($s.name) -> $dst"
}

# ---- routing merge
switch ($RoutingAction) {
    'create' {
        $parent = Split-Path -Parent $InstructionFile
        if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
            New-Item -ItemType Directory -Path $parent -Force | Out-Null
        }
        [System.IO.File]::WriteAllBytes($InstructionFile, (Set-ByteText $BlockFull))
        Write-Act "routing     : created $InstructionFile"
    }
    'append' {
        $parent = Split-Path -Parent $InstructionFile
        if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
            New-Item -ItemType Directory -Path $parent -Force | Out-Null
        }
        $bak = "$InstructionFile.bak-$Timestamp"
        Copy-Item -LiteralPath $InstructionFile -Destination $bak -Force
        $Backups.Add($bak)
        $existing = Get-ByteText ([System.IO.File]::ReadAllBytes($InstructionFile))
        $sep = "`n"
        if (-not $existing.EndsWith("`n")) { $sep = "`n`n" }
        if ([string]::IsNullOrEmpty($existing)) {
            $newText = $BlockFull
        } else {
            $newText = $existing + $sep + $BlockFull
        }
        [System.IO.File]::WriteAllBytes($InstructionFile, (Set-ByteText $newText))
        Write-Act "routing     : appended block to $InstructionFile"
        Write-Act "backup      : $bak"
    }
    'update' {
        $bak = "$InstructionFile.bak-$Timestamp"
        Copy-Item -LiteralPath $InstructionFile -Destination $bak -Force
        $Backups.Add($bak)
        $existing = Get-ByteText ([System.IO.File]::ReadAllBytes($InstructionFile))
        $bOff = $existing.IndexOf($script:MarkerBegin)
        $eOff = $existing.IndexOf($script:MarkerEnd, $bOff)
        $regionEnd = $eOff + $script:MarkerEnd.Length
        $newText = $existing.Substring(0, $bOff) + $BlockCore + $existing.Substring($regionEnd)
        [System.IO.File]::WriteAllBytes($InstructionFile, (Set-ByteText $newText))
        Write-Act "routing     : updated block in $InstructionFile"
        Write-Act "backup      : $bak"
    }
    'unchanged' {
        Write-Act "routing     : unchanged in $InstructionFile"
    }
}

# ------------------------------------------------------------------- gates

# The verdict is set before the gates run so that a gate registration failure
# is not overwritten by the verification step below.
$Verdict = 'PASS'
$VerifierVerdict = 'PASS'
$GatesFailed = $false
$GatesReason = ''
$FailedChecks = ''

if ($Gates) {
    Write-Hdr 'Gates'
}
$gateResult = Register-Gates -Enabled $Gates -Target $Target -GatesJson $GatesJson `
    -GatesDirectory $GatesDir -SettingsFile $SettingsFile -Root $Root -Timestamp $Timestamp
foreach ($gateMessage in $gateResult.Messages) { Write-Act $gateMessage }
$GatesStatus = $gateResult.Status
if ($gateResult.Backup) { $Backups.Add($gateResult.Backup) }
if ($gateResult.Error) {
    $FailedChecks += "gates: $($gateResult.Error)`n"
    $GatesFailed = $true
    $GatesReason = $gateResult.Error
}

# ------------------------------------------------------------------ verify

Write-Hdr 'Verification'
if (Test-Path -LiteralPath $Verifier -PathType Leaf) {
    $vout = ''
    $vrc = 0
    try {
        $vout = (& $Verifier --target $Target --skills-dir $SkillsDir --instruction-file $InstructionFile 2>&1 | Out-String)
        $vrc = $LASTEXITCODE
        if ($null -eq $vrc) { $vrc = 0 }
    } catch {
        $vout = $_.Exception.Message
        $vrc = 1
    }
    Write-Say $vout.TrimEnd()
    if ($vrc -ne 0 -or $vout -match 'VERDICT:\s*FAIL') {
        $VerifierVerdict = 'FAIL'
        $FailedChecks += "pack verifier ($VerifierRel) exited $vrc`n"
    }
} else {
    Write-Say 'The pack has no verify.ps1; running the installer built-in checks.'
    $builtinFail = $false
    $present = 0
    foreach ($s in $SkillsMeta) {
        if (Test-Path -LiteralPath (Join-Path $SkillsDir (Join-Path $s.name 'SKILL.md')) -PathType Leaf) { $present++ } else { $builtinFail = $true }
    }
    Write-Say "  skills present : $present / $($SkillsMeta.Count)"
    if (-not $builtinFail) { Write-Say '  PASS  every manifest skill is present' } else { Write-Say '  FAIL  some skills are missing' }
    $text = ''
    if (Test-Path -LiteralPath $InstructionFile -PathType Leaf) {
        $text = Get-ByteText ([System.IO.File]::ReadAllBytes($InstructionFile))
    }
    $nb = Get-OccurrenceCount $text $script:MarkerBegin
    $ne = Get-OccurrenceCount $text $script:MarkerEnd
    if ($nb -eq 1 -and $ne -eq 1) { Write-Say '  PASS  routing block present exactly once' }
    else { Write-Say "  FAIL  routing block markers begin=$nb end=$ne"; $builtinFail = $true }
    if ($builtinFail) { $VerifierVerdict = 'FAIL'; $FailedChecks += "built-in checks`n" }
}

# The overall verdict is decided once, here: a gates failure must not be
# overwritten by a passing verifier, and a passing verifier must not hide a
# gates failure.
if ($GatesFailed -or $VerifierVerdict -eq 'FAIL') { $Verdict = 'FAIL' }

# ----------------------------------------------------------------- receipt

Write-Hdr 'Receipt'
Write-Say "Pack              : $PackName $PackVersion"
Write-Say "Target            : $Target"
Write-Say "Scope             : $Scope"
Write-Say "Skills directory  : $SkillsDir"
Write-Say "Instruction file  : $InstructionFile"
Write-Say "Routing block     : $RoutingStatus"
Write-Say "Gates             : $GatesStatus"
Write-Say 'Backups           :'
if ($Backups.Count -gt 0) { foreach ($b in $Backups) { Write-Say "  $b" } }
else { Write-Say '  (none - no file needed a backup)' }

Write-Hdr 'Skills'
Write-Say ("   {0,-32} {1,-10} {2}" -f 'SKILL', 'VERSION', 'AT DESTINATION')
foreach ($s in $SkillsMeta) {
    $state = 'MISSING'
    if (Test-Path -LiteralPath (Join-Path $SkillsDir (Join-Path $s.name 'SKILL.md')) -PathType Leaf) { $state = 'present' }
    Write-Say ("   {0,-32} {1,-10} {2}" -f $s.name, $s.version, $state)
}

Write-Hdr 'Verdict'
if ($VerifierVerdict -eq 'FAIL') { Write-Say 'Verifier verdict  : FAIL' } else { Write-Say 'Verifier verdict  : PASS' }
if ($GatesFailed) {
    Write-Say 'Skills and routing: installed'
    Write-Say "Gates             : NOT INSTALLED - $GatesReason"
}
if ($Verdict -eq 'PASS') {
    Write-Say 'Installation      : COMPLETE'
    exit 0
}
Write-Say 'Failing checks    :'
foreach ($c in ($FailedChecks -split "`n")) { if ($c.Trim()) { Write-Say "  - $c" } }
if ($GatesFailed -and $VerifierVerdict -ne 'FAIL') {
    Write-Say 'Installation      : INCOMPLETE - the skills and routing were installed, but the gates are NOT in place'
} else {
    Write-Say 'Installation      : INCOMPLETE'
}
exit 1
