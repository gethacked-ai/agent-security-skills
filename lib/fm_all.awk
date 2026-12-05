# Frontmatter of many SKILL.md files in one pass.
# Usage: awk -f fm_all.awk map.tsv file1.md file2.md ...
# map.tsv lines are "<index>\t<path>". Output: "<index>\t<field>\t<value>".
function trim(s) { gsub(/^[ \t]+/, "", s); gsub(/[ \t]+$/, "", s); return s }
function unq(s,   q) {
  if (length(s) >= 2) {
    q = substr(s, 1, 1)
    if ((q == "\"" || q == "'") && substr(s, length(s), 1) == q) return substr(s, 2, length(s) - 2)
  }
  return s
}
BEGIN { FS = "\t" }
function parsefm(f, n,   i, line, key, val, t, v, end) {
  FM_NAME = ""; FM_VER = ""; FM_DESC = ""
  if (n < 1 || L[f, 1] != "---") return
  end = 0
  for (i = 2; i <= n; i++) if (L[f, i] == "---") { end = i; break }
  if (end == 0) return
  indesc = 0; inmeta = 0
  for (i = 2; i < end; i++) {
    line = L[f, i]
    if (indesc) {
      if (line ~ /^[ \t]/ && line !~ /^[ \t]*$/) { t = trim(line); FM_DESC = (FM_DESC == "" ? t : FM_DESC " " t); continue }
      if (line ~ /^[ \t]*$/) continue
      indesc = 0
    }
    if (line ~ /^[A-Za-z_][A-Za-z0-9_.-]*:/) {
      key = line; sub(/:.*$/, "", key)
      val = line; sub(/^[^:]*:[ \t]*/, "", val); val = trim(val)
      inmeta = 0
      if (key == "name") FM_NAME = unq(val)
      else if (key == "description") {
        if (val ~ /^[>|]/) { indesc = 1; FM_DESC = "" } else FM_DESC = unq(val)
      }
      else if (key == "metadata") inmeta = 1
      continue
    }
    if (inmeta && line ~ /^[ \t]+version[ \t]*:/) {
      v = line; sub(/^[ \t]+version[ \t]*:[ \t]*/, "", v); FM_VER = unq(trim(v)); inmeta = 0
    }
  }
}
FILENAME == ARGV[1] { IDX[++nmap] = $1; MAPF[$1] = $2; next }
{ L[FILENAME, FNR] = $0; LAST[FILENAME] = FNR }
END {
  for (k = 1; k <= nmap; k++) {
    idx = IDX[k]; f = MAPF[idx]
    parsefm(f, LAST[f])
    gsub(/\t/, " ", FM_DESC); gsub(/\n/, " ", FM_DESC)
    printf "%s\tname\t%s\n", idx, FM_NAME
    printf "%s\tversion\t%s\n", idx, FM_VER
    printf "%s\tdescription\t%s\n", idx, FM_DESC
  }
}
