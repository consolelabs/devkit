#!/usr/bin/env bash
# test-run-all-cache-schedule.sh -- tests GIT_OPTIONAL_LOCKS=0, local --changed PASS cache
# (hits, invalidation, bypass negative controls, fail-closed, host-state-guard compatibility),
# and timings-based longest-first scheduling with wc -c fallback negative control.
set -uo pipefail

export KIT_CONFIG_OPERATOR="${TMPDIR:-/tmp}/kit-no-operator.$$"
DIR="$(cd "$(dirname "$0")/.." && pwd)"
RA="$DIR/tests/run-all.sh"
TA="$DIR/bin/test-affected"

PASS=0; FAIL=0
ok()  { echo "  ok: $*"; PASS=$((PASS + 1)); }
bad() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
has()   { grep -qF -- "$2" <<<"$1" && ok "$3" || bad "$3 (missing '$2' in: $1)"; }
hasnt() { grep -qF -- "$2" <<<"$1" && bad "$3 (unexpected '$2' in: $1)" || ok "$3"; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
trap 'chmod -R u+rwx "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export KIT_SUITE_LOCK=off KIT_LOAD_WARN=100000
unset CI KIT_RUN_ALL RUN_ALL_NO_CACHE RUN_ALL_TIMINGS_FILE KIT_LEDGER_DIR DEVKIT_LOG_DIR
export DWARVES_KIT_LOG_DIR="$TMP/default-logs"
export KIT_SUITE_TIMES_FILE="$TMP/suite-times.tsv"

g() { git -c user.name=t -c user.email=t@t "$@"; }

mk_full_kit() {  # $1 = dir
  local d="$1"
  mkdir -p "$d/tests/lib" "$d/bin" "$d/lib/telemetry" "$d/lib/config" "$d/lib/foo" "$d/lib/bar" "$d/lib/mod" "$d/docs"
  cp "$RA" "$d/tests/run-all.sh"
  cp "$TA" "$d/bin/test-affected"
  cp "$DIR/tests/lib/job-count.sh" "$DIR/tests/lib/suites.sh" "$DIR/tests/lib/timeout.sh" \
     "$DIR/tests/lib/test-cache.sh" "$DIR/tests/lib/host-state-guard.sh" "$DIR/tests/lib/suite-times.sh" \
     "$d/tests/lib/"
  cp "$DIR/lib/telemetry/kit-log-dir.sh" "$d/lib/telemetry/"
  cp "$DIR/lib/config/kit-config.sh" "$d/lib/config/"
  printf 'run_lock_acquire() { return 0; }\nrun_lock_release() { return 0; }\n' >"$d/tests/lib/run-lock.sh"
  printf '1.0.0\n' >"$d/VERSION"
}

echo "[1] GIT_OPTIONAL_LOCKS=0 exported in tests/run-all.sh and bin/test-affected; git writes still work"
K1="$TMP/k1"
mk_full_kit "$K1"
GW_TMP="$TMP/gitwrite"
cat >"$K1/tests/test-gitlocks.sh" <<EOF
#!/usr/bin/env bash
set -euo pipefail
[ "\${GIT_OPTIONAL_LOCKS:-}" = "0" ] || { echo "expected GIT_OPTIONAL_LOCKS=0, got '\${GIT_OPTIONAL_LOCKS:-}'"; exit 1; }
rm -rf "$GW_TMP" && mkdir -p "$GW_TMP"
git -C "$GW_TMP" init -q -b main
git -C "$GW_TMP" config user.name t
git -C "$GW_TMP" config user.email t@t
printf 'hello\n' >"$GW_TMP/a.txt"
git -C "$GW_TMP" add a.txt
git -C "$GW_TMP" commit -qm init
git -C "$GW_TMP" status --porcelain >/dev/null
git -C "$GW_TMP" diff --quiet
git -C "$GW_TMP" rev-parse --verify HEAD >/dev/null
exit 0
EOF
( cd "$K1" && g init -q -b master && g add -A && g commit -qm init )
printf '# touched\n' >>"$K1/tests/test-gitlocks.sh"

OUT_RA="$(bash "$K1/tests/run-all.sh" --changed --no-cache 2>&1)"; RC_RA=$?
if [ "$RC_RA" -eq 0 ] && grep -qE '^test-gitlocks +ok' <<<"$OUT_RA"; then
  ok "tests/run-all.sh exports GIT_OPTIONAL_LOCKS=0 and git add/commit works"
else bad "run-all gitlocks: rc=$RC_RA out=$OUT_RA"; fi

OD1="$TMP/od1"; mkdir -p "$OD1"
( cd "$K1" && env -u GIT_OPTIONAL_LOCKS bash "$K1/tests/run-all.sh" --run-one tests/test-gitlocks.sh "$OD1" >/dev/null 2>&1 ); RC_ONE=$?
if [ "$RC_ONE" -eq 0 ] && [ "$(cat "$OD1/test-gitlocks.status" 2>/dev/null)" = "ok" ]; then
  ok "tests/run-all.sh --run-one exports GIT_OPTIONAL_LOCKS=0 directly"
else bad "--run-one gitlocks: rc=$RC_ONE status=$(cat "$OD1/test-gitlocks.status" 2>/dev/null || true)"; fi

OUT_TA="$(cd "$K1" && env -u GIT_OPTIONAL_LOCKS bash "$K1/bin/test-affected" --base HEAD --no-cache 2>&1)"; RC_TA=$?
if [ "$RC_TA" -eq 0 ] && grep -q 'PASS tests/test-gitlocks.sh' <<<"$OUT_TA"; then
  ok "bin/test-affected exports GIT_OPTIONAL_LOCKS=0 and git add/commit works"
else bad "test-affected gitlocks: rc=$RC_TA out=$OUT_TA"; fi

K1B="$TMP/k1b"; mkdir -p "$K1B/tests/lib" "$K1B/bin"
cp "$RA" "$K1B/tests/run-all.sh"
cp "$DIR/tests/lib/job-count.sh" "$DIR/tests/lib/suites.sh" "$DIR/tests/lib/timeout.sh" "$K1B/tests/lib/"
printf 'run_lock_acquire() { return 0; }\nrun_lock_release() { return 0; }\n' >"$K1B/tests/lib/run-lock.sh"
cat >"$K1B/bin/test-affected" <<'EOF'
#!/usr/bin/env bash
[ "${GIT_OPTIONAL_LOCKS:-}" = "0" ] || exit 1
echo "test-affected: 1 changed files against HEAD"
echo "  tests/test-ok.sh  (self)"
EOF
printf '#!/usr/bin/env bash\nexit 0\n' >"$K1B/tests/test-ok.sh"
( cd "$K1B" && g init -q -b master && g add -A && g commit -qm init )
OUT_TOP="$(bash "$K1B/tests/run-all.sh" --changed 2>&1)"; RC_TOP=$?
if [ "$RC_TOP" -eq 0 ] && grep -qE '^test-ok +ok' <<<"$OUT_TOP"; then
  ok "tests/run-all.sh exports GIT_OPTIONAL_LOCKS=0 before invoking bin/test-affected"
else bad "top-level GIT_OPTIONAL_LOCKS: rc=$RC_TOP out=$OUT_TOP"; fi

echo "[2] --no-cache CLI validation and --help"
HELP_OUT="$(bash "$RA" --help 2>&1)"; HELP_RC=$?
if [ "$HELP_RC" -eq 0 ] && grep -qF -- '--no-cache' <<<"$HELP_OUT"; then
  ok "--help documents --no-cache and exits 0"
else bad "--help: rc=$HELP_RC"; fi
ERR_NH="$(bash "$RA" --no-cache --help 2>&1)"; RC_NH=$?
if [ "$RC_NH" -eq 64 ] && grep -q 'usage: bash tests/run-all.sh' <<<"$ERR_NH"; then
  ok "--no-cache --help refused with exit 64"
else bad "--no-cache --help: rc=$RC_NH err=$ERR_NH"; fi

echo "[3] local --changed PASS cache hit, speedup, and host-state-guard compatibility"
K2="$TMP/k2"
mk_full_kit "$K2"
FAKE_HOME="$TMP/fakehome"
mkdir -p "$FAKE_HOME/.local/state/devkit/logs"
printf 'seed\n' >"$FAKE_HOME/.local/state/devkit/logs/run-0.jsonl"
MARK2="$TMP/mark2"
: >"$MARK2"

printf 'echo foo-v1\n' >"$K2/lib/foo/foo.sh"
printf 'echo bar-v1\n' >"$K2/lib/bar/bar.sh"
printf 'echo mod-v1\n' >"$K2/lib/mod/helper.sh"
printf 'doc-v1\n' >"$K2/docs/data.txt"
cat >"$K2/tests/test-slow.sh" <<EOF
#!/usr/bin/env bash
[ "\${SLOW_SLEEP:-0}" -gt 0 ] && sleep "\$SLOW_SLEEP"
bash lib/foo/foo.sh >/dev/null
printf 'slow\n' >>"$MARK2"
EOF
cat >"$K2/tests/test-fast.sh" <<EOF
#!/usr/bin/env bash
bash lib/bar/bar.sh >/dev/null
printf 'fast\n' >>"$MARK2"
EOF
cat >"$K2/tests/test-mod-check.sh" <<EOF
#!/usr/bin/env bash
printf 'mod\n' >>"$MARK2"
exit 0
EOF
cat >"$K2/tests/test-doc.sh" <<EOF
#!/usr/bin/env bash
grep -q 'doc-' docs/data.txt
printf 'doc\n' >>"$MARK2"
EOF
cat >"$K2/tests/test-lint.sh" <<EOF
#!/usr/bin/env bash
# always: fixture lint
printf 'lint\n' >>"$MARK2"
exit 0
EOF
( cd "$K2" && g init -q -b master && g add -A && g commit -qm init )

count_mark() { local c; c="$(grep -cx "$1" "$MARK2" 2>/dev/null)" || true; printf '%s\n' "${c:-0}"; }
run_k2() {
  (
    unset CI KIT_RUN_ALL RUN_ALL_NO_CACHE DWARVES_KIT_LOG_DIR KIT_LEDGER_DIR DEVKIT_LOG_DIR
    export HOME="$FAKE_HOME"
    while [ $# -gt 0 ]; do
      case "$1" in
        *=*) export "${1?}"; shift ;;
        *) break ;;
      esac
    done
    bash "$K2/tests/run-all.sh" "$@"
  )
}

