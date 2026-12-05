# The seven checks the pack's Windows verifier runs.
#
# Dot-sourced, never executed directly. Reads the script-scope
# variables set by verify.ps1 and appends to the result tables.

# =========================================================== CHECK 1 ========
# PACK INTEGRITY

if ($skills.Count -eq 0) {
    Add-Result -Id 1 -Status 'SKIP' -Name 'PACK INTEGRITY' -Summary 'manifest lists no skills'
} else {
    $fails = 0
    foreach ($s in $skills) {
        $name = [string]$s.name
        $ver = [string]$s.version
        $dir = [string]$s.dir
        if ([string]::IsNullOrEmpty($dir)) { $dir = "skills/$name" }
        if ((Split-Path -Leaf $dir) -ne $name) {
            Add-Row -Id 1 -Status 'FAIL' -Detail ("$name : manifest dir '$dir' does not end in the skill name")
            $fails++
        }
        $skillFile = Join-Path $Root ($dir.Replace('/', [System.IO.Path]::DirectorySeparatorChar))
        $skillFile = Join-Path $skillFile 'SKILL.md'
        if (-not (Test-Path -LiteralPath $skillFile -PathType Leaf)) {
            Add-Row -Id 1 -Status 'FAIL' -Detail "$name : missing $dir/SKILL.md"
            $fails++
            continue
        }
        $fm = Get-SkillFrontmatter -Path $skillFile
        if (-not $fm.Present -and [string]::IsNullOrEmpty($fm.Name) -and [string]::IsNullOrEmpty($fm.Description)) {
            Add-Row -Id 1 -Status 'FAIL' -Detail "$name : $dir/SKILL.md has no readable frontmatter"
            $fails++
            continue
        }
        if ($fm.Name -ne $name) {
            Add-Row -Id 1 -Status 'FAIL' -Detail ("$name : frontmatter name '" + $fm.Name + "' != directory name '" + $name + "'")
            $fails++
        }
        if ([string]::IsNullOrEmpty($fm.Description)) {
            Add-Row -Id 1 -Status 'FAIL' -Detail "$name : frontmatter description is empty"
            $fails++
        } elseif ($fm.Description -ne [string]$s.description) {
            Add-Row -Id 1 -Status 'FAIL' -Detail "$name : frontmatter description differs from manifest description"
            $fails++
        }
        if ([string]::IsNullOrEmpty($fm.Version)) {
            Add-Row -Id 1 -Status 'SKIP' -Detail "$name : no metadata.version declared"
        } elseif ($fm.Version -ne $ver) {
            Add-Row -Id 1 -Status 'FAIL' -Detail ("$name : metadata.version '" + $fm.Version + "' != manifest version '" + $ver + "'")
            $fails++
        }
    }
    if ($fails -gt 0) {
        Add-Result -Id 1 -Status 'FAIL' -Name 'PACK INTEGRITY' -Summary ("$($skills.Count) skills checked, $fails mismatch(es)")
    } else {
        Add-Result -Id 1 -Status 'PASS' -Name 'PACK INTEGRITY' -Summary ("$($skills.Count) skills checked, all consistent")
    }
}

# =========================================================== CHECK 2 ========
# LINK RESOLUTION

