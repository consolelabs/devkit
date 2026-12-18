#!/usr/bin/env bash
# test-suite-tmp.sh -- tests/lib/suite-tmp.sh: a suite that leaks temp files into $TMPDIR loses them
# when the suite ends, the leak is named in RUN_ALL_LEAK_LOG, and (macOS) a bare `mktemp` lands in
# the scratch dir too. Negative control: without suite_tmp_begin the same leak survives.
set -uo pipefail
KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

pass=0; fail=0
ok() { pass=$((pass + 1)); echo "ok   $1"; }
no() { fail=$((fail + 1)); echo "FAIL $1"; }

ROOT="$(mktemp -d "${TMPDIR:-/tmp}/kit-suite-tmp.XXXXXX")" || exit 1
trap 'rm -rf "$ROOT"' EXIT
LEAKY="$ROOT/leaky.sh"
cat >"$LEAKY" <<'EOF'
#!/usr/bin/env bash
mktemp -d "${TMPDIR:-/tmp}/leak-named.XXXXXX" >/dev/null
mktemp -d >"$1.bare"
EOF

# 1. begin/end around a leaking suite
(
  OUTER="$ROOT/outer"; mkdir -p "$OUTER"
  export RUN_ALL_LEAK_LOG="$ROOT/leaks.log"
  # shellcheck source=lib/suite-tmp.sh
  . "$KIT_DIR/tests/lib/suite-tmp.sh"
  suite_tmp_begin "$OUTER" test-fake
  [ -d "$SUITE_TMP" ] && [ "$TMPDIR" = "$SUITE_TMP" ] && echo "scratch-set" >"$ROOT/r1"
  bash "$LEAKY" "$ROOT/b1"
  bare="$(cat "$ROOT/b1.bare")"
  case "$bare" in "$SUITE_TMP"/*) echo "bare-in-scratch" >"$ROOT/r2" ;; esac
  echo "$SUITE_TMP" >"$ROOT/scratch-path"
  suite_tmp_end test-fake
  [ ! -e "$(cat "$ROOT/scratch-path")" ] && echo "removed" >"$ROOT/r3"
)
[ "$(cat "$ROOT/r1" 2>/dev/null)" = "scratch-set" ] && ok "begin makes a private scratch dir and points TMPDIR at it" || no "begin did not set TMPDIR to a scratch dir"
[ "$(cat "$ROOT/r2" 2>/dev/null)" = "bare-in-scratch" ] && ok "a bare mktemp lands in the scratch dir" || no "a bare mktemp escaped the scratch dir"
[ "$(cat "$ROOT/r3" 2>/dev/null)" = "removed" ] && ok "end removes the scratch dir with the leftovers in it" || no "the scratch dir survived suite_tmp_end"
grep -q '^test-fake	2	' "$ROOT/leaks.log" 2>/dev/null && grep -q 'leak-named\*1' "$ROOT/leaks.log" && ok "RUN_ALL_LEAK_LOG names the suite, the count and the leaked name" || no "the leak log line is missing or wrong: $(cat "$ROOT/leaks.log" 2>/dev/null)"

# 2. a clean suite writes no log line
(
  export RUN_ALL_LEAK_LOG="$ROOT/clean.log"
  . "$KIT_DIR/tests/lib/suite-tmp.sh"
  suite_tmp_begin "$ROOT/outer" test-clean
  suite_tmp_end test-clean
)
[ ! -s "$ROOT/clean.log" ] && ok "a suite that leaves nothing adds no log line" || no "a clean suite was logged"

# 3. negative control: no begin, the same leak survives in TMPDIR
NC="$ROOT/nc"; mkdir -p "$NC"
TMPDIR="$NC" bash "$LEAKY" "$ROOT/b2"
[ -n "$(ls -A "$NC")" ] && ok "negative control: without suite_tmp_begin the leaked dir is still there" || no "negative control did not leak, so the test proves nothing"
# The bare mktemp of the control may have gone to the host temp dir (macOS ignores TMPDIR): remove it.
bare2="$(cat "$ROOT/b2.bare" 2>/dev/null)"
[ -n "$bare2" ] && [ -d "$bare2" ] && rmdir "$bare2"

echo "test-suite-tmp: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
