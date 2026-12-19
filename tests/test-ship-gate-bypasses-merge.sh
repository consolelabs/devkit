#!/usr/bin/env bash
# test-ship-gate-bypasses-merge.sh -- merges that skipped the proof check. hooks/ship-gate.sh must refuse every one.
# The push cases and the commit status writes are in tests/test-ship-gate-bypasses.sh.
#
# tests/fixtures/ship-gate-bypasses/merge.txt   `### <want> <branch> <name>`, then the command. @T is the fixture.
#                                               #PRE is run in the fixture repo first; #CWD is where the session sits.
#                                               want: block, pass, or open (an accepted risk, named in lib/gate/README.md).
#
# Run: bash tests/test-ship-gate-bypasses-merge.sh   (exit 0 = all green)
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd -P)"
# shellcheck source=tests/lib/ship-gate-bypasses.sh
source "$HERE/tests/lib/ship-gate-bypasses.sh"

# A remote, or gh itself, that never answers. Claude Code stops a hook after 30 seconds and then runs the command, so
# the gate must refuse before that.
printf '#!/bin/sh\nsleep 90\n' > "$T/bin/hung-ssh"; BIN="$T/bin"; mkdir -p "$BIN/hung"
printf '#!/bin/sh\ncase "$HUNG $1 $2" in "$1 $1 $2") sleep 90 ;; esac\nexec "%s" "$@"\n' "$BIN/gh" > "$BIN/hung/gh"; chmod +x "$BIN/hung-ssh" "$BIN/hung/gh"
hung() {   # hung <case id> <name> <command>, with the environment that hangs
  local s=$SECONDS p rc=none
  ( rc="$(hook "$R" "$3" "$T/$1.err")"; echo "$rc" > "$T/$1.rc" ) & p=$!
  while kill -0 "$p" 2>/dev/null && [ $((SECONDS - s)) -lt 29 ]; do sleep 0.2; done
  if kill -0 "$p" 2>/dev/null; then pkill -P "$p" 2>/dev/null; kill "$p" 2>/dev/null; else rc="$(cat "$T/$1.rc")"; fi
  [ -f "$T/$1.err" ] || : > "$T/$1.err"
  verdict "$1" block "merge: $2" "$rc" "$T/$1.err"
}
hung_cases() {
  local T="$T/never" R; mkdir -p "$T"; merge_fixture
  git -C "$R" remote set-url origin git@github.com:o/r.git
  GIT_SSH="$BIN/hung-ssh" hung mh1 "the remote never answers" "gh pr merge 13 --squash" &
  GIT_SSH="$BIN/hung-ssh" hung mh2 "the remote never answers, two merges" "gh pr merge 13 --squash && gh pr merge 12 --squash" &
  HUNG=pr PATH="$BIN/hung:$PATH" hung mh3 "gh pr view never answers" "gh pr merge 13 --squash" &
  HUNG=repo PATH="$BIN/hung:$PATH" GIT_SSH="$BIN/hung-ssh" hung mh4 "nothing answers, another repo is named" "gh pr merge 13 -R foo/bar --squash" &
  wait
}

mkdir -p "$T/merge"; split "$FX/merge.txt" "$T/merge"
hung_cases &   # they mostly wait, so they run beside the workers, which wait for them too
workers merge_worker merge
all_ran "$FX/merge.txt"
merge_fixture

# Another PR lands on main with its own proof, and PR 12 takes that main in. This clone has not fetched since, so its
# origin/main is old and the other proof looks like part of PR 12.
git clone -q "$T/mo.git" "$T/up"; ident "$T/up"
git -C "$T/up" fetch -q "$R" feat/proven feat/bad:bad
git -C "$T/up" merge -q --ff-only "$(sha feat/proven)"; git -C "$T/mo.git" fetch -q "$T/up" main:main
git -C "$T/up" switch -q bad; git -C "$T/up" mv lib/app.sh lib/bad.sh; git -C "$T/up" commit -qam 'feat: bad'
git -C "$T/up" merge -q -X theirs --no-edit main; git -C "$T/mo.git" fetch -q "$T/up" bad:bad
pr 12 feat/bad "$(git -C "$T/up" rev-parse HEAD)"; git -C "$R" switch -q feat/doc
old="$(sha origin/main)"; rc="$(hook "$R" "gh pr merge 12 --squash" "$T/err")"
verdict ms1 block "merge: another PR's proof behind an old origin/main" "$rc" "$T/err"
grep -q 'no committed proof' "$T/err"; verdict ms2 pass "merge: ... and the reason is the missing proof" "$?" "$T/err"
rc=0; [ "$(sha origin/main)" != "$old" ] || rc=1
verdict ms3 pass "merge: ... read from the fetched default branch" "$rc" "$T/err"

finish