printf 'echo foo-v2\n' >"$K2/lib/foo/foo.sh"
t0="$(date +%s)"
OUT1="$(run_k2 SLOW_SLEEP=4 --changed --time 2>&1)"; RC1=$?
t1="$(date +%s)"; el1=$(( t1 - t0 ))
if [ "$RC1" -eq 0 ] \
   && grep -qE '^test-slow +ok' <<<"$OUT1" \
   && grep -qE '^test-lint +ok' <<<"$OUT1" \
   && ! grep -q 'HOST STATE MUTATED' <<<"$OUT1" \
   && [ "$(count_mark slow)" = "1" ] && [ "$(count_mark lint)" = "1" ]; then
  ok "cold --changed run passed (${el1}s), ran slow+lint once, and host-state-guard stayed green"
else bad "cold run: rc=$RC1 out=$OUT1"; fi

t0="$(date +%s)"
OUT2="$(run_k2 SLOW_SLEEP=4 --changed --time 2>&1)"; RC2=$?
t1="$(date +%s)"; el2=$(( t1 - t0 ))
if [ "$RC2" -eq 0 ] \
   && grep -qE '^test-slow +cached$' <<<"$OUT2" \
   && grep -qE '^test-lint +cached$' <<<"$OUT2" \
   && grep -qF 'all 2 suites passed (2 cached, 0 run)' <<<"$OUT2" \
   && grep -qF '(all suites cached)' <<<"$OUT2" \
   && ! grep -q 'HOST STATE MUTATED' <<<"$OUT2" \
   && [ "$(count_mark slow)" = "1" ] && [ "$(count_mark lint)" = "1" ] \
   && [ "$el1" -ge 4 ] && [ "$el2" -lt "$el1" ]; then
  ok "second --changed run hit cache (0 executions, ${el2}s vs cold ${el1}s)"
