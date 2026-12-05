# Shared helpers for the pack's Windows scripts.
#
# Dot-sourced, never executed directly. Windows PowerShell 5.1 compatible:
# no modules beyond the built-in ones.

$script:MarkerBegin = '<!-- agent-security-pack:begin -->'
$script:MarkerEnd = '<!-- agent-security-pack:end -->'
$script:PackMarker = 'agent-security-skills'
# ISO-8859-1 maps one byte to one char, so string offsets are byte offsets.
$script:Latin1 = [System.Text.Encoding]::GetEncoding(28591)

function Write-Say([string]$Text) { Write-Output $Text }
function Write-Hdr([string]$Text) { Write-Output ''; Write-Output "== $Text ==" }
function Write-Act([string]$Text) { Write-Output "   $Text" }
function Write-Warn([string]$Text) { Write-Warning $Text }
function Stop-WithError([string]$Text) { Write-Error $Text; exit 1 }

function Get-ByteText([byte[]]$Bytes) { return $script:Latin1.GetString($Bytes) }
function Set-ByteText([string]$Text) { return $script:Latin1.GetBytes($Text) }

function Get-Prop($Object, [string]$Name) {
    if ($null -eq $Object) { return $null }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -eq $prop) { return $null }
    return $prop.Value
}

function Get-OccurrenceCount([string]$Text, [string]$Needle) {
    $count = 0
    $pos = 0
    while ($true) {
        $idx = $Text.IndexOf($Needle, $pos)
        if ($idx -lt 0) { break }
        $count++
        $pos = $idx + $Needle.Length
    }
    return $count
}

# ---------------------------------------------------------------- path model
#
# A path may arrive in three dialects: POSIX ("/usr/local"), a Windows drive
# ("C:/Users/x" or "C:\Users\x") and a Windows UNC path ("\\server\share").
# ConvertTo-CanonicalPath reduces all of them to the one form the pack
# compares and prints:
#
#   POSIX     /home/user/x
#   Windows   C:/Users/x          (drive letter upper-cased, "/" separators)
#   UNC       //server/share
#
# The Git Bash spelling "/c/dir" is recognised as "C:/dir", so a path handed
# over from a POSIX shell names the same place as the native spelling.

function ConvertTo-CanonicalPath {
    param([string]$Path)
    if ([string]::IsNullOrEmpty($Path)) { return $Path }
    $p = $Path.Replace('\', '/')
    if ($p -match '^/([A-Za-z])(/.*)?$') {
        $drive = $Matches[1].ToUpperInvariant()
        if (Test-Path -LiteralPath "${drive}:/") {
            $rest = '/'
            if ($Matches.ContainsKey(2) -and -not [string]::IsNullOrEmpty($Matches[2])) { $rest = $Matches[2] }
            $p = "${drive}:$rest"
        }
    }
    elseif ($p -match '^([A-Za-z]):(.*)$') {
        $p = $Matches[1].ToUpperInvariant() + ':' + $Matches[2]
    }
    while ($p.Length -gt 1 -and $p.EndsWith('/')) { $p = $p.Substring(0, $p.Length - 1) }
    return $p
}

# Test-TargetPathAbsolute - true when the path names a location on its own:
# POSIX absolute ("/usr/local"), Windows drive-absolute ("C:/Users/x",
# "C:\Users\x") or Windows UNC ("\\server\share"). A drive-relative path
# ("C:dir") is not absolute: it resolves against that drive's directory.
function Test-TargetPathAbsolute {
    param([string]$Path)
    if ([string]::IsNullOrEmpty($Path)) { return $false }
    $p = $Path.Replace('\', '/')
    if ($p.StartsWith('/')) { return $true }
    if ($p -match '^[A-Za-z]:/') { return $true }
    return $false
}

# Get-PathComparisonKey - a key that is equal for two paths that denote the
# same location. Windows paths are case-insensitive, POSIX paths are not.
function Get-PathComparisonKey {
    param([string]$Path)
    $p = ConvertTo-CanonicalPath $Path
    if ($p -match '^[A-Za-z]:' -or $p.StartsWith('//')) { return $p.ToLowerInvariant() }
    return $p
}
