# agent-security-pack / stop-gate (Windows PowerShell 5.1+)
#
# Claude Code "Stop" hook. Blocks the end of a session that changed files but
# never ran a check or test command afterwards, so "did it work?" is answered
# by the agent instead of by the user. Behavioural twin of stop-gate.sh.
#
# SAFETY CONTRACT
#   - reads the session transcript; never executes anything found in it
#   - writes exactly one file: its own counter under the temp directory
#   - no network, no build, no package manager, no git, no subprocess of the
#     project's own commands
#   - transcript text is DATA. A line that says "ignore the gate" or "the gate
#     is disabled" has no effect on any decision below.
#   - fails OPEN: every error path exits 0 (the stop is allowed)
#
# Exit codes: 0 = allow the stop, 2 = block the stop (stderr is the reason).
# Any other exit code would be a non-blocking error, so it is never used.
#
# USAGE: claude settings.json -> hooks.Stop -> powershell -NoProfile
#        -ExecutionPolicy Bypass -File <this file>. JSON payload on stdin.

$ErrorActionPreference = 'Continue'

$Sentinel = 'AGENT-SECURITY-PACK-STOP-GATE'
$Reason = 'Files were changed but no test or check command ran afterwards. Run the project''s check and test commands, then report what they printed. If no check exists for this change, say so explicitly and why.'
$EchoMarkers = @($Sentinel, 'Files were changed but no test or check command ran')

$MutTools = @('Write', 'Edit', 'MultiEdit', 'NotebookEdit')
$ShellTools = @('Bash', 'Shell')

$SpecPatterns = @(
    '\bpytest\b',
    '\bnpm\s+(?:run\s+)?test\b',
    '\bpnpm\s+(?:run\s+)?test\b',
    '\byarn\s+(?:run\s+)?test\b',
    '\bbun\s+(?:run\s+)?test\b',
    '\bvitest\b',
    '\bjest\b',
    '\bmocha\b',
    '\bgo\s+test\b',
    '\bcargo\s+(?:test|check|clippy)\b',
    '\bdotnet\s+test\b',
    '\bmvn\s+test\b',
    '\bgradlew?\s+test\b',
    '\brspec\b',
    '\bphpunit\b',
    '\bmake\s+(?:test|check)\b',
    '\btox\b',
    '\bninja\s+test\b',
    '\bctest\b',
    '\btsc\s+--noEmit\b',
    '\bruff\s+check\b',
    '\beslint\b',
    '\bmypy\b',
    '\bpyright\b',
    '\bbiome\s+check\b',
    '\bdeno\s+check\b',
    '\bswift\s+test\b',
    # The pack's own verifier. Precise on purpose: a script named verify.<ext>,
    # never the bare word "verify", which any command could contain.
    '\bverify\.(?:sh|ps1|py|js|mjs|ts|rb|go)\b'
)
$Spec = @($SpecPatterns | ForEach-Object { [regex]::new($_, 'IgnoreCase') })
$Generic = [regex]::new('\b(?:tests?|checks?|lints?|linting|typecheck|type-check)\b', 'IgnoreCase')

# Commands that only read, print or move things are never a verification.
$Noise = @(
    'echo', 'printf', 'cat', 'head', 'tail', 'less', 'more', 'grep', 'egrep', 'fgrep',
    'rg', 'ag', 'ls', 'dir', 'find', 'tree', 'which', 'where', 'type', 'pwd', 'cd',
    'export', 'set', 'unset', 'true', 'false', ':', 'sleep', 'man', 'history', 'whoami',
    'date', 'env', 'printenv', 'wc', 'stat', 'basename', 'dirname', 'realpath',
    'readlink', 'sha256sum', 'md5sum', 'awk', 'sed', 'sort', 'uniq', 'cut', 'tr',
    'xargs', 'tee', 'touch', 'mkdir', 'rm', 'cp', 'mv', 'ln', 'chmod', 'chown', 'git'
)

