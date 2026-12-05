# Shared helpers for the pack's verifier.
#
# Sourced, never executed. The helpers append to the results and detail
# tables the verifier builds in its scratch directory.
#
# The path model (absolute path detection, the canonical form a path is
# compared and printed in) lives in lib/pack-common.sh so the installer and
# the verifier agree on one spelling of a location.

PACK_VERIFY_LIB_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=lib/pack-common.sh
. "$PACK_VERIFY_LIB_DIR/pack-common.sh"

# res_add <id> <status> <name> <summary>
res_add() { local s="${4//$'\t'/ }"; printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$s" >> "$RESULTS"; }

# row_add <id> <status> <detail>
row_add() { local s="${3//$'\t'/ }"; printf '%s\t%s\t%s\n' "$1" "$2" "$s" >> "$ROWS"; }

# abspath <path> <base> -> absolute path (no existence requirement)
#
# A path is absolute when it starts with "/", when it carries a Windows drive
# letter ("C:/Users/x", "C:\Users\x") or when it is a UNC path
# ("\\server\share"). An absolute path is used as given; a relative one is
# joined to the base. The result is canonical, so a path given in one
# dialect and a path built from a base in another name the same place.
abspath() {
  local p="$1" base="$2"
  case "$p" in
    "~/"*) printf '%s\n' "$(canonical_path "${HOME_DIR:-~}/${p#\~/}")" ;;
    *)
      if pack_path_is_absolute "$p"; then
        printf '%s\n' "$(canonical_path "$p")"
      else
        printf '%s\n' "$(canonical_path "$base/$p")"
      fi
      ;;
  esac
}
