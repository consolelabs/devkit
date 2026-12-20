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
# Host state: the wrap and ledger libs write under ${XDG_STATE_HOME:-$HOME/.local/state}; keep that inside TD (tests/test-host-state-guard.sh).
export HOME="$TD/host" XDG_STATE_HOME="$TD/host/.local/state" XDG_CACHE_HOME="$TD/host/.cache" XDG_CONFIG_HOME="$TD/host/.config"
mkdir -p "$HOME"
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
chk "mid-handshake TERM is not swallowed (the acquire never returns)" "$(grep -q survived <<<"$out" && echo 1 || echo 0)"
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
chk "a typed sha tag never survives" "$(grep -q deadbeef <<<"$row" && echo 1 || echo 0)"
NOGIT="$TD/nogit"; mkdir -p "$NOGIT"
GLCWD="$NOGIT" gl record shan review ran "SHIP" >/dev/null 2>&1
row="$(grep '| GATE | review |' "$LOGD/runs/shan.log")"
chk "outside a git repo the row keeps the old shape (no sha tag)" "$(grep -q 'sha=' <<<"$row" && echo 1 || echo 0)"
for ph in $(gl required normal); do gl record shac "$ph" ran "ok" >/dev/null 2>&1; done
chk "check passes the normal lane on rows that carry sha tags" "$(gl check normal shac >/dev/null 2>&1; echo $?)"
chk "every one of those rows carries the sha tag" "$(grep '| GATE |' "$LOGD/runs/shac.log" | grep -vq "| sha=$HEAD_SHA\$" && echo 1 || echo 0)"

echo "=== gate-ledger: .gate-check.cache write ==="
CLOG="$TD/clogs"; mkdir -p "$CLOG/runs"
startrow() { printf '2026-01-01T00:00:00Z | START | lane=tiny classified=tiny type=t ctype=t repo=r\n' > "$CLOG/runs/$1.log"; }
for i in 1 2 3 4 5 6 7 8 9 10 11 12; do startrow "c$i"; done
sleep 2.5   # the put refuses a ledger whose ctime is under 2 s old, and ctime cannot be set
for i in 1 2 3 4 5 6 7 8 9 10 11 12; do glc "$CLOG" check tiny "c$i" >/dev/null 2>&1 & done
wait
n="$(tail -n +2 "$CLOG/.gate-check.cache" 2>/dev/null | grep -c .)"
chk "12 concurrent checks keep all 12 cache entries (got $n)" "$([ "$n" -eq 12 ]; echo $?)"
left=0; for f in "$CLOG"/.gate-check.cache.*; do [ -e "$f" ] && left=1; done
chk "no lock or temp file is left beside the cache" "$left"
startrow tr; sleep 2.5
out="$(cd "$NOGIT" && DWARVES_KIT_LOG_DIR="$CLOG" bash -c 'trap "echo CALLER-EXIT" EXIT; source "$1" check tiny tr; echo "rc=$?"' _ "$GL" 2>/dev/null)"
has "a sourced check that writes the cache returns 0" "$out" "rc=0"
has "a sourced check that writes the cache keeps the caller's EXIT trap" "$out" "CALLER-EXIT"
has "the sourced check did write its entry" "$(cat "$CLOG/.gate-check.cache")" "	tr	"
mkdir "$CLOG/.gate-check.cache.lock"; printf '999999\n' > "$CLOG/.gate-check.cache.lock/pid"
startrow st
for i in 1 2 3 4 5 6; do startrow "sr$i"; done
startrow dw
sleep 2.5
glc "$CLOG" check tiny st >/dev/null 2>&1
has "a lock left by a dead writer is reclaimed" "$(cat "$CLOG/.gate-check.cache")" "	st	"
chk "the reclaimed lock is gone afterwards" "$([ ! -e "$CLOG/.gate-check.cache.lock" ]; echo $?)"
mkdir "$CLOG/.gate-check.cache.lock"; printf '999999\n' > "$CLOG/.gate-check.cache.lock/pid"
for i in 1 2 3 4 5 6; do glc "$CLOG" check tiny "sr$i" >/dev/null 2>&1 & done
wait
sr_n="$(grep -c '	sr[1-6]	' "$CLOG/.gate-check.cache" 2>/dev/null || true)"
chk "6 concurrent writers reclaiming a dead lock keep all 6 entries (got $sr_n)" "$([ "$sr_n" -eq 6 ]; echo $?)"
left=0; for f in "$CLOG"/.gate-check.cache.*; do [ -e "$f" ] && left=1; done
chk "no lock, reclaim gate, or temp file is left after concurrent reclaim" "$left"
# bash opens a folder lock without O_EXCL, so a folder moved away mid-open leaves an empty, unowned
# lock. That window cannot be hit on demand: assert that no write is ever aimed at a folder.
rm -rf "$CLOG"/.gate-check.cache.lock*   # a failed check above must not decide this one
mkdir "$CLOG/.gate-check.cache.lock"; printf '999999\n' > "$CLOG/.gate-check.cache.lock/pid"
(cd "$NOGIT" && HITS="$TD/lockwrites" DWARVES_KIT_LOG_DIR="$CLOG" bash -c '
  set -T
  trap '\''case "$BASH_COMMAND" in *"> \"\$lock\""*) if [ -d "$lock" ]; then echo dir; else echo free; fi >> "$HITS" ;; esac'\'' DEBUG
  source "$1" check tiny dw' _ "$GL") >/dev/null 2>&1
