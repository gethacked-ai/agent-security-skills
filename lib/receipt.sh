# Installation receipt, conflict classification and transaction support.
#
# Sourced by install.sh; never executed on its own.
#
# ------------------------------------------------------------------ format
#
# A receipt proves which bytes on disk the pack owns. It lives at
#
#   <state-root>/receipts/<pack-name>-<target>-<scope>.json
#
# where the state root is the parent of the resolved skills directory with
# ".agent-security-skills" appended:
#
#   personal, claude : ~/.claude/.agent-security-skills/
#   project,  claude : <project>/.claude/.agent-security-skills/
#
# The document carries the schema id "agent-security-skills/install-receipt@1"
# and a "history" array with one entry per install or upgrade, newest last,
# capped at the last three entries. The newest entry is authoritative; the
# older ones keep the hashes of files a later version dropped, so an
# uninstaller can still recognise bytes the pack wrote.
#
# A history entry is
#   install_id   unique id of this transaction
#   timestamp    UTC ISO-8601
#   pack_version the version that was installed
#   status       "complete"
#   units        the things the pack owns
#
# A unit is one thing the pack owns:
#   kind          "skill" | "instruction" | "settings"
#   name          the skill name, or the file's basename
#   path          absolute path of the unit
#   state_before  "absent" | "foreign" | "pack" | "modified"
#   sha256_before hash of the pre-existing content, or null
#   files         [ { rel, sha256_installed, sha256_before, size } ]
#   region_sha256 (instruction unit only) hash of the routing block region
#
# Two hashes per file, and the difference matters:
#   sha256_installed  what the pack wrote - detects a later user edit
#   sha256_before     what was there before - detects foreign content and
#                     makes a restore possible
# A null sha256_installed means the pack wrote nothing at that path: the
# user's bytes were preserved and the pack's bytes sit beside them in
# "<rel>.pack-new". An uninstaller must leave such a file alone.
#
# The unit level sha256_before is the digest of the whole pre-existing unit:
# for a file the file's own hash, for a directory the hash of its sorted
# "rel<TAB>size<TAB>sha256" listing.

RECEIPT_SCHEMA='agent-security-skills/install-receipt@1'
SNAPSHOT_SCHEMA='agent-security-skills/install-snapshot@1'
RECEIPT_SNAPSHOT_MAX_AGE_DAYS=7
# The unit separator keeps empty fields apart when the shell reads a record.
RECEIPT_SEP=$'\037'

RECEIPT_SHA=""
RECEIPT_WORK=""

# The digest table of the destination units, loaded once by the caller:
# "name<TAB>sha256 of the unit manifest" per line.
RECEIPT_DIGESTS=""

# ------------------------------------------------------------------ hashing

receipt_sha_detect() {
  [ -n "$RECEIPT_SHA" ] && return 0
  if command -v sha256sum >/dev/null 2>&1; then RECEIPT_SHA=sha256sum
  elif command -v shasum >/dev/null 2>&1; then RECEIPT_SHA=shasum
  elif command -v openssl >/dev/null 2>&1; then RECEIPT_SHA=openssl
  else die "no SHA-256 implementation found (sha256sum, shasum or openssl is required)"; fi
}

# sha256_file <path> - the hex digest of one file.
sha256_file() {
  local p="$1" out=""
  [ -f "$p" ] || return 1
  case "$RECEIPT_SHA" in
    sha256sum) out=$(sha256sum -- "$p" 2>/dev/null) || return 1 ;;
    shasum)    out=$(shasum -a 256 -- "$p" 2>/dev/null) || return 1 ;;
    openssl)   out=$(openssl dgst -sha256 "$p" 2>/dev/null) || return 1 ;;
    *) return 1 ;;
  esac
  out=${out#\\}
  case "$RECEIPT_SHA" in
    openssl) printf '%s\n' "${out##*= }" ;;
    *) printf '%s\n' "${out%% *}" ;;
  esac
}

# ----------------------------------------------------------- batch hashing
#
# A shell on Windows spends about a tenth of a second on every process it
# starts, so hashing one tree at a time - the eleven skills twice over -
# costs minutes. The three helpers below read every tree in ONE pass:
# find, one sha256sum, one wc and one join. The trees are separated
# afterwards by the prefix they were found under, so the per-tree
# manifests and hash lists cost nothing more.

