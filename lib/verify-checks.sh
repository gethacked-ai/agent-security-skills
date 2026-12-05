# =========================================================== CHECK 1 ========
# PACK INTEGRITY

check_integrity() {
  local cid=1 cname="PACK INTEGRITY"
  if [ "$SKILL_COUNT" -eq 0 ]; then
    res_add "$cid" SKIP "$cname" "manifest lists no skills"
    return 0
  fi
  local fails=0 i name ver dir fmname fmver fmdesc
  i=0
  while [ "$i" -lt "$SKILL_COUNT" ]; do
    eval "name=\${SKILL_${i}_NAME}"
    eval "ver=\${SKILL_${i}_VERSION}"
    eval "dir=\${SKILL_${i}_DIR:-}"
    [ -n "$dir" ] || dir="skills/$name"
    if [ "$(basename -- "$dir")" != "$name" ]; then
      row_add "$cid" FAIL "$name: manifest dir '$dir' does not end in the skill name"
      fails=$((fails + 1))
    fi
    if [ ! -f "$ROOT/$dir/SKILL.md" ]; then
      row_add "$cid" FAIL "$name: missing $dir/SKILL.md"
      fails=$((fails + 1))
      i=$((i + 1))
      continue
    fi
    fmname="${FM_NAME[$i]:-}"; fmver="${FM_VER[$i]:-}"; fmdesc="${FM_DESC[$i]:-}"
    if [ -z "$fmname" ] && [ -z "$fmver" ] && [ -z "$fmdesc" ]; then
      row_add "$cid" FAIL "$name: $dir/SKILL.md has no readable frontmatter"
      fails=$((fails + 1))
      i=$((i + 1))
      continue
    fi
    if [ "$fmname" != "$name" ]; then
      row_add "$cid" FAIL "$name: frontmatter name '$fmname' != directory name '$name'"
      fails=$((fails + 1))
    fi
    if [ -z "$fmdesc" ]; then
      row_add "$cid" FAIL "$name: frontmatter description is empty"
      fails=$((fails + 1))
    else
      eval "mandesc=\${SKILL_${i}_DESC:-}"
      if [ "$fmdesc" != "$mandesc" ]; then
        row_add "$cid" FAIL "$name: frontmatter description differs from manifest description"
        fails=$((fails + 1))
      fi
    fi
    if [ -z "$fmver" ]; then
      row_add "$cid" SKIP "$name: no metadata.version declared"
    elif [ "$fmver" != "$ver" ]; then
      row_add "$cid" FAIL "$name: metadata.version '$fmver' != manifest version '$ver'"
      fails=$((fails + 1))
    fi
    i=$((i + 1))
  done
  if [ "$fails" -gt 0 ]; then
    res_add "$cid" FAIL "$cname" "$SKILL_COUNT skills checked, $fails mismatch(es)"
  else
    res_add "$cid" PASS "$cname" "$SKILL_COUNT skills checked, all consistent"
  fi
}

# =========================================================== CHECK 2 ========
# LINK RESOLUTION

