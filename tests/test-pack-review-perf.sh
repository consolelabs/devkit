#!/usr/bin/env bash
# test-pack-review-perf.sh -- pack-review.sh pack assembly under a simulated network: the local-git
# fast path and the parallel remote path build the same pack, read files in bounded time and in
# few calls, survive a dead connection, and leave no Claude project dirs behind.
# A fake gh answers from a real git repo after PERF_RTT seconds per call.
# modules under test: lib/review/pack-review.sh
set -uo pipefail
KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$KIT_DIR/lib/review/pack-review.sh"
source "$KIT_DIR/tests/lib/perf-world.sh"

T="$(mktemp -d "${TMPDIR:-/tmp}/kit-perf.XXXXXX")" || exit 1
T="$(cd "$T" && pwd -P)"
trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
mkdir "$T/tmp"; export TMPDIR="$T/tmp"
export FX="$T/fx"; mkdir -p "$FX"
perf_env "$T"
perf_install_agents "$T/bin"
unset REVIEW_POLICY_FILE PACK_REVIEW_REPO_DIR
export KIT_CONFIG_OPERATOR="$T/no-operator-config" PERF_RTT=0.15 CLAUDE_CONFIG_DIR="$T/claude"
mkdir -p "$CLAUDE_CONFIG_DIR/projects"

PASS=0 FAIL=0
check() {
  local label="$1"; shift
  if "$@"; then PASS=$((PASS + 1)); printf '  PASS  %s\n' "$label"
  else FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$label"; fi
}
has() { grep -qF -- "$2" "$1"; }
hasnt() { ! grep -qF -- "$2" "$1"; }
lt() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a < b) }'; }
# pack <cwd> <args...>: run the review from <cwd>; the pack lands in $FX/prompt.a, seconds in $SECS
pack() {
  local cwd="$1" t0; shift
  rm -f "$FX"/prompt.* ; : > "$PERF_LOG"; t0="$(perf_now)"
  (cd "$cwd" && bash "$SCRIPT" 'o/r#1' "$@" > "$T/out" 2> "$T/err"); RC=$?
  SECS="$(awk -v a="$t0" -v b="$(perf_now)" 'BEGIN { printf "%.2f", b - a }')"
}
contents_calls() { perf_count '/contents/'; }
# the most contents reads in flight at once: no clock, so a busy host cannot fail it
peak() { awk '/\/contents\//{n++} /^contents-end/{n--} n>m{m=n} END{print m+0}' "$PERF_LOG"; }

perf_build_pr "$T/p10" 10
PR10="$T/p10/pr"; H10="$PERF_HEAD"; M10="$PERF_MB"
use_pr10() { export PERF_PR_ORIGIN="$PR10" PERF_MB="$M10" PERF_HEAD="$H10"; }

echo "=== local checkout: no contents calls ==="
pack "$PR10"
check "local: APPROVE exits 0" test "$RC" -eq 0
check "local: the checkout is named on stderr" has "$T/err" "reading diff and files from the local checkout"
check "local: zero contents calls" test "$(contents_calls)" -eq 0
check "local: zero compare calls" test "$(perf_count '/compare/')" -eq 0
cp "$FX/prompt.a" "$T/pack.local"
pack "$PR10" --repo-dir "$PR10"
check "--repo-dir: same pack as the current directory" cmp -s "$FX/prompt.a" "$T/pack.local"
pack "$T" --repo-dir "$PR10"
check "--repo-dir from another directory: local path" has "$T/err" "local checkout"
check "--repo-dir: same pack again" cmp -s "$FX/prompt.a" "$T/pack.local"
PACK_REVIEW_REPO_DIR="$PR10" pack "$T"
check "PACK_REVIEW_REPO_DIR works like --repo-dir" has "$T/err" "local checkout"

echo "=== remote: parallel reads, same pack ==="
pack "$T"
REMOTE_PEAK="$(peak)"; REMOTE_CONTENTS="$(contents_calls)"
check "remote: APPROVE exits 0" test "$RC" -eq 0
check "remote: no local checkout used" hasnt "$T/err" "local checkout"
check "remote: one contents call per file and cited doc" test "$REMOTE_CONTENTS" -eq 12
check "remote pack equals the local pack byte for byte" cmp -s "$FX/prompt.a" "$T/pack.local"
check "the pack has the diff" has "$FX/prompt.a" "+changed by the PR"
check "the pack has a full file at head" has "$FX/prompt.a" "===== FILE src/n1.txt (at head) ====="
check "the pack has the cited doc" has "$FX/prompt.a" "SPEC-DOC-CONTENT"
check "the binary file is listed" has "$FX/prompt.a" "- src/blob.bin (binary)"
check "the deleted file is listed" has "$FX/prompt.a" "- src/gone.txt (deleted)"
# check overlap from the call log rather than wall-clock timing
check "remote: the contents reads overlap" test "$REMOTE_PEAK" -ge 2
PACK_REVIEW_JOBS=2 pack "$T"
check "PACK_REVIEW_JOBS=2 (low concurrency) builds the same pack" cmp -s "$FX/prompt.a" "$T/pack.local"
pack "$T" --sha "${H10:0:10}"
check "a short --sha goes through the API and builds the same pack" cmp -s "$FX/prompt.a" "$T/pack.local"

