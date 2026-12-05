<#
.SYNOPSIS
    Post-install self-test for the agent-security-skills pack.

.DESCRIPTION
    Offline by design: it opens no sockets, writes nothing outside a private
    temporary directory, and never prints the contents of an instruction file,
    a settings file or any secret. It prints a receipt the operator can read.

    Exit codes:
      0  every required check passed
      1  at least one required check FAILED
      2  the script could not run (missing manifest, unparseable JSON, bad usage)

    Path model:
      --root            the pack root (default: the directory holding this script)
      project paths     "CLAUDE.md", ".claude/skills" ... resolved against the
                        current working directory (the install target)
      personal paths    "~/.claude/CLAUDE.md" ... resolved against the user home

    Windows PowerShell 5.1 compatible: no modules beyond the built-in ones.
#>

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

# ------------------------------------------------------------- arguments ---

$Target = ''
$Root = ''
$SkillsDirOverride = ''
$InstructionOverride = ''
$SettingsOverride = ''
$JsonOut = $false

function Show-Usage {
    @"
Usage: verify.ps1 --target <claude|agents|gemini|copilot> [options]

  --target <name>            Agent family to verify against (required).
  --root <path>              Pack root. Default: the directory containing this script.
  --skills-dir <path>        Override the installed skills directory to verify.
  --instruction-file <path>  Override the instruction file to verify.
  --settings <path>          Settings JSON to inspect for gates.
  --json                     Emit machine-readable JSON instead of the receipt.
  -h, --help                 Show this help.

Project-relative paths from manifest.routing are resolved against the current
working directory (the install target). Personal ('~') paths resolve against the
user home directory. Exit codes: 0 all required checks passed, 1 a required
check failed, 2 the script could not run.
"@
}

function Stop-Run([string]$Message) {
    Write-Error ("verify.ps1: cannot run: " + $Message) -ErrorAction Continue
    exit 2
}

$argList = @($args)
$i = 0
while ($i -lt $argList.Count) {
    $a = [string]$argList[$i]
    $name = $a
    $value = $null
    $eq = $a.IndexOf('=')
    if ($eq -gt 0 -and $a.StartsWith('-')) {
        $name = $a.Substring(0, $eq)
        $value = $a.Substring($eq + 1)
    }
    switch ($name) {
        '--target'             { if ($null -eq $value) { $i++; if ($i -ge $argList.Count) { Stop-Run '--target needs a value' }; $value = [string]$argList[$i] }; $Target = $value }
        '--root'               { if ($null -eq $value) { $i++; if ($i -ge $argList.Count) { Stop-Run '--root needs a value' }; $value = [string]$argList[$i] }; $Root = $value }
        '--skills-dir'         { if ($null -eq $value) { $i++; if ($i -ge $argList.Count) { Stop-Run '--skills-dir needs a value' }; $value = [string]$argList[$i] }; $SkillsDirOverride = $value }
        '--instruction-file'   { if ($null -eq $value) { $i++; if ($i -ge $argList.Count) { Stop-Run '--instruction-file needs a value' }; $value = [string]$argList[$i] }; $InstructionOverride = $value }
        '--settings'           { if ($null -eq $value) { $i++; if ($i -ge $argList.Count) { Stop-Run '--settings needs a value' }; $value = [string]$argList[$i] }; $SettingsOverride = $value }
        '--json'               { $JsonOut = $true }
        '-h'                   { Show-Usage; exit 0 }
        '--help'               { Show-Usage; exit 0 }
        default                { Stop-Run ("unknown argument '" + $a + "' (try --help)") }
    }
    $i++
}

if ([string]::IsNullOrEmpty($Target)) {
    Show-Usage | Write-Error -ErrorAction Continue
    Stop-Run '--target is required'
}
if (@('claude', 'agents', 'gemini', 'copilot') -notcontains $Target) {
    Stop-Run ("unknown target '" + $Target + "' (expected claude, agents, gemini or copilot)")
}

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
if ([string]::IsNullOrEmpty($Root)) { $Root = $ScriptDir }
# The shared helpers and the check bodies live in lib/ next to this script
# and are located relative to the script, so a freshly cloned pack works
# without installation.
$LibDir = Join-Path $ScriptDir 'lib'
if (-not (Test-Path -LiteralPath $LibDir -PathType Container)) {
    Stop-Run "pack library not found: $LibDir"
}
. (Join-Path $LibDir 'common.ps1')
. (Join-Path $LibDir 'verify-common.ps1')

