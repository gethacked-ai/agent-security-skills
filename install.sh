#!/usr/bin/env bash
# Agent Security Skills - installer.
#
# Installs the pack's skills into an agent's skill directory and merges the
# pack's routing block into that agent's instruction file.
#
# Safety contract (see also the README):
#   * the only paths ever written are the resolved skills directory, the
#     resolved instruction file, the settings file (only with --gates), the
#     receipt state root and a private temporary directory;
#   * no package is installed, no network connection is opened, no build or
#     test command of the host project is run, no git remote is touched;
#   * the user's own instruction bytes are never rewritten - only the region
#     between the pack markers is replaced;
#   * a skill the pack does not own is never overwritten: every destination
#     is classified before anything is written, and a destination the receipt
#     does not prove the pack owns is refused.
#
# The installer keeps an installation receipt - the proof of what the pack
# owns - in <state-root>/receipts/. The state root is the parent of the
# resolved skills directory with ".agent-security-skills" appended, so a
# personal Claude Code install writes to ~/.claude/.agent-security-skills/
# and a project install writes to <project>/.claude/.agent-security-skills/.
#
# Usage: install.sh [--target claude|agents|gemini|copilot] [--scope personal|project]
#                    [--root <pack root>] [--gates] [--dry-run] [--yes]
#                    [--ask] [--force-local] [--replace-foreign]
#                    [--uninstall] [--allow-root] [--help]

set -euo pipefail

MARKER_BEGIN='<!-- agent-security-pack:begin -->'
MARKER_END='<!-- agent-security-pack:end -->'
ROUTING_DUP_HINT='A previous run duplicated the routing block; the installer will not guess which copy to replace.'
SCOPE_FALLBACK_REASON='(the manifest sets no personal paths)'
DETECT_PROMPT='Which agent family should this pack target? [claude/agents/gemini|copilot]: '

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
                                            repository. Default: project for
                                            every host.
  --root <path>                             Pack root (contains manifest.json).
                                            Default: the directory of this
                                            script.
  --gates                                  Also install and register the
                                            enforcement gates (Claude Code
                                            only). Default: off.
  --dry-run                                Print every action, change nothing.
  --yes, -y                                Do not prompt.
  --ask                                    Ask before replacing a skill that
                                            an older version of this pack
                                            installed.
  --force-local                            Replace a skill that was changed
                                            locally since the pack installed
                                            it. Without this the user's bytes
                                            are kept and the pack's bytes are
                                            written beside them.
  --replace-foreign                        Replace a skill this pack does not
                                            own. Without this the installer
                                            refuses and writes nothing.
  --uninstall                              Delegate to uninstall.sh.
  --allow-root                             Permit running as root.
  --help, -h                               Show this help.

Everything the installer writes is listed in the receipt at the end, and
recorded on disk in <state-root>/receipts/.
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
# shellcheck source=lib/receipt.sh
. "$LIB_DIR/receipt.sh"
# shellcheck source=lib/txn.sh
. "$LIB_DIR/txn.sh"

# ------------------------------------------------------------------ options

TARGET=""
SCOPE=""
ROOT=""
GATES=0
DRY=0
YES=0
UNINSTALL=0
ALLOW_ROOT=0
ASK=0
FORCE_LOCAL=0
REPLACE_FOREIGN=0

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
    --ask) ASK=1; shift ;;
    --force-local) FORCE_LOCAL=1; shift ;;
    --replace-foreign) REPLACE_FOREIGN=1; shift ;;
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
STATE_ROOT=""
INSTALL_ID=""
SNAP_DIR=""

MANIFEST="$ROOT/manifest.json"
[ -f "$MANIFEST" ] || die "no manifest.json in the pack root: $ROOT"