else bad "cached run: rc=$RC2 el1=${el1}s el2=${el2}s slow=$(count_mark slow) out=$OUT2"; fi

echo "[4] cache invalidation and bypass negative controls"
# 4a. Editing referenced source invalidates cache
printf 'echo foo-v3\n' >"$K2/lib/foo/foo.sh"
OUT3="$(run_k2 --changed 2>&1)"; RC3=$?
if [ "$RC3" -eq 0 ] && grep -qE '^test-slow +ok$' <<<"$OUT3" && grep -qE '^test-lint +ok$' <<<"$OUT3" \
   && [ "$(count_mark slow)" = "2" ]; then
  ok "editing referenced source lib/foo/foo.sh invalidates cache"
else bad "source edit: rc=$RC3 slow=$(count_mark slow) out=$OUT3"; fi

# 4b. Editing the suite itself invalidates cache
printf '# self-edit\n' >>"$K2/tests/test-slow.sh"
OUT4="$(run_k2 --changed 2>&1)"; RC4=$?
if [ "$RC4" -eq 0 ] && grep -qE '^test-slow +ok$' <<<"$OUT4" && [ "$(count_mark slow)" = "3" ]; then
  ok "editing suite tests/test-slow.sh itself invalidates cache"
else bad "self edit: rc=$RC4 slow=$(count_mark slow) out=$OUT4"; fi

