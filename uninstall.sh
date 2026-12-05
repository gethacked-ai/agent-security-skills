#!/usr/bin/env bash
# Agent Security Skills - uninstaller.
#
# The exact inverse of install.sh, and reversible:
#   * only the skill directories named in manifest.json are removed, and only
#     when their SKILL.md identifies as that skill;
#   * only the routing block (begin marker .. end marker) is cut out of the
#     instruction file - every byte before and after it is preserved;
#   * only the entries this pack added to the settings file are removed;
#   * backups are never deleted - they are printed so the user can restore.
#
# The shared tooling lives in lib/ next to this script and is located relative
# to the script, so a freshly cloned pack works without installation.
#
# Usage: uninstall.sh [--target claude|agents|gemini|copilot] [--scope personal|project]
#                      [--root <pack root>] [--gates] [--dry-run] [--yes] [--allow-root] [--help]

set -euo pipefail

MARKER_BEGIN='<!-- agent-security-pack:begin -->'
MARKER_END='<!-- agent-security-pack:end -->'
ROUTING_DUP_HINT='Refusing to guess which copy to remove; delete the extra copies by hand.'
SCOPE_FALLBACK_REASON=''
DETECT_PROMPT='Which agent family should this pack be removed from? [claude/agents/gemini/copilot]: '

usage() {
  cat <<'USAGE'
Agent Security Skills - uninstaller

Usage:
  uninstall.sh [options]

Options:
  --target <claude|agents|gemini|copilot>  Agent family to remove from.
                                            Default: auto-detect.
  --scope <personal|project>               personal = the user's home agent
                                            directory; project = the current
                                            repository.
                                            Default: personal for claude,
                                            project for the others.
  --root <path>                             Pack root (contains manifest.json).
                                            Default: the directory of this
                                            script.
  --gates                                  Accepted for symmetry with the
                                            installer. The pack's own gate
                                            entries are always removed for
                                            Claude Code.
  --dry-run                                Print every action, change nothing.
  --yes, -y                                Do not prompt.
  --allow-root                             Permit running as root.
  --help, -h                               Show this help.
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
    --allow-root) ALLOW_ROOT=1; shift ;;
    --help|-h) usage; exit 0 ;;
    *) die "unknown argument: $1 (try --help)" ;;
  esac
done

if [ "$(id -u 2>/dev/null || echo 1000)" = "0" ] && [ "$ALLOW_ROOT" != "1" ]; then
  die "refusing to run as root: an uninstaller run as root would delete files as
   root. Re-run as the owner, or pass --allow-root if you know that is what
   you want."
fi

if [ -z "$ROOT" ]; then ROOT="$SCRIPT_DIR"; fi
[ -d "$ROOT" ] || die "pack root not found: $ROOT"
ROOT=$(cd -- "$ROOT" && pwd) || die "cannot resolve pack root: $ROOT"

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

