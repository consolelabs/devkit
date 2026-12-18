#!/usr/bin/env bash
# tests/lib/host-state-guard.sh: the guard that fails a test run when it changes the real kit state.
#
# Every case runs against a SYNTHETIC "real host": a throwaway HOME (and XDG_STATE_HOME) seeded with
# .local/state/dwarves-kit/logs and .claude/dwarves-kit/state. The test never reads or writes the
# actual host's ~/.local/state.
# shellcheck disable=SC2016,SC2015  # fixture scripts are single-quoted on purpose; stat probes use A && B || C
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
KIT_ROOT="$(pwd)"
GUARD="$KIT_ROOT/tests/lib/host-state-guard.sh"
pass=0; fail=0
ok() { echo "  ok: $*"; pass=$((pass + 1)); }
no() { echo "  FAIL: $*" >&2; fail=$((fail + 1)); }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/hsg-test.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT
# The kit knobs of the machine running this test must not steer the resolver inside the fixtures.
unset KIT_LEDGER_DIR DEVKIT_LOG_DIR DWARVES_KIT_LOG_DIR KIT_HOST_STATE_GUARD KIT_HOST_STATE_GUARD_IGNORE KIT_HOST_STATE_GUARD_STRICT XDG_STATE_HOME CLAUDE_DIR CI
export KIT_CONFIG_OPERATOR="$TMP/no-operator"

# fakehost <dir>: a host with seeded kit state; prints nothing.
fakehost() {
  mkdir -p "$1/.local/state/dwarves-kit/logs/hooks" "$1/.claude/dwarves-kit/state"
  echo log > "$1/.local/state/dwarves-kit/logs/hooks/ship-gate.log"
  echo run > "$1/.local/state/dwarves-kit/logs/run-1.jsonl"
  echo st > "$1/.claude/dwarves-kit/state/s"
  touch -t 202001010000 "$1/.local/state/dwarves-kit/logs/hooks/ship-gate.log" "$1/.local/state/dwarves-kit/logs/run-1.jsonl"
}
# tree_sig <dir>: names, mtimes and sizes of a tree. `stat -f` is BSD-only: on GNU it means "filesystem
# status" and prints free-block counts that drift between two calls, so probe `stat -c` first.
tree_sig() {
  if stat -c '%Y' / >/dev/null 2>&1; then (cd "$1" && find . -exec stat -c '%n %Y %s' {} + | sort)
  else (cd "$1" && find . -exec stat -f '%N %m %z' {} + | sort); fi
}
# guard_run <home> <label> -- cmd: run the guard as the host user would, with HOME at the fake host.
guard_run() { local h="$1"; shift; HOME="$h" bash "$GUARD" run "$@"; }

echo "[1] an idle run on a seeded host passes and reports nothing"
H="$TMP/h1"; fakehost "$H"
OUT="$(guard_run "$H" idle -- true 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then ok "no mutation, exit 0, silent"; else no "rc=$RC out=$OUT"; fi

echo "[2] an absent state dir is fine, and creating it is caught"
H="$TMP/h2"; mkdir -p "$H"
OUT="$(guard_run "$H" idle -- true 2>&1)"; RC=$?
if [ "$RC" -eq 0 ]; then ok "absent dirs: exit 0"; else no "absent dirs rc=$RC out=$OUT"; fi
OUT="$(guard_run "$H" creator -- bash -c 'mkdir -p "$HOME/.local/state/devkit/logs" && : > "$HOME/.local/state/devkit/logs/.migrated"' 2>&1)"; RC=$?
if [ "$RC" -eq 1 ] && grep -q 'HOST STATE MUTATED: creator' <<<"$OUT" && grep -q 'CREATED.*devkit/logs/.migrated' <<<"$OUT"; then
  ok "a new devkit dir and sentinel: exit 1, names the label and the file"
else no "creator rc=$RC out=$OUT"; fi

echo "[3] created, modified and removed entries are each reported"
H="$TMP/h3"; fakehost "$H"
OUT="$(guard_run "$H" mutator -- bash -c '
  s="$HOME/.local/state/dwarves-kit/logs"
  : > "$s/hooks/new.log"; echo /tmp/fixture >> "$s/run-1.jsonl"; rm "$s/hooks/ship-gate.log"; ln -s run-1.jsonl "$s/link"' 2>&1)"; RC=$?