# 4c. Editing VERSION invalidates cache
printf '1.0.1\n' >"$K2/VERSION"
OUT5="$(run_k2 --changed 2>&1)"; RC5=$?
if [ "$RC5" -eq 0 ] && grep -qE '^test-slow +ok$' <<<"$OUT5" && [ "$(count_mark slow)" = "4" ]; then
  ok "editing VERSION invalidates cache"
else bad "version edit: rc=$RC5 slow=$(count_mark slow) out=$OUT5"; fi

# 4d. Selective invalidation: editing lib/bar/bar.sh keeps test-slow cached while running test-fast + test-lint
printf 'echo bar-v2\n' >"$K2/lib/bar/bar.sh"
OUT6="$(run_k2 --changed 2>&1)"; RC6=$?
if [ "$RC6" -eq 0 ] \
   && grep -qE '^test-slow +cached$' <<<"$OUT6" \
   && grep -qE '^test-fast +ok$' <<<"$OUT6" \
   && grep -qE '^test-lint +ok$' <<<"$OUT6" \
   && [ "$(count_mark slow)" = "4" ] && [ "$(count_mark fast)" = "1" ]; then
  ok "editing sibling lib/bar/bar.sh runs test-fast+test-lint while keeping test-slow cached"
else bad "selective invalidation: rc=$RC6 slow=$(count_mark slow) fast=$(count_mark fast) out=$OUT6"; fi

# 4e. Module-picked file invalidation (suite does not name lib/mod/helper.sh)
printf 'echo mod-v2\n' >"$K2/lib/mod/helper.sh"
OUT_M1="$(run_k2 --changed 2>&1)"
OUT_M2="$(run_k2 --changed 2>&1)"
printf 'echo mod-v3\n' >"$K2/lib/mod/helper.sh"
OUT_M3="$(run_k2 --changed 2>&1)"
if grep -qE '^test-mod-check +ok$' <<<"$OUT_M1" \
   && grep -qE '^test-mod-check +cached$' <<<"$OUT_M2" \
   && grep -qE '^test-mod-check +ok$' <<<"$OUT_M3" \
   && [ "$(count_mark mod)" = "2" ]; then
  ok "module-picked file change invalidates test-mod-check cache"
else bad "module invalidation: mod=$(count_mark mod) m1=$OUT_M1 m2=$OUT_M2 m3=$OUT_M3"; fi

# 4f. Non-source referenced file invalidation
printf 'doc-v2\n' >"$K2/docs/data.txt"
OUT_D1="$(run_k2 --changed 2>&1)"
OUT_D2="$(run_k2 --changed 2>&1)"
printf 'doc-v3\n' >"$K2/docs/data.txt"
OUT_D3="$(run_k2 --changed 2>&1)"
if grep -qE '^test-doc +ok$' <<<"$OUT_D1" \
   && grep -qE '^test-doc +cached$' <<<"$OUT_D2" \
   && grep -qE '^test-doc +ok$' <<<"$OUT_D3" \
   && [ "$(count_mark doc)" = "2" ]; then
  ok "non-source referenced file change invalidates test-doc cache"
