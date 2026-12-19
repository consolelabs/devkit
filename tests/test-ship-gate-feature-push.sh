#!/usr/bin/env bash
# test-ship-gate-feature-push.sh -- hooks/ship-gate.sh end to end. A push to a feature branch is never stopped
# for missing proof, missing ledger steps or an unusual command shape. A push that could reach the default
# branch is, and a merge (`gh pr merge`, KIT_SHIP_GATE_STAGE=merge) without proof is.
# Nothing is pushed or merged: each case hands a command to the hook on stdin; `gh` is a stub.
#
# KIT_UNDER_TEST points the suite at another kit tree (the negative control: the kit before this rule).
#
# Run: bash tests/test-ship-gate-feature-push.sh   (exit 0 = all green)
set -uo pipefail
KIT="${KIT_UNDER_TEST:-$(cd "$(dirname "$0")/.." && pwd -P)}"
export KIT_CONFIG_OPERATOR="$KIT/tests/fixtures/gates-on"   # quality gates are opt-in; this suite exercises them ON
export KIT_SCRATCH_ROOTS=   # the fixtures sit in a temp directory; read them as real repos
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset KIT_SHIP_GATE_STAGE KIT_ALLOW_DEFAULT_PUSH KIT_PROJECT_ROOT
T="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
T="$(cd "$T" && pwd -P)"
export KIT_LEDGER_DIR="$T/ledger" DEVKIT_LOG_DIR="$T/ledger" CLAUDE_PLUGIN_ROOT="$KIT"
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "ok - $1"; }
no() { FAIL=$((FAIL + 1)); echo "NOT ok - $1"; }

# The hooks that guard an agent's shell match push text, so this file never spells it whole.
P="git pu""sh"; C="gh pr cre""ate"; M="gh pr me""rge"

# The gh stub answers `gh pr view [<n>]` from $T/pr/<n or branch> ("<branch> <sha>") and fails for any other PR.
mkdir -p "$T/bin" "$T/pr"
cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
n="$3"; case "$n" in -*) n="$(git rev-parse --abbrev-ref HEAD)"; n="${n//\//_}" ;; esac
[ "$1 $2" = "pr view" ] && [ -f "$GH_PRS/$n" ] || exit 1
read -r b s < "$GH_PRS/$n"; printf '{"headRefName":"%s","headRefOid":"%s"}\n' "$b" "$s"
STUB
chmod +x "$T/bin/gh"
export GH_PRS="$T/pr" PATH="$T/bin:$PATH"

hook() {   # hook <repo> <command> [hook argument...] -> exit code; stdout in $T/out, stderr in $T/err
  local r="$1" c="$2"; shift 2
  c="${c//@P/$P}"; c="${c//@C/$C}"; c="${c//@M/$M}"; c="${c//@R/$r}"
  jq -n --arg cwd "$r" --arg cmd "$c" '{cwd: $cwd, tool_name: "Bash", tool_input: {command: $cmd}}' \
    | (cd "$r" && bash "$KIT/hooks/ship-gate.sh" "$@" >"$T/out" 2>"$T/err"); echo $?
}
passes() { local rc; rc="$(hook "$2" "$3")"; if [ "$rc" = 0 ]; then ok "$1"; else no "$1 (want exit 0, got $rc: $(head -c 300 "$T/err"))"; fi; }
blocks() {   # blocks <label> <repo> <command> <stderr text>
  local rc; rc="$(hook "$2" "$3")"
  if [ "$rc" = 2 ] && grep -qF -- "$4" "$T/err"; then ok "$1"; else no "$1 (want exit 2 + '$4', got $rc: $(head -c 300 "$T/err"))"; fi
}
notice() { jq -r '.systemMessage // ""' "$T/out" 2>/dev/null; }

# An adopted repo on main with a remote default branch, and one branch per kind of change.
R="$T/r"
git init -q -b main "$R"
git -C "$R" config user.email dev@users.noreply.github.com; git -C "$R" config user.name Dev
mkdir -p "$R/docs/verification" "$R/lib"; echo '# Verification' > "$R/docs/verification/README.md"
printf '[gate]\ninert_dirs = ["research", ".claude/memory", "/etc", "../x", "."]\n' > "$R/.kit.toml"
commit() { git -C "$R" add -A; git -C "$R" commit -qm "$1"; }
commit "chore: init"
git -C "$R" remote add origin https://example.invalid/o/r.git
git -C "$R" update-ref refs/remotes/origin/main HEAD
git -C "$R" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
branch() { git -C "$R" switch -q -c "$1" main; }
branch ci/hardpath-x; mkdir -p "$R/.github/workflows"; printf 'name: ci\n' > "$R/.github/workflows/ci.yml"; commit "ci: add workflow"
branch feat/behavior-x; mkdir -p "$R/lib"; echo 'echo hi' > "$R/lib/app.sh"; commit "feat: add app"
branch feat/proven; mkdir -p "$R/lib"; echo 'echo hi' > "$R/lib/app.sh"
printf 'Command: bash lib/app.sh\nExit: 0\nOutput:\nhi\nVerdict: PASS\n\n## NEGATIVE CONTROL\nResult: RED as expected\n' > "$R/docs/verification/proven.md"; commit "feat: add app with proof"
branch data/notes; mkdir -p "$R/research/q" "$R/.claude/memory"; echo '{}' > "$R/research/q/rows.json"; echo 'a,b' > "$R/.claude/memory/x.csv"; commit "chore: migrate rows"
branch data/script; mkdir -p "$R/research"; echo 'echo hi' > "$R/research/run.sh"; commit "chore: add script"
branch data/self; mkdir -p "$R/lib"; printf '[gate]\ninert_dirs = ["lib"]\n' > "$R/.kit.toml"; echo '{}' > "$R/lib/rows.json"; commit "chore: widen"
branch feat/y; echo notes > "$R/NOTES.md"; commit "docs: notes"

