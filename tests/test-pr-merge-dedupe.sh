#!/usr/bin/env bash
# test-pr-merge-dedupe.sh -- pins that scripts/pr-merge.sh judges only the latest run of each check.
# A body edit cancels the older pr-shape run and the newer one passes; the raw rollup still lists both.
# Every green case has a negative control that must be refused: a newer failure, a newer pending run,
# a failing distinct check, and the old behaviour (no dedupe) on the superseded-cancelled case.
# modules under test: scripts/pr-merge.sh
#
# Run: bash tests/test-pr-merge-dedupe.sh
set -uo pipefail
KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/dk-pr-merge-dedupe.XXXXXX")" || exit 1
TMP="$(cd "$TMP" && pwd -P)"
trap 'rm -rf "$TMP"' EXIT

PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "ok - $1"; }
no() { FAIL=$((FAIL + 1)); echo "NOT ok - $1"; }

mkdir -p "$TMP/bin" "$TMP/tmp"
cat >"$TMP/bin/gh" <<'STUB'
#!/usr/bin/env bash
d="$(cd "$(dirname "$0")/.." && pwd)"
case "$1 ${2:-}" in
"pr view")
  field="" expr=""
  shift 3
  while [ $# -gt 0 ]; do
    case "$1" in --json) field="$2"; shift 2 ;; --jq) expr="$2"; shift 2 ;; *) shift ;; esac
  done
  case "$field" in
  isDraft) echo false ;;
  headRefOid) echo deadbeef1234567890 ;;
  mergeable) echo MERGEABLE ;;
  baseRefName) echo main ;;
  changedFiles) echo 1 ;;
  author) echo alice ;;
  body) echo "" ;;
  statusCheckRollup) jq -r "$expr" "$d/checks.json" ;;
  *) exit 1 ;;
  esac ;;
"api repos/{owner}/{repo}/pulls/42/files") echo "F README.md" ;;
"api repos/{owner}/{repo}/contents/"*) echo "HTTP 404 Not Found" >&2; exit 1 ;;
*) exit 1 ;;
esac
STUB
chmod +x "$TMP/bin/gh"

# verdict <checks-json> [pr-merge flags...]: runs the guard in dry-run mode; stderr lands in $TMP/err.
verdict() {
  local checks="$1"; shift
  printf '%s\n' "$checks" >"$TMP/checks.json"
  TMPDIR="$TMP/tmp" PR_MERGE_POLL_SECS=1 PATH="$TMP/bin:$PATH" bash "$KIT_DIR/scripts/pr-merge.sh" --dry-run "$@" 42 >"$TMP/out" 2>"$TMP/err"
}
allowed() { verdict "$@"; [ $? -eq 0 ]; }
refused() { verdict "$@"; [ $? -eq 1 ] && grep -qF "$NAME" "$TMP/err"; }

T1='2026-12-01T10:00:00Z'; T2='2026-12-01T10:05:00Z'
cancelled_then_ok='{"statusCheckRollup":[
 {"name":"pr-shape","conclusion":"CANCELLED","startedAt":"'$T1'","completedAt":"'$T1'"},
 {"name":"pr-shape","conclusion":"SUCCESS","startedAt":"'$T2'","completedAt":"'$T2'"},
 {"name":"test","conclusion":"SUCCESS","startedAt":"'$T1'","completedAt":"'$T1'"}]}'
ok_then_fail='{"statusCheckRollup":[
 {"name":"pr-shape","conclusion":"SUCCESS","startedAt":"'$T1'","completedAt":"'$T1'"},
 {"name":"pr-shape","conclusion":"FAILURE","startedAt":"'$T2'","completedAt":"'$T2'"}]}'
ok_then_running='{"statusCheckRollup":[
 {"name":"pr-shape","conclusion":"SUCCESS","startedAt":"'$T1'","completedAt":"'$T1'"},
 {"name":"pr-shape","conclusion":"","status":"IN_PROGRESS","startedAt":"'$T2'","completedAt":"0001-01-01T00:00:00Z"}]}'
distinct_fail='{"statusCheckRollup":[
 {"name":"pr-shape","conclusion":"SUCCESS","startedAt":"'$T1'"},
 {"name":"test","conclusion":"FAILURE","startedAt":"'$T2'"}]}'
