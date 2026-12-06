# settings.json merge for the pack's enforcement gates.
#
# Sourced, never executed. The merge needs a real JSON parser, so the helper
# is written into the scratch directory: the pack ships no extra files and the
# operator's environment is never modified. The helper is a python program:
# python is the interpreter the POSIX side of the pack already needs (the
# uninstaller rewrites the settings file with python), so the merge adds no
# dependency the pack does not already carry.
#
# The pack's own entries inside a settings file are recognised by their marker
# comment, "# agent-security-skills:owned", which the pack appends to every
# hook command it installs. Ownership is decided per command, never per group
# and never by a file name, so a user's own hook is never removed and never
# replaced. A command installed by an older version of the pack (before the
# marker existed) is recognised by a separate migration rule: it must name one
# file, that file must be a gate script under this pack's gates/ directory,
# and it must not name any other file.
#
# The user's settings file is edited as text: only the hooks section is
# rewritten, everything outside it keeps the user's bytes, and the user's
# indentation, newline and key order are preserved.
#
# The Windows twin is lib/settings-merge.ps1. Both use the same marker and the
# same rules, so a pack installed on one platform is removable on the other.

# write_merge_helper - materialise the python merge helper.
write_merge_helper() {
  cat > "$WORKDIR/merge-settings.py" <<'MERGE_PY'
# settings.json merge for the pack's enforcement gates - python implementation.
#
# Ownership of a hook command is EXACT: a command belongs to the pack only when
# it carries the pack's marker comment. Nothing is inferred from a file name, a
# path fragment or a keyword, so a user hook that merely mentions one of the
# pack's file names is never touched.
#
# The user's file is edited as TEXT: only the hooks section is rewritten and
# every byte outside it is left alone.

import json
import os
import re
import sys

MARKER_COMMENT = '# agent-security-skills:owned'
GATE_SCRIPTS = ['stop-gate.sh', 'stop-gate.ps1', 'secret-gate.sh', 'secret-gate.ps1']


def out(s):
    print(s)


def fail(msg):
    out('ERROR=' + msg)
    sys.exit(0)


settings_path, gates_dir, pack_root, gates_path = sys.argv[1:5]
mode = sys.argv[5] if len(sys.argv) > 5 else 'merge'

WS = ' \t\n\r'


def is_ws(c):
    return c in WS


def skip_ws(text, i):
    while i < len(text) and is_ws(text[i]):
        i += 1
    return i


def read_string(text, i):
    value = ''
    i += 1
    while i < len(text):
        c = text[i]
        if c == '"':
            return value, i + 1
        if c == '\\':
            e = text[i + 1]
            i += 2
            if e == 'n':
                value += '\n'
            elif e == 't':
                value += '\t'
            elif e == 'r':
                value += '\r'
            elif e == 'b':
                value += '\b'
            elif e == 'f':
                value += '\f'
            elif e == 'u':
                value += chr(int(text[i:i + 4], 16))
                i += 4
            else:
                value += e
            continue
        value += c
        i += 1
    return value, i


def skip_value(text, i):
    c = text[i]
    if c == '"':
        return read_string(text, i)[1]
    if c in '{[':
        depth = 0
        while i < len(text):
            ch = text[i]
            if ch == '"':
                i = read_string(text, i)[1]
                continue
            if ch in '{[':
                depth += 1
            elif ch in '}]':
                depth -= 1
                if depth == 0:
                    return i + 1
            i += 1
        return i
    while i < len(text) and (not is_ws(text[i]) and text[i] not in ',}]'):
        i += 1
    return i


def scan_object(text, obj_start):
    """The properties of the object that starts at obj_start."""
    props = []
    i = skip_ws(text, obj_start + 1)
    while i < len(text) and text[i] != '}':
        if text[i] == ',':
            i = skip_ws(text, i + 1)
            continue
        key_start = i
        key, i = read_string(text, i)
        i = skip_ws(text, i)
        i += 1
        i = skip_ws(text, i)
        val_start = i
        val_end = skip_value(text, val_start)
        props.append({'key': key, 'key_start': key_start,
                      'val_start': val_start, 'val_end': val_end})
        i = skip_ws(text, val_end)
    return {'props': props, 'close': i, 'start': obj_start}


def scan_array(text, arr_start):
    """The items of the array that starts at arr_start."""
    items = []
    i = skip_ws(text, arr_start + 1)
    while i < len(text) and text[i] != ']':
        if text[i] == ',':
            i = skip_ws(text, i + 1)
            continue
        start = i
        end = skip_value(text, start)
        items.append({'start': start, 'end': end})
        i = skip_ws(text, end)
    return {'items': items, 'close': i, 'start': arr_start}


def find_prop(props, name):
    for p in props:
        if p['key'] == name:
            return p
    return None


def indent_of(text, index):
    """The whitespace in front of the line that holds index."""
    start = text.rfind('\n', 0, index - 1) + 1
    i = start
    while i < len(text) and text[i] in ' \t':
        i += 1
    if i != index:
        return ''
    return text[start:i]


def ws_start_before(text, index):
    """The start of the whitespace run that ends at index."""
    i = index
    while i > 0 and is_ws(text[i - 1]):
        i -= 1
    return i


# ------------------------------------------------------------ ownership ---

def is_marked(command):
    return isinstance(command, str) and MARKER_COMMENT in command


def file_refs(command):
    """The file paths a command mentions."""
    refs = []
    for tok in re.split(r'[\s"\'`]+', command):
        if not tok:
            continue
        tok = re.sub(r'[),;]+$', '', tok)
        if not tok:
            continue
        if '/' in tok or '\\' in tok or re.search(r'\.[A-Za-z0-9]{1,8}$', tok):
            refs.append(tok)
    return refs


def norm_path(p):
    s = p.replace('\\', '/')
    prefix = ''
    m = re.match(r'^([A-Za-z]:)/', s)
    if m:
        prefix = m.group(1).upper()
        s = s[len(m.group(1)):]
    absolute = s.startswith('/')
    parts = []
    for part in s.split('/'):
        if part == '' or part == '.':
            continue
        if part == '..':
            if parts:
                parts.pop()
            continue
        parts.append(part)
    return prefix + ('/' if absolute else '') + '/'.join(parts)


def is_legacy_pack(command, gates_dir):
    """True for a command an older pack version installed: it names exactly one
    file, that file is a gate script under the pack's own gates directory, and
    nothing else."""
    if not isinstance(command, str) or not command:
        return False
    if is_marked(command):
        return False
    refs = file_refs(command)
    if len(refs) != 1:
        return False
    ref = refs[0]
    if '/' not in ref and '\\' not in ref:
        return False
    norm = norm_path(ref)
    directory = norm_path(gates_dir)
    if not directory or not norm.startswith(directory + '/'):
        return False
    return norm.split('/')[-1] in GATE_SCRIPTS


# -------------------------------------------------------------- editing ---

def apply_edits(text, edits):
    edits.sort(key=lambda e: (e['start'], e['order']))
    result = []
    pos = 0
    for e in edits:
        if e['start'] < pos:
            continue
        result.append(text[pos:e['start']])
        result.append(e['text'])
        pos = e['end']
    result.append(text[pos:])
    return ''.join(result)


def removal_ranges(items, drop):
    """The text ranges that drop the given items of an array."""
    ranges = []
    i = 0
    while i < len(items):
        if i not in drop:
            i += 1
            continue
        j = i
        while j + 1 < len(items) and (j + 1) in drop:
            j += 1
        if j + 1 < len(items):
            ranges.append({'start': items[i]['start'], 'end': items[j + 1]['start']})
        elif i > 0:
            ranges.append({'start': items[i - 1]['end'], 'end': items[j]['end']})
        else:
            ranges.append({'start': items[i]['start'], 'end': items[j]['end']})
        i = j + 1
    return ranges


def remove_prop_range(obj, index):
    """The text range that drops one property of an object."""
    props = obj['props']
    if index < len(props) - 1:
        return {'start': props[index]['key_start'], 'end': props[index + 1]['key_start']}
    if index > 0:
        return {'start': props[index - 1]['val_end'], 'end': props[index]['val_end']}
    return {'start': obj['start'] + 1, 'end': obj['close']}


def prop_removal_ranges(props, drop):
    """The text ranges that drop the given properties of an object, so that two
    dropped neighbours never overlap."""
    ranges = []
    i = 0
    while i < len(props):
        if i not in drop:
            i += 1
            continue
        j = i
        while j + 1 < len(props) and (j + 1) in drop:
            j += 1
        if j + 1 < len(props):
            ranges.append({'start': props[i]['key_start'], 'end': props[j + 1]['key_start']})
        elif i > 0:
            ranges.append({'start': props[i - 1]['val_end'], 'end': props[j]['val_end']})
        else:
            ranges.append({'start': props[i]['key_start'], 'end': props[j]['val_end']})
        i = j + 1
    return ranges


# ------------------------------------------------------------- writing ----

def dump_json(value, unit, indent, nl):
    """The pack's own JSON, in the user's indentation style. `indent` is the
    indentation of the line the value sits on."""
    if unit == '':
        return json.dumps(value, separators=(',', ':'), ensure_ascii=False)
    raw = json.dumps(value, indent=2, ensure_ascii=False)
    lines = raw.split('\n')
    result = []
    for i, line in enumerate(lines):
        if i == 0:
            result.append(line)
            continue
        stripped = line.lstrip(' ')
        depth = (len(line) - len(stripped)) // 2
        result.append(indent + unit * depth + stripped)
    return nl.join(result)


def detect_style(text, root_empty):
    nl = '\r\n' if '\r\n' in text else '\n'
    unit = None
    lines = text.split('\n')
    for line in lines[1:]:
        m = re.match(r'^[ \t]+', line)
        if not m:
            continue
        if unit is None or len(m.group(0)) < len(unit):
            unit = m.group(0)
    if unit is None:
        unit = '  ' if root_empty else ''
    return {'nl': nl, 'unit': unit}


# ----------------------------------------------------------- the merge ----

def read_json(file):
    with open(file, 'r', encoding='utf-8') as handle:
        raw = handle.read()
    return {} if raw.strip() == '' else json.loads(raw)


before = ''
if os.path.exists(settings_path):
    with open(settings_path, 'r', encoding='utf-8') as handle:
        before = handle.read()
text = before
fresh = text.strip() == ''

try:
    settings = {} if fresh else json.loads(text)
except Exception as exc:
    fail('cannot parse the settings file as JSON: %s' % exc)
if not isinstance(settings, dict):
    fail('the settings file is not a JSON object')

root_start = 0 if fresh else skip_ws(text, 0)
if not fresh and text[root_start] != '{':
    fail('the settings file is not a JSON object')
root = {'props': [], 'close': 0, 'start': 0} if fresh else scan_object(text, root_start)
style = detect_style(text, len(root['props']) == 0)
unit = style['unit']
nl = style['nl']
root_indent = '' if fresh else indent_of(text, root['start'])

hooks_prop = find_prop(root['props'], 'hooks')
hooks = scan_object(text, hooks_prop['val_start']) if hooks_prop else None

edits = []
order = [0]
document = [None]


def edit(start, end, replacement):
    edits.append({'start': start, 'end': end, 'text': replacement, 'order': order[0]})
    order[0] += 1


counters = {'added': 0, 'replaced': 0, 'removed': 0, 'legacy': 0}

# ---- the pack's own gate definition
incoming = []
gate_raw = None
if mode == 'merge':
    try:
        gates = read_json(gates_path)
    except Exception as exc:
        fail('cannot parse the gate definition as JSON: %s' % exc)
    if not isinstance(gates, dict):
        fail('the gate definition is not a JSON object')
    gate_raw = gates
    gdir = os.path.abspath(gates_dir).replace('\\', '/')
    proot = os.path.abspath(pack_root).replace('\\', '/')
    rel_re = re.compile(r'(^|[\s"\'=])((?:[A-Za-z0-9._-]+/)*[A-Za-z0-9._-]+\.(?:sh|ps1|py|js|mjs|cmd|bat))')

    def substitute(value):
        if not isinstance(value, str):
            return value
        s = value.replace('{{GATES_DIR}}', gdir).replace('{{PACK_ROOT}}', proot)

        def fix(m):
            pre, rel = m.group(1), m.group(2)
            for base in (gates_dir, pack_root):
                candidate = os.path.abspath(os.path.join(base, rel))
                if os.path.exists(candidate):
                    return pre + candidate.replace('\\', '/')
            return m.group(0)

        return rel_re.sub(fix, s)

    def substitute_deep(node):
        if isinstance(node, list):
            return [substitute_deep(x) for x in node]
        if isinstance(node, dict):
            return dict((k, substitute_deep(v)) for k, v in node.items())
        return substitute(node)

    gate_hooks = gates.get('hooks')
    if not isinstance(gate_hooks, dict):
        gate_hooks = {}
    for event in gate_hooks:
        groups = []
        for raw_group in (gate_hooks[event] if isinstance(gate_hooks[event], list) else []):
            group = substitute_deep(raw_group)
            if not isinstance(group, dict):
                continue
            commands = []
            for command in (group.get('hooks') if isinstance(group.get('hooks'), list) else []):
                if not isinstance(command, dict):
                    continue
                cmd = dict((k, substitute(v)) for k, v in command.items())
                if isinstance(cmd.get('command'), str):
                    cmd['command'] = cmd['command'] + ' ' + MARKER_COMMENT
                commands.append(cmd)
            group['hooks'] = commands
            groups.append(group)
        incoming.append({'event': event, 'groups': groups})


# ---- helpers over the user's file

def group_info(group_start):
    """The command objects of one hook group."""
    obj = scan_object(text, group_start)
    gh = find_prop(obj['props'], 'hooks')
    arr = scan_array(text, gh['val_start']) if gh else {'items': [], 'close': group_start, 'start': group_start}
    cmds = []
    for item in arr['items']:
        props = scan_object(text, item['start'])['props']
        cp = find_prop(props, 'command')
        value = ''
        if cp:
            value = read_string(text, cp['val_start'])[0]
        cmds.append({'start': item['start'], 'end': item['end'], 'command': value})
    return {'start': group_start, 'arr': arr, 'cmds': cmds}


def is_multiline(obj):
    return '\n' in text[obj['start']:obj['close']]


def item_indent(arr, fallback):
    if arr['items']:
        ind = indent_of(text, arr['items'][-1]['start'])
        if ind:
            return ind
    return fallback


def separator_for(arr, indent):
    if not is_multiline(arr):
        return ' '
    return nl + indent


def prop_indent_of(obj):
    obj_indent = indent_of(text, obj['start'])
    if obj['props']:
        return indent_of(text, obj['props'][-1]['key_start'])
    return obj_indent + unit


def append_prop_to(obj, name, value_text):
    """Add one property to an object, in the file's own style."""
    obj_indent = indent_of(text, obj['start'])
    prop_indent = prop_indent_of(obj)
    body = json.dumps(name) + ': ' + value_text
    if obj['props']:
        sep = nl + prop_indent if is_multiline(obj) else ' '
        at = ws_start_before(text, obj['close'])
        edit(at, at, ',' + sep + body)
    elif is_multiline(obj):
        edit(obj['start'] + 1, obj['close'], nl + prop_indent + body + nl + obj_indent)
    else:
        edit(obj['start'] + 1, obj['close'], body)


if mode == 'remove':
    if hooks:
        drop_events = set()
        inner_edits = []
        for e, event in enumerate(hooks['props']):
            arr = scan_array(text, event['val_start'])
            drop_groups = set()
            cmd_edits = []
            for g, item in enumerate(arr['items']):
                info = group_info(item['start'])
                drop = set()
                for c, cmd in enumerate(info['cmds']):
                    command = cmd['command']
                    if is_marked(command):
                        drop.add(c)
                        counters['removed'] += 1
                    elif is_legacy_pack(command, gates_dir):
                        drop.add(c)
                        counters['removed'] += 1
                        counters['legacy'] += 1
                if not drop:
                    continue
                if info['cmds'] and len(drop) == len(info['cmds']):
                    drop_groups.add(g)
                else:
                    cmd_edits.extend(removal_ranges(info['arr']['items'], drop))
            if arr['items'] and len(drop_groups) == len(arr['items']):
                drop_events.add(e)
                continue
            inner_edits.extend(cmd_edits)
            inner_edits.extend(removal_ranges(arr['items'], drop_groups))
        if drop_events and len(drop_events) == len(hooks['props']):
            r = remove_prop_range(root, root['props'].index(hooks_prop))
            edit(r['start'], r['end'], '')
        else:
            for r in inner_edits:
                edit(r['start'], r['end'], '')
            for r in prop_removal_ranges(hooks['props'], drop_events):
                edit(r['start'], r['end'], '')
else:
    new_events = []
    for spec in incoming:
        event_prop = find_prop(hooks['props'], spec['event']) if hooks else None
        if not event_prop:
            new_events.append({'name': spec['event'], 'groups': spec['groups']})
            counters['added'] += len(spec['groups'])
            continue
        arr = scan_array(text, event_prop['val_start'])
        placed = 0
        for item in arr['items']:
            info = group_info(item['start'])
            own = []
            for c, cmd in enumerate(info['cmds']):
                command = cmd['command']
                if is_marked(command):
                    own.append({'index': c, 'legacy': False})
                elif is_legacy_pack(command, gates_dir):
                    own.append({'index': c, 'legacy': True})
            if not own:
                continue
            group = spec['groups'][placed] if placed < len(spec['groups']) else None
            if group is None:
                drop = set()
                for o in own:
                    drop.add(o['index'])
                    counters['removed'] += 1
                    if o['legacy']:
                        counters['legacy'] += 1
                for r in removal_ranges(info['arr']['items'], drop):
                    edit(r['start'], r['end'], '')
                continue
            indent = item_indent(info['arr'], indent_of(text, info['start']) + unit)
            sep = separator_for(info['arr'], indent)
            texts = [dump_json(c, unit, indent, nl) for c in group['hooks']]
            first = own[0]['index']
            edit(info['cmds'][first]['start'], info['cmds'][first]['end'], (',' + sep).join(texts))
            counters['replaced'] += 1
            if own[0]['legacy']:
                counters['legacy'] += 1
            drop = set()
            for k in range(1, len(own)):
                drop.add(own[k]['index'])
                counters['removed'] += 1
                if own[k]['legacy']:
                    counters['legacy'] += 1
            if drop:
                for r in removal_ranges(info['arr']['items'], drop):
                    edit(r['start'], r['end'], '')
            placed += 1
        if placed < len(spec['groups']):
            indent = item_indent(arr, indent_of(text, event_prop['val_start']) + unit)
            sep = separator_for(arr, indent)
            texts = [dump_json(spec['groups'][k], unit, indent, nl)
                     for k in range(placed, len(spec['groups']))]
            at = ws_start_before(text, arr['close'])
            edit(at, at, (',' if arr['items'] else '') + sep + (',' + sep).join(texts))
            counters['added'] += len(spec['groups']) - placed

    extra = [k for k in (gate_raw or {}) if k != 'hooks']
    if fresh:
        built = {}
        if new_events:
            hooks_value = {}
            for p in new_events:
                hooks_value[p['name']] = p['groups']
            built['hooks'] = hooks_value
        for key in extra:
            built[key] = gate_raw[key]
        if built:
            document[0] = dump_json(built, unit, root_indent, nl) + nl
    else:
        if new_events:
            if not hooks:
                built = {}
                for p in new_events:
                    built[p['name']] = p['groups']
                append_prop_to(root, 'hooks', dump_json(built, unit, prop_indent_of(root), nl))
            else:
                prop_indent = prop_indent_of(hooks)
                for p in new_events:
                    append_prop_to(hooks, p['name'], dump_json(p['groups'], unit, prop_indent, nl))
        for key in extra:
            if find_prop(root['props'], key):
                continue
            append_prop_to(root, key, dump_json(gate_raw[key], unit, prop_indent_of(root), nl))

# ---- write it out
after = document[0] if document[0] is not None else apply_edits(text, edits)
touched = counters['removed'] > 0 if mode == 'remove' else (
    counters['added'] + counters['replaced'] + counters['removed']) > 0
changed = touched and after != before
if changed:
    try:
        with open(settings_path, 'w', encoding='utf-8', newline='') as handle:
            handle.write(after)
    except Exception as exc:
        fail('cannot write the settings file: %s' % exc)
out('CHANGED=%d' % (1 if changed else 0))
out('ADDED=%d' % counters['added'])
out('REPLACED=%d' % counters['replaced'])
out('REMOVED=%d' % counters['removed'])
out('LEGACY_REMOVED=%d' % counters['legacy'])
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
  if command -v python3 >/dev/null 2>&1; then
    runner="python3"; script="$WORKDIR/merge-settings.py"
  elif command -v python >/dev/null 2>&1; then
    runner="python"; script="$WORKDIR/merge-settings.py"
  else
    : > "$out"
    printf 'no python on PATH to merge settings.json safely\n' > "$WORKDIR/gates.err"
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
    GATES_REASON="no JSON interpreter (python) is on PATH, so the gate hooks could not be merged into $settings_file"
    warn "Could not register the gates: no JSON interpreter (python) is on PATH."
    warn "The gates are NOT installed and $settings_file was not changed."
    print_gates_err
    FAILED_CHECKS="${FAILED_CHECKS}gates: could not merge the gate hooks into $settings_file (no python on PATH)
"
    return 1
  fi
  g_changed=$(sed -n 's/^CHANGED=//p' "$merge_out" | head -1)
  g_added=$(sed -n 's/^ADDED=//p' "$merge_out" | head -1)
  g_repl=$(sed -n 's/^REPLACED=//p' "$merge_out" | head -1)
  g_removed=$(sed -n 's/^REMOVED=//p' "$merge_out" | head -1)
  g_error=$(sed -n 's/^ERROR=//p' "$merge_out" | head -1)
  g_legacy=$(sed -n 's/^LEGACY_REMOVED=//p' "$merge_out" | head -1)
  case "$g_legacy" in
    ''|*[!0-9]*) g_legacy=0 ;;
  esac
  legacy_note=""
  if [ "$g_legacy" -gt 0 ]; then
    legacy_note=", $g_legacy legacy entries migrated"
  fi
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
    act "gates       : registered in $settings_file (added $g_added, replaced $g_repl, removed $g_removed$legacy_note)"
    GATES_INSTALLED="yes"
    GATES_STATUS="installed (added $g_added, replaced $g_repl, removed $g_removed$legacy_note)"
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
    warn "Could not remove the gate entries: no JSON interpreter (python) is on PATH."
    warn "The pack's gate entries are still registered in $settings_file."
    print_gates_err
    return 1
  fi
  g_error=$(sed -n 's/^ERROR=//p' "$merge_out" | head -1)
  g_removed=$(sed -n 's/^REMOVED=//p' "$merge_out" | head -1)
  g_legacy=$(sed -n 's/^LEGACY_REMOVED=//p' "$merge_out" | head -1)
  case "$g_legacy" in
    ''|*[!0-9]*) g_legacy=0 ;;
  esac
  legacy_note=""
  if [ "$g_legacy" -gt 0 ]; then
    legacy_note=", $g_legacy of them legacy entries"
  fi
  if [ -n "$g_error" ]; then
    GATES_REMOVED="failed - $g_error"
    GATES_FAILED="1"
    warn "Could not remove the gate entries: $g_error"
    print_gates_err
    return 1
  fi
  GATES_REMOVED="yes ($g_removed pack entries removed from $settings_file$legacy_note)"
  act "gates       : removed $g_removed pack entries from $settings_file$legacy_note"
  return 0
}
