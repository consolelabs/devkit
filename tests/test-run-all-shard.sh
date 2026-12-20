#!/usr/bin/env bash
# run-all.sh --shard <k>/<n> must partition suites by recorded time with complete coverage,
# zero overlap, automatic pickup of unlisted suites, and serial-lane preservation inside each shard.
set -uo pipefail
DIR="$(cd "$(dirname "$0")/.." && pwd)"
RA="$DIR/tests/run-all.sh"
pass=0; fail=0
ok() { echo "  ok: $*"; pass=$((pass + 1)); }
no() { echo "  FAIL: $*" >&2; fail=$((fail + 1)); }

export KIT_RUN_ALL=1
unset RUN_ALL_TIMINGS_FILE RUN_ALL_SHARD GITHUB_EVENT_NAME GITHUB_REF

TMP="$(mktemp -d "${TMPDIR:-/tmp}/kit-shard.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT

# check_partition <expected_file> <combined_file>: exits 0 iff combined has no duplicates and equals expected.
check_partition() {
  local exp="$1" comb="$2"
  local n_exp n_comb n_uniq
  n_exp="$(wc -l <"$exp" | tr -d ' ')"
  n_comb="$(wc -l <"$comb" | tr -d ' ')"
  n_uniq="$(env LC_ALL=C sort -u "$comb" | wc -l | tr -d ' ')"
  [ "$n_comb" -eq "$n_uniq" ] || return 1
  [ "$n_exp" -eq "$n_uniq" ] || return 2
  diff -q <(env LC_ALL=C sort "$exp") <(env LC_ALL=C sort "$comb") >/dev/null 2>&1 || return 3
  return 0
}

echo "[1] real repo: shards cover all suites with no overlap for n = 1..8"
EXPECTED="$TMP/real-expected"
# In CI on Linux a shard leaves out the suites the workflow's lint job runs (case [8]).
LINT_JOB="$TMP/lint-job"
: >"$LINT_JOB"
if [ "$(uname -s)" = Linux ] && [ -n "${CI:-}" ]; then
  sed -n '/checks=(/,/)/p' "$DIR/.github/workflows/test.yml" | grep -oE 'tests/test-[^ /]*\.sh' >"$LINT_JOB" || true
fi
(
  cd "$DIR" || exit 1
  # shellcheck source=tests/lib/suites.sh
  source "$DIR/tests/lib/suites.sh"
  for s in $(suite_list); do
    grep -q '^# runner:' "$s" && continue
    grep -qxF "$s" "$LINT_JOB" && continue
    printf '%s\n' "$s"
  done
) | env LC_ALL=C sort >"$EXPECTED"
TOTAL_REAL="$(wc -l <"$EXPECTED" | tr -d ' ')"
if [ "$TOTAL_REAL" -gt 0 ]; then
  ok "collected $TOTAL_REAL non-runner suites from repo"
else
  no "expected non-empty repo suite list"
fi

for n in 1 2 3 4 5 6 7 8; do
  comb="$TMP/real-n$n"
  : >"$comb"
  bad_rc=0
  for k in $(seq 1 "$n"); do
    out="$TMP/real-n$n-k$k"
    if ! bash "$RA" --all --shard "$k/$n" --list >"$out" 2>"$TMP/real-err"; then
      bad_rc=1
    fi
    cat "$out" >>"$comb"
  done
  if [ "$bad_rc" -eq 0 ] && check_partition "$EXPECTED" "$comb"; then
    ok "n=$n covers all $TOTAL_REAL suites with zero overlap"
  else
    no "n=$n failed partition check (bad_rc=$bad_rc err=$(cat "$TMP/real-err"))"
  fi
done

echo "[2] negative control: partition checker catches both overlap and a missing suite"
cp "$EXPECTED" "$TMP/neg-dup"
head -1 "$EXPECTED" >>"$TMP/neg-dup"
sed '$d' "$EXPECTED" >"$TMP/neg-miss"
if ! check_partition "$EXPECTED" "$TMP/neg-dup" && ! check_partition "$EXPECTED" "$TMP/neg-miss"; then
  ok "partition checker rejects duplicate and missing suites"
else
  no "partition checker failed to catch planted duplicate or missing suite"
fi