# Every path the verifier resolves or prints is canonical: a POSIX path
# stays as it is, a Windows path becomes "C:/dir" and a UNC path
# "//server/share". One spelling means a path given in one dialect and a
# path built from a base in another name the same place.
$ScriptDir = ConvertTo-CanonicalPath $ScriptDir
$Base = ConvertTo-CanonicalPath (Get-Location).ProviderPath
$HomeDir = $env:USERPROFILE
if ([string]::IsNullOrEmpty($HomeDir)) { $HomeDir = $HOME }
$HomeDir = ConvertTo-CanonicalPath $HomeDir

if (Test-Path -LiteralPath $Root -PathType Container) {
    $Root = (Resolve-Path -LiteralPath $Root).ProviderPath
} elseif (-not (Test-TargetPathAbsolute $Root)) {
    $Root = Join-Path $Base $Root
}
$Root = ConvertTo-CanonicalPath $Root


# ----------------------------------------------------------- load manifest --

$ManifestPath = Join-Path $Root 'manifest.json'
if (-not (Test-Path -LiteralPath $ManifestPath -PathType Leaf)) { Stop-Run "manifest not found: $ManifestPath" }
$manifestText = Read-TextFile -Path $ManifestPath
try { $manifest = $manifestText | ConvertFrom-Json } catch { Stop-Run "manifest.json is not parseable JSON: $ManifestPath" }
if ($null -eq $manifest) { Stop-Run "manifest.json is not parseable JSON: $ManifestPath" }

$packName = [string]$manifest.pack.name
$packVersion = [string]$manifest.pack.version
if ([string]::IsNullOrEmpty($packName)) { Stop-Run 'manifest.json has no pack.name' }
if ([string]::IsNullOrEmpty($packVersion)) { Stop-Run 'manifest.json has no pack.version' }

$skills = @($manifest.skills)
$rt = $manifest.routing.$Target
if ($null -eq $rt) { Stop-Run "manifest.json has no routing.$Target" }
$rtFile = [string]$rt.file
if ([string]::IsNullOrEmpty($rtFile)) { Stop-Run "manifest.json has no routing.$Target.file" }

$rtFileAbs = Join-Path $Root $rtFile.Replace('/', [System.IO.Path]::DirectorySeparatorChar)

# ------------------------------------------------------------ path set-up --

if (-not [string]::IsNullOrEmpty($InstructionOverride)) {
    $InstructionFile = Resolve-TargetPath -Path $InstructionOverride -BaseDir $Base -HomeRoot $HomeDir
} else {
    $InstructionFile = Resolve-TargetPath -Path ([string]$rt.instruction_file) -BaseDir $Base -HomeRoot $HomeDir
    if (-not (Test-Path -LiteralPath $InstructionFile -PathType Leaf)) {
        $personalInstr = Resolve-TargetPath -Path ([string]$rt.personal_instruction_file) -BaseDir $Base -HomeRoot $HomeDir
        if ($personalInstr -and (Test-Path -LiteralPath $personalInstr -PathType Leaf)) { $InstructionFile = $personalInstr }
    }
}

