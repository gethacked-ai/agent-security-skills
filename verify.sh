#!/usr/bin/env bash
#
# verify.sh - post-install self-test for the agent-security-skills pack.
#
# Offline by design: it opens no sockets, writes nothing outside a private
# temporary directory, and never prints the contents of an instruction file,
# a settings file or any secret. It prints a receipt the operator can read.
#
# Usage:  ./verify.sh --target <claude|agents|gemini|copilot> [options]
#
# Exit codes:
#   0  every required check passed
#   1  at least one required check FAILED
#   2  the script could not run (missing manifest, unparseable JSON, bad usage)
#
# Path model:
#   --root            the pack root (default: the directory holding this script)
#   project paths     "CLAUDE.md", ".claude/skills" ... resolved against the
#                     current working directory (the install target)
#   personal paths    "~/.claude/CLAUDE.md" ... resolved against $HOME
#
# The shared tooling and the check bodies live in lib/ next to this script and
# are located relative to the script, so a freshly cloned pack works without
# installation. The script deliberately does its parsing in a small number of
# awk passes so that a run costs a handful of process spawns rather than
# hundreds.
#
set -euo pipefail

SCRIPT_NAME="$(basename -- "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
LIB_DIR="$SCRIPT_DIR/lib"

if [ ! -d "$LIB_DIR" ]; then
  printf '%s: cannot run: pack library not found: %s\n' "$SCRIPT_NAME" "$LIB_DIR" >&2
  exit 2
fi
# shellcheck source=lib/verify-common.sh
. "$LIB_DIR/verify-common.sh"
# shellcheck source=lib/verify-checks.sh
. "$LIB_DIR/verify-checks.sh"

# ---------------------------------------------------------------- usage ----

usage() {
  cat <<'USAGE'
Usage: verify.sh --target <claude|agents|gemini|copilot> [options]

  --target <name>            Agent family to verify against (required).
  --root <path>              Pack root. Default: the directory containing this script.
  --skills-dir <path>        Override the installed skills directory to verify.
  --instruction-file <path>  Override the instruction file to verify.
  --settings <path>          Settings JSON to inspect for gates.
  --json                     Emit machine-readable JSON instead of the receipt.
  -h, --help                 Show this help.

Project-relative paths from manifest.routing are resolved against the current
working directory (the install target). Personal ('~') paths resolve against
$HOME. Exit codes: 0 all required checks passed, 1 a required check failed,
2 the script could not run.
USAGE
}

die_run() {
  printf '%s: cannot run: %s\n' "$SCRIPT_NAME" "$1" >&2
  exit 2
}

# ------------------------------------------------------------ arguments ----

TARGET=""
ROOT="$SCRIPT_DIR"
SKILLS_DIR_OVERRIDE=""
INSTRUCTION_OVERRIDE=""
SETTINGS_OVERRIDE=""
JSON_OUT=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --target)             [ "$#" -ge 2 ] || die_run "--target needs a value"; TARGET="$2"; shift 2 ;;
    --target=*)           TARGET="${1#*=}"; shift ;;
    --root)               [ "$#" -ge 2 ] || die_run "--root needs a value"; ROOT="$2"; shift 2 ;;
    --root=*)             ROOT="${1#*=}"; shift ;;
    --skills-dir)         [ "$#" -ge 2 ] || die_run "--skills-dir needs a value"; SKILLS_DIR_OVERRIDE="$2"; shift 2 ;;
    --skills-dir=*)       SKILLS_DIR_OVERRIDE="${1#*=}"; shift ;;
    --instruction-file)   [ "$#" -ge 2 ] || die_run "--instruction-file needs a value"; INSTRUCTION_OVERRIDE="$2"; shift 2 ;;
    --instruction-file=*) INSTRUCTION_OVERRIDE="${1#*=}"; shift ;;
    --settings)           [ "$#" -ge 2 ] || die_run "--settings needs a value"; SETTINGS_OVERRIDE="$2"; shift 2 ;;
    --settings=*)         SETTINGS_OVERRIDE="${1#*=}"; shift ;;
    --json)               JSON_OUT=1; shift ;;
    -h|--help)            usage; exit 0 ;;
    *)                    die_run "unknown argument '$1' (try --help)" ;;
  esac
done

