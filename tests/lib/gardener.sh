# shellcheck shell=bash
# gardener.sh -- the shared frame of the gardener lints (tests/test-agent-text-links.sh and its
# five siblings). Sourced, never run. The suite defines `lint <root>`: exit 0 when the tree is
# clean, non-zero with one reason per line. `gardener_start "$@"` then gives it two modes:
#   bash tests/test-<name>.sh <root>   lint that one tree and exit with its verdict
#   bash tests/test-<name>.sh          lint the kit, then run the suite's negative controls
KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "ok - $1"; }
no() { FAIL=$((FAIL + 1)); echo "NOT ok - $1"; }

gardener_start() {
  if [ $# -gt 0 ]; then lint "$1"; exit; fi
  T="$(mktemp -d "${TMPDIR:-/tmp}/gardener.XXXXXX")" || exit 1
  trap 'rm -rf "$T"' EXIT
  if lint "$KIT_DIR"; then ok "the kit tree is clean"; else no "the kit tree is clean"; fi
}

fixture() { # <path>... -> $T/tree, a fresh copy of only those kit paths
  local p
  rm -rf "${T:?}/tree"
  for p in "$@"; do
    mkdir -p "$T/tree/$(dirname "$p")"
    cp -R "$KIT_DIR/$p" "$T/tree/$p"
  done
}

expect_clean() { # <label>: without this a red control could be red for the fixture's own fault
  local out
  if out="$(lint "$T/tree" 2>&1)"; then ok "$1"; else no "$1"; printf '%s\n' "$out"; fi
}

expect_red() { # <label> <reason>: the lint must exit non-zero AND name the reason
  local out rc
  out="$(lint "$T/tree" 2>&1)"; rc=$?
  case "$rc:$out" in
    0:*) no "$1 (exit 0)" ;;
    *"$2"*) ok "$1 (exit $rc: $2)" ;;
    *) no "$1 (wrong reason)"; printf '%s\n' "$out" ;;
  esac
}

gardener_finish() {
  printf '%s: %d passed, %d failed\n' "$(basename "$0")" "$PASS" "$FAIL"
  [ "$FAIL" -eq 0 ]
}

# descriptions <file>...: the raw single-line frontmatter description of each file that has one.
descriptions() {
  awk 'FNR == 1 { c = 0 } /^---$/ { c++; next }
       c == 1 && /^description:/ { sub(/^description:[ \t]*/, ""); print }' "$@"
}
