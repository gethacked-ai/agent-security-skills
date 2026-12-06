#!/usr/bin/env bash
# Agent Security Skills - uninstaller.
#
# Only what the installation receipt can prove is removed.  A skill directory
# goes only when every file the receipt records for it still hashes to what
# the pack wrote and the directory holds nothing the receipt does not know
# about.  The routing block is cut only when the bytes between the markers
# still hash to what the receipt records.  A hook command goes only when its
# text is the pack's own command - by the pack's ownership marker or by an
# exact match with a command the pack shipped - never by a keyword, never by
# a file name and never a whole group at a time.  A file the user changed is
# kept and reported, never deleted.
#
# The receipt is the proof and the audit trail: it is kept and gains one
# history entry that says what was removed and what was preserved.  Backups
# are never deleted.
#
# A SKILL.md with a matching "name:" field is not evidence that the pack put
# the directory there, so without a receipt nothing is removed.  --legacy opts
# into the old name-based heuristic, loudly.
#
# Usage: uninstall.sh [--target claude|agents|gemini|copilot] [--scope personal|project]
#                      [--root <pack root>] [--gates] [--legacy] [--dry-run] [--yes]
#                      [--allow-root] [--help]

set -euo pipefail

MARKER_BEGIN='<!-- agent-security-pack:begin -->'
MARKER_END='<!-- agent-security-pack:end -->'
PACK_MARKER='# agent-security-skills:owned'
DETECT_PROMPT='Which agent family should this pack be removed from? [claude/agents/gemini/copilot]: '
# The reason a target has no personal scope.  The shared resolver reads it
# and puts it in parentheses, so the value carries none; without it the
# personal scope of a target the manifest does not carry a personal path for
# aborts the run.
SCOPE_FALLBACK_REASON='the manifest sets no personal paths'
# The rule for an empty --scope.  One rule for the installer and the
# uninstaller: project scope for every host.  A global install silently
# changes the behaviour of every repository the user opens, so it is never
# the silent default; personal scope is an explicit choice.

usage() {
  cat <<'USAGE'
Agent Security Skills - uninstaller

Usage: uninstall.sh [options]

  --target <claude|agents|gemini|copilot>  Agent family to remove from.
  --scope <personal|project>               personal = the user's home agent
                                            directory; project = the repository.
                                            Default: project for every host -
                                            the same rule the installer uses.
  --root <path>                             Pack root (contains manifest.json).
  --gates                                  Accepted for symmetry with the installer.
  --legacy                                 Identify the skills by the name field
                                            instead of by the receipt. It can
                                            delete a skill you wrote yourself.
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

# ------------------------------------------------------------------ options

TARGET=""; SCOPE=""; ROOT=""; GATES=0; DRY=0; YES=0; ALLOW_ROOT=0; LEGACY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --target) [ $# -ge 2 ] || die "--target needs a value"; TARGET="$2"; shift 2 ;;
    --target=*) TARGET="${1#*=}"; shift ;;
    --scope) [ $# -ge 2 ] || die "--scope needs a value"; SCOPE="$2"; shift 2 ;;
    --scope=*) SCOPE="${1#*=}"; shift ;;
    --root) [ $# -ge 2 ] || die "--root needs a value"; ROOT="$2"; shift 2 ;;
    --root=*) ROOT="${1#*=}"; shift ;;
    --gates) GATES=1; shift ;;
    --legacy) LEGACY=1; shift ;;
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
ROOT=$(cd -- "$ROOT" && pwd -P) || die "cannot resolve pack root: $ROOT"
ROOT="$(canonical_path "$ROOT")"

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

PACK_NAME=$(jget "$FLAT" "pack.name"); [ -n "$PACK_NAME" ] || PACK_NAME=$(jget "$FLAT" name)
PACK_VERSION=$(jget "$FLAT" "pack.version"); [ -n "$PACK_VERSION" ] || PACK_VERSION=$(jget "$FLAT" version)
[ -n "$PACK_NAME" ] || PACK_NAME="agent-security-skills"
[ -n "$PACK_VERSION" ] || PACK_VERSION="unknown"
GATES_REL=$(jget "$FLAT" "gates.claude_hooks"); [ -n "$GATES_REL" ] || GATES_REL="gates/claude-hooks.json"
if pack_path_is_absolute "$GATES_REL"; then GATES_JSON=$(canonical_path "$GATES_REL"); else GATES_JSON="$ROOT/$GATES_REL"; fi
GATES_DIR=$(canonical_path "$ROOT/gates")

# The manifest's skill list, used by the legacy path only.
SKILL_NAMES=""
i=0
while :; do
  n=$(jget "$FLAT" "skills[$i].name")
  [ -n "$n" ] || break
  SKILL_NAMES="${SKILL_NAMES}${n}
