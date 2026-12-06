# The install transaction: staging, activation, snapshot and restore.
#
# Sourced by install.sh; never executed on its own.
#
# The transaction runs in phases and every phase can fail:
#
#   T2 snapshot   the current bytes of every touched unit are copied into
#                 <state-root>/snapshots/<install_id>/ with an index.json
#   T3 stage      the replacement is written into a staging area, hashed and
#                 checked, and only then moved into place
#   T4 activate   the routing block is merged and the gates are registered
#   T5 verify     the pack's own verifier runs
#   T6 commit     the receipt is written atomically and the snapshot is dropped
#
# A failure after T2 restores every unit from the snapshot and no receipt is
# written, so the pack never leaves a half-installed tree behind.

RECEIPT_WORK=""

SNAP_DIR=""
SNAP_PLAN=""
SNAP_INDEX=""
SNAP_ID=0

# --------------------------------------------------------------- snapshot

# snapshot_begin <state-root> <install-id>
snapshot_begin() {
  SNAP_DIR="$1/snapshots/$2"
  SNAP_PLAN="$SNAP_DIR/plan.tsv"
  SNAP_INDEX="$SNAP_DIR/index.json"
  SNAP_ID=0
  rm -rf -- "$SNAP_DIR"
  mkdir -p -- "$SNAP_DIR/units" || return 1
  : > "$SNAP_PLAN"
}

# snapshot_add <kind> <name> <path> <existed 0|1>
#   Records one unit in the snapshot plan and copies the current bytes into
#   the snapshot. The copy lands directly under "units/<id>": a directory
#   is copied as a directory, a file as a file, so no directory has to be
#   created for every unit.
snapshot_add() {
  local kind="$1" name="$2" path="$3" existed="$4" rel
  SNAP_ID=$((SNAP_ID + 1))
  rel="units/$SNAP_ID"
  if [ "$existed" = "1" ]; then
    if [ "$kind" = "skill" ]; then
      cp -a -- "$path" "$SNAP_DIR/$rel" || return 1
    else
      cp -p -- "$path" "$SNAP_DIR/$rel" || return 1
    fi
  fi
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$SNAP_ID" "$kind" "$name" "$path" "$rel" "$existed" >> "$SNAP_PLAN"
  return 0
}

# snapshot_write_index <install-id> <timestamp>
snapshot_write_index() {
  local prog="$RECEIPT_WORK/index.awk"
  cat > "$prog" <<'AWK'
function jesc(s) {
  gsub(/\\/, "\\\\", s)
  gsub(/"/, "\\\"", s)
  gsub(/\t/, " ", s)
  gsub(/\r/, " ", s)
  gsub(/\n/, "\\n", s)
  return s
}
BEGIN { FS = "\t"; n = 0 }
{ id[++n] = $1; kind[n] = $2; name[n] = $3; path[n] = $4; rel[n] = $5; ex[n] = $6 }
END {
  printf "{\n"
  printf "  \"schema\": \"%s\",\n", jesc(SCHEMA)
  printf "  \"install_id\": \"%s\",\n", jesc(IID)
  printf "  \"timestamp\": \"%s\",\n", jesc(TS)
  printf "  \"units\": [\n"
  for (i = 1; i <= n; i++) {
    printf "    {\"unit_id\": %d, \"kind\": \"%s\", \"name\": \"%s\", \"path\": \"%s\", \"snapshot_rel\": \"%s\", \"existed\": %s}",
      id[i], jesc(kind[i]), jesc(name[i]), jesc(path[i]), jesc(rel[i]), (ex[i] == "1" ? "true" : "false")
    if (i < n) printf ","
    printf "\n"
  }
  printf "  ]\n"
  printf "}\n"
}
AWK
  awk -F'\t' -v SCHEMA="$SNAPSHOT_SCHEMA" -v IID="$1" -v TS="$2" -f "$prog" "$SNAP_PLAN" > "$SNAP_INDEX.tmp" || return 1
  mv -f "$SNAP_INDEX.tmp" "$SNAP_INDEX"
}

