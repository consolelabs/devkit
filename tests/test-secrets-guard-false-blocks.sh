#!/usr/bin/env bash
# Regression suite for hooks/secrets-guard.sh false-block fixes (P4) and negative controls.
# Covers same-segment reader+secret rules, filename-only .key/.pem matching, ignoring
# << heredocs, and keeping private key reads and < .env input redirects blocked across
# both PATH bash and macOS /bin/bash (3.2).
set -uo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOOK="$KIT_DIR/hooks/secrets-guard.sh"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/kit-sc-fb.XXXXXX")" || exit 1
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
  local sh_bin="$1" mode="$2" label="$3" want="$4" cmd="$5" rc=0 out err
  out="$TMP/out"
  err="$TMP/err"
  local -a args=()
  [ "$mode" = "check-paths" ] && args=(--check-paths)
  jq -cn --arg c "$cmd" '{tool_name:"Bash",tool_input:{command:$c}}' \
    | "$sh_bin" "$HOOK" "${args[@]}" >"$out" 2>"$err" || rc=$?
  if [ "$rc" -ne "$want" ]; then
    FAIL=$((FAIL + 1))
    printf '  FAIL  [%s/%s] %s (want %d, got %d; out=%s)\n' \
      "$(basename "$sh_bin")" "$mode" "$label" "$want" "$rc" "$(tr '\n' ' ' < "$out")"
    return
  fi
  if [ "$want" -eq 2 ]; then
    if jq -e '.decision == "block" and (.reason | startswith("secrets-guard:"))' "$out" >/dev/null 2>&1; then
      PASS=$((PASS + 1))
      printf '  PASS  [%s/%s] %s (exit %d)\n' "$(basename "$sh_bin")" "$mode" "$label" "$rc"
    else
      FAIL=$((FAIL + 1))
      printf '  FAIL  [%s/%s] %s (missing secrets-guard block JSON: %s)\n' \
        "$(basename "$sh_bin")" "$mode" "$label" "$(cat "$out")"
    fi
  else
    PASS=$((PASS + 1))
    printf '  PASS  [%s/%s] %s (exit %d)\n' "$(basename "$sh_bin")" "$mode" "$label" "$rc"
  fi
}

SHELLS=("$(command -v bash)")
if [ -x /bin/bash ] && [ "/bin/bash" != "${SHELLS[0]}" ]; then
  SHELLS+=("/bin/bash")
fi