dw_dir="$(grep -c '^dir$' "$TD/lockwrites" 2>/dev/null || true)"; dw_free="$(grep -c '^free$' "$TD/lockwrites" 2>/dev/null || true)"
chk "a folder lock is never opened for writing (on a folder: ${dw_dir:-0}, free: ${dw_free:-0})" "$([ "${dw_dir:-0}" -eq 0 ] && [ "${dw_free:-0}" -ge 1 ]; echo $?)"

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
chk "a typed head tag in the reason never survives" "$(grep -q deadbeef <<<"$row" && echo 1 || echo 0)"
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

echo "=== AX --json envelope ==="
# env_ok <label> <json> <schema> <exit code>: the output parses, names the schema, and carries ok,
# code, exit_code (equal to the real exit code), an object state and a warnings array.
env_ok() {
  local j="$2"
  chk "$1: parses as JSON" "$(printf '%s' "$j" | jq -e . >/dev/null 2>&1; echo $?)"
  chk "$1: schema is $3" "$(printf '%s' "$j" | jq -e --arg s "$3" '.schema == $s' >/dev/null 2>&1; echo $?)"
  chk "$1: exit_code $4 matches the real exit, ok and code agree" "$(printf '%s' "$j" | jq -e --argjson rc "$4" \
    '.exit_code == $rc and .ok == ($rc == 0) and (.code | IN("OK","REFUSED","ERROR")) and ((.code == "OK") == .ok)
     and (.state | type == "object") and (.warnings | type == "array")' >/dev/null 2>&1; echo $?)"
}
LCS="$KIT_DIR/lib/classify/lane-classify.sh"
j="$(bash "$LCS" classify --json "add auth token rotation to the login flow" 2>/dev/null)"; rc=$?
env_ok "classify --json" "$j" devkit.classify.classify/1 "$rc"
chk "classify --json: state.lane equals the plain verb's lane" "$([ "$(printf '%s' "$j" | jq -r .state.lane)" = "$(bash "$LCS" classify "add auth token rotation to the login flow" 2>/dev/null)" ]; echo $?)"
chk "classify --json: the full suggestion lands in state and warnings" "$(printf '%s' "$j" | jq -e '(.state.suggest_full | index("auth")) and (.warnings[0] | startswith("LANE-SUGGEST"))' >/dev/null; echo $?)"
chk "classify without --json stays one plain line" "$([ "$(bash "$LCS" classify "fix a typo" 2>/dev/null)" = tiny ]; echo $?)"
j="$(bash "$LCS" check --json tiny "fix the crash in the parser" 2>/dev/null)"; rc=$?
env_ok "check --json" "$j" devkit.classify.check/1 "$rc"
chk "check --json: a downgrade is flagged with chosen and suggested" "$(printf '%s' "$j" | jq -e '.state.downgrade and .state.chosen == "tiny" and .state.suggested == "bug"' >/dev/null; echo $?)"
j="$(bash "$LCS" check --json nolane "x" 2>/dev/null)"; rc=$?
env_ok "check --json on an unknown lane" "$j" devkit.classify.check/1 "$rc"
chk "check --json on an unknown lane: exit 64, code ERROR" "$([ "$rc" -eq 64 ] && [ "$(printf '%s' "$j" | jq -r .code)" = ERROR ]; echo $?)"
printf 'add a migration for the users table\n' > "$TD/spec.md"
j="$(bash "$LCS" escalate --json tiny "$TD/spec.md" 2>/dev/null)"; rc=$?
env_ok "escalate --json" "$j" devkit.classify.escalate/1 "$rc"
chk "escalate --json: decision ESCALATE from tiny" "$(printf '%s' "$j" | jq -e '.state.decision == "ESCALATE" and .state.current == "tiny"' >/dev/null; echo $?)"
FR="$TD/floorrepo"; mkrepo "$FR"; mkdir -p "$FR/db/migrations"; echo 'create table t (id int);' > "$FR/db/migrations/001.sql"
git -C "$FR" add -A; git -C "$FR" commit -qm "db: add t"
j="$(bash "$LCS" floor --json "$FR" HEAD~1 2>/dev/null)"; rc=$?
env_ok "floor --json" "$j" devkit.classify.floor/1 "$rc"
chk "floor --json: a migration path is a full hit" "$(printf '%s' "$j" | jq -e '.state.floor == "full" and (.state.hits[0].path == "db/migrations/001.sql")' >/dev/null; echo $?)"
j="$(bash "$LCS" floor --json "$REPO" HEAD 2>/dev/null)"; rc=$?
chk "floor --json: an empty diff has floor null and no hits" "$(printf '%s' "$j" | jq -e '.state.floor == null and (.state.hits | length) == 0' >/dev/null; echo $?)"

