#!/usr/bin/env bash
# test-wrap-worker-hygiene.sh -- negative controls for the multi-worker hygiene wave:
# flag-parser refusals exit 64 fast, the session mark key never collides on
# slash-colliding paths, the shared per-repo lock serializes verbs and nests
# inside one process, and archive-unmerged completes a push that already landed.
# modules under test: lib/wrap/wrap-common.sh lib/wrap/wrap-apply.sh lib/wrap/wrap-merge.sh lib/wrap/wrap-sweep.sh lib/wrap/wrap-session.sh lib/wrap/wrap-start.sh
# Every temp dir this suite makes lives under one root, removed on exit (a suite that forgot its own cleanup left them in the host temp dir).
TEST_TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/kit-suite.XXXXXX")" || exit 1
trap 'rm -rf "${TEST_TMP_ROOT:?}"' EXIT
export TMPDIR="$TEST_TMP_ROOT"
set -uo pipefail
KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$KIT_DIR/tests/lib/wrap-stub.sh"

export XDG_STATE_HOME="$TMPD/state"
mkdir -p "$XDG_STATE_HOME"

REPO="$TMPD/hyg"
mkdir -p "$REPO"; git -C "$REPO" init -q; gitc "$REPO"
git -C "$REPO" symbolic-ref HEAD refs/heads/main
echo base > "$REPO/a"; git -C "$REPO" add a; git -C "$REPO" commit -qm base
git clone -q --bare "$REPO" "$TMPD/hyg.git"
git -C "$REPO" remote add origin "$TMPD/hyg.git"
git -C "$REPO" push -qu origin main  # branch-guard: allow: scratch bare remote under TMPD in a test fixture
git -C "$REPO" fetch -q origin

_lock_key() {
  local common
  common="$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"
  common="$(cd "$(dirname "$common")" && pwd -P)"
  if command -v shasum >/dev/null 2>&1; then printf '%s' "$common" | shasum -a 1 | cut -d' ' -f1
  else printf '%s' "$common" | sha1sum | cut -d' ' -f1; fi
}
KEY="$(_lock_key)"
LOCKDIR="$XDG_STATE_HOME/wrap/locks/$KEY"

# --- flag-parser refusals: missing or flag-shaped values exit 64, never loop ---

t0=$(date +%s); "$WRAP" merge --pr >/dev/null 2>&1; rc=$?; t1=$(date +%s)
chk "wrap merge --pr (trailing, no arg) exits 64" "$([ "$rc" -eq 64 ] && echo 0 || echo 1)"
chk "wrap merge --pr refuses inside 5s (no loop)" "$([ $((t1 - t0)) -lt 5 ] && echo 0 || echo 1)"
"$WRAP" merge --pr --apply >/dev/null 2>&1; rc=$?
chk "wrap merge --pr --apply exits 64" "$([ "$rc" -eq 64 ] && echo 0 || echo 1)"
"$WRAP" merge --verify >/dev/null 2>&1; rc=$?
chk "wrap merge --verify (trailing) exits 64" "$([ "$rc" -eq 64 ] && echo 0 || echo 1)"

"$WRAP" apply --own --apply "$REPO" >/dev/null 2>&1; rc=$?
chk "wrap apply --own --apply <repo> exits 64" "$([ "$rc" -eq 64 ] && echo 0 || echo 1)"
"$WRAP" apply --under --apply "$REPO" >/dev/null 2>&1; rc=$?
chk "wrap apply --under --apply exits 64" "$([ "$rc" -eq 64 ] && echo 0 || echo 1)"
"$WRAP" apply --tips-file --apply "$REPO" >/dev/null 2>&1; rc=$?
chk "wrap apply --tips-file --apply exits 64" "$([ "$rc" -eq 64 ] && echo 0 || echo 1)"

"$WRAP" sweep --unknown >/dev/null 2>&1; rc=$?
chk "wrap sweep --unknown exits 64" "$([ "$rc" -eq 64 ] && echo 0 || echo 1)"
"$WRAP" sweep --no-fetch --apply >/dev/null 2>&1; rc=$?
chk "wrap sweep --no-fetch --apply exits 64" "$([ "$rc" -eq 64 ] && echo 0 || echo 1)"

# --- session mark keys: /tmp/a/b-c and /tmp/a-b/c hash to two files, not one ---

mk_sess_repo() {
  mkdir -p "$1"; git -C "$1" init -q; gitc "$1"
  git -C "$1" symbolic-ref HEAD refs/heads/main
  echo x > "$1/a"; git -C "$1" add a; git -C "$1" commit -qm base
}
mk_sess_repo "$TMPD/a/b-c"; mk_sess_repo "$TMPD/a-b/c"
mkdir -p "$TMPD/marks2"
"$WRAP" session --json --mark-dir "$TMPD/marks2" "$TMPD/a/b-c" "$TMPD/a-b/c" >/dev/null 2>&1
n=$(ls "$TMPD/marks2"/writers-*.json 2>/dev/null | wc -l | tr -d ' ')
chk "slash-colliding paths write two distinct mark files" "$([ "$n" -eq 2 ] && echo 0 || echo 1)"

# --- shared repo lock: a live foreign holder serializes apply/start/sweep ---