resolve_link() {
  local src="$1" t="$2" dir target
  t="${t#"${t%%[![:space:]]*}"}"     # trim left
  t="${t%"${t##*[![:space:]]}"}"     # trim right
  [ -n "$t" ] || return 0
  case "$t" in
    \#*|//*) return 0 ;;                  # anchor or protocol-relative URL
    [A-Za-z][A-Za-z0-9+.-]*:*) return 0 ;; # http:, https:, mailto:, tel:, data:
  esac
  t="${t%%#*}"
  t="${t%%\?*}"
  [ -n "$t" ] || return 0
  t="${t//%20/ }"
  dir="${src%/*}"
  case "$t" in
    /*) target="$ROOT/${t#/}" ;;
    *)  target="$dir/$t" ;;
  esac
  [ -e "$target" ]
}

check_links() {
  local cid=2 cname="LINK RESOLUTION"
  if [ ! -d "$ROOT/skills" ]; then
    res_add "$cid" SKIP "$cname" "no skills/ directory under the pack root"
    return 0
  fi
  local nfiles=$N_MD nlinks=0 nrel=0 broken=0 src t
  while IFS=$'\t' read -r src t; do
    [ -n "$t" ] || continue
    nlinks=$((nlinks + 1))
    case "$t" in
      \#*|//*) continue ;;
      [A-Za-z][A-Za-z0-9+.-]*:*) continue ;;
    esac
    nrel=$((nrel + 1))
    if ! resolve_link "$src" "$t"; then
      row_add "$cid" FAIL "$(printf '%s' "${src#$ROOT/}"): link does not resolve -> $t"
      broken=$((broken + 1))
    fi
  done <<< "$LINKS_RAW"
  if [ "$broken" -gt 0 ]; then
    res_add "$cid" FAIL "$cname" "$nfiles markdown files, $nrel relative links, $broken unresolved"
  else
    res_add "$cid" PASS "$cname" "$nfiles markdown files, $nrel relative links, all resolve"
  fi
}

# =========================================================== CHECK 3 ========
# ROUTING BLOCK

check_routing_block() {
  local cid=3 cname="ROUTING BLOCK"
  if [ "$ROUTING_TARGET_COUNT" -eq 0 ]; then
    res_add "$cid" SKIP "$cname" "manifest.routing lists no routing files"
    return 0
  fi
  local nf=0 i label rfile nbeg nend nver lb le
  i=0
  while [ "$i" -lt "$ROUTING_TARGET_COUNT" ]; do
    eval "label=\${ROUTING_TARGET_${i}}"
    eval "rfile=\${ROUTING_FILE_${i}}"
    nbeg="${MARK_CB[$i]:-0}"; nend="${MARK_CE[$i]:-0}"; nver="${MARK_CV[$i]:-0}"
    lb="${MARK_LB[$i]:-0}"; le="${MARK_LE[$i]:-0}"
    if [ ! -f "$ROOT/$rfile" ]; then
      row_add "$cid" FAIL "$label: routing file missing ($rfile)"
      nf=$((nf + 1))
      i=$((i + 1))
      continue
    fi
    if [ "$nbeg" -ne 1 ] || [ "$nend" -ne 1 ]; then
      row_add "$cid" FAIL "$label: block markers appear begin=$nbeg end=$nend (expected exactly 1 each)"
      nf=$((nf + 1))
    elif [ "$le" -lt "$lb" ]; then
      row_add "$cid" FAIL "$label: end marker precedes the begin marker"
      nf=$((nf + 1))
    fi
    if [ "$nver" -lt 1 ]; then
      row_add "$cid" FAIL "$label: missing '<!-- pack-version: $PACK_VERSION -->'"
      nf=$((nf + 1))
    fi
    i=$((i + 1))
  done
  if [ "$nf" -gt 0 ]; then
    res_add "$cid" FAIL "$cname" "$nf routing file problem(s)"
  else
    res_add "$cid" PASS "$cname" "all routing files carry one well-formed block"
  fi
}

# =========================================================== CHECK 4 ========
# INSTALLED SKILLS

check_installed_skills() {
  local cid=4 cname="INSTALLED SKILLS"
  if [ ! -f "$INSTRUCTION_FILE" ]; then
    res_add "$cid" SKIP "$cname" "no instruction file at $INSTRUCTION_FILE - nothing installed for $TARGET"
    return 0
  fi
  # The directories that count as installed: the one the verifier was
  # pointed at (--skills-dir), the manifest's project directory and the
  # manifest's personal directory. Two of them may name the same place, so
  # they are compared by their key and listed once.
  local -a cands=()
  local d k j dup where=""
  for d in "$SKILLS_DIR" "$PROJECT_SKILL_DIR" "$PERSONAL_SKILL_DIR"; do
    [ -n "$d" ] || continue
    k="$(pack_path_key "$d")"
    dup=0
    for j in ${cands[@]+"${cands[@]}"}; do
      if [ "$(pack_path_key "$j")" = "$k" ]; then dup=1; break; fi
    done
    if [ "$dup" -eq 0 ]; then
      cands+=("$d")
      where="${where:+$where, }$d"
    fi
  done
  local missing=0 i name found
  i=0
  while [ "$i" -lt "$SKILL_COUNT" ]; do
    eval "name=\${SKILL_${i}_NAME}"
    found=""
    for d in ${cands[@]+"${cands[@]}"}; do
      if [ -f "$d/$name/SKILL.md" ]; then found="$d"; break; fi
    done
    if [ -z "$found" ]; then
      row_add "$cid" FAIL "$name: no SKILL.md in $where"
      missing=$((missing + 1))
    fi
    i=$((i + 1))
  done
  if [ "$missing" -gt 0 ]; then
    res_add "$cid" FAIL "$cname" "$((SKILL_COUNT - missing))/$SKILL_COUNT skills installed next to $INSTRUCTION_FILE"
  else
    res_add "$cid" PASS "$cname" "$SKILL_COUNT/$SKILL_COUNT skills installed next to $INSTRUCTION_FILE"
  fi
}

# =========================================================== CHECK 5 ========
# ROUTING MERGED

check_routing_merged() {
  local cid=5 cname="ROUTING MERGED"
  if [ ! -f "$INSTRUCTION_FILE" ]; then
    res_add "$cid" SKIP "$cname" "no instruction file at $INSTRUCTION_FILE - nothing merged"
    return 0
  fi
  local idx=$((ROUTING_TARGET_COUNT)) nbeg nend
  nbeg="${MARK_CB[$idx]:-0}"; nend="${MARK_CE[$idx]:-0}"
  if [ "$nbeg" -eq 0 ] && [ "$nend" -eq 0 ]; then
    row_add "$cid" FAIL "$INSTRUCTION_FILE: routing block never merged (0 occurrences)"
    res_add "$cid" FAIL "$cname" "routing block absent from the instruction file"
    return 0
  fi
  if [ "$nbeg" -ne "$nend" ]; then
    row_add "$cid" FAIL "$INSTRUCTION_FILE: unbalanced block markers begin=$nbeg end=$nend"
    res_add "$cid" FAIL "$cname" "unbalanced routing block in the instruction file"
    return 0
  fi
  if [ "$nbeg" -gt 1 ]; then
    row_add "$cid" FAIL "$INSTRUCTION_FILE: routing block appears $nbeg times - the installer is not idempotent"
    res_add "$cid" FAIL "$cname" "routing block duplicated $nbeg times"
    return 0
  fi
  res_add "$cid" PASS "$cname" "routing block appears exactly once in $INSTRUCTION_FILE"
}

# =========================================================== CHECK 6 ========
# DISCOVERY SMOKE TEST

check_discovery() {
  local cid=6 cname="DISCOVERY SMOKE TEST"
  if [ ! -d "$SKILLS_DIR" ]; then
    if [ ! -f "$INSTRUCTION_FILE" ]; then
      # Nothing is installed for this target: the directory is missing
      # because the pack was never installed here, not because an install
      # is broken. That is the same "nothing installed for this target"
      # case the other checks report as SKIP.
      res_add "$cid" SKIP "$cname" "no skills directory at $SKILLS_DIR - nothing installed for $TARGET"
      return 0
    fi
    row_add "$cid" FAIL "no skills directory at $SKILLS_DIR"
    res_add "$cid" FAIL "$cname" "no skills directory at $SKILLS_DIR"
    return 0
  fi
  local listing="" d base missing=0 i name found
  listing="
"
  for d in "$SKILLS_DIR"/*/; do
    [ -d "$d" ] || continue
    base="${d%/}"; base="${base##*/}"
    listing="$listing$base
"
  done
  i=0
  while [ "$i" -lt "$SKILL_COUNT" ]; do
    eval "name=\${SKILL_${i}_NAME}"
    if [ ! -d "$SKILLS_DIR/$name" ]; then
      row_add "$cid" FAIL "missing skill directory $SKILLS_DIR/$name"
      missing=$((missing + 1))
    elif [ ! -f "$SKILLS_DIR/$name/SKILL.md" ]; then
      row_add "$cid" FAIL "missing $SKILLS_DIR/$name/SKILL.md"
      missing=$((missing + 1))
    else
      found=0
      case "$listing" in
        *"
$name
"*) found=1 ;;
      esac
      if [ "$found" -eq 0 ]; then
        row_add "$cid" FAIL "directory name does not match the skill name exactly: $name"
        missing=$((missing + 1))
      fi
    fi
    i=$((i + 1))
  done
  if [ "$missing" -gt 0 ]; then
    res_add "$cid" FAIL "$cname" "$((SKILL_COUNT - missing))/$SKILL_COUNT skills discoverable in $SKILLS_DIR"
  else
    res_add "$cid" PASS "$cname" "$SKILL_COUNT/$SKILL_COUNT skills discoverable in $SKILLS_DIR"
  fi
}

