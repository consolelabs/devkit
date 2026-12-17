#!/usr/bin/env bash
# test-ci-test-workflow.sh -- tests weight-based CI planning, dynamic fast sharding, the macOS
# lane (label, path, draft and event gating), nightly schedule, and security invariants of test.yml.
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PLANNER="$DIR/tests/lib/ci-plan.sh"
WF="$DIR/.github/workflows/test.yml"

PASS=0
FAIL=0
ok() { echo "  ok: $*"; PASS=$((PASS + 1)); }
no() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/kit-ci-wf.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT

export KIT_CONFIG_OPERATOR="$TMP/no-operator-config"
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null
unset GITHUB_OUTPUT

# Build a throwaway git repo with a stub tests/run-all.sh and a fixture run-all.timings.
REPO="$TMP/repo"
mkdir -p "$REPO/tests/lib"
git -C "$REPO" init -q -b master
git -C "$REPO" config user.name "Test Runner"
git -C "$REPO" config user.email "runner@example.com"
printf 'base\n' > "$REPO/README.md"
git -C "$REPO" add README.md
git -C "$REPO" commit -q -m "chore: init"
BASE_SHA="$(git -C "$REPO" rev-parse HEAD)"

cat > "$REPO/tests/run-all.timings" <<'EOF'
# Fixture suite seconds
test-tiny-a 10
test-tiny-b 20
test-zero 0
test-zero-b 0
test-med-a 90
test-med-b 100
test-heavy-a 170
test-heavy-b 210
test-exact-181 181
test-exact-401 401
test-exact-601 601
test-wrap-land 95
test-hooks 88
test-lanes-data 166
lib-stats-test-sample 45
EOF

cat > "$REPO/tests/run-all.sh" <<'EOF'
#!/usr/bin/env bash
case "${STUB_MODE:-list}" in
  fail)
    echo "stub: simulated failure" >&2
    exit 1
    ;;
  non_suite_line)
    echo "run-all: --changed found no diff; running everything"
    echo "tests/test-tiny-a.sh"
    exit 0
    ;;
  empty)
    exit 0
    ;;
  *)
    cat "${STUB_SUITES_FILE:?}"
    exit 0
    ;;
esac
EOF
chmod +x "$REPO/tests/run-all.sh"

git -C "$REPO" add tests/
git -C "$REPO" commit -q -m "test: add fixture timings and stub runner"
STUB_SHA="$(git -C "$REPO" rev-parse HEAD)"

# macOS lane fixture: HEAD sits on top of a bin/ commit and a plain README commit, so the
# base picks the diff. PLAIN_BASE...HEAD is README only; STUB_SHA...HEAD adds bin/tool;
# BASE_SHA...HEAD also adds tests/run-all.sh.
mkdir -p "$REPO/bin"
printf '#!/usr/bin/env bash\n' > "$REPO/bin/tool"
git -C "$REPO" add bin/tool
git -C "$REPO" commit -q -m "feat: add bin tool"
PLAIN_BASE="$(git -C "$REPO" rev-parse HEAD)"
printf 'base\nmore\n' > "$REPO/README.md"
git -C "$REPO" commit -q -am "docs: edit readme"

run_plan_case() {
  local label="$1" suites_text="$2" expected="$3"
  shift 3
  local sfile="$TMP/suites.txt"
  printf '%s' "$suites_text" > "$sfile"
  local out rc
  out="$(
    env \
      CI_PLAN_REPO_ROOT="$REPO" \
      CI_PLAN_RUN_ALL="$REPO/tests/run-all.sh" \
      RUN_ALL_TIMINGS_FILE="$REPO/tests/run-all.timings" \
      STUB_SUITES_FILE="$sfile" \
      "$@" \
      bash "$PLANNER" 2>"$TMP/plan.err"
  )"
  rc=$?
  if [ "$rc" -ne 0 ]; then
    no "$label (rc=$rc err=$(cat "$TMP/plan.err"))"
    return 1
  fi
  local kv miss=""
  for kv in $expected; do
    if ! grep -Fxq -- "$kv" <<<"$out"; then
      miss="${miss:+$miss }$kv"
    fi
  done
  if [ -z "$miss" ]; then
    ok "$label"
  else
    no "$label (missing: $miss; got: $(printf '%s' "$out" | tr '\n' ' '))"
  fi
}

echo "[1] Weight calculation and fast shard thresholds"
run_plan_case \
  "small diff (30s <= 180s) -> fast, 1 shard" \
  $'tests/test-tiny-a.sh\ntests/test-tiny-b.sh\n' \
  "mode=fast suite_count=2 total_weight=30 fast_shard_total=1" \
  EVENT_NAME=pull_request BASE_SHA="$BASE_SHA" PR_DRAFT=false

run_plan_case \
  "exact boundary 180s -> fast, 1 shard" \
  $'tests/test-heavy-a.sh\ntests/test-tiny-a.sh\n' \
  "mode=fast suite_count=2 total_weight=180 fast_shard_total=1" \
  EVENT_NAME=pull_request BASE_SHA="$BASE_SHA" PR_DRAFT=false

run_plan_case \
  "exact boundary 181s -> fast, 2 shards" \
  $'tests/test-exact-181.sh\ntests/test-zero.sh\n' \
  "mode=fast suite_count=2 total_weight=181 fast_shard_total=2" \
  EVENT_NAME=pull_request BASE_SHA="$BASE_SHA" PR_DRAFT=false

run_plan_case \
  "190s across 2 suites -> fast, 2 shards" \
  $'tests/test-med-b.sh\ntests/test-med-a.sh\n' \
  "mode=fast suite_count=2 total_weight=190 fast_shard_total=2" \
  EVENT_NAME=pull_request BASE_SHA="$BASE_SHA" PR_DRAFT=false

run_plan_case \
  "medium heavy wrap/hooks diff (349s in 181..400s) -> fast, 2 shards" \
  $'tests/test-wrap-land.sh\ntests/test-hooks.sh\ntests/test-lanes-data.sh\n' \
  "mode=fast suite_count=3 total_weight=349 fast_shard_total=2" \
  EVENT_NAME=pull_request BASE_SHA="$BASE_SHA" PR_DRAFT=false

run_plan_case \
  "upper 2-shard boundary 400s (210+170+20) -> fast, 2 shards" \
  $'tests/test-heavy-b.sh\ntests/test-heavy-a.sh\ntests/test-tiny-b.sh\n' \
  "mode=fast suite_count=3 total_weight=400 fast_shard_total=2" \
  EVENT_NAME=pull_request BASE_SHA="$BASE_SHA" PR_DRAFT=false

run_plan_case \
  "exact boundary 401s -> fast, 3 shards" \
  $'tests/test-exact-401.sh\ntests/test-zero.sh\ntests/test-zero-b.sh\n' \
  "mode=fast suite_count=3 total_weight=401 fast_shard_total=3" \
  EVENT_NAME=pull_request BASE_SHA="$BASE_SHA" PR_DRAFT=false

run_plan_case \
  "above 400s boundary (410s in 401..600s) -> fast, 3 shards" \
  $'tests/test-heavy-b.sh\ntests/test-heavy-a.sh\ntests/test-tiny-b.sh\ntests/test-tiny-a.sh\n' \
  "mode=fast suite_count=4 total_weight=410 fast_shard_total=3" \
  EVENT_NAME=pull_request BASE_SHA="$BASE_SHA" PR_DRAFT=false

