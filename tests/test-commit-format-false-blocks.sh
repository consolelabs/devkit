#!/usr/bin/env bash
# Regression suite for hooks/commit-format.sh false-block fixes (P3), plain-English
# block message rewrite, and negative controls across PATH bash and macOS /bin/bash (3.2).
set -uo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOOK="$KIT_DIR/hooks/commit-format.sh"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/kit-cf-fb.XXXXXX")" || exit 1
trap 'rm -rf "${TMP:?}"' EXIT

export HOME="$TMP/home"
export TMPDIR="$TMP/tmp"
export KIT_LEDGER_DIR="$TMP/ledger"
export DWARVES_KIT_LOG_DIR="$TMP/logs"
export KIT_CONFIG_OPERATOR="$KIT_DIR/tests/fixtures/gates-on"
mkdir -p "$HOME" "$TMPDIR" "$KIT_LEDGER_DIR" "$DWARVES_KIT_LOG_DIR"

PASS=0
FAIL=0

run_case() {
  local sh_bin="$1" label="$2" want="$3" cmd="$4" rc=0 out err
  out="$TMP/out"
  err="$TMP/err"
  jq -cn --arg c "$cmd" '{tool_input:{command:$c}}' \
    | "$sh_bin" "$HOOK" >"$out" 2>"$err" || rc=$?
  if [ "$rc" -ne "$want" ]; then
    FAIL=$((FAIL + 1))
    printf '  FAIL  [%s] %s (want %d, got %d; out=%s)\n' \
      "$(basename "$sh_bin")" "$label" "$want" "$rc" "$(tr '\n' ' ' < "$out")"
    return
  fi
  if [ "$want" -eq 2 ]; then
    local reason
    reason="$(jq -r '.reason // empty' "$out" 2>/dev/null || true)"
    if jq -e '.decision == "block"' "$out" >/dev/null 2>&1 \
       && [[ "$reason" == "Commit blocked: "* ]] \
       && [[ "$reason" == *"(Conventional Commits, SPEC-/TASK- markers)." ]] \
       && [[ "$reason" != commit-format:* ]]; then
      PASS=$((PASS + 1))
      printf '  PASS  [%s] %s (exit %d)\n' "$(basename "$sh_bin")" "$label" "$rc"
    else
      FAIL=$((FAIL + 1))
      printf '  FAIL  [%s] %s (bad block JSON/message: %s)\n' \
        "$(basename "$sh_bin")" "$label" "$(cat "$out")"
    fi
  else
    PASS=$((PASS + 1))
    printf '  PASS  [%s] %s (exit %d)\n' "$(basename "$sh_bin")" "$label" "$rc"
  fi
}

SHELLS=("$(command -v bash)")
if [ -x /bin/bash ] && [ "/bin/bash" != "${SHELLS[0]}" ]; then
  SHELLS+=("/bin/bash")
fi

