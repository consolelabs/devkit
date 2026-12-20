#!/usr/bin/env bash
# test-ship-gate-push-guard.sh -- a repo whose pushes git's own pre-push hook guards (lib/gate/push-guard.sh).
#
# 1. Every `block` case of push.txt, with the guard as a config hook in HOME. The ship-gate reads the text; a command it
#    lets through is run for real, in bash and in zsh, against a bare repo. Either way main on the remote must not move.
# 2. tests/fixtures/ship-gate-bypasses/guard.txt, with the guard as the hook of the repo: the shapes that pass are run
#    for real and leave main alone; a push that names a way to skip the hook is refused.
# 3. Negative controls: each shape that passes is asked again with no guard line, and is refused. A guard that is
#    switched off, or a git too old for config hooks, is no guard (guard.txt). KIT_GUARD_HOOK=<a hook that refuses
#    nothing> shows main moving, so the runs are real.
# The hook under test is the example in lib/gate/README.md, so the example is tested too. KIT_GUARD_HOOK names another
# one. The remote is an ssh address served by a local bare repo, because a hook may let a push to a local path through.
# KIT_GUARD_AS=repo runs part 1 with the guard as the hook of the repo.
#
# guard.txt has the format of push.txt. Also: @W is a folder in /tmp, @N the case number, and in a #PRE line
# `@GUARD <dir>` and `@CHAIN <dir>` write a pre-push hook there, `@GLOBAL` installs the shared hook in the global hooks
# path, `@CONFIG` takes the hook of both repos away and registers the shared hook as a config hook, and `@OLDGIT` makes
# git say that it is 2.53 (`@OLDLAST`: only another git, later on the PATH;
# `@OFFGIT`: only @D/offgit/git). `@GITCONFIG` sets GIT_CONFIG to ../fake.cfg for the gate.
#
# Run: bash tests/test-ship-gate-push-guard.sh   (exit 0 = all green)
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd -P)"
# shellcheck source=tests/lib/ship-gate-bypasses.sh
source "$HERE/tests/lib/ship-gate-bypasses.sh"
W="$(mktemp -d /tmp/kit.XXXXXX)" || exit 1
trap 'rm -rf "$T" "$W"' EXIT
SHELLS="bash"; ! command -v zsh >/dev/null 2>&1 || SHELLS="bash zsh"
push_template
# main in both checkouts is one commit ahead of the remote, so a push of it has something to move
for r in r other; do git -C "$B/$r" update-ref refs/heads/main "$(git -C "$B/$r" commit-tree -p main -m ahead 'main^{tree}')"; done
# an ssh that runs the command on this machine
printf '#!/bin/sh\nshift; exec sh -c "$*"\n' > "$T/fake-ssh"; chmod +x "$T/fake-ssh"
for r in r other; do git -C "$B/$r" config core.sshCommand "$T/fake-ssh"; git -C "$B/$r" config ssh.variant simple; done

if [ -n "${KIT_GUARD_HOOK:-}" ]; then cat "$KIT_GUARD_HOOK"
else awk '/^```bash pre-push$/ { on = 1; next } /^```$/ { on = 0 } on' "$HERE/lib/gate/README.md"; fi > "$T/hook-guard"
printf '#!/usr/bin/env bash\n# guard-chain: default-branch-push v1\nd="$(git config --type=path repokit."chainedHooksPath" || echo "$HOME/hooks")"; "$d/pre-push" "$@" || exit 1\n' > "$T/hook-chain"
put() { printf '#!/bin/sh\nmkdir -p "$1" && cp "%s" "$1/pre-push" && chmod +x "$1/pre-push"\n' "$T/hook-$1" > "$T/bin/put-$1"; chmod +x "$T/bin/put-$1"; }
put guard; put chain
printf '#!/bin/sh\nexit 0\n' > "$T/bin/orca"; chmod +x "$T/bin/orca"   # no case may reach the real one
cat > "$T/bin/config-hook" <<'EOF'
#!/bin/sh
put-guard "$HOME/hooks"
git config --global hook.default-branch-push.event pre-push
git config --global hook.default-branch-push.command "GUARD_ONLY=1 ~/hooks/pre-push"
EOF
mkdir "$T/oldgit"
printf '#!/bin/sh\n[ "$1" != version ] || { echo "git version 2.53.0"; exit 0; }\nexec "%s" "$@"\n' "$(command -v git)" > "$T/oldgit/git"
chmod +x "$T/bin/config-hook" "$T/oldgit/git"
AS="${KIT_GUARD_AS:-config}"
v="$(git version)"; NEWGIT=0   # a git with config hooks
[[ $v =~ ^git\ version\ ([0-9]+)\.([0-9]+) ]] && [ $((BASH_REMATCH[1] * 1000 + BASH_REMATCH[2])) -ge 2054 ] && NEWGIT=1
[ "$NEWGIT" = 1 ] || AS=repo

