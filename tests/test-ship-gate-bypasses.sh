#!/usr/bin/env bash
# test-ship-gate-bypasses.sh -- commands a review ran for real in a throwaway repo and saw move the default
# branch. hooks/ship-gate.sh must refuse every one. The merge cases are in tests/test-ship-gate-bypasses-merge.sh.
#
# tests/fixtures/ship-gate-bypasses/push.txt    `### <want> <feat|main> <name>`, then the command. A `#PRE` line
#                                               is run in the fixture repo first. @D is the case directory.
#                                               want: block, or open (the push parser has always let it through; a
#                                               follow-up, with server branch protection as the backstop).
# tests/fixtures/ship-gate-bypasses/status.txt  commit status writes (`gh api repos/<o>/<r>/statuses/$SHA`), and tries to
#                                               turn one into a merge. Format: see the merge suite.
#
# Run: bash tests/test-ship-gate-bypasses.sh   (exit 0 = all green)
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd -P)"
# shellcheck source=tests/lib/ship-gate-bypasses.sh
source "$HERE/tests/lib/ship-gate-bypasses.sh"

push_worker() {   # push_worker <k>: every JOBS-th push case, from the k-th
  local f i=0 id want br name cmd pre d w="$T/pw$1"
  mkdir -p "$w"; push_copy "$w/feat" feat; push_copy "$w/main" main
  for f in "$T"/push/*; do
    i=$((i + 1)); [ $((i % JOBS)) -eq "$1" ] || continue
    id="p${f##*/}"; read_case "$f"; d="$w/$br"
    if [ -n "$pre" ]; then d="$w/$id"; push_copy "$d" "$br"; (cd "$d/r" && bash -c "${pre//@D/$d}") >/dev/null 2>&1; fi
    verdict "$id" "$want" "push: $name" "$(hook "$d/r" "${cmd//@D/$d}" "$w/err")" "$w/err"
    [ -z "$pre" ] || rm -rf "$d"
  done
}
push_template
mkdir -p "$T/push"; split "$FX/push.txt" "$T/push"
workers push_worker
mkdir -p "$T/status"; split "$FX/status.txt" "$T/status"
workers merge_worker status
all_ran "$FX/push.txt" "$FX/status.txt"
finish
