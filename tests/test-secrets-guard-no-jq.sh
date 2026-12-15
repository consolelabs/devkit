#!/usr/bin/env bash
# Offline regression tests for hooks/secrets-guard.sh when jq is missing from PATH.
# Verifies fail-closed behavior (exit 2, block JSON on stdout, diagnostic on stderr)
# across restricted PATHs (without jq, and empty PATH without cat/mkdir/date) as well
# as normal jq-present allow and block paths. Compatible with bash 3.2 and bash 5.x.
set -uo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOOK="${SECRETS_GUARD_BIN:-$KIT_DIR/hooks/secrets-guard.sh}"

BASH_BIN="${BASH:-/bin/bash}"
case "$BASH_BIN" in
  /*) ;;
  *) BASH_BIN="$(command -v "$BASH_BIN" 2>/dev/null || printf '/bin/bash')" ;;
esac

JQ_BIN="$(command -v jq 2>/dev/null || true)"
if [ -z "$JQ_BIN" ]; then
  echo "FAIL: jq is required on host PATH to validate test assertions" >&2
  exit 1
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
trap 'rm -rf "${TMP:?}"' EXIT

export HOME="$TMP"
export TMPDIR="$TMP"
export KIT_LEDGER_DIR="$TMP"
export DWARVES_KIT_LOG_DIR="$TMP"
export KIT_CONFIG_OPERATOR="$TMP/no-operator-config"

NOJQ_BIN="$TMP/bin-no-jq"
EMPTY_BIN="$TMP/bin-empty"
NOEXEC_JQ_BIN="$TMP/bin-noexec-jq"
BROKEN_JQ_BIN="$TMP/bin-broken-jq"
mkdir -p "$NOJQ_BIN" "$EMPTY_BIN" "$NOEXEC_JQ_BIN" "$BROKEN_JQ_BIN"

for b in bash cat mkdir date dirname basename awk grep sed tr realpath head; do
  bp="$(command -v "$b" 2>/dev/null || true)"
  if [ -n "$bp" ]; then
    ln -sf "$bp" "$NOJQ_BIN/$b"
    ln -sf "$bp" "$NOEXEC_JQ_BIN/$b"
    ln -sf "$bp" "$BROKEN_JQ_BIN/$b"
  fi
done

printf '#!/bin/sh\nexit 0\n' > "$NOEXEC_JQ_BIN/jq"
chmod 644 "$NOEXEC_JQ_BIN/jq"

printf '#!/bin/sh\nexit 3\n' > "$BROKEN_JQ_BIN/jq"
chmod 755 "$BROKEN_JQ_BIN/jq"

if [ -e "$NOJQ_BIN/jq" ] || [ -e "$NOJQ_BIN/python3" ]; then
  echo "FAIL: restricted PATH must not contain jq or python3" >&2
  exit 1
fi

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); printf '  PASS  %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$1"; }

IN_FILE="$TMP/in.json"
OUT_FILE="$TMP/out.txt"
ERR_FILE="$TMP/err.txt"
LOG_FILE="$TMP/hooks/secrets-guard.log"
HOST_PATH="$PATH"

run_case() {
  local path_val="$1" payload="$2" rc=0
  printf '%s' "$payload" > "$IN_FILE"
  : > "$OUT_FILE"
  : > "$ERR_FILE"
  (
    export PATH="$path_val"
    "$BASH_BIN" "$HOOK"
  ) < "$IN_FILE" > "$OUT_FILE" 2> "$ERR_FILE" || rc=$?
  return "$rc"
}

assert_fail_closed_no_jq() {
  local label="$1" path_val="$2" payload="$3" rc=0
  rm -f "$LOG_FILE"
  run_case "$path_val" "$payload" || rc=$?
  if [ "$rc" -eq 2 ]; then
    pass "$label (exit 2)"
  else
    fail "$label (expected exit 2, got $rc)"
  fi
  if "$JQ_BIN" -e '.decision == "block" and (.reason | type == "string") and (.reason | startswith("secrets-guard:")) and (.reason | contains("jq"))' "$OUT_FILE" >/dev/null 2>&1; then
    pass "$label (valid block JSON on stdout)"
  else
    fail "$label (missing or invalid block JSON on stdout: $(cat "$OUT_FILE" 2>/dev/null))"
  fi
  if grep -q 'secrets-guard:' "$ERR_FILE" 2>/dev/null && grep -q 'jq' "$ERR_FILE" 2>/dev/null; then
    pass "$label (diagnostic on stderr)"
  else
    fail "$label (missing diagnostic on stderr: $(cat "$ERR_FILE" 2>/dev/null))"
  fi
}

echo "=== 1. Restricted PATH without jq or python3 (fail-closed) ==="
assert_fail_closed_no_jq "no-jq Read ~/.ssh/id_rsa" "$NOJQ_BIN" \
  '{"tool_name":"Read","tool_input":{"file_path":"~/.ssh/id_rsa"}}'
if grep -q '| BLOCKED | PreToolUse | jq missing$' "$LOG_FILE" 2>/dev/null && ! grep -q 'id_rsa' "$LOG_FILE" 2>/dev/null; then
  pass "no-jq Read ~/.ssh/id_rsa (log records jq missing without secret path)"
else
  fail "no-jq Read ~/.ssh/id_rsa (unexpected log content: $(cat "$LOG_FILE" 2>/dev/null))"
fi

assert_fail_closed_no_jq "no-jq Read /proj/.env" "$NOJQ_BIN" \
  '{"tool_name":"Read","tool_input":{"file_path":"/proj/.env"}}'

assert_fail_closed_no_jq "no-jq Edit /proj/secrets.pem" "$NOJQ_BIN" \
  '{"tool_name":"Edit","tool_input":{"file_path":"/proj/secrets.pem"}}'

assert_fail_closed_no_jq "no-jq Bash cat ~/.ssh/id_rsa" "$NOJQ_BIN" \
  '{"tool_name":"Bash","tool_input":{"command":"cat ~/.ssh/id_rsa"}}'

FAKE_TOK='ghp''_abcd1234abcd1234abcd1234abcd1234abcd'
FAKE_AWS='AK''IAABCDEFGHIJKLMNOP'
SYNTH_PAYLOAD="$("$JQ_BIN" -cn --arg cmd "echo $FAKE_TOK $FAKE_AWS && cat ~/.ssh/id_rsa" '{tool_name:"Bash",tool_input:{command:$cmd}}')"
assert_fail_closed_no_jq "no-jq Bash with synthetic credential fixtures" "$NOJQ_BIN" "$SYNTH_PAYLOAD"
if grep -qF "$FAKE_TOK" "$OUT_FILE" "$ERR_FILE" "$LOG_FILE" 2>/dev/null \
   || grep -qF "$FAKE_AWS" "$OUT_FILE" "$ERR_FILE" "$LOG_FILE" 2>/dev/null; then
  fail "no-jq synthetic credential fixtures leaked into output or log"
else
  pass "no-jq synthetic credential fixtures absent from output and log"
fi

assert_fail_closed_no_jq "no-jq benign Read /proj/src/main.go" "$NOJQ_BIN" \
  '{"tool_name":"Read","tool_input":{"file_path":"/proj/src/main.go"}}'

assert_fail_closed_no_jq "no-jq benign Bash ls -la" "$NOJQ_BIN" \
  '{"tool_name":"Bash","tool_input":{"command":"ls -la"}}'

echo "=== 2. Empty PATH without jq, python3, cat, mkdir, or date (fail-closed) ==="
assert_fail_closed_no_jq "empty-PATH Read ~/.ssh/id_rsa" "$EMPTY_BIN" \
  '{"tool_name":"Read","tool_input":{"file_path":"~/.ssh/id_rsa"}}'
if grep -qi 'command not found' "$ERR_FILE" 2>/dev/null; then
  fail "empty-PATH Read ~/.ssh/id_rsa emitted command not found on stderr"
else
  pass "empty-PATH Read ~/.ssh/id_rsa emits no command not found noise"
fi

assert_fail_closed_no_jq "empty-PATH benign Bash ls -la" "$EMPTY_BIN" \
  '{"tool_name":"Bash","tool_input":{"command":"ls -la"}}'
if grep -qi 'command not found' "$ERR_FILE" 2>/dev/null; then
  fail "empty-PATH benign Bash ls -la emitted command not found on stderr"
else
  pass "empty-PATH benign Bash ls -la emits no command not found noise"
fi

echo "=== 2b. Non-executable and broken jq on PATH (fail-closed) ==="
assert_fail_closed_no_jq "noexec-jq (chmod 644) Read ~/.ssh/id_rsa" "$NOEXEC_JQ_BIN" \
  '{"tool_name":"Read","tool_input":{"file_path":"~/.ssh/id_rsa"}}'
if grep -qiE 'permission denied|command not found' "$ERR_FILE" 2>/dev/null; then
  fail "noexec-jq (chmod 644) Read ~/.ssh/id_rsa emitted permission/command noise on stderr"
else
  pass "noexec-jq (chmod 644) Read ~/.ssh/id_rsa emits no permission/command noise"
fi

assert_fail_closed_no_jq "broken-jq (exit 3) Read ~/.ssh/id_rsa" "$BROKEN_JQ_BIN" \
  '{"tool_name":"Read","tool_input":{"file_path":"~/.ssh/id_rsa"}}'
if grep -qiE 'permission denied|command not found' "$ERR_FILE" 2>/dev/null; then
  fail "broken-jq (exit 3) Read ~/.ssh/id_rsa emitted permission/command noise on stderr"
else
  pass "broken-jq (exit 3) Read ~/.ssh/id_rsa emits no permission/command noise"
fi

echo "=== 3. Normal PATH with jq present (regression check) ==="
for pair in \
  'Read ~/.ssh/id_rsa|{"tool_name":"Read","tool_input":{"file_path":"~/.ssh/id_rsa"}}' \
  'Read /proj/.env|{"tool_name":"Read","tool_input":{"file_path":"/proj/.env"}}' \
  'Edit /proj/secrets.pem|{"tool_name":"Edit","tool_input":{"file_path":"/proj/secrets.pem"}}' \
  'Bash cat ~/.ssh/id_rsa|{"tool_name":"Bash","tool_input":{"command":"cat ~/.ssh/id_rsa"}}'; do
  label="${pair%%|*}"
  payload="${pair#*|}"
  rc=0
  run_case "$HOST_PATH" "$payload" || rc=$?
  if [ "$rc" -eq 2 ] && "$JQ_BIN" -e '.decision == "block" and (.reason | startswith("secrets-guard:"))' "$OUT_FILE" >/dev/null 2>&1; then
    pass "jq-present blocks $label (exit 2 + valid block JSON)"
  else
    fail "jq-present blocks $label (expected exit 2 + block JSON, got rc=$rc out=$(cat "$OUT_FILE" 2>/dev/null))"
  fi
done

for pair in \
  'Read /proj/.env.example|{"tool_name":"Read","tool_input":{"file_path":"/proj/.env.example"}}' \
  'Read /proj/src/main.go|{"tool_name":"Read","tool_input":{"file_path":"/proj/src/main.go"}}' \
  'Bash ls -la|{"tool_name":"Bash","tool_input":{"command":"ls -la"}}' \
  'malformed JSON|not json{'; do
  label="${pair%%|*}"
  payload="${pair#*|}"
  rc=0
  run_case "$HOST_PATH" "$payload" || rc=$?
  if [ "$rc" -eq 0 ]; then
    pass "jq-present allows $label (exit 0)"
  else
    fail "jq-present allows $label (expected exit 0, got rc=$rc)"
  fi
done

printf '\nsecrets-guard-no-jq: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