for SH_BIN in "${SHELLS[@]}"; do
  echo "=== secrets-guard false-block suite ($SH_BIN) ==="

  # --- Pass fixtures (SC1 to SC4 + edge variants) ---
  run_case "$SH_BIN" direct "SC1: jq .key selector with head pipe" 0 'jq -c '\''.plugins|to_entries[]|select(.key|test("kit"))|.key'\'' ~/.claude/plugins/installed_plugins.json | head -3'
  run_case "$SH_BIN" direct "SC2: cat > /tmp/notes.md <<'EOF' mentions app.pem" 0 $'cat > /tmp/notes.md <<\'EOF\'\nrotate app.pem next week\nEOF'
  run_case "$SH_BIN" check-paths "SC2: cat > /tmp/notes.md <<'EOF' via --check-paths" 0 $'cat > /tmp/notes.md <<\'EOF\'\nrotate app.pem next week\nEOF'
  run_case "$SH_BIN" direct "SC3: head in seg 1, jq .key in seg 2" 0 'head -30 settings.json; jq -r '\''.hooks|to_entries[]|.key'\'' settings.json'
  run_case "$SH_BIN" direct "SC4: grep|head in seg 1, ls .npmrc in seg 2" 0 'grep -n "verify\|auto" pnpm-workspace.yaml 2>/dev/null | head; ls -d node_modules/.npmrc 2>/dev/null'
  run_case "$SH_BIN" check-paths "SC4: via --check-paths" 0 'grep -n "verify\|auto" pnpm-workspace.yaml 2>/dev/null | head; ls -d node_modules/.npmrc 2>/dev/null'
  run_case "$SH_BIN" direct "SC5: ls ~/.ssh in seg 1, cat README.md in seg 2" 0 'ls -la ~/.ssh; cat README.md'
  run_case "$SH_BIN" direct "SC6: cat README.md && ls ~/.aws/" 0 'cat README.md && ls -la ~/.aws/'
  run_case "$SH_BIN" direct "SC7: input redirect from allowlisted .env.example" 0 'cat < .env.example'
  run_case "$SH_BIN" direct "SC8: python heredoc printing app.pem" 0 $'python3 - <<\'EOF\'\nprint("app.pem")\nEOF'
  run_case "$SH_BIN" direct "SC9: here-string containing .env text" 0 'cat <<< ".env"'

  # --- Negative controls (SCN1 to SCN4 + input redirects & .key filename) ---
  run_case "$SH_BIN" direct "SCN1: cat ~/.ssh/id_ed25519" 2 'cat ~/.ssh/id_ed25519'
  run_case "$SH_BIN" direct "SCN2: head -c 64 ~/.aws/credentials" 2 'head -c 64 ~/.aws/credentials'
  run_case "$SH_BIN" direct "SCN3: cat ./certs/app.pem" 2 'cat ./certs/app.pem'
  run_case "$SH_BIN" direct "SCN4: base64 < ~/.ssh/id_rsa" 2 'base64 < ~/.ssh/id_rsa'
  run_case "$SH_BIN" direct "SCN5: wc -l < .env" 2 'wc -l < .env'
  run_case "$SH_BIN" direct "SCN6: cat < .env" 2 'cat < .env'
  run_case "$SH_BIN" direct "SCN7: base64 < /proj/.env.local" 2 'base64 < /proj/.env.local'
  run_case "$SH_BIN" direct "SCN8: tr <.env (no space)" 2 'tr a-z A-Z <.env'
  run_case "$SH_BIN" direct "SCN9: cat 0<.env" 2 'cat 0<.env'
  run_case "$SH_BIN" direct "SCN10: while read < .env" 2 'while read -r l; do :; done < .env'
  run_case "$SH_BIN" direct "SCN11: cat server.key filename token" 2 'cat server.key'

  # --- Review blocker B4: a secret path held in a variable and read in another segment ---
  run_case "$SH_BIN" direct "SCN-B4a: key path in a variable, read after ;" 2 'K=~/.ssh/id_ed25519; cat "$K"'
  run_case "$SH_BIN" direct "SCN-B4b: key path in a variable, read after &&" 2 'K=~/.ssh/id_ed25519 && cat $K'
  run_case "$SH_BIN" direct "SCN-B4c: key path in a variable, read by redirect" 2 'K=~/.ssh/id_rsa; while read -r l; do :; done < "$K"'
  run_case "$SH_BIN" direct "SCN-B4d: exported aws path, braced read" 2 'export K=$HOME/.aws/credentials; head -3 "${K}"'
  run_case "$SH_BIN" direct "SCN-B4e: read comes before the assignment" 2 'cat "$K"; K=~/.ssh/id_ed25519'
  run_case "$SH_BIN" direct "SC-B4: harmless variable then read still passes" 0 'K=README.md; cat "$K"'
  run_case "$SH_BIN" direct "SCN-B4f: secret dir listed, then a reader expands a variable (master behavior)" 2 'ls -la ~/.ssh; cat "$HOME/README.md"'
  # Round 2: every way to bind a secret path to a variable blocks, with no shape list to keep current
  run_case "$SH_BIN" direct "SCN-R1: for list binds the key path" 2 'for K in ~/.ssh/id_ed25519; do cat "$K"; done'
  run_case "$SH_BIN" direct "SCN-R2: set -- binds the key path" 2 'set -- ~/.ssh/id_ed25519; cat "$1"'
  run_case "$SH_BIN" direct "SCN-R3: printf -v binds the key path" 2 'printf -v K ~/.ssh/id_ed25519; cat "$K"'
  run_case "$SH_BIN" direct "SCN-R4: read from a here-string binds the key path" 2 'read -r K <<< ~/.ssh/id_ed25519; cat "$K"'
  run_case "$SH_BIN" direct "SCN-R5: substitution binds the key path" 2 'K=$(echo ~/.ssh/id_ed25519); cat "$K"'
  run_case "$SH_BIN" direct "SCN-R6: array binds the key path" 2 'K=( ~/.ssh/id_ed25519 ); cat "${K[0]}"'
  run_case "$SH_BIN" direct "SCN-R7: quoted path with spaces binds the key path" 2 'K="/a b/.ssh/id_ed25519"; cat "$K"'
  run_case "$SH_BIN" direct "SC-R8: no secret token anywhere, variable read passes" 0 'for f in README.md NOTES.md; do cat "$f"; done'
done

printf '\nsecrets-guard-false-blocks: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