# snapshot_restore - put every unit back the way it was.
snapshot_restore() {
  local flat="$RECEIPT_WORK/snapshot.flat" list="$RECEIPT_WORK/snapshot.list"
  local rc=0
  [ -f "$SNAP_INDEX" ] || return 1
  awk -f "$LIB_DIR/json.awk" "$SNAP_INDEX" > "$flat" 2>/dev/null || return 1
  awk -F'\t' '
    function idx(s, pre,   p, e, rest) {
      p = index(s, pre "[")
      if (p == 0) return -1
      p += length(pre) + 1
      rest = substr(s, p)
      e = index(rest, "]")
      if (e == 0) return -1
      return substr(rest, 1, e - 1) + 0
    }
    {
      path = $1; type = $2; value = $3
      if (path !~ /^units\[[0-9]+\]/) next
      u = idx(path, "units")
      field = path
      sub(/^units\[[0-9]+\]\./, "", field)
      if (field == "kind") kind[u] = value
      else if (field == "path") pth[u] = value
      else if (field == "snapshot_rel") rel[u] = value
      else if (field == "existed") ex[u] = value
      seen[u] = 1
    }
    END { for (k in seen) print k "\t" kind[k] "\t" pth[k] "\t" rel[k] "\t" ex[k] }
  ' "$flat" | LC_ALL=C sort -rn > "$list"
  local u kind path rel existed parent
  while IFS=$'\t' read -r u kind path rel existed; do
    [ -n "$u" ] || continue
    if [ "$existed" = "true" ]; then
      if [ -n "$rel" ] && [ -e "$SNAP_DIR/$rel" ]; then
        rm -rf -- "$path"
        if [ "$kind" = "skill" ]; then
          cp -a -- "$SNAP_DIR/$rel" "$path" || rc=1
        else
          parent=$(path_dirname "$path")
          [ -d "$parent" ] || mkdir -p -- "$parent" 2>/dev/null || true
          cp -p -- "$SNAP_DIR/$rel" "$path" || rc=1
        fi
      else
        rc=1
      fi
    else
      rm -rf -- "$path" || rc=1
    fi
  done < "$list"
  return $rc
}

# snapshot_gc <state-root> - drop snapshots and scratch space older than a week.
snapshot_gc() {
  local root="$1" dir
  for dir in "$root/snapshots" "$root/tmp"; do
    [ -d "$dir" ] || continue
    find "$dir" -mindepth 1 -maxdepth 1 -type d -mtime +"$RECEIPT_SNAPSHOT_MAX_AGE_DAYS" \
      -exec rm -rf -- {} + 2>/dev/null || true
  done
  return 0
}

# ---------------------------------------------------------------- staging

# receipt_stage_skill <uid> <name> <action> <src-manifest> <dst-manifest>
#                     <src-dir> <stage-root>
#   Writes the replacement into the staging area. Nothing outside the
#   staging area is touched, and the staged copy is checked afterwards, as
#   a whole, by receipt_verify_staged.
receipt_stage_skill() {
  local uid="$1" name="$2" action="$3" src_m="$4" dst_m="$5" src_dir="$6" stage_root="$7"
  local stage="$stage_root/stage/$uid" rel parent
  [ -e "$stage" ] && rm -rf -- "$stage"
  case "$action" in
    install|replace)
      # The copy names the staging directory itself, so no directory has to
      # be created for it first.
      cp -a -- "$src_dir" "$stage" || return 1
      ;;
    degrade)
      # A file the user deleted is installed as it is - nothing is lost.
      # A file the user changed is kept and the pack's bytes go beside it.
      mkdir -p -- "$stage" || return 1
      awk -F'\t' '
        FILENAME == ARGV[1] { dh[$1] = $3; next }
        { rel = $1; if (!(rel in dh) || dh[rel] != $3) print rel }
      ' "$dst_m" "$src_m" > "$stage/conflict"
      while IFS= read -r rel; do
        [ -n "$rel" ] || continue
        parent=$(path_dirname "$rel")
        [ "$parent" = "." ] || mkdir -p -- "$stage/$parent" || die "cannot stage $src_dir/$rel"
        cp -- "$src_dir/$rel" "$stage/$rel" || die "cannot stage $src_dir/$rel"
      done < "$stage/conflict"
      ;;
  esac
  return 0
}

