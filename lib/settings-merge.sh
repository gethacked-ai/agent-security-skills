# settings.json merge for the pack's enforcement gates.
#
# Sourced, never executed. The merge needs a real JSON parser, so the helper
# is written into the scratch directory: the pack ships no extra files and the
# operator's environment is never modified.
#
# The pack's own entries inside a settings file are recognised by the
# "agent-security-skills" marker token or by a reference to one of the gate
# script file names that ship in the pack's gates/ directory (basename match,
# so the pack may be moved or re-downloaded without duplicating entries).

# write_merge_helper - materialise the node and python merge helpers.
write_merge_helper() {
  cat > "$WORKDIR/merge-settings.js" <<'MERGE_JS'
const fs = require('fs');
const path = require('path');
function out(s) { process.stdout.write(s + '\n'); }
const settingsPath = process.argv[2];
const gatesDir = process.argv[3];
const packRoot = process.argv[4];
const gatesPath = process.argv[5];
const mode = process.argv[6] === 'remove' ? 'remove' : 'merge';
const toPosix = p => p.replace(/\\/g, '/');
function readJson(file) {
  const raw = fs.readFileSync(file, 'utf8');
  if (raw.trim() === '') return {};
  return JSON.parse(raw);
}
let settings;
try { settings = readJson(settingsPath); }
catch (e) { out('ERROR=cannot parse the settings file as JSON: ' + e.message); process.exit(0); }
if (!settings || typeof settings !== 'object' || Array.isArray(settings)) {
  out('ERROR=the settings file is not a JSON object'); process.exit(0);
}
const gateNames = new Set();
try {
  for (const f of fs.readdirSync(gatesDir)) {
    if (fs.statSync(path.join(gatesDir, f)).isFile()) gateNames.add(f.toLowerCase());
  }
} catch (e) { /* no gate scripts on disk: the marker token is the only signal */ }
function referencesGate(cmd) {
  if (typeof cmd !== 'string') return false;
  if (cmd.indexOf('agent-security-skills') !== -1) return true;
  const norm = cmd.replace(/\\/g, '/');
  for (const tok of norm.split(/[\s"'`]+/)) {
    if (!tok) continue;
    const base = tok.split('/').pop().toLowerCase();
    if (gateNames.has(base)) return true;
  }
  return false;
}
function isPackEntry(entry) {
  if (!entry || typeof entry !== 'object') return false;
  const list = Array.isArray(entry.hooks) ? entry.hooks : [];
  for (const h of list) if (h && referencesGate(h.command)) return true;
  return false;
}
let added = 0, replaced = 0, removed = 0;
if (mode === 'remove') {
  if (settings.hooks && typeof settings.hooks === 'object' && !Array.isArray(settings.hooks)) {
    for (const event of Object.keys(settings.hooks)) {
      const list = settings.hooks[event];
      if (!Array.isArray(list)) continue;
      const kept = list.filter(e => { if (isPackEntry(e)) { removed++; return false; } return true; });
      if (kept.length === 0) delete settings.hooks[event]; else settings.hooks[event] = kept;
    }
    if (Object.keys(settings.hooks).length === 0) delete settings.hooks;
  }
} else {
  let gates;
  try { gates = readJson(gatesPath); }
  catch (e) { out('ERROR=cannot parse the gate definition as JSON: ' + e.message); process.exit(0); }
  if (!gates || typeof gates !== 'object' || Array.isArray(gates)) {
    out('ERROR=the gate definition is not a JSON object'); process.exit(0);
  }
  const gdir = toPosix(path.resolve(gatesDir));
  const proot = toPosix(path.resolve(packRoot));
  const REL = /(^|[\s"'=])((?:[A-Za-z0-9._-]+\/)*[A-Za-z0-9._-]+\.(?:sh|ps1|py|js|mjs|cmd|bat))/g;
  function substitute(value) {
    if (typeof value !== 'string') return value;
    let s = value.split('{{GATES_DIR}}').join(gdir);
    s = s.split('{{PACK_ROOT}}').join(proot);
    s = s.replace(REL, (m, pre, rel) => {
      const c1 = path.resolve(gatesDir, rel);
      const c2 = path.resolve(packRoot, rel);
      if (fs.existsSync(c1)) return pre + toPosix(c1);
      if (fs.existsSync(c2)) return pre + toPosix(c2);
      return m;
    });
    return s;
  }
  function substituteDeep(node) {
    if (Array.isArray(node)) return node.map(substituteDeep);
    if (node && typeof node === 'object') {
      const r = {};
      for (const k of Object.keys(node)) r[k] = substituteDeep(node[k]);
      return r;
    }
    return substitute(node);
  }
  if (!settings.hooks || typeof settings.hooks !== 'object' || Array.isArray(settings.hooks)) settings.hooks = {};
  const gateHooks = (gates.hooks && typeof gates.hooks === 'object') ? gates.hooks : {};
  for (const event of Object.keys(gateHooks)) {
    const incoming = substituteDeep(gateHooks[event]);
    const existing = Array.isArray(settings.hooks[event]) ? settings.hooks[event].slice() : [];
    const result = [];
    let placed = 0;
    for (const e of existing) {
      if (isPackEntry(e)) {
        if (placed < incoming.length) { result.push(incoming[placed]); placed++; replaced++; }
        else removed++;
      } else result.push(e);
    }
    while (placed < incoming.length) { result.push(incoming[placed]); placed++; added++; }
    settings.hooks[event] = result;
  }
  for (const k of Object.keys(gates)) {
    if (k === 'hooks') continue;
    if (!(k in settings)) settings[k] = gates[k];
  }
}
const before = fs.existsSync(settingsPath) ? fs.readFileSync(settingsPath, 'utf8') : null;
const after = JSON.stringify(settings, null, 2) + '\n';
const touched = (mode === 'remove') ? removed > 0 : (added + replaced + removed) > 0;
const changed = touched && before !== after;
if (changed) fs.writeFileSync(settingsPath, after);
out('CHANGED=' + (changed ? 1 : 0));
out('ADDED=' + added);
out('REPLACED=' + replaced);
out('REMOVED=' + removed);
out('FILE=' + settingsPath);
MERGE_JS

  cat > "$WORKDIR/merge-settings.py" <<'MERGE_PY'
import json, os, re, sys
settings_path, gates_dir, pack_root, gates_path = sys.argv[1:5]
mode = sys.argv[5] if len(sys.argv) > 5 else 'merge'
def out(s): print(s)
def to_posix(p): return p.replace('\\', '/')
def read_json(file):
    with open(file, 'r', encoding='utf-8') as fh:
        raw = fh.read()
    return {} if raw.strip() == '' else json.loads(raw)
try:
    settings = read_json(settings_path)
except Exception as exc:
    out('ERROR=cannot parse the settings file as JSON: %s' % exc); sys.exit(0)
if not isinstance(settings, dict):
    out('ERROR=the settings file is not a JSON object'); sys.exit(0)
gate_names = set()
try:
    for f in os.listdir(gates_dir):
        if os.path.isfile(os.path.join(gates_dir, f)):
            gate_names.add(f.lower())
except Exception:
    pass
def references_gate(cmd):
    if not isinstance(cmd, str):
        return False
    if 'agent-security-skills' in cmd:
        return True
    for tok in cmd.replace('\\', '/').split():
        base = tok.split('/')[-1].strip('"\'').lower()
        if base and base in gate_names:
            return True
    return False
def is_pack_entry(entry):
    if not isinstance(entry, dict):
        return False
    for h in entry.get('hooks') or []:
        if isinstance(h, dict) and references_gate(h.get('command')):
            return True
    return False
added = replaced = removed = 0
if mode == 'remove':
    hooks = settings.get('hooks')
    if isinstance(hooks, dict):
        for event in list(hooks.keys()):
            lst = hooks.get(event)
            if not isinstance(lst, list):
                continue
            kept = []
            for e in lst:
                if is_pack_entry(e):
                    removed += 1
                else:
                    kept.append(e)
            if kept:
                hooks[event] = kept
            else:
                del hooks[event]
        if not hooks:
            settings.pop('hooks', None)
else:
    try:
        gates = read_json(gates_path)
    except Exception as exc:
        out('ERROR=cannot parse the gate definition as JSON: %s' % exc); sys.exit(0)
    if not isinstance(gates, dict):
        out('ERROR=the gate definition is not a JSON object'); sys.exit(0)
    gdir = to_posix(os.path.abspath(gates_dir))
    proot = to_posix(os.path.abspath(pack_root))
    REL = re.compile(r'(^|[\s"\'=])((?:[A-Za-z0-9._-]+/)*[A-Za-z0-9._-]+\.(?:sh|ps1|py|js|mjs|cmd|bat))')
    def substitute(value):
        if not isinstance(value, str):
            return value
        s = value.replace('{{GATES_DIR}}', gdir).replace('{{PACK_ROOT}}', proot)
        def fix(m):
            pre, rel = m.group(1), m.group(2)
            for base in (gates_dir, pack_root):
                cand = os.path.abspath(os.path.join(base, rel))
                if os.path.exists(cand):
                    return pre + to_posix(cand)
            return m.group(0)
        return REL.sub(fix, s)
    def substitute_deep(node):
        if isinstance(node, list):
            return [substitute_deep(x) for x in node]
        if isinstance(node, dict):
            return dict((k, substitute_deep(v)) for k, v in node.items())
        return substitute(node)
    if not isinstance(settings.get('hooks'), dict):
        settings['hooks'] = {}
    gate_hooks = gates.get('hooks') if isinstance(gates.get('hooks'), dict) else {}
    for event in gate_hooks:
        incoming = substitute_deep(gate_hooks[event])
        existing = list(settings['hooks'].get(event) or [])
        result = []
        placed = 0
        for e in existing:
            if is_pack_entry(e):
                if placed < len(incoming):
                    result.append(incoming[placed]); placed += 1; replaced += 1
                else:
                    removed += 1
            else:
                result.append(e)
        while placed < len(incoming):
            result.append(incoming[placed]); placed += 1; added += 1
        settings['hooks'][event] = result
    for k in gates:
        if k == 'hooks':
            continue
        if k not in settings:
            settings[k] = gates[k]
before = None
if os.path.exists(settings_path):
    with open(settings_path, 'r', encoding='utf-8') as fh:
        before = fh.read()
after = json.dumps(settings, indent=2) + '\n'
touched = (removed > 0) if mode == 'remove' else ((added + replaced + removed) > 0)
changed = touched and before != after
if changed:
    with open(settings_path, 'w', encoding='utf-8', newline='') as fh:
        fh.write(after)
out('CHANGED=%d' % (1 if changed else 0))
out('ADDED=%d' % added)
out('REPLACED=%d' % replaced)
out('REMOVED=%d' % removed)
out('FILE=%s' % settings_path)
MERGE_PY
}

# ensure_settings_file <settings-file> - make sure there is a settings file to
# merge into. A user who has none yet gets an empty one: the merge helper
# reads the file as JSON, so "not there yet" must not look like "broken".
# The pack only ever calls this with --gates.
ensure_settings_file() {
  local f="$1" dir
  dir=$(dirname -- "$f")
  if [ ! -d "$dir" ]; then mkdir -p -- "$dir"; fi
  if [ ! -f "$f" ]; then printf '{}\n' > "$f"; fi
}

# print_gates_err - show why the merge helper failed, so the user can see why
# the gates are not in place instead of only being told that they are not.
print_gates_err() {
  if [ -s "$WORKDIR/gates.err" ]; then
    warn "Merge helper output:"
    sed -n '1,10p' "$WORKDIR/gates.err" >&2
  fi
}

# settings_merge <settings-file> <gates-dir> <pack-root> <gates-json|-> <mode> <out-file>
#   Runs the merge helper and leaves its report in <out-file>.
#   Returns 0 when the merge ran and wrote a report, and 1 when it could not
#   be performed at all - no JSON interpreter on PATH, or the helper died.
#   The caller must not treat "the merge did not run" as "the gates are
#   already registered": the gates are simply not in place.
settings_merge() {
  local settings="$1" gates_dir="$2" pack_root="$3" gates_json="$4" mode="$5" out="$6"
  local runner="" script="" rc=0
  write_merge_helper
  if command -v node >/dev/null 2>&1; then
    runner="node"; script="$WORKDIR/merge-settings.js"
  elif command -v python3 >/dev/null 2>&1; then
    runner="python3"; script="$WORKDIR/merge-settings.py"
  elif command -v python >/dev/null 2>&1; then
    runner="python"; script="$WORKDIR/merge-settings.py"
  else
    : > "$out"
    printf 'no node or python on PATH to merge settings.json safely\n' > "$WORKDIR/gates.err"
    return 1
  fi
  "$runner" "$script" "$settings" "$gates_dir" "$pack_root" "$gates_json" "$mode" > "$out" 2>"$WORKDIR/gates.err" || rc=$?
  if [ "$rc" -ne 0 ] || [ ! -s "$out" ]; then
    if [ ! -s "$WORKDIR/gates.err" ]; then
      printf 'the %s merge helper exited with code %s and wrote no report\n' "$runner" "$rc" > "$WORKDIR/gates.err"
    fi
    return 1
  fi
  return 0
}

# gates_register <settings-file> <gates-dir> <pack-root> <gates-json> <timestamp>
#   Registers the pack's gate hooks. Sets GATES_STATUS, GATES_INSTALLED,
#   GATES_FAILED and GATES_REASON.
#   Returns 0 when the gates are in place and 1 when they are not.
gates_register() {
  local settings_file="$1" gates_dir="$2" pack_root="$3" gates_json="$4" ts="$5"
  local merge_out g_changed g_added g_repl g_removed g_error bak rc created=0
  merge_out="$WORKDIR/gates.out"
  # Snapshot the settings file BEFORE the merge, so the backup holds the
  # user's original content and not the merged result.
  if [ -f "$settings_file" ]; then
    cp -p -- "$settings_file" "$WORKDIR/settings.orig"
  else
    # The merge reads the settings file as JSON, so a user who has none yet
    # gets an empty one to merge into.
    created=1
    ensure_settings_file "$settings_file"
  fi
  rc=0
  settings_merge "$settings_file" "$gates_dir" "$pack_root" "$gates_json" merge "$merge_out" || rc=$?
  if [ "$rc" -ne 0 ]; then
    # The merge never ran. The gates are NOT in place, and the receipt must
    # not say that they are.
    if [ "$created" = "1" ]; then rm -f -- "$settings_file"; fi
    GATES_STATUS="NOT INSTALLED - the settings file could not be merged"
    GATES_INSTALLED="no"
    GATES_FAILED="1"
    GATES_REASON="no JSON interpreter (node or python) is on PATH, so the gate hooks could not be merged into $settings_file"
    warn "Could not register the gates: no JSON interpreter (node or python) is on PATH."
    warn "The gates are NOT installed and $settings_file was not changed."
    print_gates_err
    FAILED_CHECKS="${FAILED_CHECKS}gates: could not merge the gate hooks into $settings_file (no node or python on PATH)
"
    return 1
  fi
  g_changed=$(sed -n 's/^CHANGED=//p' "$merge_out" | head -1)
  g_added=$(sed -n 's/^ADDED=//p' "$merge_out" | head -1)
  g_repl=$(sed -n 's/^REPLACED=//p' "$merge_out" | head -1)
  g_removed=$(sed -n 's/^REMOVED=//p' "$merge_out" | head -1)
  g_error=$(sed -n 's/^ERROR=//p' "$merge_out" | head -1)
  if [ -n "$g_error" ]; then
    if [ "$created" = "1" ]; then rm -f -- "$settings_file"; fi
    GATES_STATUS="NOT INSTALLED - $g_error"
    GATES_INSTALLED="no"
    GATES_FAILED="1"
    GATES_REASON="$g_error"
    warn "Could not register the gates: $g_error"
    warn "The gates are NOT installed and $settings_file was not changed."
    print_gates_err
    FAILED_CHECKS="${FAILED_CHECKS}gates: $g_error
"
    return 1
  fi
  if [ "$g_changed" = "1" ]; then
    bak="$settings_file.bak-$ts"
    if [ -f "$WORKDIR/settings.orig" ]; then
      cp -p -- "$WORKDIR/settings.orig" "$bak"
      add_backup "$bak"
      act "backup      : $bak"
    fi
    act "gates       : registered in $settings_file (added $g_added, replaced $g_repl, removed $g_removed)"
    GATES_INSTALLED="yes"
    GATES_STATUS="installed (added $g_added, replaced $g_repl, removed $g_removed)"
  else
    act "gates       : already registered in $settings_file - unchanged"
    GATES_INSTALLED="yes"
    GATES_STATUS="already registered - unchanged"
  fi
  return 0
}

# gates_unregister <settings-file> <gates-dir> <pack-root>
#   Removes the pack's gate hooks. Sets GATES_REMOVED and GATES_FAILED.
#   Returns 0 when the pack's entries are gone and 1 when they are not.
gates_unregister() {
  local settings_file="$1" gates_dir="$2" pack_root="$3"
  local merge_out g_error g_removed rc=0
  merge_out="$WORKDIR/gates.out"
  settings_merge "$settings_file" "$gates_dir" "$pack_root" - remove "$merge_out" || rc=$?
  if [ "$rc" -ne 0 ]; then
    GATES_REMOVED="failed - the settings file could not be merged, so the pack's gate entries are still registered"
    GATES_FAILED="1"
    warn "Could not remove the gate entries: no JSON interpreter (node or python) is on PATH."
    warn "The pack's gate entries are still registered in $settings_file."
    print_gates_err
    return 1
  fi
  g_error=$(sed -n 's/^ERROR=//p' "$merge_out" | head -1)
  g_removed=$(sed -n 's/^REMOVED=//p' "$merge_out" | head -1)
  if [ -n "$g_error" ]; then
    GATES_REMOVED="failed - $g_error"
    GATES_FAILED="1"
    warn "Could not remove the gate entries: $g_error"
    print_gates_err
    return 1
  fi
  GATES_REMOVED="yes ($g_removed pack entries removed from $settings_file)"
  act "gates       : removed $g_removed pack entries from $settings_file"
  return 0
}
