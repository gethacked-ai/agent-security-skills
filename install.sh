#!/usr/bin/env bash
# Agent Security Skills - installer.
#
# Installs the pack's skills into an agent's skill directory and merges the
# pack's routing block into that agent's instruction file.
#
# Safety contract (see also the README):
#   * the only paths ever written are the resolved skills directory, the
#     resolved instruction file, the settings file (only with --gates) and the
#     timestamped backups next to them;
#   * no package is installed, no network connection is opened, no build or
#     test command of the host project is run, no git remote is touched;
#   * the user's own instruction bytes are never rewritten - only the region
#     between the pack markers is replaced.
#
# The shared tooling lives in lib/ next to this script and is located relative
# to the script, so a freshly cloned pack works without installation.
#
# Usage: install.sh [--target claude|agents|gemini|copilot] [--scope personal|project]
#                    [--root <pack root>] [--gates] [--dry-run] [--yes]
#                    [--uninstall] [--allow-root] [--help]

set -euo pipefail

MARKER_BEGIN='<!-- agent-security-pack:begin -->'
MARKER_END='<!-- agent-security-pack:end -->'
PACK_MARKER='agent-security-skills'
ROUTING_DUP_HINT='A previous run duplicated the routing block; the installer will not guess which copy to replace.'
SCOPE_FALLBACK_REASON='(the manifest sets no personal paths)'
DETECT_PROMPT='Which agent family should this pack target? [claude/agents/gemini/copilot]: '

usage() {
  cat <<'USAGE'
Agent Security Skills - installer

Usage:
  install.sh [options]

Options:
  --target <claude|agents|gemini|copilot>  Agent family to install for.
                                            Default: auto-detect.
  --scope <personal|project>               personal = the user's home agent
                                            directory; project = the current
                                            repository.
                                            Default: personal for claude,
                                            project for the others.
  --root <path>                             Pack root (contains manifest.json).
                                            Default: the directory of this
                                            script.
  --gates                                  Also install and register the
                                            enforcement gates (Claude Code
                                            only). Default: off.
  --dry-run                                Print every action, change nothing.
  --yes, -y                                Do not prompt.
  --uninstall                              Delegate to uninstall.sh.
  --allow-root                             Permit running as root.
  --help, -h                               Show this help.

Everything the installer writes is listed in the receipt at the end.
USAGE
}

# --------------------------------------------------------------- bootstrap