# receipt_scan_trees <out-table> <pairs-file>
#   The pairs file names the trees, one per line:
#     "<absolute prefix>" TAB "<group>" TAB "<key>" TAB "<manifest>" TAB "<hash list>"
#   The scan table is "<absolute path>" TAB "<size>" TAB "<sha256>", sorted by
#   path. One find, one hasher and one sizer serve every tree.
receipt_scan_trees() {
  local out="$1" pairs="$2"
  local prefix list hashes sizes p
  local -a dirs=()
  while IFS=$'\t' read -r prefix _g _k _m _h; do
    [ -n "$prefix" ] || continue
    [ -d "$prefix" ] && dirs+=("$prefix")
  done < "$pairs"
  : > "$out"
  [ "${#dirs[@]}" -eq 0 ] && return 0
  list="$out.list"; hashes="$out.hash"; sizes="$out.size"
  find "${dirs[@]}" -type f -print 2>/dev/null | LC_ALL=C sort > "$list" || true
  if [ ! -s "$list" ]; then rm -f -- "$list"; return 0; fi
  case "$RECEIPT_SHA" in
    sha256sum)
      tr '\n' '\0' < "$list" | xargs -0 sha256sum -- 2>/dev/null \
        | awk '{ h = $1; $1 = ""; sub(/^[ \t*]+/, ""); printf "%s\t%s\n", $0, h }' > "$hashes" || true ;;
    shasum)
      tr '\n' '\0' < "$list" | xargs -0 shasum -a 256 -- 2>/dev/null \
        | awk '{ h = $1; $1 = ""; sub(/^[ \t*]+/, ""); printf "%s\t%s\n", $0, h }' > "$hashes" || true ;;
    *) : > "$hashes" ;;
  esac
  if [ ! -s "$hashes" ]; then
    # No batched hasher: one process per file. Slow, but it works everywhere.
    : > "$hashes"
    while IFS= read -r p; do
      [ -n "$p" ] || continue
      printf '%s\t%s\n' "$p" "$(sha256_file "$p")" >> "$hashes"
    done < "$list"
  fi
  tr '\n' '\0' < "$list" | xargs -0 wc -c 2>/dev/null \
    | awk 'NF >= 2 && $2 != "total" { sz = $1; $1 = ""; sub(/^[ \t]+/, ""); printf "%s\t%s\n", $0, sz }' > "$sizes" || true
  awk -F'\t' '
    FILENAME == ARGV[1] { h[$1] = $2; next }
    FILENAME == ARGV[2] { s[$1] = $2; next }
    END { for (p in h) printf "%s\t%s\t%s\n", p, (p in s ? s[p] : 0), h[p] }
  ' "$hashes" "$sizes" | LC_ALL=C sort > "$out"
  rm -f -- "$list" "$hashes" "$sizes"
  return 0
}

# receipt_split_trees <scan-table> <pairs-file> <combined-out>
#   Writes, for every tree of the pairs file, the manifest
#   ("rel" TAB "size" TAB "sha256") and the comparable hash list
#   ("rel" TAB "sha256"), plus one combined table
#   ("group" TAB "key" TAB "rel" TAB "size" TAB "sha256").
receipt_split_trees() {
  local table="$1" pairs="$2" combined="$3"
  local prefix _g _k mf hf
  : > "$combined"
  # The per-tree files are emptied first: a tree without a file must still
  # leave an empty manifest behind.
  while IFS=$'\t' read -r prefix _g _k mf hf; do
    [ -n "$mf" ] || continue
    : > "$mf"
    [ -n "$hf" ] && : > "$hf"
  done < "$pairs"
  awk -F'\t' -v pairs="$pairs" -v COMBINED="$combined" '
    BEGIN { np = 0
      while ((getline line < pairs) > 0) {
        if (line == "") continue
        split(line, a, "\t")
        pre[++np] = a[1]; grp[np] = a[2]; key[np] = a[3]; mf[np] = a[4]; hf[np] = a[5]
      }
    }
    {
      p = $1
      for (i = 1; i <= np; i++) {
        if (index(p, pre[i] "/") != 1) continue
        rel = substr(p, length(pre[i]) + 2)
        printf "%s\t%s\t%s\n", rel, $2, $3 > mf[i]
        printf "%s\t%s\n", rel, $3 > hf[i]
        printf "%s\t%s\t%s\t%s\t%s\n", grp[i], key[i], rel, $2, $3 > COMBINED
        break
      }
    }
    END { for (i = 1; i <= np; i++) { close(mf[i]); close(hf[i]) } }
  ' "$table"
  LC_ALL=C sort -k1,1 -k2,2 -k3,3 -o "$combined" "$combined"
  return 0
}

