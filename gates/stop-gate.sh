#!/usr/bin/env bash
# agent-security-pack / stop-gate (POSIX)
#
# Claude Code "Stop" hook. Blocks the end of a session that changed files but
# never ran a check or test command afterwards, so "did it work?" is answered
# by the agent instead of by the user.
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
# Requires python3 (or python, or `py -3`). Without one the gate is inactive
# and says so on stderr; it never blocks and never fails silently.
#
# USAGE: claude settings.json -> hooks.Stop -> this script. JSON payload on stdin.

PAYLOAD="$(cat 2>/dev/null)" || exit 0

# ---- locate a python 3 interpreter -----------------------------------------
PY_BIN=""; PY_PRE=""
for _c in python3 python; do
  if command -v "$_c" >/dev/null 2>&1 &&
     "$_c" -c 'import sys; sys.exit(0 if sys.version_info[0] == 3 else 1)' >/dev/null 2>&1; then
    PY_BIN="$_c"; PY_PRE=""; break
  fi
done
if [ -z "$PY_BIN" ] && command -v py >/dev/null 2>&1 &&
   py -3 -c 'import sys; sys.exit(0 if sys.version_info[0] == 3 else 1)' >/dev/null 2>&1; then
  PY_BIN="py"; PY_PRE="-3"
fi
if [ -z "$PY_BIN" ]; then
  echo "agent-security-pack stop-gate: no python 3 interpreter found; gate inactive." >&2
  exit 0
fi

# ---- decision core ----------------------------------------------------------
PROG="$(cat <<'PYEOF'
"""stop-gate core: read the Stop payload on stdin, print 'BLOCK: <reason>' on
stdout when the stop must be blocked. Any internal error prints nothing."""

import json
import os
import re
import sys

SENTINEL = "AGENT-SECURITY-PACK-STOP-GATE"
REASON = ("Files were changed but no test or check command ran afterwards. "
          "Run the project's check and test commands, then report what they printed. "
          "If no check exists for this change, say so explicitly and why.")
# Text that quotes the gate back at it is not the agent's own statement.
ECHO_MARKERS = (SENTINEL, "Files were changed but no test or check command ran")

MUT_TOOLS = ("Write", "Edit", "MultiEdit", "NotebookEdit")
SHELL_TOOLS = ("Bash", "Shell")

SPEC = [re.compile(p, re.I) for p in (
    r"\bpytest\b",
    r"\bnpm\s+(?:run\s+)?test\b",
    r"\bpnpm\s+(?:run\s+)?test\b",
    r"\byarn\s+(?:run\s+)?test\b",
    r"\bbun\s+(?:run\s+)?test\b",
    r"\bvitest\b",
    r"\bjest\b",
    r"\bmocha\b",
    r"\bgo\s+test\b",
    r"\bcargo\s+(?:test|check|clippy)\b",
    r"\bdotnet\s+test\b",
    r"\bmvn\s+test\b",
    r"\bgradlew?\s+test\b",
    r"\brspec\b",
    r"\bphpunit\b",
    r"\bmake\s+(?:test|check)\b",
    r"\btox\b",
    r"\bninja\s+test\b",
    r"\bctest\b",
    r"\btsc\s+--noEmit\b",
    r"\bruff\s+check\b",
    r"\beslint\b",
    r"\bmypy\b",
    r"\bpyright\b",
    r"\bbiome\s+check\b",
    r"\bdeno\s+check\b",
    r"\bswift\s+test\b",
    # The pack's own verifier. Precise on purpose: a script named verify.<ext>,
    # never the bare word "verify", which any command could contain.
    r"\bverify\.(?:sh|ps1|py|js|mjs|ts|rb|go)\b",
)]
GENERIC = re.compile(r"\b(?:tests?|checks?|lints?|linting|typecheck|type-check)\b", re.I)

# Commands that only read, print or move things are never a verification.
NOISE = frozenset((
    "echo", "printf", "cat", "head", "tail", "less", "more", "grep", "egrep", "fgrep",
    "rg", "ag", "ls", "dir", "find", "tree", "which", "where", "type", "pwd", "cd",
    "export", "set", "unset", "true", "false", ":", "sleep", "man", "history", "whoami",
    "date", "env", "printenv", "wc", "stat", "basename", "dirname", "realpath",
    "readlink", "sha256sum", "md5sum", "awk", "sed", "sort", "uniq", "cut", "tr",
    "xargs", "tee", "touch", "mkdir", "rm", "cp", "mv", "ln", "chmod", "chown", "git",
))

NO_CHECK = re.compile(
    r"\bno\s+(?:existing\s+|available\s+|configured\s+|automated\s+|project\s+)?"
    r"(?:test|check|lint|type[\s-]?check)s?\s+"
    r"(?:command|suite|runner|script|step|target|exist|exists|available|configured|"
    r"present|defined)\b"
    r"|\b(?:does|do)\s*n[o']?t\s+have\s+(?:any\s+|a\s+|the\s+)?"
    r"(?:test|check|lint|type[\s-]?check|pytest|jest|vitest)\b"
    r"|\bthere\s+(?:is|are|was|were)\s+no\s+(?:test|check|lint|type[\s-]?check|automated)\b"
    r"|\b(?:cannot|can\s*not|can'?t|could\s+not|couldn'?t|unable\s+to)\s+"
    r"(?:run|execute)\s+(?:the\s+|these\s+|this\s+)?(?:test|check|lint|type[\s-]?check)s?\b"
    r"|\b(?:test|check|lint)s?\s+(?:could\s+not|couldn'?t|cannot|can'?t)\s+"
    r"be\s+(?:run|executed)\b"
    r"|\bno\s+automated\s+(?:test|check)s?\b"
    r"|\bno\s+CI\s+(?:pipeline|job|step)\b",
    re.I)

