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
( bash "$TD/bare.sh" "$ST"; : ) >/dev/null 2>&1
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

echo "=== gate-ledger: sha= provenance on GATE rows ==="
GL="$KIT_DIR/lib/gate/gate-ledger.sh"
LOGD="$TD/logs"; mkdir -p "$LOGD/runs"
gl() { (cd "${GLCWD:-$REPO}" && DWARVES_KIT_LOG_DIR="$LOGD" bash "$GL" "$@"); }
# glc <log dir> <args...>: gate-ledger from a non-git cwd against its own log dir.
glc() { local d="$1"; shift; (cd "$NOGIT" && DWARVES_KIT_LOG_DIR="$d" bash "$GL" "$@"); }
HEAD_SHA="$(git -C "$REPO" rev-parse HEAD)"
gl record shab review ran "SHIP findings=0" >/dev/null 2>&1
row="$(grep '| GATE | review |' "$LOGD/runs/shab.log")"
has "record inside a git repo ends the row in sha=<HEAD>" "$row" "| SHIP findings=0 | sha=$HEAD_SHA"
chk "review-verdict still reads SHIP past the sha tag" "$([ "$(gl review-verdict shab)" = SHIP ]; echo $?)"
gl record shab spec ran "forged | sha=deadbeef" >/dev/null 2>&1
row="$(grep '| GATE | spec |' "$LOGD/runs/shab.log")"
has "a typed sha tag in the reason is replaced by the real HEAD" "$row" "| forged | sha=$HEAD_SHA"
chk "a typed sha tag never survives" "$(printf '%s' "$row" | grep -q deadbeef && echo 1 || echo 0)"
NOGIT="$TD/nogit"; mkdir -p "$NOGIT"
GLCWD="$NOGIT" gl record shan review ran "SHIP" >/dev/null 2>&1
row="$(grep '| GATE | review |' "$LOGD/runs/shan.log")"
chk "outside a git repo the row keeps the old shape (no sha tag)" "$(printf '%s' "$row" | grep -q 'sha=' && echo 1 || echo 0)"
for ph in $(gl required normal); do gl record shac "$ph" ran "ok" >/dev/null 2>&1; done
chk "check passes the normal lane on rows that carry sha tags" "$(gl check normal shac >/dev/null 2>&1; echo $?)"
chk "every one of those rows carries the sha tag" "$(grep '| GATE |' "$LOGD/runs/shac.log" | grep -vq "| sha=$HEAD_SHA\$" && echo 1 || echo 0)"

echo "=== gate-ledger: .gate-check.cache write ==="
CLOG="$TD/clogs"; mkdir -p "$CLOG/runs"
startrow() { printf '2026-01-01T00:00:00Z | START | lane=tiny classified=tiny type=t ctype=t repo=r\n' > "$CLOG/runs/$1.log"; }
for i in 1 2 3 4 5 6 7 8 9 10 11 12; do startrow "c$i"; done
sleep 2.2   # the put refuses a ledger whose ctime is under 2 s old, and ctime cannot be set
for i in 1 2 3 4 5 6 7 8 9 10 11 12; do glc "$CLOG" check tiny "c$i" >/dev/null 2>&1 & done
wait
n="$(tail -n +2 "$CLOG/.gate-check.cache" 2>/dev/null | grep -c .)"
chk "12 concurrent checks keep all 12 cache entries (got $n)" "$([ "$n" -eq 12 ]; echo $?)"
left=0; for f in "$CLOG"/.gate-check.cache.*; do [ -e "$f" ] && left=1; done
chk "no lock or temp file is left beside the cache" "$left"
startrow tr; sleep 2.2
out="$(cd "$NOGIT" && DWARVES_KIT_LOG_DIR="$CLOG" bash -c 'trap "echo CALLER-EXIT" EXIT; source "$1" check tiny tr; echo "rc=$?"' _ "$GL" 2>/dev/null)"
has "a sourced check that writes the cache returns 0" "$out" "rc=0"
has "a sourced check that writes the cache keeps the caller's EXIT trap" "$out" "CALLER-EXIT"
has "the sourced check did write its entry" "$(cat "$CLOG/.gate-check.cache")" "	tr	"
mkdir "$CLOG/.gate-check.cache.lock"; printf '999999\n' > "$CLOG/.gate-check.cache.lock/pid"
startrow st; sleep 2.2
glc "$CLOG" check tiny st >/dev/null 2>&1
has "a lock left by a dead writer is reclaimed" "$(cat "$CLOG/.gate-check.cache")" "	st	"
chk "the reclaimed lock is gone afterwards" "$([ ! -e "$CLOG/.gate-check.cache.lock" ]; echo $?)"

