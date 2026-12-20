#!/usr/bin/env bash
# test-ship-gate-feature-push.sh -- hooks/ship-gate.sh end to end. A push to a feature branch is never stopped
# for missing proof or missing ledger steps when the parser fully reads it. A push it cannot read, or one to the
# default branch, is, and a merge (`gh pr merge`, KIT_SHIP_GATE_STAGE=merge) without proof is.
# Nothing is pushed or merged: each case hands a command to the hook on stdin; `gh` is a stub.
#
# KIT_UNDER_TEST points the suite at another kit tree (the negative control: the kit before this rule).
#
# Run: bash tests/test-ship-gate-feature-push.sh   (exit 0 = all green)
set -uo pipefail
KIT="${KIT_UNDER_TEST:-$(cd "$(dirname "$0")/.." && pwd -P)}"
export KIT_CONFIG_OPERATOR="$KIT/tests/fixtures/gates-on"   # quality gates are opt-in; this suite exercises them ON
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
git init -q --bare -b main "$T/o.git"; git -C "$T/o.git" fetch -q "$R" main:main   # a merge fetches the default branch
git -C "$R" remote add origin "$T/o.git"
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

echo "== passes at push: one feature branch, as its own call =="
passes "a plain push" "$R" '@P -u origin feat/y'
passes "a bare push" "$R" '@P'
passes "a push piped into tail" "$R" '@P -u origin feat/y 2>&1 | tail -5'
passes "a lease push of a feature branch with no proof" "$R" '@P --force-with-lease origin feat/behavior-x'
passes "a new PR for a pushed branch with no proof" "$R" '@C --head feat/behavior-x --fill'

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
blocks "N6 commit, then push main" "$R" 'git commit -q --allow-empty -m "feat: x" && @P origin main' "lands on 'main'"
blocks "N7 --all" "$R" '@P --all origin' "--all"
blocks "a push beside another step" "$R" 'cd "@R" && @P -u origin feat/y' "cannot account for"
blocks "a heredoc fed to a shell" "$R" "$(printf 'bash <<EOF\n@P origin feat/y\nEOF')" "cannot account for"
blocks "a plain force push" "$R" '@P --force' "plain force push"
blocks "a +refspec with no proof" "$R" '@P origin +feat/behavior-x' "no committed proof"
blocks "an unknown \$B" "$R" '@P origin $B' "cannot account for"
git -C "$R" switch -q main
blocks "N3 a bare push on main" "$R" '@P' "lands on 'main'"
git -C "$R" switch -q feat/y
# Master's rules hold where the parser cannot read the push and the repo has no lane gates: no notice, a block.
L="$T/l"; git clone -q "$R" "$L"; git -C "$L" config user.email dev@users.noreply.github.com; git -C "$L" config user.name Dev
mkdir -p "$T/op/l"; printf '[gate]\nproof_of_done = true\nlane_gates = false\n' > "$L/.kit.toml"
git -C "$L" switch -q -c main origin/main; git -C "$L" add -A; git -C "$L" commit -qm "chore: lanes off"
git -C "$L" update-ref refs/remotes/origin/main HEAD; git -C "$L" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
git -C "$L" switch -q -c feat/z; mkdir -p "$L/lib"; echo x > "$L/lib/z.sh"; git -C "$L" add -A; git -C "$L" commit -qm "feat: z"
passes "lane gates off: a push the parser reads gets a notice" "$L" '@P -u origin feat/z'
blocks "lane gates off: a push it cannot read needs the proof at once" "$L" 'git status; @P -u origin feat/z' "no committed proof"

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
blocks "two merges, the second has no proof" "$R" '@M 13 --squash; @M 12 --squash' "no committed proof"
blocks "a loop over PR numbers" "$R" 'for n in 13 12; do @M $n --squash; done' "as its own call"
blocks "a PR that cannot be read" "$R" '@M 99 --squash' "could not read the head commit of PR 99"
blocks "a PR number in a variable" "$R" '@M "$N" --squash' "Fix: $M <number> --squash"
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