# receipt_digest_files <out-table> <list-file>
#   The list file is "<key>" TAB "<path>" per line; the out table is
#   "<key>" TAB "<sha256 of that path>".
#
#   The hasher's own output is "<hash>  <path>"; it is normalised to
#   "<path>" TAB "<hash>" here, because the join below reads the two
#   columns apart. A file that keeps its hash and its path in one field
#   never matches, and the table comes out empty - which would leave every
#   unit without the digest of the bytes that were there before.
receipt_digest_files() {
  local out="$1" list="$2" paths p
  : > "$out"
  [ -s "$list" ] || return 0
  paths="$out.paths"
  awk -F'\t' '{ print $2 }' "$list" > "$paths"
  case "$RECEIPT_SHA" in
    sha256sum) tr '\n' '\0' < "$paths" | xargs -0 sha256sum -- 2>/dev/null \
      | awk '{ h = $1; $1 = ""; sub(/^[ \t*]+/, ""); p = $0; sub(/^\\/, "", p); printf "%s\t%s\n", p, h }' > "$out.h" || true ;;
    shasum)    tr '\n' '\0' < "$paths" | xargs -0 shasum -a 256 -- 2>/dev/null \
      | awk '{ h = $1; $1 = ""; sub(/^[ \t*]+/, ""); p = $0; sub(/^\\/, "", p); printf "%s\t%s\n", p, h }' > "$out.h" || true ;;
    *) : > "$out.h" ;;
  esac
  if [ ! -s "$out.h" ]; then
    : > "$out.h"
    while IFS= read -r p; do
      [ -n "$p" ] || continue
      printf '%s\t%s\n' "$p" "$(sha256_file "$p")" >> "$out.h"
    done < "$paths"
  fi
  awk -F'\t' '
    FILENAME == ARGV[1] { k[$2] = $1; next }
    FILENAME == ARGV[2] { if ($1 in k) printf "%s\t%s\n", k[$1], $2 }
  ' "$list" "$out.h" | LC_ALL=C sort > "$out"
  rm -f -- "$paths" "$out.h"
  return 0
}

# receipt_digest_lookup <key> <table> - the digest of one key. The table
# is a string, so the lookup costs no process at all.
receipt_digest_lookup() {
  local want="$1" table="$2" k d
  [ -n "$table" ] || return 0
  while IFS=$'\t' read -r k d; do
    if [ "$k" = "$want" ]; then printf '%s' "$d"; return 0; fi
  done <<< "$table"
}

# --------------------------------------------------------------- path model

# path_dirname <path> - the parent of a path. The shell's own expansion is
# used instead of dirname(1): a process costs about a tenth of a second on a
# Windows shell, and the installer resolves hundreds of paths.
path_dirname() {
  local p="$1"
  while [ "${p%/}" != "$p" ] && [ "${#p}" -gt 1 ]; do p="${p%/}"; done
  case "$p" in
    */*) p="${p%/*}"; [ -n "$p" ] || p="/"; printf '%s\n' "$p" ;;
    *)   printf '%s\n' "." ;;
  esac
}

# path_basename <path> - the last component of a path.
path_basename() {
  local p="$1"
  while [ "${p%/}" != "$p" ] && [ "${#p}" -gt 1 ]; do p="${p%/}"; done
  printf '%s\n' "${p##*/}"
}

