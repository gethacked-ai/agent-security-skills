# Flatten the manifest's skill list into one record per skill.
#
# Input: the flattened manifest produced by lib/json.awk
#        ("path<TAB>type<TAB>value", one line per JSON value).
# Output: one tab separated record per skill, in manifest order:
#        name <TAB> version <TAB> dir <TAB> source <TAB> description
#
# An empty value is written as "-" so that a record never loses a field when
# it is split on tabs: the shell reads it with a plain "read" and every field
# keeps its place.
#
# The list stops at the first skill without a name, exactly like the
# per-field accessor this replaces.

BEGIN { FS = "\t"; OFS = "\t"; last = -1 }

{
  path = $1
  if (path !~ /^skills\[[0-9]+\]\.[a-z]+$/) next
  dot = index(path, ".")
  # "skills[0].name": the index starts after "skills[" and ends before "]".
  idx = substr(path, 8, dot - 9) + 0
  field = substr(path, dot + 1)
  value = $3
  if (value == "") value = "-"
  if (field == "name") { NAME[idx] = value; if (idx > last) last = idx }
  else if (field == "version") VERSION[idx] = value
  else if (field == "dir") DIR[idx] = value
  else if (field == "source") SOURCE[idx] = value
  else if (field == "description") DESCRIPTION[idx] = value
}

END {
  for (i = 0; i <= last; i++) {
    if (NAME[i] == "") break
    print NAME[i], \
          (VERSION[i] == "" ? "-" : VERSION[i]), \
          (DIR[i] == "" ? "-" : DIR[i]), \
          (SOURCE[i] == "" ? "-" : SOURCE[i]), \
          (DESCRIPTION[i] == "" ? "-" : DESCRIPTION[i])
  }
}