status_ctx='{"statusCheckRollup":[
 {"context":"ci/legacy","state":"FAILURE","startedAt":"'$T1'"},
 {"context":"ci/legacy","state":"SUCCESS","startedAt":"'$T2'"}]}'
running_then_ok='{"statusCheckRollup":[
 {"name":"pr-shape","conclusion":"","status":"IN_PROGRESS","startedAt":"'$T1'","completedAt":"0001-01-01T00:00:00Z"},
 {"name":"pr-shape","conclusion":"SUCCESS","startedAt":"'$T2'","completedAt":"'$T2'"}]}'

if allowed "$cancelled_then_ok"; then ok "older CANCELLED pr-shape + newer SUCCESS pr-shape is allowed"
else no "superseded cancelled run still blocks the merge: $(cat "$TMP/err")"; fi

NAME="pr-shape"
if refused "$ok_then_fail"; then ok "NC: older SUCCESS + newer FAILURE is refused"
else no "NC: a newer failure was not refused: $(cat "$TMP/err")"; fi

if refused "$ok_then_running"; then ok "NC: older SUCCESS + newer IN_PROGRESS is refused as not green"
else no "NC: a newer running check was not refused: $(cat "$TMP/err")"; fi

NAME="test"
if refused "$distinct_fail"; then ok "NC: a FAILURE on a distinct check name is refused and names it"
else no "NC: a distinct failing check was not refused: $(cat "$TMP/err")"; fi

if allowed "$status_ctx"; then ok "StatusContext: older FAILURE + newer SUCCESS on one context is allowed"
else no "superseded status context still blocks: $(cat "$TMP/err")"; fi

