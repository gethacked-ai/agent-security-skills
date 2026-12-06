# The install transaction for the Windows installer: staging, activation,
# snapshot and restore.
#
# Dot-sourced, never executed directly. Windows PowerShell 5.1 compatible.
#
# The transaction runs in phases and every phase can fail:
#
#   T2 snapshot   the current bytes of every touched unit are copied into
#                 <state-root>/snapshots/<install_id>/ with an index.json
#   T3 stage      the replacement is written into a staging area, hashed and
#                 checked, and only then moved into place
#   T4 activate   the routing block is merged and the gates are registered
#   T5 verify     the pack's own verifier runs
#   T6 commit     the receipt is written atomically and the snapshot is dropped
#
# A failure after T2 restores every unit from the snapshot and no receipt is
# written, so the pack never leaves a half-installed tree behind.

$script:SnapDir = ''
$script:SnapIndex = ''
$script:SnapUnits = @()

# --------------------------------------------------------------- snapshot

function Start-Snapshot([string]$StateRoot, [string]$InstallId) {
    $script:SnapDir = Join-Path (Join-Path $StateRoot 'snapshots') $InstallId
    $script:SnapIndex = Join-Path $script:SnapDir 'index.json'
    $script:SnapUnits = @()
    if (Test-Path -LiteralPath $script:SnapDir) {
        Remove-Item -LiteralPath $script:SnapDir -Recurse -Force
    }
    New-Item -ItemType Directory -Path (Join-Path $script:SnapDir 'units') -Force | Out-Null
}

# Add-SnapshotUnit <kind> <name> <path> <existed>
function Add-SnapshotUnit([string]$Kind, [string]$Name, [string]$Path, [bool]$Existed) {
    $id = $script:SnapUnits.Count + 1
    $rel = "units/$id"
    $target = Join-Path $script:SnapDir $rel
    New-Item -ItemType Directory -Path $target -Force | Out-Null
    if ($Existed) {
        $content = Join-Path $target 'content'
        Copy-Tree $Path $content
        $rel = "$rel/content"
    }
    $script:SnapUnits += [pscustomobject]@{
        unit_id = $id; kind = $Kind; name = $Name; path = $Path
        snapshot_rel = $rel; existed = $Existed
    }
}

# Copy-Tree <source> <destination> - the destination must not exist.
function Copy-Tree([string]$Source, [string]$Destination) {
    if (Test-Path -LiteralPath $Destination) {
        Remove-Item -LiteralPath $Destination -Recurse -Force
    }
    $parent = Split-Path -Parent $Destination
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    Copy-Item -LiteralPath $Source -Destination $Destination -Recurse -Force
}

function Write-SnapshotIndex([string]$InstallId, [string]$Timestamp) {
    $units = @()
    foreach ($u in $script:SnapUnits) {
        $units += [ordered]@{
            unit_id = $u.unit_id; kind = $u.kind; name = $u.name; path = $u.path
            snapshot_rel = $u.snapshot_rel; existed = $u.existed
        }
    }
    $doc = [ordered]@{
        schema     = $script:SnapshotSchema
        install_id = $InstallId
        timestamp  = $Timestamp
        units      = @($units)
    }
    $json = ($doc | ConvertTo-Json -Depth 8)
    $tmp = "$($script:SnapIndex).tmp"
    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($tmp, $json, $encoding)
    Move-Item -LiteralPath $tmp -Destination $script:SnapIndex -Force
}

