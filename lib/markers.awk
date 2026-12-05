# Count pack markers in many files in one pass.
# Usage: awk -f markers.awk -v bm=... -v em=... -v vm=... file1 file2 ...
# Output: "<path>\t<begin>\t<end>\t<version>\t<begin line>\t<end line>"
function emit() { printf "%s\t%d\t%d\t%d\t%d\t%d\n", prev, cb, ce, cv, lb, le }
FNR == 1 { if (prev != "") emit(); prev = FILENAME; cb = 0; ce = 0; cv = 0; lb = 0; le = 0 }
{
  t = $0
  while ((i = index(t, bm)) > 0) { cb++; if (!lb) lb = FNR; t = substr(t, i + length(bm)) }
  t = $0
  while ((i = index(t, em)) > 0) { ce++; if (!le) le = FNR; t = substr(t, i + length(em)) }
  t = $0
  while ((i = index(t, vm)) > 0) { cv++; t = substr(t, i + length(vm)) }
}
END { if (prev != "") emit() }