$ProjectSkillDir = Resolve-TargetPath -Path ([string]$rt.skill_dir) -BaseDir $Base -HomeRoot $HomeDir
$PersonalSkillDir = $null
if (-not [string]::IsNullOrEmpty([string]$rt.personal_skill_dir)) {
    # A personal skill directory is always relative to the user's home, even
    # when the manifest writes it without a leading '~'.
    $pd = [string]$rt.personal_skill_dir
    if ($pd.StartsWith('~/') -or $pd.StartsWith('~\')) { $pd = $pd.Substring(2) }
    $PersonalSkillDir = ConvertTo-CanonicalPath (Join-Path $HomeDir ($pd.Replace('/', [System.IO.Path]::DirectorySeparatorChar)))
}

if (-not [string]::IsNullOrEmpty($SkillsDirOverride)) {
    $SkillsDir = Resolve-TargetPath -Path $SkillsDirOverride -BaseDir $Base -HomeRoot $HomeDir
} elseif (Test-Path -LiteralPath $ProjectSkillDir -PathType Container) {
    $SkillsDir = $ProjectSkillDir
} elseif ($PersonalSkillDir -and (Test-Path -LiteralPath $PersonalSkillDir -PathType Container)) {
    $SkillsDir = $PersonalSkillDir
} else {
    $SkillsDir = $ProjectSkillDir
}

if (-not [string]::IsNullOrEmpty($SettingsOverride)) {
    $SettingsFile = Resolve-TargetPath -Path $SettingsOverride -BaseDir $Base -HomeRoot $HomeDir
} elseif ($Target -eq 'claude') {
    $SettingsFile = Join-Path $Base '.claude'
    $SettingsFile = ConvertTo-CanonicalPath (Join-Path $SettingsFile 'settings.json')
    if (-not (Test-Path -LiteralPath $SettingsFile -PathType Leaf)) {
        $personalSettings = Join-Path $HomeDir '.claude'
        $personalSettings = ConvertTo-CanonicalPath (Join-Path $personalSettings 'settings.json')
        if (Test-Path -LiteralPath $personalSettings -PathType Leaf) { $SettingsFile = $personalSettings }
    }
} else {
    $SettingsFile = $null
}

$BeginMark = '<!-- agent-security-pack:begin -->'
$EndMark = '<!-- agent-security-pack:end -->'
$VersionMark = '<!-- pack-version: ' + $packVersion + ' -->'

. (Join-Path $LibDir 'verify-checks.ps1')


# --------------------------------------------------------------- verdict ---

$nPass = 0; $nFail = 0; $nSkip = 0; $nOptSkip = 0; $requiredFail = $false
foreach ($r in $script:Results) {
    if ($r.id -eq 7) {
        if ($r.status -eq 'SKIP') { $nOptSkip++ }
        continue
    }
    switch ($r.status) {
        'PASS' { $nPass++ }
        'FAIL' { $nFail++; $requiredFail = $true }
        default { $nSkip++ }
    }
}
$result = if ($requiredFail) { 'FAIL' } else { 'PASS' }
$exitCode = if ($requiredFail) { 1 } else { 0 }

if ($JsonOut) {
    $checks = @()
    foreach ($r in $script:Results) {
        $rows = @()
        foreach ($row in ($script:Rows | Where-Object { $_.id -eq $r.id })) {
            $rows += [pscustomobject]@{ status = $row.status; detail = $row.detail }
        }
        $checks += [pscustomobject]@{ id = $r.id; name = $r.name; status = $r.status; summary = $r.summary; rows = $rows }
    }
    $receipt = [pscustomobject]@{
        pack            = $packName
        version         = $packVersion
        target          = $Target
        root            = $Root
        skills_dir      = $SkillsDir
        instruction_file = $InstructionFile
        result          = $result
        exit_code       = $exitCode
        checks          = $checks
    }
    Write-Output ($receipt | ConvertTo-Json -Depth 6)
    exit $exitCode
}

Write-Output ''
Write-Output ("=== $packName $packVersion - post-install self-test ===")
Write-Output ("target        : $Target")
Write-Output ("pack root     : $Root")
Write-Output ("base (cwd)    : $Base")
Write-Output ("skills dir    : $SkillsDir")
Write-Output ("instruction   : $InstructionFile")
if ([string]::IsNullOrEmpty($SettingsFile)) { Write-Output 'settings      : <none>' } else { Write-Output ("settings      : $SettingsFile") }
Write-Output ''
Write-Output ('{0,-4} {1,-24} {2,-6} {3}' -f '#', 'CHECK', 'STATUS', 'SUMMARY')
Write-Output ('{0,-4} {1,-24} {2,-6} {3}' -f '----', '------------------------', '------', '-------')
foreach ($r in $script:Results) {
    Write-Output ('{0,-4} {1,-24} {2,-6} {3}' -f $r.id, $r.name, $r.status, $r.summary)
}
if ($script:Rows.Count -gt 0) {
    Write-Output ''
    Write-Output 'DETAIL'
    foreach ($row in $script:Rows) {
        Write-Output ("  [$($row.status)] $($row.id): $($row.detail)")
    }
}
Write-Output ''
$Em = [char]0x2014
if ($result -eq 'PASS') {
    Write-Output ("PACK $packName $packVersion $Em target: $Target $Em RESULT: PASS ($nPass required checks passed, $nSkip skipped)")
} else {
    Write-Output ("PACK $packName $packVersion $Em target: $Target $Em RESULT: FAIL ($nFail required check(s) failed, $nPass passed, $nSkip skipped)")
}
if ($nOptSkip -gt 0) { Write-Output "note: $nOptSkip optional check skipped (gates are optional and off by default)" }

exit $exitCode