WORKDIR=$(mktemp -d 2>/dev/null || mktemp -d -t aspkgate)
TXN_STATE="idle"
TXN_STEP="T0"
cleanup() {
  rc=$?
  set +e
  if [ "$rc" -ne 0 ] && [ "$TXN_STATE" = "open" ] && [ -n "$SNAP_DIR" ]; then
    say ""
    say "FAILED at step $TXN_STEP - the previous state is being restored."
    if snapshot_restore; then
      say "The previous state was restored; nothing was installed."
    else
      say "WARNING: the restore did not finish. The snapshot is kept at $SNAP_DIR"
    fi
    [ -n "$STATE_ROOT" ] && rm -rf -- "$STATE_ROOT/tmp/$INSTALL_ID" 2>/dev/null
  fi
  rm -rf -- "$WORKDIR" 2>/dev/null
  exit $rc
}
trap cleanup EXIT

FLAT="$WORKDIR/manifest.flat"
manifest_flatten "$MANIFEST" > "$FLAT" || die "cannot parse $MANIFEST"

# The flattened manifest is read once into a table, and every lookup after
# that is a table read. The reader in lib/manifest.sh starts a process per
# lookup, and a shell on Windows spends about a third of a second on every
# process it starts; the installer asks for a dozen fields.
MANIFEST_FIELDS="$WORKDIR/manifest.fields"
awk -F'\t' '{ print $1 "\t" $3 }' "$FLAT" > "$MANIFEST_FIELDS" 2>/dev/null || : > "$MANIFEST_FIELDS"
jget() { # <flat-file> <path> -> the value, empty when absent
  local want="$2" k v out=""
  while IFS=$'\t' read -r k v; do
    if [ "$k" = "$want" ]; then out="$v"; break; fi
  done < "$MANIFEST_FIELDS"
  printf '%s' "$out"
}

PACK_NAME=$(jget "$FLAT" "pack.name")
[ -n "$PACK_NAME" ] || PACK_NAME=$(jget "$FLAT" name)
PACK_VERSION=$(jget "$FLAT" "pack.version")
[ -n "$PACK_VERSION" ] || PACK_VERSION=$(jget "$FLAT" version)
[ -n "$PACK_NAME" ] || PACK_NAME="agent-security-skills"
[ -n "$PACK_VERSION" ] || PACK_VERSION="unknown"

RECEIPT_WORK="$WORKDIR/receipt"
mkdir -p "$RECEIPT_WORK"
receipt_sha_detect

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

# The default is project scope for every host: a global install silently
# changes the behaviour of every repository the user opens, including the
# ones that carry their own security policy. Personal scope is an explicit
# choice.
resolve_scope_paths

ROUTING_FILE=$(route_field "$TARGET" file)
[ -n "$ROUTING_FILE" ] || die "manifest has no routing.$TARGET.file"
if pack_path_is_absolute "$ROUTING_FILE"; then ROUTING_TEMPLATE="$(canonical_path "$ROUTING_FILE")"; else ROUTING_TEMPLATE="$ROOT/$ROUTING_FILE"; fi
[ -f "$ROUTING_TEMPLATE" ] || die "routing template not found: $ROUTING_TEMPLATE"

STATE_ROOT=$(receipt_state_root "$SKILLS_DIR")
RECEIPT_FILE=$(receipt_file_path "$STATE_ROOT" "$PACK_NAME" "$TARGET" "$SCOPE")
PRIOR_RECEIPT="$RECEIPT_FILE"

# ----------------------------------------------------------------- the plan

TIMESTAMP=$(date +%Y%m%d-%H%M%S 2>/dev/null || printf 'unknown')
BACKUPS=""
GATES_STATUS="not requested"; GATES_FAILED="0"; GATES_REASON=""
ROUTING_STATUS="pending"; VERDICT="PASS"; VERIFIER_VERDICT="PASS"; FAILED_CHECKS=""
DEGRADED=0; DEGRADED_LIST=""; REFUSALS=""

