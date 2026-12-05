# Shared shell helpers for the pack's installer, uninstaller and verifier.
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

# ------------------------------------------------------------- path model --
#
# A path may arrive in three dialects: POSIX ("/usr/local"), a Windows drive
# ("C:/Users/x" or "C:\Users\x") and a Windows UNC path ("\\server\share").
# canonical_path reduces all of them to the one form the pack compares and
# prints:
#
#   POSIX     /home/user/x
#   Windows   C:/Users/x          (drive letter upper-cased, "/" separators)
#   UNC       //server/share
#
# On Windows the Git Bash shell reports a directory as "/c/Users/x" while the
# same directory may be named "C:/Users/x". Both collapse to "C:/Users/x", so
# a receipt never shows the same place twice in two spellings and a path
# built from one dialect is recognised as the path given in another.

PACK_PATH_UNAME="$(uname -s 2>/dev/null || printf '')"
PACK_ON_WINDOWS=0
case "${OSTYPE:-}" in
  msys*|cygwin*) PACK_ON_WINDOWS=1 ;;
esac
if [ "$PACK_ON_WINDOWS" -eq 0 ]; then
  case "$PACK_PATH_UNAME" in
    MINGW*|MSYS*|CYGWIN*) PACK_ON_WINDOWS=1 ;;
  esac
fi

# canonical_path <path> - the one form a path is compared and printed in.
canonical_path() {
  local p="$1" d
  p="${p//\\//}"                      # a backslash separates on Windows
  if [ "$PACK_ON_WINDOWS" -eq 1 ]; then
    case "$p" in
      /[A-Za-z]/*)
        # "/c/dir" is how the Git Bash shell spells "C:/dir". Only rewrite it
        # when the drive it names really exists.
        d="${p:1:1}"
        if [ -d "${d}:/" ]; then
          p="$(printf '%s' "$d" | tr '[:lower:]' '[:upper:]'):${p:2}"
        fi
        ;;
      /[A-Za-z])
        d="${p:1:1}"
        if [ -d "${d}:/" ]; then
          p="$(printf '%s' "$d" | tr '[:lower:]' '[:upper:]'):/"
        fi
        ;;
      [a-z]:/*) p="$(printf '%s' "${p:1:1}" | tr '[:lower:]' '[:upper:]')${p:2}" ;;
    esac
  fi
  while [ "${p%/}" != "$p" ] && [ "${#p}" -gt 1 ]; do p="${p%/}"; done
  printf '%s\n' "$p"
}

# pack_path_is_absolute <path> - 0 when the path names a location on its own,
# in any of the accepted dialects: POSIX absolute ("/usr/local"), Windows
# drive-absolute ("C:/Users/x", "C:\Users\x") and Windows UNC
# ("\\server\share", "//server/share"). A drive-relative path ("C:dir") is
# not absolute: it is resolved against the current directory of the drive.
pack_path_is_absolute() {
  local p="${1//\\//}"
  case "$p" in
    /*)          return 0 ;;
    [A-Za-z]:/*) return 0 ;;
  esac
  return 1
}

# pack_path_key <path> - a key that is equal for two paths that denote the
# same location. Windows paths are case-insensitive, POSIX paths are not.
pack_path_key() {
  local p
  p="$(canonical_path "$1")"
  if [ "$PACK_ON_WINDOWS" -eq 1 ]; then
    case "$p" in
      [A-Za-z]:*|//*) printf '%s\n' "$(printf '%s' "$p" | tr '[:upper:]' '[:lower:]')" ;;
      *)             printf '%s\n' "$p" ;;
    esac
  else
    printf '%s\n' "$p"
  fi
}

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
  if [ -n "${HOME:-}" ]; then printf '%s' "$(canonical_path "$HOME")"
  elif [ -n "${USERPROFILE:-}" ]; then printf '%s' "$(canonical_path "$USERPROFILE")"
  else printf '%s' "$(canonical_path "$PWD")"
  fi
}

repo_root() {
  if command -v git >/dev/null 2>&1; then
    local top
    if top=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$top" ]; then
      printf '%s' "$(canonical_path "$top")"; return
    fi
  fi
  printf '%s' "$(canonical_path "$PWD")"
}

# resolve_under <base> <value> - absolute path for a manifest path value.
# An absolute value is used as given; a relative one is joined to the base.
resolve_under() { # base value
  case "$2" in
    "~/"*) printf '%s' "$(canonical_path "$HOME_DIR/${2#\~/}")" ;;
    *)
      if pack_path_is_absolute "$2"; then
        printf '%s' "$(canonical_path "$2")"
      else
        printf '%s' "$(canonical_path "$1/$2")"
      fi
      ;;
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
    if ! pack_path_is_absolute "$f"; then f="$REPO_ROOT/$f"; fi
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