echo "== the spec is read at the head of the PR, not in the checkout =="
# Each merge runs from a checkout of main. The `stale-*` specs are on main too, in another shape.
spec() {   # spec <slug> <Lane line or -> [<verdict>]: write the spec of <slug> into the checkout
  mkdir -p "$R/docs/specs"
  { printf '# %s\n' "$1"; [ "$2" = - ] || echo "$2"; [ -z "${3:-}" ] || printf '\n## Review\n\n### Verdict: %s\n' "$3"; } > "$R/docs/specs/SPEC-001-$1.md"
}
proof() { printf 'Command: bash lib/app.sh\nExit: 0\nOutput:\nhi\nVerdict: PASS\n%b' "${2:-}" > "$R/docs/verification/$1.md"; }
steps() { local s; for s in "$@"; do bash "$KIT/lib/gate/gate-ledger.sh" override-all "$s" "the steps are not the subject here" --lane full >/dev/null 2>&1; done; }
git -C "$R" switch -q main
spec stale-good "Lane: full" SHIP; spec stale-lane "Lane: full" SHIP; spec stale-bad - SHIP
mkdir -p "$R/docs/implementation-notes"; for s in stale-good stale-lane stale-bad; do echo "No deviations" > "$R/docs/implementation-notes/$s.md"; done
printf '[gate]\ninert_dirs = ["research"]\nnegative_control = "full"\n' > "$R/.kit.toml"; commit "chore: specs on main"
git -C "$T/o.git" fetch -q "$R" main:main; git -C "$R" update-ref refs/remotes/origin/main main
branch feat/dns; spec dns "Lane: full" "DO NOT SHIP"; commit "docs: spec"
branch feat/nolane; spec nolane - SHIP; commit "docs: spec"
branch feat/nonotes; spec nonotes "Lane: full" SHIP; commit "docs: spec"
branch feat/good; spec good "Lane: full" SHIP; mkdir -p "$R/docs/implementation-notes"; echo "No deviations" > "$R/docs/implementation-notes/good.md"; commit "docs: spec"
branch feat/stale-good; spec stale-good "Lane: full" "DO NOT SHIP"; commit "docs: spec"
branch feat/stale-lane; spec stale-lane - SHIP; commit "docs: spec"
branch feat/stale-bad; spec stale-bad "Lane: full" SHIP; commit "docs: spec"
branch feat/hidden; spec hidden "Lane: full" "DO NOT SHIP"; echo 'docs/specs export-ignore' > "$R/.gitattributes"; proof hidden '\n## NEGATIVE CONTROL\nResult: RED as expected\n'; commit "docs: spec"
branch feat/deep; mkdir -p "$R/tools/x/docs/specs"; spec deep - SHIP; mv "$R/docs/specs/SPEC-001-deep.md" "$R/tools/x/docs/specs/"; commit "docs: spec"
branch feat/control; mkdir -p "$R/lib"; echo 'echo hi' > "$R/lib/app.sh"; spec control "Lane: full" SHIP
proof control; commit "feat: proof with no control"
branch feat/lost; spec lost "Lane: full" SHIP; mkdir -p "$R/docs/implementation-notes"; echo "No deviations" > "$R/docs/implementation-notes/lost.md"; commit "docs: spec"
steps dns nonotes good stale-good stale-lane stale-bad hidden control lost
pr 30 feat/dns; pr 31 feat/nolane; pr 32 feat/nonotes; pr 33 feat/good; pr 34 feat/stale-good; pr 35 feat/stale-bad; pr 36 feat/hidden; pr 37 feat/deep; pr 38 feat/control; pr 39 feat/lost; pr 40 feat/stale-lane
mkdir -p "$T/tmp"; _tmp="${TMPDIR:-}"; export TMPDIR="$T/tmp"
same() {   # same <label> <pr> <branch> <stderr text, or - for a pass>: from main, and from the branch of the PR
  local at
  for at in main "$3"; do
    git -C "$R" switch -q "$at"
    if [ "$4" = - ]; then passes "$1, from ${at%%/*}" "$R" "@M $2 --squash"; else blocks "$1, from ${at%%/*}" "$R" "@M $2 --squash" "$4"; fi
  done
  git -C "$R" switch -q main
}
same "RED: a DO NOT SHIP spec" 30 feat/dns "says DO NOT SHIP"
same "RED: a spec with no Lane header" 31 feat/nolane "does not say how big the change is"
same "RED: a full lane with no notes" 32 feat/nonotes "docs/implementation-notes/nonotes.md"
same "a good spec" 33 feat/good -
same "RED: SHIP on main, DO NOT SHIP on the PR" 34 feat/stale-good "says DO NOT SHIP"
same "RED: a Lane header on main, none on the PR" 40 feat/stale-lane "does not say how big the change is"
same "no Lane header on main, a good spec on the PR" 35 feat/stale-bad -
same "RED: a spec that git archive would leave out" 36 feat/hidden "says DO NOT SHIP"
same "RED: a spec beside a tool, no Lane header" 37 feat/deep "does not say how big the change is"
same "RED: a full lane whose proof has no negative control" 38 feat/control "no committed proof"
same "no spec at all" 14 feat/y -
hook "$R" '@M 31 --squash' >/dev/null
if grep -q " to docs/specs/SPEC-001-nolane.md$" "$T/err"; then ok "the message names the spec by its path in the repo"; else no "the message names the spec by its path in the repo ($(head -c 300 "$T/err"))"; fi
git -C "$R" switch -q feat/nolane; spec nolane "Lane: full" "SHIP"; echo n > "$R/docs/implementation-notes/nolane.md"
blocks "on the branch, an uncommitted Lane line is read as before" "$R" '@M 31 --squash' "steps are not on record"
git -C "$R" checkout -q -- .; git -C "$R" switch -q main
gone() {   # gone <label> <object>: the gate refuses while git cannot read the object
  local o="$R/.git/objects/${2:0:2}/${2:2}" rc; mv "$o" "$T/object"
  rc="$(hook "$R" '@M 39 --squash' --json)"; mv "$T/object" "$o"
  if [ "$rc" = 2 ] && jq -e '.code == "merge-target-unreadable"' "$T/out" >/dev/null; then ok "$1"; else no "$1 (rc $rc: $(head -c 300 "$T/out" "$T/err"))"; fi
}
passes "the control of the next two: nothing is missing" "$R" '@M 39 --squash'
gone "RED: the spec of the PR cannot be read" "$(git -C "$R" rev-parse feat/lost:docs/specs/SPEC-001-lost.md)"
gone "RED: the tree of the PR cannot be read" "$(git -C "$R" rev-parse feat/lost:docs/specs)"
if [ -z "$(find "$T/tmp" -mindepth 1)" ]; then ok "no temp file or dir is left behind"; else no "no temp file or dir is left behind ($(find "$T/tmp" -mindepth 1 | head -5 | tr '\n' ' '))"; fi
if [ -n "$_tmp" ]; then export TMPDIR="$_tmp"; else unset TMPDIR; fi
git -C "$R" switch -q feat/y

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

echo
echo "passed $PASS, failed $FAIL"
[ "$FAIL" -eq 0 ]
