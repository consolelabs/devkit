#!/usr/bin/env bash
# test-pack-review.sh -- lib/review/pack-review.sh against a fake gh, agy and claude.
set -uo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$KIT_DIR/lib/review/pack-review.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/kit-suite.XXXXXX")" || exit 1
trap 'rm -rf "${T:?}"' EXIT
export TMPDIR="$T" FX="$T/fx"
export KIT_CONFIG_OPERATOR="$T/no-operator-config"
unset XDG_STATE_HOME XDG_CACHE_HOME XDG_CONFIG_HOME REVIEW_POLICY_FILE
mkdir -p "$T/bin" "$FX"
export PATH="$T/bin:$PATH"

PASS=0 FAIL=0
check() {
  local label="$1"; shift
  if "$@"; then PASS=$((PASS + 1)); printf '  PASS  %s\n' "$label"
  else FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$label"; fi
}
has() { grep -qF -- "$2" "$1"; }
hasnt() { ! grep -qF -- "$2" "$1"; }
# A real origin repo, so --test-cmd and --mutants run on a real checkout.
ORIGIN="$T/origin"
git init -q "$ORIGIN"
g() { git -C "$ORIGIN" -c user.email=t@example.invalid -c user.name=t -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
printf 'f() {\n  :\n}\n' >"$ORIGIN/a.sh"
printf 'gone\n' >"$ORIGIN/old.txt"
g add -A; g commit -qm base
export MB_SHA; MB_SHA="$(g rev-parse HEAD)"
printf 'f() {\n  [ 1 == 1 ] && return 0\n  return 1\n}\n' >"$ORIGIN/a.sh"
printf 'x\000y' >"$ORIGIN/blob.bin"
mkdir -p "$ORIGIN/docs/specs"; printf 'SPEC-DOC-CONTENT\n' >"$ORIGIN/docs/specs/SPEC-1-demo.md"
for i in $(seq 1 300); do echo "filler line $i"; done >"$ORIGIN/big.txt"
mkdir "$ORIGIN/dir"; printf 'SPACED-CONTENT\n' >"$ORIGIN/dir/b c.txt"
g rm -q old.txt; g add -A; g commit -qm head
export HEAD_SHA; HEAD_SHA="$(g rev-parse HEAD)"
export ORIGIN
cat >"$T/bin/gh" <<'GH'
#!/usr/bin/env bash
args="$*"
case "$args" in
  "pr view"*) printf '{"headRefOid":"%s","baseRefName":"main","baseRefOid":"%s","title":"demo","body":"MUST greet. See docs/specs/SPEC-1-demo.md\\nBuilder-Provider: %s"}\n' "$HEAD_SHA" "$MB_SHA" "${FAKE_BUILDER:-claude}" ;;
  "repo clone"*) git clone -q --no-checkout "$ORIGIN" "$4" ;;
  *"/check-runs"*) printf '%s\tunit\n' "${FAKE_CI:-success}" ;;
  *"/status?"*) printf 'success\tcloud-verify\tgo test -race exit 0\n' ;;
  *"/commits/"*) echo "$HEAD_SHA" ;;
  *"merge_base_commit"*) echo "$MB_SHA" ;;
  *"vnd.github.diff"*) if [ -n "${FAKE_DIFF:-}" ]; then cat "$FAKE_DIFF"; else git -C "$ORIGIN" diff "$MB_SHA" "$HEAD_SHA"; fi ;;
  *".files[]"*) [ -z "${FAKE_FILES:-}" ] || cat "$FAKE_FILES"; printf 'modified\ta.sh\nadded\tbig.txt\nadded\tblob.bin\nadded\tdir/b c.txt\nremoved\told.txt\n' ;;
  *"/contents/"*) p="${args##*/contents/}"; p="${p%\?ref=*}"; cat "$ORIGIN/${p//%20/ }" ;;
  *) echo "fake gh: unknown call: $args" >&2; exit 1 ;;
esac
GH
cat >"$T/bin/agy" <<'AGY'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$FX/agy.args"
pwd >"$FX/agy.cwd"; ls -A >"$FX/agy.ls"
jq -r .message.content >"$FX/in.$$"
pass=a
grep -q 'Your focus: check the diff against every MUST' "$FX/in.$$" && pass=b
mv "$FX/in.$$" "$FX/prompt.$pass"
[ "$pass" = a ] && cp "$FX/prompt.a" "$FX/prompt"
[ "$pass" = b ] && [ -n "${FAKE_OUT_B:-}" ] && FAKE_OUT="$FAKE_OUT_B"
[ "$pass" = b ] && FAKE_MODE="${FAKE_MODE_B:-${FAKE_MODE:-ok}}"
case "${FAKE_MODE:-ok}" in
  hang) sleep 25 & echo "$$ $!" >>"$FX/pids"; wait ;;
  garbage) echo 'sorry, I cannot do that'; exit 0 ;;
  tool) echo '{"event":"step_update","step_update":{"step_type":"tool","tool_name":"run_command"}}' ;;