for SH_BIN in "${SHELLS[@]}"; do
  echo "=== commit-format false-block suite ($SH_BIN) ==="

  # --- Pass fixtures (CF1 to CF3, CFN3 + edge variants) ---
  run_case "$SH_BIN" "CF1: git commit-tree -m ignored" 0 'c=$(git commit-tree "$t" -p "$base" -m "sim squash 3"); echo $c'
  run_case "$SH_BIN" "CF2: heredoc script holding git commit -m" 0 $'cat > /tmp/mk.sh <<\'EOF\'\ngit init -q r && cd r && git commit -q --allow-empty -m \'base\'\nEOF\nbash /tmp/mk.sh'
  run_case "$SH_BIN" "CF3: python3 heredoc holding git commit text" 0 $'python3 - <<\'EOF\'\nimport subprocess\nsubprocess.run([\'git\',\'commit\',\'-qm\',\'chore: a\'])\nprint("git commit -m \'x\'")\nEOF'
  run_case "$SH_BIN" "CFN3: valid conventional commit" 0 'git commit -q -m "feat(gate): short and valid"'
  run_case "$SH_BIN" "CF4: grep -m 1 before valid git commit" 0 'grep -m 1 "git commit" file.txt && git commit -m "feat(hooks): ok"'
  run_case "$SH_BIN" "CF5: echo quoting git commit -m bad" 0 'echo "git commit -m '\''wip stuff'\''"'
  run_case "$SH_BIN" "CF6: multi-line -m with valid first line" 0 $'git commit -m "fix(hooks): short subject\n\nLong body line well past seventy two characters that stays valid."'
  run_case "$SH_BIN" "CF7: second -m body ignored" 0 'git commit -m "fix(hooks): short" -m "second arg much longer than seventy two characters in total here"'
  run_case "$SH_BIN" "CF8: amend --no-edit without -m" 0 'git commit --amend --no-edit'
  run_case "$SH_BIN" "CF9: commit -F - heredoc" 0 $'git commit -F - <<\'EOF\'\nfeat(hooks): valid\nEOF'
  run_case "$SH_BIN" "CF10: commit -m command substitution heredoc" 0 $'git commit -m "$(cat <<\'EOF\'\nfeat(hooks): valid\n\nBody mentions git commit -m bad.\nEOF\n)"'

  # --- Negative controls (CFN1, CFN2 + compound/flag variants) ---
  run_case "$SH_BIN" "CFN1: non-conventional subject blocks" 2 'git commit -q -m "wip stuff"'
  run_case "$SH_BIN" "CFN2: 88-char subject blocks" 2 'git commit -q -m "feat(gate): this subject is deliberately far longer than seventy two characters in total"'
  run_case "$SH_BIN" "CFN4: compound git add && git commit -qm bad" 2 'git add -A && git commit -qm "wip stuff"'
  run_case "$SH_BIN" "CFN5: git -C -c commit -m bad" 2 'git -C /tmp/repo -c user.name=t commit -m "wip stuff"'
  run_case "$SH_BIN" "CFN6: heredoc followed by real bad commit" 2 $'cat > /tmp/ok.txt <<\'EOF\'\nfeat(hooks): fine inside heredoc\nEOF\ngit commit -m "bad after heredoc"'
  run_case "$SH_BIN" "CFN7: --message=bad subject" 2 'git commit --message="bad subject"'
  run_case "$SH_BIN" "CFN8: spec marker in subject" 2 'git commit -m "feat(hooks): add guard for SPEC-014"'
  run_case "$SH_BIN" "CFN9: second commit segment in compound fails" 2 'git commit -m "feat(hooks): ok" && git commit -m "bad second"'

  # --- Review blocker B5: the standard heredoc -m subject is linted again ---
  run_case "$SH_BIN" "CFN-B5a: heredoc -m with a non-conventional subject" 2 $'git commit -m "$(cat <<\'EOF\'\nbad subject here\n\nBody line.\nEOF\n)"'
  run_case "$SH_BIN" "CFN-B5b: heredoc -m with an over-long subject" 2 $'git commit -m "$(cat <<\'EOF\'\nfeat(gate): this subject is deliberately far longer than seventy two characters in total\nEOF\n)"'
  run_case "$SH_BIN" "CFN-B5c: heredoc -m with a spec marker" 2 $'git commit -m "$(cat <<\'EOF\'\nfeat(hooks): add guard for SPEC-014\nEOF\n)"'
  run_case "$SH_BIN" "CFN-B5d: unquoted delimiter, -a flag" 2 $'git commit -a -m "$(cat <<EOF\nwip stuff\nEOF\n)"'
  run_case "$SH_BIN" "CFN-B5e: blank lines first, subject is the first text line" 2 $'git commit -m "$(cat <<\'EOF\'\n\nbad subject\nEOF\n)"'
  run_case "$SH_BIN" "CFN-B5f: heredoc commit after a good commit in a compound" 2 $'git commit -m "feat(hooks): ok" && git commit -m "$(cat <<\'EOF\'\nbad second\nEOF\n)"'
  run_case "$SH_BIN" "CF-B5: valid heredoc subject with quotes in the body passes" 0 $'git commit -a -m "$(cat <<\'EOF\'\nfix(hooks): lint the heredoc subject\n\nThe body says "quoted" and \'single\' text.\nEOF\n)"'
done

printf '\ncommit-format-false-blocks: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