if [ "$RC" -eq 1 ] && grep -q 'CREATED.*hooks/new.log' <<<"$OUT" && grep -q 'MODIFIED.*run-1.jsonl' <<<"$OUT" \
   && grep -q 'REMOVED.*ship-gate.log' <<<"$OUT" && grep -q 'CREATED.*/link' <<<"$OUT"; then
  ok "CREATED, MODIFIED, REMOVED and a symlink all land in the report"
else no "mutator rc=$RC out=$OUT"; fi

echo "[4] a failing command keeps its own status when the state is untouched"
H="$TMP/h4"; fakehost "$H"
guard_run "$H" failing -- bash -c 'exit 7' >/dev/null 2>&1; RC=$?
if [ "$RC" -eq 7 ]; then ok "exit 7 passes through"; else no "rc=$RC"; fi

echo "[5] paths outside <state>/{devkit,dwarves-kit} are not watched"
H="$TMP/h5"; fakehost "$H"
OUT="$(guard_run "$H" bystander -- bash -c 'mkdir -p "$HOME/.local/state/other" && echo x > "$HOME/.local/state/other/f"; echo y >> "$HOME/.claude/dwarves-kit/state/s"' 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then ok "state/other and ~/.claude are out of scope"; else no "rc=$RC out=$OUT"; fi

echo "[6] an exported XDG_STATE_HOME is watched next to \$HOME/.local/state"
H="$TMP/h6"; fakehost "$H"; X="$TMP/xdg6"; mkdir -p "$X/devkit/logs"; echo a > "$X/devkit/logs/f"
OUT="$(HOME="$H" XDG_STATE_HOME="$X" bash "$GUARD" run xdg -- bash -c 'echo /tmp/b >> "$XDG_STATE_HOME/devkit/logs/f"' 2>&1)"; RC=$?
if [ "$RC" -eq 1 ] && grep -q "MODIFIED.*xdg6/devkit/logs/f" <<<"$OUT"; then ok "a write under XDG_STATE_HOME is caught"; else no "rc=$RC out=$OUT"; fi
# run-all unsets XDG_STATE_HOME for a suite: the write then lands in $HOME/.local/state, still watched.
OUT="$(HOME="$H" XDG_STATE_HOME="$X" bash "$GUARD" run fallback -- env -u XDG_STATE_HOME bash -c 'echo /tmp/b >> "$HOME/.local/state/dwarves-kit/logs/run-1.jsonl"' 2>&1)"; RC=$?
if [ "$RC" -eq 1 ] && grep -q 'MODIFIED.*h6/.local/state/dwarves-kit/logs/run-1.jsonl' <<<"$OUT"; then ok "the \$HOME fallback is watched while XDG is set"; else no "rc=$RC out=$OUT"; fi

echo "[7] an append by a live writer passes by default; strict mode, CI, create, remove and temp-path appends fail"
H="$TMP/h7"; fakehost "$H"
APPEND='echo more >> "$HOME/.local/state/dwarves-kit/logs/hooks/ship-gate.log"'
OUT="$(guard_run "$H" hooklog -- bash -c "$APPEND" 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then ok "default: an append to a hook log that names no temp path passes"; else no "tolerated rc=$RC out=$OUT"; fi
OUT="$(HOME="$H" KIT_HOST_STATE_GUARD_STRICT=1 bash "$GUARD" run hooklog -- bash -c "$APPEND" 2>&1)"; RC=$?
if [ "$RC" -eq 1 ] && grep -q 'MODIFIED.*hooks/ship-gate.log' <<<"$OUT"; then ok "KIT_HOST_STATE_GUARD_STRICT=1: the same append fails"; else no "strict rc=$RC out=$OUT"; fi
OUT="$(HOME="$H" CI=true bash "$GUARD" run hooklog -- bash -c "$APPEND" 2>&1)"; RC=$?
if [ "$RC" -eq 1 ]; then ok "CI set: the same append fails"; else no "ci rc=$RC out=$OUT"; fi
OUT="$(guard_run "$H" hooklog-new -- bash -c ': > "$HOME/.local/state/dwarves-kit/logs/hooks/citation-guard.log"; rm "$HOME/.local/state/dwarves-kit/logs/hooks/ship-gate.log"' 2>&1)"; RC=$?
if [ "$RC" -eq 1 ] && grep -q 'CREATED.*citation-guard.log' <<<"$OUT" && grep -q 'REMOVED.*ship-gate.log' <<<"$OUT"; then ok "a created or removed hook log still fails"; else no "create/remove rc=$RC out=$OUT"; fi

