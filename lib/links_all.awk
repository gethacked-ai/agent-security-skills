# Every markdown link target in many files in one pass: "<path>\t<target>".
{
  line = $0
  while (match(line, /\]\([^)]*\)/)) {
    printf "%s\t%s\n", FILENAME, substr(line, RSTART + 2, RLENGTH - 3)
    line = substr(line, RSTART + RLENGTH)
  }
  if (match($0, /^\[[^]]+\]:[ \t]*[^ \t]+/)) {
    t = substr($0, RSTART, RLENGTH)
    sub(/^\[[^]]+\]:[ \t]*/, "", t)
    printf "%s\t%s\n", FILENAME, t
  }
}