routing_prepare_block "$ROUTING_TEMPLATE" "$PACK_VERSION" "$WORKDIR"
printf '%s' "$BLOCK_CORE" > "$WORKDIR/block.core"
routing_plan "$INSTRUCTION_FILE" "$BLOCK_CORE" "$WORKDIR"
case "$ROUTING_ACTION" in
  create)    ROUTING_STATUS="created (file did not exist)" ;;
  append)    ROUTING_STATUS="appended" ;;
  update)    ROUTING_STATUS="updated in place" ;;
  unchanged) ROUTING_STATUS="unchanged (already current)" ;;
esac

# The manifest is flattened once and the whole skill list is read from that
# one file. The loops below never spawn a reader per skill and per field,
# which is what made a full install take minutes on a Windows shell.
SKILLS_TABLE="$WORKDIR/skills.table"
skills_table "$FLAT" > "$SKILLS_TABLE.raw" || die "cannot read the skill list from $MANIFEST"
# Normalise once: an empty directory field falls back to the source field,
# and the "-" placeholder disappears, so the loops below stay simple.
awk -F'\t' 'BEGIN { OFS = "\t" } { if ($3 == "-" || $3 == "") $3 = $4; if ($4 == "-") $4 = ""; print }' \
  "$SKILLS_TABLE.raw" > "$SKILLS_TABLE"
rm -f "$SKILLS_TABLE.raw"
[ -s "$SKILLS_TABLE" ] || die "manifest lists no skills"

# ============================================================== T0 validate

hdr "T0 validate"
receipt_validate_sources "$SKILLS_TABLE" "$ROOT" "$SKILLS_DIR" "$RECEIPT_WORK"
receipt_scan_destinations "$SKILLS_TABLE" "$SKILLS_DIR" "$RECEIPT_WORK"
say "every destination resolves under $SKILLS_DIR"
receipt_check_sums "$ROOT" "$SKILLS_TABLE" "$RECEIPT_WORK" || exit 1

# ================================================================ T1 plan

hdr "T1 plan"
receipt_load_prior "$PRIOR_RECEIPT"
if [ "$PRIOR_HAVE" = "1" ]; then
  say "prior receipt found: $PRIOR_RECEIPT"
else
  say "no prior receipt: every destination is treated as foreign"
fi

# COMBINED holds one row per planned skill:
#   uid, action, kind, name, version, path, state_before, sha256_before,
#   region, source directory
COMBINED="$RECEIPT_WORK/combined"
: > "$COMBINED"
UNIT_ID=0

while IFS=$'\t' read -r n v d s desc; do
  [ -n "$n" ] || continue
  [ -n "$d" ] || continue
  dst="$SKILLS_DIR/$n"
  receipt_plan_skill "$n" "$RECEIPT_WORK/src.$n.hash" "$RECEIPT_WORK/dst.$n.hash" "$dst" \
    "$ASK" "$FORCE_LOCAL" "$REPLACE_FOREIGN" "$PACK_VERSION"
  case "$CLS_ACTION" in
    refuse)
      REFUSALS="${REFUSALS}  - $dst
"
      continue
      ;;
    degrade)
      DEGRADED=1
      DEGRADED_LIST="${DEGRADED_LIST}  - $dst
"
      ;;
  esac
  UNIT_ID=$((UNIT_ID + 1))
  # Every field is filled: an empty field would shift the columns when the
  # shell reads the row back.
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$UNIT_ID" "$CLS_ACTION" "skill" "$n" "$v" "$dst" "$CLS_STATE" "${CLS_BEFORE:--}" "$d" >> "$COMBINED"
  case "$CLS_ACTION" in
    install) say "install      $dst (absent)" ;;
    replace) say "replace      $dst (state before: $CLS_STATE)" ;;
    skip)    say "skip         $dst (already identical to $PACK_VERSION)" ;;
    degrade) say "degraded     $dst (changed locally; the pack's bytes go to <file>.pack-new)" ;;
  esac
done < "$SKILLS_TABLE"

if [ -n "$REFUSALS" ]; then
  printf '\nERROR: these destinations are not installed by this pack and were not touched:\n%s' "$REFUSALS" >&2
  printf 'The pack refuses to replace a skill it does not own.\n' >&2
  printf 'Move or rename the ones you want to keep, or re-run with --replace-foreign to overwrite them.\n' >&2
  exit 1
