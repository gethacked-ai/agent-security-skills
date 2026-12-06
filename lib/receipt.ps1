# Installation receipt and conflict classification for the Windows installer.
#
# Dot-sourced, never executed directly. Windows PowerShell 5.1 compatible.
#
# A receipt proves which bytes on disk the pack owns. It lives at
# <state-root>/receipts/<pack-name>-<target>-<scope>.json, where the state
# root is the parent of the resolved skills directory with
# ".agent-security-skills" appended (personal claude: ~/.claude/..., project
# claude: <project>/.claude/...). The schema id is
# "agent-security-skills/install-receipt@1".
#
# The document holds a "history" array: one entry per install or upgrade,
# newest last, capped at the last three. The newest entry is authoritative.
# A history entry is install_id, timestamp (UTC ISO-8601), pack_version,
# status ("complete"), degraded and units. A unit is one thing the pack owns:
# kind ("skill" | "instruction" | "settings"), name, path, state_before
# ("absent" | "foreign" | "pack" | "modified"), sha256_before, files
# ([ { rel, sha256_installed, sha256_before, size } ]) and, for the
# instruction unit, region_sha256.
#
# Two hashes per file, and the difference matters:
#   sha256_installed  what the pack wrote - detects a later user edit
#   sha256_before     what was there before - detects foreign content and
#                     makes a restore possible
# A null sha256_installed means the pack wrote nothing at that path: the user
# bytes were preserved and the pack bytes sit beside them in
# "<rel>.pack-new". An uninstaller must leave such a file alone.

$script:ReceiptSchema = 'agent-security-skills/install-receipt@1'
$script:SnapshotSchema = 'agent-security-skills/install-snapshot@1'
$script:ReceiptHistoryMax = 3
$script:ReceiptSnapshotMaxAgeDays = 7

# ------------------------------------------------------------------ hashing

