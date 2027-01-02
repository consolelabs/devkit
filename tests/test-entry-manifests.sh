#!/usr/bin/env bash
# Structural tests for hooks/agy-hooks.json and hooks/devin-hooks.json against hooks/hooks.json.
# shellcheck disable=SC2016

set -uo pipefail

KIT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CLAUDE_HOOKS="$KIT_DIR/hooks/hooks.json"
AGY_HOOKS="$KIT_DIR/hooks/agy-hooks.json"
DEVIN_HOOKS="$KIT_DIR/hooks/devin-hooks.json"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/entry-manifests.XXXXXX")" || exit 1
trap 'rm -rf "$TMP_DIR"' EXIT

PASS=0
FAIL=0

pass() { PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; }

assert_ok() {
  local name="$1"; shift
  if "$@" >/dev/null 2>&1; then pass "$name"; else fail "$name"; fi
}

assert_fail() {
  local name="$1"; shift
  if "$@" >/dev/null 2>&1; then fail "$name"; else pass "$name"; fi
}

JQ_LIB='
# Every guard a command runs, without the wrappers (anchor-root.sh, agy-gate/run.sh).
def guards: [scan("hooks/([a-z-]+)\\.sh")[0] | select(. != "anchor-root")];
def entries($h):
  [($h.PreToolUse // [])[] as $g | $g.hooks[] | {event:"PreToolUse", matcher:($g.matcher // "")} + .] +
  [($h.Stop // [])[] as $g | ($g.hooks // [$g])[] | {event:"Stop", matcher:""} + .];
def claude_entries: entries(.hooks);
def rt_entries($rt): entries(if $rt == "agy" then .devkit else .hooks end);
def map_tool($rt):
  if $rt == "agy" then
    if . == "Bash" then ["run_command"]
    elif . == "Read" then ["read_file","view_file"]
    elif . == "Write" then ["write_file"]
    elif . == "Edit" or . == "MultiEdit" then
      ["edit_file","replace_file_content","multi_replace_file_content"]
    elif . == "*" then ["*"]
    else ["UNKNOWN:" + .] end
  else
    if . == "Bash" then ["exec"]
    elif . == "Read" then ["read"]
    elif . == "Write" then ["write"]
    elif . == "Edit" or . == "MultiEdit" then ["edit","apply_patch"]
    elif . == "*" then [""]
    else ["UNKNOWN:" + .] end
  end;
'

# One [event, tool, guard] row for each tool a guard judges: both manifests must give the same rows.
check_rows() {
  local claude_file="$1" manifest="$2" rt="$3"
  jq -e -n --slurpfile c "$claude_file" --slurpfile m "$manifest" --arg rt "$rt" "$JQ_LIB"'
    ([$c[0] | claude_entries[] | .event as $ev
      | (if $ev == "Stop" then [""] else [.matcher | split("|")[] | map_tool($rt)[]] end)[] as $t
      | (.command | guards | last) as $g | [$ev, $t, $g]] | unique) as $want |
    ([$m[0] | rt_entries($rt)[] | .event as $ev
      | (if .matcher == "" then [""] else .matcher | split("|") end)[] as $t
      | (.command | guards)[] as $g | [$ev, $t, $g]]) as $got |
    ($want | length) > 0 and $want == ($got | unique) and ($got | length) == ($got | unique | length)
  '
}

check_commands() {
  local manifest="$1" rt="$2"
  jq -e --arg rt "$rt" "$JQ_LIB"'
    ("codex-hook" + "-adapter|" + "agy-hooks" + "\\.sh|" + "devin-hooks" + "\\.sh") as $ban |
    (rt_entries($rt)) as $es |
    ($es | length) > 0 and
    ([$es[] | .event as $ev |
      .type == "command" and .timeout == 30 and
      (.command | test(if $rt + $ev == "agyPreToolUse"
        then "^bash -c \u0027\\. \"\\$0\"; echo \"[^\u0027]*deny[^\u0027]*\"\u0027 \"\\$DEVKIT_ROOT/hooks/agy-gate/run\\.sh\" --runtime agy --event PreToolUse( \"\\$DEVKIT_ROOT/hooks/[a-z-]+\\.sh\")+$"
        else "^bash \"\\$DEVKIT_ROOT/hooks/anchor-root\\.sh\" --runtime " + $rt +
          " --event " + $ev + " \"\\$DEVKIT_ROOT/hooks/[a-z-]+\\.sh\"$" end)) and
      (.command | test($ban) | not)
    ] | all)
  ' "$manifest"
}

assert_ok "agy-hooks.json exists and is valid JSON" jq -e . "$AGY_HOOKS"
assert_ok "devin-hooks.json exists and is valid JSON" jq -e . "$DEVIN_HOOKS"

assert_ok "agy-hooks.json matches agy schema (devkit, grouped PreToolUse, flat Stop)" jq -e '
  (keys == ["devkit"]) and (.devkit | keys == ["PreToolUse", "Stop"]) and
  ([.devkit.PreToolUse[] | (keys | sort) == ["hooks", "matcher"] and
    (.matcher | type == "string") and (.hooks | type == "array")] | all) and
  ([.devkit.Stop[] | (keys | sort) == ["command", "timeout", "type"]] | all)
' "$AGY_HOOKS"

assert_ok "devin-hooks.json matches Devin schema (hooks, grouped PreToolUse and Stop)" jq -e '
  (keys == ["hooks"]) and (.hooks | keys == ["PreToolUse", "Stop"]) and
  ([.hooks.PreToolUse[], .hooks.Stop[] | (keys | sort) == ["hooks", "matcher"] and
    (.matcher | type == "string") and (.hooks | type == "array")] | all)
' "$DEVIN_HOOKS"

for pair in "agy:$AGY_HOOKS" "devin:$DEVIN_HOOKS"; do
  rt="${pair%%:*}"; mf="${pair#*:}"
  assert_ok "$rt: (event, tool, guard) rows equal hooks.json" check_rows "$CLAUDE_HOOKS" "$mf" "$rt"
  assert_ok "$rt: commands match contract, timeout 30, no legacy names" check_commands "$mf" "$rt"
done

assert_ok "agy: each tool starts exactly one PreToolUse hook" jq -e '
  [.devkit.PreToolUse[] | (.hooks | length) as $n | .matcher | split("|")[] | [., $n]]
  | all(.[1] == 1) and (map(.[0]) | length == (unique | length))' "$AGY_HOOKS"

MUTATED="$TMP_DIR/hooks-missing-board-row-gate.json"
jq '.hooks.PreToolUse |= map(.hooks |= map(select(.command | contains("board-row-gate") | not)))' \
  "$CLAUDE_HOOKS" > "$MUTATED"
assert_fail "negative control (agy): removing board-row-gate fails set check" \
  check_rows "$MUTATED" "$AGY_HOOKS" agy
assert_fail "negative control (devin): removing board-row-gate fails set check" \
  check_rows "$MUTATED" "$DEVIN_HOOKS" devin

jq '.devkit.PreToolUse |= map(if .matcher == "write_file" then .matcher = "other" else . end)' "$AGY_HOOKS" > "$TMP_DIR/agy-write.json"
assert_fail "negative control (agy): a guard that loses one tool fails the row check" \
  check_rows "$CLAUDE_HOOKS" "$TMP_DIR/agy-write.json" agy

echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