# What the appended bytes say decides: a temp path is a test fixture, anything else a live writer.
OUT="$(guard_run "$H" fixture-append -- bash -c 'echo "row | /var/folders/xx/T/fixture-repo | x" >> "$HOME/.local/state/dwarves-kit/logs/run-1.jsonl"' 2>&1)"; RC=$?
if [ "$RC" -eq 1 ] && grep -q 'MODIFIED.*run-1.jsonl' <<<"$OUT"; then ok "an append that names a temp path fails"; else no "temp append rc=$RC out=$OUT"; fi
OUT="$(guard_run "$H" live-append -- bash -c 'echo "row | /Users/someone/workspace/repo | x" >> "$HOME/.local/state/dwarves-kit/logs/run-1.jsonl"' 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then ok "an append that names only real paths is a live writer and passes"; else no "live append rc=$RC out=$OUT"; fi
OUT="$(guard_run "$H" overwrite -- bash -c 'echo ZZZ > "$HOME/.local/state/dwarves-kit/logs/run-1.jsonl"' 2>&1)"; RC=$?
if [ "$RC" -eq 1 ] && grep -q 'MODIFIED.*run-1.jsonl' <<<"$OUT"; then ok "a file that shrank or changed in place fails"; else no "overwrite rc=$RC out=$OUT"; fi

echo "[7b] KIT_HOST_STATE_GUARD_IGNORE drops known paths, nothing else"
H="$TMP/h7b"; fakehost "$H"
OUT="$(HOME="$H" KIT_HOST_STATE_GUARD_IGNORE='/run-[0-9]+\.jsonl$' bash "$GUARD" run ignore -- bash -c 'echo more >> "$HOME/.local/state/dwarves-kit/logs/run-1.jsonl"' 2>&1)"; RC=$?
if [ "$RC" -eq 0 ]; then ok "an ignored path passes"; else no "ignored rc=$RC out=$OUT"; fi
OUT="$(HOME="$H" KIT_HOST_STATE_GUARD_IGNORE='/run-[0-9]+\.jsonl$' bash "$GUARD" run ignore -- bash -c '
  echo more >> "$HOME/.local/state/dwarves-kit/logs/run-1.jsonl"; : > "$HOME/.local/state/dwarves-kit/logs/.migrated"' 2>&1)"; RC=$?
if [ "$RC" -eq 1 ] && grep -q 'CREATED.*/.migrated' <<<"$OUT" && ! grep -q 'run-1.jsonl' <<<"$OUT"; then ok "a path outside the pattern still fails"; else no "partial rc=$RC out=$OUT"; fi

echo "[8] the guard itself is read-only: the watched tree is byte-identical after snapshots"
H="$TMP/h8"; fakehost "$H"
before="$(tree_sig "$H")"
HOME="$H" bash "$GUARD" snapshot "$TMP/snap8" && cp "$TMP/snap8" "$TMP/snap8b" && HOME="$H" bash "$GUARD" diff "$TMP/snap8" "$TMP/snap8b"; RC=$?
after="$(tree_sig "$H")"
if [ "$RC" -eq 0 ] && [ "$before" = "$after" ] && [ -s "$TMP/snap8" ]; then ok "snapshot and diff write nothing under the host"; else no "rc=$RC"; fi

# The real adopt path: lib/adopt.sh runs lib/telemetry/kit-migrate.sh (adopt.sh line 215). A fixture
# CLAUDE_DIR short-circuits kit-migrate, so the leak shape is a CLAUDE_DIR that is the host's own
# ~/.claude, which is what a developer machine has.
adopt_suite() {  # $1 = isolate (1/0); HOME and XDG_STATE_HOME arrive from the caller as the "real" host
  local repo; repo="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || return 1
  git init -q "$repo"
  if [ "$1" = 1 ]; then
    local iso; iso="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || return 1
    HOME="$iso" XDG_STATE_HOME="$iso/.local/state" CLAUDE_DIR="$iso/.claude" bash "$KIT_ROOT/lib/adopt.sh" "$repo" >/dev/null 2>&1
    rm -rf "$iso"
  else
    CLAUDE_DIR="$HOME/.claude" bash "$KIT_ROOT/lib/adopt.sh" "$repo" >/dev/null 2>&1
  fi
  rm -rf "$repo"
}
echo "[9] negative control: an adopt suite on the real host state is caught; the isolated one passes"
H="$TMP/h9"; fakehost "$H"
export -f adopt_suite; export KIT_ROOT
OUT="$(HOME="$H" XDG_STATE_HOME="$H/.local/state" bash -c "source '$GUARD'; hsg_run unisolated-adopt -- adopt_suite 0" 2>&1)"; RC=$?
if [ "$RC" -eq 1 ] && grep -q 'HOST STATE MUTATED: unisolated-adopt' <<<"$OUT" && grep -qE 'CREATED.*(devkit|dwarves-kit)/logs/.migrated' <<<"$OUT" && grep -qE 'CREATED.*(devkit|dwarves-kit)/logs/hooks/.migrated' <<<"$OUT"; then
  ok "unisolated adopt: exit 1, the kit-migrate sentinels are named"
