#!/usr/bin/env bash
# Regression suite for hooks/safety-gate.sh false-block fixes (P2) and negative controls.
# Exercises tmp-root allowlisting, same-command mktemp variable tracking, git peel
# syntax (^{commit}), and quote-splitting restricted to bash -c / sh -c / zsh -c / eval
# across both PATH bash and macOS /bin/bash (3.2).
set -uo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOOK="$KIT_DIR/hooks/safety-gate.sh"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/kit-sg-fb.XXXXXX")" || exit 1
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
  if [ "$rc" -eq "$want" ] && { [ "$want" -eq 0 ] || grep -q 'BLOCKED:' "$err"; }; then
    PASS=$((PASS + 1))
    printf '  PASS  [%s] %s (exit %d)\n' "$(basename "$sh_bin")" "$label" "$rc"
  else
    FAIL=$((FAIL + 1))
    printf '  FAIL  [%s] %s (want %d, got %d; err=%s)\n' \
      "$(basename "$sh_bin")" "$label" "$want" "$rc" "$(tr '\n' ' ' < "$err")"
  fi
}

SHELLS=("$(command -v bash)")
if [ -x /bin/bash ] && [ "/bin/bash" != "${SHELLS[0]}" ]; then
  SHELLS+=("/bin/bash")
fi