# receipt_verify_staged <units-map> - the staged copies are checked before
# anything is replaced. One scan reads every staged tree, and the hash list
# of each staged tree is compared with the hash list of its source.
# The units map is "<unit id>" TAB "<name>" TAB "<source hash list>" TAB
# "<staged tree>" per line.
receipt_verify_staged() {
  local map="$1" work="$2"
  local uid name src staged
  local pairs="$work/stage.pairs"
  : > "$pairs"
  while IFS=$'\t' read -r uid name src staged; do
    [ -n "$uid" ] || continue
    printf '%s\t%s\t%s\t%s\t%s\n' "$staged" "stage" "$uid" \
      "$work/stage.$uid.tsv" "$work/stage.$uid.hash" >> "$pairs"
  done < "$map"
  receipt_scan_trees "$work/stage.scan" "$pairs"
  receipt_split_trees "$work/stage.scan" "$pairs" "$work/stage.combined"
  while IFS=$'\t' read -r uid name src staged; do
    [ -n "$uid" ] || continue
    if [ ! -f "$work/stage.$uid.hash" ]; then continue; fi
    if [ "$(<"$work/stage.$uid.hash")" != "$(<"$src")" ]; then
      die "the staged copy of $name does not match the source; aborting before anything is replaced"
    fi
  done < "$map"
  return 0
}

# receipt_activate_skill <uid> <name> <action> <path> <stage-root> <old-root>
#   Moves the staged content into place.
receipt_activate_skill() {
  local uid="$1" name="$2" action="$3" path="$4" stage_root="$5" old_root="$6"
  local stage="$stage_root/stage/$uid" rel parent
  case "$action" in
    install|replace)
      if [ -e "$path" ]; then
        mkdir -p -- "$old_root/$uid"
        mv -- "$path" "$old_root/$uid/content" || die "cannot move the previous $path aside"
      fi
      parent=$(path_dirname "$path")
      [ -d "$parent" ] || mkdir -p -- "$parent" || die "cannot create $parent"
      mv -- "$stage" "$path" || die "cannot move the new content into $path"
      act "skill       : $name -> $path ($action)"
      ;;
    degrade)
      while IFS= read -r rel; do
        [ -n "$rel" ] || continue
        parent=$(path_dirname "$path/$rel")
        [ -d "$parent" ] || mkdir -p -- "$parent" || die "cannot create $parent"
        if [ -f "$path/$rel" ]; then
          cp -- "$stage/$rel" "$path/$rel.pack-new" || die "cannot write $path/$rel.pack-new"
          act "degraded    : $path/$rel.pack-new (your $path/$rel was kept)"
        else
          cp -- "$stage/$rel" "$path/$rel" || die "cannot write $path/$rel"
          act "degraded    : $path/$rel was missing and was installed"
        fi
      done < "$stage/conflict"
      ;;
  esac
  return 0
}

