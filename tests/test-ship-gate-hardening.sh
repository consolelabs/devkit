#!/usr/bin/env bash
# test-ship-gate-hardening.sh -- negative controls for the push-time guards: every ship-gate check reads
# the pushed commit, a force push skips none of them, agent-guard reads the upstream of a bare push, and
# the fast path of ship-gate and safety-gate never skips a push. Nothing is pushed: each case hands command
# text to a hook on stdin. The cases with no push in them live in test-guard-hardening.sh. KIT_UNDER_TEST
# points the suite at another kit tree.
set -uo pipefail
export KIT_SHIP_GATE_STAGE=merge   # these cases pin the merge-stage block; the push stage defers (tests/test-gate-override-all.sh)
KIT="${KIT_UNDER_TEST:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
export KIT_CONFIG_OPERATOR="$KIT/tests/fixtures/gates-on"   # quality gates are opt-in; exercise them ON
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ship-hardening.XXXXXX")" || exit 1
trap 'rm -rf "$WORK"' EXIT
export HOME="$WORK/home" GIT_CONFIG_GLOBAL="$WORK/home/.gitconfig" GIT_CONFIG_NOSYSTEM=1
export DWARVES_KIT_LOG_DIR="$WORK/logs" CLAUDE_PLUGIN_ROOT="$KIT"
unset KIT_LEDGER_DIR KIT_PROJECT_ROOT KIT_ALLOW_DEFAULT_PUSH
mkdir -p "$HOME"
git config --global user.name Test; git config --global user.email dev@acme.dev
PASS=0; FAIL=0
eq() { # eq <label> <got> <want>
  if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); echo "ok - $1"
  else FAIL=$((FAIL + 1)); echo "NOT ok - $1 (got '$2', want '$3': $(head -3 "$WORK/err" | tr '\n' ' '))"; fi
}
hook() { # hook <script> <repo> <command> -> exit code
  jq -n --arg c "$2" --arg m "$3" '{cwd: $c, tool_input: {command: $m}}' \
    | (cd "$2" && "${TEST_BASH:-bash}" "$KIT/$1" >/dev/null 2>"$WORK/err"); echo $?
}
said() { grep -qF -- "$1" "$WORK/err" && echo yes || echo no; }
LEDGER="$KIT/lib/gate/gate-ledger.sh"
mkrepo() { # mkrepo <dir> <slug> [nomarker] -> repo on feat/<slug> with a full-lane spec; adopted unless nomarker
  git init -q -b main "$1"; mkdir -p "$1/docs/specs" "$1/docs/implementation-notes" "$1/docs/verification"
  [ "${3:-}" = nomarker ] || echo marker > "$1/docs/verification/README.md"
  : > "$1/.keep"; git -C "$1" add -A; git -C "$1" commit -qm init; git -C "$1" switch -qc "feat/$2"
  printf '# Spec: x\nStatus: DRAFT\nLane: full\n\n- [ ] TASK-1: x\n' > "$1/docs/specs/SPEC-001-$2.md"
  git -C "$1" add -A; git -C "$1" commit -qm spec
}

echo "== every check reads the pushed commit =="
R="$WORK/notes"; mkrepo "$R" notes
bash "$LEDGER" required full | while read -r g; do bash "$LEDGER" record notes "$g" ran test; done >/dev/null 2>&1
echo 'No deviations; matches the spec verbatim' > "$R/docs/implementation-notes/notes.md"
git -C "$R" add -A; git -C "$R" commit -qm notes
eq "HEAD with notes passes" "$(hook hooks/ship-gate.sh "$R" 'git push origin HEAD')" 0
# The destination keeps the slug, the source is the commit before the notes landed.
eq "HEAD~1 without notes blocks" "$(hook hooks/ship-gate.sh "$R" 'git push origin HEAD~1:refs/heads/feat/notes')" 2
eq "the block names the notes file" "$(said 'an implementation-notes file')" yes

echo "== a force push skips no check =="
F="$WORK/force"; mkrepo "$F" force   # no gate recorded
N="$WORK/plain"; mkrepo "$N" plain nomarker
for flag in --force -f -uf --force-with-lease; do
  eq "adopted repo, missing gates, $flag blocks" "$(hook hooks/ship-gate.sh "$F" "git push $flag origin feat/force")" 2
  eq "unadopted repo, missing gates, $flag blocks" "$(hook hooks/ship-gate.sh "$N" "git push $flag origin feat/plain")" 2
  eq "unadopted repo, $flag names the missing steps" "$(said 'steps are not on record yet')" yes
done

echo "== agent-guard =="
A="$WORK/agent"; git init -q -b main "$A"; git -C "$A" commit -q --allow-empty -m init; git -C "$A" switch -qc feat/x
eq "bare push with no upstream passes" "$(hook scripts/agent-guard.sh "$A" 'git push')" 0
git -C "$A" config branch.feat/x.remote origin; git -C "$A" config branch.feat/x.merge refs/heads/main
eq "bare push from feat/x tracking origin/main blocks" "$(hook scripts/agent-guard.sh "$A" 'git push')" 2
eq "push that names the branch passes" "$(hook scripts/agent-guard.sh "$A" 'git push -u origin feat/x')" 0
git -C "$A" config push.default upstream
eq "push.default upstream: naming only the branch blocks" "$(hook scripts/agent-guard.sh "$A" 'git push -u origin feat/x')" 2
eq "push.default upstream: naming both sides passes" "$(hook scripts/agent-guard.sh "$A" 'git push -u origin feat/x:refs/heads/feat/x')" 0
git -C "$A" config --unset push.default
git -C "$A" config branch.feat/x.merge refs/heads/feat/x
eq "bare push tracking its own branch passes" "$(hook scripts/agent-guard.sh "$A" 'git push')" 0
for bad in 'not json' '' '[]'; do
  printf '%s' "$bad" | bash "$KIT/scripts/agent-guard.sh" >/dev/null 2>"$WORK/err"; eq "payload '$bad' blocks" "$?" 2
done
mkdir -p "$WORK/nojq"; ln -s "$(command -v cat)" "$WORK/nojq/cat"; BASH_BIN="$(command -v bash)"
printf '{}' | PATH="$WORK/nojq" "$BASH_BIN" "$KIT/scripts/agent-guard.sh" >/dev/null 2>"$WORK/err"
eq "no jq on PATH blocks" "$?" 2

echo "== fast path: a disguised guarded command still blocks =="
# One command per line, read through printf %b: \\ is a backslash, \n a newline.
for b in bash /bin/bash; do
  TEST_BASH="$b"
  while IFS= read -r c; do
    eq "$b safety-gate blocks: $c" "$(hook hooks/safety-gate.sh "$A" "$(printf '%b' "$c")")" 2
  done <<'CMDS'
g"it" push origin main
git pu\\\nsh origin main
CMDS
  while IFS= read -r c; do
    eq "$b ship-gate blocks: $c" "$(hook hooks/ship-gate.sh "$F" "$(printf '%b' "$c")")" 2
  done <<'CMDS'
git push origin main
git pu\\\nsh origin main
gi\\\nt push origin main
bash -c "git push origin main"
git${IFS}push origin main
cd . && git push origin main
gh pr create --fill
g\\\nh pr new --fill
CMDS
done

echo "---"; echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
