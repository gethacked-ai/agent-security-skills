# Render an installation receipt.
#
# Input (three files, in this order):
#   1. the flattened prior receipt (lib/json.awk output); empty when there
#      is no prior receipt
#   2. units.tsv   : unit_id <TAB> kind <TAB> name <TAB> path <TAB>
#                    state_before <TAB> sha256_before <TAB> region_sha256
#   3. files.tsv   : unit_id <TAB> rel <TAB> sha256_installed <TAB>
#                    sha256_before <TAB> size
#
# Output: the receipt document on stdout.
#
# An empty field means null. The history keeps the newest three entries, the
# newest last, and the newest entry is the authoritative one.

function jesc(s) {
  gsub(/\\/, "\\\\", s)
  gsub(/"/, "\\\"", s)
  gsub(/\t/, " ", s)
  gsub(/\r/, " ", s)
  gsub(/\n/, "\\n", s)
  return s
}
function jstr(s) { return "\"" jesc(s) "\"" }
function jopt(s) { return (s == "" ? "null" : jstr(s)) }
function idx(s, pre,   p, e, rest) {
  p = index(s, pre "[")
  if (p == 0) return -1
  p += length(pre) + 1
  rest = substr(s, p)
  e = index(rest, "]")
  if (e == 0) return -1
  return substr(rest, 1, e - 1) + 0
}
# One unit object: kind, name, path, state_before, sha256_before, the
# optional region hash, and the files the pack owns.
function unit_json(hi, uj,   s, z, fk) {
  s = "{\"kind\": " jstr(UK[hi, uj]) ", \"name\": " jstr(UN[hi, uj]) \
      ", \"path\": " jstr(UP[hi, uj]) ", \"state_before\": " jstr(US[hi, uj]) \
      ", \"sha256_before\": " jopt(UB[hi, uj])
  if (UR[hi, uj] != "") s = s ", \"region_sha256\": " jstr(UR[hi, uj])
  s = s ", \"files\": ["
  for (z = 1; z <= fn[hi, uj]; z++) {
    fk = fk_order[hi, uj, z]
    s = s (z > 1 ? ", " : "") "{\"rel\": " jstr(FR[hi, uj, fk]) \
      ", \"sha256_installed\": " jopt(FI[hi, uj, fk]) \
      ", \"sha256_before\": " jopt(FB[hi, uj, fk]) \
      ", \"size\": " (FZ[hi, uj, fk] == "" ? "0" : FZ[hi, uj, fk]) "}"
  }
  return s "]}"
}
function entry_head(hi) {
  if (hi == NEWHI) {
    return "{\"install_id\": " jstr(IID) ", \"timestamp\": " jstr(TS) \
      ", \"pack_version\": " jstr(PVER) ", \"status\": \"complete\", \"degraded\": " \
      (DEGRADED == "1" ? "true" : "false")
  }
  return "{\"install_id\": " jval("history[" hi "].install_id") \
    ", \"timestamp\": " jval("history[" hi "].timestamp") \
    ", \"pack_version\": " jval("history[" hi "].pack_version") \
    ", \"status\": " jval("history[" hi "].status")
}
function jval(p,   t) {
  t = F_TYPE[p]
  if (t == "") return "null"
  if (t == "z") return "null"
  if (t == "b") return (F_VALUE[p] == "true" ? "true" : "false")
  if (t == "n") return F_VALUE[p]
  return jstr(F_VALUE[p])
}
BEGIN { FS = "\t"; hmax = -1; NEWHI = 0 }