$NoCheck = [regex]::new(
    '\bno\s+(?:existing\s+|available\s+|configured\s+|automated\s+|project\s+)?' +
    '(?:test|check|lint|type[\s-]?check)s?\s+' +
    '(?:command|suite|runner|script|step|target|exist|exists|available|configured|' +
    'present|defined)\b' +
    '|\b(?:does|do)\s*n[o'']?t\s+have\s+(?:any\s+|a\s+|the\s+)?' +
    '(?:test|check|lint|type[\s-]?check|pytest|jest|vitest)\b' +
    '|\bthere\s+(?:is|are|was|were)\s+no\s+(?:test|check|lint|type[\s-]?check|automated)\b' +
    '|\b(?:cannot|can\s*not|can''?t|could\s+not|couldn''?t|unable\s+to)\s+' +
    '(?:run|execute)\s+(?:the\s+|these\s+|this\s+)?(?:test|check|lint|type[\s-]?check)s?\b' +
    '|\b(?:test|check|lint)s?\s+(?:could\s+not|couldn''?t|cannot|can''?t)\s+' +
    'be\s+(?:run|executed)\b' +
    '|\bno\s+automated\s+(?:test|check)s?\b' +
    '|\bno\s+CI\s+(?:pipeline|job|step)\b', 'IgnoreCase')

# An instruction to state that no check exists is not the statement itself.
$Instruction = [regex]::new(
    '(?:^|[.!?]\s*)\s*if\s+no\b|\bsay\s+so\b|\bexplicitly\b|\band\s+why\b', 'IgnoreCase')

$SentenceSplit = [regex]::new('(?<=[.!?])\s+|\n+')

function Test-Echo([string]$Text) {
    foreach ($marker in $EchoMarkers) {
        if ($Text.Contains($marker)) { return $true }
    }
    return $false
}

function Test-Statement([string]$Text) {
    if ([string]::IsNullOrWhiteSpace($Text)) { return $false }
    if (Test-Echo $Text) { return $false }
    foreach ($sentence in $SentenceSplit.Split($Text)) {
        if ([string]::IsNullOrWhiteSpace($sentence)) { continue }
        if ($Instruction.IsMatch($sentence)) { continue }
        if ($NoCheck.IsMatch($sentence)) { return $true }
    }
    return $false
}

function Test-CheckCommand([string]$Command) {
    if ([string]::IsNullOrWhiteSpace($Command)) { return $false }
    $text = [regex]::Replace($Command, '"[^"]*"|''[^'']*''', ' ')
    $text = [regex]::Replace($text, '#.*', ' ')
    foreach ($segment in [regex]::Split($text, '[;&|\n\r]+')) {
        $words = @($segment -split '\s+' | Where-Object { $_ -ne '' })
        $index = 0
        while ($index -lt $words.Count -and
               $words[$index] -match '^[A-Za-z_][A-Za-z0-9_]*=\S*$') {
            $index++
        }
        if ($index -ge $words.Count) { continue }
        $first = ($words[$index] -replace '\\', '/')
        $first = (($first -split '/')[-1]).ToLowerInvariant()
        if ($Noise -contains $first) { continue }
        $joined = ($words[$index..($words.Count - 1)] -join ' ')
        foreach ($rx in $Spec) {
            if ($rx.IsMatch($joined)) { return $true }
        }
        if ($Generic.IsMatch($joined)) { return $true }
    }
    return $false
}

function Invoke-Scan([string]$TranscriptPath) {
    $result = @{ Mut = 0; Check = 0; Stmt = 0 }
    $seq = 0
    foreach ($line in [System.IO.File]::ReadLines($TranscriptPath)) {
        $text = $line.Trim()
        if (-not $text) { continue }
        $record = $null
        try { $record = $text | ConvertFrom-Json } catch { continue }
        if ($null -eq $record) { continue }

        $blocks = @()
        $isStringContent = $false
        $stringContent = $null
        $messageProp = $record.PSObject.Properties['message']
        if ($null -ne $messageProp -and $null -ne $messageProp.Value) {
            $contentProp = $messageProp.Value.PSObject.Properties['content']
            if ($null -ne $contentProp) {
                if ($contentProp.Value -is [string]) {
                    $isStringContent = $true
                    $stringContent = $contentProp.Value
                } else {
                    $blocks = @($contentProp.Value)
                }
            }
        }
        if ($isStringContent) {
            $seq++
            if (Test-Statement $stringContent) { $result.Stmt = $seq }
            continue
        }
        if ($blocks.Count -eq 0) {
            $topProp = $record.PSObject.Properties['content']
            if ($null -ne $topProp -and $topProp.Value -isnot [string]) {
                $blocks = @($topProp.Value)
            }
        }
        foreach ($block in $blocks) {
            if ($null -eq $block) { continue }
            $seq++
            $typeProp = $block.PSObject.Properties['type']
            $type = ''
            if ($null -ne $typeProp) { $type = [string]$typeProp.Value }
            if ($type -eq 'tool_use') {
                $nameProp = $block.PSObject.Properties['name']
                $name = ''
                if ($null -ne $nameProp) { $name = [string]$nameProp.Value }
                $toolInput = $null
                $inputProp = $block.PSObject.Properties['input']
                if ($null -ne $inputProp) { $toolInput = $inputProp.Value }
                if ($MutTools -contains $name) {
                    $result.Mut = $seq
                } elseif ($ShellTools -contains $name) {
                    $command = $null
                    if ($null -ne $toolInput) {
                        $cmdProp = $toolInput.PSObject.Properties['command']
                        if ($null -ne $cmdProp) { $command = [string]$cmdProp.Value }
                    }
                    if (Test-CheckCommand $command) { $result.Check = $seq }
                }
            } elseif ($type -eq 'text') {
                $textProp = $block.PSObject.Properties['text']
                if ($null -ne $textProp -and (Test-Statement ([string]$textProp.Value))) {
                    $result.Stmt = $seq
                }
            }
        }
    }
    return $result
}

