function esc(s) {
  gsub(/\\/, "\\\\", s)
  gsub(/"/, "\\\"", s)
  gsub(/\t/, " ", s)
  gsub(/\r/, " ", s)
  gsub(/\n/, "\\n", s)
  return s
}
BEGIN { FS = "\t"; nres = 0 }
FILENAME == ARGV[1] {
  id = $1; st = $2; det = $3
  if (++cnt[id] > 1) rows[id] = rows[id] ","
  rows[id] = rows[id] sprintf("{\"status\": \"%s\", \"detail\": \"%s\"}", esc(st), esc(det))
  next
}
FILENAME == ARGV[2] {
  ids[++nres] = $1
  st[$1] = $2; nm[$1] = $3; sm[$1] = $4
  next
}
END {
  printf "{\n"
  printf "  \"pack\": \"%s\",\n", esc(pack)
  printf "  \"version\": \"%s\",\n", esc(ver)
  printf "  \"target\": \"%s\",\n", esc(target)
  printf "  \"root\": \"%s\",\n", esc(root)
  printf "  \"skills_dir\": \"%s\",\n", esc(sdir)
  printf "  \"instruction_file\": \"%s\",\n", esc(ifile)
  printf "  \"result\": \"%s\",\n", esc(result)
  printf "  \"exit_code\": %d,\n", code
  printf "  \"checks\": [\n"
  for (i = 1; i <= nres; i++) {
    id = ids[i]
    printf "    {\"id\": %d, \"name\": \"%s\", \"status\": \"%s\", \"summary\": \"%s\", \"rows\": [%s]}",
      id, esc(nm[id]), esc(st[id]), esc(sm[id]), rows[id]
    if (i < nres) printf ","
    printf "\n"
  }
  printf "  ]\n"
  printf "}\n"
}