# Build a throwaway fixture kit to test execution, balancing, unlisted suites, serial lane, and errors.
mkkit() {
  local d="$1"
  mkdir -p "$d/tests/lib"
  cp "$RA" "$d/tests/run-all.sh"
  cp "$DIR/tests/lib/job-count.sh" "$DIR/tests/lib/suites.sh" "$DIR/tests/lib/timeout.sh" "$d/tests/lib/"
  cat >"$d/tests/lib/run-lock.sh" <<'EOF'
run_lock_acquire() {
  if [ -n "${SHARD_TEST_LOCK_MARK:-}" ]; then : >"$SHARD_TEST_LOCK_MARK"; fi
  return 0
}
run_lock_release() { return 0; }
EOF
}

K="$TMP/kit"
mkkit "$K"
RUN_LOG="$TMP/run.log"
: >"$RUN_LOG"
for name in heavy-a heavy-b med-a med-b fast-a fast-b; do
  cat >"$K/tests/test-$name.sh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "test-$name" >>"$RUN_LOG"
exit 0
EOF
done
cat >"$K/tests/run-all.timings" <<'EOF'
# Fixture timings
test-heavy-a 100
test-heavy-b 90
test-med-a 50
test-med-b 40
test-fast-a 1
test-fast-b 0
EOF

echo "[3] load balancing places the two heaviest suites in different shards and runs every suite once"
S1="$(bash "$K/tests/run-all.sh" --all --shard 1/2 --list)"
S2="$(bash "$K/tests/run-all.sh" --all --shard 2/2 --list)"
if grep -qx 'tests/test-heavy-a.sh' <<<"$S1" && grep -qx 'tests/test-heavy-b.sh' <<<"$S2" \
   && ! grep -qx 'tests/test-heavy-b.sh' <<<"$S1" && ! grep -qx 'tests/test-heavy-a.sh' <<<"$S2"; then
  ok "heavy-a (100s) and heavy-b (90s) split across shards 1/2 and 2/2"
else
  no "unexpected 2-shard split: s1=[$S1] s2=[$S2]"
fi

: >"$RUN_LOG"
OUT1="$(bash "$K/tests/run-all.sh" --all --shard 1/2 2>/dev/null)"; RC1=$?
OUT2="$(bash "$K/tests/run-all.sh" --shard=2/2 --all 2>/dev/null)"; RC2=$?
EXP_FIX="$TMP/fix-expected"
printf 'test-fast-a\ntest-fast-b\ntest-heavy-a\ntest-heavy-b\ntest-med-a\ntest-med-b\n' >"$EXP_FIX"
if [ "$RC1" -eq 0 ] && [ "$RC2" -eq 0 ] \
   && grep -q '^run-all: shard 1/2,' <<<"$OUT1" \
   && grep -q '^run-all: shard 2/2,' <<<"$OUT2" \
   && check_partition "$EXP_FIX" "$RUN_LOG"; then
  ok "real execution across shards 1/2 and 2/2 ran every suite exactly once"
else
  no "exec failed: rc1=$RC1 rc2=$RC2 ran=$(cat "$RUN_LOG")"
fi

echo "[4] a new suite missing from tests/run-all.timings is still picked up in exactly one shard"
cat >"$K/tests/test-brand-new.sh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "test-brand-new" >>"$RUN_LOG"
exit 0
EOF
printf 'test-brand-new\n' >>"$EXP_FIX"
EXP_PATHS="$TMP/fix-paths"
sed 's|^|tests/|;s|$|.sh|' "$EXP_FIX" | env LC_ALL=C sort >"$EXP_PATHS"

new_ok=1
for n in 1 2 3 4 5 6 7 8; do
  comb="$TMP/fix-new-n$n"
  : >"$comb"
  for k in $(seq 1 "$n"); do
    bash "$K/tests/run-all.sh" --all --shard "$k/$n" --list >>"$comb" || new_ok=0
  done
  check_partition "$EXP_PATHS" "$comb" || new_ok=0
done
if [ "$new_ok" -eq 1 ]; then
  ok "new unlisted suite picked up with zero overlap for n = 1..8"
else
  no "new unlisted suite failed n = 1..8 check"
fi

: >"$RUN_LOG"
for k in 1 2 3; do
  bash "$K/tests/run-all.sh" --all --shard "$k/3" >/dev/null 2>&1 || new_ok=0