[ -n "$TARGET" ] || { usage >&2; die_run "--target is required"; }

case "$TARGET" in
  claude|agents|gemini|copilot) ;;
  *) die_run "unknown target '$TARGET' (expected claude, agents, gemini or copilot)" ;;
esac

# Resolve --root to an absolute path. This never creates anything: the
# verifier writes nothing outside its temporary directory.
if [ -d "$ROOT" ]; then
  ROOT="$(cd -- "$ROOT" && pwd -P)" || die_run "--root '$ROOT' is not a directory"
elif ! pack_path_is_absolute "$ROOT"; then
  ROOT="$PWD/$ROOT"
fi
ROOT="$(canonical_path "$ROOT")"
BASE="$(canonical_path "$(pwd -P)")"   # the install target: project paths resolve here
HOME_DIR="${HOME:-}"
if [ -n "$HOME_DIR" ]; then HOME_DIR="$(canonical_path "$HOME_DIR")"; fi

# ------------------------------------------------------------- workspace ---

WORK="$(mktemp -d 2>/dev/null || mktemp -d -t agentsecurityverify)" \
  || die_run "cannot create a temporary directory"
cleanup() { rm -rf -- "$WORK"; }
trap cleanup EXIT INT TERM

RESULTS="$WORK/results.tsv"
ROWS="$WORK/rows.tsv"
TSV="$WORK/manifest.tsv"
: > "$RESULTS"
: > "$ROWS"

# ----------------------------------------------------------- load manifest --

MANIFEST="$ROOT/manifest.json"
[ -f "$MANIFEST" ] || die_run "manifest not found: $MANIFEST"
awk -f "$LIB_DIR/json.awk" "$MANIFEST" > "$TSV" 2> "$WORK/manifest.err" \
  || die_run "manifest.json is not parseable JSON: $MANIFEST ($(head -n 1 "$WORK/manifest.err" 2>/dev/null || echo 'parse error'))"

# One pass turns the manifest into shell variables. Values are single-quoted
# with the standard '\'' escape, so eval cannot be used to inject commands.
eval "$(awk -f "$LIB_DIR/summary.awk" -v target="$TARGET" "$TSV")"

[ -n "${PACK_NAME:-}" ]   || die_run "manifest.json has no pack.name"
[ -n "${PACK_VERSION:-}" ] || die_run "manifest.json has no pack.version"
[ -n "${RT_FILE:-}" ]     || die_run "manifest.json has no routing.$TARGET.file"

SKILL_COUNT="${SKILL_COUNT:-0}"
ROUTING_TARGET_COUNT="${ROUTING_TARGET_COUNT:-0}"
GATES_EVENT_COUNT="${GATES_EVENT_COUNT:-0}"

# ------------------------------------------------------------ path set-up --

if [ -n "$INSTRUCTION_OVERRIDE" ]; then
  INSTRUCTION_FILE="$(abspath "$INSTRUCTION_OVERRIDE" "$BASE")"
