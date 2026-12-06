# Agent Security Skills - installer (Windows / PowerShell 5.1+).
#
# Installs the pack's skills into an agent's skill directory and merges the
# pack's routing block into that agent's instruction file.
#
# Safety contract:
#   * the only paths ever written are the resolved skills directory, the
#     resolved instruction file, the settings file (only with -Gates), the
#     receipt state root and a private temporary directory;
#   * no package is installed, no network connection is opened, no build or
#     test command of the host project is run, no git remote is touched;
#   * the user's own instruction bytes are never rewritten - only the region
#     between the pack markers is replaced;
#   * a skill the pack does not own is never overwritten: every destination
#     is classified before anything is written, and a destination the receipt
#     does not prove the pack owns is refused.
#
# The installer keeps an installation receipt - the proof of what the pack
# owns - in <state-root>/receipts/. The state root is the parent of the
# resolved skills directory with ".agent-security-skills" appended.
#
# Usage:
#   install.ps1 [-Target claude|agents|gemini|copilot] [-Scope personal|project]
#               [-Root <pack root>] [-Gates] [-DryRun] [-Yes] [-Ask]
#               [-ForceLocal] [-ReplaceForeign] [-Uninstall] [-AllowRoot] [-Help]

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
. (Join-Path $LibDir 'settings-merge.ps1')
. (Join-Path $LibDir 'receipt.ps1')
. (Join-Path $LibDir 'txn.ps1')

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
                                            repository. Default: project for
                                            every host.
  --root <path>                             Pack root (contains manifest.json).
                                            Default: the directory of this
                                            script.
  --gates                                  Also install and register the
                                            enforcement gates (Claude Code
                                            only). Default: off.
  --dry-run                                Print every action, change nothing.
  --yes, -y                                Do not prompt.
  --ask                                    Ask before replacing a skill that
                                            an older version of this pack
                                            installed.
  --force-local                            Replace a skill that was changed
                                            locally since the pack installed
                                            it. Without this the user's bytes
                                            are kept and the pack's bytes are
                                            written beside them.
  --replace-foreign                        Replace a skill this pack does not
                                            own. Without this the installer
                                            refuses and writes nothing.
  --uninstall                              Delegate to uninstall.ps1.
  --allow-root                             Permit running as root.
  --help, -h                               Show this help.

Everything the installer writes is listed in the receipt at the end, and
recorded on disk in <state-root>/receipts/.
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
$Ask = $false
$ForceLocal = $false
$ReplaceForeign = $false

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
        '^--?ask$'              { $Ask = $true; $i++; continue }
        '^--?force-local$'      { $ForceLocal = $true; $i++; continue }
        '^--?replace-foreign$'  { $ReplaceForeign = $true; $i++; continue }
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

# The default is project scope for every host: a global install silently
# changes the behaviour of every repository the user opens. Personal scope is
# an explicit choice.
if ([string]::IsNullOrWhiteSpace($Scope)) { $Scope = 'project' }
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

$StateRoot = ConvertTo-CanonicalPath (Get-ReceiptStateRoot $SkillsDir)
$ReceiptFile = ConvertTo-CanonicalPath (Get-ReceiptFilePath $StateRoot $PackName $Target $Scope)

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
$CurrentRegion = ''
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
        $CurrentRegion = $existingText.Substring($bOff, ($eOff + $script:MarkerEnd.Length) - $bOff)
        if ($CurrentRegion -ceq $BlockCore) { $RoutingAction = 'unchanged' } else { $RoutingAction = 'update' }
    }
}

$RoutingStatus = switch ($RoutingAction) {
    'create' { 'created (file did not exist)' }
    'append' { 'appended' }
    'update' { 'updated in place' }
    'unchanged' { 'unchanged (already current)' }
}

# ============================================================== T0 validate