else no "unisolated rc=$RC out=$OUT"; fi
OUT="$(HOME="$H" XDG_STATE_HOME="$H/.local/state" bash -c "source '$GUARD'; hsg_run isolated-adopt -- adopt_suite 1" 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then ok "isolated adopt: exit 0, 0 host-state mutations"; else no "isolated rc=$RC out=$OUT"; fi

echo "[10] run-all.sh sources the guard and fails the run on a mutation"
H="$TMP/h10"; fakehost "$H"
K="$TMP/k10"; mkdir -p "$K/tests/lib"
cp "$KIT_ROOT/tests/run-all.sh" "$K/tests/run-all.sh"
cp "$KIT_ROOT/tests/lib/"{job-count,suites,timeout,host-state-guard}.sh "$K/tests/lib/"
printf '#!/usr/bin/env bash\nexit 0\n' > "$K/tests/test-cleanfixture.sh"
printf '#!/usr/bin/env bash\nsleep 2\necho /tmp/leak >> "$HOME/.local/state/dwarves-kit/logs/run-1.jsonl"\nsleep 2\nexit 0\n' > "$K/tests/test-leakyfixture.sh"
OUT="$(HOME="$H" KIT_RUN_ALL=1 KIT_TEST_LOCK=0 RUN_ALL_JOBS=1 DWARVES_KIT_LOG_DIR="$TMP/k10logs" bash "$K/tests/run-all.sh" --all 2>&1)"; RC=$?
if [ "$RC" -eq 1 ] && grep -q 'HOST STATE MUTATED: this run-all run' <<<"$OUT" && grep -q 'MODIFIED.*run-1.jsonl' <<<"$OUT" \
   && grep -q 'suspect suites.*test-leakyfixture' <<<"$OUT" && ! grep -q 'suspect suites.*test-cleanfixture' <<<"$OUT"; then
  ok "run-all exits 1 and names test-leakyfixture, not test-cleanfixture"
else no "run-all rc=$RC out=$OUT"; fi
rm -f "$K/tests/test-leakyfixture.sh"
OUT="$(HOME="$H" KIT_RUN_ALL=1 KIT_TEST_LOCK=0 RUN_ALL_JOBS=1 DWARVES_KIT_LOG_DIR="$TMP/k10logs" bash "$K/tests/run-all.sh" --all 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && grep -q 'all 1 suites passed' <<<"$OUT"; then ok "the clean fixture alone passes"; else no "clean rc=$RC out=$OUT"; fi
OUT="$(HOME="$H" KIT_RUN_ALL=1 KIT_TEST_LOCK=0 RUN_ALL_JOBS=1 KIT_HOST_STATE_GUARD=off DWARVES_KIT_LOG_DIR="$TMP/k10logs" bash "$K/tests/run-all.sh" --all 2>&1)"; RC=$?
if [ "$RC" -eq 0 ]; then ok "KIT_HOST_STATE_GUARD=off skips the guard"; else no "off rc=$RC out=$OUT"; fi