else
  INSTRUCTION_FILE="$(abspath "${RT_INSTR:-}" "$BASE")"
  if [ ! -f "$INSTRUCTION_FILE" ] && [ -n "${RT_PERSONAL_INSTR:-}" ] && [ -n "$HOME_DIR" ]; then
    personal_candidate="$(canonical_path "$HOME_DIR/${RT_PERSONAL_INSTR#\~/}")"
    if [ -f "$personal_candidate" ]; then INSTRUCTION_FILE="$personal_candidate"; fi
  fi
fi

PROJECT_SKILL_DIR="$(abspath "${RT_SKILLDIR:-}" "$BASE")"
PERSONAL_SKILL_DIR=""
if [ -n "${RT_PERSONAL_SKILLDIR:-}" ] && [ -n "$HOME_DIR" ]; then
  PERSONAL_SKILL_DIR="$(canonical_path "$HOME_DIR/$RT_PERSONAL_SKILLDIR")"
fi

if [ -n "$SKILLS_DIR_OVERRIDE" ]; then
  SKILLS_DIR="$(abspath "$SKILLS_DIR_OVERRIDE" "$BASE")"
elif [ -d "$PROJECT_SKILL_DIR" ]; then
  SKILLS_DIR="$PROJECT_SKILL_DIR"
elif [ -n "$PERSONAL_SKILL_DIR" ] && [ -d "$PERSONAL_SKILL_DIR" ]; then
  SKILLS_DIR="$PERSONAL_SKILL_DIR"
else
  SKILLS_DIR="$PROJECT_SKILL_DIR"
fi

if [ -n "$SETTINGS_OVERRIDE" ]; then
  SETTINGS_FILE="$(abspath "$SETTINGS_OVERRIDE" "$BASE")"
elif [ "$TARGET" = "claude" ]; then
  SETTINGS_FILE="$BASE/.claude/settings.json"
  if [ ! -f "$SETTINGS_FILE" ] && [ -n "$HOME_DIR" ] && [ -f "$HOME_DIR/.claude/settings.json" ]; then
    SETTINGS_FILE="$HOME_DIR/.claude/settings.json"
  fi
else
  SETTINGS_FILE=""
fi

# ------------------------------------------------- shared frontmatter pass --

FM_NAME=(); FM_VER=(); FM_DESC=()
SKILL_FILES=()
: > "$WORK/skillmap.tsv"
i=0
while [ "$i" -lt "$SKILL_COUNT" ]; do
  eval "sname=\${SKILL_${i}_NAME}"
  eval "sdir=\${SKILL_${i}_DIR:-}"
  [ -n "$sdir" ] || sdir="skills/$sname"
  if [ -f "$ROOT/$sdir/SKILL.md" ]; then
    printf '%s\t%s\n' "$i" "$ROOT/$sdir/SKILL.md" >> "$WORK/skillmap.tsv"
    SKILL_FILES+=("$ROOT/$sdir/SKILL.md")
  fi
  i=$((i + 1))
done
if [ "${#SKILL_FILES[@]}" -gt 0 ]; then
  while IFS=$'\t' read -r _idx _field _value; do
    case "$_field" in
      name)        FM_NAME["$_idx"]="$_value" ;;
      version)     FM_VER["$_idx"]="$_value" ;;
      description) FM_DESC["$_idx"]="$_value" ;;
    esac
  done < <(awk -f "$LIB_DIR/fm_all.awk" "$WORK/skillmap.tsv" "${SKILL_FILES[@]}")
fi

# ---------------------------------------------------------- shared passes ---

# Routing marker counts: every routing file plus the instruction file.
MARK_FILES=(); MARK_LABELS=()
i=0
while [ "$i" -lt "$ROUTING_TARGET_COUNT" ]; do
  eval "rf=\${ROUTING_FILE_${i}}"
  eval "rt=\${ROUTING_TARGET_${i}}"
  MARK_FILES+=("$ROOT/$rf")
  MARK_LABELS+=("$rt")
  i=$((i + 1))
done
MARK_FILES+=("$INSTRUCTION_FILE")
MARK_LABELS+=("instruction")
MARK_RAW=""
MARK_EXIST=(); MARK_ARGS=()
i=0
while [ "$i" -lt "${#MARK_FILES[@]}" ]; do
  f="${MARK_FILES[$i]}"
  if [ -f "$f" ]; then
    MARK_EXIST+=("$i")
    MARK_ARGS+=("$f")
  fi
  i=$((i + 1))
done
if [ "${#MARK_ARGS[@]}" -gt 0 ]; then
  MARK_RAW="$(awk -f "$LIB_DIR/markers.awk" \
    -v bm='<!-- agent-security-pack:begin -->' \
    -v em='<!-- agent-security-pack:end -->' \
    -v vm="<!-- pack-version: $PACK_VERSION -->" "${MARK_ARGS[@]}")"
fi
MARK_CB=(); MARK_CE=(); MARK_CV=(); MARK_LB=(); MARK_LE=()
mi=0
while IFS=$'\t' read -r _p _cb _ce _cv _lb _le; do
  [ -n "$_p" ] || continue
  orig="${MARK_EXIST[$mi]:-$mi}"
  MARK_CB[$orig]="${_cb:-0}"; MARK_CE[$orig]="${_ce:-0}"; MARK_CV[$orig]="${_cv:-0}"
  MARK_LB[$orig]="${_lb:-0}"; MARK_LE[$orig]="${_le:-0}"
  mi=$((mi + 1))
done <<< "$MARK_RAW"