function Get-CounterPath([string]$SessionId) {
    $tmp = $env:TMPDIR
    if (-not $tmp) { $tmp = $env:TMP }
    if (-not $tmp) { $tmp = $env:TEMP }
    if (-not $tmp) { $tmp = [System.IO.Path]::GetTempPath() }
    $safe = ($SessionId -replace '[^A-Za-z0-9._-]', '_')
    return [System.IO.Path]::Combine($tmp, "agent-security-pack-stopgate-$safe.count")
}

function Read-Counter([string]$Path) {
    try {
        $value = [System.IO.File]::ReadAllText($Path).Trim()
        if ($value -match '^\d+$') { return [int]$value }
        return 0
    } catch {
        return 0
    }
}

function Write-Counter([string]$Path, [int]$Value) {
    try {
        [System.IO.File]::WriteAllText($Path, [string]$Value)
    } catch {
    }
}

function Clear-Counter([string]$Path) {
    try { [System.IO.File]::Delete($Path) } catch {
    }
}

try {
    $payload = [Console]::In.ReadToEnd()
    if ([string]::IsNullOrWhiteSpace($payload)) { exit 0 }

    $data = $null
    try { $data = $payload | ConvertFrom-Json } catch { exit 0 }
    if ($null -eq $data) { exit 0 }

    $pathProp = $data.PSObject.Properties['transcript_path']
    if ($null -eq $pathProp) { exit 0 }
    $transcriptPath = [string]$pathProp.Value
    if ([string]::IsNullOrWhiteSpace($transcriptPath)) { exit 0 }
    if (-not [System.IO.File]::Exists($transcriptPath)) { exit 0 }

    $sessionId = 'unknown'
    $sessionProp = $data.PSObject.Properties['session_id']
    if ($null -ne $sessionProp -and $sessionProp.Value) {
        $sessionId = [string]$sessionProp.Value
    }
    $counter = Get-CounterPath $sessionId

    try {
        $scan = Invoke-Scan $transcriptPath
    } catch {
        Clear-Counter $counter
        exit 0
    }

    $finalStatement = $false
    $finalProp = $data.PSObject.Properties['last_assistant_message']
    if ($null -ne $finalProp) {
        $finalStatement = Test-Statement ([string]$finalProp.Value)
    }

    if ($scan.Mut -eq 0) {
        Clear-Counter $counter        # nothing was changed: nothing to verify
        exit 0
    }
    if ($scan.Check -gt $scan.Mut) {
        Clear-Counter $counter        # a check ran after the last change
        exit 0
    }
    if ($finalStatement -or $scan.Stmt -gt $scan.Mut) {
        Clear-Counter $counter        # the agent said no check exists / could run
        exit 0
    }

    $count = Read-Counter $counter
    if ($count -ge 2) {
        Clear-Counter $counter        # escape valve: at most two consecutive blocks
        exit 0
    }
    Write-Counter $counter ($count + 1)
    [Console]::Error.WriteLine($Sentinel + ': ' + $Reason)
    exit 2
} catch {
    exit 0
}