echo "[11] a large append that names a temp path early still fails (no SIGPIPE hole)"
H="$TMP/h11"; fakehost "$H"
HOME="$H" bash "$GUARD" snapshot "$TMP/s11a"
{ echo "line 1 /tmp/leaked-fixture"; head -c 200000 /dev/zero | tr '\0' 'x'; echo; } >> "$H/.local/state/dwarves-kit/logs/run-1.jsonl"
HOME="$H" bash "$GUARD" snapshot "$TMP/s11b"
OUT="$(HOME="$H" bash "$GUARD" diff "$TMP/s11a" "$TMP/s11b")"; RC=$?
if [ "$RC" -eq 1 ] && grep -q 'MODIFIED.*run-1.jsonl' <<<"$OUT"; then ok "200KB append, /tmp/ on line 1: exit 1"; else no "large append rc=$RC out=$OUT"; fi
HOME="$H" bash "$GUARD" snapshot "$TMP/s11c"
{ head -c 200000 /dev/zero | tr '\0' 'y'; echo; } >> "$H/.local/state/dwarves-kit/logs/hooks/ship-gate.log"
HOME="$H" bash "$GUARD" snapshot "$TMP/s11d"
OUT="$(HOME="$H" bash "$GUARD" diff "$TMP/s11c" "$TMP/s11d")"; RC=$?
if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then ok "200KB append with no temp path is a live writer: exit 0"; else no "large live append rc=$RC out=$OUT"; fi

echo "[12] the expanded \$TMPDIR counts as a temp path, not the literal text"
H="$TMP/h12"; fakehost "$H"
HOME="$H" bash "$GUARD" snapshot "$TMP/s12a"
echo "row | /scratch-9f3a/fixture-repo | x" >> "$H/.local/state/dwarves-kit/logs/run-1.jsonl"
HOME="$H" bash "$GUARD" snapshot "$TMP/s12b"
OUT="$(TMPDIR=/scratch-9f3a HOME="$H" bash "$GUARD" diff "$TMP/s12a" "$TMP/s12b")"; RC=$?
if [ "$RC" -eq 1 ] && grep -q 'MODIFIED.*run-1.jsonl' <<<"$OUT"; then ok "an append naming the custom TMPDIR fails"; else no "custom TMPDIR rc=$RC out=$OUT"; fi
OUT="$(env -u TMPDIR HOME="$H" bash "$GUARD" diff "$TMP/s12a" "$TMP/s12b")"; RC=$?
if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then ok "the same append passes when TMPDIR is not that path"; else no "no TMPDIR rc=$RC out=$OUT"; fi

echo "[13] a HOME or XDG_STATE_HOME with spaces is watched whole"
H="$TMP/h13 with space"; fakehost "$H"
OUT="$(HOME="$H" CI=1 bash "$GUARD" run spaced -- bash -c ': > "$HOME/.local/state/dwarves-kit/logs/created.log"' 2>&1)"; RC=$?
if [ "$RC" -eq 1 ] && grep -q 'CREATED.*h13 with space/.local/state/dwarves-kit/logs/created.log' <<<"$OUT"; then ok "CI=1, HOME with spaces: a created file fails"; else no "spaced HOME rc=$RC out=$OUT"; fi
OUT="$(HOME="$H" CI=1 bash "$GUARD" run spaced-idle -- true 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then ok "an idle run with a spaced HOME passes silently"; else no "spaced idle rc=$RC out=$OUT"; fi
X="$TMP/xdg 13 dir"; mkdir -p "$X/devkit/logs"; echo a > "$X/devkit/logs/f"
OUT="$(HOME="$TMP/h13b" XDG_STATE_HOME="$X" CI=1 bash "$GUARD" run spaced-xdg -- bash -c ': > "$XDG_STATE_HOME/devkit/logs/new.log"' 2>&1)"; RC=$?
if [ "$RC" -eq 1 ] && grep -q 'CREATED.*xdg 13 dir/devkit/logs/new.log' <<<"$OUT"; then ok "XDG_STATE_HOME with spaces: a created file fails"; else no "spaced XDG rc=$RC out=$OUT"; fi

