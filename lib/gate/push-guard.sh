#!/usr/bin/env bash
# kit-verb: push-guard | may git's own pre-push hook decide on this command instead of the ship-gate
# push-guard.sh -- let git's pre-push hook decide on a push that the ship-gate cannot read from the shell text.
#
# Usage: push-guard.sh judge <repo-root> <cwd> <raw command> <code>
#   <code> is the command without the bodies of its quoted heredocs. Prints one word:
#   none   no default-branch guard is proven for this push, or it is a plain force: the ship-gate refuses what it cannot read
#   text   the command only quotes a push (a search, an echo, an agent message, a commit message)
#   skip   the command runs a push and names a way to skip or swap the hook
#   hook   git's pre-push hook gets the exact refs and decides
#
# Git hands a pre-push hook the exact refs, so the hook needs no shell parsing. Two kinds of guard count, and both are
# read from disk and from git, never from an environment variable:
#   config hook  git 2.54 or later runs the hooks of the config in every repo, whatever core.hooksPath says. One counts
#                when the global or system config registers it for pre-push, it is enabled in the repo, and its command
#                is one script (GUARD_ONLY=1 may stand in front) that holds the guard line
#   repo hook    the pre-push hook that git runs in the repo, when it holds, as a whole line, either
#     # guard: default-branch-push v1         it refuses a push onto the default branch by itself
#     # guard-chain: default-branch-push v1   it runs the shared hook first, and that hook holds the guard line. The
#                                             shared hook is pre-push in repokit.chainedHooksPath of the repo when the
#                                             hook or the repo uses that key, else in the global core.hooksPath
# A script with a guard line must be executable. Example hook: lib/gate/README.md.
set -uo pipefail
HOME="${HOME:-}"
GUARD='# guard: default-branch-push v1'
CHAIN='# guard-chain: default-branch-push v1'
REFS="$(dirname "${BASH_SOURCE[0]}")/push-refs.sh"
PUSH_TXT='(^|[^[:alnum:]_-])git[^[:alnum:]_-](.*[^[:alnum:]_-])?push([^[:alnum:]_-]|$)'

say() { echo "$1"; exit 0; }
lower() { env LC_ALL=C tr 'A-Z' 'a-z'; }
folder() { (cd "$1" 2>/dev/null && pwd -P); }
top() { git -C "$1" rev-parse --show-toplevel 2>/dev/null; }
has_line() { [ -f "$1" ] && [ -x "$1" ] && grep -qxF -- "$2" "$1" 2>/dev/null; }

