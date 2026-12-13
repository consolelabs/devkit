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
trap 'chmod -R u+rwx "$T" 2>/dev/null; case "$T" in /*/*) command rm -rf -- "$T" ;; esac 2>/dev/null' EXIT

# fx: a fresh HOME + state dir with a legacy corpus of two in-flight runs. Sets H, S, OLD, NEW.
fx() {
  H="$(mktemp -d "$T/h.XXXXXX")" || return 1; S="$H/state"; OLD="$S/dwarves-kit/logs"; NEW="$S/devkit/logs"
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
sums() { (cd "$1" && find . -type f | env LC_ALL=C sort | while IFS= read -r f; do printf '%s %s\n' "$(cksum < "$f")" "$f"; done); }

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

echo "== 4 fresh host =="
H="$(mktemp -d "$T/h.XXXXXX")" || exit 1; S="$H/state"; mkdir -p "$H/none"
run() { env -i PATH="$PATH" HOME="$H" XDG_STATE_HOME="$S" KIT_CONFIG_OPERATOR="$H/none" KIT_CONFIG_ROOT="$H/none" "$@"; }
check "fresh host defaults to devkit" "$(root)" "$S/devkit/logs"

echo "== 5 a symlink anywhere refuses the state move, nothing is written through it =="
# Every case plants a real corpus behind (or beside) the link, so a write through it would show.
# evil/logs/runs/p.log is the planted old corpus; sink is an empty dir a destination link points at.
snap() { (cd "$1" && find . | env LC_ALL=C sort; sums "$1"); }
sym_case() {   # <name> <setup function> <expected root, relative to S>
  H="$(mktemp -d "$T/h.XXXXXX")" || return 1; S="$H/state"
  mkdir -p "$H/none" "$S" "$H/evil/logs/runs" "$H/sink"; echo planted > "$H/evil/logs/runs/p.log"
  run() { env -i PATH="$PATH" HOME="$H" XDG_STATE_HOME="$S" KIT_CONFIG_OPERATOR="$H/none" KIT_CONFIG_ROOT="$H/none" "$@"; }
  "$2"
  snap "$H/evil" > "$T/evil.0"; snap "$H/sink" > "$T/sink.0"
  run bash "$KM" >/dev/null 2>"$T/err.txt"
  snap "$H/evil" > "$T/evil.1"; snap "$H/sink" > "$T/sink.1"
  check "$1: nothing written into the link target (old corpus)" "$(cmp -s "$T/evil.0" "$T/evil.1" && echo same)" same
  check "$1: nothing written into the link target (sink)" "$(cmp -s "$T/sink.0" "$T/sink.1" && echo same)" same
  check "$1: no .state-migrated anywhere" "$(find "$H" -name .state-migrated | wc -l | tr -d ' ')" 0
  check "$1: no .migrated anywhere" "$(find "$H" -name .migrated | wc -l | tr -d ' ')" 0
  check "$1: the refusal is announced" "$(grep -c 'state move refused' "$T/err.txt")" 1
  check "$1: planted file never reaches devkit" "$(find "$S/devkit" -name p.log 2>/dev/null | wc -l | tr -d ' ')" 0
}
real_old() { mkdir -p "$S/dwarves-kit/logs/runs"; echo real > "$S/dwarves-kit/logs/runs/r.log"; }
real_new() { mkdir -p "$S/devkit/logs"; : > "$S/devkit/logs/ship-gate.log"; }
setup_parent()   { ln -s "$H/evil" "$S/dwarves-kit"; real_new; }                                   # dwarves-kit -> evil
setup_leaf()     { mkdir -p "$S/dwarves-kit"; ln -s "$H/evil/logs" "$S/dwarves-kit/logs"; real_new; }   # dwarves-kit/logs -> evil/logs
setup_dst_top()  { real_old; ln -s "$H/sink" "$S/devkit"; }                                          # devkit -> sink
setup_dst_leaf() { real_old; mkdir -p "$S/devkit"; ln -s "$H/sink" "$S/devkit/logs"; }               # devkit/logs -> sink
setup_dst_sub()  { real_old; real_new; ln -s "$H/sink" "$S/devkit/logs/runs"; }                       # devkit/logs/runs -> sink
setup_src_inner() { real_old; real_new; ln -s "$H/evil" "$S/dwarves-kit/logs/runs/link"; }           # a link inside the old corpus
sym_case "parent symlink (dwarves-kit -> evil)" setup_parent
check "parent symlink: resolver keeps the old path" "$(root)" "$S/dwarves-kit/logs"
sym_case "leaf symlink (dwarves-kit/logs -> evil)" setup_leaf
check "leaf symlink: resolver keeps the old path" "$(root)" "$S/dwarves-kit/logs"
sym_case "destination symlink (devkit -> sink)" setup_dst_top
sym_case "destination symlink (devkit/logs -> sink)" setup_dst_leaf
sym_case "intermediate symlink (devkit/logs/runs -> sink)" setup_dst_sub
sym_case "symlink inside the old corpus" setup_src_inner
check "inner symlink: the old corpus is still the root" "$(root)" "$S/dwarves-kit/logs"
check "inner symlink: run-a style ledger stays readable" "$(cat "$S/dwarves-kit/logs/runs/r.log")" real

echo "== 6 a partial copy never writes the sentinel =="
# Needs a user who cannot read a chmod 000 entry; root can, so the cases are skipped there.
part() {   # <name> <path to lock, relative to the old logs dir> <dir|file>
  local restore
  fx; hook_writes
  mkdir -p "$OLD/runs/sub"; echo locked > "$OLD/runs/sub/x.log"; echo locked > "$OLD/runs/locked.log"
  chmod 000 "$OLD/$2"
  restore="600"; [ "$3" = dir ] && restore="700"
  if [ "$3" = dir ] && ls "$OLD/$2" >/dev/null 2>&1; then echo "  SKIP $1: this user can read a chmod 000 dir"; chmod "$restore" "$OLD/$2"; return 0; fi
  if [ "$3" = file ] && cat "$OLD/$2" >/dev/null 2>&1; then echo "  SKIP $1: this user can read a chmod 000 file"; chmod "$restore" "$OLD/$2"; return 0; fi
  run bash "$KM" >/dev/null 2>"$T/err.txt"
  check "$1: no .state-migrated" "$([ -e "$NEW/.state-migrated" ] && echo y || echo n)" n
  check "$1: the resolver keeps reading the old dir" "$(root)" "$OLD"
  check "$1: the old ledgers stay visible" "$(show run-a)" "legacy gate a"
  check "$1: the refusal is announced" "$(grep -c 'state move refused' "$T/err.txt")" 1
  check "$1: no .migrated written into the old dir" "$([ -e "$OLD/.migrated" ] && echo y || echo n)" n
  chmod "$restore" "$OLD/$2"
  run bash "$KM" >/dev/null 2>&1
  check "$1: once readable, the next run completes the move" "$([ -e "$NEW/.state-migrated" ] && echo y || echo n)" y
  check "$1: ...and the root flips with every file present" "$(root):$(cat "$NEW/runs/sub/x.log" 2>/dev/null)" "$NEW:locked"
}
part "unreadable subdir" runs/sub dir
part "unreadable file" runs/locked.log file

echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
