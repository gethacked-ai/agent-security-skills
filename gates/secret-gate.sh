#!/usr/bin/env bash
# agent-security-pack / secret-gate (POSIX)
#
# Claude Code "PreToolUse" hook on Write and Edit. Blocks a credential being
# written into a file. Behavioural twin of secret-gate.ps1.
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
# Requires python3 (or python, or `py -3`). Without one the gate is inactive
# and says so on stderr; it never blocks and never fails silently.
#
# USAGE: claude settings.json -> hooks.PreToolUse -> this script. Payload on stdin.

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
  echo "agent-security-pack secret-gate: no python 3 interpreter found; gate inactive." >&2
  exit 0
fi

# ---- decision core ----------------------------------------------------------
PROG="$(cat <<'PYEOF'
"""secret-gate core: read the PreToolUse payload on stdin, print
'BLOCK: <reason>' on stdout when the write must be blocked. Never raises."""

import json
import os
import re
import sys

# Targets that cannot hold a tracked credential, or that are not source files.
SKIP_DIRS = (
    "node_modules/", ".git/", "dist/", "build/", "target/", "venv/", ".venv/",
    "__pycache__/", ".tox/", ".mypy_cache/", ".pytest_cache/", ".ruff_cache/",
    "site-packages/", "vendor/", ".gradle/", ".next/", ".terraform/",
)
LOCK_NAMES = frozenset((
    "package-lock.json", "npm-shrinkwrap.json", "yarn.lock", "pnpm-lock.yaml",
    "bun.lock", "bun.lockb", "poetry.lock", "pipfile.lock", "uv.lock",
    "cargo.lock", "composer.lock", "go.sum", "gemfile.lock",
))
BINARY_EXTENSIONS = frozenset((
    ".png", ".jpg", ".jpeg", ".gif", ".webp", ".ico", ".pdf", ".zip", ".gz",
    ".woff", ".woff2", ".mp4", ".mp3",
))

# High-confidence credential shapes. Order is the order they are reported.
PATTERNS = (
    ("AWS access key id", re.compile(r"AKIA[0-9A-Z]{16}")),
    ("GitHub token", re.compile(r"gh[pousr]_[A-Za-z0-9]{20,}")),
    ("Google API key", re.compile(r"AIza[0-9A-Za-z_\-]{30,}")),
    ("Slack token", re.compile(r"xox[baprs]-[A-Za-z0-9\-]{10,}")),
    ("private key", re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----")),
    ("Stripe live key", re.compile(r"sk_live_[A-Za-z0-9]{16,}")),
    ("JSON Web Token", re.compile(
        r"eyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}")),
)

# A key name that means "this is a credential".
GENERIC = re.compile(
    r"(?<![A-Za-z0-9_.\-])"
    r"[A-Za-z0-9_.\-]{0,48}?"
    r"(?:secret(?:[_-]?key)?|password|passwd|api[_-]?key|apikey|access[_-]?key|"
    r"access[_-]?token|auth[_-]?key|auth[_-]?token|private[_-]?key|client[_-]?secret)"
    r"(?![A-Za-z0-9_])"
    r"[\"']?\s*[:=]{1,2}\s*[\"']?"
    r"(?P<val>[A-Za-z0-9+/=_\-.!@#$%^&*~]{24,})",
    re.I)

# Values that are obviously examples rather than live credentials.
PLACEHOLDERS = (
    "example", "placeholder", "changeme", "your-", "your_", "xxx", "dummy",
    "sample", "fake", "test-", "<", ">", "${", "{{", "redacted", "todo",
    "replaceme", "notreal", "sanitized",
)


def is_placeholder(value):
    if not value:
        return True
    lowered = value.lower()
    for marker in PLACEHOLDERS:
        if marker in lowered:
            return True
    return len(set(value)) == 1


def normalise(path):
    return path.replace("\\", "/")


def is_env_example(path):
    base = normalise(path).rsplit("/", 1)[-1].lower()
    if base in (".env.example", ".env.sample", ".env.template"):
        return True
    return bool(re.match(r"^\.env\..*\.example$", base))


def is_test_fixture(path):
    """A throwaway key in a test tree is a fixture, not a live credential."""
    lowered = normalise(path).lower()
    for marker in ("/test/", "/tests/", "/spec/", "/specs/", "/fixture",
                   "/__fixtures__/", "/testdata/", "/examples/"):
        if marker in lowered:
            return True
    base = lowered.rsplit("/", 1)[-1]
    return bool(re.search(
        r"(?:^|[._-])(?:test|tests|spec|fixture|fixtures|example|examples)"
        r"(?:[._-]|$)", base))


def is_tracked_source(path):
    lowered = normalise(path).lower()
    for directory in SKIP_DIRS:
        if directory in lowered:
            return False
    base = lowered.rsplit("/", 1)[-1]
    if base in LOCK_NAMES:
        return False
    if os.path.splitext(base)[1] in BINARY_EXTENSIONS:
        return False
    return True


def looks_credible(value):
    """A long, mixed, non-placeholder value assigned to a credential name."""
    if len(value) < 24:
        return False
    if is_placeholder(value):
        return False
    if "://" in value:
        return False
    if value.startswith("/") or "./" in value:
        return False
    if not any(c.isdigit() for c in value):
        return False
    if not any(c.isalpha() for c in value):
        return False
    return len(set(value)) >= 8


def detect(text, path):
    """Return the class name of the first credential found, or None."""
    for name, pattern in PATTERNS:
        match = pattern.search(text)
        if not match:
            continue
        if name == "private key":
            window = text[match.start():match.start() + 2000]
            if is_placeholder(window):
                continue
            if is_test_fixture(path):
                continue
        elif is_placeholder(match.group(0)):
            continue
        return name
    for match in GENERIC.finditer(text):
        if looks_credible(match.group("val")):
            return "credential assigned to a secret-like name"
    return None


def message(class_name, path):
    safe = path.replace("\n", " ").replace("\r", " ")
    return ("agent-security-pack secret-gate: blocked the write to %s. "
            "The text looks like a %s.\n"
            "Do not write credentials into files. Put the value in an environment "
            "variable or a secret manager and reference it by name.\n"
            "If this value was ever committed or pushed, rotate it now: treat it "
            "as public." % (safe, class_name))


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

    tool = data.get("tool_name")
    if not isinstance(tool, str) or tool.lower() not in ("write", "edit", "multiedit"):
        return 0

    tool_input = data.get("tool_input")
    if not isinstance(tool_input, dict):
        return 0
    path = tool_input.get("file_path")
    if not isinstance(path, str) or not path.strip():
        return 0

    chunks = []
    if tool == "Write":
        content = tool_input.get("content")
        if isinstance(content, str):
            chunks.append(content)
    elif tool == "Edit":
        new_string = tool_input.get("new_string")
        if isinstance(new_string, str):
            chunks.append(new_string)
    else:
        edits = tool_input.get("edits")
        if isinstance(edits, list):
            for edit in edits:
                if isinstance(edit, dict):
                    new_string = edit.get("new_string")
                    if isinstance(new_string, str):
                        chunks.append(new_string)
    if not chunks:
        return 0

    text = "\n".join(chunks)
    if not text.strip():
        return 0

    if is_env_example(path) or not is_tracked_source(path):
        return 0

    class_name = detect(text, path)
    if class_name is None:
        return 0
    sys.stdout.write("BLOCK: " + message(class_name, path) + "\n")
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
