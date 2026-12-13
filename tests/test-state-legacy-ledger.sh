#!/usr/bin/env bash
# test-state-legacy-ledger.sh -- a hook log written into <state>/devkit/logs must never hide the run
# ledgers still sitting in <state>/dwarves-kit/logs/runs. The old resolver flipped to devkit/logs as
# soon as it held ANY file (ship-gate.log, .migrated, hooks/*, slop-seen-*.tsv), so ship-gate and
# gate-ledger lost every in-flight run. Now only the .state-migrated sentinel, which kit-migrate.sh
# writes after a no-clobber copy that leaves the old dir untouched, flips the root.
#
# Every case runs under `env -i` with a temp HOME and XDG_STATE_HOME: no real host dir is read or written.
# Run: bash tests/test-state-legacy-ledger.sh   (exit 0 = all green)
set -uo pipefail
KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GL="$KIT_DIR/lib/gate/gate-ledger.sh"
KM="$KIT_DIR/lib/telemetry/kit-migrate.sh"
KLD="$KIT_DIR/lib/telemetry/kit-log-dir.sh"
pass=0; fail=0
check() { if [ "$2" = "$3" ]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "  FAIL $1: want '$3' got '$2'"; fi; }
T="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
T="$(cd "$T" && pwd -P)" || exit 1
trap 'case "$T" in /*/*) command rm -rf -- "$T" ;; esac 2>/dev/null' EXIT

# fx: a fresh HOME + state dir with a legacy corpus of two in-flight runs. Sets H, S, OLD, NEW.
fx() {
  H="$(mktemp -d "$T/h.XXXXXX")"; S="$H/state"; OLD="$S/dwarves-kit/logs"; NEW="$S/devkit/logs"
  mkdir -p "$OLD/runs" "$H/none"
  run() { env -i PATH="$PATH" HOME="$H" XDG_STATE_HOME="$S" KIT_CONFIG_OPERATOR="$H/none" KIT_CONFIG_ROOT="$H/none" "$@"; }
  run env KIT_LEDGER_DIR="$OLD" bash "$GL" record run-a think ran "legacy gate a" >/dev/null
  run env KIT_LEDGER_DIR="$OLD" bash "$GL" record run-b spec ran "legacy gate b" >/dev/null
}
# hook_writes: what the hooks drop into the new dir on a live host (the Mini state).
hook_writes() {
  mkdir -p "$NEW/hooks" "$NEW/runs"
  : > "$NEW/.migrated"; : > "$NEW/hooks/.migrated"
  echo "2026 | BLOCKED | ship-gate | x" > "$NEW/ship-gate.log"
  echo "2026 | BLOCKED | ship-gate | y" > "$NEW/hooks/ship-gate.log"
  printf 'a\tb\n' > "$NEW/slop-seen-1.tsv"
}
root() { run bash -c '. "$1"; kit_resolve_log_dir' _ "$KLD"; }
show() { run bash "$GL" show "$1" 2>/dev/null | head -1 | awk -F' [|] ' '{print $5}'; }
sums() { (cd "$1" && find . -type f | LC_ALL=C sort | while IFS= read -r f; do printf '%s %s\n' "$(cksum < "$f")" "$f"; done); }

echo "== 1 hook writes in devkit/logs never hide the legacy run ledgers =="
fx; hook_writes
check "resolver stays on the legacy corpus" "$(root)" "$OLD"
check "gate-ledger show finds run-a" "$(show run-a)" "legacy gate a"
check "gate-ledger show finds run-b" "$(show run-b)" "legacy gate b"
echo "2026 | GATE | think | ran | manual cp | sha=x" > "$NEW/runs/other.log"   # the one manual cp -n copy on the Mini
check "a stray run file in devkit/logs/runs still does not flip the root" "$(root)" "$OLD"
check "...and run-a is still visible" "$(show run-a)" "legacy gate a"
PYB="$(run env PYTHONDONTWRITEBYTECODE=1 python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import events; print(events.default_log_dir())' "$KIT_DIR/lib/bench")"
check "bench default_log_dir mirrors the resolver" "$PYB" "$OLD"
PYS="$(run env PYTHONDONTWRITEBYTECODE=1 python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import stats.config as c; print(c.kit_log_dir())' "$KIT_DIR/lib/stats/src")"
check "stats kit_log_dir follows the resolver" "$PYS" "$OLD"