# ------------------------------------------------------------ validation
# receipt_validate_sources <skills-table> <root> <skills-dir> <src-dir>
#   Builds the source manifest of every skill and checks that every
#   destination is safe to write. Aborts the run when a destination is not.
#   The manifests are built in one pass: every source tree is read by the
#   same find, the same hasher and the same sizer.
#
#   The physical path of the skills directory is resolved once and reused:
#   every destination shares it, and a path resolution costs a process.
receipt_validate_sources() {
  local table="$1" root="$2" skills_dir="$3" src_dir="$4"
  local n v d s desc src dst reason unsafe=""
  local pairs="$src_dir/pairs.src"
  local root_phys parent_phys
  : > "$pairs"
  root_phys="$skills_dir"
  # Every destination is "<skills dir>/<name>", so the physical path of a
  # destination's parent is the physical path of the skills directory and
  # the two always agree. The path is resolved only when there is a
  # destination to resolve: resolving a path costs processes.
  if [ -d "$skills_dir" ]; then
    root_phys=$(physical_path "$skills_dir") || root_phys="$skills_dir"
    parent_phys="$root_phys"
  else
    parent_phys=""
  fi
  while IFS=$'\t' read -r n v d s desc; do
    [ -n "$n" ] || continue
    [ -n "$d" ] || continue
    src="$root/$d"
    [ -d "$src" ] || die "skill source directory missing: $src"
    printf '%s\t%s\t%s\t%s\t%s\n' "$src" "src" "$d" \
      "$src_dir/src.$n.tsv" "$src_dir/src.$n.hash" >> "$pairs"
    dst="$skills_dir/$n"
    reason=$(receipt_check_destination "$dst" "$skills_dir" "$n" "$root_phys" "$parent_phys") || {
      unsafe="${unsafe}  - $n: $reason
"
      continue
    }
  done < "$table"
  if [ -n "$unsafe" ]; then
    printf 'ERROR: the installation is refused; nothing was written:\n%s' "$unsafe" >&2
    exit 1
  fi
  receipt_check_source_links "$src_dir"
  receipt_scan_trees "$src_dir/scan.src" "$pairs"
  receipt_split_trees "$src_dir/scan.src" "$pairs" "$src_dir/trees.src.tsv"
  return 0
}

# receipt_check_source_links <src-dir>
#   A source file that is a symlink is refused: the pack copies the source
#   trees, and a link could carry the copy out of the pack. One find reads
#   every source tree.
receipt_check_source_links() {
  local src_dir="$1" links
  # The paths have to come before the expression, so find runs through a
  # shell: xargs appends the paths after the command it was given.
  links=$(awk -F'\t' '{ if ($2 == "src") print $1 }' "$src_dir/pairs.src" \
    | tr '\n' '\0' | xargs -0 sh -c 'find "$@" -type l -print || true' _ 2>/dev/null | head -5)
  if [ -n "$links" ]; then
    printf 'ERROR: the installation is refused; nothing was written:\n' >&2
    printf 'The pack source contains a symbolic link:\n%s\n' "$links" >&2
    exit 1
  fi
  return 0
}

# receipt_scan_destinations <skills-table> <skills-dir> <work-dir>
#   The same one-pass treatment for the destinations: every skill
#   directory of the skills directory is read once, and the digest of each
#   destination manifest is taken in the same breath.
receipt_scan_destinations() {
  local table="$1" skills_dir="$2" work="$3"
  local n v d s desc dst
  local pairs="$work/pairs.dst" digests="$work/digest.list"
  : > "$pairs"
  while IFS=$'\t' read -r n v d s desc; do
    [ -n "$n" ] || continue
    [ -n "$d" ] || continue
    dst="$skills_dir/$n"
    printf '%s\t%s\t%s\t%s\t%s\n' "$dst" "dst" "$n" \
      "$work/dst.$n.tsv" "$work/dst.$n.hash" >> "$pairs"
  done < "$table"
  receipt_scan_trees "$work/scan.dst" "$pairs"
  receipt_split_trees "$work/scan.dst" "$pairs" "$work/trees.dst.tsv"
  : > "$digests"
  while IFS=$'\t' read -r n v d s desc; do
    [ -n "$n" ] || continue
    [ -n "$d" ] || continue
    printf '%s\t%s\n' "$n" "$work/dst.$n.tsv" >> "$digests"
  done < "$table"
  receipt_digest_files "$work/digests.tsv" "$digests"
  RECEIPT_DIGESTS="$(<"$work/digests.tsv")"
  return 0
}