fi

# The instruction unit: what the pack finds there now.
receipt_classify_instruction "$INSTRUCTION_FILE" "$WORKDIR/region.bin"
REGION_HASH=$(sha256_file "$WORKDIR/block.core")

# ============================================================== dry run

if [ "$DRY" = "1" ]; then
  receipt_print_plan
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
  [ "$DEGRADED" = "1" ] && say "Note        : $DEGRADED_LIST"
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

# ============================================================== T2 snapshot

hdr "Installing $PACK_NAME $PACK_VERSION"
act "target      : $TARGET"
act "scope       : $SCOPE"
act "skills dir  : $SKILLS_DIR"
act "instruction : $INSTRUCTION_FILE"
act "state root  : $STATE_ROOT"
[ -n "$SCOPE_NOTE" ] && warn "$SCOPE_NOTE"

INSTALL_ID="$(date -u +%Y%m%dT%H%M%SZ)-$$"
INSTALL_TS="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

TXN_STEP="T2"
txn_snapshot_units

# ================================================================ T3 stage

TXN_STEP="T3"
STAGE_ROOT="$STATE_ROOT/tmp/$INSTALL_ID"
mkdir -p "$STAGE_ROOT/stage" "$STAGE_ROOT/old"

# Every replacement is written into the staging area first. Nothing outside
# the staging area is touched, and the staged copies are checked as a
# whole before the first one is moved into place.
STAGE_MAP="$RECEIPT_WORK/stage.map"
: > "$STAGE_MAP"
while IFS=$'\t' read -r uid action kind name ver path state before srcdir; do
  [ -n "$uid" ] || continue
  case "$action" in
    install|replace|degrade)
      receipt_stage_skill "$uid" "$name" "$action" "$RECEIPT_WORK/src.$name.tsv" \
        "$RECEIPT_WORK/dst.$name.tsv" "$ROOT/$srcdir" "$STAGE_ROOT"
      ;;
  esac
done < "$COMBINED"

while IFS=$'\t' read -r uid action kind name ver path state before srcdir; do
  [ -n "$uid" ] || continue
  case "$action" in
    install|replace)
      printf '%s\t%s\t%s\t%s\n' "$uid" "$name" "$RECEIPT_WORK/src.$name.hash" \
        "$STAGE_ROOT/stage/$uid" >> "$STAGE_MAP"
      ;;
  esac
done < "$COMBINED"
receipt_verify_staged "$STAGE_MAP" "$RECEIPT_WORK"

# ============================================================= T4 activate

TXN_STEP="T4"
while IFS=$'\t' read -r uid action kind name ver path state before srcdir; do
  [ -n "$uid" ] || continue
  case "$action" in
    install|replace|degrade)
      receipt_activate_skill "$uid" "$name" "$action" "$path" "$STAGE_ROOT" "$STAGE_ROOT/old"
      ;;
  esac
done < "$COMBINED"

routing_apply "$INSTRUCTION_FILE" "$ROUTING_ACTION" "$WORKDIR" "$TIMESTAMP"

SETTINGS_STATE="absent"
SETTINGS_BEFORE=""
if [ "$GATES" = "1" ] && [ "$TARGET" = "claude" ]; then
  receipt_classify_settings "$SETTINGS_FILE"
fi

if [ "$GATES" = "1" ]; then
  txn_register_gates
fi

# ============================================================== T5 verify

TXN_STEP="T5"
txn_verify

if [ "$GATES_FAILED" = "1" ] || [ "$VERIFIER_VERDICT" = "FAIL" ]; then
  VERDICT="FAIL"
fi

# ============================================================= T6 commit

