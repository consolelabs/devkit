#!/usr/bin/env bash
# scans: hooks/secrets-guard.sh tests/fixtures/secrets-guard-reads.tsv
# test-secrets-guard-reads.sh -- the guard judges what a command reads, not what its text mentions.
# The commands are inert strings; nothing runs them. Each row: want exit, label, command.
#
# Run: bash tests/test-secrets-guard-reads.sh   Pass: "secrets-guard-reads: N passed, 0 failed".
set -uo pipefail
KIT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
HOOK="${READS_TEST_HOOK:-$KIT_DIR/hooks/secrets-guard.sh}"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
export HOME="$TMP/home" KIT_LEDGER_DIR="$TMP/ledger"
mkdir -p "$HOME/.ssh/config.d" "$TMP/proj" && cd "$TMP/proj" || exit 1
: > "$HOME/.ssh/id_rsa"; : > "$HOME/.ssh/config"; : > "$HOME/.ssh/known_hosts"; : > "$HOME/.ssh/config.d/work"
pass=0; fail=0
check() { # <want exit> <label> <command>
  local rc=0
  jq -cn --arg c "$3" '{tool_name:"Bash",tool_input:{command:$c}}' | bash "$HOOK" >/dev/null 2>&1 || rc=$?
  if [ "$rc" = "$1" ]; then pass=$((pass+1)); else
    fail=$((fail+1)); printf 'FAIL %s: want %s, got %s\n' "$2" "$1" "$rc"; fi
}
while IFS=$'\t' read -r want label command; do
  command="${command//\\\\/$'\001'}"; command="${command//\\n/$'\n'}"
  check "$want" "$label" "${command//$'\001'/\\}"
done < "$KIT_DIR/tests/fixtures/secrets-guard-reads.tsv"

# A public name that leads to a private file is private.
ln -s ../id_rsa "$HOME/.ssh/config.d/other"
check 2 "link in the configuration folder" 'cat ~/.ssh/config.d/*'
rm "$HOME/.ssh/config.d/other"; ln -sf id_rsa "$HOME/.ssh/known_hosts"
check 2 "known_hosts is a link" 'cat ~/.ssh/known_hosts'

# Without python3 the whole command counts, as before.
mkdir "$TMP/bin"; printf '#!/bin/sh\nexit 127\n' > "$TMP/bin/python3"; chmod +x "$TMP/bin/python3"
PATH="$TMP/bin:$PATH"
check 2 "no python3, code property" $'python3 - <<\'E\'\nprint(x.key)\nE'
check 0 "no python3, plain command" 'head README.md'

printf 'secrets-guard-reads: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