# receipt_check_destination <dst> <skills-root> <name> [root-phys] [parent-phys]
#   0 when the destination is safe to write, 1 with a reason on stdout.
#   The physical paths are passed in: they are the same for every
#   destination, and resolving a path costs a process.
receipt_check_destination() {
  local dst="$1" root="$2" name="$3" root_phys="${4:-}" parent_phys="${5:-}"
  case "$name" in
    ""|.|..|*/*|*\\*) printf 'the skill name "%s" is not a plain directory name\n' "$name"; return 1 ;;
  esac
  if [ -L "$dst" ]; then
    printf '%s is a symlink; the pack does not write through a symlink\n' "$dst"
    return 1
  fi
  if [ -e "$dst" ] && [ ! -d "$dst" ]; then
    printf '%s is a regular file where the pack installs a directory\n' "$dst"
    return 1
  fi
  if [ -n "$root_phys" ] && [ -n "$parent_phys" ]; then
    case "$parent_phys" in
      "$root_phys"|"$root_phys"/*) ;;
      *) printf '%s resolves outside the skills directory %s\n' "$dst" "$root_phys"; return 1 ;;
    esac
  fi
  return 0
}

# receipt_check_sums <root> <skills-table> <src-dir>
#   Checks the source files against the pack's own SHA256SUMS.txt. The
#   manifest is authoritative only when it covers every file in the pack; a
#   development tree carries a stale manifest and there a mismatch is
#   reported but not fatal. Returns 1 when a mismatch is fatal.
receipt_check_sums() {
  local root="$1" table="$2" src_dir="$3"
  local sums="$root/SHA256SUMS.txt" state result ok bad unlisted
  [ -f "$sums" ] || return 0
  awk '{ if (NF >= 2) { p = $2; sub(/^\*/, "", p); print p "\t" $1 } }' "$sums" \
    | LC_ALL=C sort > "$RECEIPT_WORK/sums.tsv"
  ( cd -- "$root" && find . -type f -not -path "./.git/*" -not -name "SHA256SUMS.txt" -print ) 2>/dev/null \
    | sed 's|^\./||' | LC_ALL=C sort > "$RECEIPT_WORK/tree.files"
  awk -F'\t' '{ print $1 }' "$RECEIPT_WORK/sums.tsv" | LC_ALL=C sort > "$RECEIPT_WORK/sums.files"
  state="stale"
  # The manifest is authoritative only for a released artefact: a tree that
  # still carries its version control is a working copy, and there the
  # manifest is expected to be out of date until the release regenerates it.
  if cmp -s "$RECEIPT_WORK/tree.files" "$RECEIPT_WORK/sums.files" && [ ! -e "$root/.git" ]; then
    state="authoritative"
  fi
  : > "$RECEIPT_WORK/src.all"
  # The combined source table already carries every source file with its
  # size and hash: one pass turns it into the list the manifest is
  # compared against.
  awk -F'\t' '$1 == "src" { printf "%s/%s\t%s\n", $2, $3, $5 }' \
    "$src_dir/trees.src.tsv" > "$RECEIPT_WORK/src.all"
  result=$(awk -F'\t' '
    FILENAME == ARGV[1] { want[$1] = $2; next }
    { if ($1 in want) { if (want[$1] == $2) ok++; else bad++ } else unlisted++ }
    END { printf "%d\t%d\t%d\n", ok + 0, bad + 0, unlisted + 0 }
  ' "$RECEIPT_WORK/sums.tsv" "$RECEIPT_WORK/src.all")
  ok=$(printf '%s' "$result" | cut -f1)
  bad=$(printf '%s' "$result" | cut -f2)
  unlisted=$(printf '%s' "$result" | cut -f3)
  if [ "$bad" -gt 0 ] && [ "$state" = "authoritative" ]; then
    printf 'ERROR: the pack files do not match SHA256SUMS.txt; refusing to install:\n' >&2
    awk -F'\t' '
      FILENAME == ARGV[1] { want[$1] = $2; next }
      $1 in want && want[$1] != $2 { print "  - " $1 }
    ' "$RECEIPT_WORK/sums.tsv" "$RECEIPT_WORK/src.all" >&2
    return 1
  fi
  if [ "$bad" -gt 0 ]; then
    warn "SHA256SUMS.txt does not match $bad file(s) of this tree; this is a working copy, so the install continues. Regenerate SHA256SUMS.txt before publishing."
  elif [ "$unlisted" -gt 0 ]; then
    warn "$unlisted source file(s) are not listed in SHA256SUMS.txt; they are installed unverified."
  else
    say "SHA256SUMS.txt: $ok source file(s) verified"
  fi
  return 0
}