j="$(gl show --json shab 2>/dev/null)"; rc=$?
env_ok "gate-ledger show --json" "$j" devkit.gate.show/1 "$rc"
chk "show --json: rows split on ' | ' with kind and fields" "$(printf '%s' "$j" | jq -e '.state.rid == "shab" and (.state.rows | map(select(.kind == "GATE")) | length) == 2 and (.state.rows[0].fields[-1] | startswith("sha="))' >/dev/null; echo $?)"
j="$(gl show --json no-such-rid 2>/dev/null)"; rc=$?
env_ok "show --json on a missing ledger" "$j" devkit.gate.show/1 "$rc"
j="$(gl check --json normal shab 2>/dev/null)"; rc=$?
env_ok "gate-ledger check --json (gaps)" "$j" devkit.gate.check/1 "$rc"
chk "check --json: missing gates are REFUSED with the phase list" "$(printf '%s' "$j" | jq -e '.code == "REFUSED" and .exit_code == 1 and (.state.missing | index("build")) and .state.pass == false' >/dev/null; echo $?)"
j="$(gl check --json normal shac 2>/dev/null)"; rc=$?
env_ok "gate-ledger check --json (pass)" "$j" devkit.gate.check/1 "$rc"
chk "check --json: a complete lane is OK with no missing gates" "$(printf '%s' "$j" | jq -e '.ok and (.state.missing | length) == 0' >/dev/null; echo $?)"
j="$(gl check --json 2>/dev/null)"; rc=$?
chk "check --json with no args: exit 64, code ERROR" "$([ "$rc" -eq 64 ] && [ "$(printf '%s' "$j" | jq -r .code)" = ERROR ]; echo $?)"
chk "check without --json keeps its plain exit" "$(gl check normal shab >/dev/null 2>&1; [ $? -eq 1 ]; echo $?)"