done
if [ "$new_ok" -eq 1 ] && check_partition "$EXP_FIX" "$RUN_LOG" \
   && [ "$(grep -cx 'test-brand-new' "$RUN_LOG")" = "1" ]; then
  ok "new unlisted suite actually executed in exactly one of 3 shards"
else
  no "new unlisted suite exec failed: ran=$(cat "$RUN_LOG")"
fi

echo "[5] missing timing file still partitions cleanly with zero overlap"
rm -f "$K/tests/run-all.timings"
comb="$TMP/notimings"
: >"$comb"
for k in 1 2 3; do
  bash "$K/tests/run-all.sh" --all --shard "$k/3" --list >>"$comb"
done
if check_partition "$EXP_PATHS" "$comb"; then
  ok "missing timing file falls back cleanly and covers all suites"
else
  no "missing timing file partition failed"
fi

echo "[6] serial suites stay serial inside their shard (run after the parallel batch drains)"
KS="$TMP/kit-serial"
mkkit "$KS"
ORDER_LOG="$TMP/order.log"
: >"$ORDER_LOG"
cat >"$KS/tests/test-par-slow.sh" <<EOF
#!/usr/bin/env bash
sleep 1
printf 'parallel-done\n' >>"$ORDER_LOG"
exit 0
EOF
# Assemble the header via printf so this test file itself never carries a column-0 serial tag.
printf '#!/usr/bin/env bash\n# %s: must run after parallel batch drains\nprintf '\''serial-ran\\n'\'' >>"%s"\nexit 0\n' \
  "serial" "$ORDER_LOG" >"$KS/tests/test-ser-only.sh"
cat >"$KS/tests/run-all.timings" <<'EOF'
test-par-slow 20
test-ser-only 20
EOF
# Put both into shard 1/1 and also test 2-shard split where serial suite lands in one shard.
OUTS="$(RUN_ALL_JOBS=2 bash "$KS/tests/run-all.sh" --all --shard 1/1 2>/dev/null)"; RCS=$?
FIRST_LINE="$(sed -n '1p' "$ORDER_LOG")"
SECOND_LINE="$(sed -n '2p' "$ORDER_LOG")"
if [ "$RCS" -eq 0 ] && grep -q '^run-all: shard 1/1, 2 suites, 2 at a time, 1 serial$' <<<"$OUTS" \
   && [ "$FIRST_LINE" = "parallel-done" ] && [ "$SECOND_LINE" = "serial-ran" ]; then
  ok "serial suite ran in the serial lane after parallel batch drained"
else
  no "serial check failed: rc=$RCS out=$OUTS order=$(cat "$ORDER_LOG")"
fi

echo "[7] invalid --shard values are refused (exit 64) before taking the lock or running a suite"
LOCK_MARK="$TMP/lock-mark"
: >"$RUN_LOG"
bad_ok=1
for bad in "--shard" "--shard 0/5" "--shard 6/5" "--shard 1/0" "--shard 01/5" "--shard 1/05" \
           "--shard abc" "--shard 1/" "--shard /5" "--shard 1/2/3" "--shard=bad" \
           "--shard --bogus" "--shard 1/2 --shard 2/2" "--shard 1/2 --help"; do
  rm -f "$LOCK_MARK"
  # shellcheck disable=SC2086
  ERR="$(SHARD_TEST_LOCK_MARK="$LOCK_MARK" bash "$K/tests/run-all.sh" --all $bad 2>&1 >/dev/null)"; BRC=$?
  if [ "$BRC" -ne 64 ] || [ -e "$LOCK_MARK" ] || [ -s "$RUN_LOG" ] \
     || ! grep -q 'usage: bash tests/run-all.sh' <<<"$ERR"; then
    no "invalid arg not cleanly refused: '$bad' (rc=$BRC lock=$([ -e "$LOCK_MARK" ] && echo 1 || echo 0) err=$ERR)"
    bad_ok=0
  fi
done
[ "$bad_ok" -eq 1 ] && ok "all invalid --shard forms refused with exit 64 before lock"

# A fake uname on PATH picks the OS run-all sees.
FAKEBIN="$TMP/fakebin"
mkdir -p "$FAKEBIN"
printf '#!/bin/sh\nprintf "%%s\\n" "$FAKE_UNAME"\n' >"$FAKEBIN/uname"
chmod +x "$FAKEBIN/uname"
as_os() { local os="$1"; shift; FAKE_UNAME="$os" PATH="$FAKEBIN:$PATH" "$@"; }