echo "=== a checkout that cannot prove the range is not used ==="
NOBASE="$T/nobase"; git init -q -b main "$NOBASE"
pack "$NOBASE"
check "an unrelated checkout falls back to the remote path" test "$RC" -eq 0 -a "$(contents_calls)" -eq 12
git clone -q --depth 1 "file://$PR10" "$T/shallow" 2>/dev/null
pack "$T/shallow"
check "a shallow checkout falls back to the remote path" hasnt "$T/err" "local checkout"
check "the shallow fallback builds the same pack" cmp -s "$FX/prompt.a" "$T/pack.local"

echo "=== a big PR ==="
perf_build_pr "$T/p40" 40
pack "$T/p40/pr"
check "40 files local: no contents calls" test "$(contents_calls)" -eq 0
cp "$FX/prompt.a" "$T/pack40.local"
pack "$T"
check "40 files remote: same pack as local" cmp -s "$FX/prompt.a" "$T/pack40.local"
check "40 files remote: the reads overlap, at most 16 at once" test "$(peak)" -ge 2 -a "$(peak)" -le 16

use_pr10
echo "=== a dead connection ==="
PERF_PACK_FAIL=hang PERF_HANG_SECS=12 PACK_REVIEW_GH_TIMEOUT=2 pack "$T"
check "hung contents reads do not hang the review" lt "$SECS" 9
check "the review still completes" test "$RC" -eq 0
check "the files that could not be read are listed, not dropped" has "$FX/prompt.a" "- src/n1.txt (not readable)"
check "the diff is still whole" has "$FX/prompt.a" "+changed by the PR"
PERF_PACK_FAIL=error pack "$T"
check "HTTP 500 on contents lists the files as unreadable" has "$FX/prompt.a" "- src/n1.txt (not readable)"
PERF_PACK_FAIL=error pack "$PR10"
check "the local checkout does not need the contents API" hasnt "$FX/prompt.a" "(not readable)"
PERF_PACK_FAIL_COMPARE=1 pack "$T"
check "HTTP 500 on compare exits 2 with no pack" test "$RC" -eq 2 -a ! -e "$FX/prompt.a"
check "the compare failure is named" has "$T/err" "cannot resolve merge base"
PERF_PACK_FAIL_COMPARE=1 pack "$PR10"
check "the local checkout does not need the compare API" test "$RC" -eq 0

echo "=== the worktree's own attributes and config do not reach the pack ==="
printf '*.txt -diff\n' > "$PR10/.gitattributes"
pack "$PR10"
rm -f "$PR10/.gitattributes"
check "a dirty .gitattributes hides nothing: same pack" cmp -s "$FX/prompt.a" "$T/pack.local"
mkdir -p "$PR10/.git/info"
printf '*.txt -diff\n' > "$PR10/.git/info/attributes"
pack "$PR10"
rm -f "$PR10/.git/info/attributes"
check ".git/info/attributes hides nothing: same pack" cmp -s "$FX/prompt.a" "$T/pack.local"
git -C "$PR10" config remote.origin.promisor true
pack "$PR10"
git -C "$PR10" config --unset remote.origin.promisor
check "a partial clone falls back to the remote path" hasnt "$T/err" "local checkout"
check "the partial-clone fallback builds the same pack" cmp -s "$FX/prompt.a" "$T/pack.local"
git -C "$PR10" branch "${H10:0:10}" "$M10"
pack "$PR10" --sha "${H10:0:10}"
git -C "$PR10" branch -D "${H10:0:10}" >/dev/null
check "a branch named like a short --sha does not hijack the local path" cmp -s "$FX/prompt.a" "$T/pack.local"

echo "=== cleanup leaves finished reads alone ==="
(cd "$T" && bash -x "$SCRIPT" 'o/r#1' > "$T/out" 2> "$T/trace")
check "no KILL goes to the pid of a finished read" hasnt "$T/trace" "+ kill -KILL"