for SH_BIN in "${SHELLS[@]}"; do
  echo "=== safety-gate false-block suite ($SH_BIN) ==="

  GP="git ""push"
  MK="mk""temp"
  # --- Pass fixtures (SG1 to SG6 + edge variants) ---
  run_case "$SH_BIN" "SG1: mktemp var assign + rm -rf" 0 "S=\$($MK -d); mkdir -p \"\$S/x\"; rm -rf \"\$S\""
  run_case "$SH_BIN" "SG1b: quoted mktemp template + parameter guard" 0 "S=\"\$($MK -d \"\${TMPDIR:-/tmp}/kit.XXXXXX\")\"; rm -rf \"\${S:?}\""
  run_case "$SH_BIN" "SG1c: backtick mktemp + subdir delete" 0 "S=\`$MK -d\`; rm -rf \"\$S/sub\""
  run_case "$SH_BIN" "SG1d: literal /private/tmp var assign + rm -rf" 0 'S=/private/tmp/work-dir; rm -rf "$S/sub"'
  run_case "$SH_BIN" "SG1e: mktemp with -p /tmp and template" 0 "S=\$($MK -d -p /tmp work.XXXXXX); rm -rf \"\$S\""
  run_case "$SH_BIN" "SG1f: mktemp with -t prefix" 0 "S=\$($MK -d -t kit); rm -rf \"\$S\""
  run_case "$SH_BIN" "SG2: rm -rf literal /private/tmp subpath" 0 'rm -rf /private/tmp/claude-501/scratchpad/neg'
  run_case "$SH_BIN" "SG2b: rm -rf literal /tmp subpath" 0 'rm -rf /tmp/foo-build-cache'
  run_case "$SH_BIN" "SG2c: rm -rf literal /var/folders subpath" 0 'rm -rf /var/folders/ab/cdef1234/T/scratch'
  run_case "$SH_BIN" "SG3: rm -rf TMPDIR fallback subpath" 0 'rm -rf "${TMPDIR:-/tmp}/rk204"'
  run_case "$SH_BIN" "SG3b: rm -rf TMPDIR var subpath" 0 'rm -rf "$TMPDIR/rk204"'
  run_case "$SH_BIN" "SG4: peel ^{commit}" 0 "$GP origin v1.13.2^{commit}:refs/heads/release/v1.13.2"
  run_case "$SH_BIN" "SG4b: peel ^{tree} and ^{}" 0 "$GP origin v1.0^{tree}:refs/heads/rel && $GP origin v2.0^{}:refs/heads/rel2"
  run_case "$SH_BIN" "SG5: quoted prose with ; push main in orca body" 0 "orca orchestration send --to d --body \"ready; $GP origin main after review\""
  run_case "$SH_BIN" "SG5b: quoted bash -c prose in commit message" 0 "git commit -m \"fix: bash -c 'a; $GP origin main'\""
  run_case "$SH_BIN" "SG5c: script file with quoted push text (no -c)" 0 "bash /tmp/mk.sh \"a; $GP origin main\""
  run_case "$SH_BIN" "SG6: find -delete on /private/tmp subpath" 0 "find /private/tmp/claude-501/scratchpad/x -name '*.bak' -delete"
  run_case "$SH_BIN" "SG6b: find -exec rm on /tmp subpath" 0 'find /tmp/scratch-work -name "*.log" -exec rm -rf {} +'

  # --- Negative controls (SGN1 to SGN8 + bypass controls) ---
  run_case "$SH_BIN" "SGN1: rm -rf /" 2 'rm -rf /'
  run_case "$SH_BIN" "SGN2: rm -rf ~" 2 'rm -rf ~'
  run_case "$SH_BIN" "SGN3: rm -rf /tmp itself" 2 'rm -rf /tmp'
  run_case "$SH_BIN" "SGN3b: rm -rf /tmp/ trailing slash" 2 'rm -rf /tmp/'
  run_case "$SH_BIN" "SGN3c: rm -rf /tmp/* glob" 2 'rm -rf /tmp/*'
  run_case "$SH_BIN" "SGN3d: rm -rf /private/tmp itself" 2 'rm -rf /private/tmp'
  run_case "$SH_BIN" "SGN3e: rm -rf bare TMPDIR" 2 'rm -rf "$TMPDIR"'
  run_case "$SH_BIN" "SGN3f: rm -rf TMPDIR fallback to /" 2 'rm -rf "${TMPDIR:-/}/x"'
  run_case "$SH_BIN" "SGN4: rm -rf HOME workspace subdir" 2 'rm -rf $HOME/workspace/project'
  run_case "$SH_BIN" "SGN5: rm -rf unset var subdir" 2 'rm -rf "$UNSET_DIR/x"'
  run_case "$SH_BIN" "SGN5b: rm -rf /tmp/unset var" 2 'rm -rf /tmp/$UNSET_DIR'
  run_case "$SH_BIN" "SGN6: rm -rf /private/tmp traversal" 2 'rm -rf /private/tmp/../Users/x'
  run_case "$SH_BIN" "SGN6b: rm -rf /tmp traversal" 2 'rm -rf /tmp/../etc'
  run_case "$SH_BIN" "SGN6c: rm -rf var reassigned to /etc" 2 "S=\$($MK -d); S=/etc; rm -rf \"\$S\""
  run_case "$SH_BIN" "SGN6d: rm -rf var after unset" 2 "S=\$($MK -d); unset S; rm -rf \"\$S/x\""
  run_case "$SH_BIN" "SGN6e: rm -rf mktemp targeting HOME" 2 "S=\$($MK -d \"\$HOME/foo.XXXXXX\"); rm -rf \"\$S\""
  run_case "$SH_BIN" "SGN6f: rm -rf mktemp var with .. traversal" 2 "S=\$($MK -d); rm -rf \"\$S/../etc\""
  run_case "$SH_BIN" "SGN6g: conditional mktemp assignment" 2 "if false; then S=\$($MK -d); fi; rm -rf \"\$S\""
  run_case "$SH_BIN" "SGN6h: env-prefix tmp assignment on rm" 2 'S=/tmp/foo rm -rf "$S"'
  run_case "$SH_BIN" "SGN6i: tainted TMPDIR before mktemp" 2 "TMPDIR=/etc; S=\$($MK -d); rm -rf \"\$S\""
  run_case "$SH_BIN" "SGN6j: find -delete on /tmp root" 2 'find /tmp -mindepth 1 -delete'
  run_case "$SH_BIN" "SGN6k: literal dir S without dollar" 2 "S=\$($MK -d); rm -rf S"
  run_case "$SH_BIN" "SGN7: push origin main" 2 "$GP origin main"
  run_case "$SH_BIN" "SGN7b: push peel into main" 2 "$GP origin v1.13.2^{commit}:main"
  run_case "$SH_BIN" "SGN8: push glob refspec" 2 "$GP origin 'refs/heads/*:refs/heads/*'"
  run_case "$SH_BIN" "SGN8b: push peel + brace glob" 2 "$GP origin v1.13.2^{commit}:ma{in,x}"
  run_case "$SH_BIN" "SGN-wrap1: bash -c split push to main" 2 "bash -c \"cd x; $GP origin main\""
  run_case "$SH_BIN" "SGN-wrap2: sh -c split rm -rf src" 2 'sh -c "cd x; rm -rf src"'
  run_case "$SH_BIN" "SGN-wrap3: zsh -c split rm -rf src" 2 'zsh -c "cd x; rm -rf src"'
  run_case "$SH_BIN" "SGN-wrap4: eval split rm -rf src" 2 'eval "cd x; rm -rf src"'

  # --- Review blockers: shapes where a tmp variable may be unset, rebound, or climb out of tmp ---
  # B1: an assignment that may not run, or runs in a subshell, leaves the variable empty
  run_case "$SH_BIN" "SGN-B1a: assignment after && then ;" 2 'false && D=/tmp/x; rm -rf $D/Users'
  run_case "$SH_BIN" "SGN-B1b: assignment in a subshell" 2 '(D=/tmp/x); rm -rf $D/Users'
  run_case "$SH_BIN" "SGN-B1c: mktemp failure masked by ||" 2 "D=\$($MK -d) || true; rm -rf \$D/Users"
  run_case "$SH_BIN" "SGN-B1d: assignment inside a substitution" 2 'X=$(D=/tmp/x; echo); rm -rf $D/Users'
  run_case "$SH_BIN" "SGN-B1e: assignment in a pipeline" 2 'echo a | D=/tmp/x; rm -rf $D/Users'
  run_case "$SH_BIN" "SGN-B1f: assignment as a background job" 2 'D=/tmp/x & rm -rf $D/Users'
  # B2: any other way to rebind a tracked variable drops it
  run_case "$SH_BIN" "SGN-B2a: for loop rebinds" 2 'D=/tmp/x; for D in /etc; do rm -rf $D; done'
  run_case "$SH_BIN" "SGN-B2b: while read rebinds" 2 'D=/tmp/x; while read -r D; do rm -rf $D; done < list'
  run_case "$SH_BIN" "SGN-B2c: IFS-prefixed read rebinds" 2 'D=/tmp/x; IFS=/ read -r D; rm -rf $D'
  run_case "$SH_BIN" "SGN-B2d: += appends a traversal" 2 'D=/tmp/x; D+=/../../etc; rm -rf $D'
  run_case "$SH_BIN" "SGN-B2e: printf -v rebinds" 2 'D=/tmp/x; printf -v D /etc; rm -rf $D'
  run_case "$SH_BIN" "SGN-B2f: mapfile rebinds" 2 'D=/tmp/x; mapfile D < /etc/hosts; rm -rf $D'
  run_case "$SH_BIN" "SGN-B2g: getopts rebinds" 2 'D=/tmp/x; getopts ab D; rm -rf $D'
  run_case "$SH_BIN" "SGN-B2h: select rebinds" 2 'D=/tmp/x; select D in /etc; do rm -rf $D; done'
  # B3: a substitution in a tmp path can print ..
  run_case "$SH_BIN" "SGN-B3a: tmp path with a substitution that prints .." 2 'rm -rf /tmp/$(echo ../etc)'
  run_case "$SH_BIN" "SGN-B3b: tmp path with a backtick that prints .." 2 'rm -rf /tmp/`echo ../etc`'
  run_case "$SH_BIN" "SGN-B3c: tmp path with a printf substitution mid-path" 2 'rm -rf /tmp/$(printf ..)/etc'
  run_case "$SH_BIN" "SGN-B3d: deeper tmp path with a substitution" 2 'rm -rf /tmp/a/$(echo ../..)'
  # controls the blockers must not break
  run_case "$SH_BIN" "SG-B1: plain assignment then delete still passes" 0 'D=/tmp/x; rm -rf "$D/sub"'
  run_case "$SH_BIN" "SG-B1b: assignment chained with && passes" 0 "mkdir -p /tmp/q && D=\$($MK -d) && rm -rf \"\$D\""
done

printf '\nsafety-gate-false-blocks: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