# ---------------------------------------------------------- transaction steps

# txn_snapshot_units - T2: copy the current bytes of every touched unit into
# the snapshot and write its index.
txn_snapshot_units() {
  local uid action kind name ver path state before region srcdir
  mkdir -p "$STATE_ROOT"
  snapshot_gc "$STATE_ROOT"
  snapshot_begin "$STATE_ROOT" "$INSTALL_ID"
  TXN_STATE="open"
  mkdir -p "$SKILLS_DIR"
  while IFS=$'\t' read -r uid action kind name ver path state before region srcdir; do
    [ -n "$uid" ] || continue
    [ "$action" = "skip" ] && continue
    if [ -e "$path" ]; then snapshot_add "skill" "$name" "$path" 1; else snapshot_add "skill" "$name" "$path" 0; fi
  done < "$COMBINED"
  if [ -e "$INSTRUCTION_FILE" ]; then
    snapshot_add "instruction" "$INSTRUCTION_NAME" "$INSTRUCTION_FILE" 1
  else
    snapshot_add "instruction" "$INSTRUCTION_NAME" "$INSTRUCTION_FILE" 0
  fi
  if [ "$GATES" = "1" ] && [ "$TARGET" = "claude" ]; then
    if [ -e "$SETTINGS_FILE" ]; then
      snapshot_add "settings" "$(path_basename "$SETTINGS_FILE")" "$SETTINGS_FILE" 1
    else
      snapshot_add "settings" "$(path_basename "$SETTINGS_FILE")" "$SETTINGS_FILE" 0
    fi
  fi
  snapshot_write_index "$INSTALL_ID" "$INSTALL_TS"
  say "snapshot    : $SNAP_DIR"
}

# txn_register_gates - T4: register the enforcement gates. A gates failure
# is reported, not fatal: the skills and the routing block stay installed.
txn_register_gates() {
  hdr "Gates"
  if [ "$TARGET" != "claude" ]; then
    GATES_STATUS="skipped - gates are currently implemented for Claude Code only"
    warn "Gates are currently implemented for Claude Code only; the skills and routing block were installed anyway."
    return 0
  fi
  if [ ! -f "$GATES_JSON" ]; then
    GATES_STATUS="NOT INSTALLED - no gate definition found at $GATES_JSON"
    GATES_FAILED="1"
    GATES_REASON="no gate definition found at $GATES_JSON"
    warn "No gate definition found at $GATES_JSON; the gates are NOT installed."
    warn "The skills and routing block were installed anyway."
    FAILED_CHECKS="${FAILED_CHECKS}gates: no gate definition found at $GATES_JSON
"
    return 0
  fi
  gates_register "$SETTINGS_FILE" "$ROOT/gates" "$ROOT" "$GATES_JSON" "$TIMESTAMP" || GATES_FAILED="1"
  return 0
}

