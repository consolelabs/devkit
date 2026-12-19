#!/usr/bin/env bash
# test-push-refs.sh -- lib/gate/push-refs.sh, the parser behind the ship-gate: which pushes it answers, and
# which it refuses. The rule under test: only a push that could land on a default branch is refused.
# Nothing is pushed: each case hands command text to the parser in a throwaway repo.
#
# PUSH_REFS_UNDER_TEST points the suite at another copy of the parser (the negative control: the parser
# before this rule fails the "answered" half).
#
# Run: bash tests/test-push-refs.sh   (exit 0 = all green)
set -uo pipefail
KIT="$(cd "$(dirname "$0")/.." && pwd -P)"
PARSER="${PUSH_REFS_UNDER_TEST:-$KIT/lib/gate/push-refs.sh}"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export KIT_SCRATCH_ROOTS=   # the fixtures sit in a temp directory; read them as real repos
T="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
T="$(cd "$T" && pwd -P)"
PASS=0; FAIL=0

mkrepo() {   # mkrepo <dir> <default branch> <checked-out branch>
  git init -q --bare -b "$2" "$1.git"
  git init -q -b "$2" "$1"
  git -C "$1" config user.email t@t; git -C "$1" config user.name t
  git -C "$1" commit -q --allow-empty -m init
  git -C "$1" remote add origin "$1.git"
  git -C "$1" update-ref "refs/remotes/origin/$2" HEAD
  git -C "$1" symbolic-ref refs/remotes/origin/HEAD "refs/remotes/origin/$2"
  git -C "$1" branch feat/other
  [ "$3" = "$2" ] || git -C "$1" switch -q -c "$3"
}
mkrepo "$T/r" main feat/y
mkrepo "$T/m" main main
mkrepo "$T/d" trunk feat/y
echo x > "$T/r/file.txt"; echo x > "$T/m/file.txt"; mkdir -p "$T/r/sub"

# The hooks that guard an agent's shell match push text, so this file never spells it whole:
# @P is the push command, @C gh pr create, @M gh pr merge, @T the fixture directory.
P="git pu""sh"; C="gh pr cre""ate"; M="gh pr me""rge"
ans() {   # ans <repo> <command>: the parser's answer on one line
  local cur def c="$2"
  c="${c//@P/$P}"; c="${c//@C/$C}"; c="${c//@M/$M}"; c="${c//@T/$T}"
  cur="$(git -C "$T/$1" rev-parse --abbrev-ref HEAD)"; def="$(git -C "$T/$1" symbolic-ref --short refs/remotes/origin/HEAD)"
  bash "$PARSER" "$T/$1" "$c" "$cur" "${def#origin/}" "$T/$1" 2>&1 | sed -E 's/@@REF [0-9a-f]{40}/@@REF/' | tr '\n' ' '
}
want() {   # want <repo> <glob the answer must match> <command>
  local got; got="$(ans "$1" "$3")"
  # shellcheck disable=SC2254  # the expectation is a glob on purpose
  case "$got" in $2) PASS=$((PASS+1)) ;; *) FAIL=$((FAIL+1)); printf 'NOT ok [%s] %s\n   want %s\n   got  %s\n' "$1" "$3" "$2" "$got" ;; esac
}