# Markdown files and their links, resolved relative to each file's directory.
MD_LIST="$WORK/mdlist.txt"
MD_FILES=()
N_MD=0
if [ -d "$ROOT/skills" ]; then
  find "$ROOT/skills" -type f -name '*.md' | LC_ALL=C sort > "$MD_LIST"
  while IFS= read -r md; do
    [ -n "$md" ] || continue
    MD_FILES+=("$md")
    N_MD=$((N_MD + 1))
  done < "$MD_LIST"
else
  : > "$MD_LIST"
fi
LINKS_RAW=""
if [ "${#MD_FILES[@]}" -gt 0 ]; then
  LINKS_RAW="$(awk -f "$LIB_DIR/links_all.awk" "${MD_FILES[@]}")"
fi

# --------------------------------------------------------------- execute ---

check_integrity
check_links
check_routing_block
check_installed_skills
check_routing_merged
check_discovery
check_gates

# --------------------------------------------------------------- verdict ---

N_PASS=0; N_FAIL=0; N_SKIP=0; N_OPT_SKIP=0
REQUIRED_FAIL=0
while IFS=$'\t' read -r _id status _name _summary; do
  if [ "$_id" = "7" ]; then
    # The gate check is optional and never fails the run.
    [ "$status" = "SKIP" ] && N_OPT_SKIP=$((N_OPT_SKIP + 1))
    continue
  fi
  case "$status" in
    PASS) N_PASS=$((N_PASS + 1)) ;;
    FAIL) N_FAIL=$((N_FAIL + 1)); REQUIRED_FAIL=1 ;;
    *)    N_SKIP=$((N_SKIP + 1)) ;;
  esac
done < "$RESULTS"

if [ "$REQUIRED_FAIL" -eq 0 ]; then
  RESULT="PASS"; EXIT_CODE=0
else
  RESULT="FAIL"; EXIT_CODE=1
fi

if [ "$JSON_OUT" -eq 1 ]; then
  awk -f "$LIB_DIR/emit_json.awk" \
    -v pack="$PACK_NAME" -v ver="$PACK_VERSION" -v target="$TARGET" -v root="$ROOT" \
    -v sdir="$SKILLS_DIR" -v ifile="$INSTRUCTION_FILE" -v result="$RESULT" -v code="$EXIT_CODE" \
    "$ROWS" "$RESULTS"
  exit "$EXIT_CODE"
fi

printf '\n=== %s %s - post-install self-test ===\n' "$PACK_NAME" "$PACK_VERSION"
printf 'target        : %s\n' "$TARGET"
printf 'pack root     : %s\n' "$ROOT"
printf 'base (cwd)    : %s\n' "$BASE"
printf 'skills dir    : %s\n' "$SKILLS_DIR"
printf 'instruction   : %s\n' "$INSTRUCTION_FILE"
printf 'settings      : %s\n' "${SETTINGS_FILE:-<none>}"
printf '\n'
printf '%-4s %-24s %-6s %s\n' "#" "CHECK" "STATUS" "SUMMARY"
printf '%-4s %-24s %-6s %s\n' "----" "------------------------" "------" "-------"
while IFS=$'\t' read -r id status name summary; do
  printf '%-4s %-24s %-6s %s\n' "$id" "$name" "$status" "$summary"
done < "$RESULTS"

if [ -s "$ROWS" ]; then
  printf '\nDETAIL\n'
  while IFS=$'\t' read -r id status detail; do
    printf '  [%s] %s: %s\n' "$status" "$id" "$detail"
  done < "$ROWS"
fi

printf '\n'
if [ "$RESULT" = "PASS" ]; then
  printf 'PACK %s %s — target: %s — RESULT: PASS (%d required checks passed, %d skipped)\n' \
    "$PACK_NAME" "$PACK_VERSION" "$TARGET" "$N_PASS" "$N_SKIP"
else
  printf 'PACK %s %s — target: %s — RESULT: FAIL (%d required check(s) failed, %d passed, %d skipped)\n' \
    "$PACK_NAME" "$PACK_VERSION" "$TARGET" "$N_FAIL" "$N_PASS" "$N_SKIP"
fi
[ "$N_OPT_SKIP" -gt 0 ] && printf 'note: %d optional check skipped (gates are optional and off by default)\n' "$N_OPT_SKIP"

exit "$EXIT_CODE"
