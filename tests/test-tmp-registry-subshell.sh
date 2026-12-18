#!/usr/bin/env bash
# always: no test helper registers a temp dir in an array AND prints it back.
# scans: tests/
# test-tmp-registry-subshell.sh -- a helper `_mk() { d="$(mktemp -d ...)"; TMPS+=("$d"); printf '%s' "$d"; }`
# is always called as `d="$(_mk)"`. The command substitution is a subshell, so the `TMPS+=` never
# reaches the parent shell, the EXIT trap walks an empty array and every fixture dir stays in
# $TMPDIR. One suite leaked 32 copies of lib/ (21 MB each) per run, 14 GB over a week on the Mini.
# The fix pattern: make ONE root in the main shell (TMPROOT), have the helper mktemp under it, and
# let the trap remove the root.
#
# R1  no line in tests/ holds both `TMPS+=(` and `printf` (the register-and-print helper).
# Includes a planted negative control: the same scan must flag a fixture that has the idiom.
set -uo pipefail
KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
pass() { echo "  PASS $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL $1" >&2; FAIL=$((FAIL+1)); }

# scan_dir <dir>: print "file:line" for each register-and-print helper.
scan_dir() {
  grep -rnE 'TMPS\+=\(.*printf' --include='*.sh' "$1" 2>/dev/null \
    | grep -v 'test-tmp-registry-subshell.sh' | cut -d: -f1,2
}

hits="$(scan_dir "$KIT_DIR/tests")"
if [ -z "$hits" ]; then pass "R1: no tests/ helper registers a temp dir inside a command substitution"
else fail "R1: register-and-print helper (its TMPS+= is lost in the subshell, so the dir leaks):"; printf '    %s\n' $hits >&2; fi

# Negative control: a planted fixture with the idiom must be flagged.
NC="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
trap 'rm -rf "$NC"' EXIT
printf '%s\n' '_mk() { local d; d="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || return 1; TMPS+=("$d"); printf '"'"'%s'"'"' "$d"; }' > "$NC/planted.sh"
if [ -n "$(scan_dir "$NC")" ]; then pass "NC: the planted idiom is flagged"; else fail "NC: the planted idiom was NOT flagged (scan is blind)"; fi
printf '%s\n' '_mk() { local d; d="$(mktemp -d "$TMPROOT/kit.XXXXXX")" || return 1; printf '"'"'%s'"'"' "$d"; }' > "$NC/fixed.sh"
rm -f "$NC/planted.sh"
if [ -z "$(scan_dir "$NC")" ]; then pass "NC: the rooted helper is not flagged"; else fail "NC: the rooted helper was flagged"; fi

echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