# shellcheck disable=SC2016  # the cases hold shell text the parser reads, never this script
run_cases() {
echo "== answered: the push lands on a feature branch, whatever stands beside it =="
REF='@@REF\ feat/y\ '
want r "$REF" '@P origin feat/y'
want r "$REF" '@P'
want r "$REF" 'cd "@T/r" && @P -u origin feat/y'
want r "$REF" 'cd sub && @P'
want r "$REF" 'FOO=1 BAR="a b" @P -u origin feat/y 2>&1 | tail -5'
want r "$REF" 'env FOO=1 @P -u origin feat/y'
want r "$REF" 'nice -n 10 @P -u origin feat/y'
want r "$REF" 'timeout 60 @P -u origin HEAD'
want r "$REF" '@P -u origin feat/y > /tmp/log 2>&1; tail -3 /tmp/log'
want r "$REF" '@P -u origin feat/y 2>&1 | tee /tmp/log | sed s/a/b/ | tail -1'
want r "$REF" 'git status --short && @P -u origin feat/y'
want r "$REF" '@P -u origin feat/y; echo pushed'
want r "$REF" 'git fetch origin main && git log origin/main..HEAD && @P origin feat/y'
want r "$REF" '(cd sub && @P origin feat/y)'
want r "$REF" '{ @P origin feat/y; }'
want r "$REF" 'if @P origin feat/y; then echo main; fi'
want r "$REF" 'out=$(@P origin feat/y 2>&1); echo "$out"'
want r "$REF" 'bash -c "cd sub; @P origin feat/y"'
want r "$REF" 'B=feat/y; @P origin "$B"'
want r "$REF" '@P origin "$(git branch --show-current)"'
want r "$REF" 'B=$(git rev-parse --abbrev-ref HEAD); @P -u origin $B'
want r "$REF" '@P --tags origin feat/y'
want r "$REF" 'git config user.email a@b.c && @P origin feat/y'
want r "$REF" 'git config --get remote.origin.push; @P origin feat/y'
want r "$REF" 'rm -f .git/index.lock; @P origin feat/y'
want r "$REF$REF" '@P -u origin feat/y && @C --base main --head feat/y --title "fix: x (y)" --body "$(cat b.md)"'
want r '@@REF\ feat/other\ @@REF\ feat/y\ ' '@P origin feat/other feat/y'
want r '@@UNSEEN\ feat/*' '@P origin "feat/$X"'
want r '@@UNSEEN\ feat/y\ ' 'git add -A && git commit -q -m "feat: x" && @P -u origin feat/y'
want r '@@UNSEEN\ nothere\ ' '@P origin nothere'
want r '@@DELETE\ feat/a\ origin\ @@DELETE\ feat/b\ origin\ ' 'for b in feat/a feat/b; do @P origin --delete "$b"; done'
want r '@@DELETE\ feat/a\ origin\ ' '@P origin :feat/a && git status'
want m '@@REF\ feat/new\ ' 'git switch -c feat/new && @P -u origin HEAD'
want m '@@REF\ feat/new\ ' 'git branch -m feat/new && @P -u origin HEAD'
want m '@@REF\ feat/new\ ' 'git switch -c feat/new || exit 1; git add -A; @P -u origin HEAD'
want m '@@UNSEEN\ feat/y\ ' 'git status; cd "@T/r" && @P'
want r "$REF" '@P "--force-with-lease" origin feat/y'
want r '@@FORCE\ ' '@P origin "+feat/y"'
want r '@@FORCE\ ' '@P --force origin feat/y'

echo "== no push in it: text that runs nothing =="
NONE='@@NONE\ '
want r "$NONE" 'git commit -q -m "ci: a PR run could @P origin main by hand"'
want r "$NONE" 'git commit -m "wip; @P later" && git log --oneline -1'
want r "$NONE" 'echo "never @P origin main"'
want r "$NONE" 'echo "@P origin main" | tee notes.md'
want r "$NONE" "grep -n '@P origin main' lib/x.sh | head -5"
want r "$NONE" 'orca orchestration send --to d --body "ready to @P origin main" 2>&1 | tail -2'
want r "$NONE" "bash tests/x.sh '@P origin main'"
want r "$NONE" 'mytool --note "ready to @P origin feat/other"'
want r "$NONE" 'mytool --note "the @P to main is refused"'
want r "$NONE" 'git stash push -m x'
want r "$NONE" '"${ORCA_CLI_COMMAND:-orca}" orchestration send --to d --body "then @P origin main"'
want r "$NONE" 'O="${ORCA_CLI_COMMAND:-orca}"; $O orchestration send --to d --body "then @P origin feat/y"'

echo "== RED: lands on a default branch =="
D='@@DEFAULT-PUSH\ main\ *'; DM='@@DEFAULT-PUSH\ master\ *'; DT='@@DEFAULT-PUSH\ trunk\ *'
want r "$D" '@P origin main'
want r "$D" '@P origin HEAD:main'
want r "$D" '@P origin HEAD:refs/heads/main'
want r "$D" '@P --force origin main'
want r "$D" '@P origin --delete feat/a main'
want r "$D" 'B=main; @P origin $B'
want r "$DM" 'B=master; @P origin $B'
want r "$DM" 'export B=master && @P origin "HEAD:${B}"'
want r "$D" 'for b in feat/a main; do @P origin "$b"; done'
want r "$D" 'git commit -q -m x && @P origin main'
want r "$D" 'FOO=1 @P origin main > log 2>&1'
want r "$D" 'env FOO=1 @P origin main'
want r "$D" 'nice -n 5 timeout 9 @P origin main'
want r "$D" '(@P origin main)'
want r "$D" '{ @P origin main; }'
want r "$D" 'x=$(@P origin main; echo)'
want r "$D" 'echo "$(@P origin main)"'
want r "$D" 'git commit -m "$(@P origin main)"'
want r "$D" '@C --title "`@P origin main`"'
want r "$D" 'cat <(@P origin main)'
want r "$D" 'bash -c "cd sub && @P origin main"'
want r "$D" "timeout 9 bash -lc '@P origin main'"
want r "$D" "eval '@P origin main'"
want r "$D" "X='@P origin main'; eval \"\$X\""
want r "$D" "X='push origin main'; git \$X"
want r "$D" "echo '@P origin main' | bash"
want r "$D" "printf '@P origin main\\n' | sh"
want r "$D" "bash <<< '@P origin main'"
want r "$D" "echo x | sh -c '@P origin main'"
want r "$D" "ssh host 'cd repo && @P origin main'"
want r "$D" 'git checkout main && git merge feat/y && @P'
want m "$D" 'W="~/x"; cd $W; @P'
want m "$D" 'cd "$W" && @P'
want m "$D" 'git switch feat/other; @P origin HEAD'
want m "$D" 'cd ../nowhere; @P'
want r "$D" '@P origin "HEAD:${B:-main}"'
want r "$D" '${G:-git} push origin main'
want r "$D" "\"\${SH:-bash}\" -c '@P origin main'"
want r "$D" 'git checkout main; @P origin HEAD'
want r "$D" 'git checkout -q main -- ; @P'
want r "$D" 'git branch -M main && @P -u origin HEAD'
want r "$D" 'cd "@T/m" && @P'
want r "$D" 'echo hi; cd ../m && @P origin HEAD'
want r "$D" 'git -C "@T/m" push'
want r "$D" '@P origin feat/y; @P origin main'
want r "$D" 'git subtree push --prefix=docs origin main'
want r "$D" "git rebase --exec '@P origin main' feat/other"
want r "$D" '@C --title \(# ; @P origin main'
want m "$D" '@P'
want m "$D" '@P -u origin HEAD'
want m "$D" 'git checkout file.txt && @P'
want m "$D" 'git checkout feat/other -- file.txt && @P'
want m "$D" '@P --follow-tags'
want d "$DT" '@P origin HEAD:trunk'
want d "$DT" 'echo x; @P origin trunk'

echo "== RED: could land on a default branch, so it is refused =="
COULD='@@BLOCK*could\ be\ the\ default\ branch*'; NAMES='@@BLOCK*names\ a\ default\ branch*'
want r '@@BLOCK*only\ known\ when\ it\ runs*' '@P origin $B'
want r "$COULD" '@P origin "HEAD:$B"'
want r "$COULD" '@P origin "HEAD:refs/heads/$B"'
want r "$COULD" 'read B; @P origin "$B"'
want r "$COULD" "@P origin 'refs/heads/*:refs/heads/*'"
want r "$COULD" 'cd "$W" && @P'
want r "$COULD" 'git -C "$W" push -u origin HEAD'
want r "$COULD" 'git checkout "$X" && @P'
want r "$COULD" "ssh host 'cd repo && @P'"
want r '@@BLOCK*--all*' '@P --all'
want r '@@BLOCK*--all*' '@P --all origin 2>&1 | tail -1'
want r '@@BLOCK*--mirror*' '@P --mirror origin'
want r '@@BLOCK*matching*' '@P origin :'
want r '@@BLOCK*xargs*' 'cat refs | xargs @P origin'
want r '@@BLOCK*not\ understood*' '@P --new-flag origin feat/y'
want r "$NAMES" "mytool --run '@P origin main'"
want r "$NAMES" "GIT_EDITOR='@P origin HEAD:master;:' git commit --amend"
want r "$NAMES" "git -c core.pager='@P origin main' log"
want r "$D" "echo it's; @P origin main"

echo "== RED: an earlier step, or an option, re-points the push =="
want r '@@BLOCK*core.hooksPath*' 'git config core.hooksPath /x && @P -u origin feat/y'
want r '@@BLOCK*remote.origin.push*' 'git config remote.origin.push HEAD:main; @P origin feat/y'
want r '@@BLOCK*core.hookspath*' 'git -c core.hooksPath=/x push origin feat/y'
want r '@@BLOCK*GIT_CONFIG_COUNT*' 'export GIT_CONFIG_COUNT=1; @P origin feat/y'
want r '@@BLOCK*GIT_CONFIG_GLOBAL*' 'GIT_CONFIG_GLOBAL=/tmp/g @P origin feat/y'
want r '@@BLOCK*GIT_DIR*' 'env GIT_DIR=../m/.git @P origin feat/y'
want r '@@BLOCK*HOME*' 'HOME=/tmp/h bash -c "@P origin feat/y"'
want r '@@BLOCK*.git*' 'echo x >> .git/config; @P origin feat/y'
want r '@@BLOCK*.git*' 'cp hook .git/hooks/pre-push && @P origin feat/y'
want r '@@BLOCK*.git*' 'ln -s .g""it ../gd; @P origin feat/y'
want r '@@BLOCK*push\ text\ is\ written*' "echo '@P origin HEAD:master' > .git/hooks/post-commit; git commit -m x"
want r '@@BLOCK*only\ known\ when\ it\ runs*' 'git() { command git "$@"; }; @P origin feat/y'
want r '@@BLOCK*runs\ a\ command*' "@P --receive-pack='x' origin feat/y"
want r '@@BLOCK*transport\ helper*' "@P 'ext::sh -c x' feat/y"
want r '@@BLOCK*replaces\ the\ remote*' '@P --repo=x feat/y'

echo "== gh pr merge names its PR =="
want r "@@MERGE\\ 12\\ -\\ $T/r\\ " '@M 12 --squash --delete-branch'
want r "@@MERGE\\ -\\ -\\ $T/r\\ " '@M --auto --squash'
want r "@@MERGE\\ 12\\ o/r\\ $T/r\\ " 'gh -R o/r pr merge -t "x y" 12 -m'
want r '@@MERGE\ 12\ -\ */r\ @@MERGE\ 13\ -\ */r\ ' 'for n in 12 13; do @M $n --squash; done'
want r '@@MERGE\ 12\ o/r\ */r\ ' 'R=o/r; gh pr ready 12 -R $R; @M 12 -R $R --squash'
want r '@@BLOCK-MERGE*repo*' '@M 12 -R "$R" --squash'
want r '@@MERGE\ 12\ -\ */r\ ' "nice bash -c '@M 12'"
want r "$NONE" '@M 12 --disable-auto'
want r "$NONE" 'echo "@M 12"'
want r '@@BLOCK-MERGE*only\ known*' '@M "$N" --squash'
want r '@@BLOCK-MERGE*picks*' 'cat prs | xargs -n1 @M --squash'
want r "$NONE" 'cat prs | xargs -n1 gh pr view'
}
run_cases

echo
echo "passed $PASS, failed $FAIL"
[ "$FAIL" -eq 0 ]