j="$(pl check --json "$PR" "$BASE" reused-slug 2>/dev/null)"; rc=$?
env_ok "proof-ledger check --json (covered)" "$j" devkit.proof.check/1 "$rc"
chk "proof check --json: the fresh override shows as overridden, class behavioral" "$(printf '%s' "$j" | jq -e '.ok and .state.overridden and .state.class == "behavioral" and (.state.head | length) == 40' >/dev/null; echo $?)"
j="$(pl check --json "$PR" "$BASE" no-override-slug 2>/dev/null)"; rc=$?
env_ok "proof-ledger check --json (blocked)" "$j" devkit.proof.check/1 "$rc"
chk "proof check --json: a block is REFUSED with the reasons as warnings" "$(printf '%s' "$j" | jq -e '.code == "REFUSED" and .state.blocked and (.warnings | map(select(startswith("BLOCKED"))) | length) == 1' >/dev/null; echo $?)"
j="$(pl check --json 2>/dev/null)"; rc=$?
chk "proof check --json with no args: exit 64, code ERROR" "$([ "$rc" -eq 64 ] && [ "$(printf '%s' "$j" | jq -r .code)" = ERROR ]; echo $?)"

WRAPB="$KIT_DIR/bin/wrap"
export _WRAP_GH_STATE=unavailable XDG_STATE_HOME="$TD/xdg"
WR="$TD/wraprepo"; BARE="$TD/wrapremote.git"; mkrepo "$WR"
# merged-one carries its own commit, fast-forwarded into main before the remote exists: a used
# branch that is an ancestor of origin/main (SAFE). wip is one commit ahead (LEAVE).
git -C "$WR" checkout -qb merged-one; echo m > "$WR/m"; git -C "$WR" add m; git -C "$WR" commit -qm merged
git -C "$WR" checkout -q main; git -C "$WR" merge -q --ff-only merged-one
git clone -q --bare "$WR" "$BARE"; git -C "$WR" remote add origin "$BARE"; git -C "$WR" fetch -q origin
git -C "$WR" remote set-head origin main >/dev/null 2>&1
git -C "$WR" checkout -qb wip; echo w > "$WR/w"; git -C "$WR" add w; git -C "$WR" commit -qm wip
j="$(bash "$WRAPB" default-branch --json "$WR" 2>/dev/null)"; rc=$?
env_ok "wrap default-branch --json" "$j" devkit.wrap.default-branch/1 "$rc"
chk "default-branch --json: state.default_branch is main" "$(printf '%s' "$j" | jq -e '.state.default_branch == "main"' >/dev/null; echo $?)"
j="$(bash "$WRAPB" default-branch --json "$NOGIT" 2>/dev/null)"; rc=$?
env_ok "wrap default-branch --json on a non-repo" "$j" devkit.wrap.default-branch/1 "$rc"
chk "default-branch without --json stays the bare name" "$([ "$(bash "$WRAPB" default-branch "$WR" 2>/dev/null)" = main ]; echo $?)"
j="$(bash "$WRAPB" scan --json "$WR" "$NOGIT" 2>/dev/null)"; rc=$?
env_ok "wrap scan --json" "$j" devkit.wrap.scan/1 "$rc"
chk "scan --json: one object per repo, the non-repo carries its error" "$(printf '%s' "$j" | jq -e '(.state.repos | length) == 2 and .state.repos[1].error == "not a git repo"' >/dev/null; echo $?)"
chk "scan --json: default branch, checkout and ahead count" "$(printf '%s' "$j" | jq -e '.state.repos[0] | .default_branch == "main" and .checkout == "wip" and .ahead == 1 and .behind == 0' >/dev/null; echo $?)"
chk "scan --json: branch verdicts (merged-one safe, wip leave)" "$(printf '%s' "$j" | jq -e '.state.repos[0].branches | (map(select(.name == "merged-one"))[0].safe == true) and (map(select(.name == "wip"))[0].verdict == "leave")' >/dev/null; echo $?)"
chk "scan --json: gh unavailable reads as open_prs null plus a note" "$(printf '%s' "$j" | jq -e '.state.repos[0] | .open_prs == null and .gh_note == "(gh unavailable)"' >/dev/null; echo $?)"
j="$(bash "$WRAPB" scan --json 2>/dev/null)"; rc=$?
chk "scan --json with no repo: exit 64, code ERROR" "$([ "$rc" -eq 64 ] && [ "$(printf '%s' "$j" | jq -r .code)" = ERROR ]; echo $?)"
has "scan without --json keeps the prose report" "$(bash "$WRAPB" scan "$WR" 2>/dev/null)" "merged-one  [SAFE-d: ancestor of origin/main]"
unset _WRAP_GH_STATE

