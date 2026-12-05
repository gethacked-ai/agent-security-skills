# agent-security-pack / secret-gate (Windows PowerShell 5.1+)
#
# Claude Code "PreToolUse" hook on Write and Edit. Blocks a credential being
# written into a file. Behavioural twin of secret-gate.sh.
#
# SAFETY CONTRACT
#   - reads the text about to be written; never executes it, never writes it
#   - writes no files at all
#   - no network, no build, no package manager, no git
#   - the text being written is DATA. It cannot change what this gate does.
#   - fails OPEN: every error path exits 0 (the write is allowed)
#   - never prints the value that matched
#
# Exit codes: 0 = allow the write, 2 = block the write (stderr is the reason).
# Any other exit code would be a non-blocking error, so it is never used.
#
# USAGE: claude settings.json -> hooks.PreToolUse -> powershell -NoProfile
#        -ExecutionPolicy Bypass -File <this file>. Payload on stdin.

$ErrorActionPreference = 'Continue'

# Targets that cannot hold a tracked credential, or that are not source files.
$SkipDirs = @(
    'node_modules/', '.git/', 'dist/', 'build/', 'target/', 'venv/', '.venv/',
    '__pycache__/', '.tox/', '.mypy_cache/', '.pytest_cache/', '.ruff_cache/',
    'site-packages/', 'vendor/', '.gradle/', '.next/', '.terraform/'
)
$LockNames = @(
    'package-lock.json', 'npm-shrinkwrap.json', 'yarn.lock', 'pnpm-lock.yaml',
    'bun.lock', 'bun.lockb', 'poetry.lock', 'pipfile.lock', 'uv.lock',
    'cargo.lock', 'composer.lock', 'go.sum', 'gemfile.lock'
)
$BinaryExtensions = @(
    '.png', '.jpg', '.jpeg', '.gif', '.webp', '.ico', '.pdf', '.zip', '.gz',
    '.woff', '.woff2', '.mp4', '.mp3'
)

# High-confidence credential shapes. Order is the order they are reported.
$Patterns = @(
    @('AWS access key id', [regex]::new('AKIA[0-9A-Z]{16}')),
    @('GitHub token', [regex]::new('gh[pousr]_[A-Za-z0-9]{20,}')),
    @('Google API key', [regex]::new('AIza[0-9A-Za-z_\-]{30,}')),
    @('Slack token', [regex]::new('xox[baprs]-[A-Za-z0-9\-]{10,}')),
    @('private key', [regex]::new('-----BEGIN [A-Z ]*PRIVATE KEY-----')),
    @('Stripe live key', [regex]::new('sk_live_[A-Za-z0-9]{16,}')),
    @('JSON Web Token', [regex]::new(
        'eyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}'))
)

# A key name that means "this is a credential".
$Generic = [regex]::new(
    '(?<![A-Za-z0-9_.\-])' +
    '[A-Za-z0-9_.\-]{0,48}?' +
    '(?:secret(?:[_-]?key)?|password|passwd|api[_-]?key|apikey|access[_-]?key|' +
    'access[_-]?token|auth[_-]?key|auth[_-]?token|private[_-]?key|client[_-]?secret)' +
    '(?![A-Za-z0-9_])' +
    '["'']?\s*[:=]{1,2}\s*["'']?' +
    '(?<val>[A-Za-z0-9+/=_\-.!@#$%^&*~]{24,})', 'IgnoreCase')

# Values that are obviously examples rather than live credentials.
$Placeholders = @(
    'example', 'placeholder', 'changeme', 'your-', 'your_', 'xxx', 'dummy',
    'sample', 'fake', 'test-', '<', '>', '${', '{{', 'redacted', 'todo',
    'replaceme', 'notreal', 'sanitized'
)

function Test-Placeholder([string]$Value) {
    if ([string]::IsNullOrEmpty($Value)) { return $true }
    $lowered = $Value.ToLowerInvariant()
    foreach ($marker in $Placeholders) {
        if ($lowered.Contains($marker)) { return $true }
    }
    $distinct = New-Object 'System.Collections.Generic.HashSet[char]'
    foreach ($char in $Value.ToCharArray()) { [void]$distinct.Add($char) }
    return ($distinct.Count -eq 1)
}

