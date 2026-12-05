# Routing-block operations.
#
# Sourced, never executed. The pack's routing block is the region between the
# begin and end markers. Everything outside that region belongs to the user and
# is never rewritten.
#
# ROUTING_DUP_HINT is the caller-supplied sentence used when the instruction
# file carries more than one begin marker.

# routing_prepare_block <template-file> <pack-version> <workdir>
#   Validates the routing template and prepares the block bytes.
#   Sets BLOCK_FULL and BLOCK_CORE; writes <workdir>/block.full.
routing_prepare_block() {
  local template="$1" version="$2" workdir="$3" tb te
  TEMPLATE_EXACT=$(read_file_exact "$template")
  tb=$(count_occurrences "$MARKER_BEGIN" "$template")
  te=$(count_occurrences "$MARKER_END" "$template")
  [ "$tb" = "1" ] || die "routing template $template must contain the begin marker exactly once (found $tb)"
  [ "$te" = "1" ] || die "routing template $template must contain the end marker exactly once (found $te)"
  case "$TEMPLATE_EXACT" in
    *"$MARKER_BEGIN"*"$MARKER_END"*) ;;
    *) die "routing template $template has the end marker before the begin marker" ;;
  esac

  # Keep the installed block's version line in step with the manifest.
  TEMPLATE_SUB="$TEMPLATE_EXACT"
  if [ -n "$version" ] && printf '%s' "$TEMPLATE_EXACT" | grep -q -E '<!--[[:space:]]*pack-version:'; then
    printf '%s' "$TEMPLATE_EXACT" > "$workdir/tpl"
    sed -E 's|<!--[[:space:]]*pack-version:[^>]*-->|<!-- pack-version: '"$version"' -->|' "$workdir/tpl" > "$workdir/tpl.new" \
      || die "cannot rewrite the pack-version line"
    TEMPLATE_SUB=$(read_file_exact "$workdir/tpl.new")
  fi
  BLOCK_FULL="$TEMPLATE_SUB"
  BLOCK_CORE=$(strip_trailing_eol "$TEMPLATE_SUB")
  printf '%s' "$BLOCK_FULL" > "$workdir/block.full"
}

# routing_plan <instruction-file> <block-core> <workdir>
#   Decides what to do with the routing block, without touching any file.
#   Sets ROUTING_ACTION to create, append, update or unchanged.
#   Sets REGION_START and REGION_END (byte offsets; REGION_END is exclusive).
routing_plan() {
  local file="$1" block_core="$2" workdir="$3"
  local n_begin n_end b_off e_off region region_exact
  ROUTING_ACTION="append"
  if [ ! -e "$file" ]; then
    ROUTING_ACTION="create"
  elif [ -d "$file" ]; then
    die "instruction file path is a directory: $file"
  else
    n_begin=$(count_occurrences "$MARKER_BEGIN" "$file")
    n_end=$(count_occurrences "$MARKER_END" "$file")
    if [ "$n_begin" -gt 1 ]; then
      die "the instruction file $file contains $n_begin begin markers.
   $ROUTING_DUP_HINT
   Remove the extra copies by hand and re-run."
    fi
    if [ "$n_begin" = "1" ]; then
      if [ "$n_end" -lt 1 ]; then
        die "the instruction file $file has a begin marker but no end marker; refusing to guess where the block ends."
      fi
      b_off=$(byte_offset "$MARKER_BEGIN" "$file")
      e_off=$(byte_offset "$MARKER_END" "$file")
      if [ -z "$b_off" ] || [ -z "$e_off" ]; then
        die "cannot locate the routing markers in $file"
      fi
      REGION_START=$b_off
      REGION_END=$((e_off + ${#MARKER_END}))
      region="$workdir/region.bin"
      tail -c "+$((REGION_START + 1))" -- "$file" | head -c $((REGION_END - REGION_START)) > "$region"
      region_exact=$(read_file_exact "$region")
      if [ "$region_exact" = "$block_core" ]; then
        ROUTING_ACTION="unchanged"
      else
        ROUTING_ACTION="update"
      fi
    fi
  fi
}

# routing_apply <instruction-file> <action> <workdir> <timestamp>
#   Writes the routing block into the instruction file.
routing_apply() {
  local file="$1" action="$2" workdir="$3" ts="$4" bak tmp ends_nl
  case "$action" in
    create)
      mkdir -p "$(dirname -- "$file")"
      printf '%s' "$BLOCK_FULL" > "$file"
      act "routing     : created $file"
      ;;
    append)
      mkdir -p "$(dirname -- "$file")"
      bak="$file.bak-$ts"
      cp -p -- "$file" "$bak"
      add_backup "$bak"
      tmp="$workdir/instruction.new"
      if [ -s "$file" ]; then
        # Byte-exact: copy the user's file verbatim, then one blank line, then
        # the block. A file that does not end in a newline gets two.
        cp -- "$file" "$workdir/orig"
        ends_nl=no
        if [ "$(tail -c 1 -- "$file" | od -An -tx1 | tr -d ' \n')" = "0a" ]; then
          ends_nl=yes
        fi
        {
          cat -- "$workdir/orig"
          if [ "$ends_nl" = "yes" ]; then printf '\n'; else printf '\n\n'; fi
          cat -- "$workdir/block.full"
        } > "$tmp"
      else
        cat -- "$workdir/block.full" > "$tmp"
      fi
      cat "$tmp" > "$file"
      act "routing     : appended block to $file"
      act "backup      : $bak"
      ;;
    update)
      bak="$file.bak-$ts"
      cp -p -- "$file" "$bak"
      add_backup "$bak"
      tmp="$workdir/instruction.new"
      head -c "$REGION_START" -- "$file" > "$tmp"
      printf '%s' "$BLOCK_CORE" >> "$tmp"
      tail -c "+$((REGION_END + 1))" -- "$file" >> "$tmp"
      cat "$tmp" > "$file"
      act "routing     : updated block in $file"
      act "backup      : $bak"
      ;;
    unchanged)
      act "routing     : unchanged in $file"
      ;;
  esac
}

# routing_cut <instruction-file> <region-start> <region-end> <workdir>
#   Removes the routing block and every byte of it, nothing else.
routing_cut() {
  local file="$1" start="$2" end="$3" workdir="$4" tmp
  tmp="$workdir/instruction.new"
  head -c "$start" -- "$file" > "$tmp"
  tail -c "+$((end + 1))" -- "$file" >> "$tmp"
  cat "$tmp" > "$file"
}