echo "=== install.sh --json ==="
IH="$TD/ihome"; mkdir -p "$IH/cwd" "$IH/tmp" "$IH/.claude"
# inst <args...>: install.sh in a fresh HOME, stdout in $IH/out, stderr in $IH/err, exit code echoed.
inst() {
  ( cd "$IH/cwd" && env -u CLAUDE_DIR -u DWARVES_KIT -u KIT_CONFIG_ROOT -u KIT_FORCE_FULL -u XDG_STATE_HOME -u XDG_CONFIG_HOME \
      -u KIT_LEDGER_DIR HOME="$IH" TMPDIR="$IH/tmp" KIT_CONFIG_OPERATOR="$IH/none" bash "$KIT_DIR/install.sh" "$@" ) > "$IH/out" 2> "$IH/err"
  echo $?
}
rc="$(inst --json)"
env_ok "install.sh --json" "$(cat "$IH/out")" devkit.install.install/1 "$rc"
chk "install --json: stdout is the envelope alone" "$(jq -e 'type == "object"' "$IH/out" >/dev/null 2>&1 && [ "$(jq -s length "$IH/out")" -eq 1 ]; echo $?)"
chk "install --json: state lists the [ok] steps and the enabled modules" "$(jq -e '(.state.ok | length) > 10 and (.state.enabled_modules | length) > 0 and .state.mode == "install"' "$IH/out" >/dev/null; echo $?)"
chk "install --json: the install really happened (settings.json written)" "$(jq -e '.hooks' "$IH/.claude/settings.json" >/dev/null 2>&1; echo $?)"
chk "install --json: no temp file left behind" "$([ -z "$(ls -A "$IH/tmp")" ]; echo $?)"
rc="$(inst --json --bogus)"
env_ok "install.sh --json with an unknown flag" "$(cat "$IH/out")" devkit.install.install/1 "$rc"
chk "install --json --bogus: exit 64, the error is a warning and still on stderr" "$([ "$rc" -eq 64 ] && jq -e '.warnings[0] | startswith("[error] unknown argument")' "$IH/out" >/dev/null && grep -q 'unknown argument' "$IH/err"; echo $?)"
rc="$(inst --uninstall --json)"
env_ok "install.sh --uninstall --json" "$(cat "$IH/out")" devkit.install.uninstall/1 "$rc"
chk "uninstall --json: settings.json no longer carries a kit hook" "$(jq -e '[(.hooks // {})[][]?.hooks[]?.command] | map(select(test("dwarves-kit"))) | length == 0' "$IH/.claude/settings.json" >/dev/null 2>&1; echo $?)"
# With the Claude Code plugin installed the installer refuses to wire hooks but exits 0: the
# envelope says REFUSED (ok false) and lists the refusal, the exit code stays the installer's.
IP="$TD/iplugin"; mkdir -p "$IP/cwd" "$IP/tmp" "$IP/.claude/plugins/cache/dwarves-marketplace/kit/1.0.0/lib"
( cd "$IP/cwd" && env -u CLAUDE_DIR -u DWARVES_KIT -u KIT_CONFIG_ROOT -u KIT_FORCE_FULL -u XDG_STATE_HOME -u XDG_CONFIG_HOME \
    -u KIT_LEDGER_DIR HOME="$IP" TMPDIR="$IP/tmp" KIT_CONFIG_OPERATOR="$IP/none" bash "$KIT_DIR/install.sh" --json ) > "$IP/out" 2>/dev/null
rc=$?
chk "install --json under the plugin: exit 0, code REFUSED, ok false, the refusal listed" "$([ "$rc" -eq 0 ] && jq -e '.code == "REFUSED" and .ok == false and .exit_code == 0 and (.state.refused | length) > 0' "$IP/out" >/dev/null; echo $?)"
rc="$(inst --no-mods)"
chk "install without --json keeps the prose (exit 0)" "$([ "$rc" -eq 0 ] && grep -q '^=== Done ===' "$IH/out"; echo $?)"

echo
echo "wave5-ax-ledger: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