mkdir -p "$LOCKDIR"; printf '%s\n' "$$" > "$LOCKDIR/pid"
out="$(WRAP_LOCK_WAIT_SECS=2 "$WRAP" apply --apply "$REPO" 2>&1)"; rc=$?
chk "apply under a live foreign lock exits 2" "$([ "$rc" -eq 2 ] && echo 0 || echo 1)"
chk_has "apply names the lock holder" "$out" "another wrap verb holds"
out="$(WRAP_LOCK_WAIT_SECS=2 "$WRAP" start "$REPO" feat/held 2>&1)"; rc=$?
chk "start under a live foreign lock exits 1" "$([ "$rc" -eq 1 ] && echo 0 || echo 1)"
chk_has "start names the lock holder" "$out" "another wrap verb holds"
out="$("$WRAP" sweep --json "$REPO" 2>/dev/null)"; rc=$?
chk_has "sweep reports the held repo locked, non-blocking" "$out" '"skipped": "locked"'
chk "the foreign lock survives the refusals" "$([ -f "$LOCKDIR/pid" ] && echo 0 || echo 1)"
rm -rf "$LOCKDIR"

# --- lock nesting: a nested acquire inside one process keeps the outer lock ---

(
  . "$KIT_DIR/lib/wrap/wrap-common.sh"
  . "$KIT_DIR/lib/wrap/wrap-sweep.sh"
  _wrap_repo_lock_acquire "$REPO" 5 || exit 9
  _wrap_repo_lock_acquire "$REPO" 5 || exit 8
  _wrap_repo_lock_release
  [ -d "$LOCKDIR" ] || exit 7
  _wrap_repo_lock_release
  [ ! -d "$LOCKDIR" ] || exit 6
) 2>/dev/null
chk "nested acquire/release never drops the outer lock" "$?"

# --- archive-unmerged retry: remote archive ref == local tip completes locally ---

ARC_REPO="$TMPD/arch"; ARC_BARE="$TMPD/arch.git"
mkdir -p "$ARC_REPO"; git -C "$ARC_REPO" init -q; gitc "$ARC_REPO"
git -C "$ARC_REPO" symbolic-ref HEAD refs/heads/main
echo base > "$ARC_REPO/a"; git -C "$ARC_REPO" add a; git -C "$ARC_REPO" commit -qm base
git clone -q --bare "$ARC_REPO" "$ARC_BARE"
git -C "$ARC_REPO" remote add origin "$ARC_BARE"
git -C "$ARC_REPO" push -qu origin main  # branch-guard: allow: scratch bare remote under TMPD in a test fixture
git -C "$ARC_REPO" checkout -qb fix-old
echo old > "$ARC_REPO/old"; git -C "$ARC_REPO" add old; git -C "$ARC_REPO" commit -qm old
today=$(date +%Y%m%d)
git -C "$ARC_REPO" push -qu origin "fix-old:refs/archive/fix-old-$today"  # branch-guard: allow: archive ref on a scratch bare remote under TMPD
git -C "$ARC_REPO" checkout -q main
out="$("$WRAP" apply --archive-unmerged --apply "$ARC_REPO" 2>&1)"; rc=$?
chk "archive retry exits 0 when the remote ref holds the tip" "$rc"
chk_has "archive retry archives, not failed" "$out" "archived fix-old -> refs/archive/fix-old-$today"
chk "archive retry deletes the local branch" "$([ -z "$(git -C "$ARC_REPO" branch --list fix-old)" ] && echo 0 || echo 1)"

# --- a reclaimed stale lock keeps `wrap start` stdout to only the worktree path ---
# ship and adopt read `wt="$(cmd_start ...)": a `note:` line on stdout corrupts the path.
( sh -c ':' ) & dead_pid=$!; wait "$dead_pid" 2>/dev/null || true
mkdir -p "$LOCKDIR"; printf '%s\n' "$dead_pid" > "$LOCKDIR/pid"
out="$(WRAP_LOCK_WAIT_SECS=5 "$WRAP" start "$REPO" feat/stale-claim 2>"$TMPD/stale.err")"; rc=$?
REPO_P="$(cd "$REPO" && pwd -P)"
chk "start reclaims a dead-pid lock dir" "$rc"
chk "start stdout is only the worktree path" \
  "$([ "$out" = "$REPO_P/.claude/worktrees/stale-claim" ] && echo 0 || echo 1)"
chk_has "the reclaim note lands on stderr" "$(cat "$TMPD/stale.err")" "note: reclaimed stale lock"
git -C "$REPO" worktree remove --force "$REPO_P/.claude/worktrees/stale-claim" 2>/dev/null || true

# --- signal teardown: TERM on a lock-holding apply still releases the dir ---
# fetch is shimmed to hang so the verb is parked inside the locked region.
REALGIT="$(command -v git)"
mkdir -p "$TMPD/slowgit"
cat > "$TMPD/slowgit/git" <<EOF
#!/bin/sh
for a in "\$@"; do case "\$a" in fetch) exec sleep 8 ;; esac; done
exec "$REALGIT" "\$@"
EOF
chmod +x "$TMPD/slowgit/git"
PATH="$TMPD/slowgit:$PATH" "$WRAP" apply --apply "$REPO" >/dev/null 2>&1 &
term_pid=$!
i=0; while [ ! -d "$LOCKDIR" ] && [ "$i" -lt 20 ]; do sleep 0.5; i=$(( i + 1 )); done
chk "apply takes the repo lock while it runs" "$([ -d "$LOCKDIR" ] && echo 0 || echo 1)"
kill -TERM "$term_pid" 2>/dev/null || true
i=0; while [ -d "$LOCKDIR" ] && [ "$i" -lt 30 ]; do sleep 0.5; i=$(( i + 1 )); done
chk "TERM on the lock-holding verb releases the dir" "$([ ! -d "$LOCKDIR" ] && echo 0 || echo 1)"
wait "$term_pid" 2>/dev/null || true

echo
if [ "$FAIL" -gt 0 ]; then echo "test-wrap-worker-hygiene: $PASS passed, $FAIL FAILED of $TOTAL" >&2; exit 1; fi
echo "test-wrap-worker-hygiene: all $PASS passed"