echo "== 2 kit-migrate: no-clobber copy, source untouched, then the root flips =="
fx; hook_writes
echo "newer devkit content" > "$NEW/runs/run-a.log"          # a newer file in devkit must survive
echo "legacy-only" > "$OLD/runs/run-c.log"
sums "$OLD" > "$T/old.before"
cp "$NEW/hooks/ship-gate.log" "$T/hook.before"
run bash "$KM" >/dev/null 2>&1
check "sentinel written" "$([ -f "$NEW/.state-migrated" ] && echo y || echo n)" y
check "resolver now returns devkit" "$(root)" "$NEW"
check "legacy-only run copied in" "$(cat "$NEW/runs/run-c.log")" "legacy-only"
check "run-b copied in" "$(show run-b)" "legacy gate b"
check "newer devkit file not clobbered" "$(cat "$NEW/runs/run-a.log")" "newer devkit content"
check "devkit hook log not clobbered" "$(cmp -s "$NEW/hooks/ship-gate.log" "$T/hook.before" && echo same)" same
sums "$OLD" > "$T/old.after"
check "legacy source byte-identical after migrate" "$(cmp -s "$T/old.before" "$T/old.after" && echo same)" same
sums "$NEW" > "$T/new.1"; run bash "$KM" >/dev/null 2>&1; sums "$NEW" > "$T/new.2"
check "second migrate is a no-op" "$(cmp -s "$T/new.1" "$T/new.2" && echo same)" same

echo "== 3 explicit overrides still win, with or without the sentinel =="
fx; hook_writes
check "KIT_LEDGER_DIR beats DEVKIT_LOG_DIR and DWARVES_KIT_LOG_DIR" "$(run env KIT_LEDGER_DIR="$H/led" DEVKIT_LOG_DIR="$H/n" DWARVES_KIT_LOG_DIR="$H/o" bash -c '. "$1"; kit_resolve_log_dir' _ "$KLD")" "$H/led"
check "DEVKIT_LOG_DIR beats DWARVES_KIT_LOG_DIR" "$(run env DEVKIT_LOG_DIR="$H/n" DWARVES_KIT_LOG_DIR="$H/o" bash -c '. "$1"; kit_resolve_log_dir' _ "$KLD")" "$H/n"
check "DWARVES_KIT_LOG_DIR alone" "$(run env DWARVES_KIT_LOG_DIR="$H/o" bash -c '. "$1"; kit_resolve_log_dir' _ "$KLD")" "$H/o"
run env DEVKIT_LOG_DIR="$H/pin" bash "$KM" >/dev/null 2>&1
check "a pinned root never triggers the state migration" "$([ -e "$NEW/.state-migrated" ] && echo y || echo n)" n
: > "$NEW/.state-migrated"
check "KIT_LEDGER_DIR still wins after the flip" "$(run env KIT_LEDGER_DIR="$H/led" bash -c '. "$1"; kit_resolve_log_dir' _ "$KLD")" "$H/led"

echo "== 4 fresh host and symlinked legacy =="
H="$(mktemp -d "$T/h.XXXXXX")"; S="$H/state"; mkdir -p "$H/none"
run() { env -i PATH="$PATH" HOME="$H" XDG_STATE_HOME="$S" KIT_CONFIG_OPERATOR="$H/none" KIT_CONFIG_ROOT="$H/none" "$@"; }
check "fresh host defaults to devkit" "$(root)" "$S/devkit/logs"
mkdir -p "$H/evil/runs" "$S"; echo planted > "$H/evil/runs/p.log"; ln -s "$H/evil" "$S/dwarves-kit"
mkdir -p "$S/devkit/logs"; : > "$S/devkit/logs/ship-gate.log"
run bash "$KM" >/dev/null 2>&1
check "a symlinked old state dir is never copied through" "$([ -e "$S/devkit/logs/runs/p.log" ] && echo y || echo n)" n

echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