# The gate definition directory comes from the manifest when it says so.
GATES_REL=$(jget "$FLAT" "gates.claude_hooks")
[ -n "$GATES_REL" ] || GATES_REL="gates/claude-hooks.json"
case "$GATES_REL" in
  /*|[A-Za-z]:[\/]*) GATES_DIR=$(dirname -- "$GATES_REL") ;;
  *) GATES_DIR="$ROOT/$(dirname -- "$GATES_REL")" ;;
esac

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

# ----------------------------------------------------------------- the plan

SKILL_NAMES=""
i=0
while :; do
  n=$(jget "$FLAT" "skills[$i].name")
  [ -n "$n" ] || break
  SKILL_NAMES="${SKILL_NAMES}${n}
"
  i=$((i + 1))
done
[ -n "$SKILL_NAMES" ] || die "manifest lists no skills"

ROUTING_ACTION="none"
if [ -f "$INSTRUCTION_FILE" ]; then
  n_begin=$(count_occurrences "$MARKER_BEGIN" "$INSTRUCTION_FILE")
  n_end=$(count_occurrences "$MARKER_END" "$INSTRUCTION_FILE")
  if [ "$n_begin" -gt 1 ]; then
    die "the instruction file $INSTRUCTION_FILE contains $n_begin begin markers.
   $ROUTING_DUP_HINT
   Remove the extra copies by hand and re-run."
  elif [ "$n_begin" = "1" ]; then
    if [ "$n_end" -lt 1 ]; then
      die "the instruction file $INSTRUCTION_FILE has a begin marker but no end marker; refusing to guess where the block ends."
    fi
    ROUTING_ACTION="remove"
    REGION_START=$(byte_offset "$MARKER_BEGIN" "$INSTRUCTION_FILE")
    e_off=$(byte_offset "$MARKER_END" "$INSTRUCTION_FILE")
    REGION_END=$((e_off + ${#MARKER_END}))
  fi
fi

if [ "$DRY" = "1" ]; then
  hdr "DRY RUN - nothing will be changed"
  say "Pack        : $PACK_NAME $PACK_VERSION"
  say "Target      : $TARGET ($DETECT_REASON)"
  say "Scope       : $SCOPE"
  say "Skills dir  : $SKILLS_DIR"
  say "Instruction : $INSTRUCTION_FILE"
  hdr "Actions"
  while IFS= read -r n; do
    [ -n "$n" ] || continue
    if [ -d "$SKILLS_DIR/$n" ]; then say "remove skill    $SKILLS_DIR/$n"; else say "keep skill      $SKILLS_DIR/$n (not installed)"; fi
  done <<SKILLS
$SKILL_NAMES
SKILLS
  if [ "$ROUTING_ACTION" = "remove" ]; then
    say "remove routing  the block between the markers from $INSTRUCTION_FILE"
  else
    say "keep routing    no pack block found in $INSTRUCTION_FILE"
  fi
  if [ "$TARGET" = "claude" ]; then
    say "remove gates    the pack's own hook entries from $SETTINGS_FILE"
  fi
  say "keep backups    backups are never deleted"
  hdr "Dry run complete - no file was created, changed or deleted"
  exit 0
fi

if [ "$YES" != "1" ]; then
  hdr "Plan"
  say "Pack        : $PACK_NAME $PACK_VERSION"
  say "Target      : $TARGET"
  say "Scope       : $SCOPE"
  say "Skills dir  : $SKILLS_DIR"
  say "Instruction : $INSTRUCTION_FILE"
  say "Routing     : $( [ "$ROUTING_ACTION" = "remove" ] && echo "block found - will be removed" || echo "no block found" )"
  [ -n "$SCOPE_NOTE" ] && say "Note        : $SCOPE_NOTE"
  printf 'Remove the pack from these locations? [y/N]: ' >&2
  reply=""
  if [ -t 0 ]; then read -r reply || reply=""
  elif [ -r /dev/tty ]; then read -r reply < /dev/tty || reply=""
  fi
  case "$(printf '%s' "$reply" | tr '[:upper:]' '[:lower:]')" in
    y|yes) ;;
    *) say "Aborted - nothing was changed."; exit 0 ;;
  esac
fi

# ------------------------------------------------------------------ removal

hdr "Removing $PACK_NAME $PACK_VERSION"
act "target      : $TARGET"
act "scope       : $SCOPE"
act "skills dir  : $SKILLS_DIR"
act "instruction : $INSTRUCTION_FILE"
[ -n "$SCOPE_NOTE" ] && warn "$SCOPE_NOTE"

REMOVED_SKILLS=""
KEPT_SKILLS=""
while IFS= read -r n; do
  [ -n "$n" ] || continue
  dst="$SKILLS_DIR/$n"
  if [ ! -d "$dst" ]; then
    KEPT_SKILLS="${KEPT_SKILLS}${n} (not installed)
"
    continue
  fi
  if [ ! -f "$dst/SKILL.md" ]; then
    KEPT_SKILLS="${KEPT_SKILLS}${n} (no SKILL.md - left in place)
"
    act "kept        : $dst (no SKILL.md - not ours to delete)"
    continue
  fi
  if ! grep -q -E "^name:[[:space:]]*['\"]?${n}['\"]?[[:space:]]*$" "$dst/SKILL.md"; then
    KEPT_SKILLS="${KEPT_SKILLS}${n} (SKILL.md does not identify as this skill - left in place)
"
    act "kept        : $dst (SKILL.md does not identify as '$n')"
    continue
  fi
  rm -rf -- "$dst"
  REMOVED_SKILLS="${REMOVED_SKILLS}${n}
"
  act "removed     : $dst"
done <<SKILLS
$SKILL_NAMES
SKILLS

# ---- routing block
ROUTING_REMOVED="no"
if [ "$ROUTING_ACTION" = "remove" ]; then
  routing_cut "$INSTRUCTION_FILE" "$REGION_START" "$REGION_END" "$WORKDIR"
  if [ ! -s "$INSTRUCTION_FILE" ]; then
    ROUTING_REMOVED="yes (the file is now empty and was left in place, not deleted)"
    act "routing     : removed the block; the file is now empty and was kept"
  else
    ROUTING_REMOVED="yes"
    act "routing     : removed the block from $INSTRUCTION_FILE"
  fi
else
  ROUTING_REMOVED="no block was present"
  act "routing     : no pack block found - nothing removed"
fi

# ---- gates
GATES_REMOVED="not requested"
GATES_FAILED="0"
if [ "$TARGET" != "claude" ]; then
  GATES_REMOVED="skipped - gates are implemented for Claude Code only"
  warn "Gates are implemented for Claude Code only; nothing to remove."
elif [ ! -f "$SETTINGS_FILE" ]; then
  GATES_REMOVED="no settings file at $SETTINGS_FILE"
else
  gates_unregister "$SETTINGS_FILE" "$GATES_DIR" "$ROOT" || GATES_FAILED="1"
fi

# ----------------------------------------------------------------- receipt

hdr "Receipt"
say "Pack              : $PACK_NAME $PACK_VERSION"
say "Target            : $TARGET"
say "Scope             : $SCOPE"
say "Skills directory  : $SKILLS_DIR"
say "Instruction file  : $INSTRUCTION_FILE"
say "Routing block     : $ROUTING_REMOVED"
say "Gates             : $GATES_REMOVED"
say "Skills removed    :"
if [ -n "$REMOVED_SKILLS" ]; then
  while IFS= read -r r; do [ -n "$r" ] && say "  $r"; done <<REMOVED
$REMOVED_SKILLS
REMOVED
else
  say "  (none)"
fi
say "Skills left in place:"
if [ -n "$KEPT_SKILLS" ]; then
  while IFS= read -r r; do [ -n "$r" ] && say "  $r"; done <<KEPT
$KEPT_SKILLS
KEPT
else
  say "  (none)"
fi
hdr "Backups (not deleted - restore from these by hand)"
found_backup=0
for d in "$SKILLS_DIR" "$(dirname -- "$INSTRUCTION_FILE")"; do
  [ -d "$d" ] || continue
  for b in "$d"/*.bak-*; do
    [ -e "$b" ] || continue
    say "  $b"
    found_backup=1
  done
done
[ "$found_backup" = "1" ] || say "  (none found)"

hdr "Verdict"
if [ "$GATES_FAILED" = "1" ]; then
  say "Uninstall         : INCOMPLETE - the skills and routing were removed, but the pack's gate entries are still registered"
  exit 1
fi
say "Uninstall         : COMPLETE"
exit 0
