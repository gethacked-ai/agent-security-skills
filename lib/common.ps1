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