echo "[8] CI Linux shards drop the suites the workflow's lint job runs; macOS, local and unsharded runs keep them"
K8="$TMP/kit-lint"
mkkit "$K8"
mkdir -p "$K8/.github/workflows"
for name in lint-a lint-b other; do printf '#!/usr/bin/env bash\nexit 0\n' >"$K8/tests/test-$name.sh"; done
cat >"$K8/.github/workflows/test.yml" <<'EOF'
jobs:
  lint:
    steps:
      - run: |
          checks=(
            tests/test-lint-a.sh
            scripts/not-a-suite.sh
            tests/test-lint-b.sh
          )
  test:
    steps:
      - run: echo tests/test-other.sh
EOF
L8_LINUX="$(CI=true as_os Linux bash "$K8/tests/run-all.sh" --all --shard 1/1 --list)"
L8_MAC="$(CI=true as_os Darwin bash "$K8/tests/run-all.sh" --all --shard 1/1 --list)"
L8_NOSHARD="$(CI=true as_os Linux bash "$K8/tests/run-all.sh" --all --list)"
L8_LOCAL="$(CI='' as_os Linux bash "$K8/tests/run-all.sh" --all --shard 1/1 --list)"
O8="$(CI=true as_os Linux bash "$K8/tests/run-all.sh" --all --shard 1/1 2>/dev/null)"
if [ "$L8_LINUX" = "tests/test-other.sh" ] && grep -qE '^test-lint-a +skip \(the lint job runs it\)$' <<<"$O8" \
   && grep -q '^run-all: all 1 suites passed' <<<"$O8"; then
  ok "a Linux shard runs only the suite the lint job does not, and says why it skipped the others"
else
  no "lint-job drop: list=[$L8_LINUX] out=$O8"
fi
if [ "$(grep -c . <<<"$L8_MAC")" = 3 ] && [ "$(grep -c . <<<"$L8_NOSHARD")" = 3 ] && [ "$(grep -c . <<<"$L8_LOCAL")" = 3 ]; then
  ok "negative control: a macOS shard, an unsharded run and a local Linux shard keep all 3 suites"
else
  no "lint-job keep: mac=[$L8_MAC] noshard=[$L8_NOSHARD] local=[$L8_LOCAL]"
fi

echo "[9] a # nightly: suite in a CI --all run on a PR or branch push runs only when the change touches it"
K9="$TMP/kit-nightly"
mkkit "$K9"
mkdir -p "$K9/lib"
printf 'echo t1\n' >"$K9/lib/target.sh"
printf 'echo o1\n' >"$K9/lib/other.sh"
printf 'echo p1\n' >"$K9/lib/t+x.sh"
printf '#!/usr/bin/env bash\n# nightly: fixture mutation suite\n# scans: lib/target.sh lib/t+x.sh\nexit 0\n' >"$K9/tests/test-mut.sh"
printf '#!/usr/bin/env bash\nexit 0\n' >"$K9/tests/test-plain.sh"
g9() { GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null git -C "$K9" -c user.name=t -c user.email=t@t "$@"; }
g9 init -q -b master && g9 add -A && g9 commit -qm init && g9 update-ref refs/remotes/origin/master HEAD
g9 checkout -q -b feat
printf 'echo o2\n' >"$K9/lib/other.sh"; g9 commit -qam other
ci_list() { ( cd "$K9" && CI=true GITHUB_EVENT_NAME="$1" GITHUB_REF="$2" GITHUB_EVENT_PATH="${3:-}" bash tests/run-all.sh --all --list ); }
N_PR="$(ci_list pull_request refs/pull/1/merge)"
N_SCHED="$(ci_list schedule refs/heads/master)"
N_TAG="$(ci_list push refs/tags/v1.0.0)"
N_LOCAL="$(cd "$K9" && CI='' KIT_RUN_ALL=1 bash tests/run-all.sh --all --list)"
printf 'echo t2\n' >"$K9/lib/target.sh"; g9 commit -qam target
N_PR_HIT="$(ci_list pull_request refs/pull/1/merge)"
g9 checkout -q master; g9 merge -q --ff-only feat; g9 update-ref refs/remotes/origin/master HEAD
N_PUSH_HIT="$(ci_list push refs/heads/master)"
printf 'echo o3\n' >"$K9/lib/other.sh"; g9 commit -qam other2; g9 update-ref refs/remotes/origin/master HEAD
N_PUSH_MISS="$(ci_list push refs/heads/master)"
# A two-commit push: the scanned file changed in the first commit, HEAD touches only lib/other.sh.
BEFORE9="$(g9 rev-parse HEAD)"
printf 'echo t3\n' >"$K9/lib/target.sh"; g9 commit -qam target3
printf 'echo o4\n' >"$K9/lib/other.sh"; g9 commit -qam other4; g9 update-ref refs/remotes/origin/master HEAD
printf '{"before":"%s"}\n' "$BEFORE9" >"$TMP/push-event.json"
N_PUSH2_HIT="$(ci_list push refs/heads/master "$TMP/push-event.json")"
# A PR that moves a scanned file out, and one that edits a scanned name holding a regex character.
g9 checkout -q -b mv-out; g9 mv lib/target.sh lib/moved.sh; g9 commit -qm move
N_PR_MV="$(ci_list pull_request refs/pull/2/merge)"
g9 checkout -q master; g9 checkout -q -b plus; printf 'echo p2\n' >"$K9/lib/t+x.sh"; g9 commit -qam plus
N_PR_PLUS="$(ci_list pull_request refs/pull/3/merge)"
if [ "$N_PR" = "tests/test-plain.sh" ] && [ "$N_PUSH_MISS" = "tests/test-plain.sh" ]; then
  ok "a PR or master push whose change misses the suite and its scans drops it"
