# Minimal strict JSON reader. Emits "path \t type \t value" per value.
# Object member paths are "a.b"; array element paths are "a[0]".
function fail(msg) { print "json: " msg > "/dev/stderr"; BAD = 1; exit 1 }
function skip_ws(   c) {
  while (P <= LEN) {
    c = substr(S, P, 1)
    if (c == " " || c == "\t" || c == "\n" || c == "\r") P++
    else break
  }
}
function parse_string(   out, c, e) {
  P++; out = ""
  while (P <= LEN) {
    c = substr(S, P, 1)
    if (c == "\\") {
      e = substr(S, P + 1, 1)
      if (e == "n") out = out "\n"
      else if (e == "t") out = out "\t"
      else if (e == "r") out = out "\r"
      else if (e == "b") out = out "\b"
      else if (e == "f") out = out "\f"
      else if (e == "u") { out = out substr(S, P + 1, 5); P += 5 }
      else if (e == "\"" || e == "\\" || e == "/") out = out e
      else fail("bad escape at offset " P)
      P += 2
      continue
    }
    if (c == "\"") { P++; return out }
    out = out c
    P++
  }
  fail("unterminated string")
}
function emit(p, t, v) { N++; PV[N] = p; TV[N] = t; VV[N] = v }
function parse_value(path,   c, start, tok) {
  skip_ws()
  c = substr(S, P, 1)
  if (c == "{") { parse_object(path); return }
  if (c == "[") { parse_array(path); return }
  if (c == "\"") { emit(path, "s", parse_string()); return }
  start = P
  while (P <= LEN) {
    c = substr(S, P, 1)
    if (index(",]}", c) > 0) break
    if (c == " " || c == "\t" || c == "\n" || c == "\r") break
    P++
  }
  tok = substr(S, start, P - start)
  if (tok == "") fail("unexpected character at offset " P)
  if (tok == "true" || tok == "false") { emit(path, "b", tok); return }
  if (tok == "null") { emit(path, "z", ""); return }
  if (tok ~ /^-?(0|[1-9][0-9]*)([.][0-9]+)?([eE][-+]?[0-9]+)?$/) { emit(path, "n", tok); return }
  fail("bad token '" tok "' at offset " start)
}
function parse_object(path,   key, c, childpath) {
  P++; emit(path, "o", "")
  skip_ws()
  if (substr(S, P, 1) == "}") { P++; return }
  while (1) {
    skip_ws()
    if (substr(S, P, 1) != "\"") fail("expected object key at offset " P)
    key = parse_string()
    skip_ws()
    if (substr(S, P, 1) != ":") fail("expected ':' at offset " P)
    P++
    childpath = (path == "" ? key : path "." key)
    parse_value(childpath)
    skip_ws()
    c = substr(S, P, 1)
    if (c == ",") { P++; continue }
    if (c == "}") { P++; return }
    fail("expected ',' or '}' at offset " P)
  }
}
function parse_array(path,   idx, c, childpath) {
  P++; emit(path, "a", "")
  idx = -1
  skip_ws()
  if (substr(S, P, 1) == "]") { P++; return }
  while (1) {
    idx++
    childpath = path "[" idx "]"
    parse_value(childpath)
    skip_ws()
    c = substr(S, P, 1)
    if (c == ",") { P++; continue }
    if (c == "]") { P++; return }
    fail("expected ',' or ']' at offset " P)
  }
}
{ BUF = BUF $0 "\n" }
END {
  if (BAD) exit 1
  S = BUF; LEN = length(S); P = 1
  if (LEN == 0) fail("empty document")
  skip_ws()
  if (substr(S, P, 1) != "{") fail("top level value is not an object")
  parse_value("")
  skip_ws()
  if (P <= LEN) fail("trailing data at offset " P)
  for (i = 1; i <= N; i++) {
    v = VV[i]
    if (v != "") { gsub(/\t/, " ", v); gsub(/\n/, " ", v); gsub(/\r/, " ", v) }
    printf "%s\t%s\t%s\n", PV[i], TV[i], v
  }
}