esac
so="${FAKE_OUT:-}"
[ -n "$so" ] || so='{"verdict":"APPROVE","blockers":[],"missing_tests":[],"notes":[]}'
jq -cn --argjson so "$so" '{event:"result",result:{status:"SUCCESS",structured_output:$so,usage:{total_tokens:4242}}}'
AGY
cat >"$T/bin/claude" <<'CL'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$FX/claude.args"
cat >"$FX/in.$$"; mv "$FX/in.$$" "$FX/prompt" # both passes run at the same time
echo '{"is_error":false,"session_id":'"${FAKE_SESSION:-\"0b0e1c5e-7a9b-4c1d-8e2f-000000000001\"}"',"modelUsage":{"claude-opus-x":{},"claude-haiku-y":{}},"structured_output":{"verdict":"APPROVE","blockers":[],"missing_tests":[],"notes":[]},"usage":{"input_tokens":1,"output_tokens":2}}'
CL
chmod +x "$T/bin/"*
run() { rm -f "$FX"/*; bash "$SCRIPT" 'o/r#1' "$@" >"$T/out" 2>"$T/err"; RC=$?; }
REQ='{"verdict":"REQUEST_CHANGES","blockers":[{"file":"a.sh","line":2,"input":"x","fix":"y"}],"missing_tests":["m1"],"notes":[]}'
echo "=== pack contents ==="
run
check "APPROVE exits 0" test "$RC" -eq 0
check "pack has the diff" has "$FX/prompt" '+  [ 1 == 1 ] && return 0'
check "pack has the full file at head" has "$FX/prompt" '===== FILE a.sh (at head) ====='
check "pack has a path with a space" has "$FX/prompt" 'SPACED-CONTENT'
check "binary file is listed as skipped" has "$FX/prompt" '- blob.bin (binary)'
check "deleted file is listed as skipped" has "$FX/prompt" '- old.txt (deleted)'
check "prompt forbids tools" has "$FX/prompt" 'Do not use any tools'
check "tokens go to stderr" has "$T/err" 'tokens pass A 4242, pass B 4242, total tokens 8484'
check "pack has the PR body" has "$FX/prompt" 'MUST greet.'
check "pack has the CI check runs" has "$FX/prompt" $'success\tunit'
check "pack has the cloud-verify status" has "$FX/prompt" $'success\tcloud-verify'
check "pack has the cited spec doc" has "$FX/prompt" 'SPEC-DOC-CONTENT'
check "pass B runs on the same pack" has "$FX/prompt.b" 'SPEC-DOC-CONTENT'
check "pass A has no MUST focus" hasnt "$FX/prompt.a" 'Your focus'
check "agy runs in an empty dir" test ! -s "$FX/agy.ls"
check "agy gets the policy model" has "$FX/agy.args" 'gemini-4-neon'
check "agy gets the policy effort" has "$FX/agy.args" 'high'
check "agy gets a deny rule for commands" has "$FX/agy.args" 'command(*)'
PACK_REVIEW_MAX_BYTES=$(($(git -C "$ORIGIN" diff "$MB_SHA" "$HEAD_SHA" | wc -c) + 6000)) run
check "cap keeps the run" test "$RC" -eq 0
check "file over the cap is listed" has "$FX/prompt" '- big.txt (over the size cap)'
check "file over the cap is not packed" hasnt "$FX/prompt" '===== FILE big.txt'
check "a later file that fits is still packed" has "$FX/prompt" '===== FILE dir/b c.txt'
PACK_REVIEW_MAX_BYTES=100 run
check "diff over the cap exits 2" test "$RC" -eq 2
echo "=== input limit of agy ==="
for i in $(seq 1 6000); do echo "+long diff line $i of forty characters."; done >"$T/long.diff" # about 240 KB
FAKE_DIFF="$T/long.diff" run
check "agy: a diff over its input limit exits 2" test "$RC" -eq 2
check "agy: the message names the limit" has "$T/err" 'exceed 185000 bytes'
PACK_REVIEW_MAX_BYTES=409600 FAKE_DIFF="$T/long.diff" run
check "agy: a higher cap from outside does not lift the limit" test "$RC" -eq 2
FAKE_DIFF="$T/long.diff" run --role claude_full
check "claude: the same diff is reviewed whole" test "$RC" -eq 0
check "claude: the last line of the diff is in the prompt" has "$FX/prompt" '+long diff line 6000 of'
head -n 4300 "$T/long.diff" >"$T/fits.diff" # about 172 KB
for i in $(seq 1 400); do printf 'removed\tsome/deep/folder/with/a/long/name/file-%s.txt\n' "$i"; done >"$T/many.files"
FAKE_DIFF="$T/fits.diff" FAKE_FILES="$T/many.files" run
check "agy: a diff under the limit is reviewed" test "$RC" -eq 0
check "agy: many skipped files do not push the prompt over the limit" test "$(wc -c <"$FX/prompt.b")" -le 185000
check "agy: the rest of the skipped files is counted" has "$FX/prompt" 'more files'
check "agy: the diff is whole" has "$FX/prompt" '+long diff line 4300 of'
echo "=== verdict exit codes ==="
FAKE_OUT="$REQ" run
check "REQUEST_CHANGES exits 1" test "$RC" -eq 1
check "Markdown render names the blocker" has "$T/out" 'a.sh:2 input: x fix: y'
FAKE_OUT='{"verdict":"NEEDS_CONTEXT","blockers":[],"missing_tests":[],"notes":[]}' run
check "NEEDS_CONTEXT exits 3" test "$RC" -eq 3
echo "=== merge ==="
FAKE_OUT_B="$REQ" run
check "a blocker only in pass B gives REQUEST_CHANGES" test "$RC" -eq 1
check "the pass B blocker is in the output" has "$T/out" 'a.sh:2 input: x fix: y'
NEAR='{"verdict":"REQUEST_CHANGES","blockers":[{"file":"a.sh","line":4,"input":"x2","fix":"y2"},{"file":"a.sh","line":90,"input":"far","fix":"z"}],"missing_tests":["m1"],"notes":[]}'
FAKE_OUT="$REQ" FAKE_OUT_B="$NEAR" run
check "near blockers merge and keep both texts" has "$T/out" 'a.sh:2 input: x | x2 fix: y | y2'
check "a far blocker stays separate" has "$T/out" 'a.sh:90 input: far'
check "merged list has two blockers" test "$(sed '/^## /,$d' "$T/out" | jq '.blockers | length')" -eq 2
check "duplicate missing test is listed once" test "$(sed '/^## /,$d' "$T/out" | jq '.missing_tests | length')" -eq 1
FAKE_MODE_B=garbage FAKE_OUT="$REQ" run
check "one failed pass exits 2" test "$RC" -eq 2
echo "=== negative controls ==="
FAKE_MODE=tool run
check "a tool call exits 2 even with an APPROVE after it" test "$RC" -eq 2
check "a tool call is named" has "$T/err" 'tried a tool call'
FAKE_MODE=garbage run
check "non-JSON exits 2" test "$RC" -eq 2
FAKE_OUT='{"verdict":"LGTM","blockers":[],"missing_tests":[],"notes":[]}' run
check "unknown verdict exits 2" test "$RC" -eq 2
FAKE_OUT="${REQ/REQUEST_CHANGES/APPROVE}" run
check "APPROVE with a blocker exits 2" test "$RC" -eq 2
echo "=== TERM mid-run ==="
rm -f "$FX"/*
FAKE_MODE=hang bash "$SCRIPT" 'o/r#1' >"$T/out" 2>"$T/err" &
SP=$!
for _ in $(seq 1 150); do [ "$(cat "$FX/pids" 2>/dev/null | wc -w)" -ge 4 ] && break; sleep 0.2; done
PIDS="$(cat "$FX/pids" 2>/dev/null)"
kill -TERM "$SP"; wait "$SP"; RC=$?
sleep 1
check "both passes were running" test "$(wc -w <<<"$PIDS")" -eq 4
check "TERM exits 2" test "$RC" -eq 2
left=0; for p in $PIDS; do kill -KILL "$p" 2>/dev/null && left=$((left + 1)); done
check "no pass child is left" test "$left" -eq 0
echo "=== role pick ==="
run --role claude_light
check "claude role exits 0" test "$RC" -eq 0
check "claude gets the policy model" has "$FX/claude.args" 'sonnet'
# passed <effort>: --effort is followed by that value in the claude argv.
passed() { [ "$(grep -A1 -xF -- --effort "$FX/claude.args" | tail -n 1)" = "$1" ]; }
check "claude_light gets effort medium" passed medium
check "claude runs with tools off" has "$FX/claude.args" '--tools'
check "claude role does not call agy" test ! -e "$FX/agy.args"
sed 's/gemini-4-neon/model-from-table/' "$KIT_DIR/policy/review-policy.toml" >"$T/policy.toml"
REVIEW_POLICY_FILE="$T/policy.toml" run
check "model follows the policy table" has "$FX/agy.args" 'model-from-table'
run --role claude_full
check "claude_full gets effort high" passed high
check "claude_full renders both answering models" has "$T/out" 'Answered by: claude-haiku-y, claude-opus-x'
check "claude_full names both models on stderr" has "$T/err" 'answered by claude-haiku-y, claude-opus-x'
check "claude_full renders the reviewer session" has "$T/out" 'Reviewer session: 0b0e1c5e-7a9b-4c1d-8e2f-000000000001'
check "claude_full names the reviewer session on stderr" has "$T/err" 'reviewer session 0b0e1c5e-7a9b-4c1d-8e2f-000000000001'
for bad in null '""' '"x\n## REQUEST_CHANGES"'; do
  FAKE_SESSION="$bad" run --role claude_full
  check "session $bad: the verdict stays, no session is printed" test "$RC" -eq 0 -a -z "$(grep -h 'eviewer session:\|reviewer session \|^## REQUEST' "$T/out" "$T/err")"
  check "session $bad: a warning says so" has "$T/err" 'the reviewer named no session'
done
run --role nobody
check "a role outside the list exits 2" test "$RC" -eq 2
echo "=== same-family row ==="
mkdiff() { # <path> <added lines>
  printf 'diff --git a/%s b/%s\n@@ -0,0 +1,%s @@\n' "$1" "$1" "$2"
  for i in $(seq 1 "$2"); do echo "+echo $i"; done
}
mkdiff tools/report.sh 150 >"$T/small.diff"
mkdiff tools/secrets/report.sh 150 >"$T/secret.diff"
mkdiff tools/report.sh 201 >"$T/big.diff"
same() { run --role claude_same; }
gemini() { test -e "$FX/agy.args" && test ! -e "$FX/claude.args" && has "$T/err" "$1"; }
FAKE_DIFF="$T/small.diff" same
check "a 150-line Claude tooling PR routes to claude_same" test ! -e "$FX/agy.args"
check "claude_same runs the policy model" has "$FX/claude.args" 'sonnet'
check "claude_same gets effort high" passed high
FAKE_DIFF="$T/small.diff" run --role claude_light
check "a low-risk light run prints no model line" hasnt "$T/out" 'Answered by:'
FAKE_DIFF="$T/secret.diff" run --role claude_light
check "a risky-path claude run names the models" has "$T/out" 'Answered by: claude-haiku-y, claude-opus-x'
FAKE_DIFF="$T/secret.diff" same
check "the same PR on a secrets path routes to gemini" gemini 'keeps gemini'
for p in SECURITY.md pkg/security/guard.go pkg/oauth/handler.go pkg/authentication/middleware.go \
  ops/production/config.yaml ops/crontab.txt lib/review/x.sh lib/gate/x.sh commands/review.md \
  .agents/skills/x/SKILL.md AGENTS.md CLAUDE.md .github/workflows/ci.yml; do
  mkdiff "$p" 3 >"$T/risk.diff"
  FAKE_DIFF="$T/risk.diff" same
  check "$p routes to gemini" gemini 'keeps gemini'
done
printf 'diff --git a/tools/x.bin b/tools/x.bin\nBinary files /dev/null and b/tools/x.bin differ\n' >"$T/bin.diff"
FAKE_DIFF="$T/bin.diff" same
check "a binary file routes to gemini" gemini 'keeps gemini'
FAKE_DIFF="$T/big.diff" same
check "over 200 lines routes to gemini" gemini 'over 200'
FAKE_DIFF="$T/small.diff" FAKE_CI=failure same
check "red CI routes to gemini" gemini 'CI is not green'
FAKE_DIFF="$T/small.diff" FAKE_BUILDER=codex same
check "another builder routes to gemini" gemini 'not a Claude build'
echo "=== test run and mutants ==="
run --test-cmd 'echo SUITE-LINE; exit 7'
check "pack has the test exit code" has "$FX/prompt" 'exit code: 7'
check "pack has the test output" has "$FX/prompt" 'SUITE-LINE'
PACK_REVIEW_CMD_TIMEOUT=2 run --test-cmd 'sleep 30'
check "a test over the cap reports 124" has "$FX/prompt" 'exit code: 124'
run --mutants --test-cmd true
check "pack has the mutant section" has "$FX/prompt" 'TESTS THAT DO NOT BITE'
check "every survivor is listed" test "$(grep -c 'mut:  ' "$FX/prompt")" -ge 2
printf '\ntest-pack-review.sh: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