Write-Hdr 'T0 validate'
$SourceManifests = @{}
$Unsafe = @()
foreach ($s in $SkillsMeta) {
    $dir = $s.dir
    if (-not $dir) { $dir = "skills/$($s.name)" }
    $src = Join-Path $Root $dir
    if (-not (Test-Path -LiteralPath $src -PathType Container)) {
        Stop-WithError "skill source directory missing: $src"
    }
    $SourceManifests[$s.name] = @(Get-TreeManifest $src)
    $dst = ConvertTo-CanonicalPath (Join-Path $SkillsDir $s.name)
    $reason = Test-ReceiptDestination $dst $SkillsDir $s.name
    if ($reason) { $Unsafe += "  - $($s.name): $reason" }
}
if ($Unsafe.Count -gt 0) {
    Write-Error ("the installation is refused; nothing was written:`n" + ($Unsafe -join "`n")) -ErrorAction Continue
    exit 1
}
Write-Say "every destination resolves under $SkillsDir"

# ---- SHA256SUMS: the source files are checked against the pack's own
# content manifest. A released artefact carries a manifest that matches; a
# working copy does not, and there a mismatch is reported but not fatal.
if (-not (Test-ReceiptSums $Root $SkillsMeta $SourceManifests)) { exit 1 }


# ================================================================ T1 plan

Write-Hdr 'T1 plan'
$PriorReceipt = Read-PriorReceipt $ReceiptFile
if ($null -ne $PriorReceipt) { Write-Say "prior receipt found: $ReceiptFile" }
else { Write-Say 'no prior receipt: every destination is treated as foreign' }

$Plan = @()
$Refusals = @()
$Degraded = $false
$DegradedList = @()
$UnitId = 0
foreach ($s in $SkillsMeta) {
    $dst = ConvertTo-CanonicalPath (Join-Path $SkillsDir $s.name)
    $class = Get-ReceiptClassification -Name $s.name -Source $SourceManifests[$s.name] -Destination $dst `
        -Ask $Ask -ForceLocal $ForceLocal -ReplaceForeign $ReplaceForeign -Version $PackVersion -Prior $PriorReceipt
    $action = $class.Action
    if ($action -eq 'refuse') {
        if (-not $ReplaceForeign) {
            $Refusals += "  - $dst"
            continue
        }
        $action = 'replace'
        $class.State = 'foreign'
    }
    if ($action -eq 'degrade') {
        $Degraded = $true
        $DegradedList += "  - $dst"
    }
    $UnitId++
    $Plan += [pscustomobject]@{
        uid = $UnitId; action = $action; kind = 'skill'; name = $s.name; version = $s.version
        path = $dst; state = $class.State; before = $class.Before; region = $null
        srcdir = $(if ($s.dir) { $s.dir } else { "skills/$($s.name)" })
        dstmanifest = @(Get-TreeManifest $dst)
        files = @()
    }
    switch ($action) {
        'install' { Write-Act "install      $dst (absent)" }
        'replace' { Write-Act "replace      $dst (state before: $($class.State))" }
        'skip'    { Write-Act "skip         $dst (already identical to $PackVersion)" }
        'degrade' { Write-Act "degraded     $dst (changed locally; the pack's bytes go to <file>.pack-new)" }
    }
}
if ($Refusals.Count -gt 0) {
    Write-Error ("these destinations are not installed by this pack and were not touched:`n" + ($Refusals -join "`n") + "`nThe pack refuses to replace a skill it does not own.`nMove or rename the ones you want to keep, or re-run with --replace-foreign to overwrite them.") -ErrorAction Continue
    exit 1
}

# The instruction unit: what the pack finds there now.
$InstructionFile = ConvertTo-CanonicalPath $InstructionFile
$InstructionName = Split-Path -Leaf $InstructionFile
$InstructionBefore = $null
$InstructionState = 'absent'
if (Test-Path -LiteralPath $InstructionFile -PathType Leaf) {
    $InstructionBefore = Get-Sha256File $InstructionFile
    $InstructionState = 'foreign'
    $priorInstr = Get-PriorUnit $PriorReceipt $InstructionFile
    if ($null -ne $priorInstr) {
        $InstructionState = 'modified'
        $priorRegion = $null
        if ($priorInstr.PSObject.Properties.Name -contains 'region_sha256') { $priorRegion = $priorInstr.region_sha256 }
        if ($priorRegion -and $CurrentRegion -and (Get-Sha256Latin1 $CurrentRegion) -eq $priorRegion) {
            $InstructionState = 'pack'
        }
    }
}
$RegionHash = Get-Sha256Latin1 $BlockCore

# ============================================================== dry run

if ($DryRun) {
    Write-PlanSummary @{
        PackName = $PackName; PackVersion = $PackVersion; Root = $Root; Target = $Target
        DetectReason = $script:DetectReason; Scope = $Scope; SkillsDir = $SkillsDir
        InstructionFile = $InstructionFile; StateRoot = $StateRoot; ReceiptFile = $ReceiptFile
        Gates = $Gates; SettingsFile = $SettingsFile; Plan = $Plan; RoutingAction = $RoutingAction
        Timestamp = $Timestamp
    }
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
    if ($Degraded) { Write-Say ("Note        : " + ($DegradedList -join "`n          ")) }
    $reply = ''
    try { $reply = Read-Host 'Proceed? [y/N]' } catch { $reply = '' }
    if ($reply -notmatch '^(y|yes)$') { Write-Say 'Aborted - nothing was changed.'; exit 0 }
}