function Get-Sha256File([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.IO.File]::ReadAllBytes($Path)
        $hash = $sha.ComputeHash($bytes)
        return ([System.BitConverter]::ToString($hash) -replace '-', '').ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

function Get-Sha256Text([string]$Text) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
        $hash = $sha.ComputeHash($bytes)
        return ([System.BitConverter]::ToString($hash) -replace '-', '').ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

# Get-Sha256Latin1 - the hash of the bytes a Latin-1 string stands for. The
# installer reads files byte for byte, so the hash of a region has to be the
# hash of the bytes, not of a re-encoded string.
function Get-Sha256Latin1([string]$Text) {
    if ($null -eq $Text) { return $null }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = $script:Latin1.GetBytes($Text)
        $hash = $sha.ComputeHash($bytes)
        return ([System.BitConverter]::ToString($hash) -replace '-', '').ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

# Get-TreeManifest <dir> - one record per file, sorted by the relative
# path: rel, size, sha256. A missing directory gives an empty list.
function Get-TreeManifest([string]$Dir) {
    $result = @()
    if ([string]::IsNullOrWhiteSpace($Dir)) { return $result }
    if (-not (Test-Path -LiteralPath $Dir -PathType Container)) { return $result }
    $root = (Resolve-Path -LiteralPath $Dir).Path.TrimEnd('\', '/')
    foreach ($f in (Get-ChildItem -LiteralPath $root -Recurse -File -Force)) {
        $rel = $f.FullName.Substring($root.Length).TrimStart('\', '/') -replace '\\', '/'
        $result += [pscustomobject]@{
            rel    = $rel
            size   = [int64]$f.Length
            sha256 = (Get-Sha256File $f.FullName)
        }
    }
    return @($result | Sort-Object -Property rel)
}

# --------------------------------------------------------------- path model

function Get-ReceiptStateRoot([string]$SkillsDir) {
    $parent = Split-Path -Parent $SkillsDir
    return (Join-Path $parent '.agent-security-skills')
}

function Get-ReceiptFilePath([string]$StateRoot, [string]$Pack, [string]$Target, [string]$Scope) {
    $safe = ($Pack -replace '[^A-Za-z0-9._-]', '_')
    $dir = Join-Path $StateRoot 'receipts'
    return (ConvertTo-CanonicalPath (Join-Path $dir "$safe-$Target-$Scope.json"))
}

# ------------------------------------------------------- prior receipt load

# Read-PriorReceipt <file> - the parsed receipt, or $null when there is none.
function Read-PriorReceipt([string]$File) {
    if ([string]::IsNullOrWhiteSpace($File)) { return $null }
    if (-not (Test-Path -LiteralPath $File -PathType Leaf)) { return $null }
    try {
        $text = Get-Content -LiteralPath $File -Raw
        if ([string]::IsNullOrWhiteSpace($text)) { return $null }
        $doc = $text | ConvertFrom-Json
        return $doc
    } catch {
        Write-Warning "the existing receipt $File cannot be parsed; every destination is treated as foreign"
        return $null
    }
}

# Get-PriorUnit <prior> <path> - the newest history entry's unit for a path.
function Get-PriorUnit($Prior, [string]$Path) {
    if ($null -eq $Prior) { return $null }
    if ($null -eq $Prior.history) { return $null }
    $key = Get-PathComparisonKey $Path
    $found = $null
    foreach ($entry in @($Prior.history)) {
        if ($null -eq $entry.units) { continue }
        foreach ($unit in @($entry.units)) {
            if ($null -eq $unit.path) { continue }
            if ((Get-PathComparisonKey $unit.path) -eq $key) { $found = $unit }
        }
    }
    return $found
}

# ------------------------------------------------------------- validation

# Test-ReceiptDestination <destination> <skills-root> <name>
#   $null when the destination is safe to write, otherwise the reason.
function Test-ReceiptDestination([string]$Destination, [string]$Root, [string]$Name) {
    if ([string]::IsNullOrWhiteSpace($Name) -or $Name -eq '.' -or $Name -eq '..' -or $Name -match '[\\/]') {
        return "the skill name `"$Name`" is not a plain directory name"
    }
    $item = Get-Item -LiteralPath $Destination -Force -ErrorAction SilentlyContinue
    if ($null -ne $item) {
        if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            return "$Destination is a symlink; the pack does not write through a symlink"
        }
        if (-not $item.PSIsContainer) {
            return "$Destination is a regular file where the pack installs a directory"
        }
    }
    $rootFull = [System.IO.Path]::GetFullPath($Root).TrimEnd('\', '/')
    $parentFull = [System.IO.Path]::GetFullPath((Split-Path -Parent $Destination)).TrimEnd('\', '/')
    $rk = Get-PathComparisonKey $rootFull
    $pk = Get-PathComparisonKey $parentFull
    if ($pk -ne $rk -and -not $pk.StartsWith($rk + '/')) {
        return "$Destination resolves outside the skills directory $rootFull"
    }
    return $null
}

# ------------------------------------------------------------- the conflict

# Get-ReceiptClassification - the conflict matrix for one destination.
#   Returns an object with Action (install|replace|skip|degrade|refuse),
#   State (absent|foreign|pack|modified) and Before (the unit digest).
function Get-ReceiptClassification {
    param(
        [string]$Name,
        [object[]]$Source,
        [string]$Destination,
        [bool]$Ask = $false,
        [bool]$ForceLocal = $false,
        [bool]$ReplaceForeign = $false,
        [string]$Version = '',
        $Prior = $null
    )
    $dst = @(Get-TreeManifest $Destination)
    $srcMap = @{}
    foreach ($f in @($Source)) { $srcMap[$f.rel] = $f.sha256 }
    $dstMap = @{}
    foreach ($f in $dst) { $dstMap[$f.rel] = $f.sha256 }

    if (-not (Test-Path -LiteralPath $Destination)) {
        return [pscustomobject]@{ Action = 'install'; State = 'absent'; Before = $null }
    }

    $before = Get-Sha256Text (($dst | ForEach-Object { "$($_.rel)`t$($_.size)`t$($_.sha256)" }) -join "`n")
    $prior = Get-PriorUnit $Prior $Destination

    # The destination already holds exactly this version's bytes: there is
    # nothing to write. The receipt still records whether the pack owns it.
    $identical = $true
    foreach ($rel in $srcMap.Keys) {
        if (-not $dstMap.ContainsKey($rel)) { $identical = $false; break }
        if ($dstMap[$rel] -ne $srcMap[$rel]) { $identical = $false; break }
    }
    if ($identical -and $srcMap.Count -eq $dstMap.Count) {
        $state = if ($null -ne $prior) { 'pack' } else { 'foreign' }
        return [pscustomobject]@{ Action = 'skip'; State = $state; Before = $before }
    }

    if ($null -eq $prior) {
        return [pscustomobject]@{ Action = 'refuse'; State = 'foreign'; Before = $before }
    }

    $priorMap = @{}
    if ($null -ne $prior.files) {
        foreach ($f in @($prior.files)) {
            if ($null -ne $f.sha256_installed) { $priorMap[$f.rel] = $f.sha256_installed }
        }
    }
    $same = $true
    foreach ($rel in $priorMap.Keys) {
        if (-not $dstMap.ContainsKey($rel)) { $same = $false; break }
        if ($dstMap[$rel] -ne $priorMap[$rel]) { $same = $false; break }
    }
    if ($same) {
        foreach ($rel in $dstMap.Keys) {
            if (-not $priorMap.ContainsKey($rel)) { $same = $false; break }
        }
    }

    if (-not $same) {
        $action = 'degrade'
        if ($ForceLocal) { $action = 'replace' }
        return [pscustomobject]@{ Action = $action; State = 'modified'; Before = $before }
    }

    $action = 'replace'
    if ($Ask) {
        $reply = ''
        try { $reply = Read-Host "replace $Destination (installed by an older version of this pack) with $Version? [y/N]" } catch { $reply = '' }
        if ($reply -notmatch '^(y|yes)$') {
            return [pscustomobject]@{ Action = 'skip'; State = 'pack'; Before = $before }
        }
    }
    return [pscustomobject]@{ Action = $action; State = 'pack'; Before = $before }
}

# ------------------------------------------------------------- file table

# Get-SkillFileRows <unit-id> <action> <source> <destination> [state]
#   The file rows of one skill unit. A file the pack did not write - the
#   user's bytes, kept because the user changed them - gets a null
#   sha256_installed.
#
#   A skill that was skipped because it already held exactly this
#   version's bytes, and that the receipt does not prove the pack owns,
#   is a second such case: the pack wrote nothing there, so the bytes on
#   disk are the user's and the uninstaller must leave them alone.
function Get-SkillFileRows([int]$UnitId, [string]$Action, [object[]]$Source, [object[]]$Destination, [string]$State = '') {
    $rows = @()
    $dstMap = @{}
    foreach ($f in @($Destination)) { $dstMap[$f.rel] = $f }
    $skip = ($Action -eq 'skip')
    $packWrote = -not ($skip -and $State -eq 'foreign')
    foreach ($f in @($Source)) {
        $installed = if ($packWrote) { $f.sha256 } else { $null }
        $size = $f.size
        if (-not $dstMap.ContainsKey($f.rel)) {
            $rows += [pscustomobject]@{
                rel = $f.rel; sha256_installed = $installed; sha256_before = $null; size = $size
            }
            continue
        }
        $d = $dstMap[$f.rel]
        if ($d.sha256 -eq $f.sha256) {
            # A skipped skill keeps the bytes it has: the receipt has to
            # name the bytes that are on disk, not the ones the pack would
            # write. A replacement the operator declined keeps the bytes of
            # the previous version.
            if ($skip) { $installed = $d.sha256; $size = $d.size }
            $rows += [pscustomobject]@{
                rel = $f.rel; sha256_installed = $installed; sha256_before = $d.sha256; size = $size
            }
            continue
        }
        if ($Action -eq 'degrade') {
            # The user's bytes stay; the pack's bytes go beside them.
            $rows += [pscustomobject]@{
                rel = $f.rel; sha256_installed = $null; sha256_before = $d.sha256; size = $d.size
            }
            $rows += [pscustomobject]@{
                rel = "$($f.rel).pack-new"; sha256_installed = $f.sha256; sha256_before = $null; size = $f.size
            }
        } else {
            if ($skip) { $installed = $d.sha256; $size = $d.size }
            $rows += [pscustomobject]@{
                rel = $f.rel; sha256_installed = $installed; sha256_before = $d.sha256; size = $size
            }
        }
    }
    return $rows
}

# ------------------------------------------------------------ receipt write

# ConvertTo-ReceiptUnit <unit> - the receipt shape of one unit.
function ConvertTo-ReceiptUnit($Unit) {
    $files = @()
    if ($null -ne $Unit.files) {
        foreach ($f in @($Unit.files)) {
            $files += [ordered]@{
                rel             = $f.rel
                sha256_installed = $f.sha256_installed
                sha256_before   = $f.sha256_before
                size            = $f.size
            }
        }
    }
    $u = [ordered]@{
        kind         = $Unit.kind
        name         = $Unit.name
        path         = $Unit.path
        state_before = $Unit.state_before
        sha256_before = $Unit.sha256_before
    }
    if ($Unit.PSObject.Properties.Name -contains 'region_sha256' -and $null -ne $Unit.region_sha256) {
        $u['region_sha256'] = $Unit.region_sha256
    }
    $u['files'] = $files
    return $u
}

# Write-InstallReceipt - writes the receipt atomically.
function Write-InstallReceipt {
    param(
        [string]$StateRoot,
        [string]$ReceiptFile,
        $Prior,
        [object[]]$Units,
        [string]$Pack,
        [string]$PackVersion,
        [string]$Target,
        [string]$Scope,
        [string]$SkillsDir,
        [string]$InstructionFile,
        [string]$Created,
        [string]$Updated,
        [string]$InstallId,
        [string]$Timestamp,
        [bool]$Degraded
    )
    $dir = Split-Path -Parent $ReceiptFile
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $history = @()
    if ($null -ne $Prior -and $null -ne $Prior.history) {
        $old = @($Prior.history)
        if ($old.Count -gt ($script:ReceiptHistoryMax - 1)) {
            $old = @($old[($old.Count - ($script:ReceiptHistoryMax - 1))..($old.Count - 1)])
        }
        foreach ($e in $old) {
            $units = @()
            if ($null -ne $e.units) {
                foreach ($u in @($e.units)) { $units += ConvertTo-ReceiptUnit $u }
            }
            $history += [ordered]@{
                install_id   = $e.install_id
                timestamp    = $e.timestamp
                pack_version = $e.pack_version
                status       = $e.status
                units        = $units
            }
        }
    }
    $newUnits = @()
    foreach ($u in @($Units)) { $newUnits += ConvertTo-ReceiptUnit $u }
    $history += [ordered]@{
        install_id   = $InstallId
        timestamp    = $Timestamp
        pack_version = $PackVersion
        status       = 'complete'
        degraded     = $Degraded
        units        = $newUnits
    }

    $doc = [ordered]@{
        schema           = $script:ReceiptSchema
        pack             = $Pack
        pack_version     = $PackVersion
        target           = $Target
        scope            = $Scope
        state_root       = $StateRoot
        skills_dir       = $SkillsDir
        instruction_file = $InstructionFile
        receipt_file     = $ReceiptFile
        created          = $Created
        updated          = $Updated
        schema_notes     = [ordered]@{
            sha256_installed = 'the hash of the bytes the pack wrote; null when the pack wrote nothing at that path and the user bytes were preserved'
            sha256_before    = 'the hash of the bytes that occupied the path before this install; null when the path did not exist'
            region_sha256    = 'the hash of the routing block region the pack wrote into the instruction file'
            history          = 'one entry per install or upgrade, newest last, the last three are kept; the newest entry is authoritative'
        }
        history          = @($history)
    }
    $json = ($doc | ConvertTo-Json -Depth 12)
    $tmp = "$ReceiptFile.tmp"
    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($tmp, $json, $encoding)
    Move-Item -LiteralPath $tmp -Destination $ReceiptFile -Force
    return $ReceiptFile
}

# ----------------------------------------------------------------- output

# Write-ReceiptSummary - the receipt the operator reads, and the verdict.
#   Returns $true when the installation is complete.
function Write-ReceiptSummary([hashtable]$Ctx) {
    Write-Hdr 'Receipt'
    Write-Say "Pack              : $($Ctx.PackName) $($Ctx.PackVersion)"
    Write-Say "Target            : $($Ctx.Target)"
    Write-Say "Scope             : $($Ctx.Scope)"
    Write-Say "Skills directory  : $($Ctx.SkillsDir)"
    Write-Say "Instruction file  : $($Ctx.InstructionFile)"
    Write-Say "Routing block     : $($Ctx.RoutingStatus)"
    Write-Say "Gates             : $($Ctx.GatesStatus)"
    Write-Say "Receipt file      : $($Ctx.ReceiptFile)"
    Write-Say 'Backups           :'
    if ($Ctx.Backups.Count -gt 0) { foreach ($b in $Ctx.Backups) { Write-Say "  $b" } }
    else { Write-Say '  (none - no file needed a backup)' }
    Write-Hdr 'Skills'
    Write-Say ("   {0,-32} {1,-10} {2,-12} {3}" -f 'SKILL', 'VERSION', 'STATE', 'AT DESTINATION')
    foreach ($p in $Ctx.Plan) {
        $state = 'MISSING'
        if (Test-Path -LiteralPath (Join-Path $p.path 'SKILL.md') -PathType Leaf) { $state = 'present' }
        Write-Say ("   {0,-32} {1,-10} {2,-12} {3}" -f $p.name, $p.version, $p.state, $state)
    }
    if ($Ctx.Degraded) {
        Write-Hdr 'Degraded'
        Write-Say 'These destinations were changed locally since the pack installed them.'
        Write-Say "The user's bytes were kept and the pack's bytes were written beside them:"
        foreach ($d in $Ctx.DegradedList) { Write-Say $d }
        Write-Say 'Review them, then delete the .pack-new files or re-run with --force-local.'
    }
    Write-Hdr 'Verdict'
    if ($Ctx.VerifierVerdict -eq 'FAIL') { Write-Say 'Verifier verdict  : FAIL' } else { Write-Say 'Verifier verdict  : PASS' }
    if ($Ctx.GatesFailed) {
        Write-Say 'Skills and routing: installed'
        Write-Say "Gates             : NOT INSTALLED - $($Ctx.GatesReason)"
    }
    if ($Ctx.Verdict -eq 'PASS') {
        Write-Say 'Installation      : COMPLETE'
        if ($Ctx.Degraded) { Write-Say 'Note              : DEGRADED - see the section above' }
        return $true
    }
    Write-Say 'Failing checks    :'
    foreach ($c in ($Ctx.FailedChecks -split "`n")) { if ($c.Trim()) { Write-Say "  - $c" } }
    if ($Ctx.GatesFailed -and $Ctx.VerifierVerdict -ne 'FAIL') {
        Write-Say 'Installation      : INCOMPLETE - the skills and routing were installed, but the gates are NOT in place'
    } else {
        Write-Say 'Installation      : INCOMPLETE'
    }
    return $false
}

# Write-PlanSummary - the dry run: everything the install would do.
function Write-PlanSummary([hashtable]$Ctx) {
    Write-Hdr 'DRY RUN - nothing will be changed'
    Write-Say "Pack        : $($Ctx.PackName) $($Ctx.PackVersion)"
    Write-Say "Root        : $($Ctx.Root)"
    Write-Say "Target      : $($Ctx.Target) ($($Ctx.DetectReason))"
    Write-Say "Scope       : $($Ctx.Scope)"
    Write-Say "Skills dir  : $($Ctx.SkillsDir)"
    Write-Say "Instruction : $($Ctx.InstructionFile)"
    Write-Say "State root  : $($Ctx.StateRoot)"
    Write-Say "Receipt     : $($Ctx.ReceiptFile)"
    Write-Say ("Gates       : " + $(if ($Ctx.Gates) { 'requested' } else { 'not requested' }))
    Write-Hdr 'Actions'
    Write-Say "create directory  $($Ctx.SkillsDir) (if missing)"
    foreach ($p in $Ctx.Plan) { Write-Say ("$($p.action)  skill $($p.name)  ->  $($p.path)") }
    Write-Say "merge routing     $($Ctx.RoutingAction)  ->  $($Ctx.InstructionFile)"
    if ($Ctx.RoutingAction -in @('append', 'update')) { Write-Say "backup            $($Ctx.InstructionFile).bak-$($Ctx.Timestamp)" }
    if ($Ctx.Gates) {
        if ($Ctx.Target -eq 'claude') { Write-Say "register gates    merge pack hooks into $($Ctx.SettingsFile) (backup $($Ctx.SettingsFile).bak-$($Ctx.Timestamp))" }
        else { Write-Say 'register gates    SKIPPED - gates are implemented for Claude Code only' }
    }
    Write-Say "verify            run the pack verifier for target $($Ctx.Target)"
    Write-Hdr 'Dry run complete - no file was created, changed or deleted'
}

# Test-ReceiptSums <root> <skills> <source manifests>
#   Checks the source files against the pack's own SHA256SUMS.txt. The
#   manifest is authoritative only for a released artefact: a tree that still
#   carries its version control is a working copy, and there the manifest is
#   expected to be out of date until the release regenerates it. Returns
#   $true when the install may go ahead.
function Test-ReceiptSums([string]$Root, [object[]]$Skills, [hashtable]$SourceManifests) {
    $sumsFile = Join-Path $Root 'SHA256SUMS.txt'
    if (-not (Test-Path -LiteralPath $sumsFile -PathType Leaf)) { return $true }
    $want = @{}
    foreach ($line in (Get-Content -LiteralPath $sumsFile)) {
        $parts = $line -split '\s+', 2
        if ($parts.Count -ge 2) {
            $rel = $parts[1] -replace '^\*', ''
            $want[$rel] = $parts[0]
        }
    }
    $ok = 0; $bad = 0; $unlisted = 0
    $mismatched = @()
    foreach ($s in $Skills) {
        $dir = $s.dir
        if (-not $dir) { $dir = "skills/$($s.name)" }
        foreach ($f in @($SourceManifests[$s.name])) {
            $rel = "$dir/$($f.rel)"
            if (-not $want.ContainsKey($rel)) { $unlisted++ }
            elseif ($want[$rel] -ne $f.sha256) { $bad++; $mismatched += $rel }
            else { $ok++ }
        }
    }
    $isRelease = -not (Test-Path -LiteralPath (Join-Path $Root '.git'))
    if ($bad -gt 0 -and $isRelease) {
        Write-Error ("the pack files do not match SHA256SUMS.txt; refusing to install:`n  - " + ($mismatched -join "`n  - ")) -ErrorAction Continue
        return $false
    }
    if ($bad -gt 0) {
        Write-Warning "SHA256SUMS.txt does not match $bad file(s) of this tree; this is a working copy, so the install continues. Regenerate SHA256SUMS.txt before publishing."
    } elseif ($unlisted -gt 0) {
        Write-Warning "$unlisted source file(s) are not listed in SHA256SUMS.txt; they are installed unverified."
    } else {
        Write-Say "SHA256SUMS.txt: $ok source file(s) verified"
    }
    return $true
}