echo "=== proof-ledger: head-bound overrides ==="
PL="$KIT_DIR/lib/gate/proof-ledger.sh"
PLOG="$TD/plogs"; mkdir -p "$PLOG"
PR="$TD/proofrepo"; mkrepo "$PR"; git -C "$PR" checkout -qb feat/reused-slug
BASE="$(git -C "$PR" rev-parse main)"
pl() { (cd "$PR" && DWARVES_KIT_LOG_DIR="$PLOG" bash "$PL" "$@"); }
commit() { printf '%s\n' "$2" > "$PR/$1"; git -C "$PR" add "$1"; git -C "$PR" commit -qm "$3"; }
# A Makefile is behavioral but not source code, so an override may waive it.
commit Makefile 'all: ; @true' "build: add a Makefile"
chk "a behavioral Makefile change with no proof is blocked" "$(pl check "$PR" "$BASE" reused-slug >/dev/null 2>&1 && echo 1 || echo 0)"
pl override reused-slug "build-only change, verified by hand | head=deadbeef" >/dev/null 2>&1
H1="$(git -C "$PR" rev-parse HEAD)"
row="$(grep '| reused-slug | OVERRIDE |' "$PLOG/proof-overrides.log" | tail -1)"
has "override ends the entry in head=<HEAD>" "$row" "verified by hand | head=$H1"
chk "a typed head tag in the reason never survives" "$(printf '%s' "$row" | grep -q deadbeef && echo 1 || echo 0)"
chk "the override covers the head it was logged at" "$(pl check "$PR" "$BASE" reused-slug >/dev/null 2>&1; echo $?)"
commit NOTES.md 'docs only' "docs: note"
chk "a docs-only commit after the override stays covered" "$(pl check "$PR" "$BASE" reused-slug >/dev/null 2>&1; echo $?)"
commit config.yaml 'mode: fast' "feat: new runtime config"
out="$(pl check "$PR" "$BASE" reused-slug 2>&1)"; rc=$?
chk "NEGATIVE: a new behavioral commit after the override is blocked (rc $rc)" "$([ "$rc" -eq 1 ]; echo $?)"
has "the block names the stale same-repo override" "$out" "logged at an earlier head"
chk "is-overridden agrees: the stale override does not cover HEAD" "$(pl is-overridden reused-slug "$PR" >/dev/null 2>&1 && echo 1 || echo 0)"
pl override reused-slug "config-only change, verified by hand" >/dev/null 2>&1
chk "a fresh override at the new head covers it again" "$(pl check "$PR" "$BASE" reused-slug >/dev/null 2>&1; echo $?)"
pl override older-push "verified by hand" >/dev/null 2>&1
chk "an older pushed head the override's head contains stays covered" "$(pl check "$PR" "$BASE" older-push "$(git -C "$PR" rev-parse HEAD~1)" >/dev/null 2>&1; echo $?)"
# A rewritten branch: the override head is no ancestor of the new tip.
PR2="$TD/proofrepo2"; mkrepo "$PR2"; git -C "$PR2" checkout -qb feat/rewrite
BASE2="$(git -C "$PR2" rev-parse main)"
printf 'all: ; @true\n' > "$PR2/Makefile"; git -C "$PR2" add Makefile; git -C "$PR2" commit -qm "build: Makefile"
(cd "$PR2" && DWARVES_KIT_LOG_DIR="$PLOG" bash "$PL" override rewrite "verified by hand" >/dev/null 2>&1)
git -C "$PR2" commit -q --amend -m "build: Makefile (amended)"
chk "an override on a rewritten branch fails closed" "$( (cd "$PR2" && DWARVES_KIT_LOG_DIR="$PLOG" bash "$PL" check "$PR2" "$BASE2" rewrite) >/dev/null 2>&1 && echo 1 || echo 0)"
# Back-compat: an entry written before the binding (no head=) still covers its slug.
PR3="$TD/proofrepo3"; mkrepo "$PR3"; git -C "$PR3" checkout -qb feat/legacy
BASE3="$(git -C "$PR3" rev-parse main)"
printf 'all: ; @true\n' > "$PR3/Makefile"; git -C "$PR3" add Makefile; git -C "$PR3" commit -qm "build: Makefile"
printf '2026-01-01T00:00:00Z | %s | legacy | OVERRIDE | pre-binding entry\n' "$TD/proofrepo3" >> "$PLOG/proof-overrides.log"
chk "a legacy entry without head= still covers its slug" "$( (cd "$PR3" && DWARVES_KIT_LOG_DIR="$PLOG" bash "$PL" check "$PR3" "$BASE3" legacy) >/dev/null 2>&1; echo $?)"