run_plan_case \
  "max fast boundary 600s -> fast, 3 shards" \
  $'tests/test-heavy-b.sh\ntests/test-heavy-a.sh\ntests/test-med-b.sh\ntests/test-med-a.sh\ntests/test-tiny-b.sh\ntests/test-tiny-a.sh\n' \
  "mode=fast suite_count=6 total_weight=600 fast_shard_total=3" \
  EVENT_NAME=pull_request BASE_SHA="$BASE_SHA" PR_DRAFT=false

run_plan_case \
  "exact boundary 601s (>600s) -> sharded 5-shard matrix" \
  $'tests/test-exact-601.sh\n' \
  "mode=sharded suite_count=1 total_weight=601 fast_shard_total=1" \
  EVENT_NAME=pull_request BASE_SHA="$BASE_SHA" PR_DRAFT=false

run_plan_case \
  "huge diff (>600s: 610s) -> sharded 5-shard matrix" \
  $'tests/test-heavy-b.sh\ntests/test-heavy-a.sh\ntests/test-med-b.sh\ntests/test-med-a.sh\ntests/test-tiny-b.sh\ntests/test-tiny-a.sh\ntests/test-unlisted-extra.sh\n' \
  "mode=sharded suite_count=7 total_weight=610 fast_shard_total=1" \
  EVENT_NAME=pull_request BASE_SHA="$BASE_SHA" PR_DRAFT=false

echo "[2] Unlisted default 10s, zero-second entry, module suites, and shard clamping"
run_plan_case \
  "unlisted suite defaults to 10s, listed 0s counts as 0s, module suite resolves id" \
  $'tests/test-unlisted-one.sh\ntests/test-zero.sh\nlib/stats/tests/test-sample.sh\n' \
  "mode=fast suite_count=3 total_weight=55 fast_shard_total=1" \
  EVENT_NAME=pull_request BASE_SHA="$BASE_SHA" PR_DRAFT=false

unlisted_19=""
for i in $(seq 1 19); do
  unlisted_19="${unlisted_19}tests/test-unlisted-${i}.sh"$'\n'
done
run_plan_case \
  "19 unlisted suites sum to 190s (19 x 10s) -> 2 fast shards" \
  "$unlisted_19" \
  "mode=fast suite_count=19 total_weight=190 fast_shard_total=2" \
  EVENT_NAME=pull_request BASE_SHA="$BASE_SHA" PR_DRAFT=false

run_plan_case \
  "single 210s suite clamps fast_shard_total to 1 (no empty shards)" \
  $'tests/test-heavy-b.sh\n' \
  "mode=fast suite_count=1 total_weight=210 fast_shard_total=1" \
  EVENT_NAME=pull_request BASE_SHA="$BASE_SHA" PR_DRAFT=false

echo "[3] macOS lane: off the PR lane unless labelled or a macOS-sensitive path changes"
UBU='matrix_os=["ubuntu-latest"] macos=skip'
BOTH='matrix_os=["ubuntu-latest","macos-latest"] macos=run'

run_plan_case \
  "plain PR (README only) runs ubuntu-latest only" \
  $'tests/test-tiny-a.sh\n' \
  "mode=fast $UBU" \
  EVENT_NAME=pull_request BASE_SHA="$PLAIN_BASE" PR_DRAFT=false PR_MACOS_LABEL=false

run_plan_case \
  "PR touching bin/ runs ubuntu-latest and macos-latest" \
  $'tests/test-tiny-a.sh\n' \
  "mode=fast $BOTH" \
  EVENT_NAME=pull_request BASE_SHA="$STUB_SHA" PR_DRAFT=false PR_MACOS_LABEL=false

run_plan_case \
  "plain PR with the macos label runs both OSes" \
  $'tests/test-tiny-a.sh\n' \
  "mode=fast $BOTH" \
  EVENT_NAME=pull_request BASE_SHA="$PLAIN_BASE" PR_DRAFT=false PR_MACOS_LABEL=true

run_plan_case \
  "missing PR_DRAFT and label env: plain PR stays ubuntu-only" \
  $'tests/test-tiny-a.sh\n' \
  "mode=fast $UBU" \
  EVENT_NAME=pull_request BASE_SHA="$PLAIN_BASE"

run_plan_case \
  "draft PR runs ubuntu-latest only even with a bin/ diff and the macos label" \
  $'tests/test-tiny-a.sh\n' \
  "mode=fast $UBU" \
  EVENT_NAME=pull_request BASE_SHA="$STUB_SHA" PR_DRAFT=true PR_MACOS_LABEL=true

run_plan_case \
  "unreadable PR diff fails safe to both OSes" \
  $'tests/test-tiny-a.sh\n' \
  "mode=sharded $BOTH" \
  EVENT_NAME=pull_request BASE_SHA="deadbeefdeadbeefdeadbeefdeadbeefdeadbeef" PR_DRAFT=false

for ev in push schedule workflow_dispatch; do
  run_plan_case \
    "non-PR event ($ev) runs sharded on both OSes even if PR_DRAFT=true" \
    "" \
    "mode=sharded suite_count=0 total_weight=0 fast_shard_total=1 $BOTH" \
    EVENT_NAME="$ev" PR_DRAFT=true
done

# Every macOS-sensitive path runs macOS; a near miss does not. Real git diffs in a scratch repo.
MREPO="$TMP/macos-repo"
git -C "$TMP" init -q -b master macos-repo
git -C "$MREPO" config user.name "Test Runner"
git -C "$MREPO" config user.email "runner@example.com"
printf 'x\n' > "$MREPO/README.md"
git -C "$MREPO" add README.md
git -C "$MREPO" commit -q -m "chore: init"
macos_path_case() {
  local path="$1" want="$2" base out got
  base="$(git -C "$MREPO" rev-parse HEAD)"
  mkdir -p "$MREPO/$(dirname "$path")"
  printf '%s\n' "$RANDOM" >> "$MREPO/$path"
  git -C "$MREPO" add -- "$path"
  git -C "$MREPO" commit -q -m "test: touch $path"
  out="$(env CI_PLAN_REPO_ROOT="$MREPO" CI_PLAN_RUN_ALL="$TMP/no-runner" \
    EVENT_NAME=pull_request BASE_SHA="$base" PR_DRAFT=false bash "$PLANNER" 2>/dev/null)"
  got="$(awk -F= '$1=="macos"{print $2}' <<<"$out")"
  if [ "$got" = "$want" ]; then
    ok "PR touching $path -> macos=$want"
  else
    no "PR touching $path -> want macos=$want, got '${got}'"
  fi
}
for p in bin/devkit $'bin/tab\tname' hooks/x.sh install.sh deploy/macos/a.plist tests/run-all.sh tests/lib/ci-plan.sh .github/workflows/test.yml; do
  macos_path_case "$p" run
done
# A rename out of bin/ still counts the deleted bin/ side.
rbase="$(git -C "$MREPO" rev-parse HEAD)"
git -C "$MREPO" mv bin/devkit lib-devkit
git -C "$MREPO" commit -q -m "refactor: move devkit out of bin"
rn_out="$(env CI_PLAN_REPO_ROOT="$MREPO" CI_PLAN_RUN_ALL="$TMP/no-runner" \
  EVENT_NAME=pull_request BASE_SHA="$rbase" PR_DRAFT=false bash "$PLANNER" 2>/dev/null)"