else bad "doc invalidation: doc=$(count_mark doc)"; fi

# Warm all selected suites once more before bypass negative controls
run_k2 --changed >/dev/null 2>&1
SLOW_WARM="$(count_mark slow)"

# 4g. Negative control: CI=true bypasses cache
OUT_CI="$(run_k2 CI=true --changed --time 2>&1)"; RC_CI=$?
if [ "$RC_CI" -eq 0 ] && grep -qE '^test-slow +ok' <<<"$OUT_CI" && ! grep -q 'cached' <<<"$OUT_CI" \
   && [ "$(count_mark slow)" = "$((SLOW_WARM + 1))" ]; then
  ok "negative control: CI=true bypasses cache"
else bad "CI=true bypass: rc=$RC_CI slow=$(count_mark slow) out=$OUT_CI"; fi

# 4h. Negative control: --no-cache bypasses cache (both flag orders)
OUT_NC1="$(run_k2 --changed --no-cache --time 2>&1)"; RC_NC1=$?
OUT_NC2="$(run_k2 --no-cache --changed --time 2>&1)"; RC_NC2=$?
if [ "$RC_NC1" -eq 0 ] && [ "$RC_NC2" -eq 0 ] \
   && grep -qE '^test-slow +ok' <<<"$OUT_NC1" && grep -qE '^test-slow +ok' <<<"$OUT_NC2" \
   && ! grep -q 'cached' <<<"$OUT_NC1" && ! grep -q 'cached' <<<"$OUT_NC2" \
   && [ "$(count_mark slow)" = "$((SLOW_WARM + 3))" ]; then
  ok "negative control: --no-cache bypasses cache in any flag position"
else bad "--no-cache bypass: rc1=$RC_NC1 rc2=$RC_NC2 slow=$(count_mark slow)"; fi

# 4i. Negative control: RUN_ALL_NO_CACHE=1 bypasses cache
OUT_ENVNC="$(run_k2 RUN_ALL_NO_CACHE=1 --changed 2>&1)"; RC_ENVNC=$?
if [ "$RC_ENVNC" -eq 0 ] && grep -qE '^test-slow +ok' <<<"$OUT_ENVNC" && ! grep -q 'cached' <<<"$OUT_ENVNC" \
   && [ "$(count_mark slow)" = "$((SLOW_WARM + 4))" ]; then
  ok "negative control: RUN_ALL_NO_CACHE=1 bypasses cache"
else bad "RUN_ALL_NO_CACHE bypass: rc=$RC_ENVNC slow=$(count_mark slow) out=$OUT_ENVNC"; fi

# 4j. Negative control: --all and --failed never use cache
OUT_ALL="$(run_k2 KIT_RUN_ALL=1 --all 2>&1)"; RC_ALL=$?
if [ "$RC_ALL" -eq 0 ] && grep -qE '^test-slow +ok' <<<"$OUT_ALL" && ! grep -q 'cached' <<<"$OUT_ALL" \
   && [ "$(count_mark slow)" = "$((SLOW_WARM + 5))" ]; then
  ok "negative control: --all never uses cache"
else bad "--all cache bypass: rc=$RC_ALL out=$OUT_ALL"; fi

FHIST="$TMP/failed-hist.tsv"
printf '2026-12-01T00:00:00Z\tabc1234\ttest-slow\t2\t1\t1.0\n' >"$FHIST"
OUT_FAILM="$(run_k2 KIT_SUITE_TIMES_FILE="$FHIST" --failed 2>&1)"; RC_FAILM=$?
if [ "$RC_FAILM" -eq 0 ] && grep -qE '^test-slow +ok' <<<"$OUT_FAILM" && ! grep -q 'cached' <<<"$OUT_FAILM" \
   && [ "$(count_mark slow)" = "$((SLOW_WARM + 6))" ]; then
  ok "negative control: --failed never uses cache"
else bad "--failed cache bypass: rc=$RC_FAILM out=$OUT_FAILM"; fi