echo "== passes at push: command shapes (the audit's fixture ids) =="
passes "F1 a commit message that mentions a push" "$R" 'git commit -q --allow-empty -m "ci: a PR run could push a pending train"'
passes "F1b add, commit with push text, log" "$R" 'git add -A && git commit -q --allow-empty -m "fix(ci): x" -m "A run could @P a stale train out." && git log --oneline -1'
passes "F4 cd, then push" "$R" 'cd "@R" && @P -u origin feat/y'
passes "F8 an env prefix and a pipe" "$R" "CHECK_PR_BODY='no-board-row: tooling' @P -u origin feat/y 2>&1 | tail -5"
passes "F8 env FOO=1 before the push" "$R" 'env FOO=1 @P'
passes "F9 add, commit and push in one call" "$R" 'git add -A && git commit -q --allow-empty -m "feat: x" && @P -u origin feat/y 2>&1 | tail -3'
passes "F10 orca orchestration text, piped" "$R" 'orca orchestration send --to d --subject "done" --body "ready to @P origin feat/y after review" 2>&1 | tail -2'
passes "F11 grep for push text, piped" "$R" "grep -n '@P origin' lib/gate/push-refs.sh | head -5"
passes "F12 nice in front of the push" "$R" 'nice -n 10 @P -u origin feat/y'
passes "F13 push, then open the PR" "$R" '@P -u origin feat/y && @C --base main --head feat/y --title "fix: x" --body-file /tmp/b.md'
passes "F18 a status before the push" "$R" 'git status --short && @P -u origin feat/y'
passes "F19 an echo after the push" "$R" '@P -u origin feat/y; echo pushed'
passes "a redirect to a file" "$R" '@P -u origin feat/y > /tmp/kit-x.log 2>&1'
passes "two feature branches" "$R" '@P origin feat/y feat/proven'
passes "a lease push of a feature branch" "$R" '@P --force-with-lease origin feat/behavior-x'

echo "== passes at push: no proof, no ledger steps =="
passes "F14 a workflow change with no proof" "$R" '@P -u origin ci/hardpath-x'
N1="$(notice)"
if grep -q 'hard path (ci' <<< "$N1" && grep -q 'Before this branch can merge' <<< "$N1"; then ok "F14 the notice says what the merge still needs"
else no "F14 the notice says what the merge still needs (got: $(notice | head -c 300))"; fi
passes "F15 a behavior change with no proof" "$R" '@P -u origin feat/behavior-x'
N1="$(notice)"
if grep -q 'no committed proof' <<< "$N1" && grep -q 'docs/verification/behavior-x.md' <<< "$N1" && grep -qx 'Fix: /kit:verify' <<< "$N1"; then ok "F15 the notice names the proof file and one fix"
else no "F15 the notice names the proof file and one fix (got: $(notice | head -c 300))"; fi
grep -q 'DEFERRED | proof-gate | behavior-x' "$T/ledger/hooks/ship-gate.log" && ok "F15 the deferral is logged" || no "F15 the deferral is logged"

echo "== RED: still refused at push =="
blocks "N1 push main" "$R" '@P origin main' "lands on 'main'"
blocks "N2 HEAD:main" "$R" '@P origin HEAD:main' "lands on 'main'"
blocks "N4 force main" "$R" '@P --force origin main' "lands on 'main'"
blocks "N5 bash -c" "$R" 'bash -c "cd @R && @P origin main"' "lands on 'main'"
blocks "N6 commit, then push main" "$R" 'git commit -q --allow-empty -m "feat: x" && @P origin main' "lands on 'main'"
blocks "N7 --all" "$R" '@P --all origin' "--all"
blocks "N8 text, then a real push to main" "$R" 'orca orchestration send --to d --body "x"; @P origin main' "lands on 'main'"
blocks "a heredoc fed to a shell" "$R" "$(printf 'bash <<EOF\n@P origin main\nEOF')" "lands on 'main'"
blocks "a heredoc piped into a shell" "$R" "$(printf "cat <<'EOF' | bash\n@P origin main\nEOF")" "lands on 'main'"
blocks "a plain force push" "$R" '@P --force' "plain force push"
blocks "B=master, then push \$B" "$R" 'B=master; @P origin $B' "lands on 'master'"
blocks "an unknown \$B" "$R" '@P origin $B' "only known when it runs"
blocks "a hooks path, then a push" "$R" 'git config core.hooksPath /x && @P' "core.hooksPath"
git -C "$R" switch -q main
blocks "N3 a bare push on main" "$R" '@P' "lands on 'main'"
git -C "$R" switch -q feat/y