if grep -qx 'macos=run' <<<"$rn_out" && grep -qx 'macos_reason=PR touches bin/devkit' <<<"$rn_out"; then
  ok "rename out of bin/ runs macOS and names bin/devkit"
else
  no "rename out of bin/ did not run macOS ($(tr '\n' ' ' <<<"$rn_out"))"
fi

# The reason test (summary) prints, per rule.
reason_case() {
  local want="$1" out
  shift
  out="$(env CI_PLAN_REPO_ROOT="$REPO" CI_PLAN_RUN_ALL="$REPO/tests/run-all.sh" \
    STUB_SUITES_FILE="$TMP/suites.txt" "$@" bash "$PLANNER" 2>/dev/null)"
  if grep -qxF "macos_reason=$want" <<<"$out"; then
    ok "macos_reason: $want"
  else
    no "macos_reason: want '$want', got '$(awk -F= '$1=="macos_reason"{print $2}' <<<"$out")'"
  fi
}
reason_case "push event" EVENT_NAME=push
reason_case "draft PR" EVENT_NAME=pull_request BASE_SHA="$PLAIN_BASE" PR_DRAFT=true
reason_case "PR has the macos label" EVENT_NAME=pull_request BASE_SHA="$PLAIN_BASE" PR_DRAFT=false PR_MACOS_LABEL=true
reason_case "PR touches bin/tool" EVENT_NAME=pull_request BASE_SHA="$STUB_SHA" PR_DRAFT=false
reason_case "PR touches no macOS-sensitive path (add the macos label to run it)" EVENT_NAME=pull_request BASE_SHA="$PLAIN_BASE" PR_DRAFT=false
reason_case "PR diff unreadable" EVENT_NAME=pull_request BASE_SHA="--all" PR_DRAFT=false

for p in lib/gate/x.sh docs/a.md tests/test-x.sh scripts/install.sh sbin/x .github/workflows/other.yml; do
  macos_path_case "$p" skip
done

echo "[4] Negative controls: malformed/unresolvable base and runner errors fall back to sharded"
for b in "" "--all" "$(git -C "$REPO" rev-parse HEAD)"; do
  run_plan_case \
    "macOS fails safe to run on base '${b:-empty}' (empty, flag-like, or empty diff)" \
    $'tests/test-tiny-a.sh\n' \
    "$BOTH" \
    EVENT_NAME=pull_request BASE_SHA="$b" PR_DRAFT=false PR_MACOS_LABEL=false
done
run_plan_case \
  "negative control: empty BASE_SHA falls back to sharded" \
  $'tests/test-tiny-a.sh\n' \
  "mode=sharded suite_count=0 total_weight=0" \
  EVENT_NAME=pull_request BASE_SHA="" PR_DRAFT=false

run_plan_case \
  "negative control: flag-like BASE_SHA (--all) falls back to sharded" \
  $'tests/test-tiny-a.sh\n' \
  "mode=sharded suite_count=0 total_weight=0" \
  EVENT_NAME=pull_request BASE_SHA="--all" PR_DRAFT=false

run_plan_case \
  "negative control: unresolvable BASE_SHA falls back to sharded" \
  $'tests/test-tiny-a.sh\n' \
  "mode=sharded suite_count=0 total_weight=0" \
  EVENT_NAME=pull_request BASE_SHA="deadbeefdeadbeefdeadbeefdeadbeefdeadbeef" PR_DRAFT=false

run_plan_case \
  "negative control: runner nonzero exit falls back to sharded" \
  $'tests/test-tiny-a.sh\n' \
  "mode=sharded suite_count=0 total_weight=0" \
  EVENT_NAME=pull_request BASE_SHA="$BASE_SHA" PR_DRAFT=false STUB_MODE=fail

run_plan_case \
  "negative control: runner non-suite fallback line falls back to sharded" \
  $'tests/test-tiny-a.sh\n' \
  "mode=sharded suite_count=0 total_weight=0" \
  EVENT_NAME=pull_request BASE_SHA="$BASE_SHA" PR_DRAFT=false STUB_MODE=non_suite_line

run_plan_case \
  "negative control: empty suite list falls back to sharded" \
  "" \
  "mode=sharded suite_count=0 total_weight=0" \
  EVENT_NAME=pull_request BASE_SHA="$BASE_SHA" PR_DRAFT=false STUB_MODE=empty

echo "[5] GITHUB_OUTPUT format and real run-all.sh --changed + --shard integration"
GH_OUT="$TMP/github_output.txt"
: > "$GH_OUT"
STUB_SUITES_FILE="$TMP/gh-suites.txt"
printf 'tests/test-heavy-b.sh\ntests/test-heavy-a.sh\ntests/test-tiny-b.sh\ntests/test-tiny-a.sh\n' > "$STUB_SUITES_FILE"
env \
  CI_PLAN_REPO_ROOT="$REPO" \
  CI_PLAN_RUN_ALL="$REPO/tests/run-all.sh" \
  RUN_ALL_TIMINGS_FILE="$REPO/tests/run-all.timings" \
  STUB_SUITES_FILE="$STUB_SUITES_FILE" \
  EVENT_NAME=pull_request \
  BASE_SHA="$BASE_SHA" \
  PR_DRAFT=false \
  GITHUB_OUTPUT="$GH_OUT" \
  bash "$PLANNER" > "$TMP/gh.stdout"
gh_rc=$?
shards_val="$(awk -F= '$1=="fast_shards"{print $2}' "$GH_OUT")"
os_val="$(awk -F= '$1=="matrix_os"{print $2}' "$GH_OUT")"
if [ "$gh_rc" -eq 0 ] \
   && [ "$shards_val" = "[1, 2, 3]" ] \
   && [ "$os_val" = '["ubuntu-latest","macos-latest"]' ] \
   && jq -e 'type == "array" and length == 3' <<<"$shards_val" >/dev/null \
   && jq -e 'type == "array" and length == 2' <<<"$os_val" >/dev/null; then
  ok "GITHUB_OUTPUT emits valid JSON arrays for fast_shards and matrix_os"
else
  no "GITHUB_OUTPUT contract failed (rc=$gh_rc shards=$shards_val os=$os_val)"
fi

# Real run-all.sh + bin/test-affected integration in a small repo copy
REAL_REPO="$TMP/real-repo"
mkdir -p "$REAL_REPO/tests/lib" "$REAL_REPO/bin" "$REAL_REPO/lib/demo"
cp "$DIR/tests/run-all.sh" "$REAL_REPO/tests/run-all.sh"
cp "$DIR/bin/test-affected" "$REAL_REPO/bin/test-affected"
cp "$DIR/tests/lib/job-count.sh" "$DIR/tests/lib/suites.sh" "$DIR/tests/lib/timeout.sh" "$REAL_REPO/tests/lib/"
cat > "$REAL_REPO/tests/lib/run-lock.sh" <<'EOF'
run_lock_exec() { return 0; }
EOF
cat > "$REAL_REPO/tests/run-all.timings" <<'EOF'
test-alpha 95
test-beta 95
test-lint 2
EOF
printf 'alpha=1\n' > "$REAL_REPO/lib/demo/alpha.sh"
printf '#!/usr/bin/env bash\nf=lib/demo/alpha.sh\nexit 0\n' > "$REAL_REPO/tests/test-alpha.sh"
printf '#!/usr/bin/env bash\nf=lib/demo/alpha.sh\nexit 0\n' > "$REAL_REPO/tests/test-beta.sh"
printf '#!/usr/bin/env bash\n# always: fixture lint\nexit 0\n' > "$REAL_REPO/tests/test-lint.sh"
git -C "$REAL_REPO" init -q -b master
git -C "$REAL_REPO" config user.name "Test Runner"
git -C "$REAL_REPO" config user.email "runner@example.com"
git -C "$REAL_REPO" add -A
git -C "$REAL_REPO" commit -q -m "chore: init"
REAL_BASE="$(git -C "$REAL_REPO" rev-parse HEAD)"
printf 'alpha=2\n' > "$REAL_REPO/lib/demo/alpha.sh"
git -C "$REAL_REPO" add lib/demo/alpha.sh
git -C "$REAL_REPO" commit -q -m "feat: touch alpha"

