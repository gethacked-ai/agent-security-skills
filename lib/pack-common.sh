# Shared shell helpers for the pack's installer and uninstaller.
#
# Sourced, never executed. Every function here is side-effect free unless its
# name says otherwise; the caller owns the state.

# ------------------------------------------------------------------ output

die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
say() { printf '%s\n' "$*"; }
hdr() { printf '\n== %s ==\n' "$*"; }
act() { printf '   %s\n' "$*"; }

# add_backup <path> - record a backup for the receipt.
add_backup() { BACKUPS="${BACKUPS}${1}
"; }

# ------------------------------------------------------------- file access

# Exact bytes of a file (trailing newlines preserved) via a sentinel.
read_file_exact() { # file -> stdout
  local content
  content=$(cat -- "$1"; printf 'X')
  printf '%s' "${content%X}"
}

# Strip trailing CR/LF characters from a string.
strip_trailing_eol() {
  local s="$1"
  while :; do
    case "$s" in
      *$'\n') s="${s%$'\n'}" ;;
      *$'\r') s="${s%$'\r'}" ;;
      *) break ;;
    esac
  done
  printf '%s' "$s"
}

# Number of occurrences of a literal string in a file (0 when there are none).
# grep exits non-zero when it finds nothing, so the pipeline is guarded.
count_occurrences() { # needle file
  local n
  n=$(grep -o -F -e "$1" -- "$2" 2>/dev/null | wc -l | tr -d ' ') || n=0
  printf '%s' "${n:-0}"
}

# Byte offset of the first occurrence of a literal string (empty when absent).
byte_offset() { # needle file
  grep -b -o -F -e "$1" -- "$2" 2>/dev/null | head -1 | cut -d: -f1 || true
}

# ------------------------------------------------------------- environment

home_dir() {
  if [ -n "${HOME:-}" ]; then printf '%s' "$HOME"
  elif [ -n "${USERPROFILE:-}" ]; then printf '%s' "$USERPROFILE"
  else printf '%s' "$PWD"
  fi
}

repo_root() {
  if command -v git >/dev/null 2>&1; then
    local top
    if top=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$top" ]; then
      printf '%s' "$top"; return
    fi
  fi
  printf '%s' "$PWD"
}

# resolve_under <base> <value> - absolute path for a manifest path value.
resolve_under() { # base value
  case "$2" in
    /*|[A-Za-z]:[\\/]*) printf '%s' "$2" ;;
    "~/"*) printf '%s/%s' "$HOME_DIR" "${2#\~/}" ;;
    *) printf '%s/%s' "$1" "$2" ;;
  esac
}

# ---------------------------------------------------------- target resolve

valid_target() { case "$1" in claude|agents|gemini|copilot) return 0 ;; *) return 1 ;; esac; }

# route_field <target> <field> - read one routing field from the flat manifest.
route_field() { jget "$FLAT" "routing.$1.$2"; }

# detect_target - pick an agent family, never guess silently.
# Sets DETECT_REASON and prints the target on stdout.
detect_target() {
  local t f reply
  for t in claude agents gemini copilot; do
    f=$(route_field "$t" instruction_file)
    [ -n "$f" ] || continue
    case "$f" in
      /*|[A-Za-z]:[\\/]*) ;;
      *) f="$REPO_ROOT/$f" ;;
    esac
    if [ -f "$f" ]; then
      DETECT_REASON="existing instruction file in the repository: $f"
      printf '%s' "$t"; return
    fi
  done
  if command -v claude >/dev/null 2>&1; then
    DETECT_REASON="claude CLI found on PATH"; printf 'claude'; return
  fi
  if command -v codex >/dev/null 2>&1 || command -v agents >/dev/null 2>&1; then
    DETECT_REASON="codex/agents CLI found on PATH"; printf 'agents'; return
  fi
  if command -v gemini >/dev/null 2>&1; then
    DETECT_REASON="gemini CLI found on PATH"; printf 'gemini'; return
  fi
  if command -v copilot >/dev/null 2>&1; then
    DETECT_REASON="copilot CLI found on PATH"; printf 'copilot'; return
  fi
  reply=""
  printf '%s' "$DETECT_PROMPT" >&2
  if [ -t 0 ]; then
    read -r reply || reply=""
  elif [ -r /dev/tty ]; then
    read -r reply < /dev/tty || reply=""
  fi
  reply=$(printf '%s' "$reply" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')
  if [ -n "$reply" ] && valid_target "$reply"; then
    DETECT_REASON="chosen at the prompt"; printf '%s' "$reply"; return
  fi
  DETECT_REASON="no agent detected and no answer given"
  printf '\n' >&2
  warn "Could not detect the agent family and no answer was given."
  warn "DEFAULTING TO 'claude' - pass --target to choose explicitly."
  printf 'claude'
}