# Silent-mask regressions: each case holds a failing or pending entry that an older or timestamp-less
# green entry must not hide. Both array orders run where order could matter.
ZERO='0001-01-01T00:00:00Z'
rollup_case() {
  case "$1" in
  ts_less_ok_vs_fail) printf '%s' '{"statusCheckRollup":[
 {"name":"pr-shape","conclusion":"SUCCESS"},
 {"name":"pr-shape","conclusion":"FAILURE","startedAt":"'$T1'","completedAt":"'$T1'"}]}' ;;
  ts_less_ok_vs_fail_rev) printf '%s' '{"statusCheckRollup":[
 {"name":"pr-shape","conclusion":"FAILURE","startedAt":"'$T1'","completedAt":"'$T1'"},
 {"name":"pr-shape","conclusion":"SUCCESS"}]}' ;;
  zero_ok_vs_fail) printf '%s' '{"statusCheckRollup":[
 {"name":"pr-shape","conclusion":"SUCCESS","startedAt":"'$ZERO'","completedAt":"'$ZERO'"},
 {"name":"pr-shape","conclusion":"FAILURE","startedAt":"'$T1'","completedAt":"'$T1'"}]}' ;;
  typed_ok_vs_status_fail) printf '%s' '{"statusCheckRollup":[
 {"__typename":"CheckRun","name":"pr-shape","conclusion":"SUCCESS","startedAt":"'$T2'","completedAt":"'$T2'"},
 {"__typename":"StatusContext","context":"pr-shape","state":"FAILURE","startedAt":"'$T1'"}]}' ;;
  typed_status_fail_first) printf '%s' '{"statusCheckRollup":[
 {"__typename":"StatusContext","context":"pr-shape","state":"FAILURE","startedAt":"'$T2'"},
 {"__typename":"CheckRun","name":"pr-shape","conclusion":"SUCCESS","startedAt":"'$T1'","completedAt":"'$T1'"}]}' ;;
  queued_newer_start) printf '%s' '{"statusCheckRollup":[
 {"name":"pr-shape","conclusion":"SUCCESS","startedAt":"'$T1'","completedAt":"'$T1'"},
 {"name":"pr-shape","conclusion":"","status":"QUEUED","startedAt":"'$T2'","completedAt":"'$ZERO'"}]}' ;;
  queued_unset_start) printf '%s' '{"statusCheckRollup":[
 {"name":"pr-shape","conclusion":"SUCCESS","startedAt":"'$T1'","completedAt":"'$T1'"},
 {"name":"pr-shape","conclusion":"","status":"QUEUED","startedAt":"'$ZERO'","completedAt":"'$ZERO'"}]}' ;;
  queued_unset_start_first) printf '%s' '{"statusCheckRollup":[
 {"name":"pr-shape","conclusion":"","status":"QUEUED","startedAt":"'$ZERO'","completedAt":"'$ZERO'"},
 {"name":"pr-shape","conclusion":"SUCCESS","startedAt":"'$T1'","completedAt":"'$T1'"}]}' ;;
  queued_no_fields) printf '%s' '{"statusCheckRollup":[
 {"name":"pr-shape","conclusion":"SUCCESS","startedAt":"'$T1'","completedAt":"'$T1'"},
 {"name":"pr-shape","conclusion":null,"status":"QUEUED"}]}' ;;
  same_second_ok_fail) printf '%s' '{"statusCheckRollup":[
 {"name":"pr-shape","conclusion":"SUCCESS","startedAt":"'$T1'","completedAt":"'$T1'"},
 {"name":"pr-shape","conclusion":"FAILURE","startedAt":"'$T1'","completedAt":"'$T1'"}]}' ;;
  same_second_fail_ok) printf '%s' '{"statusCheckRollup":[
 {"name":"pr-shape","conclusion":"FAILURE","startedAt":"'$T1'","completedAt":"'$T1'"},
 {"name":"pr-shape","conclusion":"SUCCESS","startedAt":"'$T1'","completedAt":"'$T1'"}]}' ;;
  same_second_pending_ok) printf '%s' '{"statusCheckRollup":[
 {"name":"pr-shape","conclusion":"SUCCESS","startedAt":"'$T1'","completedAt":"'$T1'"},
 {"name":"pr-shape","conclusion":"","status":"IN_PROGRESS","startedAt":"'$T1'","completedAt":"'$ZERO'"}]}' ;;
  esac
}
NAME="pr-shape"
for kase in ts_less_ok_vs_fail ts_less_ok_vs_fail_rev zero_ok_vs_fail typed_ok_vs_status_fail typed_status_fail_first \
  queued_newer_start queued_unset_start queued_unset_start_first queued_no_fields \
  same_second_ok_fail same_second_fail_ok same_second_pending_ok; do
  if refused "$(rollup_case "$kase")"; then ok "NC: $kase is refused"
  else no "NC: $kase was not refused (a failing or pending check was masked): $(cat "$TMP/err")"; fi
done

# --wait reads the same latest-run view: a stale in-progress run does not hold the wait, a newer one does.
if verdict "$running_then_ok" --wait --timeout 1; then ok "--wait: a superseded in-progress run is not waited on"
else no "--wait still waits on a superseded run: $(cat "$TMP/err")"; fi
if ! verdict "$ok_then_running" --wait --timeout 1 && grep -q 'timed out' "$TMP/err"; then
  ok "NC: --wait on a newer in-progress run times out"
else no "NC: --wait did not wait on the newer in-progress run: $(cat "$TMP/err")"; fi

# NC: the old expression (raw rollup, no dedupe) refuses the superseded-cancelled case, so the control bites.
OLD="$TMP/old-pr-merge.sh"
sed 's/^not_green="\$(view statusCheckRollup "\$latest_def"\(.*\)\[latest\[\]/not_green="$(view statusCheckRollup \1[.statusCheckRollup[]?/' "$KIT_DIR/scripts/pr-merge.sh" >"$OLD"
printf '%s\n' "$cancelled_then_ok" >"$TMP/checks.json"
if cmp -s "$OLD" "$KIT_DIR/scripts/pr-merge.sh"; then
  no "NC: the no-dedupe stand-in was not built (the not_green line moved)"
elif TMPDIR="$TMP/tmp" PATH="$TMP/bin:$PATH" bash "$OLD" --dry-run 42 >/dev/null 2>"$TMP/err"; then
  no "NC: the no-dedupe stand-in allowed the superseded run (test does not bite)"
else
  ok "NC: without the dedupe the superseded CANCELLED run blocks the merge"
fi

echo "---"
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