# [14]-[17] attribute writers. A live writer is a process that is not a descendant of the guard: here a
# background child of this script. Every case that should fail is a way a SUITE could write without the
# env trace (raw echo, python, env -i, an unset or wiped trace); the guard must stay red on all of them.
unset KIT_WRITE_TRACE KIT_HSG_MARK_DIR
LEDGER="$KIT_ROOT/lib/ledger/ledger.sh"; HOOK_LIB="$KIT_ROOT/lib/telemetry/hook-log-dir.sh"
STATE='.local/state/dwarves-kit/logs'
sethost() { H="$TMP/$1"; fakehost "$H"; mkdir -p "$H/$STATE/runs"; echo "old line" > "$H/$STATE/hooks/spec-drift-guard.log"; }
# run <label> <cmd...>: the guard as the host user would run it, nothing else in the env.
gr() { local l="$1"; shift; env -u CI -u KIT_HOST_STATE_GUARD_STRICT HOME="$H" bash "$GUARD" run "$l" -- "$@" 2>&1; }
# live <home> <script>: a process outside the guard, writing 1s from now.
live() { ( sleep 1; HOME="$1" bash -c "$2" _ "$LEDGER" "$HOOK_LIB" ) & LIVE_PID=$!; }
LIVE_RUNLOG='source "$1"; ledger_append runs/live-agent.log "2026-12-18T00:00:00Z | START | lane=full repo=live-agent"'
LIVE_HOOK='source "$2"; d="$(kit_hook_log_dir)"; echo "2026-12-18T00:00:00Z | DRIFT | f.sh | /private/var/folders/zz/T/other-session-worktree" >> "$d/spec-drift-guard.log"'
want_fail() {  # <name> <rc> <out> <needle>
  if [ "$2" -eq 1 ] && grep -q "$4" <<<"$3"; then ok "$1: exit 1, names the file"; else no "$1 rc=$2 out=$3"; fi
}

echo "[14] a live agent's writes pass: a run log it creates and a hook log line that names its own temp dir"
sethost h14; live "$H" "$LIVE_RUNLOG"
OUT="$(gr live-run-log sleep 3)"; RC=$?; wait "$LIVE_PID"
if [ "$RC" -eq 0 ] && [ -z "$OUT" ] && [ -f "$H/$STATE/runs/live-agent.log" ]; then ok "a run log created by a live process: exit 0, silent"; else no "live run log rc=$RC out=$OUT"; fi
sethost h14b; live "$H" "$LIVE_HOOK"
OUT="$(gr live-hook sleep 3)"; RC=$?; wait "$LIVE_PID"
if [ "$RC" -eq 0 ] && [ -z "$OUT" ] && grep -q other-session-worktree "$H/$STATE/hooks/spec-drift-guard.log"; then ok "a hook line naming a temp dir, by a live process: exit 0"; else no "live hook rc=$RC out=$OUT"; fi
sethost h14c; live "$H" "$LIVE_HOOK"
OUT="$(gr suite-resolve-only bash -c 'source "$1"; kit_hook_log_dir >/dev/null' _ "$HOOK_LIB" ; sleep 3)"; RC=$?; wait "$LIVE_PID"
sethost h14d; live "$H" 'source "$2"; d="$(kit_hook_log_dir)"; echo "DRIFT | f.sh | /Users/x/repo" >> "$d/spec-drift-guard.log"'
OUT="$(gr suite-resolve-live-write bash -c 'source "$1"; kit_hook_log_dir >/dev/null; sleep 3' _ "$HOOK_LIB")"; RC=$?; wait "$LIVE_PID"
if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then ok "a suite that only resolves the hooks dir does not fail a live line without a temp path"; else no "resolve-only rc=$RC out=$OUT"; fi