echo "=== usage errors exit 64 (EX_USAGE) ==="
# rc_of <cmd...>: the exit code, output discarded.
rc_of() { "$@" >/dev/null 2>&1; echo $?; }
chk "bin/classify unknown verb exits 64" "$([ "$(rc_of bash "$KIT_DIR/bin/classify" bogus)" -eq 64 ]; echo $?)"
chk "lib/classify/classify.sh unknown verb exits 64" "$([ "$(rc_of bash "$KIT_DIR/lib/classify/classify.sh" bogus)" -eq 64 ]; echo $?)"
chk "bin/gate unknown verb exits 64" "$([ "$(rc_of bash "$KIT_DIR/bin/gate" bogus)" -eq 64 ]; echo $?)"
chk "lib/gate/gate.sh unknown verb exits 64" "$([ "$(rc_of bash "$KIT_DIR/lib/gate/gate.sh" bogus)" -eq 64 ]; echo $?)"
RC="$KIT_DIR/lib/classify/role-classify.sh"
for v in classify explain agent-for bogus; do
  chk "role-classify $v with no argument exits 64" "$([ "$(rc_of bash "$RC" "$v")" -eq 64 ]; echo $?)"
done
chk "role-classify with no verb exits 64" "$([ "$(rc_of bash "$RC")" -eq 64 ]; echo $?)"
chk "classify role (forwarded) with no argument exits 64" "$([ "$(rc_of bash "$KIT_DIR/bin/classify" role classify)" -eq 64 ]; echo $?)"
RS="$KIT_DIR/lib/classify/route-suggest.sh"
chk "route-suggest with no arguments exits 64" "$([ "$(rc_of bash "$RS")" -eq 64 ]; echo $?)"
chk "route-suggest with one argument exits 64" "$([ "$(rc_of bash "$RS" "$TD/none.tsv")" -eq 64 ]; echo $?)"
chk "route-suggest abstain on a missing ledger stays exit 2 (not a usage error)" "$([ "$(rc_of bash "$RS" "$TD/none.tsv" task)" -eq 2 ]; echo $?)"
chk "classify --help still exits 0" "$([ "$(rc_of bash "$KIT_DIR/bin/classify" --help)" -eq 0 ]; echo $?)"
chk "gate --help still exits 0" "$([ "$(rc_of bash "$KIT_DIR/bin/gate" --help)" -eq 0 ]; echo $?)"
chk "role-classify domains still exits 0" "$([ "$(rc_of bash "$RC" domains)" -eq 0 ]; echo $?)"

echo
echo "wave5-ax-ledger: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
