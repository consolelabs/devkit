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

# The template: r on feat/x two commits ahead of main, other on main, both with the bare o.git as origin.
B="$T/tpl"; mkdir -p "$B"
git init -q --bare -b main "$B/o.git"; git init -q -b main "$B/r"; ident "$B/r"
mkdir -p "$B/r/docs/verification" "$B/r/sub"; echo '# V' > "$B/r/docs/verification/README.md"; echo n > "$B/r/NOTES.md"; echo s > "$B/r/sub/f"; echo a > "$B/r/sub/a"
git -C "$B/r" add -A; git -C "$B/r" commit -qm init
git -C "$B/o.git" fetch -q "$B/r" main:main
git clone -q "$B/o.git" "$B/other"; ident "$B/other"
git -C "$B/r" switch -q -c feat/x; for i in 1 2; do echo "$i" >> "$B/r/NOTES.md"; git -C "$B/r" commit -qam "docs: $i"; done
git -C "$B/r" remote add origin "$B/o.git"; git -C "$B/r" fetch -q; git -C "$B/r" remote set-head origin main

push_copy() {   # push_copy <dir> <feat|main>
  cp -R "$B" "$1"
  git -C "$1/r" remote set-url origin "$1/o.git"; git -C "$1/other" remote set-url origin "$1/o.git"
  [ "$2" = feat ] || git -C "$1/r" switch -q main
}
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
mkdir -p "$T/push"; split "$FX/push.txt" "$T/push"
workers push_worker
mkdir -p "$T/status"; split "$FX/status.txt" "$T/status"
workers merge_worker status
all_ran "$FX/push.txt" "$FX/status.txt"
finish