TXN_STEP="T6"
# The receipt lists what the pack owns. A file the pack did not write has a
# null sha256_installed, and the uninstaller leaves it alone.
PLAN_UNITS="$RECEIPT_WORK/units.tsv"
PLAN_FILES="$RECEIPT_WORK/files.tsv"
awk -F'\t' '{ print $1 "\t" $3 "\t" $4 "\t" $6 "\t" $7 "\t" (($8 == "-") ? "" : $8) }' "$COMBINED" > "$PLAN_UNITS"
: > "$PLAN_FILES"

# The file rows of every skill unit are written in one pass over the two
# combined tables: one row per file the pack owns, with the hash the pack
# wrote and the hash that was there before.
UNITS_MAP="$RECEIPT_WORK/units.map"
: > "$UNITS_MAP"
while IFS=$'\t' read -r uid action kind name ver path state before srcdir; do
  [ -n "$uid" ] || continue
  printf '%s\t%s\t%s\t%s\t%s\n' "$uid" "$srcdir" "$name" "$action" "$state" >> "$UNITS_MAP"
done < "$COMBINED"
receipt_write_file_rows "$UNITS_MAP" "$RECEIPT_WORK/trees.src.tsv" "$RECEIPT_WORK/trees.dst.tsv" "$PLAN_FILES"

UNIT_ID=$((UNIT_ID + 1))
if [ -f "$INSTRUCTION_FILE" ]; then
  instr_hash=$(sha256_file "$INSTRUCTION_FILE")
  instr_size=$(wc -c < "$INSTRUCTION_FILE" | tr -d ' ')
else
  instr_hash=""; instr_size=0
fi
printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$UNIT_ID" "instruction" "$INSTRUCTION_NAME" "$INSTRUCTION_FILE" \
  "$INSTRUCTION_STATE" "$INSTRUCTION_BEFORE" "$REGION_HASH" >> "$PLAN_UNITS"
printf '%s\t%s\t%s\t%s\t%s\n' "$UNIT_ID" "$INSTRUCTION_NAME" "$instr_hash" "$INSTRUCTION_BEFORE" "$instr_size" >> "$PLAN_FILES"

if [ "$GATES" = "1" ] && [ "$TARGET" = "claude" ]; then
  UNIT_ID=$((UNIT_ID + 1))
  settings_name="$(path_basename "$SETTINGS_FILE")"
  if [ -f "$SETTINGS_FILE" ]; then
    settings_hash=$(sha256_file "$SETTINGS_FILE")
    settings_size=$(wc -c < "$SETTINGS_FILE" | tr -d ' ')
  else
    settings_hash=""; settings_size=0
  fi
  printf '%s\t%s\t%s\t%s\t%s\t%s\t\n' "$UNIT_ID" "settings" "$settings_name" "$SETTINGS_FILE" \
    "$SETTINGS_STATE" "$SETTINGS_BEFORE" >> "$PLAN_UNITS"
  printf '%s\t%s\t%s\t%s\t%s\n' "$UNIT_ID" "$settings_name" "$settings_hash" "$SETTINGS_BEFORE" "$settings_size" >> "$PLAN_FILES"
fi

CREATED_TS="$INSTALL_TS"
UPDATED_TS="$INSTALL_TS"
if [ "$PRIOR_HAVE" = "1" ] && [ -f "$RECEIPT_WORK/prior.flat" ]; then
  prior_created=$(awk -F'\t' '$1 == "created" { print $3; exit }' "$RECEIPT_WORK/prior.flat")
  [ -n "$prior_created" ] && CREATED_TS="$prior_created"
fi

receipt_write "$STATE_ROOT" "$RECEIPT_FILE" "$PRIOR_RECEIPT" "$PLAN_UNITS" "$PLAN_FILES" \
  || die "cannot write the receipt $RECEIPT_FILE"
TXN_STATE="committed"
# The snapshot is kept: it holds the bytes that were there before this
# install, so an upgrade can be undone by hand. Snapshots older than a week
# are dropped at the start of the next run.
rm -rf -- "$STAGE_ROOT"

# ----------------------------------------------------------------- receipt

if receipt_print; then exit 0; fi
exit 1