# Restore-Snapshot - put every unit back the way it was.
function Restore-Snapshot {
    if ([string]::IsNullOrWhiteSpace($script:SnapIndex)) { return $false }
    if (-not (Test-Path -LiteralPath $script:SnapIndex -PathType Leaf)) { return $false }
    $doc = Get-Content -LiteralPath $script:SnapIndex -Raw | ConvertFrom-Json
    $ok = $true
    foreach ($u in @($doc.units)) {
        try {
            if ($u.existed) {
                $src = Join-Path $script:SnapDir $u.snapshot_rel
                if (-not (Test-Path -LiteralPath $src)) { $ok = $false; continue }
                if (Test-Path -LiteralPath $u.path) {
                    Remove-Item -LiteralPath $u.path -Recurse -Force
                }
                $parent = Split-Path -Parent $u.path
                if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
                    New-Item -ItemType Directory -Path $parent -Force | Out-Null
                }
                Copy-Item -LiteralPath $src -Destination $u.path -Recurse -Force
            } else {
                if (Test-Path -LiteralPath $u.path) {
                    Remove-Item -LiteralPath $u.path -Recurse -Force
                }
            }
        } catch {
            $ok = $false
        }
    }
    return $ok
}

# Remove-StaleSnapshots <state-root> - drop snapshots older than a week.
function Remove-StaleSnapshots([string]$StateRoot) {
    foreach ($name in @('snapshots', 'tmp')) {
        $dir = Join-Path $StateRoot $name
        if (-not (Test-Path -LiteralPath $dir -PathType Container)) { continue }
        $cutoff = (Get-Date).AddDays(-$script:ReceiptSnapshotMaxAgeDays)
        foreach ($d in @(Get-ChildItem -LiteralPath $dir -Directory -Force)) {
            if ($d.LastWriteTime -lt $cutoff) {
                Remove-Item -LiteralPath $d.FullName -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

# ---------------------------------------------------------------- staging

# Stage-Skill <unit-id> <name> <action> <source> <destination> <source-dir> <stage-root>
#   Writes the replacement into the staging area and checks it.
#   The destination is the tree as it was BEFORE this install: it is what
#   decides whether a file was changed by the user.
function Stage-Skill {
    param(
        [int]$UnitId,
        [string]$Name,
        [string]$Action,
        [object[]]$Source,
        [object[]]$Destination,
        [string]$SourceDir,
        [string]$StageRoot
    )
    $stage = Join-Path (Join-Path $StageRoot 'stage') $UnitId
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
    New-Item -ItemType Directory -Path $stage -Force | Out-Null
    if ($Action -eq 'degrade') {
        $dstMap = @{}
        foreach ($f in @($Destination)) { $dstMap[$f.rel] = $f.sha256 }
        $conflicts = @()
        foreach ($f in @($Source)) {
            if (-not $dstMap.ContainsKey($f.rel) -or $dstMap[$f.rel] -ne $f.sha256) {
                $conflicts += $f.rel
            }
        }
        $conflictFile = Join-Path $stage 'conflict.txt'
        $encoding = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllLines($conflictFile, [string[]]$conflicts, $encoding)
        foreach ($rel in $conflicts) {
            $from = Join-Path $SourceDir ($rel -replace '/', '\')
            $to = Join-Path $stage ($rel -replace '/', '\')
            $parent = Split-Path -Parent $to
            if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
                New-Item -ItemType Directory -Path $parent -Force | Out-Null
            }
            Copy-Item -LiteralPath $from -Destination $to -Force
        }
        return $stage
    }
    $content = Join-Path $stage 'content'
    Copy-Tree $SourceDir $content
    $staged = @(Get-TreeManifest $content)
    $srcMap = @{}; foreach ($f in @($Source)) { $srcMap[$f.rel] = $f.sha256 }
    $dstMap = @{}; foreach ($f in $staged) { $dstMap[$f.rel] = $f.sha256 }
    if ($srcMap.Count -ne $dstMap.Count) {
        Stop-WithError "the staged copy of $Name does not match the source; aborting before anything is replaced"
    }
    foreach ($rel in $srcMap.Keys) {
        if (-not $dstMap.ContainsKey($rel) -or $dstMap[$rel] -ne $srcMap[$rel]) {
            Stop-WithError "the staged copy of $Name does not match the source; aborting before anything is replaced"
        }
    }
    return $stage
}

# Activate-Skill <unit-id> <name> <action> <path> <stage-root> <old-root>
#   Moves the staged content into place.
function Activate-Skill {
    param(
        [int]$UnitId,
        [string]$Name,
        [string]$Action,
        [string]$Path,
        [string]$StageRoot,
        [string]$OldRoot
    )
    $stage = Join-Path (Join-Path $StageRoot 'stage') $UnitId
    if ($Action -eq 'degrade') {
        $conflictFile = Join-Path $stage 'conflict.txt'
        $conflicts = @()
        if (Test-Path -LiteralPath $conflictFile -PathType Leaf) {
            $conflicts = @(Get-Content -LiteralPath $conflictFile | Where-Object { $_ -ne '' })
        }
        foreach ($rel in $conflicts) {
            $from = Join-Path $stage ($rel -replace '/', '\')
            $target = Join-Path $Path ($rel -replace '/', '\')
            $parent = Split-Path -Parent $target
            if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
                New-Item -ItemType Directory -Path $parent -Force | Out-Null
            }
            if (Test-Path -LiteralPath $target -PathType Leaf) {
                Copy-Item -LiteralPath $from -Destination "$target.pack-new" -Force
                Write-Act "degraded    : $target.pack-new (your $target was kept)"
            } else {
                Copy-Item -LiteralPath $from -Destination $target -Force
                Write-Act "degraded    : $target was missing and was installed"
            }
        }
        return
    }
    $content = Join-Path $stage 'content'
    if (Test-Path -LiteralPath $Path) {
        $oldDir = Join-Path $OldRoot $UnitId
        New-Item -ItemType Directory -Path $oldDir -Force | Out-Null
        Move-Item -LiteralPath $Path -Destination (Join-Path $oldDir 'content') -Force
    }
    $parent = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    Move-Item -LiteralPath $content -Destination $Path -Force
    Write-Act "skill       : $Name -> $Path ($Action)"
}

# ------------------------------------------------------- the whole install

# Invoke-InstallTransaction - T2 to T6.
#   The context carries everything the transaction needs; the result carries
#   the verdict. A failure after T2 restores every unit from the snapshot and
#   no receipt is written.
function Invoke-InstallTransaction([hashtable]$Ctx) {
    $Plan = $Ctx.Plan
    $SkillsDir = $Ctx.SkillsDir
    $InstructionFile = $Ctx.InstructionFile
    $SettingsFile = $Ctx.SettingsFile
    $StateRoot = $Ctx.StateRoot
    $TxnOpen = $false
    $TxnStep = 'T2'
    $Verdict = 'PASS'
    $VerifierVerdict = 'PASS'
    $GatesFailed = $false
    $GatesReason = ''
    $GatesStatus = 'not requested'
    $FailedChecks = ''

    try {
        Write-Act 'T2 snapshot'
        New-Item -ItemType Directory -Path $StateRoot -Force | Out-Null
        Remove-StaleSnapshots $StateRoot
        Start-Snapshot $StateRoot $Ctx.InstallId
        $TxnOpen = $true
        if (-not (Test-Path -LiteralPath $SkillsDir -PathType Container)) {
            New-Item -ItemType Directory -Path $SkillsDir -Force | Out-Null
        }
        foreach ($p in $Plan) {
            if ($p.action -eq 'skip') { continue }
            Add-SnapshotUnit 'skill' $p.name $p.path (Test-Path -LiteralPath $p.path)
        }
        Add-SnapshotUnit 'instruction' $Ctx.InstructionName $InstructionFile (Test-Path -LiteralPath $InstructionFile -PathType Leaf)
        if ($Ctx.Gates -and $Ctx.Target -eq 'claude') {
            Add-SnapshotUnit 'settings' (Split-Path -Leaf $SettingsFile) (ConvertTo-CanonicalPath $SettingsFile) `
                (Test-Path -LiteralPath $SettingsFile -PathType Leaf)
        }
        Write-SnapshotIndex $Ctx.InstallId $Ctx.InstallTs
        Write-Act "snapshot    : $($script:SnapDir)"

        # ============================================================ T3 stage
        $TxnStep = 'T3'
        Write-Act 'T3 stage'
        $StageRoot = Join-Path (Join-Path $StateRoot 'tmp') $Ctx.InstallId
        New-Item -ItemType Directory -Path (Join-Path $StageRoot 'stage') -Force | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $StageRoot 'old') -Force | Out-Null
        foreach ($p in $Plan) {
            if ($p.action -eq 'skip') { continue }
            $src = Join-Path $Ctx.Root $p.srcdir
            Stage-Skill -UnitId $p.uid -Name $p.name -Action $p.action -Source $Ctx.SourceManifests[$p.name] `
                -SourceDir $src -StageRoot $StageRoot | Out-Null
        }
        foreach ($p in $Plan) {
            if ($p.action -eq 'skip') { continue }
            Activate-Skill -UnitId $p.uid -Name $p.name -Action $p.action -Path $p.path `
                -StageRoot $StageRoot -OldRoot (Join-Path $StageRoot 'old')
        }

        # ========================================================= T4 activate
        $TxnStep = 'T4'
        Write-Act 'T4 activate'
        switch ($Ctx.RoutingAction) {
            'create' {
                $parent = Split-Path -Parent $InstructionFile
                if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
                    New-Item -ItemType Directory -Path $parent -Force | Out-Null
                }
                [System.IO.File]::WriteAllBytes($InstructionFile, (Set-ByteText $Ctx.BlockFull))
                Write-Act "routing     : created $InstructionFile"
            }
            'append' {
                $parent = Split-Path -Parent $InstructionFile
                if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
                    New-Item -ItemType Directory -Path $parent -Force | Out-Null
                }
                $bak = "$InstructionFile.bak-$($Ctx.Timestamp)"
                Copy-Item -LiteralPath $InstructionFile -Destination $bak -Force
                $Ctx.Backups.Add($bak)
                $existing = Get-ByteText ([System.IO.File]::ReadAllBytes($InstructionFile))
                $sep = "`n"
                if (-not $existing.EndsWith("`n")) { $sep = "`n`n" }
                if ([string]::IsNullOrEmpty($existing)) { $newText = $Ctx.BlockFull }
                else { $newText = $existing + $sep + $Ctx.BlockFull }
                [System.IO.File]::WriteAllBytes($InstructionFile, (Set-ByteText $newText))
                Write-Act "routing     : appended block to $InstructionFile"
                Write-Act "backup      : $bak"
            }
            'update' {
                $bak = "$InstructionFile.bak-$($Ctx.Timestamp)"
                Copy-Item -LiteralPath $InstructionFile -Destination $bak -Force
                $Ctx.Backups.Add($bak)
                $existing = Get-ByteText ([System.IO.File]::ReadAllBytes($InstructionFile))
                $bOff = $existing.IndexOf($script:MarkerBegin)
                $eOff = $existing.IndexOf($script:MarkerEnd, $bOff)
                $regionEnd = $eOff + $script:MarkerEnd.Length
                $newText = $existing.Substring(0, $bOff) + $Ctx.BlockCore + $existing.Substring($regionEnd)
                [System.IO.File]::WriteAllBytes($InstructionFile, (Set-ByteText $newText))
                Write-Act "routing     : updated block in $InstructionFile"
                Write-Act "backup      : $bak"
            }
            'unchanged' { Write-Act "routing     : unchanged in $InstructionFile" }
        }

        # ---- gates
        if ($Ctx.Gates) {
            Write-Hdr 'Gates'
            if ($Ctx.Target -ne 'claude') {
                $GatesStatus = 'skipped - gates are currently implemented for Claude Code only'
                Write-Warn 'Gates are currently implemented for Claude Code only; the skills and routing block were installed anyway.'
            } elseif (-not (Test-Path -LiteralPath $Ctx.GatesJson -PathType Leaf)) {
                $GatesStatus = "NOT INSTALLED - no gate definition found at $($Ctx.GatesJson)"
                $GatesFailed = $true
                $GatesReason = "no gate definition found at $($Ctx.GatesJson)"
                Write-Warn "No gate definition found at $($Ctx.GatesJson); the gates are NOT installed."
                Write-Warn 'The skills and routing block were installed anyway.'
                $FailedChecks += "gates: no gate definition found at $($Ctx.GatesJson)`n"
            } else {
                $gateResult = Register-Gates -Enabled $Ctx.Gates -Target $Ctx.Target -GatesJson $Ctx.GatesJson `
                    -GatesDirectory $Ctx.GatesDir -SettingsFile $SettingsFile -Root $Ctx.Root -Timestamp $Ctx.Timestamp
                foreach ($gateMessage in $gateResult.Messages) { Write-Act $gateMessage }
                $GatesStatus = $gateResult.Status
                if ($gateResult.Backup) { $Ctx.Backups.Add($gateResult.Backup) }
                if ($gateResult.Error) {
                    $FailedChecks += "gates: $($gateResult.Error)`n"
                    $GatesFailed = $true
                    $GatesReason = $gateResult.Error
                }
            }
        }

        # =========================================================== T5 verify
        $TxnStep = 'T5'
        Write-Hdr 'Verification'
        if (Test-Path -LiteralPath $Ctx.Verifier -PathType Leaf) {
            $vout = ''
            $vrc = 0
            try {
                $vout = (& $Ctx.Verifier --target $Ctx.Target --skills-dir $SkillsDir --instruction-file $InstructionFile 2>&1 | Out-String)
                $vrc = $LASTEXITCODE
                if ($null -eq $vrc) { $vrc = 0 }
            } catch {
                $vout = $_.Exception.Message
                $vrc = 1
            }
            Write-Say $vout.TrimEnd()
            if ($vrc -ne 0 -or $vout -match 'VERDICT:\s*FAIL') {
                $VerifierVerdict = 'FAIL'
                $FailedChecks += "pack verifier ($($Ctx.VerifierRel)) exited $vrc`n"
            }
        } else {
            Write-Say 'The pack has no verify.ps1; running the installer built-in checks.'
            $builtinFail = $false
            $present = 0
            foreach ($s in $Ctx.SkillsMeta) {
                if (Test-Path -LiteralPath (Join-Path $SkillsDir (Join-Path $s.name 'SKILL.md')) -PathType Leaf) { $present++ } else { $builtinFail = $true }
            }
            Write-Say "  skills present : $present / $($Ctx.SkillsMeta.Count)"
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
        if ($GatesFailed -or $VerifierVerdict -eq 'FAIL') { $Verdict = 'FAIL' }

        # =========================================================== T6 commit
        $TxnStep = 'T6'
        Write-Act 'T6 commit'
        $units = @()
        foreach ($p in $Plan) {
            # The destination manifest was taken before anything was written:
            # it is what the user had, and what sha256_before has to name.
            $rows = @(Get-SkillFileRows $p.uid $p.action $Ctx.SourceManifests[$p.name] $p.dstmanifest $p.state)
            $p.files = $rows
            $units += [pscustomobject]@{
                kind = 'skill'; name = $p.name; path = $p.path; state_before = $p.state
                sha256_before = $p.before; region_sha256 = $null; files = $rows
            }
        }
        $instrHash = $null; $instrSize = 0
        if (Test-Path -LiteralPath $InstructionFile -PathType Leaf) {
            $instrHash = Get-Sha256File $InstructionFile
            $instrSize = (Get-Item -LiteralPath $InstructionFile).Length
        }
        $units += [pscustomobject]@{
            kind = 'instruction'; name = $Ctx.InstructionName; path = $InstructionFile
            state_before = $Ctx.InstructionState; sha256_before = $Ctx.InstructionBefore
            region_sha256 = $Ctx.RegionHash
            files = @([pscustomobject]@{
                rel = $Ctx.InstructionName; sha256_installed = $instrHash
                sha256_before = $Ctx.InstructionBefore; size = $instrSize
            })
        }
        if ($Ctx.Gates -and $Ctx.Target -eq 'claude') {
            $settingsHash = $null; $settingsSize = 0
            $settingsBefore = $null
            $settingsState = 'absent'
            if (Test-Path -LiteralPath $SettingsFile -PathType Leaf) {
                $settingsHash = Get-Sha256File $SettingsFile
                $settingsSize = (Get-Item -LiteralPath $SettingsFile).Length
                $settingsBefore = $settingsHash
                $settingsState = 'foreign'
                $priorSettings = Get-PriorUnit $Ctx.PriorReceipt $SettingsFile
                if ($null -ne $priorSettings) {
                    $priorBefore = $null
                    if ($priorSettings.PSObject.Properties.Name -contains 'sha256_before') { $priorBefore = $priorSettings.sha256_before }
                    if ($priorBefore -and $priorBefore -eq $settingsHash) { $settingsState = 'pack' } else { $settingsState = 'modified' }
                }
            }
            $units += [pscustomobject]@{
                kind = 'settings'; name = (Split-Path -Leaf $SettingsFile); path = (ConvertTo-CanonicalPath $SettingsFile)
                state_before = $settingsState; sha256_before = $settingsBefore
                region_sha256 = $null
                files = @([pscustomobject]@{
                    rel = (Split-Path -Leaf $SettingsFile); sha256_installed = $settingsHash
                    sha256_before = $settingsBefore; size = $settingsSize
                })
            }
        }
        $created = $Ctx.InstallTs
        if ($null -ne $Ctx.PriorReceipt -and $Ctx.PriorReceipt.PSObject.Properties.Name -contains 'created' -and $Ctx.PriorReceipt.created) {
            $created = $Ctx.PriorReceipt.created
        }
        Write-InstallReceipt -StateRoot $StateRoot -ReceiptFile $Ctx.ReceiptFile -Prior $Ctx.PriorReceipt -Units $units `
            -Pack $Ctx.PackName -PackVersion $Ctx.PackVersion -Target $Ctx.Target -Scope $Ctx.Scope -SkillsDir $SkillsDir `
            -InstructionFile $InstructionFile -Created $created -Updated $Ctx.InstallTs -InstallId $Ctx.InstallId `
            -Timestamp $Ctx.InstallTs -Degraded $Ctx.Degraded | Out-Null
        $TxnOpen = $false
        if (Test-Path -LiteralPath $script:SnapDir) { Remove-Item -LiteralPath $script:SnapDir -Recurse -Force }
        if (Test-Path -LiteralPath $StageRoot) { Remove-Item -LiteralPath $StageRoot -Recurse -Force }
    } catch {
        if ($TxnOpen) {
            Write-Output ''
            Write-Say "FAILED at step $TxnStep - the previous state is being restored."
            if (Restore-Snapshot) {
                Write-Say 'The previous state was restored; nothing was installed.'
            } else {
                Write-Say "WARNING: the restore did not finish. The snapshot is kept at $($script:SnapDir)"
            }
        }
        Write-Error $_.Exception.Message -ErrorAction Continue
        return @{ Verdict = 'FAIL'; VerifierVerdict = $VerifierVerdict; GatesStatus = $GatesStatus
            GatesFailed = $GatesFailed; GatesReason = $GatesReason; FailedChecks = $FailedChecks
            ReceiptWritten = $false }
    }
    return @{ Verdict = $Verdict; VerifierVerdict = $VerifierVerdict; GatesStatus = $GatesStatus
        GatesFailed = $GatesFailed; GatesReason = $GatesReason; FailedChecks = $FailedChecks
        ReceiptWritten = $true }
}