"
  i=$((i + 1))
done

# --------------------------------------------------------------- hashing

SHA_TOOL=""
if command -v sha256sum >/dev/null 2>&1; then SHA_TOOL=sha256sum
elif command -v shasum >/dev/null 2>&1; then SHA_TOOL=shasum
elif command -v openssl >/dev/null 2>&1; then SHA_TOOL=openssl
fi

# sha256_of <file> - the hex digest of one file.
sha256_of() {
  local p="$1" out=""
  [ -f "$p" ] || return 1
  case "$SHA_TOOL" in
    sha256sum) out=$(sha256sum -- "$p" 2>/dev/null) || return 1 ;;
    shasum)    out=$(shasum -a 256 -- "$p" 2>/dev/null) || return 1 ;;
    openssl)   out=$(openssl dgst -sha256 "$p" 2>/dev/null) || return 1 ;;
    *) return 1 ;;
  esac
  out=${out#\\}
  case "$SHA_TOOL" in
    openssl) printf '%s\n' "${out##*= }" ;;
    *) printf '%s\n' "${out%% *}" ;;
  esac
}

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

# The scope is resolved the way the installer resolves it, so the round
# trip finds the receipt where the installer wrote it.  The shared resolver
# (lib/pack-paths.sh) carries the same rule, but it is owned by another
# agent and still resolves an empty scope to personal for the claude
# target; the uninstaller therefore resolves the empty scope itself and
# does not depend on that copy.  When the shared copy is fixed, this line
# agrees with it and can go.
resolve_scope_paths
# The scope fell back to project because the manifest carries no personal
# path for this target.  That is a change of place, so it is reported out
# loud here - before anything is looked up - and not only in the receipt.
[ -n "$SCOPE_NOTE" ] && warn "$SCOPE_NOTE"

# ------------------------------------------------------------- the receipt

STATE_ROOT="$(dirname -- "$SKILLS_DIR")/.agent-security-skills"
PACK_SAFE=$(printf '%s' "$PACK_NAME" | tr -c 'A-Za-z0-9._-' '_')
RECEIPT="$STATE_ROOT/receipts/$PACK_SAFE-$TARGET-$SCOPE.json"
TIMESTAMP=$(date +%Y%m%d-%H%M%S 2>/dev/null || printf 'unknown')
NOW_ISO=$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || printf 'unknown')
BACKUPS=""
# The tables use the unit separator, not a tab: a tab is an IFS whitespace
# character, so a read would swallow the empty fields and shift the columns.
SEP=$'\037'
UNITS="$WORKDIR/units.tsv"; FILES="$WORKDIR/files.tsv"; ACTIONS="$WORKDIR/actions.tsv"
: > "$ACTIONS"