echo "[15] a suite write fails every way it can be made (probes A-H of the PR review)"
sethost p1; OUT="$(gr A-raw-echo-runlog bash -c 'echo "x | START | repo=fixture" > "$HOME/'$STATE'/runs/zz-leak.log"')"; RC=$?; want_fail A-raw-echo-runlog "$RC" "$OUT" 'CREATED.*runs/zz-leak.log'
sethost p2; OUT="$(gr B-envi-ledger bash -c 'env -i HOME="$HOME" PATH="$PATH" bash -c "source \"\$1\"; ledger_append runs/sg-9.log START" _ "$1"' _ "$LEDGER")"; RC=$?; want_fail B-envi-ledger "$RC" "$OUT" 'CREATED.*runs/sg-9.log'
sethost p3; OUT="$(gr C-envi-hook-tmp bash -c 'env -i HOME="$HOME" PATH="$PATH" bash -c "source \"\$1\"; d=\$(kit_hook_log_dir); echo \"DRIFT | /private/var/folders/x/T/fixture\" >> \"\$d/spec-drift-guard.log\"" _ "$1"' _ "$HOOK_LIB")"; RC=$?; want_fail C-envi-hook-tmp "$RC" "$OUT" 'MODIFIED.*spec-drift-guard.log'
sethost p4; OUT="$(gr D-unset-trace bash -c 'unset KIT_WRITE_TRACE; source "$1"; ledger_append runs/sg-1.log START' _ "$LEDGER")"; RC=$?; want_fail D-unset-trace "$RC" "$OUT" 'CREATED.*runs/sg-1.log'
sethost p5; OUT="$(gr E-raw-hook-tmp bash -c 'echo "DRIFT | /tmp/fixture-x" >> "$HOME/'$STATE'/hooks/spec-drift-guard.log"')"; RC=$?; want_fail E-raw-hook-tmp "$RC" "$OUT" 'MODIFIED.*spec-drift-guard.log'
sethost p6; OUT="$(gr F-python-runlog python3 -c 'import os; open(os.path.expanduser("~/'$STATE'/runs/py.log"),"w").write("x\n")')"; RC=$?; want_fail F-python-runlog "$RC" "$OUT" 'CREATED.*runs/py.log'
sethost p7; OUT="$(gr G-trace-wipe bash -c ': > "$KIT_WRITE_TRACE"; source "$1"; ledger_append runs/sg-2.log START; : > "$KIT_WRITE_TRACE"' _ "$LEDGER")"; RC=$?; want_fail G-trace-wipe "$RC" "$OUT" 'CREATED.*runs/sg-2.log'
sethost p8; OUT="$(gr H-trace-rm bash -c 'source "$1"; ledger_append runs/sg-3.log START; mv "$KIT_WRITE_TRACE" "$KIT_WRITE_TRACE.gone"' _ "$LEDGER")"; RC=$?; want_fail H-trace-rm "$RC" "$OUT" 'CREATED.*runs/sg-3.log'
# The suite's own traced writes, and a suite hook run alone, still fail.
sethost p9; OUT="$(gr suite-run-log bash -c 'source "$1"; ledger_append runs/suite-rid.log START' _ "$LEDGER")"; RC=$?; want_fail suite-run-log "$RC" "$OUT" 'CREATED.*runs/suite-rid.log'
sethost p10; OUT="$(gr suite-append bash -c 'bash -c '"'"'source "$1"; ledger_append runs/old.log "GATE | build | ran | x"'"'"' _ "$1"' _ "$LEDGER")"; RC=$?; want_fail suite-append "$RC" "$OUT" 'CREATED.*runs/old.log'
sethost p11; OUT="$(gr suite-hook bash -c 'source "$1"; d="$(kit_hook_log_dir)"; echo "DRIFT | /Users/x/repo" >> "$d/spec-drift-guard.log"' _ "$HOOK_LIB")"; RC=$?; want_fail suite-hook-plain "$RC" "$OUT" 'MODIFIED.*spec-drift-guard.log'
# The ledger append that the live trace names is not enough on its own: a suite write to a DIFFERENT file in runs/ still fails
# while a live process writes its own run log.
sethost p12; live "$H" "$LIVE_RUNLOG"
OUT="$(gr mixed bash -c 'echo x > "$HOME/'$STATE'/runs/raw-suite.log"; sleep 3')"; RC=$?; wait "$LIVE_PID"
if [ "$RC" -eq 1 ] && grep -q 'CREATED.*runs/raw-suite.log' <<<"$OUT" && ! grep -q 'live-agent.log' <<<"$OUT"; then ok "a raw suite create fails while the live run log beside it passes"; else no "mixed rc=$RC out=$OUT"; fi

echo "[16] CI and strict mode keep no tolerance, and a bare diff has no trace to excuse a create"
sethost p13; live "$H" "$LIVE_RUNLOG"
OUT="$(HOME="$H" CI=true bash "$GUARD" run ci-live -- sleep 3 2>&1)"; RC=$?; wait "$LIVE_PID"
if [ "$RC" -eq 1 ] && grep -q 'CREATED.*runs/live-agent.log' <<<"$OUT"; then ok "CI set: a live run log fails"; else no "ci live rc=$RC out=$OUT"; fi
sethost p14; live "$H" "$LIVE_RUNLOG"
OUT="$(HOME="$H" KIT_HOST_STATE_GUARD_STRICT=1 bash "$GUARD" run strict-live -- sleep 3 2>&1)"; RC=$?; wait "$LIVE_PID"
if [ "$RC" -eq 1 ] && grep -q 'CREATED.*runs/live-agent.log' <<<"$OUT"; then ok "KIT_HOST_STATE_GUARD_STRICT=1: a live run log fails"; else no "strict live rc=$RC out=$OUT"; fi
sethost p15
HOME="$H" bash "$GUARD" snapshot "$TMP/s16a"; echo x > "$H/$STATE/runs/live-agent.log"; HOME="$H" bash "$GUARD" snapshot "$TMP/s16b"
OUT="$(HOME="$H" bash "$GUARD" diff "$TMP/s16a" "$TMP/s16b")"; RC=$?
if [ "$RC" -eq 1 ] && grep -q 'CREATED.*live-agent.log' <<<"$OUT"; then ok "no trace: a created run log fails closed"; else no "no trace rc=$RC out=$OUT"; fi

