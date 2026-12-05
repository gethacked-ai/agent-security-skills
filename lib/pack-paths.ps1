# Target and scope resolution for the pack's Windows scripts.
#
# Dot-sourced, never executed directly. Reads the script-scope variables
# $HomeDir, $RepoRoot and $RoutingMeta, and sets $script:DetectReason.

function Get-RepoRoot {
    if (Get-Command git -ErrorAction SilentlyContinue) {
        try {
            $top = (& git rev-parse --show-toplevel 2>$null | Select-Object -First 1)
            if ($top) { return ([string]$top).Trim() }
        } catch { }
    }
    return (Get-Location).Path
}

# Resolve-Against <base> <value> - an absolute path for a manifest path
# value. A value that is absolute on its own is used as given; a relative
# one is joined to the base. The result is canonical, so a path given in
# one dialect and a path built from a base in another name the same place.
function Resolve-Against([string]$Base, [string]$Value) {
    if ([string]::IsNullOrWhiteSpace($Value)) { return $Value }
    if ($Value.StartsWith('~')) {
        $rest = $Value.Substring(1).TrimStart('/', '\')
        if ([string]::IsNullOrWhiteSpace($rest)) { return $HomeDir }
        return (ConvertTo-CanonicalPath (Join-Path $HomeDir $rest))
    }
    $canonical = ConvertTo-CanonicalPath $Value
    if (Test-TargetPathAbsolute $canonical) { return $canonical }
    return (ConvertTo-CanonicalPath (Join-Path $Base $canonical))
}

function Test-Target([string]$Name) {
    return @('claude', 'agents', 'gemini', 'copilot') -contains $Name
}

function Get-RouteField([string]$T, [string]$Field) {
    $entry = Get-Prop $RoutingMeta $T
    if ($null -eq $entry) { return $null }
    return Get-Prop $entry $Field
}

function Detect-Target([string]$Prompt) {
    foreach ($t in @('claude', 'agents', 'gemini', 'copilot')) {
        $f = Get-RouteField $t 'instruction_file'
        if (-not $f) { continue }
        $candidate = Resolve-Against $RepoRoot $f
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            $script:DetectReason = "existing instruction file in the repository: $candidate"
            return $t
        }
    }
    foreach ($pair in @(@('claude', 'claude'), @('agents', 'codex'), @('gemini', 'gemini'), @('copilot', 'copilot'))) {
        if (Get-Command $pair[1] -ErrorAction SilentlyContinue) {
            $script:DetectReason = "$($pair[1]) CLI found on PATH"
            return $pair[0]
        }
    }
    $script:DetectReason = 'chosen at the prompt'
    $reply = ''
    try { $reply = Read-Host $Prompt } catch { $reply = '' }
    if ($reply) {
        $reply = $reply.Trim().ToLower()
        if (Test-Target $reply) { return $reply }
    }
    $script:DetectReason = 'no agent detected and no answer given'
    Write-Warning 'Could not detect the agent family and no answer was given.'
    Write-Warning "DEFAULTING TO 'claude' - pass --target to choose explicitly."
    return 'claude'
}
