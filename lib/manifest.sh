# Manifest access for the pack's shell scripts.
#
# Sourced, never executed. The flat manifest is "path<TAB>type<TAB>value",
# one line per JSON value, produced by lib/json.awk. Object member paths are
# "a.b"; array element paths are "a[0]".
#
# The pack ships one JSON reader for every script, so the installer, the
# uninstaller and the verifier cannot drift into disagreeing about what the
# manifest says.

# manifest_flatten <json-file> -> stdout
manifest_flatten() {
  awk -f "$LIB_DIR/json.awk" "$1"
}

# jget <flat-file> <path> -> value on stdout (empty when absent)
jget() {
  awk -F'\t' -v want="$2" '$1==want {print $3; found=1} END{exit (found?0:1)}' "$1" 2>/dev/null || true
}

# jget_all <flat-file> <path-prefix> -> "<path><TAB><value>" per match
jget_all() {
  awk -F'\t' -v pre="$2" 'index($1,pre)==1 && length($1)>length(pre) {print $1 "\t" $3}' "$1"
}

# skills_table <flat-file> -> one record per skill, tab separated:
#   name <TAB> version <TAB> dir <TAB> source <TAB> description
# An empty field is written as "-". The whole list is produced by one pass
# over the flattened manifest, so a caller reads every skill from this single
# table instead of spawning a reader per skill and per field.
skills_table() {
  awk -f "$LIB_DIR/skills.awk" "$1"
}