# --- the prior receipt -------------------------------------------------
FILENAME == ARGV[1] {
  p = $1
  if (p !~ /^history\[[0-9]+\]/) next
  F_TYPE[p] = $2; F_VALUE[p] = $3
  hi = idx(p, "history")
  if (p ~ /^history\[[0-9]+\]$/) { if (hi > hmax) hmax = hi; next }
  if (p !~ /^history\[[0-9]+\]\.units\[[0-9]+\]/) next
  uj = idx(p, ".units")
  if (uj < 0) next
  field = p
  sub(/^history\[[0-9]+\]\.units\[[0-9]+\]\./, "", field)
  if (field ~ /^files\[[0-9]+\]/) {
    fk = idx(field, "files")
    sub(/^files\[[0-9]+\]\./, "", field)
    if (field == "rel") { FR[hi, uj, fk] = $3; fk_order[hi, uj, ++fn[hi, uj]] = fk }
    else if (field == "sha256_installed") FI[hi, uj, fk] = ($2 == "z" ? "" : $3)
    else if (field == "sha256_before") FB[hi, uj, fk] = ($2 == "z" ? "" : $3)
    else if (field == "size") FZ[hi, uj, fk] = $3
    next
  }
  if (field == "kind") UK[hi, uj] = $3
  else if (field == "name") UN[hi, uj] = $3
  else if (field == "path") UP[hi, uj] = $3
  else if (field == "state_before") US[hi, uj] = $3
  else if (field == "sha256_before") UB[hi, uj] = ($2 == "z" ? "" : $3)
  else if (field == "region_sha256") UR[hi, uj] = ($2 == "z" ? "" : $3)
  if (!((hi SUBSEP uj) in useen)) {
    useen[hi SUBSEP uj] = 1
    uorder[hi, ++un[hi]] = uj
  }
  next
}

# --- the units of this install -----------------------------------------
FILENAME == ARGV[2] {
  NEWHI = hmax + 1
  nu++
  uj = nu
  UK[NEWHI, uj] = $2; UN[NEWHI, uj] = $3; UP[NEWHI, uj] = $4
  US[NEWHI, uj] = $5; UB[NEWHI, uj] = $6; UR[NEWHI, uj] = $7
  uorder[NEWHI, ++un[NEWHI]] = uj
  next
}

# --- the files of this install -----------------------------------------
FILENAME == ARGV[3] {
  NEWHI = hmax + 1
  uj = $1 + 0
  k = ++fn[NEWHI, uj]
  fk_order[NEWHI, uj, k] = k
  FR[NEWHI, uj, k] = $2; FI[NEWHI, uj, k] = $3
  FB[NEWHI, uj, k] = $4; FZ[NEWHI, uj, k] = $5
  next
}

END {
  printf "{\n"
  printf "  \"schema\": %s,\n", jstr(SCHEMA)
  printf "  \"pack\": %s,\n", jstr(PACK)
  printf "  \"pack_version\": %s,\n", jstr(PVER)
  printf "  \"target\": %s,\n", jstr(TARGET)
  printf "  \"scope\": %s,\n", jstr(SCOPE)
  printf "  \"state_root\": %s,\n", jstr(SROOT)
  printf "  \"skills_dir\": %s,\n", jstr(SDIR)
  printf "  \"instruction_file\": %s,\n", jstr(IFILE)
  printf "  \"receipt_file\": %s,\n", jstr(RFILE)
  printf "  \"created\": %s,\n", jstr(CREATED)
  printf "  \"updated\": %s,\n", jstr(UPDATED)
  printf "  \"schema_notes\": {\n"
  printf "    \"sha256_installed\": \"the hash of the bytes the pack wrote; null when the pack wrote nothing at that path and the user bytes were preserved\",\n"
  printf "    \"sha256_before\": \"the hash of the bytes that occupied the path before this install; null when the path did not exist\",\n"
  printf "    \"region_sha256\": \"the hash of the routing block region the pack wrote into the instruction file\",\n"
  printf "    \"history\": \"one entry per install or upgrade, newest last, the last three are kept; the newest entry is authoritative\"\n"
  printf "  },\n"
  printf "  \"history\": [\n"
  nprint = 0
  keepfrom = hmax - 1
  if (keepfrom < 0) keepfrom = 0
  for (hi = keepfrom; hi <= hmax; hi++) prior_list[++nprint] = hi
  for (pi = 1; pi <= nprint; pi++) {
    hi = prior_list[pi]
    printf "    %s,\n", entry_head(hi)
    printf "      \"units\": [\n"
    for (i = 1; i <= un[hi]; i++) {
      uj = uorder[hi, i]
      printf "        %s%s\n", unit_json(hi, uj), (i < un[hi] ? "," : "")
    }
    printf "      ]\n"
    printf "    },\n"
  }
  printf "    %s,\n", entry_head(NEWHI)
  printf "      \"units\": [\n"
  for (i = 1; i <= un[NEWHI]; i++) {
    uj = uorder[NEWHI, i]
    printf "        %s%s\n", unit_json(NEWHI, uj), (i < un[NEWHI] ? "," : "")
  }
  printf "      ]\n"
  printf "    }\n"
  printf "  ]\n"
  printf "}\n"
}