real_plan="$(
  env \
    CI_PLAN_REPO_ROOT="$REAL_REPO" \
    CI_PLAN_RUN_ALL="$REAL_REPO/tests/run-all.sh" \
    RUN_ALL_TIMINGS_FILE="$REAL_REPO/tests/run-all.timings" \
    EVENT_NAME=pull_request \
    BASE_SHA="$REAL_BASE" \
    PR_DRAFT=false \
    bash "$PLANNER" 2>"$TMP/real-plan.err"
)"
s1_real="$(cd "$REAL_REPO" && bash tests/run-all.sh --changed "$REAL_BASE" --shard 1/2 --list)"
s2_real="$(cd "$REAL_REPO" && bash tests/run-all.sh --changed "$REAL_BASE" --shard 2/2 --list)"
all_real="$(cd "$REAL_REPO" && bash tests/run-all.sh --changed "$REAL_BASE" --list)"
if grep -Fxq 'mode=fast' <<<"$real_plan" \
   && grep -Fxq 'total_weight=192' <<<"$real_plan" \
   && grep -Fxq 'fast_shard_total=2' <<<"$real_plan" \
   && diff -q <(printf '%s\n' "$all_real" | env LC_ALL=C sort) <(printf '%s\n%s\n' "$s1_real" "$s2_real" | awk 'NF' | env LC_ALL=C sort) >/dev/null; then
  ok "real run-all.sh --changed + --shard 1/2,2/2 matches ci-plan.sh weight (192s -> 2 shards)"
else
  no "real run-all.sh --changed + --shard integration failed (plan=$real_plan)"
fi

