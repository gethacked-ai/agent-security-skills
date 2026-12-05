# Shared helpers for the pack's verifier.
#
# Sourced, never executed. The helpers append to the results and detail
# tables the verifier builds in its scratch directory.

# res_add <id> <status> <name> <summary>
res_add() { local s="${4//$'\t'/ }"; printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$s" >> "$RESULTS"; }

# row_add <id> <status> <detail>
row_add() { local s="${3//$'\t'/ }"; printf '%s\t%s\t%s\n' "$1" "$2" "$s" >> "$ROWS"; }

# abspath <path> <base> -> absolute path (no existence requirement)
abspath() {
  case "$1" in
    "~/"*) printf '%s\n' "${HOME_DIR:-~}/${1#\~/}" ;;
    /*)    printf '%s\n' "$1" ;;
    *)     printf '%s\n' "$2/$1" ;;
  esac
}