# ============================================================== T2 - T6
#
# The transaction lives in lib/txn.ps1: it snapshots, stages, activates,
# verifies and commits, and it restores the previous state when it fails.

# The id of this transaction and the UTC time it started: they are written
# into the receipt and name the snapshot.
$InstallId = (Get-Date).ToUniversalTime().ToString('yyyyMMddTHHmmssZ') + '-' + $PID
$InstallTs = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')

$ctx = @{
    Plan            = $Plan
    SourceManifests = $SourceManifests
    SkillsMeta      = $SkillsMeta
    SkillsDir       = $SkillsDir
    InstructionFile = $InstructionFile
    InstructionName = $InstructionName
    InstructionState = $InstructionState
    InstructionBefore = $InstructionBefore
    RegionHash      = $RegionHash
    SettingsFile    = $SettingsFile
    StateRoot       = $StateRoot
    ReceiptFile     = $ReceiptFile
    PriorReceipt    = $PriorReceipt
    PackName        = $PackName
    PackVersion     = $PackVersion
    Target          = $Target
    Scope           = $Scope
    Gates           = $Gates
    GatesJson       = $GatesJson
    GatesDir        = $GatesDir
    Root            = $Root
    Timestamp       = $Timestamp
    Verifier        = $Verifier
    VerifierRel     = $VerifierRel
    RoutingAction   = $RoutingAction
    BlockFull       = $BlockFull
    BlockCore       = $BlockCore
    Degraded        = $Degraded
    InstallId       = $InstallId
    InstallTs       = $InstallTs
    Backups         = $Backups
}
# The transaction writes its progress to the output stream, so the
# function returns more than its result: the result is the last object.
$txn = @(Invoke-InstallTransaction -Ctx $ctx)
$result = if ($txn.Count -gt 0) { $txn[$txn.Count - 1] } else { $null }
if ($null -eq $result -or -not ($result -is [hashtable])) {
    Stop-WithError 'the install transaction produced no result'
}
$Verdict = $result.Verdict
$VerifierVerdict = $result.VerifierVerdict
$GatesStatus = $result.GatesStatus
$GatesFailed = $result.GatesFailed
$GatesReason = $result.GatesReason
$FailedChecks = $result.FailedChecks
if (-not $result.ReceiptWritten) { exit 1 }


# ----------------------------------------------------------------- receipt
$summary = @{
    Plan = $Plan; PackName = $PackName; PackVersion = $PackVersion; Target = $Target; Scope = $Scope
    SkillsDir = $SkillsDir; InstructionFile = $InstructionFile; RoutingStatus = $RoutingStatus
    GatesStatus = $GatesStatus; ReceiptFile = $ReceiptFile; Backups = $Backups; Degraded = $Degraded
    DegradedList = $DegradedList; VerifierVerdict = $VerifierVerdict; GatesFailed = $GatesFailed
    GatesReason = $GatesReason; Verdict = $Verdict; FailedChecks = $FailedChecks
}
# The summary prints the receipt and returns the verdict. The verdict is
# the last object it produced.
$summaryOut = @(Write-ReceiptSummary $summary)
$summaryVerdict = if ($summaryOut.Count -gt 0) { $summaryOut[$summaryOut.Count - 1] } else { $false }
if ($summaryVerdict -eq $true) { exit 0 }
exit 1
