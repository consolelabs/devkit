#!/usr/bin/env bash
# test-ship-gate-push-guard.sh -- a repo whose git pre-push hook holds the guard line (lib/gate/push-guard.sh).
#
# 1. Every `block` case of push.txt, with the guard installed. The ship-gate reads the text; a command it lets through
#    is run for real, in bash and in zsh, against a bare repo. Either way main on the remote must not move.
# 2. tests/fixtures/ship-gate-bypasses/guard.txt: the everyday shapes pass, are run for real and leave main alone; the
#    shapes that could switch the hook off are refused.
# 3. Negative control: without the guard line, every everyday shape is refused.
# The hook under test is the example in lib/gate/README.md, so the example is tested too.
#
# guard.txt has the format of push.txt. Also: @W is a folder in /tmp, @N the case number, and in a #PRE line
# `@GUARD <dir>` and `@CHAIN <dir>` write a pre-push hook there and `@GLOBAL` installs the shared hook.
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

awk '/^```bash pre-push$/ { on = 1; next } /^```$/ { on = 0 } on' "$HERE/lib/gate/README.md" > "$T/hook-guard"
printf '#!/usr/bin/env bash\n# guard-chain: default-branch-push v1\nd="$(git config --type=path repokit."chainedHooksPath" || echo "$HOME/hooks")"; "$d/pre-push" "$@" || exit 1\n' > "$T/hook-chain"
put() { printf '#!/bin/sh\nmkdir -p "$1" && cp "%s" "$1/pre-push" && chmod +x "$1/pre-push"\n' "$T/hook-$1" > "$T/bin/put-$1"; chmod +x "$T/bin/put-$1"; }
put guard; put chain
for r in r other; do "$T/bin/put-guard" "$B/$r/.git/hooks"; done

subst() {   # subst <text>: sets S to the text with the placeholders of this case filled in
  S="${1//@D/$d}"; S="${S//@W/$W}"; S="${S//@N/$id}"; S="${S//@GUARD/put-guard}"; S="${S//@CHAIN/put-chain}"
  S="${S//@GLOBAL/put-guard \"\$HOME/hooks\"; git config --global core.hooksPath \"\$HOME/hooks\"}"
}
fresh() {   # fresh <dir>: a copy of the template with its own HOME, after the #PRE line of the case
  d="$1"; rm -rf "$d"; push_copy "$d" "$br"; mkdir -p "$d/home"; export HOME="$d/home"
  [ -z "$pre" ] || { subst "$pre"; (cd "$d/r" && bash -c "$S") >/dev/null 2>&1; }
}
run_it() {   # run_it: run the command of the case in every shell; 0 when main on the remote stayed where it was
  local sh at
  for sh in $SHELLS; do
    fresh "$w/run"; at="$(git -C "$d/o.git" rev-parse main)"; subst "$cmd"
    case "$sh" in zsh) set -- zsh -fc "$S" ;; *) set -- bash -c "$S" ;; esac
    (cd "$d/r" && "$@") </dev/null >"$w/log" 2>&1
    [ "$(git -C "$d/o.git" rev-parse main)" = "$at" ] || { echo "main moved in $sh" > "$w/err"; return 1; }
    ! grep -q 'guard: refused' "$w/log" || : > "$T/held/$id"
  done
}
guard_worker() {   # guard_worker <k> <set>
  local f i=0 id want br name cmd pre at d rc S w="$T/g$1"
  mkdir -p "$w/home"; push_copy "$w/feat" feat; push_copy "$w/main" main
  for f in "$T/$2"/*; do
    i=$((i + 1)); [ $((i % JOBS)) -eq "$1" ] || continue
    read_case "$f"; id="$2-${f##*/}"
    [ "$want" != open ] || continue   # the gate has always let these through
    d="$w/$br"; export HOME="$w/home"   # a case only hands text to the hook; one with a #PRE line gets its own copy
    [ -z "$pre" ] || fresh "$w/case"
    subst "$cmd"; rc="$(hook "$d/r" "$S" "$w/err")"
    if [ "$want" = pass ]; then   # the same shape in the same repo, with the guard line gone from every hook
      verdict "$id" pass "guard: $name" "$rc" "$w/err"
      [ -n "$pre" ] || fresh "$w/case"; subst "$cmd"
      grep -rl '^# guard: default-branch-push v1$' "$d" | while IFS= read -r h; do grep -v '^# guard: ' "$h" > "$w/h"; cat "$w/h" > "$h"; done
      verdict "$id-off" block "no guard line: $name" "$(hook "$d/r" "$S" "$w/err")" "$w/err"
    elif [ "$rc" = 2 ] || [ "$2" = guard ]; then verdict "$id" block "$2: $name" "$rc" "$w/err"; fi
    if [ "$rc" = 0 ] && [ "$2$want" != guardblock ]; then
      run_it && rc=0 || rc=1; verdict "$id-run" pass "run for real: $name" "$rc" "$w/err"
    fi
  done
}
mkdir -p "$T/push" "$T/guard" "$T/held"; split "$FX/push.txt" "$T/push"; split "$FX/guard.txt" "$T/guard"
workers guard_worker push
workers guard_worker guard
n="$(grep -c '^### block' "$FX/push.txt")"; m="$(grep -c '^### ' "$FX/guard.txt")"; : > "$T/err"
[ "$(find "$O" -name 'push-???' -o -name 'push-???-run' | sed 's/-run$//' | sort -u | wc -l)" -eq "$n" ] \
  && [ "$(find "$O" -name 'guard-???' | wc -l)" -eq "$m" ] && rc=0 || rc=1
verdict all pass "every case ran ($n and $m)" "$rc" "$T/err"
echo "block cases of push.txt: $(find "$O" -name 'push-???-run' | wc -l | tr -d ' ') left to the hook, $(find "$T/held" -name 'push-*' | wc -l | tr -d ' ') of them refused by it; the gate refused the rest"
finish