# 4k. Failing suite is never cached
printf '#!/usr/bin/env bash\nbash lib/bar/bar.sh >/dev/null\nexit 1\n' >"$K2/tests/test-fast.sh"
OUT_F1="$(run_k2 --changed 2>&1)"; RC_F1=$?
OUT_F2="$(run_k2 --changed 2>&1)"; RC_F2=$?
if [ "$RC_F1" -eq 1 ] && [ "$RC_F2" -eq 1 ] && grep -q 'FAIL' <<<"$OUT_F1" && grep -q 'FAIL' <<<"$OUT_F2" && ! grep -qE '^test-fast +cached' <<<"$OUT_F2"; then
  ok "failing suite is never cached across repeated runs"
else bad "fail caching: rc1=$RC_F1 rc2=$RC_F2 out2=$OUT_F2"; fi

# 4l. Unwritable cache directory fails closed
printf '#!/usr/bin/env bash\nbash lib/bar/bar.sh >/dev/null\nexit 0\n' >"$K2/tests/test-fast.sh"
run_k2 --changed >/dev/null 2>&1
CDIR2="$FAKE_HOME/.local/state/devkit/logs/test-cache"
chmod 000 "$CDIR2"
OUT_RO="$(run_k2 --changed 2>&1)"; RC_RO=$?
chmod 755 "$CDIR2"
if [ "$RC_RO" -eq 0 ] && grep -qE '^test-fast +ok$' <<<"$OUT_RO" && ! grep -q 'cached' <<<"$OUT_RO"; then
  ok "unwritable cache dir fails closed and runs all suites"
else bad "unwritable cache: rc=$RC_RO out=$OUT_RO"; fi

echo "[5] longest-first scheduling from tests/run-all.timings + wc -c fallback negative control"
KS="$TMP/ks"
mkdir -p "$KS/tests/lib"
cp "$RA" "$KS/tests/run-all.sh"
cp "$DIR/tests/lib/job-count.sh" "$DIR/tests/lib/suites.sh" "$DIR/tests/lib/timeout.sh" "$KS/tests/lib/"
printf 'run_lock_acquire() { return 0; }\nrun_lock_release() { return 0; }\n' >"$KS/tests/lib/run-lock.sh"

ORDER_LOG="$TMP/sched-order.log"
mk_sched_suite() {  # $1 = suite name, $2 = padding comment lines
  local s="$1" lines="$2" p="$KS/tests/$1.sh"
  {
    printf '#!/usr/bin/env bash\n'
    printf 'printf "%s\\n" >>"%s"\n' "$s" "$ORDER_LOG"
    local i=0
    while [ "$i" -lt "$lines" ]; do
      printf '# padding line to inflate byte size %04d xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\n' "$i"
      i=$((i + 1))
    done
    printf 'exit 0\n'
  } >"$p"
}
mk_sched_suite test-tiny-slow 0
mk_sched_suite test-huge-fast 140
mk_sched_suite test-unlisted-big 70
mk_sched_suite test-unlisted-small 0
mk_sched_suite test-zero-fast 45

cat >"$KS/tests/run-all.timings" <<'EOF'
# Fixture timings for scheduling test
test-tiny-slow 38
test-huge-fast 1
test-zero-fast 0
EOF

: >"$ORDER_LOG"
OUT_S1="$(KIT_RUN_ALL=1 RUN_ALL_JOBS=1 bash "$KS/tests/run-all.sh" --all 2>&1)"; RC_S1=$?
GOT_S1="$(tr '\n' ' ' <"$ORDER_LOG")"
EXP_S1="test-tiny-slow test-huge-fast test-unlisted-big test-unlisted-small test-zero-fast "
if [ "$RC_S1" -eq 0 ] && [ "$GOT_S1" = "$EXP_S1" ]; then
  ok "timings-based schedule starts tiny slow (38s) before huge fast (1s), then unlisted by size, then 0s"
else bad "timings order: rc=$RC_S1 got='$GOT_S1' want='$EXP_S1' out=$OUT_S1"; fi