# read_receipt - the units and the files the receipt records.
#
# The newest history entry that mentions a unit governs the unit itself, so
# a unit a later install dropped keeps the file list the older entry
# recorded.  The files are merged across every entry that mentions the unit:
# a file the pack installed and a later version dropped is still the pack's
# file, so it is still removed.  For one path the newest entry that records
# it governs - its hash is the one the file is checked against - and a null
# sha256_installed in that entry means the pack wrote nothing there, so that
# path is never touched.
read_receipt() {
  local flat="$WORKDIR/receipt.flat"
  awk -f "$LIB_DIR/json.awk" "$1" > "$flat" 2>/dev/null \
    || die "the receipt $1 cannot be parsed as JSON; nothing was removed."
  awk -F'\t' -v units_out="$UNITS" -v files_out="$FILES" -v sep="$SEP" '
    function idx(s, pre,   p, e, rest) {
      p = index(s, pre "["); if (p == 0) return -1
      p += length(pre) + 1; rest = substr(s, p); e = index(rest, "]")
      if (e == 0) return -1; return substr(rest, 1, e - 1) + 0
    }
    {
      p = $1; t = $2; v = ($2 == "z" ? "" : $3)
      if (p !~ /^history\[[0-9]+\]/) next
      hi = idx(p, "history")
      if (p ~ /^history\[[0-9]+\]$/) { if (hi > hmax) hmax = hi; next }
      if (p !~ /^history\[[0-9]+\]\.units\[[0-9]+\]/) next
      uj = idx(p, ".units"); if (uj < 0) next
      f = p; sub(/^history\[[0-9]+\]\.units\[[0-9]+\]\./, "", f)
      if (f == "path") { up[hi, uj] = v; use[hi, uj] = 1; next }
      if (f ~ /^files\[[0-9]+\]/) {
        fk = idx(f, "files"); sub(/^files\[[0-9]+\]\./, "", f)
        F[hi, uj, fk, f] = v; fseen[hi, uj, fk] = 1; next
      }
      U[hi, uj, f] = v
    }
    END {
      # The newest entry that mentions a unit governs the unit.
      for (k in use) { split(k, a, SUBSEP); hp = up[a[1], a[2]]; if (a[1] > best[hp]) best[hp] = a[1] }
      # The newest entry that records a path governs the path.
      for (k in fseen) {
        split(k, a, SUBSEP); hi = a[1]; uj = a[2]; fk = a[3]
        hp = up[hi, uj]; rel = F[hi, uj, fk, "rel"]
        key = hp SUBSEP rel
        if (!(key in fbest) || hi > fbest[key]) { fbest[key] = hi; fguj[key] = uj; ffk[key] = fk }
      }
      for (k in use) {
        split(k, a, SUBSEP); hi = a[1]; uj = a[2]; hp = up[hi, uj]
        if (hi != best[hp]) continue
        printf "%s%s%s%s%s%s%s%s%s%s%s\n", hp, sep, U[hi, uj, "kind"], sep, U[hi, uj, "name"], \
          sep, U[hi, uj, "state_before"], sep, U[hi, uj, "sha256_before"], sep, U[hi, uj, "region_sha256"] > units_out
      }
      # Every path of a unit is written once, by the entry that governs it.
      for (k in fseen) {
        split(k, a, SUBSEP); hi = a[1]; uj = a[2]; fk = a[3]
        hp = up[hi, uj]; rel = F[hi, uj, fk, "rel"]
        key = hp SUBSEP rel
        if (fbest[key] != hi) continue
        bhi = fbest[key]; buj = fguj[key]; bfk = ffk[key]
        printf "%s%s%s%s%s%s%s%s%s\n", hp, sep, rel, sep, F[bhi, buj, bfk, "sha256_installed"], \
          sep, F[bhi, buj, bfk, "sha256_before"], sep, F[bhi, buj, bfk, "size"] > files_out
      }
    }
  ' "$flat"
  # The audit tables are ordered by path, so both twins write the same entry.
  LC_ALL=C sort -t"$SEP" -k1,1 "$UNITS" -o "$UNITS"
  LC_ALL=C sort -t"$SEP" -k1,1 -k2,2 "$FILES" -o "$FILES"
}

# unit_files <unit-path> - the files the receipt records for one unit, as
# "rel<US>sha256_installed" rows.  An empty sha256_installed means the pack
# wrote nothing at that path: the bytes there are the user's.
unit_files() {
  awk -F'\037' -v p="$1" '$1 == p { print $2 "\037" $3 }' "$FILES"
}

# -------------------------------------------------------------- the helper