echo "[6] Workflow YAML invariants and negative controls"
check_workflow() {
  local wf="$1"
  local errs=""
  add_err() { errs="${errs}${1}; "; }

  # 1. Every uses: action must be pinned to a 40-char hex SHA.
  local unpinned
  unpinned="$(awk '
    /^[[:space:]]*#/ { next }
    /^[[:space:]]*(-[[:space:]]*)?uses:[[:space:]]*/ {
      line = $0
      sub(/#.*$/, "", line)
      sub(/^[[:space:]]*(-[[:space:]]*)?uses:[[:space:]]*/, "", line)
      gsub(/[[:space:]]+$/, "", line)
      if (line !~ /@[0-9a-f]{40}$/) print NR ": " line
    }' "$wf")"
  [ -z "$unpinned" ] || add_err "unpinned uses ($unpinned)"

  # 2. Least-privilege permissions: contents: read, no write scopes, no pull_request_target (skip comments).
  grep -qE '^permissions:' "$wf" || add_err "missing permissions block"
  grep -qE '^[[:space:]]+contents:[[:space:]]*read([[:space:]]|$)' "$wf" || add_err "missing contents: read"
  if awk '!/^[[:space:]]*#/ && ($0 ~ /:[[:space:]]*write([[:space:]]|$)/ || /write-all/) { f=1 } END { exit !f }' "$wf"; then
    add_err "forbidden write permission"
  fi
  if awk '!/^[[:space:]]*#/ && /pull_request_target/ { f=1 } END { exit !f }' "$wf"; then
    add_err "forbidden pull_request_target"
  fi

  # 3. Triggers: pull_request (+ ready_for_review), push master + v*, schedule 0 21 * * *, workflow_dispatch.
  grep -qE '^[[:space:]]+pull_request:' "$wf" || add_err "missing pull_request trigger"
  grep -qE 'ready_for_review' "$wf" || add_err "missing ready_for_review PR event type"
  grep -qE '^[[:space:]]+types:.*[[ ,]labeled[],]' "$wf" || add_err "missing labeled PR event type (the macos label must re-plan)"
  grep -qF "PR_MACOS_LABEL: \${{ contains(github.event.pull_request.labels.*.name, 'macos') }}" "$wf" \
    || add_err "plan does not pass the macos label to ci-plan.sh"
  grep -qE '^[[:space:]]+branches:[[:space:]]*\[master\]' "$wf" || add_err "missing push master branch"
  grep -qE "^[[:space:]]+tags:[[:space:]]*\['v\*'\]" "$wf" || add_err "missing push v* tag"
  grep -qE '^[[:space:]]+schedule:' "$wf" || add_err "missing schedule trigger"
  grep -qE "cron:[[:space:]]*'0 21 \* \* \*'" "$wf" || add_err "missing nightly cron 0 21 * * *"
  grep -qE '^[[:space:]]+workflow_dispatch:' "$wf" || add_err "missing workflow_dispatch trigger"

  # 4. Concurrency never cancels non-PR events (schedule, push, tag, workflow_dispatch).
  grep -qF 'github.event.pull_request.number || github.run_id' "$wf" || add_err "concurrency group missing run_id fallback"
  grep -qF "cancel-in-progress: \${{ github.event_name == 'pull_request' && (github.event.action != 'labeled' || (github.event.label.name == 'macos' && !github.event.pull_request.draft)) }}" "$wf" \
    || add_err "cancel-in-progress not PR-only, or an unrelated label cancels a running run"

  # 5. Zero ${{ ... }} expressions inside any run: block (env-var injection safety).
  local expr_in_run
  expr_in_run="$(awk '
    /^[[:space:]]*#/ { next }
    {
      if (in_run) {
        match($0, /^[ ]*/)
        cur = RLENGTH
        if ($0 ~ /^[[:space:]]*$/) next
        if (cur <= run_indent) {
          in_run = 0
        } else {
          if (index($0, "${{") > 0) print NR ": " $0
          next
        }
      }
      if ($0 ~ /^[[:space:]]*(-[[:space:]]*)?run:[[:space:]]*(\||>)/) {
        match($0, /^[ ]*/)
        run_indent = RLENGTH
        in_run = 1
      } else if ($0 ~ /^[[:space:]]*(-[[:space:]]*)?run:[[:space:]]*[^|>[:space:]]/) {
        if (index($0, "${{") > 0) print NR ": " $0
      }
    }' "$wf")"
  [ -z "$expr_in_run" ] || add_err "expression inside run: ($expr_in_run)"

  # 6. Required jobs and lint coverage.
  grep -qE '^  lint:' "$wf" || add_err "missing lint job"
  grep -qE '^  changes:' "$wf" || add_err "missing changes job"
  grep -qE '^  plan:' "$wf" || add_err "missing plan job"
  grep -qE '^  test-docs:' "$wf" || add_err "missing test-docs job"
  grep -qE '^  test-fast:' "$wf" || add_err "missing test-fast job"
  grep -qE '^  test:' "$wf" || add_err "missing test job"
  grep -qE '^  test-summary:' "$wf" || add_err "missing test-summary job"
  grep -qF 'name: test (summary)' "$wf" || add_err "missing test (summary) name"

  local req_lint
  for req_lint in \
    scripts/check-owners.sh \
    scripts/secret-scan.sh \
    scripts/check-no-tenant-leak.sh \
    tests/test-mktemp-template-guard.sh \
    tests/test-registry-freshness-guard.sh \
    tests/test-no-personal-paths.sh \
    tests/test-bash32-parse.sh \
    tests/test-pipefail-sigpipe-lint.sh \
    tests/test-locale-temp-env-lint.sh \
    tests/test-agent-text-links.sh \
    tests/test-runtime-manifest-parity.sh \
    tests/test-count-claims.sh \
    tests/test-desc-parity.sh \
    tests/test-listing-budget.sh \
    tests/test-settings-parity.sh \
    tests/test-suppression-creep.sh \
    tests/test-hard-rules-enforcers.sh; do
    grep -qF "$req_lint" "$wf" || add_err "lint job missing $req_lint"
  done

  # 7. Planner + lint unconditionality + dynamic matrices + summary decision gates.
  if awk '
    /^  lint:/ { in_lint=1; next }
    /^  [a-zA-Z0-9_-]+:/ { in_lint=0 }
    in_lint && /^    if:/ { f=1 }
    END { exit !f }
  ' "$wf"; then
    add_err "lint job must not have a job-level if: condition"
  fi
  grep -qF 'tests/lib/ci-plan.sh' "$wf" || add_err "plan job missing ci-plan.sh"
  if awk '!/^[[:space:]]*#/ && /&&[[:space:]]*0[[:space:]]*\|\|/ { f=1 } END { exit !f }' "$wf"; then
    add_err "falsy zero expression (&& 0 ||) in workflow"
  fi
  if ! awk '
    /^  plan:/ { in_plan=1; next }
    /^  [a-zA-Z0-9_-]+:/ { in_plan=0 }
    in_plan && /^[[:space:]]*fetch-depth:[[:space:]]*0([[:space:]]|$)/ { ok=1 }
    END { exit !ok }
  ' "$wf"; then
    add_err "plan job missing fetch-depth: 0"
  fi
  grep -qF 'fromJson(needs.plan.outputs.matrix_os)' "$wf" || add_err "missing dynamic matrix_os"
  grep -qF 'fromJson(needs.plan.outputs.fast_shards)' "$wf" || add_err "missing dynamic fast_shards"
  grep -qF -- '--changed "$PR_BASE_SHA" --shard "${RUN_ALL_SHARD:-1/1}"' "$wf" || add_err "test-fast missing --changed + --shard"

  if ! awk '
    /^  test-summary:/ { in_sum=1; next }
    /^  [a-zA-Z0-9_-]+:/ { in_sum=0 }
    in_sum && /^    if:[[:space:]]*always\(\)([[:space:]]*(#.*)?)?$/ { ok=1 }
    END { exit !ok }
  ' "$wf"; then
    add_err "test-summary job missing if: always()"
  fi
  local sum_body
  sum_body="$(awk '
    /^  test-summary:/ { in_sum=1; next }
    /^  [a-zA-Z0-9_-]+:/ { in_sum=0 }
    in_sum && !/^[[:space:]]*#/ { print }
  ' "$wf")"
  grep -qF 'needs: [changes, plan, lint, test-docs, test-fast, test]' <<<"$sum_body" || add_err "test-summary needs missing changes/plan/lint/test-docs/test-fast/test"
  grep -qF '[ "$CHANGES_RESULT" = "success" ]' <<<"$sum_body" || add_err "test-summary does not gate CHANGES_RESULT"
  grep -qF '[ "$DOCS_RESULT" = "success" ]' <<<"$sum_body" || add_err "test-summary does not gate DOCS_RESULT"
  grep -qF '[ "$PLAN_RESULT" = "success" ]' <<<"$sum_body" || add_err "test-summary does not gate PLAN_RESULT"
  grep -qF '[ "$LINT_RESULT" = "success" ]' <<<"$sum_body" || add_err "test-summary does not gate LINT_RESULT"
  grep -qE 'fast\)[[:space:]]*\[ "\$FAST_RESULT" = "success" \]' <<<"$sum_body" || add_err "test-summary fast arm does not gate FAST_RESULT"
  grep -qE 'sharded\)[[:space:]]*\[ "\$SHARD_RESULT" = "success" \]' <<<"$sum_body" || add_err "test-summary sharded arm does not gate SHARD_RESULT"
  grep -qF 'MACOS_REASON: ${{ needs.plan.outputs.macos_reason }}' <<<"$sum_body" || add_err "test-summary does not read the macOS skip reason"
  grep -qF 'echo "macos: ${MACOS_LANE:-none}' <<<"$sum_body" || add_err "test-summary does not report the macOS lane"
  grep -qF 'MACOS_LANE: ${{ needs.plan.outputs.macos }}' <<<"$sum_body" || add_err "test-summary does not read the macOS lane"
  grep -qF 'macos: ${{ steps.decide.outputs.macos }}' "$wf" || add_err "plan does not output macos"
  grep -qF 'macos_reason: ${{ steps.decide.outputs.macos_reason }}' "$wf" || add_err "plan does not output macos_reason"

  # 7b. Docs-only lane: plan and the matrix skip only when `changes` says so, the filter fails
  # closed, and its greps read here-strings (a closed grep -q would SIGPIPE a pipe under pipefail).
  local changes_body
  changes_body="$(awk '
    /^  changes:/ { inj=1; next }
    /^  [a-zA-Z0-9_-]+:/ { inj=0 }
    inj && !/^[[:space:]]*#/ { print }
  ' "$wf")"
  grep -qF -- '--no-renames' <<<"$changes_body" || add_err "changes filter must diff with --no-renames"
  grep -qF 'GIT_CONFIG_KEY_0=diff.renames' <<<"$changes_body" || add_err "changes filter must run the selector with diff.renames=false"
  grep -qF 'EVENT_NAME" = "pull_request"' <<<"$changes_body" || add_err "changes filter must gate on the pull_request event"
  grep -qF 'bin/test-affected' <<<"$changes_body" || add_err "changes filter must consult bin/test-affected"
  grep -qF '[ "$PR_MACOS_LABEL" = "true" ] && [ "$PR_DRAFT" != "true" ]' <<<"$changes_body" \
    || add_err "changes filter lets a labelled ready PR skip macOS as docs-only"
  grep -qF "PR_MACOS_LABEL: \${{ contains(github.event.pull_request.labels.*.name, 'macos') }}" <<<"$changes_body" \
    || add_err "changes filter does not read the macos label"
  if grep -qE 'printf .*\|[[:space:]]*grep' <<<"$changes_body"; then
    add_err "changes filter pipes printf into grep (use a here-string)"
  fi
  if ! awk '
    /^  plan:/ { in_p=1; next }
    /^  [a-zA-Z0-9_-]+:/ { in_p=0 }
    in_p && /^    if:.*docs_only != .true./ { ok=1 }
    END { exit !ok }
  ' "$wf"; then
    add_err "plan job must skip when docs_only is true"
  fi
  if ! awk '
    /^  test-docs:/ { in_d=1; next }
    /^  [a-zA-Z0-9_-]+:/ { in_d=0 }
    in_d && /^    if:.*docs_only == .true./ { ok=1 }
    END { exit !ok }
  ' "$wf"; then
    add_err "test-docs job must run only when docs_only is true"
  fi

  # 8. uv cache and lib/stats virtualenv pre-warm before run-all.sh in both test-fast and test jobs.
  local uv_job job_body prewarm_ln runall_ln
  for uv_job in test-fast test; do
    job_body="$(awk -v j="$uv_job" '
      $0 ~ "^  " j ":" { inj=1; next }
      /^  [a-zA-Z0-9_-]+:/ { inj=0 }
      inj && !/^[[:space:]]*#/ { print }
    ' "$wf")"
    grep -qE '^[[:space:]]+enable-cache:[[:space:]]*true([[:space:]]|$)' <<<"$job_body" \
      || add_err "$uv_job missing setup-uv enable-cache: true"
    grep -qE '^[[:space:]]+cache-dependency-glob:[[:space:]]*lib/stats/uv\.lock([[:space:]]|$)' <<<"$job_body" \
      || add_err "$uv_job missing setup-uv cache-dependency-glob: lib/stats/uv.lock"
    grep -qF 'uv sync --project lib/stats --frozen' <<<"$job_body" \
      || add_err "$uv_job missing lib/stats uv sync --frozen pre-warm"
    prewarm_ln="$(awk '/uv sync --project lib\/stats --frozen/{ print NR; exit }' <<<"$job_body")"
    runall_ln="$(awk '/tests\/run-all\.sh/{ print NR; exit }' <<<"$job_body")"
    if [ -n "$prewarm_ln" ] && [ -n "$runall_ln" ] && [ "$prewarm_ln" -ge "$runall_ln" ]; then
      add_err "$uv_job runs tests/run-all.sh before uv sync pre-warm"
    fi
  done

  if [ -n "$errs" ]; then
    printf '%s\n' "$errs"
    return 1
  fi
  return 0
}

wf_errs="$(check_workflow "$WF")"
if [ $? -eq 0 ]; then
  ok "live .github/workflows/test.yml passes all YAML and security invariants"
else
  no "live .github/workflows/test.yml failed invariants: $wf_errs"
fi

if command -v actionlint >/dev/null 2>&1; then
  if al_out="$(actionlint -shellcheck shellcheck "$WF" 2>&1)"; then
    ok "actionlint + shellcheck pass on .github/workflows/test.yml"
  else
    no "actionlint failed: $al_out"
  fi
fi

# Negative controls on check_workflow: planted regressions must fail.
neg_mut() {
  local label="$1" mut_file="$2"
  local m_err
  if m_err="$(check_workflow "$mut_file")"; then
    no "negative control did not fail: $label"
  else
    ok "negative control rejected: $label ($m_err)"
  fi
}

M1="$TMP/mut-unpinned.yml"
sed 's/@b4ffde65f46336ab88eb53be808477a3936bae11/@v4/' "$WF" > "$M1"
neg_mut "unpinned action tag @v4" "$M1"

M2="$TMP/mut-write-perm.yml"
sed 's/contents: read/contents: write/' "$WF" > "$M2"
neg_mut "excess contents: write permission" "$M2"
m2_err="$(check_workflow "$M2" || true)"
if grep -qF "forbidden write permission" <<<"$m2_err"; then
  ok "negative control M2 specifically triggered forbidden write permission"
else
  no "negative control M2 did not trigger forbidden write permission (got: $m2_err)"
fi

M3="$TMP/mut-no-schedule.yml"
grep -v -E 'schedule:|cron:' "$WF" > "$M3"
neg_mut "missing nightly schedule" "$M3"

M4="$TMP/mut-summary-no-lint.yml"
sed 's/needs: \[changes, plan, lint, test-docs, test-fast, test\]/needs: [changes, plan, test-docs, test-fast, test]/' "$WF" > "$M4"
neg_mut "test-summary missing lint gate" "$M4"

M5="$TMP/mut-expr-inject.yml"
awk '{ print } /Verify jq available/ { print "        run: echo ${{ github.event.pull_request.title }}" }' "$WF" > "$M5"
neg_mut "expression injection inside run:" "$M5"

M6="$TMP/mut-plan-shallow.yml"
awk '
  /^  plan:/ { in_plan=1 }
  /^  [a-zA-Z0-9_-]+:/ && !/^  plan:/ { in_plan=0 }
  in_plan && /fetch-depth: 0/ { print "          fetch-depth: ${{ github.event_name == '\''pull_request'\'' && 0 || 1 }}"; next }
  { print }
' "$WF" > "$M6"
neg_mut "falsy-zero shallow fetch-depth in plan" "$M6"
m6_err="$(check_workflow "$M6" || true)"
if grep -qF "falsy zero expression" <<<"$m6_err" && grep -qF "plan job missing fetch-depth: 0" <<<"$m6_err"; then
  ok "negative control M6 triggered both falsy-zero check and plan fetch-depth check"
else
  no "negative control M6 missing expected errors (got: $m6_err)"
fi

M7="$TMP/mut-summary-no-always.yml"
awk '
  /^  test-summary:/ { in_sum=1 }
  /^  [a-zA-Z0-9_-]+:/ && !/^  test-summary:/ { in_sum=0 }
  in_sum && /^    if:[[:space:]]*always\(\)/ { next }
  { print }
' "$WF" > "$M7"
neg_mut "test-summary missing if: always()" "$M7"
m7_err="$(check_workflow "$M7" || true)"
if grep -qF "test-summary job missing if: always()" <<<"$m7_err"; then
  ok "negative control M7 specifically triggered missing if: always()"
else
  no "negative control M7 missing expected error (got: $m7_err)"
fi

M8="$TMP/mut-summary-no-plan.yml"
awk '
  /^  test-summary:/ { in_sum=1 }
  /^  [a-zA-Z0-9_-]+:/ && !/^  test-summary:/ { in_sum=0 }
  in_sum { gsub(/\[ "\$PLAN_RESULT" = "success" \]/, "true") }
  { print }
' "$WF" > "$M8"
neg_mut "test-summary PLAN_RESULT gate bypassed" "$M8"
m8_err="$(check_workflow "$M8" || true)"
if grep -qF "test-summary does not gate PLAN_RESULT" <<<"$m8_err"; then
  ok "negative control M8 specifically triggered PLAN_RESULT gate check"
else
  no "negative control M8 missing expected error (got: $m8_err)"
fi

M9="$TMP/mut-summary-no-fast.yml"
awk '
  /^  test-summary:/ { in_sum=1 }
  /^  [a-zA-Z0-9_-]+:/ && !/^  test-summary:/ { in_sum=0 }
  in_sum { gsub(/\[ "\$FAST_RESULT" = "success" \]/, "true") }
  { print }
' "$WF" > "$M9"
neg_mut "test-summary fast arm bypassed" "$M9"
m9_err="$(check_workflow "$M9" || true)"
if grep -qF "test-summary fast arm does not gate FAST_RESULT" <<<"$m9_err"; then
  ok "negative control M9 specifically triggered fast arm check"
else
  no "negative control M9 missing expected error (got: $m9_err)"
fi

M10="$TMP/mut-summary-no-sharded.yml"
awk '
  /^  test-summary:/ { in_sum=1 }
  /^  [a-zA-Z0-9_-]+:/ && !/^  test-summary:/ { in_sum=0 }
  in_sum { gsub(/\[ "\$SHARD_RESULT" = "success" \]/, "true") }
  { print }
' "$WF" > "$M10"
neg_mut "test-summary sharded arm bypassed" "$M10"
m10_err="$(check_workflow "$M10" || true)"
if grep -qF "test-summary sharded arm does not gate SHARD_RESULT" <<<"$m10_err"; then
  ok "negative control M10 specifically triggered sharded arm check"
else
  no "negative control M10 missing expected error (got: $m10_err)"
fi

M11="$TMP/mut-lint-conditional.yml"
awk '
  { print }
  /^  lint:/ { print "    if: github.event_name == '\''pull_request'\''" }
' "$WF" > "$M11"
neg_mut "lint job gated by if: condition" "$M11"
m11_err="$(check_workflow "$M11" || true)"
if grep -qF "lint job must not have a job-level if: condition" <<<"$m11_err"; then
  ok "negative control M11 specifically triggered unconditional lint check"
else
  no "negative control M11 missing expected error (got: $m11_err)"
fi

M12="$TMP/mut-no-uv-cache.yml"
awk '
  /^  test-fast:/ { inj=1 }
  /^  [a-zA-Z0-9_-]+:/ && !/^  test-fast:/ { inj=0 }
  inj && /^[[:space:]]+enable-cache:[[:space:]]*true/ { next }
  { print }
' "$WF" > "$M12"
neg_mut "test-fast missing setup-uv enable-cache" "$M12"
m12_err="$(check_workflow "$M12" || true)"
if grep -qF "test-fast missing setup-uv enable-cache: true" <<<"$m12_err"; then
  ok "negative control M12 specifically triggered missing setup-uv enable-cache"
else
  no "negative control M12 missing expected error (got: $m12_err)"
fi

M13="$TMP/mut-no-uv-prewarm.yml"
awk '
  /^  test:/ { inj=1 }
  /^  [a-zA-Z0-9_-]+:/ && !/^  test:/ { inj=0 }
  inj && /uv sync --project lib\/stats --frozen/ { next }
  { print }
' "$WF" > "$M13"
neg_mut "test missing lib/stats uv sync pre-warm" "$M13"
m13_err="$(check_workflow "$M13" || true)"
if grep -qF "test missing lib/stats uv sync --frozen pre-warm" <<<"$m13_err"; then
  ok "negative control M13 specifically triggered missing uv sync pre-warm"
else
  no "negative control M13 missing expected error (got: $m13_err)"
fi

M14="$TMP/mut-no-uv-glob.yml"
awk '
  /^  test:/ { inj=1 }
  /^  [a-zA-Z0-9_-]+:/ && !/^  test:/ { inj=0 }
  inj && /^[[:space:]]+cache-dependency-glob:/ { next }
  { print }
' "$WF" > "$M14"
neg_mut "test missing cache-dependency-glob" "$M14"
m14_err="$(check_workflow "$M14" || true)"
if grep -qF "test missing setup-uv cache-dependency-glob: lib/stats/uv.lock" <<<"$m14_err"; then
  ok "negative control M14 specifically triggered missing cache-dependency-glob"
else
  no "negative control M14 missing expected error (got: $m14_err)"
fi

# Docs-only lane negative controls: each mutation must be rejected by check_workflow.
M15="$TMP/mut-no-renames.yml"
sed 's/ --no-renames//' "$WF" > "$M15"
neg_mut "changes filter without --no-renames" "$M15"

M16="$TMP/mut-printf-grep.yml"
sed "s/! grep -Evq \"\$inert\" <<<\"\$files\"/! printf '%s\\\\n' \"\$files\" | grep -Evq \"\$inert\"/" "$WF" > "$M16"  # pipefail-ok: the pipe is sed replacement text, never run here
neg_mut "changes filter pipes printf into grep" "$M16"

M17="$TMP/mut-plan-no-skip.yml"
sed "s/    if: needs.changes.outputs.docs_only != 'true'//" "$WF" > "$M17"
neg_mut "plan job does not skip on docs_only" "$M17"

M18="$TMP/mut-docs-no-gate.yml"
sed "s/    if: needs.changes.outputs.docs_only == 'true'//" "$WF" > "$M18"
neg_mut "test-docs job runs on every PR" "$M18"

M19="$TMP/mut-summary-no-docs-gate.yml"
sed 's/\[ "\$DOCS_RESULT" = "success" \]/true/' "$WF" > "$M19"
neg_mut "test-summary ignores the test-docs result" "$M19"

# macOS lane negative controls.
M20="$TMP/mut-no-labeled.yml"
sed 's/, labeled\]/]/' "$WF" > "$M20"
neg_mut "PR types drop labeled" "$M20"

M21="$TMP/mut-no-label-env.yml"
grep -v 'PR_MACOS_LABEL:' "$WF" > "$M21"
neg_mut "plan drops the macos label input" "$M21"

M22="$TMP/mut-summary-silent-macos.yml"
grep -v 'echo "macos: ' "$WF" > "$M22"
neg_mut "test-summary stops reporting the macOS lane" "$M22"

M23="$TMP/mut-any-label-cancels.yml"
sed "s/cancel-in-progress: .*/cancel-in-progress: \${{ github.event_name == 'pull_request' }}/" "$WF" > "$M23"
neg_mut "any label cancels a running run" "$M23"

M24="$TMP/mut-label-docs-only.yml"
sed 's/if \[ "\$PR_MACOS_LABEL" = "true" \] && \[ "\$PR_DRAFT" != "true" \]; then/if false; then/' "$WF" > "$M24"
neg_mut "changes filter ignores the macos label" "$M24"

for k in '      macos: ' '      macos_reason: ' '          MACOS_LANE: '; do
  mk="$TMP/mut-drop-$(tr -dc 'a-zA-Z_' <<<"$k").yml"
  grep -vF -- "$k" "$WF" > "$mk"
  neg_mut "workflow drops '${k# *}'" "$mk"
done

# The changes step itself: a ready PR with the macos label is never docs-only.
CH_SCRIPT="$TMP/changes-step.sh"
awk '
  /name: Detect a docs-only change/ { in_step=1 }
  in_step && /^[[:space:]]*run:[[:space:]]*\|/ { match($0, /^[ ]*/); ri=RLENGTH; in_run=1; next }
  in_run {
    if ($0 ~ /^[[:space:]]*$/) { print ""; next }
    match($0, /^[ ]*/)
    if (RLENGTH <= ri) exit
    if (!mi) mi = RLENGTH
    print substr($0, mi + 1)
  }
' "$WF" > "$CH_SCRIPT"
DREPO="$TMP/docs-repo"
cp -R "$REAL_REPO" "$DREPO"
DBASE="$(git -C "$DREPO" rev-parse HEAD)"
mkdir -p "$DREPO/docs/scratch"
printf 'note\n' > "$DREPO/docs/scratch/note.md"
git -C "$DREPO" add docs/scratch/note.md
git -C "$DREPO" commit -q -m "docs: add note"
changes_case() {
  local label="$1" want="$2" out="$TMP/changes-out.txt"
  shift 2
  : > "$out"
  (cd "$DREPO" && env EVENT_NAME=pull_request BASE_SHA="$DBASE" GITHUB_OUTPUT="$out" "$@" bash -eo pipefail "$CH_SCRIPT" >/dev/null 2>&1)
  if grep -qx "docs_only=$want" "$out"; then
    ok "changes step: $label -> docs_only=$want"
  else
    no "changes step: $label -> want docs_only=$want, got '$(cat "$out")'"
  fi
}
changes_case "docs-only diff, no label" true PR_DRAFT=false PR_MACOS_LABEL=false
changes_case "docs-only diff, macos label on a ready PR" false PR_DRAFT=false PR_MACOS_LABEL=true
changes_case "docs-only diff, macos label on a draft" true PR_DRAFT=true PR_MACOS_LABEL=true

echo "[7] Behavioral test of extracted test-summary run: block"
SUM_SCRIPT="$TMP/test-summary.sh"
awk '
  /^  test-summary:/ { in_sum=1; next }
  /^  [a-zA-Z0-9_-]+:/ { in_sum=0; in_run=0 }
  in_sum && /^[[:space:]]*run:[[:space:]]*\|/ {
    match($0, /^[ ]*/)
    run_indent = RLENGTH
    in_run = 1
    next
  }
  in_sum && in_run {
    if ($0 ~ /^[[:space:]]*$/) { print ""; next }
    match($0, /^[ ]*/)
    if (RLENGTH <= run_indent) { in_run = 0; next }
    if (min_ind == 0) min_ind = RLENGTH
    print substr($0, min_ind + 1)
  }
' "$WF" > "$SUM_SCRIPT"

if [ -s "$SUM_SCRIPT" ]; then
  ok "extracted test-summary run: script from .github/workflows/test.yml"
else
  no "failed to extract test-summary run: script"
fi

run_summary_case() {
  local label="$1" want_zero="$2" plan_r="$3" lint_r="$4" mode="$5" fast_r="$6" shard_r="$7"
  local changes_r="${8:-success}" docs_only="${9:-false}" docs_r="${10:-skipped}"
  local rc=0 out
  out="$(
    env \
      CHANGES_RESULT="$changes_r" \
      DOCS_ONLY="$docs_only" \
      DOCS_RESULT="$docs_r" \
      PLAN_RESULT="$plan_r" \
      LINT_RESULT="$lint_r" \
      LANE_MODE="$mode" \
      FAST_RESULT="$fast_r" \
      SHARD_RESULT="$shard_r" \
      MATRIX_OS='["ubuntu-latest","macos-latest"]' \
      FAST_SHARD_TOTAL="2" \
      bash -eo pipefail "$SUM_SCRIPT" 2>&1
  )" || rc=$?
  if [ "$want_zero" = "0" ]; then
    if [ "$rc" -eq 0 ]; then
      ok "summary matrix ($label) -> exit 0"
    else
      no "summary matrix ($label) expected exit 0, got rc=$rc ($out)"
    fi
  else
    if [ "$rc" -ne 0 ]; then
      ok "summary matrix ($label) -> exit $rc (rejected)"
    else
      no "summary matrix ($label) expected non-zero, got rc=0 ($out)"
    fi
  fi
}

run_summary_case "fast pass"           0 "success" "success" "fast"    "success" "skipped"
run_summary_case "sharded pass"        0 "success" "success" "sharded" "skipped" "success"
run_summary_case "lint fail (fast)"    1 "success" "failure" "fast"    "success" "skipped"
run_summary_case "lint fail (sharded)" 1 "success" "failure" "sharded" "skipped" "success"
run_summary_case "plan fail"           1 "failure" "success" "fast"    "success" "skipped"
run_summary_case "fast fail"           1 "success" "success" "fast"    "failure" "skipped"
run_summary_case "fast skipped"        1 "success" "success" "fast"    "skipped" "success"
run_summary_case "sharded fail"        1 "success" "success" "sharded" "skipped" "failure"
run_summary_case "sharded skipped"     1 "success" "success" "sharded" "success" "skipped"
run_summary_case "empty mode"          1 "success" "success" ""        "success" "success"
run_summary_case "unknown mode"        1 "success" "success" "bogus"   "success" "success"
run_summary_case "changes fail"        1 "success" "success" "fast"    "success" "skipped" "failure"
run_summary_case "changes skipped"     1 "success" "success" "fast"    "success" "skipped" "skipped"
# Docs-only lane: plan and the matrix are skipped, test-docs must have run and passed.
run_summary_case "docs-only pass"      0 "skipped" "success" ""        "skipped" "skipped" "success" "true" "success"
run_summary_case "docs-only lint fail" 1 "skipped" "failure" ""        "skipped" "skipped" "success" "true" "success"
run_summary_case "docs-only job fail"  1 "skipped" "success" ""        "skipped" "skipped" "success" "true" "failure"
run_summary_case "docs-only job skipped" 1 "skipped" "success" ""      "skipped" "skipped" "success" "true" "skipped"
run_summary_case "docs-only but fast ran" 1 "skipped" "success" ""     "success" "skipped" "success" "true" "success"
run_summary_case "docs-only but plan ran" 1 "success" "success" "fast" "skipped" "skipped" "success" "true" "success"
run_summary_case "plan skipped, not docs-only" 1 "skipped" "success" "" "skipped" "skipped" "success" "false" "skipped"

# A PR that skips macOS on purpose passes and says why; a macOS run writes no skip note.
macos_summary() {
  local lane="$1" step="$TMP/step-summary-$1.md"
  : > "$step"
  env CHANGES_RESULT=success DOCS_ONLY=false DOCS_RESULT=skipped PLAN_RESULT=success \
    LINT_RESULT=success LANE_MODE=fast FAST_RESULT="${FAST_OVERRIDE:-success}" SHARD_RESULT=skipped \
    MATRIX_OS='["ubuntu-latest"]' FAST_SHARD_TOTAL=1 MACOS_LANE="$lane" \
    MACOS_REASON="fixture reason" GITHUB_STEP_SUMMARY="$step" \
    bash -eo pipefail "$SUM_SCRIPT" 2>&1
}
if ms_out="$(macos_summary skip)" && grep -qF "macos: skip (fixture reason)" <<<"$ms_out" \
  && grep -qF "macOS skipped on purpose: fixture reason" "$TMP/step-summary-skip.md"; then
  ok "summary passes a macOS-skipped PR and names the reason"
else
  no "summary on macOS skip: rc or note wrong ($ms_out)"
fi
if ! mf_out="$(FAST_OVERRIDE=failure macos_summary skip)"; then
  ok "summary still fails a macOS-skipped PR whose ubuntu job failed"
else
  no "summary passed a macOS-skipped PR with a failed ubuntu job ($mf_out)"
fi
if mr_out="$(macos_summary run)" && grep -qF "macos: run (fixture reason)" <<<"$mr_out" \
  && [ ! -s "$TMP/step-summary-run.md" ]; then
  ok "summary on a macOS run writes no skip note"
else
  no "summary on macOS run: unexpected note or rc ($mr_out)"
fi

echo ""
if [ "$FAIL" -gt 0 ]; then
  echo "test-ci-test-workflow: $PASS passed, $FAIL FAILED" >&2
  exit 1
fi
echo "test-ci-test-workflow: all $PASS passed"
