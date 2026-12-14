#!/usr/bin/env bash
# runner: relays every tests/test-ceremony-fits-diff-<part>.sh suite.
# tests/run-all.sh skips files carrying this header, so each suite runs once; under
# --changed a pick that names THIS file expands to the runner-suites list below.
# runner-suites: floor workflow mutations-core mutations-review
#
# test-ceremony-fits-diff.sh -- the ceremony a diff owes follows what the diff changes,
# split into parallel sub-suites.
# The monolith's `bash tests/test-ceremony-fits-diff.sh [case ...]` invocation stays live:
# no args runs all 4 sub-suites in parallel; named cases dispatch to their owning sub-suite.
# Shared harness and fixtures live in tests/lib/ceremony-fits-diff-stub.sh.

set -uo pipefail
KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SUITES="$(sed -n 's/^# runner-suites: //p' "${BASH_SOURCE[0]}")"

if [ "$#" -gt 0 ]; then
  RC=0
  for c in "$@"; do
    if [ "$c" = "rule-a-checks-are-load-bearing" ]; then
      bash "$KIT_DIR/tests/test-ceremony-fits-diff-mutations-core.sh" || RC=1
      bash "$KIT_DIR/tests/test-ceremony-fits-diff-mutations-review.sh" || RC=1
      continue
    fi
    fn="case_${c//-/_}"
    owner=""
    for _p in $SUITES; do
      f="$KIT_DIR/tests/test-ceremony-fits-diff-$_p.sh"
      if grep -qE "^${fn}\(\)" "$f" 2>/dev/null; then
        owner="$f"
        break
      fi
    done
    if [ -n "$owner" ]; then
      bash "$owner" "$c" || RC=1
    else
      echo "FAIL $c: no such case"
      RC=1
    fi
  done
  exit "$RC"
fi

JOBS="${CEREMONY_JOBS:-4}"
OUT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/test-ceremony-fits-diff.XXXXXX")" || exit 1
export OUT_DIR
trap 'rm -rf "$OUT_DIR"' EXIT

for _p in $SUITES; do printf '%s\n' "$KIT_DIR/tests/test-ceremony-fits-diff-$_p.sh"; done \
  | xargs -n1 -P "$JOBS" bash -c \
  'n="$(basename "$1")"; bash "$1" >"$OUT_DIR/$n.out" 2>&1; echo $? >"$OUT_DIR/$n.rc"' _ >/dev/null

RC=0
for _p in $SUITES; do
  n="test-ceremony-fits-diff-$_p.sh"
  cat "$OUT_DIR/$n.out" 2>/dev/null || true
  rc="$(cat "$OUT_DIR/$n.rc" 2>/dev/null || echo 1)"
  [ "$rc" -eq 0 ] || RC=1
done
exit "$RC"
