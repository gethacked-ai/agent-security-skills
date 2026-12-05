# Shared helpers for the pack's Windows verifier.
#
# Dot-sourced, never executed directly.
#
# The path model (absolute path detection, the canonical form a path is
# compared and printed in) lives in lib/common.ps1 so the installer and the
# verifier agree on one spelling of a location.

$verifyCommonDir = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $verifyCommonDir 'common.ps1')

$script:Results = New-Object System.Collections.ArrayList
$script:Rows = New-Object System.Collections.ArrayList

function Add-Result {
    param([int]$Id, [string]$Status, [string]$Name, [string]$Summary)
    [void]$script:Results.Add([pscustomobject]@{
        id = $Id; status = $Status; name = $Name; summary = ($Summary -replace "`t", ' ')
    })
}

function Add-Row {
    param([int]$Id, [string]$Status, [string]$Detail)
    [void]$script:Rows.Add([pscustomobject]@{
        id = $Id; status = $Status; detail = ($Detail -replace "`t", ' ')
    })
}

# Resolve-TargetPath - an absolute path for a target path.
#
# A path is absolute when it starts with "/", when it carries a Windows drive
# letter ("C:/Users/x", "C:\Users\x") or when it is a UNC path
# ("\\server\share"). An absolute path is used as given; a relative one is
# joined to the base. The result is canonical, so a path given in one
# dialect and a path built from a base in another name the same place.
function Resolve-TargetPath {
    param([string]$Path, [string]$BaseDir, [string]$HomeRoot)
    if ([string]::IsNullOrEmpty($Path)) { return $null }
    if ($Path.StartsWith('~/') -or $Path.StartsWith('~\')) {
        $rest = $Path.Substring(2).Replace('/', [System.IO.Path]::DirectorySeparatorChar)
        return (ConvertTo-CanonicalPath (Join-Path $HomeRoot $rest))
    }
    $canonical = ConvertTo-CanonicalPath $Path
    if (Test-TargetPathAbsolute $canonical) { return $canonical }
    return (ConvertTo-CanonicalPath (Join-Path $BaseDir $canonical))
}

function Read-TextFile {
    param([string]$Path)
    try { return [System.IO.File]::ReadAllText($Path) } catch { return $null }
}

function Get-SkillFrontmatter {
    param([string]$Path)
    $fm = [pscustomobject]@{ Name = ''; Version = ''; Description = ''; Present = $false }
    $text = Read-TextFile -Path $Path
    if ($null -eq $text) { return $fm }
    $m = [regex]::Match($text, '\A---\r?\n(.*?)\r?\n---', [System.Text.RegularExpressions.RegexOptions]::Singleline)
    if (-not $m.Success) { return $fm }
    $fm.Present = $true
    $block = $m.Groups[1].Value
    $lines = $block -split "`r?`n"

    $inDesc = $false
    $descParts = New-Object System.Collections.ArrayList
    $inlineDesc = ''
    foreach ($line in $lines) {
        if ($inDesc) {
            if ($line -match '^\s+\S') { [void]$descParts.Add($line.Trim()); continue }
            if ($line -match '^\s*$') { continue }
            $inDesc = $false
        }
        if ($line -match '^description:\s*(.*)$') {
            $val = $Matches[1].Trim()
            if ($val -match '^[>|]') { $inDesc = $true; [void]$descParts.Clear() }
            else { $inlineDesc = $val.Trim('"').Trim("'") }
            continue
        }
        if ($line -match '^name:\s*(.*)$') {
            $fm.Name = $Matches[1].Trim().Trim('"').Trim("'")
            continue
        }
    }
    if ($descParts.Count -gt 0) { $fm.Description = ($descParts -join ' ') } else { $fm.Description = $inlineDesc }
    $fm.Description = ($fm.Description -replace "`r?`n", ' ')

    $vm = [regex]::Match($block, '(?m)^[ \t]+version[ \t]*:[ \t]*"?([^"\r\n]+)"?[ \t]*$')
    if ($vm.Success) { $fm.Version = $vm.Groups[1].Value.Trim() }
    return $fm
}

function Get-LinkTargets {
    param([string]$Text)
    $targets = New-Object System.Collections.ArrayList
    foreach ($m in [regex]::Matches($Text, '\]\(([^)]*)\)')) { [void]$targets.Add($m.Groups[1].Value) }
    foreach ($m in [regex]::Matches($Text, '(?m)^\[[^\]]+\]:[ \t]*([^\s]+)')) { [void]$targets.Add($m.Groups[1].Value) }
    return $targets
}

function Test-RelativeLink {
    param([string]$SourcePath, [string]$Target, [string]$PackRoot)
    $t = $Target.Trim()
    if ($t.StartsWith('<') -and $t.EndsWith('>')) { $t = $t.Substring(1, $t.Length - 2).Trim() }
    if ([string]::IsNullOrEmpty($t)) { return $true }
    if ($t.StartsWith('#')) { return $true }
    if ($t.StartsWith('//')) { return $true }
    if ($t -match '^[A-Za-z][A-Za-z0-9+.\-]*:') { return $true }
    $t = ($t -split '#')[0]
    $t = ($t -split '\?')[0]
    if ([string]::IsNullOrEmpty($t)) { return $true }
    $t = $t.Replace('%20', ' ')
    if ([System.IO.Path]::IsPathRooted($t)) { $resolved = Join-Path $PackRoot ($t.TrimStart('\', '/')) }
    else { $resolved = Join-Path (Split-Path -Parent $SourcePath) $t }
    return (Test-Path -LiteralPath $resolved)
}

function Count-Literal {
    param([string]$Text, [string]$Literal)
    if ([string]::IsNullOrEmpty($Text) -or [string]::IsNullOrEmpty($Literal)) { return 0 }
    return [regex]::Matches($Text, [regex]::Escape($Literal)).Count
}