$skillsRoot = Join-Path $Root 'skills'
if (-not (Test-Path -LiteralPath $skillsRoot -PathType Container)) {
    Add-Result -Id 2 -Status 'SKIP' -Name 'LINK RESOLUTION' -Summary 'no skills/ directory under the pack root'
} else {
    $mdFiles = @(Get-ChildItem -LiteralPath $skillsRoot -Recurse -File -Filter '*.md' | Sort-Object -Property FullName)
    $nLinks = 0; $nRel = 0; $broken = 0
    foreach ($f in $mdFiles) {
        $text = Read-TextFile -Path $f.FullName
        if ($null -eq $text) { continue }
        foreach ($t in (Get-LinkTargets -Text $text)) {
            if ([string]::IsNullOrEmpty($t)) { continue }
            $nLinks++
            $trimmed = $t.Trim()
            if ($trimmed.StartsWith('#')) { continue }
            if ($trimmed.StartsWith('//')) { continue }
            if ($trimmed -match '^[A-Za-z][A-Za-z0-9+.\-]*:') { continue }
            $nRel++
            if (-not (Test-RelativeLink -SourcePath $f.FullName -Target $t -PackRoot $Root)) {
                # The root and the file name may be spelled differently, so
                # they are compared in their canonical form.
                $canonicalRoot = ConvertTo-CanonicalPath $Root
                $shown = ConvertTo-CanonicalPath $f.FullName
                if ($shown.StartsWith($canonicalRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
                    $shown = $shown.Substring($canonicalRoot.Length)
                }
                $shown = $shown.TrimStart('\', '/')
                Add-Row -Id 2 -Status 'FAIL' -Detail ("$shown : link does not resolve -> $t")
                $broken++
            }
        }
    }
    if ($broken -gt 0) {
        Add-Result -Id 2 -Status 'FAIL' -Name 'LINK RESOLUTION' -Summary ("$($mdFiles.Count) markdown files, $nRel relative links, $broken unresolved")
    } else {
        Add-Result -Id 2 -Status 'PASS' -Name 'LINK RESOLUTION' -Summary ("$($mdFiles.Count) markdown files, $nRel relative links, all resolve")
    }
}

# =========================================================== CHECK 3 ========
# ROUTING BLOCK

$routingProps = @($manifest.routing.PSObject.Properties)
if ($routingProps.Count -eq 0) {
    Add-Result -Id 3 -Status 'SKIP' -Name 'ROUTING BLOCK' -Summary 'manifest.routing lists no routing files'
} else {
    $nf = 0
    foreach ($rp in $routingProps) {
        $label = $rp.Name
        $file = Join-Path $Root ([string]$rp.Value.file).Replace('/', [System.IO.Path]::DirectorySeparatorChar)
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
            Add-Row -Id 3 -Status 'FAIL' -Detail ("$label : routing file missing (" + [string]$rp.Value.file + ")")
            $nf++
            continue
        }
        $text = Read-TextFile -Path $file
        $nbeg = Count-Literal -Text $text -Literal $BeginMark
        $nend = Count-Literal -Text $text -Literal $EndMark
        $nver = Count-Literal -Text $text -Literal $VersionMark
        $lb = 0; $le = 0
        if ($nbeg -gt 0) { $lb = ($text -split "`r?`n" | Select-String -SimpleMatch $BeginMark | Select-Object -First 1).LineNumber }
        if ($nend -gt 0) { $le = ($text -split "`r?`n" | Select-String -SimpleMatch $EndMark | Select-Object -First 1).LineNumber }
        if ($nbeg -ne 1 -or $nend -ne 1) {
            Add-Row -Id 3 -Status 'FAIL' -Detail ("$label : block markers appear begin=$nbeg end=$nend (expected exactly 1 each)")
            $nf++
        } elseif ($le -lt $lb) {
            Add-Row -Id 3 -Status 'FAIL' -Detail "$label : end marker precedes the begin marker"
            $nf++
        }
        if ($nver -lt 1) {
            Add-Row -Id 3 -Status 'FAIL' -Detail ("$label : missing '" + $VersionMark + "'")
            $nf++
        }
    }
    if ($nf -gt 0) {
        Add-Result -Id 3 -Status 'FAIL' -Name 'ROUTING BLOCK' -Summary "$nf routing file problem(s)"
    } else {
        Add-Result -Id 3 -Status 'PASS' -Name 'ROUTING BLOCK' -Summary 'all routing files carry one well-formed block'
    }
}

# =========================================================== CHECK 4 ========
# INSTALLED SKILLS

if (-not (Test-Path -LiteralPath $InstructionFile -PathType Leaf)) {
    Add-Result -Id 4 -Status 'SKIP' -Name 'INSTALLED SKILLS' -Summary "no instruction file at $InstructionFile - nothing installed for $Target"
} else {
    # The directories that count as installed: the one the verifier was
    # pointed at (--skills-dir), the manifest's project directory and the
    # manifest's personal directory. Two of them may name the same place, so
    # they are compared by their key and listed once.
    $cands = @()
    foreach ($d in @($SkillsDir, $ProjectSkillDir, $PersonalSkillDir)) {
        if ([string]::IsNullOrEmpty($d)) { continue }
        $k = Get-PathComparisonKey $d
        if (-not ($cands | Where-Object { (Get-PathComparisonKey $_) -eq $k })) { $cands += $d }
    }
    $where = ($cands -join ', ')
    $missing = 0
    foreach ($s in $skills) {
        $name = [string]$s.name
        $found = $false
        foreach ($d in $cands) {
            if (Test-Path -LiteralPath "$d/$name/SKILL.md" -PathType Leaf) { $found = $true; break }
        }
        if (-not $found) {
            Add-Row -Id 4 -Status 'FAIL' -Detail "$name : no SKILL.md in $where"
            $missing++
        }
    }
    if ($missing -gt 0) {
        Add-Result -Id 4 -Status 'FAIL' -Name 'INSTALLED SKILLS' -Summary ("$($skills.Count - $missing)/$($skills.Count) skills installed next to $InstructionFile")
    } else {
        Add-Result -Id 4 -Status 'PASS' -Name 'INSTALLED SKILLS' -Summary ("$($skills.Count)/$($skills.Count) skills installed next to $InstructionFile")
    }
}

# =========================================================== CHECK 5 ========
# ROUTING MERGED

if (-not (Test-Path -LiteralPath $InstructionFile -PathType Leaf)) {
    Add-Result -Id 5 -Status 'SKIP' -Name 'ROUTING MERGED' -Summary "no instruction file at $InstructionFile - nothing merged"
} else {
    $instrText = Read-TextFile -Path $InstructionFile
    $nbeg = Count-Literal -Text $instrText -Literal $BeginMark
    $nend = Count-Literal -Text $instrText -Literal $EndMark
    if ($nbeg -eq 0 -and $nend -eq 0) {
        Add-Row -Id 5 -Status 'FAIL' -Detail "$InstructionFile : routing block never merged (0 occurrences)"
        Add-Result -Id 5 -Status 'FAIL' -Name 'ROUTING MERGED' -Summary 'routing block absent from the instruction file'
    } elseif ($nbeg -ne $nend) {
        Add-Row -Id 5 -Status 'FAIL' -Detail "$InstructionFile : unbalanced block markers begin=$nbeg end=$nend"
        Add-Result -Id 5 -Status 'FAIL' -Name 'ROUTING MERGED' -Summary 'unbalanced routing block in the instruction file'
    } elseif ($nbeg -gt 1) {
        Add-Row -Id 5 -Status 'FAIL' -Detail "$InstructionFile : routing block appears $nbeg times - the installer is not idempotent"
        Add-Result -Id 5 -Status 'FAIL' -Name 'ROUTING MERGED' -Summary "routing block duplicated $nbeg times"
    } else {
        Add-Result -Id 5 -Status 'PASS' -Name 'ROUTING MERGED' -Summary "routing block appears exactly once in $InstructionFile"
    }
}

# =========================================================== CHECK 6 ========
# DISCOVERY SMOKE TEST

if (-not (Test-Path -LiteralPath $SkillsDir -PathType Container)) {
    if (-not (Test-Path -LiteralPath $InstructionFile -PathType Leaf)) {
        # Nothing is installed for this target: the directory is missing
        # because the pack was never installed here, not because an install
        # is broken. That is the same "nothing installed for this target"
        # case the other checks report as SKIP.
        Add-Result -Id 6 -Status 'SKIP' -Name 'DISCOVERY SMOKE TEST' -Summary "no skills directory at $SkillsDir - nothing installed for $Target"
    } else {
        Add-Row -Id 6 -Status 'FAIL' -Detail "no skills directory at $SkillsDir"
        Add-Result -Id 6 -Status 'FAIL' -Name 'DISCOVERY SMOKE TEST' -Summary "no skills directory at $SkillsDir"
    }
} else {
    $dirNames = @(Get-ChildItem -LiteralPath $SkillsDir -Directory | Select-Object -ExpandProperty Name)
    $missing = 0
    foreach ($s in $skills) {
        $name = [string]$s.name
        $dirPath = "$SkillsDir/$name"
        $skillFile = "$dirPath/SKILL.md"
        if (-not (Test-Path -LiteralPath $dirPath -PathType Container)) {
            Add-Row -Id 6 -Status 'FAIL' -Detail "missing skill directory $dirPath"
            $missing++
        } elseif (-not (Test-Path -LiteralPath $skillFile -PathType Leaf)) {
            Add-Row -Id 6 -Status 'FAIL' -Detail "missing $skillFile"
            $missing++
        } elseif (-not ($dirNames -ccontains $name)) {
            Add-Row -Id 6 -Status 'FAIL' -Detail "directory name does not match the skill name exactly: $name"
            $missing++
        }
    }
    if ($missing -gt 0) {
        Add-Result -Id 6 -Status 'FAIL' -Name 'DISCOVERY SMOKE TEST' -Summary ("$($skills.Count - $missing)/$($skills.Count) skills discoverable in $SkillsDir")
    } else {
        Add-Result -Id 6 -Status 'PASS' -Name 'DISCOVERY SMOKE TEST' -Summary ("$($skills.Count)/$($skills.Count) skills discoverable in $SkillsDir")
    }
}

# =========================================================== CHECK 7 ========
# GATES (optional - never fails)

$gateHooks = ''
if ($manifest.gates -and $manifest.gates.claude_hooks) { $gateHooks = [string]$manifest.gates.claude_hooks }
if ([string]::IsNullOrEmpty($SettingsFile)) {
    Add-Result -Id 7 -Status 'SKIP' -Name 'GATES' -Summary "no settings file concept for $Target - gates are optional and off by default"
} elseif (-not (Test-Path -LiteralPath $SettingsFile -PathType Leaf)) {
    Add-Result -Id 7 -Status 'SKIP' -Name 'GATES' -Summary "no settings file at $SettingsFile - gates are optional and off by default"
} else {
    $settingsText = Read-TextFile -Path $SettingsFile
    if ($settingsText -notmatch '(?i)agent-security') {
        Add-Result -Id 7 -Status 'SKIP' -Name 'GATES' -Summary "no pack gates registered in $SettingsFile - gates are optional and off by default"
    } else {
        $events = @()
        if ($manifest.gates.events) { $events = @($manifest.gates.events) }
        $present = 0
        foreach ($ev in $events) {
            if ($settingsText -match [regex]::Escape([string]$ev)) {
                Add-Row -Id 7 -Status 'PASS' -Detail "gate event registered: $ev"
                $present++
            } else {
                Add-Row -Id 7 -Status 'SKIP' -Detail "gate event not registered: $ev"
            }
        }
        if (-not [string]::IsNullOrEmpty($gateHooks)) {
            $hooksPath = Join-Path $Root ($gateHooks.Replace('/', [System.IO.Path]::DirectorySeparatorChar))
            if (-not (Test-Path -LiteralPath $hooksPath -PathType Leaf)) {
                Add-Row -Id 7 -Status 'SKIP' -Detail "pack gate definition missing: $gateHooks"
            }
        }
        Add-Result -Id 7 -Status 'PASS' -Name 'GATES' -Summary "$present gate event(s) registered in $SettingsFile"
    }
}
