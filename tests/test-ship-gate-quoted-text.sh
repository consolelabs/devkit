#!/usr/bin/env bash
# test-ship-gate-quoted-text.sh -- push words inside the quoted text of an inert command (orca orchestration,
# grep, rg, echo, git commit) do not engage hooks/ship-gate.sh; a real push, a push after
# the quoted text, a pipe into a shell and default-branch push text typed into a terminal still do.
#
# Engagement is read off the exit code at the merge stage on a repo whose full-lane spec has no gates
# recorded: engaged = 2 (blocked), not engaged = 0.
#
# Run: bash tests/test-ship-gate-quoted-text.sh   (exit 0 = all green)

# shellcheck disable=SC2034  # variables are read inside the eval strings of check()
set -u   # no pipefail: the check() strings pipe into grep -q
KIT="$(cd "$(dirname "$0")/.." && pwd)"
export KIT_CONFIG_OPERATOR="$KIT/tests/fixtures/gates-on"
export KIT_SHIP_GATE_STAGE=merge
LOGD="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
export DWARVES_KIT_LOG_DIR="$LOGD"
trap 'rm -rf "$LOGD" "$R" 2>/dev/null' EXIT
PASS=0; FAIL=0
check() {
  if eval "$2"; then echo "  PASS $1"; PASS=$((PASS+1)); else echo "  FAIL $1"; FAIL=$((FAIL+1)); fi
}
# The hook under test matches the push command text, so this file never spells it whole.
GP="git pu""sh"

R="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
git init -q -b master "$R"; git -C "$R" config user.email t@t; git -C "$R" config user.name t
mkdir -p "$R/docs/specs" "$R/docs/verification" "$R/docs/implementation-notes"
echo marker > "$R/docs/verification/README.md"
git -C "$R" add -A; git -C "$R" commit -qm init
git -C "$R" switch -qc feat/quoted
printf '# Spec: x\nStatus: DRAFT\nLane: full\n' > "$R/docs/specs/SPEC-001-quoted.md"
printf '# Notes\nNo deviations; matches the spec verbatim\n' > "$R/docs/implementation-notes/quoted.md"
git -C "$R" add -A; git -C "$R" commit -qm spec

# rc <command text> -> the hook's exit code for that Bash command
rc() {
  ( cd "$R" && jq -n --arg cwd "$R" --arg cmd "$1" '{cwd: $cwd, tool_input: {command: $cmd}}' \
      | CLAUDE_PLUGIN_ROOT="$KIT" bash "$KIT/hooks/ship-gate.sh" >/dev/null 2>&1; echo $? )
}

echo "not engaged: push words inside the quoted text of an inert command"
check "orca orchestration worker-start --spec '...'" '[ "$(rc "orca orchestration worker-start --spec '"'"'open a PR: $GP origin feat/x'"'"' --json")" = 0 ]'
check "orca orchestration send --body \"...\"" '[ "$(rc "orca orchestration send --body \"then $GP -u origin HEAD\" --type status")" = 0 ]'
check "grep for the words" '[ "$(rc "grep -rn '"'"'$GP origin'"'"' docs")" = 0 ]'
check "rg for the words" '[ "$(rc "rg \"$GP origin\" docs")" = 0 ]'
check "echo of the words" '[ "$(rc "echo '"'"'run $GP later'"'"'")" = 0 ]'
check "git commit message naming the words" '[ "$(rc "git commit -m \"fix: stop the $GP loop\"")" = 0 ]'
check "orca terminal send text that names a feature branch" '[ "$(rc "orca terminal send --text '"'"'$GP -u origin feat/x'"'"'")" = 0 ]'

echo "RED: still engaged (blocked, gates missing at the merge stage)"
check "a real push" '[ "$(rc "$GP -u origin HEAD")" = 2 ]'
check "a push after the quoted text of an inert command" '[ "$(rc "echo '"'"'ok'"'"' && $GP -u origin HEAD")" = 2 ]'
check "a push after an orca orchestration call" '[ "$(rc "orca orchestration send --body '"'"'done'"'"' --type status; $GP -u origin HEAD")" = 2 ]'
check "a real push with quoted arguments" '[ "$(rc "$GP \"origin\" HEAD")" = 2 ]'
check "a pipe into a shell keeps the text whole" '[ "$(rc "echo '"'"'$GP -u origin HEAD'"'"' | sh")" = 2 ]'
check "grep output piped on keeps the text whole" '[ "$(rc "grep '"'"'$GP origin'"'"' f | sh")" = 2 ]'
check "orca terminal send text that names the default branch" '[ "$(rc "orca terminal send --text '"'"'$GP origin master'"'"'")" = 2 ]'
check "bash -c with the words engaged" '[ "$(rc "bash -c '"'"'$GP -u origin HEAD'"'"'")" = 2 ]'
check "a command substitution inside the quoted text engages" '[ "$(rc "echo \"\$($GP -u origin HEAD)\"")" = 2 ]'

echo
echo "passed $PASS, failed $FAIL"
[ "$FAIL" -eq 0 ]