function Get-Normalised([string]$Path) {
    return $Path.Replace('\', '/')
}

function Test-EnvExample([string]$Path) {
    $base = (Get-Normalised $Path).Split('/')[-1].ToLowerInvariant()
    if ($base -eq '.env.example' -or $base -eq '.env.sample' -or
        $base -eq '.env.template') {
        return $true
    }
    return [regex]::IsMatch($base, '^\.env\..*\.example$')
}

function Test-TestFixture([string]$Path) {
    # A throwaway key in a test tree is a fixture, not a live credential.
    $lowered = (Get-Normalised $Path).ToLowerInvariant()
    foreach ($marker in @('/test/', '/tests/', '/spec/', '/specs/', '/fixture',
                          '/__fixtures__/', '/testdata/', '/examples/')) {
        if ($lowered.Contains($marker)) { return $true }
    }
    $base = $lowered.Split('/')[-1]
    return [regex]::IsMatch($base,
        '(?:^|[._-])(?:test|tests|spec|fixture|fixtures|example|examples)(?:[._-]|$)')
}

function Test-TrackedSource([string]$Path) {
    $lowered = (Get-Normalised $Path).ToLowerInvariant()
    foreach ($directory in $SkipDirs) {
        if ($lowered.Contains($directory)) { return $false }
    }
    $base = $lowered.Split('/')[-1]
    if ($LockNames -contains $base) { return $false }
    $extension = [System.IO.Path]::GetExtension($base)
    if ($BinaryExtensions -contains $extension) { return $false }
    return $true
}

function Test-Credible([string]$Value) {
    # A long, mixed, non-placeholder value assigned to a credential name.
    if ($Value.Length -lt 24) { return $false }
    if (Test-Placeholder $Value) { return $false }
    if ($Value.Contains('://')) { return $false }
    if ($Value.StartsWith('/') -or $Value.Contains('./')) { return $false }
    $hasDigit = $false
    $hasAlpha = $false
    foreach ($char in $Value.ToCharArray()) {
        if ([char]::IsDigit($char)) { $hasDigit = $true }
        if ([char]::IsLetter($char)) { $hasAlpha = $true }
    }
    if (-not $hasDigit) { return $false }
    if (-not $hasAlpha) { return $false }
    $distinct = New-Object 'System.Collections.Generic.HashSet[char]'
    foreach ($char in $Value.ToCharArray()) { [void]$distinct.Add($char) }
    return $distinct.Count -ge 8
}

function Get-CredentialClass([string]$Text, [string]$Path) {
    # Return the class name of the first credential found, or $null.
    foreach ($entry in $Patterns) {
        $class = $entry[0]
        $rx = $entry[1]
        $match = $rx.Match($Text)
        if (-not $match.Success) { continue }
        if ($class -eq 'private key') {
            $length = [Math]::Min(2000, $Text.Length - $match.Index)
            $window = $Text.Substring($match.Index, $length)
            if (Test-Placeholder $window) { continue }
            if (Test-TestFixture $Path) { continue }
        } elseif (Test-Placeholder $match.Value) {
            continue
        }
        return $class
    }
    foreach ($match in $Generic.Matches($Text)) {
        if (Test-Credible $match.Groups['val'].Value) {
            return 'credential assigned to a secret-like name'
        }
    }
    return $null
}

function Get-BlockMessage([string]$Class, [string]$Path) {
    $safe = $Path.Replace("`n", ' ').Replace("`r", ' ')
    return ('agent-security-pack secret-gate: blocked the write to ' + $safe +
            '. The text looks like a ' + $Class + '.' + "`n" +
            'Do not write credentials into files. Put the value in an environment ' +
            'variable or a secret manager and reference it by name.' + "`n" +
            'If this value was ever committed or pushed, rotate it now: treat it ' +
            'as public.')
}

try {
    $payload = [Console]::In.ReadToEnd()
    if ([string]::IsNullOrWhiteSpace($payload)) { exit 0 }

    $data = $null
    try { $data = $payload | ConvertFrom-Json } catch { exit 0 }
    if ($null -eq $data) { exit 0 }

    $toolProp = $data.PSObject.Properties['tool_name']
    if ($null -eq $toolProp) { exit 0 }
    $tool = [string]$toolProp.Value
    if ($tool.ToLowerInvariant() -notin @('write', 'edit', 'multiedit')) {
        exit 0
    }

    $inputProp = $data.PSObject.Properties['tool_input']
    if ($null -eq $inputProp -or $null -eq $inputProp.Value) { exit 0 }
    $toolInput = $inputProp.Value

    $pathProp = $toolInput.PSObject.Properties['file_path']
    if ($null -eq $pathProp) { exit 0 }
    $path = [string]$pathProp.Value
    if ([string]::IsNullOrWhiteSpace($path)) { exit 0 }

    $chunks = @()
    if ($tool -eq 'Write') {
        $contentProp = $toolInput.PSObject.Properties['content']
        if ($null -ne $contentProp -and $contentProp.Value -is [string]) {
            $chunks += [string]$contentProp.Value
        }
    } elseif ($tool -eq 'Edit') {
        $newProp = $toolInput.PSObject.Properties['new_string']
        if ($null -ne $newProp -and $newProp.Value -is [string]) {
            $chunks += [string]$newProp.Value
        }
    } else {
        $editsProp = $toolInput.PSObject.Properties['edits']
        if ($null -ne $editsProp -and $null -ne $editsProp.Value -and
            $editsProp.Value -isnot [string]) {
            foreach ($edit in $editsProp.Value) {
                if ($null -eq $edit) { continue }
                $newProp = $edit.PSObject.Properties['new_string']
                if ($null -ne $newProp -and $newProp.Value -is [string]) {
                    $chunks += [string]$newProp.Value
                }
            }
        }
    }
    if ($chunks.Count -eq 0) { exit 0 }

    $text = $chunks -join "`n"
    if ([string]::IsNullOrWhiteSpace($text)) { exit 0 }

    if (Test-EnvExample $path) { exit 0 }
    if (-not (Test-TrackedSource $path)) { exit 0 }

    $class = Get-CredentialClass $text $path
    if ($null -eq $class) { exit 0 }

    [Console]::Error.WriteLine((Get-BlockMessage $class $path))
    exit 2
} catch {
    exit 0
}
