#!/usr/bin/env bash
# Inert command strings only. No key, host, or SSH client is needed.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "${tmp:?}"' EXIT
export HOME="$tmp" TMPDIR="$tmp" KIT_LEDGER_DIR="$tmp" DWARVES_KIT_LOG_DIR="$tmp"
export KIT_CONFIG_OPERATOR="$PWD/tests/fixtures/gates-on"
pass=0 fail=0
denied() {
  if [ "$1" = direct ]; then
    jq -e '.decision == "block" and (.reason | startswith("secrets-guard:"))' "$tmp/out" >/dev/null
  else
    grep -q '^secrets-guard:' "$tmp/out"
  fi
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
  for path in direct adapter; do
    hook=(hooks/secrets-guard.sh)
    if [ "$path" = adapter ]; then
      hook=(hooks/anchor-root.sh --runtime codex --event PreToolUse hooks/secrets-guard.sh)
    fi
    rc=0
    bash "${hook[@]}" <<<"$payload" >"$tmp/out" 2>&1 || rc=$?
    if [ "$rc" = "$want" ] && { [ "$rc" = 0 ] || denied "$path"; }; then
      printf 'PASS %s %s (exit %s)\n' "$path" "$label" "$rc"
      pass=$((pass+1))
    else
      printf 'FAIL %s %s (expected %s, got %s)\n' "$path" "$label" "$want" "$rc"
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
