#!/bin/bash
# run.sh -- the one PreToolUse entry for agy: runs the compiled gate, or the same guards from bash without it.
#   run.sh --runtime agy --event PreToolUse <guard.sh>...
# The gate is built by build.sh and is optional. Nothing here may end in silence by accident: to agy
# no output means "allow". So agy-hooks.json sources this file and then prints a refusal: each way
# out that is an answer ends with exit, and a missing or cut file is refused.
case "$0" in */*) D="${0%/*}" ;; *) D=. ;; esac
GATE="$D/devkit-agy-gate"; HOOKS="$D/.."
_deny() { printf '{"decision":"deny","reason":"devkit: agy-gate failed closed (%s). Rebuild it: bash hooks/agy-gate/build.sh"}\n' "$1"; exit 0; }
[ "${1:-} ${2:-} ${3:-} ${4:-}" = "--runtime agy --event PreToolUse" ] && [ $# -ge 5 ] && [ $# -le 11 ] || _deny "bad arguments"

if [ -x "$GATE" ]; then
  "$GATE" "$HOOKS" "${@:5}" 2>/dev/null; rc=$?
  case "$rc" in
    10) exit 0 ;;      # it gave an answer
    126|127) ;;        # it never started (another machine type), so stdin is still whole
    *) _deny "exit $rc" ;;
  esac
fi

# The guards start together, as agy ran them from separate rows. One file descriptor for each, so a full
# disk changes nothing here. LIMIT covers all of them, because agy stops waiting after 30 s. The first
# row is no guard: a jq that is there but does not work would make every guard end in silence.
LIMIT="${DEVKIT_AGY_GATE_LIMIT:-28}"; SECONDS=0
# shellcheck disable=SC2034 # the evals below read IN
IN="$(cat)"; fd=4
exec 3< <(exec 2>/dev/null; ! command -v jq >/dev/null || jq -n true >/dev/null; echo " rc=$?")
for g in "${@:5}"; do
  eval "exec $fd< <(exec 2>/dev/null; printf '%s' \"\$IN\" | bash \"\$HOOKS/anchor-root.sh\" --runtime agy --event PreToolUse \"\$g\"; echo \" rc=\$?\")"
  fd=$((fd + 1))
done
ASK=""; fd=3
for g in jq "${@:5}"; do
  out=""; line=""
  while [ "$SECONDS" -lt "$LIMIT" ] && IFS= read -r -t $((LIMIT - SECONDS)) line <&"$fd"; do
    case "$line" in " rc="*) break ;; *) out="$out$line" ;; esac
  done
  fd=$((fd + 1))
  case "$line:$out" in
    " rc=0:") ;;
    " rc=0:"'{"decision":"deny"'*) printf '%s\n' "$out"; exit 0 ;;
    " rc=0:"'{"decision":"ask"'*) ASK="${ASK:-$out}" ;;
    *) case "$g" in */batch-debt-warn.sh) ;; *) _deny "no answer from ${g##*/}" ;; esac ;;
  esac
done
[ -z "$ASK" ] || printf '%s\n' "$ASK"
exit 0