# physical_path <path> - the real location, with symlinks resolved, in the
# one path dialect the pack compares.
physical_path() {
  local p="$1" out d
  case "$p" in
    */) p="${p%/}" ;;
  esac
  if [ -d "$p" ]; then
    out=$( cd -P -- "$p" 2>/dev/null && pwd -P ) || return 1
    # The shell reports "/c/dir" where the pack spells it "C:/dir". The
    # conversion is done here rather than through canonical_path, which
    # starts a process for the letter.
    case "$out" in
      /[A-Za-z]/*)
        d="${out:1:1}"
        if [ -d "${d}:/" ]; then out="${d^}:${out:2}"; fi
        ;;
    esac
    printf '%s\n' "$out"
  else
    local parent base
    parent=$(path_dirname "$p")
    base=$(path_basename "$p")
    printf '%s/%s\n' "$(physical_path "$parent")" "$base"
  fi
}

# receipt_state_root <skills-dir> - the directory that holds the receipts.
receipt_state_root() {
  printf '%s/.agent-security-skills\n' "$(path_dirname "$1")"
}

# receipt_file_path <state-root> <pack> <target> <scope>
receipt_file_path() {
  local pack
  pack=$(printf '%s' "$2" | tr -c 'A-Za-z0-9._-' '_')
  printf '%s/receipts/%s-%s-%s.json\n' "$1" "$pack" "$3" "$4"
}

# ------------------------------------------------------- prior receipt load

# receipt_load_prior <receipt-file> - fills PRIOR_UNITS and PRIOR_FILES.
# PRIOR_UNITS: path <US> kind <US> name <US> state <US> before <US> region
# PRIOR_FILES: path <TAB> rel <TAB> sha256_installed, sorted by path and rel
# For every unit path the newest history entry that mentions it wins.
receipt_load_prior() {
  local file="$1" flat="$RECEIPT_WORK/prior.flat"
  PRIOR_UNITS="$RECEIPT_WORK/prior.units"
  PRIOR_FILES="$RECEIPT_WORK/prior.files"
  : > "$PRIOR_UNITS"; : > "$PRIOR_FILES"
  PRIOR_HAVE=0
  [ -f "$file" ] || return 0
  awk -f "$LIB_DIR/json.awk" "$file" > "$flat" 2>/dev/null || {
    warn "the existing receipt $file cannot be parsed; every destination is treated as foreign"
    return 0
  }
  PRIOR_HAVE=1
  awk -F'\t' -v units_out="$PRIOR_UNITS" -v files_out="$RECEIPT_WORK/prior.files.raw" '
    function idx(s, pre,   p, e, rest) {
      p = index(s, pre "[")
      if (p == 0) return -1
      p += length(pre) + 1
      rest = substr(s, p)
      e = index(rest, "]")
      if (e == 0) return -1
      return substr(rest, 1, e - 1) + 0
    }
    BEGIN { sep = sprintf("%c", 31) }
    {
      path = $1; type = $2; value = $3
      if (path !~ /^history\[[0-9]+\]/) next
      hi = idx(path, "history")
      if (path !~ /^history\[[0-9]+\]\.units\[[0-9]+\]/) next
      uj = idx(path, ".units")
      if (uj < 0) next
      field = path
      sub(/^history\[[0-9]+\]\.units\[[0-9]+\]\./, "", field)
      if (field == "path") { upath[hi, uj] = value; seen[hi, uj] = 1; next }
      if (field ~ /^files\[[0-9]+\]/) {
        fk = idx(field, "files")
        sub(/^files\[[0-9]+\]\./, "", field)
        if (field == "rel") frel[hi, uj, fk] = value
        else if (field == "sha256_installed") finst[hi, uj, fk] = (type == "z" ? "" : value)
        fseen[hi, uj, fk] = 1
        next
      }
      if (field == "kind") ukind[hi, uj] = value
      else if (field == "name") uname[hi, uj] = value
      else if (field == "state_before") ustate[hi, uj] = value
      else if (field == "sha256_before") ubefore[hi, uj] = (type == "z" ? "" : value)
      else if (field == "region_sha256") uregion[hi, uj] = (type == "z" ? "" : value)
    }
    END {
      for (k in seen) {
        split(k, a, SUBSEP)
        p = upath[a[1], a[2]]
        if (a[1] > best[p]) best[p] = a[1]
      }
      for (k in seen) {
        split(k, a, SUBSEP)
        p = upath[a[1], a[2]]
        if (a[1] != best[p]) continue
        printf "%s%s%s%s%s%s%s%s%s\n", p, sep, ukind[a[1], a[2]], sep, uname[a[1], a[2]], \
          sep, ustate[a[1], a[2]], sep, ubefore[a[1], a[2]], sep, uregion[a[1], a[2]] > units_out
      }
      for (k in fseen) {
        split(k, a, SUBSEP)
        p = upath[a[1], a[2]]
        if (a[1] != best[p]) continue
        printf "%s\t%s\t%s\n", p, frel[a[1], a[2], a[3]], finst[a[1], a[2], a[3]] > files_out
      }
    }
  ' "$flat"
  # The file rows are sorted by path and by rel, so the list of one unit can
  # be compared with the list of the files on disk without a sort per skill.
  LC_ALL=C sort -o "$PRIOR_FILES" "$RECEIPT_WORK/prior.files.raw" 2>/dev/null || : > "$PRIOR_FILES"
  rm -f -- "$RECEIPT_WORK/prior.files.raw"
  return 0
}

# receipt_prior_unit <path> - look one unit up in the loaded prior receipt.
receipt_prior_unit() {
  PRIOR_FOUND=0; PRIOR_KIND=""; PRIOR_NAME=""; PRIOR_STATE=""
  PRIOR_BEFORE=""; PRIOR_REGION=""
  [ -s "$PRIOR_UNITS" ] || return 0
  local p kind name state before region
  while IFS="$RECEIPT_SEP" read -r p kind name state before region; do
    [ "$p" = "$1" ] || continue
    PRIOR_FOUND=1; PRIOR_KIND="$kind"; PRIOR_NAME="$name"
    PRIOR_STATE="$state"; PRIOR_BEFORE="$before"; PRIOR_REGION="$region"
    break
  done < "$PRIOR_UNITS"
  return 0
}

# receipt_prior_hash_list <path> - the "rel<TAB>sha256" rows the prior
# receipt records for that path, in the order the receipt lists them.
receipt_prior_hash_list() {
  local want="$1" p rel sha out=""
  [ -s "$PRIOR_FILES" ] || return 0
  while IFS=$'\t' read -r p rel sha; do
    [ "$p" = "$want" ] || continue
    out="$out$rel	$sha
"
  done < "$PRIOR_FILES"
  printf '%s' "$out"
}

# ------------------------------------------------------------- the conflict

# receipt_classify_skill <name> <src-hash-list> <dst-hash-list> <dst-path>
#   The conflict matrix, applied to one destination. Sets CLS_ACTION
#   (install|replace|skip|degrade|refuse), CLS_STATE
#   (absent|foreign|pack|modified) and CLS_BEFORE (the unit digest of the
#   pre-existing content, empty when there was none).
#
#     absent                            -> install
#     byte-identical to THIS version     -> skip
#     byte-identical to an OLDER version -> replace
#     changed locally since the install  -> degrade
#     not from this pack                 -> refuse
receipt_classify_skill() {
  local name="$1" src="$2" dst="$3" path="$4"
  local src_list dst_list prior_list
  if [ ! -e "$path" ]; then
    CLS_ACTION="install"; CLS_STATE="absent"; CLS_BEFORE=""
    return 0
  fi
  dst_list="$(<"$dst")"
  src_list="$(<"$src")"
  prior_list="$(receipt_prior_hash_list "$path")"
  receipt_prior_unit "$path"
  CLS_BEFORE="$(receipt_digest_lookup "$name" "$RECEIPT_DIGESTS")"
  if [ "$dst_list" = "$src_list" ]; then
    # The destination already holds exactly this version's bytes: there is
    # nothing to write. The receipt still records whether the pack owns it.
    CLS_ACTION="skip"
    if [ "$PRIOR_FOUND" = "1" ]; then CLS_STATE="pack"; else CLS_STATE="foreign"; fi
    return 0
  fi
  if [ "$PRIOR_FOUND" != "1" ]; then
    # The receipt does not prove the pack owns this destination, and the
    # bytes are not this version's: the pack refuses to touch them.
    CLS_ACTION="refuse"; CLS_STATE="foreign"
    return 0
  fi
  if [ "$dst_list" = "$prior_list" ]; then
    # Exactly what the last install wrote: an older version of this pack.
    CLS_STATE="pack"; CLS_ACTION="replace"
  else
    CLS_ACTION="degrade"; CLS_STATE="modified"
  fi
  return 0
}

# receipt_plan_skill <name> <src-hash-list> <dst-hash-list> <dst-path>
#                     <ask> <force-local> <replace-foreign> <version>
#   The conflict matrix with the operator's flags applied. Sets CLS_ACTION,
#   CLS_STATE and CLS_BEFORE.
receipt_plan_skill() {
  local name="$1" src="$2" dst="$3" path="$4" ask="$5" force="$6" replace="$7" version="$8"
  receipt_classify_skill "$name" "$src" "$dst" "$path"
  case "$CLS_ACTION" in
    refuse)
      if [ "$replace" = "1" ]; then
        CLS_ACTION="replace"; CLS_STATE="foreign"
      fi
      ;;
    degrade)
      if [ "$force" = "1" ]; then CLS_ACTION="replace"; fi
      ;;
    replace)
      if [ "$ask" = "1" ]; then
        local reply=""
        printf 'replace %s (installed by an older version of this pack) with %s? [y/N]: ' "$path" "$version" >&2
        if [ -t 0 ]; then read -r reply || reply=""
        elif [ -r /dev/tty ]; then read -r reply < /dev/tty || reply=""; fi
        case "$(printf '%s' "$reply" | tr '[:upper:]' '[:lower:]')" in
          y|yes) ;;
          *) CLS_ACTION="skip"; CLS_STATE="pack" ;;
        esac
      fi
      ;;
  esac
  return 0
}

# ------------------------------------------------------------- file table

# receipt_write_file_rows <units-map> <src-table> <dst-table> <out>
#   The file rows of every skill unit, in one pass.
#   The units map is "<unit id>" TAB "<source dir>" TAB "<skill name>" TAB
#   "<action>" TAB "<state>" per line.
#   The tables are the combined tables of receipt_split_trees:
#   "<group>" TAB "<key>" TAB "<rel>" TAB "<size>" TAB "<sha256>".
#
#   A file the pack did not write - the user's bytes, kept because the user
#   changed them - gets a null sha256_installed, and the pack's bytes are
#   recorded beside it as "<rel>.pack-new".
receipt_write_file_rows() {
  local map="$1" src="$2" dst="$3" out="$4"
  : > "$out"
  [ -s "$map" ] || return 0
  awk -F'\t' '
    FILENAME == ARGV[1] {
      uid = $1; srcdir = $2; name = $3; act[uid] = $4; st[uid] = $5
      uid_of[srcdir] = uid; uid_name[name] = uid; order[++no] = uid
      next
    }
    FILENAME == ARGV[2] { d[uid_name[$2], $3] = $5; ds[uid_name[$2], $3] = $4; next }
    FILENAME == ARGV[3] {
      uid = uid_of[$2]
      if (uid == "") next
      rel = $3; sz = $4; sh = $5
      if (act[uid] == "degrade") {
        if (!((uid, rel) in d)) { printf "%s\t%s\t%s\t\t%s\n", uid, rel, sh, sz; next }
        if (d[uid, rel] == sh) { printf "%s\t%s\t%s\t%s\t%s\n", uid, rel, sh, sh, sz; next }
        printf "%s\t%s\t\t%s\t%s\n", uid, rel, d[uid, rel], ds[uid, rel]
        printf "%s\t%s.pack-new\t%s\t\t%s\n", uid, rel, sh, sz
        next
      }
      # A skipped skill keeps the bytes it has. For the ordinary skip they
      # are the bytes of this version; for a replacement the operator
      # declined they are the bytes of the previous version. The receipt has
      # to name the bytes that are on disk, not the ones the pack writes.
      if (act[uid] == "skip") {
        if (st[uid] == "foreign") { inst = ""; size = sz; }
        else if ((uid, rel) in d) { inst = d[uid, rel]; size = ds[uid, rel]; }
        else { inst = sh; size = sz; }
      } else { inst = sh; size = sz; }
      if ((uid, rel) in d) { printf "%s\t%s\t%s\t%s\t%s\n", uid, rel, inst, d[uid, rel], size; next }
      printf "%s\t%s\t%s\t\t%s\n", uid, rel, inst, size
      next
    }
  ' "$map" "$dst" "$src" >> "$out"
  return 0
}

# ------------------------------------------------------------ receipt write

# receipt_write <state-root> <receipt-file> <prior-receipt> <units.tsv> <files.tsv>
#   Renders the whole receipt and replaces the old one atomically.
receipt_write() {
  local state_root="$1" receipt="$2" prior="$3" units="$4" files="$5"
  local prior_flat="$RECEIPT_WORK/prior.write.flat"
  mkdir -p -- "$(path_dirname "$receipt")" || return 1
  if [ -f "$prior" ]; then
    awk -f "$LIB_DIR/json.awk" "$prior" > "$prior_flat" 2>/dev/null || : > "$prior_flat"
  else
    : > "$prior_flat"
  fi
  awk -F'\t' -v SCHEMA="$RECEIPT_SCHEMA" -v PACK="$PACK_NAME" -v PVER="$PACK_VERSION" \
    -v TARGET="$TARGET" -v SCOPE="$SCOPE" -v SROOT="$state_root" -v SDIR="$SKILLS_DIR" \
    -v IFILE="$INSTRUCTION_FILE" -v RFILE="$receipt" -v CREATED="$CREATED_TS" -v UPDATED="$UPDATED_TS" \
    -v IID="$INSTALL_ID" -v TS="$INSTALL_TS" -v DEGRADED="$DEGRADED" \
    -f "$LIB_DIR/receipt.awk" "$prior_flat" "$units" "$files" > "$receipt.tmp" || return 1
  mv -f "$receipt.tmp" "$receipt" || return 1
  return 0
}

# ----------------------------------------------------------------- output

# receipt_print_plan - the dry run: everything the install would do.
receipt_print_plan() {
  hdr "DRY RUN - nothing will be changed"
  say "Pack        : $PACK_NAME $PACK_VERSION"
  say "Root        : $ROOT"
  say "Target      : $TARGET ($DETECT_REASON)"
  say "Scope       : $SCOPE"
  say "Skills dir  : $SKILLS_DIR"
  say "Instruction : $INSTRUCTION_FILE"
  say "State root  : $STATE_ROOT"
  say "Receipt     : $RECEIPT_FILE"
  say "Gates       : $( [ "$GATES" = "1" ] && echo requested || echo not requested )"
  hdr "Actions"
  say "create directory  $SKILLS_DIR (if missing)"
  local uid action kind name ver path state before srcdir
  while IFS=$'\t' read -r uid action kind name ver path state before srcdir; do
    [ -n "$uid" ] || continue
    say "$action  skill $name  ->  $path"
  done < "$COMBINED"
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
}

# receipt_print - the receipt the operator reads, and the verdict.
receipt_print() {
  hdr "Receipt"
  say "Pack              : $PACK_NAME $PACK_VERSION"
  say "Target            : $TARGET"
  say "Scope             : $SCOPE"
  say "Skills directory  : $SKILLS_DIR"
  say "Instruction file  : $INSTRUCTION_FILE"
  say "Routing block     : $ROUTING_STATUS"
  say "Gates             : $GATES_STATUS"
  say "Receipt file      : $RECEIPT_FILE"
  say "Backups           :"
  if [ -n "$BACKUPS" ]; then
    while IFS= read -r b; do [ -n "$b" ] && say "  $b"; done <<BACKUPS
$BACKUPS
BACKUPS
  else
    say "  (none - no file needed a backup)"
  fi
  hdr "Skills"
  printf '   %-32s %-10s %-12s %s\n' "SKILL" "VERSION" "STATE" "AT DESTINATION"
  local uid action kind name ver path state before srcdir st
  while IFS=$'\t' read -r uid action kind name ver path state before srcdir; do
    [ -n "$uid" ] || continue
    if [ "$ver" = "-" ]; then ver=""; fi
    if [ -f "$path/SKILL.md" ]; then st="present"; else st="MISSING"; fi
    printf '   %-32s %-10s %-12s %s\n' "$name" "${ver:-n/a}" "$state" "$st"
  done < "$COMBINED"
  if [ "$DEGRADED" = "1" ]; then
    hdr "Degraded"
    say "These destinations were changed locally since the pack installed them."
    say "The user's bytes were kept and the pack's bytes were written beside them:"
    printf '%s' "$DEGRADED_LIST"
    say "Review them, then delete the .pack-new files or re-run with --force-local."
  fi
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
    [ "$DEGRADED" = "1" ] && say "Note              : DEGRADED - see the section above"
    return 0
  fi
  say "Failing checks    :"
  printf '%s' "$FAILED_CHECKS" | while IFS= read -r c; do [ -n "$c" ] && say "  - $c"; done
  if [ "$GATES_FAILED" = "1" ] && [ "$VERIFIER_VERDICT" != "FAIL" ]; then
    say "Installation      : INCOMPLETE - the skills and routing were installed, but the gates are NOT in place"
  else
    say "Installation      : INCOMPLETE"
  fi
  return 1
}