# The settings helper.  The pack ships no extra files, so the helper is
# written into the scratch directory: it removes the hook commands that are
# the pack's own - by the pack's ownership marker or by an exact match with a
# command the pack shipped - and leaves every other command, every other
# group and every byte outside the hooks section alone.
write_helper() {
  cat > "$WORKDIR/asp-settings.py" <<'HELPER_PY'
import json, sys

def fail(msg):
    sys.stdout.write('ERROR=%s\n' % msg)
    raise SystemExit(2)

settings_path, ids_path, marker, out_path = sys.argv[1:5]

try:
    with open(settings_path, 'r', encoding='utf-8') as handle:
        text = handle.read()
except OSError as exc:
    fail('cannot read the settings file: %s' % exc)
try:
    doc = json.loads(text)
except Exception as exc:
    fail('cannot parse the settings file as JSON: %s' % exc)

exact = set()
try:
    with open(ids_path, 'r', encoding='utf-8') as handle:
        for line in handle:
            line = line.rstrip('\n')
            if line:
                exact.add(line)
except OSError as exc:
    fail('cannot read the list of the pack commands: %s' % exc)

def owned(cmd):
    if not isinstance(cmd, str):
        return False
    return marker in cmd or cmd in exact

removed = []
hooks = doc.get('hooks')
if isinstance(hooks, dict):
    for event in list(hooks.keys()):
        groups = hooks.get(event)
        if not isinstance(groups, list):
            continue
        kept_groups = []
        for group in groups:
            entries = group.get('hooks') if isinstance(group, dict) else None
            if not isinstance(entries, list):
                kept_groups.append(group)
                continue
            kept_entries = []
            for entry in entries:
                cmd = entry.get('command') if isinstance(entry, dict) else None
                if owned(cmd):
                    removed.append(cmd)
                    continue
                kept_entries.append(entry)
            if not kept_entries:
                continue
            group['hooks'] = kept_entries
            kept_groups.append(group)
        if kept_groups:
            hooks[event] = kept_groups
        else:
            del hooks[event]
    if not hooks:
        doc.pop('hooks', None)

def skip_ws(t, i):
    while i < len(t) and t[i] in ' \t\r\n':
        i += 1
    return i

def string_end(t, i):
    i += 1
    while i < len(t):
        if t[i] == '\\':
            i += 2
            continue
        if t[i] == '"':
            return i + 1
        i += 1
    raise ValueError('unterminated string')

def value_end(t, i):
    c = t[i]
    if c == '"':
        return string_end(t, i)
    if c in '{[':
        depth = 0
        while i < len(t):
            c = t[i]
            if c == '"':
                i = string_end(t, i)
                continue
            if c in '{[':
                depth += 1
            elif c in '}]':
                depth -= 1
                if depth == 0:
                    return i + 1
            i += 1
        raise ValueError('unbalanced brackets')
    j = i
    while j < len(t) and t[j] not in ',}] \t\r\n':
        j += 1
    return j

def member_span(t, key):
    """(key_start, value_start, value_end) of the top-level member `key`."""
    i = skip_ws(t, 0)
    if i >= len(t) or t[i] != '{':
        return None
    i += 1
    while True:
        i = skip_ws(t, i)
        if i >= len(t) or t[i] != '"':
            return None
        key_start = i
        key_end = string_end(t, i)
        name = json.loads(t[key_start:key_end])
        i = skip_ws(t, key_end)
        if i >= len(t) or t[i] != ':':
            return None
        i = skip_ws(t, i + 1)
        value_start = i
        value_end_at = value_end(t, i)
        if name == key:
            return (key_start, value_start, value_end_at)
        i = skip_ws(t, value_end_at)
        if i < len(t) and t[i] == ',':
            i += 1
            continue
        return None

span = member_span(text, 'hooks')
if span is None:
    new_text = text
else:
    key_start, value_start, value_end_at = span
    if 'hooks' in doc:
        value = json.dumps(doc['hooks'], indent=2, ensure_ascii=False)
        if '\r\n' in text and '\r\n' not in value:
            value = value.replace('\n', '\r\n')
        new_text = text[:value_start] + value + text[value_end_at:]
    else:
        end = value_end_at
        j = skip_ws(text, end)
        if j < len(text) and text[j] == ',':
            end = j + 1
        else:
            k = key_start - 1
            while k >= 0 and text[k] in ' \t\r\n':
                k -= 1
            if k >= 0 and text[k] == ',':
                key_start = k
        new_text = text[:key_start] + text[end:]

try:
    json.loads(new_text)
except Exception as exc:
    fail('the rewritten settings file is not valid JSON: %s' % exc)

with open(out_path, 'w', encoding='utf-8', newline='') as handle:
    handle.write(new_text)
for cmd in removed:
    sys.stdout.write('REMOVED_COMMAND=%s\n' % cmd)
sys.stdout.write('REMOVED=%d\n' % len(removed))
HELPER_PY
  if command -v python3 >/dev/null 2>&1; then HELPER="python3"
  elif command -v python >/dev/null 2>&1; then HELPER="python"
  else HELPER=""; fi
}

# -------------------------------------------------------------- the removal

REMOVED=""; KEPT=""; FAILED=0
VERB="removed"; [ "$DRY" = "1" ] && VERB="remove"

# record <kind> <path> <action> <reason> - the uninstall record.
# The action is "removed", "keep" (the pack's bytes are still there) or
# "absent" (there was nothing there to remove).
record() {
  printf '%s%s%s%s%s%s%s%s\n' "$1" "$SEP" "$2" "$SEP" "$3" "$SEP" "$4" >> "$ACTIONS"
  case "$3" in
    removed) REMOVED="${REMOVED}$2
" ;;
    keep) KEPT="${KEPT}$2 - $4
" ;;
  esac
}