new_git() {   # new_git <git>: that git runs the hooks of the config
  local v; v="$("$1" version 2>/dev/null)"
  [[ $v =~ ^git\ version\ ([0-9]+)\.([0-9]+) ]] && [ $((BASH_REMATCH[1] * 1000 + BASH_REMATCH[2])) -ge 2054 ]
}
config_hook() {   # config_hook <repo-root>
  local scope name cmd
  [ -z "${GIT_CONFIG+x}${GIT_CONFIG_GLOBAL+x}${GIT_CONFIG_SYSTEM+x}${GIT_CONFIG_COUNT+x}${GIT_CONFIG_PARAMETERS+x}" ] || return 1
  new_git git || return 1
  while IFS=$'\t' read -r scope name; do   # a disabled hook reads "global<TAB>disabled<TAB>name"
    case "$scope $name" in global\ *$'\t'*|system\ *$'\t'*) continue ;; global\ *|system\ *) ;; *) continue ;; esac
    cmd="$(git -C "$1" config --get "hook.$name.command" 2>/dev/null)"; cmd="${cmd#GUARD_ONLY=1 }"
    case "$cmd" in \~/*) cmd="$HOME/${cmd#??}" ;; '$HOME/'*) cmd="$HOME/${cmd#??????}" ;; esac
    case "$cmd" in *[!A-Za-z0-9._/@+-]*) ;; /*) has_line "$cmd" "$GUARD" && return 0 ;; esac   # git hands it to a shell
  done <<< "$(git -C "$1" hook list --show-scope pre-push 2>/dev/null)"
  return 1
}

RELIED=()   # the files that the answer of repo_hook rests on: the hook, the shared hook, the config that names the folder
repo_hook() {   # repo_hook <repo-root>
  local h s
  h="$(git -C "$1" rev-parse --git-path hooks/pre-push 2>/dev/null)" && [ -n "$h" ] || return 1
  case "$h" in /*) ;; *) h="$1/$h" ;; esac   # git reads a relative core.hooksPath from the top of the tree
  RELIED=("$h")
  s="$(git -C "$1" config --show-origin --get core.hooksPath 2>/dev/null)" || s=""
  case "$s" in
    file:/*) s="${s#file:}"; RELIED+=("${s%%$'\t'*}") ;;
    file:*) s="${s#file:}"; RELIED+=("$1/${s%%$'\t'*}") ;;
    ?*) return 1 ;;   # from the environment: nothing on disk to check
  esac
  has_line "$h" "$GUARD" && return 0
  has_line "$h" "$CHAIN" || return 1
  [ -z "${REPOKIT_HOOK_CHAIN:-}${GUARD_CHAIN:-}" ] || return 1   # these tell a hook not to chain
  if grep -qF repokit.chainedHooksPath "$h" || git -C "$1" config --get repokit.chainedHooksPath >/dev/null 2>&1; then
    s="$(git -C "$1" config --local --type=path --get repokit.chainedHooksPath 2>/dev/null)" || return 1
  else s="$(git config --global --type=path --get core.hooksPath 2>/dev/null)" || return 1; fi
  RELIED+=("$s/pre-push")
  case "$s" in /*) has_line "$s/pre-push" "$GUARD" ;; *) return 1 ;; esac
}
resolved() {   # resolved <absolute file>: its path with every symlink followed
  local f="$1" l n=0
  while [ -L "$f" ]; do
    n=$((n + 1)); [ "$n" -le 20 ] || return 1
    l="$(readlink "$f")"; case "$l" in /*) f="$l" ;; *) f="${f%/*}/$l" ;; esac
  done
  l="$(folder "${f%/*}")" && printf '%s/%s' "$l" "${f##*/}"
}
# repo_hook_stays <repo-root> <command without quotes>: a hook that is a file of the work tree changes with the branch,
# and a step could write it. Such a hook counts only when the text holds no such step.
repo_hook_stays() {
  local f t common
  t="$(folder "$1")" && common="$(cd "$1" && folder "$(git rev-parse --git-common-dir 2>/dev/null)")" && [ -n "$common" ] || return 1
  for f in "${RELIED[@]}"; do
    f="$(resolved "$f")" || return 1
    case "$f" in
      "$common"/*) ;;
      "$t"/*)
        [[ ! $2 =~ (^|[^[:alnum:]_-])(switch|checkout|merge|pull|rebase|reset|restore|stash|revert|cherry-pick|am|apply)([^[:alnum:]_-]|$) ]] || return 1
        f="${f#"$t"/}"; case "$2" in *"${f%/*}"*) return 1 ;; esac ;;
    esac
  done
}

# stays_guarded <repo-root> <cwd> <command without quotes>: 0 when the guard holds wherever the push runs. A config hook
# (EVERY=1) holds in every repo that does not switch it off, so each folder of a cd or a -C that is there is asked. A repo
# hook holds in its own repo only, so each of those folders must be written out.
EVERY=0
stays_guarded() {
  local root="$1" cwd="$2" txt="$3" d t i j known
  local -a w dirs=(.)
  read -ra w <<< "$(tr '\n;&|()<>' ';' <<< "$txt" | sed 's/;/ ; /g')"   # the words, with each separator as ;
  for ((i = 0; i < ${#w[@]}; i++)); do
    case "${w[$i]}" in
      -C) dirs+=("${w[$((i + 1))]:-}") ;;
      cd|pushd|popd|chdir)
        j=$((i + 1)); while [[ ${w[$j]:-} == -* ]]; do j=$((j + 1)); done
        d="${w[$j]:-;}"; [ "$d" != ';' ] || d='~'; dirs+=("$d") ;;
    esac
  done
  if [ "$EVERY" = 0 ]; then
    repo_hook_stays "$root" "$txt" || return 1
    [ -z "${CDPATH:-}" ] || [ "${#dirs[@]}" = 1 ] || return 1
  elif [[ $txt =~ (^|[^[:alnum:]_$\{])PATH([^[:alnum:]_]|$)|env[[:space:]]+-P|/git([[:space:]]|$) ]]; then
    # The push may run another git. Those that are known must all be new, and no word may name or hold one that is not known.
    known="$(type -ap git; echo /usr/bin/git)"
    while IFS= read -r d; do [ ! -x "$d" ] || new_git "$d" || return 1; done <<< "$known"
    t="${txt//\$HOME/$HOME}"; t="${t//\$PATH/}"
    [[ ! $t =~ PATH\+?=[^[:space:]]*[\$\`]|[\$\`][^[:space:]]*/git([[:space:]]|$) ]] || return 1
    while IFS= read -r d; do
      d="${d/#\~/$HOME}"; [ "${d##*/}" = git ] && [ -f "$d" ] || d="$d/git"
      [ ! -f "$d" ] || case $'\n'"$known"$'\n' in *$'\n'"$d"$'\n'*) ;; *) return 1 ;; esac
    done <<< "$(tr -s ' \t;&|()<>:=' '\n' <<< "$t" | grep / | sort -u)"
  fi
  for d in "${dirs[@]}"; do
    [ -n "$d" ] || continue
    case "$d" in .) d="$cwd" ;; \~|\~/*) d="$HOME${d#\~}" ;; /*) ;; *) d="$cwd/$d" ;; esac
    if [ "$EVERY" = 1 ]; then
      ! git -C "$d" rev-parse --git-dir >/dev/null 2>&1 || config_hook "$d" || return 1
    elif t="$(top "$d")"; then
      [ "$t" = "$root" ] || { repo_hook "$t" && repo_hook_stays "$t" "$txt"; } || return 1
    else [ "$d" = "$cwd" ] || return 1; fi
  done
}

# off_switch <raw command>: 0 when the text names a way to skip, replace or move the hook. It is read with and without
# quotes, backslashes and line ends. Git config names and macOS file names ignore case, variable names do not.
# --no-veri is the shortest form of --no-verify that git takes. HOME counts where it is set or taken away, not where it is
# only read or named.
off_switch() {
  local t names vars
  t="$(printf '%s\n' "$1"; printf '%s' "$1" | tr -d "\\\\\"'\n")"
  [ -n "$t" ] || return 0
  names='--no-veri|hookspath|hook\.[^[:space:]]*\.(enabled|event|command)|(^|[^a-z0-9-])config[[:space:]]([^;&|]*[[:space:]=])?hook\.[^[:space:]]|-c[[:space:]]*hook\.[^[:space:]]|--git-dir|--work-tree|include\.path|includeif|\.git/|git-path|gitconfig|\.config/git|/pre-push([^a-z0-9-]|$)|xdg_config|send-pack|receive-pack|upload-pack|--exec|--ext-diff|--config-env'
  vars='(^|[^[:alnum:]_])(GIT_(CONFIG|DIR|COMMON_DIR|WORK_TREE|EXEC_PATH|ALLOW)|GUARD_ONLY|GUARD_CHAIN|REPOKIT_HOOK_CHAIN|BASH_ENV|SHELLOPTS|BASHOPTS)|(^|[^[:alnum:]_$])HOME\+?=|(^|[^[:alnum:]_-])(unset|read|export|printf|declare|typeset|local|for|getopts|mapfile|readarray)[[:space:]]([^;&|]*[^[:alnum:]_${])?HOME([^[:alnum:]_]|$)|(^|[^[:alnum:]_-])(env[[:space:]]+(-[^[:space:]]+[[:space:]]+([^-[:space:]][^[:space:]]*[[:space:]]+)?)*-([a-zA-Z0-9]*[iS]|-ignore-env|-split|[[:space:]]|(u|-unset)[[:space:]=]*HOME)|exec[[:space:]]+-[a-z]*c)'
  grep -qE -- "$names" <<< "$(lower <<< "$t")"; [ $? -eq 1 ] || return 0   # found, or grep died
  grep -qE -- "$vars" <<< "$t"; [ $? -ne 1 ]
}

AWAY='(^|[^[:alnum:]_.-])(ssh|sudo|su|doas|docker|podman|kubectl)([[:space:]]|$)'
# force <command without quotes>: 0 when the text holds a plain force: --force, or -f or a + in a step with the word push or
# at the start of a value.
force() {
  grep -qE -- '--force([^a-z-]|$)|=(-[a-z]*f([^a-z]|$)|\+[[:alnum:]$])|push[^;&|]*[[:space:]](-[a-zA-Z]*f[a-zA-Z]*([[:space:]]|$)|\+[^[:space:]])' <<< "$1"
  [ $? -ne 1 ]
}

# runs <command>: prints `text` when every step that holds the text of a push only quotes it, `away` when a push may run on
# another machine or as another user, else `push`. A step that is not known to only read its words counts as a push.
runs() {
  local segs seg words term fr flow=0 first sub has plain i n=0 kind=text
  local -a tok
  segs="$(bash "$REFS" @segments "$1")"
  while IFS=$'\037' read -r seg _ words fr term; do
    [ -n "$words" ] || continue
    n=$((n + 1)); has=0; [[ ! "$seg $fr" =~ $PUSH_TXT ]] || has=1   # the text of a here-string stands with the redirects
    IFS=$'\036' read -ra tok <<< "$words"; i=0
    while [[ ${tok[$i]:-} =~ ^[A-Za-z_][A-Za-z0-9_]*\+?= ]]; do
      [[ ! ${tok[$i]} =~ $PUSH_TXT ]] || kind=push   # GIT_EDITOR="git push" git commit
      i=$((i + 1))
    done
    first="${tok[$i]:-}"; first="${first##*/}"; plain="${words//$'\036'/ }"
    # A step that only reads its words runs no ssh, but a substitution in it may.
    case "$first" in
      echo|printf|cat|grep|rg|head|tail|wc|jq|less|cut|tr|git|gh|orca) case "$plain" in *'$('*|*'`'*|*'<('*|*'>('*) ;; *) plain="" ;; esac ;;
    esac
    [[ ! $plain =~ $AWAY ]] || { echo away; return; }
    # The text of a push flows down a pipe. When it reaches a file or a program, it may be run.
    case "$first" in tail|head|cat|grep|rg|wc|jq|less|cut|tr) ;; *) [ "$flow" = 0 ] || kind=push ;; esac
    [ "$has" = 0 ] || flow=1
    [ "$flow" = 0 ] || [ "$fr" = 0 ] || kind=push
    case "$term" in '|'|'|&') ;; *) flow=0 ;; esac
    case "$first" in
      git)
        sub=""
        for ((i = i + 1; i < ${#tok[@]}; i++)); do
          case "${tok[$i]}" in -C) i=$((i + 1)) ;; --no-pager) ;; -*) [ "$has" = 0 ] || kind=push ;; *) sub="${tok[$i]}"; break ;; esac
        done
        case "$sub" in commit|log|show|diff|grep|tag|notes|stash) ;; push|send-pack|*[!a-z-]*) kind=push ;; *) [ "$has" = 0 ] || kind=push ;; esac ;;
      gh) case "${tok[$((i + 1))]:-} ${tok[$((i + 2))]:-}" in 'pr create'|'pr new') kind=push ;; esac ;;
      orca) [ "$has" = 0 ] || [ "${tok[$((i + 1))]:-}" = orchestration ] || kind=push ;;
      echo|printf|cat|grep|rg) ;;
      *[\$\`\\\(\{]*|git-*|function|alias|eval|source|.|sh|bash|zsh|dash|ksh|fish|xargs|env|parallel) kind=push ;;
      *) [ "$has" = 0 ] || kind=push ;;
    esac
    [ "$has" = 0 ] || case "$seg" in *'$('*|*'`'*|*'<('*|*'>('*) kind=push ;; esac
  done <<< "$segs"
  [ "$n" -gt 0 ] || kind=push
  echo "$kind"
}

judge() {   # judge <repo-root> <cwd> <raw command> <code>
  local kind off=0 txt
  if config_hook "$1"; then EVERY=1; else repo_hook "$1" || say none; fi
  ! off_switch "$3" || off=1
  kind="$(runs "$4")"
  # With a skip word in the call the heredoc bodies are read too: one may go to a program that runs it.
  if [ "$kind$off" = text1 ] && [ "$3" != "$4" ]; then kind="$(runs "$3")"; fi
  case "$kind$off" in text?) say text ;; away?) say none ;; *1) say skip ;; esac
  txt="$(tr -d "\\\\\"'" <<< "$3")"
  ! force "$txt" && stays_guarded "$1" "$2" "$txt" && say hook || say none
}

case "${1:-} $#" in
  'judge 5') [ -n "$2" ] && judge "$2" "$3" "$4" "$5" ;;
  *) echo "usage: push-guard.sh judge <repo-root> <cwd> <raw command> <code>" >&2; exit 2 ;;
esac