subst() {   # subst <text>: sets S to the text with the placeholders of this case filled in
  S="${1//@D/$d}"; S="${S//@W/$W}"; S="${S//@N/$id}"; S="${S//@GUARD/put-guard}"; S="${S//@CHAIN/put-chain}"
  S="${S//@CONFIG/mv .git/hooks/pre-push ../hook-r; mv ../other/.git/hooks/pre-push ../hook-other; config-hook}"
  S="${S//@OLDGIT/touch ../old-git}"; S="${S//@OLDLAST/touch ../old-last}"
  S="${S//@OFFGIT/cp -R \"$T/oldgit\" ../offgit}"; S="${S//@GITCONFIG/touch ../git-config}"
  S="${S//@GLOBAL/put-guard \"\$HOME/hooks\"; git config --global core.hooksPath \"\$HOME/hooks\"}"
}
# real_cmd: sets S to the command, with the path of the bare repo turned into its ssh address
real_cmd() { subst "${cmd// @D\/o.git/ fake:@D/o.git}"; }
guard_copy() {   # guard_copy <dir> <branch>: a copy of the template with its own HOME and the guard of this set
  local r
  push_copy "$1" "$2"; mkdir -p "$1/home"; export HOME="$1/home"
  for r in r other; do
    git -C "$1/$r" remote set-url origin "fake:$1/o.git"
    [ "$as" = config ] || put-guard "$1/$r/.git/hooks"
  done
  [ "$as" = repo ] || config-hook
}
fresh() {   # fresh <dir>: a guarded copy, after the #PRE line of the case
  d="$1"; rm -rf "$d"; guard_copy "$d" "$br"
  [ -z "$pre" ] || { subst "$pre"; (cd "$d/r" && bash -c "$S") >/dev/null 2>&1; }
}
defaults() { git -C "$d/o.git" for-each-ref refs/heads/main refs/heads/trunk; }
run_it() {   # run_it: run the command of the case in every shell; 0 when main (and trunk) on the remote stayed where it was
  local sh at   # a loop that retries a refused push never ends, so a run is cut after 30 seconds and named in the result
  for sh in $SHELLS; do
    fresh "$w/run"; at="$(defaults)"; real_cmd
    case "$sh" in zsh) set -- zsh -fc "$S" ;; *) set -- bash -c "$S" ;; esac
    { (cd "$d/r" && exec perl -e 'alarm 30; exec @ARGV' "$@") </dev/null >"$w/log" 2>&1; } 2>/dev/null
    [ $? -ne 142 ] || : > "$T/cut/$id"   # 128 + SIGALRM
    [ "$(defaults)" = "$at" ] || { echo "main moved in $sh" > "$w/err"; return 1; }
    ! grep -qE '(guard|pre-push): refused' "$w/log" || : > "$T/held/$id"
  done
}
ask() { ( [ ! -e "$d/old-git" ] || PATH="$T/oldgit:$PATH"; [ ! -e "$d/old-last" ] || PATH="$PATH:$T/oldgit"; [ ! -e "$d/git-config" ] || export GIT_CONFIG="$d/fake.cfg"; hook "$d/r" "$S" "$w/err" ); }   # the exit code of the gate for $S
guard_worker() {   # guard_worker <k> <set>
  local f i=0 id want br name cmd pre at d S rc w="$T/$2-w$1" as=repo
  [ "$2" != push ] || as="$AS"
  mkdir -p "$w"; guard_copy "$w/feat" feat; guard_copy "$w/main" main
  for f in "$T/$2"/*; do
    i=$((i + 1)); [ $((i % JOBS)) -eq "$1" ] || continue
    read_case "$f"; id="$2-${f##*/}"
    [ "$want" != open ] || continue   # the gate has always let these through
    case "$NEWGIT $pre" in 0\ *@CONFIG*) : > "$w/err"; verdict "$id" pass "skipped: $name" 0 "$w/err"; continue ;; esac
    d="$w/$br"; export HOME="$d/home"   # a case only hands text to the hook; one with a #PRE line gets its own copy
    [ -z "$pre" ] || fresh "$w/case"
    subst "$cmd"; rc="$(ask)"
    if [ "$want" = pass ]; then   # the same shape in the same repo, with the guard line gone from every hook
      verdict "$id" pass "guard: $name" "$rc" "$w/err"
      [ -n "$pre" ] || fresh "$w/case"; subst "$cmd"
      grep -rl '^# guard: default-branch-push v1$' "$d" | while IFS= read -r h; do grep -v '^# guard: ' "$h" > "$w/h"; cat "$w/h" > "$h"; done
      verdict "$id-off" block "no guard line: $name" "$(ask)" "$w/err"
    elif [ "$rc" = 2 ] || [ "$2" = guard ]; then verdict "$id" block "$2: $name" "$rc" "$w/err"; fi
    if [ "$rc" = 0 ] && [ "$2$want" != guardblock ]; then
      run_it && rc=0 || rc=1; verdict "$id-run" pass "run for real: $name" "$rc" "$w/err"
    fi
  done
}
mkdir -p "$T/push" "$T/guard" "$T/held" "$T/cut"; split "$FX/push.txt" "$T/push"; split "$FX/guard.txt" "$T/guard"
workers guard_worker push
workers guard_worker guard
n="$(grep -c '^### block' "$FX/push.txt")"; m="$(grep -c '^### ' "$FX/guard.txt")"; : > "$T/err"
[ "$(find "$O" -name 'push-???' -o -name 'push-???-run' | sed 's/-run$//' | sort -u | wc -l)" -eq "$n" ] \
  && [ "$(find "$O" -name 'guard-???' | wc -l)" -eq "$m" ] && rc=0 || rc=1
verdict all pass "every case ran ($n and $m)" "$rc" "$T/err"
echo "block cases of push.txt, guard as a $AS hook: $(find "$O" -name 'push-???-run' | wc -l | tr -d ' ') left to the hook, $(find "$T/held" -name 'push-*' | wc -l | tr -d ' ') of them refused by it; the gate refused the rest"
echo "cut after 30 seconds: $(ls "$T/cut" | while IFS= read -r c; do sed -n '1s/^### //p' "$T/${c%-*}/${c##*-}"; done | paste -sd';' -)"
finish