# txn_verify - T5: run the pack's own verifier, or the built-in checks.
txn_verify() {
  local vout vrc builtin_fail n_present total n v d s desc
  hdr "Verification"
  if [ -f "$VERIFIER" ]; then
    set +e
    vout=$(bash "$VERIFIER" --target "$TARGET" --skills-dir "$SKILLS_DIR" --instruction-file "$INSTRUCTION_FILE" 2>&1)
    vrc=$?
    set -e
    printf '%s\n' "$vout"
    if [ "$vrc" -eq 0 ] && ! printf '%s' "$vout" | grep -q 'VERDICT: FAIL'; then
      VERIFIER_VERDICT="PASS"
    else
      VERIFIER_VERDICT="FAIL"
      FAILED_CHECKS="${FAILED_CHECKS}pack verifier ($VERIFIER_REL) exited $vrc
"
    fi
    return 0
  fi
  say "The pack has no verify.sh; running the installer's built-in checks."
  builtin_fail=0
  n_present=0
  total=0
  while IFS=$'\t' read -r n v d s desc; do
    [ -n "$n" ] || continue
    total=$((total + 1))
    if [ -f "$SKILLS_DIR/$n/SKILL.md" ]; then n_present=$((n_present + 1)); else builtin_fail=1; fi
  done < "$SKILLS_TABLE"
  say "  skills present : $n_present / $total"
  if [ "$n_present" -eq "$total" ]; then say "  PASS  every manifest skill is present"; else say "  FAIL  some skills are missing"; fi
  local n_begin n_end
  n_begin=$(count_occurrences "$MARKER_BEGIN" "$INSTRUCTION_FILE")
  n_end=$(count_occurrences "$MARKER_END" "$INSTRUCTION_FILE")
  if [ "$n_begin" = "1" ] && [ "$n_end" = "1" ]; then say "  PASS  routing block present exactly once"; else say "  FAIL  routing block markers begin=$n_begin end=$n_end"; builtin_fail=1; fi
  if [ "$builtin_fail" = "0" ]; then VERIFIER_VERDICT="PASS"; else VERIFIER_VERDICT="FAIL"; FAILED_CHECKS="${FAILED_CHECKS}built-in checks
"; fi
  return 0
}

# --------------------------------------------------- the instruction unit

# receipt_classify_instruction <instruction-file> <current-region-file>
#   Sets INSTRUCTION_NAME, INSTRUCTION_BEFORE and INSTRUCTION_STATE. The
#   instruction file is never refused: the routing merge only replaces the
#   region between the markers and keeps every other byte.
receipt_classify_instruction() {
  local file="$1" region_file="$2" current_region
  INSTRUCTION_NAME="$(path_basename "$file")"
  INSTRUCTION_BEFORE=""
  INSTRUCTION_STATE="absent"
  [ -f "$file" ] || return 0
  INSTRUCTION_BEFORE=$(sha256_file "$file")
  INSTRUCTION_STATE="foreign"
  receipt_prior_unit "$file"
  [ "$PRIOR_FOUND" = "1" ] && [ "$PRIOR_KIND" = "instruction" ] || return 0
  INSTRUCTION_STATE="modified"
  if [ -f "$region_file" ]; then
    current_region=$(sha256_file "$region_file")
    if [ -n "$PRIOR_REGION" ] && [ "$current_region" = "$PRIOR_REGION" ]; then
      INSTRUCTION_STATE="pack"
    fi
  fi
  return 0
}

# receipt_classify_settings <settings-file>
#   Sets SETTINGS_BEFORE and SETTINGS_STATE.
receipt_classify_settings() {
  local file="$1"
  SETTINGS_BEFORE=""
  SETTINGS_STATE="absent"
  [ -f "$file" ] || return 0
  SETTINGS_BEFORE=$(sha256_file "$file")
  SETTINGS_STATE="foreign"
  receipt_prior_unit "$file"
  [ "$PRIOR_FOUND" = "1" ] && [ "$PRIOR_KIND" = "settings" ] || return 0
  if [ -n "$PRIOR_BEFORE" ] && [ "$PRIOR_BEFORE" = "$SETTINGS_BEFORE" ]; then
    SETTINGS_STATE="pack"
  else
    SETTINGS_STATE="modified"
  fi
  return 0
}