echo "[17] the marker dir: a finished guard leaves none, a dead guard's marker is dropped"
MD="/tmp/.devkit-host-guard.$UID"; before="$(find "$MD" -type f 2>/dev/null | wc -l | tr -d ' ')"
sethost p16; gr marker-check true >/dev/null
after="$(find "$MD" -type f 2>/dev/null | wc -l | tr -d ' ')"
if [ "$before" = "$after" ]; then ok "hsg_run leaves the marker dir as it found it"; else no "markers before=$before after=$after"; fi
mkdir -p "$MD"; echo "$TMP/nowhere" > "$MD/999999"
sethost p17; gr stale-marker true >/dev/null
if [ ! -e "$MD/999999" ]; then ok "a marker whose pid is dead is dropped at the next begin"; else no "stale marker kept"; rm -f "$MD/999999"; fi
rmdir "$MD" 2>/dev/null

echo "[18] run-all: a live run log passes; a suite's ledger, raw and env-stripped writes fail by suite name"
H="$TMP/h18"; fakehost "$H"; mkdir -p "$H/$STATE/runs"
K="$TMP/k18"; mkdir -p "$K/tests/lib"
cp "$KIT_ROOT/tests/run-all.sh" "$K/tests/run-all.sh"
cp "$KIT_ROOT/tests/lib/"{job-count,suites,timeout,host-state-guard,run-lock}.sh "$K/tests/lib/" 2>/dev/null
printf '#!/usr/bin/env bash\nsleep 3\nexit 0\n' > "$K/tests/test-cleanfixture.sh"
live "$H" "$LIVE_RUNLOG"
OUT="$(HOME="$H" KIT_RUN_ALL=1 KIT_TEST_LOCK=0 RUN_ALL_JOBS=1 DWARVES_KIT_LOG_DIR="$TMP/k18logs" bash "$K/tests/run-all.sh" --all 2>&1)"; RC=$?; wait "$LIVE_PID"
if [ "$RC" -eq 0 ] && grep -q 'all 1 suites passed' <<<"$OUT" && [ -f "$H/$STATE/runs/live-agent.log" ]; then ok "a live run log during the run: exit 0"; else no "run-all live rc=$RC out=$OUT"; fi
i=0
for body in 'source "$LEDGER"; ledger_append runs/suite-rid.log x' 'echo x > "$HOME/'$STATE'/runs/suite-rid.log"' 'env -i HOME="$HOME" PATH="$PATH" LEDGER="$LEDGER" bash -c "source \"\$LEDGER\"; ledger_append runs/suite-rid.log x"'; do
  i=$((i+1)); H="$TMP/h18$i"; fakehost "$H"; mkdir -p "$H/$STATE/runs"
  printf '#!/usr/bin/env bash\nsleep 2\nunset DWARVES_KIT_LOG_DIR\nexport LEDGER="%s"\n%s\nsleep 2\nexit 0\n' "$LEDGER" "$body" > "$K/tests/test-leakyfixture.sh"
  OUT="$(HOME="$H" KIT_RUN_ALL=1 KIT_TEST_LOCK=0 RUN_ALL_JOBS=1 DWARVES_KIT_LOG_DIR="$TMP/k18logs" bash "$K/tests/run-all.sh" --all 2>&1)"; RC=$?
  if [ "$RC" -eq 1 ] && grep -q 'HOST STATE MUTATED: this run-all run' <<<"$OUT" && grep -q 'CREATED.*runs/suite-rid.log' <<<"$OUT" && grep -q 'suspect suites.*test-leakyfixture' <<<"$OUT"; then
    ok "leak shape $i: exit 1, names the file and test-leakyfixture"
  else no "run-all leak $i rc=$RC out=$OUT"; fi
done

echo
echo "host-state-guard: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
