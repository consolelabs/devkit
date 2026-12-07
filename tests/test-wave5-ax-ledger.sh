#!/usr/bin/env bash
# shellcheck disable=SC2319  # chk captures the exit status of [ ] tests via $?
# test-wave5-ax-ledger.sh -- SHA-bound gate and proof ledgers, the AX --json envelope and exit-64
# usage contract, and the wrap repo-lock handshake signal deferral.
# modules under test: lib/wrap/wrap-common.sh lib/gate/gate-ledger.sh lib/gate/proof-ledger.sh lib/gate/gate.sh lib/classify/classify.sh lib/classify/lane-classify.sh lib/classify/role-classify.sh lib/classify/route-suggest.sh lib/wrap/wrap-scan.sh lib/wrap/wrap.sh install.sh
#
# Isolation: every case runs under a fresh temp dir (HOME, XDG state, kit log dir, operator config).
#
# Run: bash tests/test-wave5-ax-ledger.sh   (exit 0 = all green)
set -uo pipefail
KIT_DIR="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"

PASS=0; FAIL=0
chk() { if [ "$2" -eq 0 ] 2>/dev/null; then PASS=$((PASS + 1)); echo "  PASS $1"; else FAIL=$((FAIL + 1)); echo "  FAIL $1"; fi; }
has() { chk "$1" "$({ trap '' PIPE; printf '%s' "$2" 2>/dev/null || :; } | grep -qF -- "$3"; echo $?)"; }

TD="$(mktemp -d "${TMPDIR:-/tmp}/kit-w5a.XXXXXX")" || exit 1
TD="$(cd "$TD" && pwd -P)"
trap 'chmod -R u+w "$TD" 2>/dev/null; rm -rf "$TD"' EXIT
export KIT_CONFIG_OPERATOR="$TD/no-operator"
export GIT_CONFIG_GLOBAL="$TD/gitconfig" GIT_CONFIG_NOSYSTEM=1 GIT_TEMPLATE_DIR="$TD/git-template"
mkdir -p "$GIT_TEMPLATE_DIR"
printf '[user]\n\tname = T\n\temail = t@example.invalid\n[commit]\n\tgpgsign = false\n[init]\n\tdefaultBranch = main\n' > "$GIT_CONFIG_GLOBAL"

# mkrepo <dir>: a git repo with one commit on main.
mkrepo() { mkdir -p "$1"; git -C "$1" init -q; echo base > "$1/README.md"; git -C "$1" add README.md; git -C "$1" commit -qm base; }

echo "=== wrap repo lock: handshake signal deferral ==="
REPO="$TD/lockrepo"; mkrepo "$REPO"; export KIT_DIR REPO
# lockh <wrap-common.sh> <state dir>: TERM arrives right after the lock dir is made, inside the
# acquire attempt (a wrapper around _sweep_lock_write_meta signals the process itself).
cat > "$TD/lockh.sh" <<'EOF'
export XDG_STATE_HOME="$2"
. "$1"; . "$KIT_DIR/lib/wrap/wrap-sweep.sh"
eval "_orig_wm() $(declare -f _sweep_lock_write_meta | tail -n +2)"
_sweep_lock_write_meta() { _orig_wm "$@"; kill -TERM "$$"; }
_wrap_repo_lock_acquire "$REPO" 2
echo "survived"
EOF
lock_dirs() { find "$1/wrap/locks" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | grep -c .; }
ST="$TD/st1"; mkdir -p "$ST"
out="$(bash "$TD/lockh.sh" "$KIT_DIR/lib/wrap/wrap-common.sh" "$ST" 2>&1)"; rc=$?
chk "mid-handshake TERM exits 143 (got $rc)" "$([ "$rc" -eq 143 ]; echo $?)"
chk "mid-handshake TERM leaves no lock dir behind" "$([ "$(lock_dirs "$ST")" -eq 0 ]; echo $?)"
chk "mid-handshake TERM is not swallowed (the acquire never returns)" "$(printf '%s' "$out" | grep -q survived && echo 1 || echo 0)"
# Negative control: without the deferral (TERM's default action at the same point) the dir leaks.
ST="$TD/st2"; mkdir -p "$ST"
cat > "$TD/bare.sh" <<'EOF'
export XDG_STATE_HOME="$1"
. "$KIT_DIR/lib/wrap/wrap-common.sh"; . "$KIT_DIR/lib/wrap/wrap-sweep.sh"
_WRAP_LOCK_GATE="$1/wrap/locks/k.gate"; mkdir -p "$1/wrap/locks"
_wrap_repo_lock_acquire_once k "$$" >/dev/null 2>&1; kill -TERM "$$"
EOF
( bash "$TD/bare.sh" "$ST" ) >/dev/null 2>&1
chk "negative control: a TERM after the bare mkdir leaks the lock dir" "$([ "$(lock_dirs "$ST")" -eq 1 ]; echo $?)"
# The caller's traps survive both a timed-out acquire and an acquire/release round-trip. A
# separate process, not a subshell: the arm saves traps only in the process that owns them.
cat > "$TD/traps.sh" <<'EOF'
export XDG_STATE_HOME="$1"
. "$KIT_DIR/lib/wrap/wrap-common.sh"; . "$KIT_DIR/lib/wrap/wrap-sweep.sh"
trap 'echo caller-exit' EXIT; trap 'echo caller-term' TERM
if [ "$2" = held ]; then
  key="$(_wrap_repo_lock_key "$REPO")"; mkdir -p "$1/wrap/locks/$key"; printf '%s\n' "$$" > "$1/wrap/locks/$key/pid"
  _wrap_repo_lock_acquire "$REPO" 1; echo "rc=$?"
else
  _wrap_repo_lock_acquire "$REPO" 2 && echo acquired; _wrap_repo_lock_release
fi
trap -p EXIT; trap -p TERM; trap - EXIT
EOF
ST="$TD/st3"; mkdir -p "$ST"
out="$(bash "$TD/traps.sh" "$ST" held 2>/dev/null)"
has "a timed-out acquire returns 1" "$out" "rc=1"
has "a timed-out acquire restores the caller's EXIT trap" "$out" "echo caller-exit"
has "a timed-out acquire restores the caller's TERM trap" "$out" "echo caller-term"
ST="$TD/st4"; mkdir -p "$ST"
out="$(bash "$TD/traps.sh" "$ST" free 2>/dev/null)"
has "acquire then release works" "$out" "acquired"
has "release restores the caller's EXIT trap" "$out" "echo caller-exit"
has "release restores the caller's TERM trap" "$out" "echo caller-term"
chk "release removes the lock dir" "$([ "$(lock_dirs "$ST")" -eq 0 ]; echo $?)"

echo
echo "wave5-ax-ledger: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