# =========================================================== CHECK 7 ========
# GATES (optional - never fails)

check_gates() {
  local cid=7 cname="GATES"
  local hooks_file=""
  if [ -n "${GATES_HOOKS:-}" ]; then hooks_file="$ROOT/$GATES_HOOKS"; fi
  if [ -z "$SETTINGS_FILE" ]; then
    res_add "$cid" SKIP "$cname" "no settings file concept for $TARGET - gates are optional and off by default"
    return 0
  fi
  if [ ! -f "$SETTINGS_FILE" ]; then
    res_add "$cid" SKIP "$cname" "no settings file at $SETTINGS_FILE - gates are optional and off by default"
    return 0
  fi
  if ! grep -qi 'agent-security' "$SETTINGS_FILE"; then
    res_add "$cid" SKIP "$cname" "no pack gates registered in $SETTINGS_FILE - gates are optional and off by default"
    return 0
  fi
  local present=0 e
  e=0
  while [ "$e" -lt "$GATES_EVENT_COUNT" ]; do
    eval "ev=\${GATES_EVENT_${e}}"
    if grep -q -- "$ev" "$SETTINGS_FILE"; then
      row_add "$cid" PASS "gate event registered: $ev"
      present=$((present + 1))
    else
      row_add "$cid" SKIP "gate event not registered: $ev"
    fi
    e=$((e + 1))
  done
  if [ -n "$hooks_file" ] && [ ! -f "$hooks_file" ]; then
    row_add "$cid" SKIP "pack gate definition missing: ${GATES_HOOKS}"
  fi
  res_add "$cid" PASS "$cname" "$present gate event(s) registered in $SETTINGS_FILE"
}