else
  no "nightly drop: pr=[$N_PR] push_miss=[$N_PUSH_MISS]"
fi
keep_ok=1
for v in "$N_SCHED" "$N_TAG" "$N_LOCAL" "$N_PR_HIT" "$N_PUSH_HIT" "$N_PUSH2_HIT" "$N_PR_MV" "$N_PR_PLUS"; do
  grep -qx 'tests/test-mut.sh' <<<"$v" || keep_ok=0
done
if [ "$keep_ok" -eq 1 ]; then
  ok "negative control: schedule, tag and local runs keep it, and so does a PR or push touching its scans (a multi-commit push, a moved-out file, a name with a regex character)"
else
  no "nightly keep: sched=[$N_SCHED] tag=[$N_TAG] local=[$N_LOCAL] pr_hit=[$N_PR_HIT] push_hit=[$N_PUSH_HIT] push2=[$N_PUSH2_HIT] mv=[$N_PR_MV] plus=[$N_PR_PLUS]"
fi

echo "[10] macOS balances shards on tests/run-all.timings.macos; Linux and an explicit file keep theirs"
K10="$TMP/kit-os"
mkkit "$K10"
for name in a b c; do printf '#!/usr/bin/env bash\nexit 0\n' >"$K10/tests/test-$name.sh"; done
printf 'test-a 100\ntest-b 60\ntest-c 50\n' >"$K10/tests/run-all.timings"
printf 'test-a 10\ntest-b 60\ntest-c 50\n' >"$K10/tests/run-all.timings.macos"
S10_LINUX="$(as_os Linux bash "$K10/tests/run-all.sh" --all --shard 1/2 --list | tr '\n' ' ')"
S10_MAC="$(as_os Darwin bash "$K10/tests/run-all.sh" --all --shard 1/2 --list | tr '\n' ' ')"
S10_PIN="$(as_os Darwin env RUN_ALL_TIMINGS_FILE="$K10/tests/run-all.timings" bash "$K10/tests/run-all.sh" --all --shard 1/2 --list | tr '\n' ' ')"
if [ "$S10_LINUX" = "tests/test-a.sh " ] && [ "$S10_MAC" = "tests/test-b.sh " ] && [ "$S10_PIN" = "tests/test-a.sh " ]; then
  ok "the heaviest suite heads shard 1 by each OS's own seconds; RUN_ALL_TIMINGS_FILE wins"
else
  no "per-OS timings: linux=[$S10_LINUX] mac=[$S10_MAC] pinned=[$S10_PIN]"
fi

if [ "$fail" -gt 0 ]; then
  echo "test-run-all-shard: $pass passed, $fail FAILED" >&2
  exit 1
fi
echo "test-run-all-shard: all $pass passed"