# do_skill <path> <name>
do_skill() {
  local dir="$1" name="$2" rel inst f h
  local changed="" user_files="" extra="" rows=""
  case "$(pack_path_key "$dir")" in
    "$(pack_path_key "$SKILLS_DIR")"/*) ;;
    *) act "kept        : $dir (outside the skills directory)"; record skill "$dir" keep "outside the skills directory"; return 0 ;;
  esac
  if [ ! -d "$dir" ]; then
    act "kept        : $dir (not installed)"; record skill "$dir" absent "not installed"; return 0
  fi
  if [ "$LEGACY" = "1" ]; then
    if [ -f "$dir/SKILL.md" ] && grep -q -E "^name:[[:space:]]*['\"]?${name}['\"]?[[:space:]]*$" "$dir/SKILL.md"; then
      [ "$DRY" = "1" ] || rm -rf -- "$dir"; act "$VERB     : $dir"; record skill "$dir" removed "legacy"
    else
      act "kept        : $dir (legacy: no name field matched)"; record skill "$dir" keep "legacy"
    fi
    return 0
  fi
  rows=$(unit_files "$dir")
  if [ -z "$rows" ]; then
    act "kept        : $dir (the receipt records no file for it)"; record skill "$dir" keep "no file recorded"; return 0
  fi
  # The files the receipt records, and what the disk holds now.
  while IFS=$SEP read -r rel inst; do
    [ -n "$rel" ] || continue
    f="$dir/$rel"
    if [ -z "$inst" ]; then
      # The pack wrote nothing here: the bytes on disk are the user's.
      [ -f "$f" ] && user_files="${user_files}${rel}, "
      continue
    fi
    [ -f "$f" ] || continue                       # already gone
    h=$(sha256_of "$f" || printf '')
    if [ "$h" != "$inst" ]; then changed="${changed}${rel}, "; fi
  done <<SKILLROWS
$rows
SKILLROWS
  # The files on disk that the receipt does not know about.
  extra=$( ( cd -- "$dir" 2>/dev/null && find . -type f -print ) 2>/dev/null | sed 's|^\./||' \
    | LC_ALL=C sort | grep -vx -F -f <(printf '%s\n' "$rows" | tr '\037' '\n') | tr '\n' ',' || true)
  if [ -n "$changed" ]; then
    changed=${changed%, }
    act "kept        : $dir (changed: $changed)"
    act "              to move it aside: mv \"$dir\" \"$dir.pack-save\""
    record skill "$dir" keep "changed: $changed"
    return 0
  fi
  if [ -n "$user_files" ]; then
    user_files=${user_files%, }
    act "kept        : $dir (the user's own file was kept: $user_files)"
    record skill "$dir" keep "the user's own file was kept: $user_files"
    return 0
  fi
  if [ -n "$extra" ]; then
    extra=${extra%, }
    act "kept        : $dir (not owned by the pack: $extra)"
    act "              to move it aside: mv \"$dir\" \"$dir.pack-save\""
    record skill "$dir" keep "not owned by the pack: $extra"
    return 0
  fi
  [ "$DRY" = "1" ] || rm -rf -- "$dir"
  act "$VERB     : $dir"; record skill "$dir" removed "unmodified"
}

# do_instruction <path> <name> <region-sha256>
do_instruction() {
  local file="$1" name="$2" region_sha="$3"
  local begin end h n_begin n_end
  if [ ! -f "$file" ]; then
    act "kept        : $file (not installed)"; record instruction "$file" absent "not installed"; return 0
  fi
  n_begin=$(count_occurrences "$MARKER_BEGIN" "$file")
  n_end=$(count_occurrences "$MARKER_END" "$file")
  if [ "$n_begin" = "0" ]; then
    act "kept        : $file (no pack block)"; record instruction "$file" absent "no block"; return 0
  fi
  if [ "$n_begin" != "1" ] || [ "$n_end" -lt 1 ]; then
    act "kept        : $file ($n_begin begin markers, $n_end end markers)"
    record instruction "$file" keep "ambiguous markers"; return 0
  fi
  begin=$(byte_offset "$MARKER_BEGIN" "$file")
  # The end marker is looked for after the begin marker, so a marker in the
  # user's own text before the block cannot end it early.
  tail -c "+$((begin + 1))" -- "$file" > "$WORKDIR/instr.tail"
  end=$(byte_offset "$MARKER_END" "$WORKDIR/instr.tail")
  if [ -z "$end" ]; then
    act "kept        : $file (the begin marker has no end marker)"
    record instruction "$file" keep "no end marker"; return 0
  fi
  head -c "$((end + ${#MARKER_END}))" -- "$WORKDIR/instr.tail" > "$WORKDIR/region.bin"
  h=$(sha256_of "$WORKDIR/region.bin" || printf '')
  if [ "$LEGACY" != "1" ]; then
    if [ -z "$region_sha" ]; then
      act "kept        : $file (the receipt records no hash for the pack block)"
      record instruction "$file" keep "no region hash"; return 0
    fi
    if [ "$h" != "$region_sha" ]; then
      act "kept        : $file (the pack block was changed after the install)"
      record instruction "$file" keep "the pack block was changed after the install"; return 0
    fi
  fi
  if [ "$DRY" = "1" ]; then
    act "$VERB     : the routing block from $file"
    record instruction "$file" removed "unmodified"; return 0
  fi
  local bak="$file.bak-$TIMESTAMP"
  cp -p -- "$file" "$bak" && add_backup "$bak"
  routing_cut "$file" "$begin" "$((begin + end + ${#MARKER_END}))" "$WORKDIR"
  if [ -s "$file" ]; then
    act "$VERB     : the routing block from $file"
    act "backup      : $bak"
  else
    act "$VERB     : the routing block from $file (the file is now empty and was kept)"
    act "backup      : $bak"
  fi
  record instruction "$file" removed "unmodified"
}

# do_settings <path> <name>
do_settings() {
  local file="$1" name="$2" ids="$WORKDIR/settings.ids" n=0 bak err=""
  if [ ! -f "$file" ]; then
    act "kept        : $file (not installed)"; record settings "$file" absent "not installed"; return 0
  fi
  : > "$ids"
  if [ -f "$GATES_JSON" ]; then
    awk -f "$LIB_DIR/json.awk" "$GATES_JSON" 2>/dev/null \
      | awk -F'\t' -v gdir="$GATES_DIR" -v proot="$ROOT" '
          $1 ~ /^hooks\..*\.command$/ {
            v = $3
            gsub(/\{\{GATES_DIR\}\}/, gdir, v)
            gsub(/\{\{PACK_ROOT\}\}/, proot, v)
            print v
          }' >> "$ids"
  fi
  if [ ! -s "$ids" ]; then
    act "kept        : $file (the pack's hook commands are not known)"
    record settings "$file" keep "the pack's hook commands are not known"; return 0
  fi
  if [ -z "$HELPER" ]; then
    act "kept        : $file (no python on PATH to rewrite the settings file)"
    record settings "$file" keep "no JSON interpreter"; return 0
  fi
  err=$("$HELPER" "$WORKDIR/asp-settings.py" "$file" "$ids" "$PACK_MARKER" "$WORKDIR/settings.new" 2>&1) || true
  case "$err" in
    ERROR=*) warn "$err"; FAILED=1; record settings "$file" keep "${err#ERROR=}"; return 0 ;;
  esac
  n=$(printf '%s\n' "$err" | sed -n 's/^REMOVED=//p' | head -1)
  n=${n:-0}
  if [ "$n" -eq 0 ]; then
    act "kept        : $file (the pack's hook commands are not registered)"
    record settings "$file" absent "nothing registered"; return 0
  fi
  if [ "$DRY" = "1" ]; then
    act "$VERB     : $n pack hook command(s) from $file"; record settings "$file" removed "unmodified"; return 0
  fi
  bak="$file.bak-$TIMESTAMP"
  cp -p -- "$file" "$bak" && add_backup "$bak"
  cat -- "$WORKDIR/settings.new" > "$file"
  act "$VERB     : $n pack hook command(s) from $file"
  act "backup      : $bak"
  record settings "$file" removed "unmodified"
}

# --------------------------------------------------------------- the audit

# write_audit - append the uninstall record to the receipt.  The receipt is
# the audit trail: it is kept, never deleted, and it gains one history entry
# that says what was removed and what was preserved.
write_audit() {
  local out="$WORKDIR/receipt.new" bak size
  # The new history entry, rendered the same way the PowerShell twin renders
  # it, so the two receipts read the same.
  awk -v IID="$1" -v TS="$NOW_ISO" -v PVER="$PACK_VERSION" \
      -F'\037' -v units_out="$WORKDIR/audit.entry" '
    function jesc(s) {
      gsub(/\\/, "\\\\", s); gsub(/"/, "\\\"", s)
      gsub(/\t/, " ", s); gsub(/\r/, " ", s); gsub(/\n/, "\\n", s)
      return s
    }
    function jopt(s) { return (s == "" ? "null" : "\"" jesc(s) "\"") }
    FILENAME == ARGV[1] {
      nu++; upath[nu] = $1; ukind[nu] = $2; uname[nu] = $3; ustate[nu] = $4
      ubefore[nu] = $5; uregion[nu] = $6; next
    }
    FILENAME == ARGV[2] {
      for (i = 1; i <= nu; i++) if (upath[i] == $1) {
        nf[i]++; fr[i, nf[i]] = $2; fi[i, nf[i]] = $3; fb[i, nf[i]] = $4; fz[i, nf[i]] = $5
      }
      next
    }
    FILENAME == ARGV[3] {
      for (i = 1; i <= nu; i++) if (upath[i] == $2 && ukind[i] == $1) { uact[i] = $3; udet[i] = $4 }
      next
    }
    END {
      s = "    {\n"
      s = s "      \"install_id\": \"" jesc(IID) "\",\n"
      s = s "      \"timestamp\": \"" jesc(TS) "\",\n"
      s = s "      \"pack_version\": \"" jesc(PVER) "\",\n"
      s = s "      \"status\": \"uninstalled\",\n"
      s = s "      \"units\": [\n"
      for (i = 1; i <= nu; i++) {
        s = s "        {\"kind\": \"" jesc(ukind[i]) "\", \"name\": \"" jesc(uname[i]) "\", \"path\": \"" jesc(upath[i]) "\", \"state_before\": \"" jesc(ustate[i]) "\", \"sha256_before\": " jopt(ubefore[i])
        if (uregion[i] != "") s = s ", \"region_sha256\": \"" jesc(uregion[i]) "\""
        s = s ", \"action\": \"" jesc(uact[i]) "\", \"reason\": \"" jesc(udet[i]) "\", \"files\": ["
        for (k = 1; k <= nf[i]; k++) {
          s = s (k > 1 ? ", " : "") "{\"rel\": \"" jesc(fr[i, k]) "\", \"sha256_installed\": " jopt(fi[i, k]) ", \"sha256_before\": " jopt(fb[i, k]) ", \"size\": " (fz[i, k] == "" ? "0" : fz[i, k]) "}"
        }
        s = s "]}" (i < nu ? "," : "") "\n"
      }
      s = s "      ]\n"
      s = s "    }\n"
      printf "%s", s > units_out
    }
  ' "$UNITS" "$FILES" "$ACTIONS" || return 1
  [ -s "$WORKDIR/audit.entry" ] || return 1
  # The new entry goes into the history array, before its closing bracket.
  size=$(wc -c < "$RECEIPT" | tr -d ' ')
  awk -v size="$size" '
    function find_from(s, needle, start,   p, i) {
      p = index(substr(s, start), needle)
      return (p == 0 ? 0 : p + start - 1)
    }
    FILENAME == ARGV[2] { entry = entry $0 "\n"; next }
    { text = text $0 "\n" }
    END {
      if (length(text) > size + 0) text = substr(text, 1, length(text) - 1)
      sub(/\n$/, "", entry)
      n = length(text)
      key = index(text, "\"history\":")
      if (key == 0) { print "the receipt has no history array" > "/dev/stderr"; exit 3 }
      open = find_from(text, "[", key)
      if (open == 0) { print "the history array of the receipt was not found" > "/dev/stderr"; exit 3 }
      cls = 0
      for (i = n; i >= 1; i--) if (substr(text, i, 1) == "]") { cls = i; break }
      if (cls == 0) { print "the history array of the receipt was not found" > "/dev/stderr"; exit 3 }
      if (substr(text, cls + 1) !~ /^[ \t\r\n]*\}[ \t\r\n]*$/) {
        print "the history array of the receipt was not found" > "/dev/stderr"; exit 3
      }
      core = substr(text, open + 1, cls - open - 1)
      tail_ws = core
      gsub(/[^ \t\r\n]/, "", tail_ws)
      sub(/[ \t\r\n]+$/, "", core)
      comma = (core == "" ? "" : ",")
      printf "%s%s%s\n%s%s%s", substr(text, 1, open), core, comma, entry, tail_ws, substr(text, cls)
    }
  ' "$RECEIPT" "$WORKDIR/audit.entry" > "$out" || return 1
  [ -s "$out" ] || return 1
  awk -f "$LIB_DIR/json.awk" "$out" > /dev/null 2>&1 || return 1
  bak="$RECEIPT.bak-$TIMESTAMP"
  cp -p -- "$RECEIPT" "$bak" && add_backup "$bak"
  cat -- "$out" > "$RECEIPT"
}

# --------------------------------------------------------------- the driver

write_helper

if [ "$LEGACY" = "1" ]; then
  warn "LEGACY MODE: the skills are identified by the name field in SKILL.md."
  warn "LEGACY MODE: a skill you wrote yourself with the same name WILL BE DELETED."
  warn "LEGACY MODE: the routing block is cut without checking that it still matches the pack."
fi

if [ "$LEGACY" != "1" ] && [ ! -f "$RECEIPT" ]; then
  hdr "Nothing to remove"
  say "No installation receipt was found for target '$TARGET' in scope '$SCOPE' at:"
  say "  $RECEIPT"
  say "The receipt is the only proof that this pack installed anything, and it"
  say "lives in the scope the pack was installed into."
  say "Nothing was removed and nothing was changed."
  say "Re-run with --legacy to use the old name-based heuristic. It can delete a"
  say "skill you wrote yourself."
  hdr "Verdict"
  say "Uninstall         : INCOMPLETE - no receipt, so no removal could be proven"
  exit 1
fi

if [ "$LEGACY" != "1" ]; then
  read_receipt "$RECEIPT"
  if [ ! -s "$UNITS" ]; then
    hdr "Nothing to remove"
    say "The receipt $RECEIPT records no installed unit."
    say "Nothing was removed and nothing was changed."
    hdr "Verdict"
    say "Uninstall         : INCOMPLETE - the receipt records nothing to remove"
    exit 1
  fi
fi

hdr "Pack"
say "Pack        : $PACK_NAME $PACK_VERSION"
say "Target      : $TARGET ($DETECT_REASON)"
say "Scope       : $SCOPE"
say "Skills dir  : $SKILLS_DIR"
say "Instruction : $INSTRUCTION_FILE"
say "Receipt     : $RECEIPT"
# The scope fell back to project: the note was already reported as a warning
# above, so it is only listed here.
[ -n "$SCOPE_NOTE" ] && say "Note        : $SCOPE_NOTE"

if [ "$DRY" = "1" ]; then
  hdr "DRY RUN - nothing will be changed"
else
  hdr "Removing $PACK_NAME $PACK_VERSION"
  if [ "$YES" != "1" ]; then
    printf 'Remove the pack from these locations? [y/N]: ' >&2
    reply=""
    if [ -t 0 ]; then read -r reply || reply=""
    elif [ -r /dev/tty ]; then read -r < /dev/tty || reply=""
    fi
    case "$(printf '%s' "$reply" | tr '[:upper:]' '[:lower:]')" in
      y|yes) ;;
      *) say "Aborted - nothing was changed."; exit 0 ;;
    esac
  fi
fi

if [ "$LEGACY" = "1" ]; then
  while IFS= read -r n; do
    [ -n "$n" ] || continue
    [ -d "$SKILLS_DIR/$n" ] && do_skill "$SKILLS_DIR/$n" "$n"
  done <<SKILLS
$SKILL_NAMES
SKILLS
  do_instruction "$INSTRUCTION_FILE" "$(basename -- "$INSTRUCTION_FILE")" ""
  do_settings "$SETTINGS_FILE" "$(basename -- "$SETTINGS_FILE")"
else
  while IFS=$SEP read -r path kind name state before region; do
    case "$kind" in
      skill) do_skill "$path" "$name" ;;
      instruction) do_instruction "$path" "$name" "$region" ;;
      settings) do_settings "$path" "$name" ;;
      *) act "kept        : $path (unknown unit kind)"; record "$kind" "$path" keep "unknown unit kind" ;;
    esac
  done < "$UNITS"
fi

if [ "$DRY" = "1" ]; then
  hdr "Dry run complete - no file was created, changed or deleted"
  exit 0
fi

if [ "$LEGACY" != "1" ] && [ -f "$RECEIPT" ] && { [ -n "$REMOVED" ] || [ -n "$KEPT" ]; }; then
  if write_audit "uninstall-$NOW_ISO-$$"; then
    act "receipt     : $RECEIPT (kept, marked uninstalled)"
  else
    warn "the receipt $RECEIPT could not be updated with the uninstall record"
    FAILED=1
  fi
fi

# ----------------------------------------------------------------- receipt

hdr "Receipt"
say "Removed           :"
if [ -n "$REMOVED" ]; then
  while IFS= read -r r; do [ -n "$r" ] && say "  $r"; done <<REMOVED
$REMOVED
REMOVED
else
  say "  (nothing)"
fi
say "Kept in place     :"
if [ -n "$KEPT" ]; then
  while IFS= read -r r; do [ -n "$r" ] && say "  $r"; done <<KEPT
$KEPT
KEPT
else
  say "  (nothing)"
fi
say "To move a kept skill aside (the pacman convention):"
say "  mv \"<skill directory>\" \"<skill directory>.pack-save\""

hdr "Backups (never deleted - restore from these by hand)"
backup_list="$BACKUPS"
for d in "$SKILLS_DIR" "$(dirname -- "$INSTRUCTION_FILE")" "$(dirname -- "$SETTINGS_FILE")"; do
  [ -d "$d" ] || continue
  for b in "$d"/*.bak-*; do
    [ -e "$b" ] || continue
    backup_list="${backup_list}${b}
"
  done
done
if [ -n "$backup_list" ]; then
  printf '%s' "$backup_list" | LC_ALL=C sort -u | while IFS= read -r b; do
    [ -n "$b" ] && say "  $b"
  done
else
  say "  (none found)"
fi

hdr "Verdict"
if [ "$FAILED" = "1" ]; then
  say "Uninstall         : INCOMPLETE - something the pack installed is still in place"
  exit 1
fi
if [ -n "$KEPT" ]; then
  say "Uninstall         : INCOMPLETE - the files you changed were kept"
  exit 1
fi
say "Uninstall         : COMPLETE"
exit 0