echo "=== no Claude project dirs left behind ==="
SID_A=0b0e1c5e-7a9b-4c1d-8e2f-00000000000a
NEIGHBOR="$CLAUDE_CONFIG_DIR/projects/-tmp-pack-review-NEIGHB-a-empty"; mkdir -p "$NEIGHBOR"
before="$(find "$CLAUDE_CONFIG_DIR/projects" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')"
FAKE_CLAUDE_FLAG=1 pack "$PR10" --role claude_light
check "claude with the flag: exit 0" test "$RC" -eq 0
check "claude with the flag: the session id is still reported" has "$T/err" "reviewer session $SID_A"
check "claude with the flag: no project dir is filed" test "$(find "$CLAUDE_CONFIG_DIR/projects" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" -eq "$before"
FAKE_CLAUDE_FLAG=0 pack "$PR10" --role claude_light
check "claude without the flag: exit 0" test "$RC" -eq 0
check "claude without the flag: this run's dirs are removed" test "$(find "$CLAUDE_CONFIG_DIR/projects" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" -eq "$before"
check "a neighbour's dir is never touched" test -d "$NEIGHBOR"
FAKE_VERDICT=REQUEST_CHANGES FAKE_CLAUDE_RC=1 pack "$PR10" --role claude_light
check "a failed pass leaves no dir" test "$RC" -eq 2 -a "$(find "$CLAUDE_CONFIG_DIR/projects" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" -eq "$before"

echo "=== round 2 can resume the reviewer ==="
# kept: the saved sessions of every pack-review dir, one file name per line
kept() { find "$CLAUDE_CONFIG_DIR/projects" -mindepth 2 -maxdepth 2 -name '*.jsonl' -exec basename {} .jsonl \; | sort; }
kept_dirs() { find "$CLAUDE_CONFIG_DIR/projects" -mindepth 1 -maxdepth 1 -type d -name '*pack-review?*-a-empty' ! -name '*NEIGHB*'; }
check "after APPROVE no session is saved" test -z "$(kept)"
for flag in 1 0; do
  for v in REQUEST_CHANGES NEEDS_CONTEXT; do
    FAKE_VERDICT="$v" FAKE_CLAUDE_FLAG="$flag" pack "$PR10" --role claude_full
    printed="$(sed -n 's/^Reviewer session: //p' "$T/out")"
    check "$v, flag $flag: the printed session is saved, and only that one" test "$printed" = "$SID_A" -a "$(kept)" = "$printed"
    check "$v, flag $flag: the resume command is named" has "$T/err" "round 2: FORCE_PROMPT_CACHING_5M=1 claude -p --resume $SID_A --tools '' --safe-mode --strict-mcp-config --model opus"
    kept_dirs | while IFS= read -r d; do rm -rf "$d"; done
  done
done
FAKE_VERDICT=REQUEST_CHANGES pack "$PR10" --role claude_full
old="$(kept_dirs)"; touch -t 202001010000 "$NEIGHBOR"
age() { python3 -c 'import os,sys,time; t=time.time()-float(sys.argv[2])*86400; os.utime(sys.argv[1],(t,t))' "$old/.pack-review-kept" "$1"; }
age 6.9; pack "$PR10" --role claude_full
check "a session kept 6.9 days stays" test -d "$old"
age 7.1; FAKE_VERDICT=REQUEST_CHANGES pack "$PR10" --role claude_full
new="$(kept_dirs)"
check "a session kept 7.1 days goes at the next review, the new one stays" test ! -d "$old" -a -d "$new" -a "$(kept)" = "$SID_A"
check "an old dir without the mark stays" test -d "$NEIGHBOR"
pack "$PR10" --role claude_full
check "an APPROVE of another review leaves a young kept session" test -d "$new"
FAKE_NO_FILE=1 FAKE_VERDICT=REQUEST_CHANGES pack "$PR10" --role claude_full
check "a session that was not saved is named, no command is printed" test "$RC" -eq 1 -a "$(grep -c 'was not saved' "$T/err")" -eq 1 -a "$(grep -c -- --resume "$T/err")" -eq 0
check "and its dir is removed" test "$(kept_dirs)" = "$new"
mv "$CLAUDE_CONFIG_DIR/projects" "$T/real-projects"; ln -s "$T/real-projects" "$CLAUDE_CONFIG_DIR/projects"
pack "$PR10" --role claude_full
check "a linked projects dir is cleaned too" test "$(find "$T/real-projects" -maxdepth 1 -name '*-a-empty' ! -name '*NEIGHB*' | wc -l | tr -d ' ')" -eq 1

printf '\ntest-pack-review-perf.sh: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