SCRIPT_PATH=$0
case "$SCRIPT_PATH" in
  */*) SCRIPT_DIR=$(cd -- "${SCRIPT_PATH%/*}" 2>/dev/null && pwd) || SCRIPT_DIR=$(pwd) ;;
  *) SCRIPT_DIR=$(pwd) ;;
esac

LIB_DIR="$SCRIPT_DIR/lib"
if [ ! -d "$LIB_DIR" ]; then
  printf 'ERROR: pack library not found: %s\n' "$LIB_DIR" >&2
  exit 1
fi
# shellcheck source=lib/pack-common.sh
. "$LIB_DIR/pack-common.sh"
# shellcheck source=lib/manifest.sh
. "$LIB_DIR/manifest.sh"
# shellcheck source=lib/pack-paths.sh
. "$LIB_DIR/pack-paths.sh"
# shellcheck source=lib/routing-merge.sh
. "$LIB_DIR/routing-merge.sh"
# shellcheck source=lib/settings-merge.sh
. "$LIB_DIR/settings-merge.sh"

# ------------------------------------------------------------------ options

TARGET=""
SCOPE=""
ROOT=""
GATES=0
DRY=0
YES=0
UNINSTALL=0
ALLOW_ROOT=0

while [ $# -gt 0 ]; do
  case "$1" in
    --target) [ $# -ge 2 ] || die "--target needs a value"; TARGET="$2"; shift 2 ;;
    --target=*) TARGET="${1#*=}"; shift ;;
    --scope) [ $# -ge 2 ] || die "--scope needs a value"; SCOPE="$2"; shift 2 ;;
    --scope=*) SCOPE="${1#*=}"; shift ;;
    --root) [ $# -ge 2 ] || die "--root needs a value"; ROOT="$2"; shift 2 ;;
    --root=*) ROOT="${1#*=}"; shift ;;
    --gates) GATES=1; shift ;;
    --dry-run) DRY=1; shift ;;
    --yes|-y) YES=1; shift ;;
    --uninstall) UNINSTALL=1; shift ;;
    --allow-root) ALLOW_ROOT=1; shift ;;
    --help|-h) usage; exit 0 ;;
    *) die "unknown argument: $1 (try --help)" ;;
  esac
done

if [ "$(id -u 2>/dev/null || echo 1000)" = "0" ] && [ "$ALLOW_ROOT" != "1" ]; then
  die "refusing to run as root: an installer run as root would write files with
   root ownership into the user's home. Re-run as the owner, or pass
   --allow-root if you know that is what you want."
fi

if [ -z "$ROOT" ]; then ROOT="$SCRIPT_DIR"; fi
[ -d "$ROOT" ] || die "pack root not found: $ROOT"
ROOT=$(cd -- "$ROOT" && pwd -P) || die "cannot resolve pack root: $ROOT"
ROOT="$(canonical_path "$ROOT")"

# --uninstall delegates to the uninstaller with the same target/scope.
if [ "$UNINSTALL" = "1" ]; then
  UNINST="$SCRIPT_DIR/uninstall.sh"
  [ -f "$UNINST" ] || die "uninstaller not found next to this script: $UNINST"
  set -- --root "$ROOT"
  [ -n "$TARGET" ] && set -- "$@" --target "$TARGET"
  [ -n "$SCOPE" ] && set -- "$@" --scope "$SCOPE"
  [ "$GATES" = "1" ] && set -- "$@" --gates
  [ "$DRY" = "1" ] && set -- "$@" --dry-run
  [ "$YES" = "1" ] && set -- "$@" --yes
  [ "$ALLOW_ROOT" = "1" ] && set -- "$@" --allow-root
  exec bash "$UNINST" "$@"
fi

# -------------------------------------------------------------- environment

HOME_DIR=$(home_dir)
REPO_ROOT=$(repo_root)

MANIFEST="$ROOT/manifest.json"
[ -f "$MANIFEST" ] || die "no manifest.json in the pack root: $ROOT"

WORKDIR=$(mktemp -d 2>/dev/null || mktemp -d -t aspkgate)
cleanup() { rm -rf -- "$WORKDIR"; }
trap cleanup EXIT
FLAT="$WORKDIR/manifest.flat"
manifest_flatten "$MANIFEST" > "$FLAT" || die "cannot parse $MANIFEST"

PACK_NAME=$(jget "$FLAT" "pack.name")
[ -n "$PACK_NAME" ] || PACK_NAME=$(jget "$FLAT" name)
PACK_VERSION=$(jget "$FLAT" "pack.version")
[ -n "$PACK_VERSION" ] || PACK_VERSION=$(jget "$FLAT" version)
[ -n "$PACK_NAME" ] || PACK_NAME="agent-security-skills"
[ -n "$PACK_VERSION" ] || PACK_VERSION="unknown"

# The gate definition and the verifier are named by the manifest when it says so.
GATES_REL=$(jget "$FLAT" "gates.claude_hooks")
[ -n "$GATES_REL" ] || GATES_REL="gates/claude-hooks.json"
if pack_path_is_absolute "$GATES_REL"; then GATES_JSON="$(canonical_path "$GATES_REL")"; else GATES_JSON="$ROOT/$GATES_REL"; fi
VERIFIER_REL=$(jget "$FLAT" "verifier.posix")
[ -n "$VERIFIER_REL" ] || VERIFIER_REL="verify.sh"
if pack_path_is_absolute "$VERIFIER_REL"; then VERIFIER="$(canonical_path "$VERIFIER_REL")"; else VERIFIER="$ROOT/$VERIFIER_REL"; fi

# ----------------------------------------------------------- target resolve

DETECT_REASON=""
if [ -z "$TARGET" ]; then
  TARGET=$(detect_target)
  [ -n "$TARGET" ] || TARGET="claude"
else
  valid_target "$TARGET" || die "unknown --target '$TARGET' (claude|agents|gemini|copilot)"
  DETECT_REASON="given on the command line"
fi
valid_target "$TARGET" || die "unknown target: $TARGET"

# ------------------------------------------------------------- scope resolve

resolve_scope_paths

ROUTING_FILE=$(route_field "$TARGET" file)
[ -n "$ROUTING_FILE" ] || die "manifest has no routing.$TARGET.file"
if pack_path_is_absolute "$ROUTING_FILE"; then ROUTING_TEMPLATE="$(canonical_path "$ROUTING_FILE")"; else ROUTING_TEMPLATE="$ROOT/$ROUTING_FILE"; fi
[ -f "$ROUTING_TEMPLATE" ] || die "routing template not found: $ROUTING_TEMPLATE"

# ----------------------------------------------------------------- the plan

TIMESTAMP=$(date +%Y%m%d-%H%M%S 2>/dev/null || printf 'unknown')
BACKUPS=""
GATES_STATUS="not requested"
GATES_INSTALLED="no"
GATES_FAILED="0"
GATES_REASON=""
ROUTING_STATUS="pending"
VERDICT="PASS"
VERIFIER_VERDICT="PASS"
FAILED_CHECKS=""

# ---- routing block, prepared as exact bytes
routing_prepare_block "$ROUTING_TEMPLATE" "$PACK_VERSION" "$WORKDIR"

# ---- compute the routing action without touching anything
routing_plan "$INSTRUCTION_FILE" "$BLOCK_CORE" "$WORKDIR"

case "$ROUTING_ACTION" in
  create)     ROUTING_STATUS="created (file did not exist)" ;;
  append)     ROUTING_STATUS="appended" ;;
  update)     ROUTING_STATUS="updated in place" ;;
  unchanged)  ROUTING_STATUS="unchanged (already current)" ;;
esac

# ---- skill list
# The manifest is flattened once and the whole skill list is read from that
# one file. The loops below never spawn a reader per skill and per field,
# which is what made a full install take minutes on a Windows shell.
SKILLS_TABLE="$WORKDIR/skills.table"
skills_table "$FLAT" > "$SKILLS_TABLE" || die "cannot read the skill list from $MANIFEST"
[ -s "$SKILLS_TABLE" ] || die "manifest lists no skills"

# ---------------------------------------------------------------- dry run

if [ "$DRY" = "1" ]; then
  hdr "DRY RUN - nothing will be changed"
  say "Pack        : $PACK_NAME $PACK_VERSION"
  say "Root        : $ROOT"
  say "Target      : $TARGET ($DETECT_REASON)"
  say "Scope       : $SCOPE"
  say "Skills dir  : $SKILLS_DIR"
  say "Instruction : $INSTRUCTION_FILE"
  say "Gates       : $( [ "$GATES" = "1" ] && echo requested || echo not requested )"
  hdr "Actions"
  say "create directory  $SKILLS_DIR (if missing)"
  while IFS=$'\t' read -r n v d s desc; do
    [ -n "$n" ] || continue
    say "copy skill        $n  ->  $SKILLS_DIR/$n  (replaces the directory as a unit)"
  done < "$SKILLS_TABLE"
  say "merge routing     $ROUTING_ACTION  ->  $INSTRUCTION_FILE"
  case "$ROUTING_ACTION" in
    append|update) say "backup            $INSTRUCTION_FILE.bak-$TIMESTAMP" ;;
  esac
  if [ "$GATES" = "1" ]; then
    if [ "$TARGET" = "claude" ]; then
      say "register gates    merge pack hooks into $SETTINGS_FILE (backup $SETTINGS_FILE.bak-$TIMESTAMP)"
    else
      say "register gates    SKIPPED - gates are implemented for Claude Code only"
    fi
  fi
  say "verify            run the pack verifier for target $TARGET"
  hdr "Dry run complete - no file was created, changed or deleted"
  exit 0
fi

# --------------------------------------------------------------- confirmation

if [ "$YES" != "1" ]; then
  hdr "Plan"
  say "Pack        : $PACK_NAME $PACK_VERSION"
  say "Target      : $TARGET"
  say "Scope       : $SCOPE"
  say "Skills dir  : $SKILLS_DIR"
  say "Instruction : $INSTRUCTION_FILE"
  say "Routing     : $ROUTING_STATUS"
  [ -n "$SCOPE_NOTE" ] && say "Note        : $SCOPE_NOTE"
  printf 'Proceed? [y/N]: ' >&2
  reply=""
  if [ -t 0 ]; then read -r reply || reply=""
  elif [ -r /dev/tty ]; then read -r reply < /dev/tty || reply=""
  fi
  case "$(printf '%s' "$reply" | tr '[:upper:]' '[:lower:]')" in
    y|yes) ;;
    *) say "Aborted - nothing was changed."; exit 0 ;;
  esac
fi

# ------------------------------------------------------------------ install

hdr "Installing $PACK_NAME $PACK_VERSION"
act "target      : $TARGET"
act "scope       : $SCOPE"
act "skills dir  : $SKILLS_DIR"
act "instruction : $INSTRUCTION_FILE"
[ -n "$SCOPE_NOTE" ] && warn "$SCOPE_NOTE"

mkdir -p "$SKILLS_DIR"

while IFS=$'\t' read -r n v d s desc; do
  [ -n "$n" ] || continue
  if [ "$d" = "-" ]; then d=""; fi
  if [ "$s" = "-" ]; then s=""; fi
  if [ -z "$d" ]; then d="$s"; fi
  [ -n "$d" ] || continue
  src="$ROOT/$d"
  dst="$SKILLS_DIR/$n"
  [ -d "$src" ] || die "skill source directory missing: $src"
  if [ -e "$dst" ] || [ -L "$dst" ]; then
    rm -rf -- "$dst"
  fi
  cp -a "$src" "$dst"
  act "skill       : $n -> $dst"
done < "$SKILLS_TABLE"

# ---- routing merge
routing_apply "$INSTRUCTION_FILE" "$ROUTING_ACTION" "$WORKDIR" "$TIMESTAMP"

# ------------------------------------------------------------------- gates

if [ "$GATES" = "1" ]; then
  hdr "Gates"
  if [ "$TARGET" != "claude" ]; then
    GATES_STATUS="skipped - gates are currently implemented for Claude Code only"
    warn "Gates are currently implemented for Claude Code only; the skills and routing block were installed anyway."
  elif [ ! -f "$GATES_JSON" ]; then
    GATES_STATUS="NOT INSTALLED - no gate definition found at $GATES_JSON"
    GATES_FAILED="1"
    GATES_REASON="no gate definition found at $GATES_JSON"
    warn "No gate definition found at $GATES_JSON; the gates are NOT installed."
    warn "The skills and routing block were installed anyway."
    FAILED_CHECKS="${FAILED_CHECKS}gates: no gate definition found at $GATES_JSON
"
  else
    gates_register "$SETTINGS_FILE" "$ROOT/gates" "$ROOT" "$GATES_JSON" "$TIMESTAMP" || GATES_FAILED="1"
  fi
fi

# ------------------------------------------------------------------ verify

hdr "Verification"
VERIFIER_PRESENT=0
if [ -f "$VERIFIER" ]; then
  VERIFIER_PRESENT=1
  set +e
  vout=$(bash "$VERIFIER" --target "$TARGET" --skills-dir "$SKILLS_DIR" --instruction-file "$INSTRUCTION_FILE" 2>&1)
  vrc=$?
  set -e
  printf '%s\n' "$vout"
  if [ "$vrc" -eq 0 ] && ! printf '%s' "$vout" | grep -q 'VERDICT: FAIL'; then
    VERIFIER_VERDICT="PASS"
  else
    VERIFIER_VERDICT="FAIL"
    FAILED_CHECKS="${FAILED_CHECKS}pack verifier ($VERIFIER_REL) exited $vrc
"
  fi
else
  say "The pack has no verify.sh; running the installer's built-in checks."
  builtin_fail=0
  n_present=0
  total=0
  while IFS=$'\t' read -r n v d s desc; do
    [ -n "$n" ] || continue
    total=$((total + 1))
    if [ -f "$SKILLS_DIR/$n/SKILL.md" ]; then n_present=$((n_present + 1)); else builtin_fail=1; fi
  done < "$SKILLS_TABLE"
  say "  skills present : $n_present / $total"
  if [ "$n_present" -eq "$total" ]; then say "  PASS  every manifest skill is present"; else say "  FAIL  some skills are missing"; fi
  n_begin=$(count_occurrences "$MARKER_BEGIN" "$INSTRUCTION_FILE")
  n_end=$(count_occurrences "$MARKER_END" "$INSTRUCTION_FILE")
  if [ "$n_begin" = "1" ] && [ "$n_end" = "1" ]; then say "  PASS  routing block present exactly once"; else say "  FAIL  routing block markers begin=$n_begin end=$n_end"; builtin_fail=1; fi
  if [ "$builtin_fail" = "0" ]; then VERIFIER_VERDICT="PASS"; else VERIFIER_VERDICT="FAIL"; FAILED_CHECKS="${FAILED_CHECKS}built-in checks
"; fi
fi

# The overall verdict is decided once, here: a gates failure must not be
# overwritten by a passing verifier, and a passing verifier must not hide a
# gates failure.
if [ "$GATES_FAILED" = "1" ] || [ "$VERIFIER_VERDICT" = "FAIL" ]; then
  VERDICT="FAIL"
fi

# ----------------------------------------------------------------- receipt

hdr "Receipt"
say "Pack              : $PACK_NAME $PACK_VERSION"
say "Target            : $TARGET"
say "Scope             : $SCOPE"
say "Skills directory  : $SKILLS_DIR"
say "Instruction file  : $INSTRUCTION_FILE"
say "Routing block     : $ROUTING_STATUS"
say "Gates             : $GATES_STATUS"
say "Backups           :"
if [ -n "$BACKUPS" ]; then
  while IFS= read -r b; do [ -n "$b" ] && say "  $b"; done <<BACKUPS
$BACKUPS
BACKUPS
else
  say "  (none - no file needed a backup)"
fi
hdr "Skills"
printf '   %-32s %-10s %s\n' "SKILL" "VERSION" "AT DESTINATION"
while IFS=$'\t' read -r n v d s desc; do
  [ -n "$n" ] || continue
  if [ "$v" = "-" ]; then v=""; fi
  if [ -f "$SKILLS_DIR/$n/SKILL.md" ]; then st="present"; else st="MISSING"; fi
  printf '   %-32s %-10s %s\n' "$n" "${v:-n/a}" "$st"
done < "$SKILLS_TABLE"

hdr "Verdict"
if [ "$VERIFIER_VERDICT" = "FAIL" ]; then
  say "Verifier verdict  : FAIL"
else
  say "Verifier verdict  : PASS"
fi
if [ "$GATES_FAILED" = "1" ]; then
  say "Skills and routing: installed"
  say "Gates             : NOT INSTALLED - $GATES_REASON"
fi
if [ "$VERDICT" = "PASS" ]; then
  say "Installation      : COMPLETE"
  exit 0
fi
say "Failing checks    :"
printf '%s' "$FAILED_CHECKS" | while IFS= read -r c; do [ -n "$c" ] && say "  - $c"; done
if [ "$GATES_FAILED" = "1" ] && [ "$VERIFIER_VERDICT" != "FAIL" ]; then
  say "Installation      : INCOMPLETE - the skills and routing were installed, but the gates are NOT in place"
else
  say "Installation      : INCOMPLETE"
fi
exit 1