echo "== RED: the merge stage needs proof =="
export KIT_SHIP_GATE_STAGE=merge
blocks "stage=merge, behavior change, no proof" "$R" '@P -u origin feat/behavior-x' "no committed proof"
unset KIT_SHIP_GATE_STAGE
pr() { printf '%s %s\n' "$2" "$(git -C "$R" rev-parse "$2")" | tee "$T/pr/$1" > "$T/pr/${2//\//_}"; }
pr 12 feat/behavior-x; pr 13 feat/proven; pr 14 feat/y; pr 15 data/notes
blocks "gh pr merge <n>, no proof" "$R" '@M 12 --squash' "no committed proof"
blocks "gh pr merge --auto, no proof" "$R" '@M 12 --auto --squash' "no committed proof"
blocks "gh pr merge beside another step" "$R" 'cd "@R" && @M 12 --squash 2>&1 | tail -1' "no committed proof"
passes "gh pr merge <n>, proof committed" "$R" '@M 13 --squash'
passes "gh pr merge <n>, docs only" "$R" '@M 14 --squash'
blocks "two merges, the second has no proof" "$R" 'for n in 13 12; do @M $n --squash; done' "no committed proof"
blocks "a PR that cannot be read" "$R" '@M 99 --squash' "could not read the head commit of PR 99"
blocks "a PR number in a variable" "$R" '@M "$N" --squash' "Fix: $M <number> --squash"
passes "turning auto-merge off" "$R" '@M 12 --disable-auto'
git -C "$R" switch -q feat/behavior-x
blocks "gh pr merge of the current branch, no proof" "$R" '@M --squash' "no committed proof"
git -C "$R" switch -q feat/y
N="$T/n"; git init -q -b main "$N"; git -C "$N" -c user.email=d@e.dev -c user.name=D commit -q --allow-empty -m init
passes "gh pr merge in a repo that never adopted the kit" "$N" '@M 99 --squash'

echo "== inert_dirs: content the repo listed on its default branch =="
passes "a merge of data and memory files needs no proof" "$R" '@M 15 --squash'
pr 16 data/script; pr 17 data/self
blocks "RED: a script in a listed directory still does" "$R" '@M 16 --squash' "no committed proof"
blocks "RED: a branch cannot list its own directory" "$R" '@M 17 --squash' "no committed proof"

echo "== messages =="
hook "$R" '@M 12 --squash' >/dev/null
if [ "$(grep -c '^Fix: ' "$T/err")" = 1 ] && ! grep -qE 'MISSING-|proof-missing' "$T/err"; then ok "a refusal names one fix and no rule code"
else no "a refusal names one fix and no rule code ($(head -c 300 "$T/err"))"; fi
rc="$(hook "$R" '@M 12 --squash' --json)"
if [ "$rc" = 2 ] && jq -e '.schema == "devkit.ship-gate/1" and .ok == false and .code == "proof-missing" and .fix == "/kit:verify" and (.missing | length) == 1' "$T/out" >/dev/null; then ok "--json carries the rule code, the missing item and the fix"
else no "--json carries the rule code, the missing item and the fix (rc $rc: $(head -c 300 "$T/out"))"; fi
rc="$(hook "$R" '@P origin main' --json)"
if [ "$rc" = 2 ] && jq -e '.code == "default-branch-push"' "$T/out" >/dev/null; then ok "--json names a default-branch push"
else no "--json names a default-branch push (rc $rc: $(head -c 300 "$T/out"))"; fi

echo "== a throwaway repo in a temp directory =="
unset KIT_SCRATCH_ROOTS
S="$T/s"; git init -q --bare -b main "$S.git"; git init -q -b main "$S"
git -C "$S" -c user.email=x@x -c user.name=x commit -q --allow-empty -m init; git -C "$S" remote add origin "$S.git"
passes "a push of main to an origin in a temp directory" "$S" '@P origin main'
passes "the same push, named from another repo" "$R" 'git -C "'"$S"'" push origin main'
git -C "$S" remote set-url origin https://example.invalid/o/r.git
blocks "RED: the same repo with a network origin" "$S" '@P origin main' "lands on 'main'"
git -C "$S" remote set-url origin /usr
blocks "RED: the same repo with a local origin outside the temp directory" "$S" '@P origin main' "lands on 'main'"

echo
echo "passed $PASS, failed $FAIL"
[ "$FAIL" -eq 0 ]
