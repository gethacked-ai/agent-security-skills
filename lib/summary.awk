# Turn the flattened manifest into shell assignments the script can eval.
function q(s) { gsub(/'/, "'\\''", s); return "'" s "'" }
function idxof(p,   a, b) { a = index(p, "["); b = index(p, "]"); return substr(p, a + 1, b - a - 1) }
BEGIN { FS = "\t" }
{
  path = $1; val = $3
  if (path == "pack.name")    { printf "PACK_NAME=%s\n", q(val); next }
  if (path == "pack.version") { printf "PACK_VERSION=%s\n", q(val); next }
  if (path == "gates.claude_hooks") { printf "GATES_HOOKS=%s\n", q(val); next }
  if (path == "gates.optional")     { printf "GATES_OPTIONAL=%s\n", q(val); next }
  if (path ~ /^gates\.events\[[0-9]+\]$/) {
    nev++
    printf "GATES_EVENT_%d=%s\n", nev - 1, q(val)
    next
  }
  if (path ~ /^skills\[[0-9]+\]/) {
    i = idxof(path)
    if (!(i in seen)) { seen[i] = 1; nskill++ }
    f = path; sub(/\[[0-9]+\]/, "", f); sub(/^skills\./, "", f)
    if (f == "name")        printf "SKILL_%s_NAME=%s\n", i, q(val)
    else if (f == "version") printf "SKILL_%s_VERSION=%s\n", i, q(val)
    else if (f == "dir")     printf "SKILL_%s_DIR=%s\n", i, q(val)
    else if (f == "description") printf "SKILL_%s_DESC=%s\n", i, q(val)
    next
  }
  if (path ~ /^routing\.[^.]+\./) {
    rest = path; sub(/^routing\./, "", rest)
    t = rest; sub(/\..*$/, "", t)
    f = rest; sub(/^[^.]+\./, "", f)
    if (t == target) {
      if (f == "file")                    printf "RT_FILE=%s\n", q(val)
      else if (f == "instruction_file")   printf "RT_INSTR=%s\n", q(val)
      else if (f == "skill_dir")          printf "RT_SKILLDIR=%s\n", q(val)
      else if (f == "personal_skill_dir") printf "RT_PERSONAL_SKILLDIR=%s\n", q(val)
      else if (f == "personal_instruction_file") printf "RT_PERSONAL_INSTR=%s\n", q(val)
      next
    }
    if (f == "file") {
      printf "ROUTING_TARGET_%d=%s\n", nrt, q(t)
      printf "ROUTING_FILE_%d=%s\n", nrt, q(val)
      nrt++
    }
    next
  }
}
END {
  printf "SKILL_COUNT=%d\n", nskill
  printf "ROUTING_TARGET_COUNT=%d\n", nrt
  printf "GATES_EVENT_COUNT=%d\n", nev
}