# An instruction to state that no check exists is not the statement itself.
INSTRUCTION = re.compile(
    r"(?:^|[.!?]\s*)\s*if\s+no\b|\bsay\s+so\b|\bexplicitly\b|\band\s+why\b", re.I)

SENTENCE_SPLIT = re.compile(r"(?<=[.!?])\s+|\n+")


def is_echo(text):
    return any(marker in text for marker in ECHO_MARKERS)


def has_statement(text):
    """True when the agent asserted that no check exists / could not be run."""
    if not text or is_echo(text):
        return False
    for sentence in SENTENCE_SPLIT.split(text):
        if not sentence.strip():
            continue
        if INSTRUCTION.search(sentence):
            continue
        if NO_CHECK.search(sentence):
            return True
    return False


def looks_like_check(cmd):
    """True when a shell command plausibly runs a check or a test suite."""
    if not isinstance(cmd, str) or not cmd.strip():
        return False
    text = re.sub(r'"[^"]*"|\'[^\']*\'', " ", cmd)   # quoted literals are data
    text = re.sub(r"#.*", " ", text)                   # comments are data
    for segment in re.split(r"[;&|\n\r]+", text):
        words = segment.split()
        index = 0
        while index < len(words) and re.fullmatch(
                r"[A-Za-z_][A-Za-z0-9_]*=\S*", words[index]):
            index += 1
        if index >= len(words):
            continue
        first = words[index].replace("\\", "/").rsplit("/", 1)[-1].lower()
        if first in NOISE:
            continue
        joined = " ".join(words[index:])
        if any(rx.search(joined) for rx in SPEC):
            return True
        if GENERIC.search(joined):
            return True
    return False


def scan(transcript_path):
    """Return (last_mutation_seq, last_check_seq, last_statement_seq)."""
    last_mut = last_check = last_stmt = 0
    seq = 0
    with open(transcript_path, "r", encoding="utf-8", errors="replace") as handle:
        for line in handle:
            line = line.strip()
            if not line:
                continue
            try:
                record = json.loads(line)
            except Exception:
                continue
            if not isinstance(record, dict):
                continue
            blocks = []
            message = record.get("message")
            if isinstance(message, dict):
                content = message.get("content")
                if isinstance(content, list):
                    blocks = [b for b in content if isinstance(b, dict)]
                elif isinstance(content, str):
                    seq += 1
                    if has_statement(content):
                        last_stmt = seq
                    continue
            if not blocks and isinstance(record.get("content"), list):
                blocks = [b for b in record["content"] if isinstance(b, dict)]
            for block in blocks:
                seq += 1
                kind = block.get("type")
                if kind == "tool_use":
                    name = block.get("name")
                    tool_input = block.get("input")
                    if not isinstance(tool_input, dict):
                        tool_input = {}
                    if name in MUT_TOOLS:
                        last_mut = seq
                    elif name in SHELL_TOOLS:
                        if looks_like_check(tool_input.get("command")):
                            last_check = seq
                elif kind == "text":
                    text = block.get("text")
                    if isinstance(text, str) and has_statement(text):
                        last_stmt = seq
    return last_mut, last_check, last_stmt


def counter_path(session_id):
    tmp = (os.environ.get("TMPDIR") or os.environ.get("TMP")
           or os.environ.get("TEMP") or "/tmp")
    safe = re.sub(r"[^A-Za-z0-9._-]", "_", session_id or "unknown")
    return os.path.join(tmp, "agent-security-pack-stopgate-%s.count" % safe)


def read_counter(path):
    try:
        with open(path, "r") as handle:
            value = handle.read().strip()
        return int(value) if value.isdigit() else 0
    except Exception:
        return 0


def write_counter(path, value):
    try:
        with open(path, "w") as handle:
            handle.write(str(value))
    except Exception:
        pass


def clear_counter(path):
    try:
        os.remove(path)
    except Exception:
        pass


def main():
    try:
        payload = sys.stdin.read()
    except Exception:
        return 0
    try:
        data = json.loads(payload)
    except Exception:
        return 0
    if not isinstance(data, dict):
        return 0
    transcript_path = data.get("transcript_path")
    if not isinstance(transcript_path, str) or not transcript_path.strip():
        return 0
    session_id = data.get("session_id")
    if not isinstance(session_id, str):
        session_id = "unknown"
    path = counter_path(session_id)

    try:
        last_mut, last_check, last_stmt = scan(transcript_path)
    except Exception:
        clear_counter(path)
        return 0

    final = data.get("last_assistant_message")
    final_statement = isinstance(final, str) and has_statement(final)

    if last_mut == 0:
        clear_counter(path)          # nothing was changed: nothing to verify
        return 0
    if last_check > last_mut:
        clear_counter(path)          # a check ran after the last change
        return 0
    if final_statement or last_stmt > last_mut:
        clear_counter(path)          # the agent said no check exists / could run
        return 0

    count = read_counter(path)
    if count >= 2:
        clear_counter(path)          # escape valve: at most two consecutive blocks
        return 0
    write_counter(path, count + 1)
    sys.stdout.write("BLOCK: %s: %s\n" % (SENTINEL, REASON))
    return 0


try:
    sys.exit(main())
except Exception:
    sys.exit(0)
PYEOF
)"

OUT="$(printf '%s' "$PAYLOAD" | "$PY_BIN" $PY_PRE -c "$PROG" 2>/dev/null)"
RC=$?
if [ "$RC" -eq 0 ]; then
  case "$OUT" in
    BLOCK:*)
      printf '%s\n' "${OUT#BLOCK: }" >&2
      exit 2
      ;;
  esac
fi
exit 0