: >"$ORDER_LOG"
OUT_S2="$(KIT_RUN_ALL=1 RUN_ALL_JOBS=1 RUN_ALL_TIMINGS_FILE="$TMP/missing.timings" bash "$KS/tests/run-all.sh" --all 2>&1)"; RC_S2=$?
GOT_S2="$(tr '\n' ' ' <"$ORDER_LOG")"
FIRST_S2="${GOT_S2%% *}"
if [ "$RC_S2" -eq 0 ] && [ "$FIRST_S2" = "test-huge-fast" ] \
   && [ "$GOT_S2" = "test-huge-fast test-unlisted-big test-zero-fast test-tiny-slow test-unlisted-small " ] \
      || [ "$GOT_S2" = "test-huge-fast test-unlisted-big test-zero-fast test-unlisted-small test-tiny-slow " ]; then
  ok "negative control: missing timings falls back to wc -c descending (huge-fast first, tiny-slow near tail)"
else bad "wc -c fallback order: rc=$RC_S2 got='$GOT_S2' out=$OUT_S2"; fi

echo "[6] header tags: # always: counts only in the header; a # scans: lint keys on its own files"
K3="$TMP/k3"
mk_full_kit "$K3"
MARK3="$TMP/mark3"; : >"$MARK3"
mkdir -p "$K3/docs" "$K3/lib/bar"
printf 'doc-v1\n' >"$K3/docs/data.txt"
printf 'echo bar-v1\n' >"$K3/lib/bar/bar.sh"
printf 'echo reg-v1\n' >"$K3/lib/bar/reg.sh"
printf '#!/usr/bin/env bash\n# always: fixture whole-tree lint\nprintf "tree\\n" >>"%s"\n' "$MARK3" >"$K3/tests/test-tree.sh"
printf '#!/usr/bin/env bash\n# always: fixture scoped lint\n# scans: docs/\nprintf "scoped\\n" >>"%s"\n' "$MARK3" >"$K3/tests/test-scoped.sh"
# The tag on line 4 sits below the first code line, as a heredoc fixture line does: not a header.
printf '#!/usr/bin/env bash\n# a suite whose fixture writes a tagged file\ncat <<EOF >/dev/null\n# always: fixture text, not a tag\nEOF\nprintf "heredoc\\n" >>"%s"\n' "$MARK3" >"$K3/tests/test-heredoc.sh"
# Diff-scoped (no # always:): bin/test-affected picks it by its # scans: globs.
printf '#!/usr/bin/env bash\n# scans: lib/bar/reg.sh\nprintf "regguard\\n" >>"%s"\n' "$MARK3" >"$K3/tests/test-regguard.sh"
( cd "$K3" && g init -q -b master && g add -A && g commit -qm init && g update-ref refs/remotes/origin/master HEAD )
count3() { local c; c="$(grep -cx "$1" "$MARK3" 2>/dev/null)" || true; printf '%s\n' "${c:-0}"; }
run_k3() ( unset CI KIT_RUN_ALL RUN_ALL_NO_CACHE; export HOME="$FAKE_HOME" DWARVES_KIT_LOG_DIR="$TMP/k3-logs"; cd "$K3" && bash tests/run-all.sh "$@" )

printf 'echo bar-v2\n' >"$K3/lib/bar/bar.sh"
L6="$(run_k3 --changed --list 2>&1)"
if grep -qx 'tests/test-tree.sh' <<<"$L6" && grep -qx 'tests/test-scoped.sh' <<<"$L6" && ! grep -q 'test-heredoc' <<<"$L6"; then
  ok "a header # always: is always-on; one below the first code line (a heredoc fixture) is not"
else bad "header-only always: list=$L6"; fi

run_k3 --changed >/dev/null 2>&1
printf 'echo bar-v3\n' >"$K3/lib/bar/bar.sh"
O6="$(run_k3 --changed 2>&1)"
if grep -qE '^test-scoped +cached$' <<<"$O6" && grep -qE '^test-tree +ok$' <<<"$O6" \
   && [ "$(count3 scoped)" = "1" ] && [ "$(count3 tree)" = "2" ]; then
  ok "an edit outside a lint's # scans: keeps it cached while the whole-tree lint reruns"
else bad "scoped key, outside edit: scoped=$(count3 scoped) tree=$(count3 tree) out=$O6"; fi

