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
OUT="$(HOME="$H" KIT_RUN_ALL=1 KIT_SUITE_LOCK=off RUN_ALL_JOBS=1 DWARVES_KIT_LOG_DIR="$TMP/k10logs" bash "$K/tests/run-all.sh" --all 2>&1)"; RC=$?
if [ "$RC" -eq 1 ] && grep -q 'HOST STATE MUTATED: this run-all run' <<<"$OUT" && grep -q 'MODIFIED.*run-1.jsonl' <<<"$OUT" \
   && grep -q 'suspect suites.*test-leakyfixture' <<<"$OUT" && ! grep -q 'suspect suites.*test-cleanfixture' <<<"$OUT"; then
  ok "run-all exits 1 and names test-leakyfixture, not test-cleanfixture"
else no "run-all rc=$RC out=$OUT"; fi
rm -f "$K/tests/test-leakyfixture.sh"
OUT="$(HOME="$H" KIT_RUN_ALL=1 KIT_SUITE_LOCK=off RUN_ALL_JOBS=1 DWARVES_KIT_LOG_DIR="$TMP/k10logs" bash "$K/tests/run-all.sh" --all 2>&1)"; RC=$?
if [ "$RC" -eq 0 ] && grep -q 'all 1 suites passed' <<<"$OUT"; then ok "the clean fixture alone passes"; else no "clean rc=$RC out=$OUT"; fi
OUT="$(HOME="$H" KIT_RUN_ALL=1 KIT_SUITE_LOCK=off RUN_ALL_JOBS=1 KIT_HOST_STATE_GUARD=off DWARVES_KIT_LOG_DIR="$TMP/k10logs" bash "$K/tests/run-all.sh" --all 2>&1)"; RC=$?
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

echo
echo "host-state-guard: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
