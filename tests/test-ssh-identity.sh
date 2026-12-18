#!/usr/bin/env bash
# Inert command strings only. No key, host, or SSH client is needed.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
tmp=$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX") || exit 1
trap 'rm -rf "${tmp:?}"' EXIT
export HOME="$tmp" TMPDIR="$tmp" KIT_LEDGER_DIR="$tmp" DWARVES_KIT_LOG_DIR="$tmp"
export KIT_CONFIG_OPERATOR="$PWD/tests/fixtures/gates-on"
pass=0 fail=0
denied() { # denied <path> [out file]
  local out="${2:-$tmp/out}"
  case "$1" in
    direct) jq -e '.decision == "block" and (.reason | startswith("secrets-guard:"))' "$out" >/dev/null ;;
    agy) jq -e '.decision == "deny" and (.reason | startswith("secrets-guard:"))' "$out" >/dev/null ;;
    *) grep -q '^secrets-guard:' "$out" ;;
  esac
}
mkdir "$tmp/.ssh" || exit 1
: > "$tmp/.ssh/id_fixture"
ln -s "$tmp/.ssh/id_fixture" "$tmp/notes" || exit 1
ln -s "$tmp/.ssh/id_fixture" "$tmp/.ssh/alias.pub" || exit 1
ln -s "$tmp" "$tmp/link" || exit 1
: > "$tmp/.ssh/fixture.pub"
while IFS=$'\t' read -r want label cmd; do
  cmd=${cmd//\\n/$'\n'}
  payload=$(jq -cn --arg cmd "$cmd" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$cmd}}') || exit 1
  # The four paths of one case run as one concurrent batch, each into its own out and rc file;
  # the verdicts are read after the batch. Same cases and paths, about a third of the wall time.
  # The last case's files go first, so a run that dies before writing its rc reads as a failure.
  rm -f "$tmp"/out.* "$tmp"/rc.*
  for path in direct codex devin agy; do
    hook=(hooks/secrets-guard.sh)
    [ "$path" = direct ] || hook=(hooks/anchor-root.sh --runtime "$path" --event PreToolUse hooks/secrets-guard.sh)
    { rc=0; bash "${hook[@]}" <<<"$payload" >"$tmp/out.$path" 2>&1 || rc=$?; echo "$rc" >"$tmp/rc.$path"; } &
  done
  wait
  # Antigravity signals a denial with JSON and exit 0.
  for path in direct codex devin agy; do
    rc="no rc"; read -r rc 2>/dev/null <"$tmp/rc.$path"
    got=$rc
    if [ "$path" = agy ] && [ "$rc" = 0 ] && denied agy "$tmp/out.$path"; then got=2
    elif [ "$path" = agy ] && [ "$rc" != 0 ]; then got="crash $rc"
    fi
    if [ "$got" = "$want" ] && { [ "$got" = 0 ] || [ "$path" = agy ] || denied "$path" "$tmp/out.$path"; }; then
      printf 'PASS %s %s (exit %s)\n' "$path" "$label" "$got"
      pass=$((pass+1))
    else
      printf 'FAIL %s %s (expected %s, got %s)\n' "$path" "$label" "$want" "$got"
      fail=$((fail+1))
    fi
  done
done < tests/fixtures/ssh-identity.tsv
# No reader word or recognizable key name. Only the adapter path check
# resolves this synthetic link to a protected file.
for runtime in codex agy devin; do
  payload=$(jq -cn --arg cmd "ssh -i ~/.ssh/id_fixture example.invalid true; awk 1 $tmp/notes" \
    '{tool_name:"Bash",tool_input:{command:$cmd}}')
  rc=0
  bash hooks/anchor-root.sh --runtime "$runtime" --event PreToolUse hooks/secrets-guard.sh <<<"$payload" >"$tmp/out" 2>&1 || rc=$?
  case "$runtime:$rc" in
    codex:2|devin:2) denied adapter ;;
    agy:0) jq -e '.decision == "deny" and (.reason | startswith("secrets-guard:"))' "$tmp/out" >/dev/null ;;
    *) false ;;
  esac
  if [ "$?" = 0 ]; then
    printf 'PASS %s path replay\n' "$runtime"
    pass=$((pass+1))
  else
    printf 'FAIL %s path replay\n' "$runtime"
    fail=$((fail+1))
  fi
done
printf 'ssh identity: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