printf 'doc-v2\n' >"$K3/docs/data.txt"
O6B="$(run_k3 --changed 2>&1)"
printf 'new\n' >"$K3/docs/added.txt"
O6C="$(run_k3 --changed 2>&1)"
chmod +x "$K3/docs/data.txt"
O6D="$(run_k3 --changed 2>&1)"
if grep -qE '^test-scoped +ok$' <<<"$O6B" && grep -qE '^test-scoped +ok$' <<<"$O6C" && grep -qE '^test-scoped +ok$' <<<"$O6D" \
   && [ "$(count3 scoped)" = "4" ]; then
  ok "negative control: editing a scanned file, adding one, or flipping its exec bit invalidates the scoped lint"
else bad "scoped key, inside edit: scoped=$(count3 scoped) b=$O6B c=$O6C d=$O6D"; fi

echo "[7] bin/test-affected and run-all --changed share one cache key"
printf 'echo bar-v4\n' >"$K3/lib/bar/bar.sh"
printf '#!/usr/bin/env bash\nbash lib/bar/bar.sh >/dev/null\nprintf "named\\n" >>"%s"\n' "$MARK3" >"$K3/tests/test-named.sh"
# An always-on lint that also names the file: test-affected picks it too. The old run-all key added
# a tree hash that test-affected's key lacked, so this one never hit across the two runners.
printf '#!/usr/bin/env bash\n# always: fixture lint that runs a lib file\nbash lib/bar/bar.sh >/dev/null\nprintf "namedlint\\n" >>"%s"\n' "$MARK3" >"$K3/tests/test-namedlint.sh"
( cd "$K3" && g add -A && g commit -qm named )
T7="$(cd "$K3" && HOME="$FAKE_HOME" DWARVES_KIT_LOG_DIR="$TMP/k3-logs" bash bin/test-affected 2>&1)"
O7="$(run_k3 --changed 2>&1)"
if grep -q 'PASS tests/test-named.sh' <<<"$T7" && grep -q 'PASS tests/test-namedlint.sh' <<<"$T7" \
   && grep -qE '^test-named +cached$' <<<"$O7" && grep -qE '^test-namedlint +cached$' <<<"$O7" \
   && [ "$(count3 named)" = "1" ] && [ "$(count3 namedlint)" = "1" ]; then
  ok "a test-affected PASS is a run-all hit on the same tree, an always-on lint included"
else bad "shared key: named=$(count3 named) namedlint=$(count3 namedlint) ta=$T7 ra=$O7"; fi
printf 'echo bar-v5\n' >"$K3/lib/bar/bar.sh"
run_k3 --changed >/dev/null 2>&1
T7B="$(cd "$K3" && HOME="$FAKE_HOME" DWARVES_KIT_LOG_DIR="$TMP/k3-logs" bash bin/test-affected 2>&1)"
if grep -q 'CACHED tests/test-named.sh' <<<"$T7B" && grep -q 'CACHED tests/test-namedlint.sh' <<<"$T7B" \
   && [ "$(count3 named)" = "2" ] && [ "$(count3 namedlint)" = "2" ]; then
  ok "and a run-all PASS is a test-affected hit"
else bad "shared key reverse: named=$(count3 named) namedlint=$(count3 namedlint) ta=$T7B"; fi

echo "[8] a diff-scoped # scans: suite is picked by a matching path only"
L8A="$(cd "$K3" && bash bin/test-affected --list 2>&1)"
printf 'echo reg-v2\n' >"$K3/lib/bar/reg.sh"
L8B="$(cd "$K3" && bash bin/test-affected --list 2>&1)"
if ! grep -q 'test-regguard' <<<"$L8A" && grep -qF 'tests/test-regguard.sh  (scans lib/bar/reg.sh)' <<<"$L8B" \
   && ! grep -q 'test-scoped' <<<"$L8B"; then
  ok "test-affected picks a # scans: suite by its globs, never for a path outside them, and leaves always-on lints to run-all"
else bad "scans pick: before=$L8A after=$L8B"; fi

echo ""
if [ "$FAIL" -gt 0 ]; then
  echo "test-run-all-cache-schedule: $PASS passed, $FAIL FAILED" >&2
  exit 1
fi
echo "test-run-all-cache-schedule: all $PASS passed"
