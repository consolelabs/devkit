#!/usr/bin/env bash
# kit-verb: push-guard | does git's own pre-push hook guard the default branch of a repo, and may it judge this command
# push-guard.sh -- let a push through on the word of git's pre-push hook instead of on a reading of the shell text.
#
# Usage: push-guard.sh active <repo-root>                      exit 0 when the pre-push hook git runs there is guarded
#        push-guard.sh covers <repo-root> <cwd> <raw command>  exit 0 when that hook may judge the command; the @@SEG
#                                                              lines of push-refs.sh arrive on stdin
#
# Git hands a pre-push hook the exact refs, so the hook needs no shell parsing. It is guarded when it is executable and
# holds, as a whole line, either
#   # guard: default-branch-push v1         it refuses a push onto the default branch by itself
#   # guard-chain: default-branch-push v1   it runs the shared hook first, and that hook holds the guard line. The
#                                           shared hook is pre-push in repokit.chainedHooksPath of the repo when the hook
#                                           or the repo uses that key, else in the global core.hooksPath
# With no such line the ship-gate refuses what it cannot read, as before. Example hook: lib/gate/README.md.
#
# `covers` is a list of plain steps, not a parser: a call passes when every step is on the list, so nothing in it can
# skip, swap or move the hook, or run a program the gate cannot see. To close a gap, take a shape off the list.
#   steps    git (with -C or --no-pager) push commit add status log diff show fetch rev-parse rev-list merge-base
#            ls-remote ls-files branch merge switch checkout; gh pr and gh run verbs that only read, open or edit; cd;
#            echo cat head tail grep cut tr wc ls pwd true sleep (no printf: its -v and %n set a variable)
#   target   one repo: the working directory, one literal `cd <dir>` as the first step, or one literal `git -C <dir>`
#            on every push
#   refused  a variable or substitution (but $? or the pipe status in an echo, and a "$(cat <<'EOF' ..)" text in a
#            commit or a PR), VAR=value, a group, a subshell, a brace, a file redirect outside /tmp
set -uo pipefail
HOME="${HOME:-}"
GUARD='# guard: default-branch-push v1'
CHAIN='# guard-chain: default-branch-push v1'

no() { [ -z "${DWARVES_KIT_DEBUG:-}" ] || echo "push-guard: $*" >&2; exit 1; }
lower() { env LC_ALL=C tr 'A-Z' 'a-z'; }
folder() { (cd "$1" 2>/dev/null && pwd -P); }

# hook_file <root>: the pre-push hook git runs there. Git reads a relative core.hooksPath from the top of the tree.
hook_file() {
  local h; h="$(git -C "$1" rev-parse --git-path hooks/pre-push 2>/dev/null)" && [ -n "$h" ] || return 1
  case "$h" in /*) ;; *) h="$1/$h" ;; esac
  printf '%s' "$h"
}
has_line() { [ -f "$1" ] && [ -x "$1" ] && grep -qxF -- "$2" "$1" 2>/dev/null; }
RELIED=()   # every file the answer rests on: the hook, the shared hook, the config file that names the hooks folder
active() {
  local h s
  h="$(hook_file "$1")" || return 1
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

# off_switch <raw command>: 0 when the text names a way to skip, replace or move the hook. It is read with and without
# quotes, backslashes and line ends, and in lower case: git config names and macOS file names ignore case.
# --no-veri is the shortest form of --no-verify that git takes.
off_switch() {
  local t
  t="$({ printf '%s\n' "$1"; printf '%s' "$1" | tr -d "\\\\\"'\n"; } | lower)"
  [ -n "$t" ] || return 0
  grep -qE -- '--no-veri|hookspath|repokit_hook_chain|guard_chain|(^|[^a-z0-9])git_|home=|xdg_config|send-pack|receive-pack|upload-pack|--exec|--ext-diff|--config-env|\.git/|gitconfig' <<< "$t"
  [ $? -ne 1 ]   # found, or grep died
}

# What the steps of the call add up to.
DIR=""; CDS=0; PUSHES=0; PUSHDIR=""; MOVES=0; FILES=()

git_step() {   # git_step <words after git>
  local d="" sub f
  while :; do
    case "${1:-}" in
      --no-pager) shift ;;
      -C) [ -z "$d" ] && [ -n "${2:-}" ] || no "-C twice, or with no path"; d="$2"; shift 2 ;;
      *) break ;;
    esac
  done
  sub="${1:-}"; [ "$#" -eq 0 ] || shift
  case "$sub" in
    push)
      [ "$CDS" = 0 ] || [ -z "$d" ] || no "cd and -C"
      [ "$PUSHES" = 0 ] || [ "$d" = "$PUSHDIR" ] || no "two push targets"
      PUSHES=$((PUSHES + 1)); PUSHDIR="$d"; [ -z "$d" ] || DIR="$d" ;;
    switch|checkout) MOVES=1 ;;
    merge)
      MOVES=1
      for f in "$@"; do
        case "$f" in --no-edit|--ff|--ff-only|--no-ff|--squash|--no-commit|--abort|-q|--quiet|-m) ;; -*) no "git merge $f" ;; esac
      done ;;
    commit|add|status|log|diff|show|fetch|rev-parse|rev-list|merge-base|ls-remote|ls-files|branch) ;;
    *) no "git $sub" ;;
  esac
  # An option that runs a program or writes a file, in any short form git takes, or a remote that is a command.
  for f in "$@"; do
    case "$f" in --exe*|--ext|--ext-*|--upl*|--rece*|--ou*) no "git $sub $f" ;; esac
    case "$sub $f" in push\ *::*|fetch\ *::*|ls-remote\ *::*) no "a transport helper" ;; esac
  done
}
step() {   # step <number> <mask> <separator> <words...>
  local n="$1" mask="$2" sep="$3" w="${4:-}"; shift 4 || no "an empty step"
  case "$w" in
    echo|cat|head|tail|grep|cut|tr|wc|ls|pwd|true|sleep) ;;
    cd)
      [ "$n" = 1 ] && [ "$#" = 1 ] || no "cd is not the first step, or not one path"
      case "$sep" in '&&'|';'|nl) ;; *) no "cd in a pipe, in the background or before ||" ;; esac
      DIR="$1"; CDS=1
      case "$mask" in *'~/'*) [ -n "$HOME" ] || no "no home"; DIR="${1/#\~/$HOME}" ;; esac ;;
    gh)
      case "${1:-} ${2:-}" in
        'pr create'|'pr new'|'pr view'|'pr list'|'pr checks'|'pr status'|'pr comment'|'pr edit'|'pr ready'|'run list'|'run view'|'run watch') ;;
        *) no "gh ${1:-} ${2:-}" ;;
      esac ;;
    git) git_step "$@" ;;
    *) no "'$w' is not on the list" ;;
  esac
}

covers() {
  local root="$1" cwd="$2" raw="$3" n=0 line text mask words files sep top common f d dirs=""
  local -a tok more
  active "$root" || no "the pre-push hook is not guarded"
  f="$(printf '%s' "$raw" | env LC_ALL=C tr -d '\n\t\040-\176\200-\377' | od -An -c)" && [ -z "$f" ] || no "a control character"
  ! off_switch "$raw" || no "the text names a way to switch the hook off"
  while IFS= read -r line; do
    case "$line" in '@@SEG'$'\037'*) ;; *) continue ;; esac
    IFS=$'\037' read -r _ text mask words files sep <<< "$line"
    n=$((n + 1)); IFS=$'\036' read -ra tok <<< "$words"
    case "${tok[0]:-} ${tok[1]:-}" in
      echo\ *)
        text="$(sed -E 's/\$(\?|\{(PIPESTATUS|pipestatus)\[[0-9]\]\})/_/g' <<< "$text")"
        mask="$(sed -E 's/\$\{(PIPESTATUS|pipestatus)\[[0-9]\]\}/_/g' <<< "$mask")" ;;
      gh\ *|'git commit') text="$(sed -E 's/"\$\(cat *\)"/"_"/g' <<< "$text")" ;;   # the text of a quoted heredoc
    esac
    [ -n "$text" ] && [ -n "$mask" ] || no "an unreadable step"
    case "$text" in *'$'*|*'`'*) no "a variable or a substitution" ;; esac
    case "$mask" in *[\(\)\{\}]*|*'<<'*) no "a group, a brace or a heredoc" ;; esac
    if [ "$files" != 0 ]; then IFS=$'\036' read -ra more <<< "$files"; FILES+=("${more[@]}"); fi
    step "$n" "$mask" "$sep" ${tok[@]+"${tok[@]}"}
  done
  [ "$n" -gt 0 ] || no "no steps"
  # The push runs in the repo that the gate looked at.
  case "$DIR" in
    '') DIR="$cwd" ;;
    [-=+~]*|*[*?[]*) no "'$DIR' is not a literal path" ;;
    /*) ;;
    *) [ -z "${CDPATH:-}" ] || no "CDPATH is set"; DIR="$cwd/$DIR" ;;
  esac
  top="$(git -C "$DIR" rev-parse --show-toplevel 2>/dev/null)" && [ "$top" = "$root" ] || no "'$DIR' is not in $root"
  top="$(folder "$root")" && common="$(cd "$root" && folder "$(git rev-parse --git-common-dir 2>/dev/null)")" && [ -n "$common" ] || no "the git folder cannot be read"
  # A hook that is a file of the work tree changes with the branch, and a write could reach it.
  for f in "${RELIED[@]}"; do
    f="$(resolved "$f")" || no "the hook path cannot be read"
    dirs="$dirs${f%/*}/"$'\n'
    case "$f" in
      "$common"/*) ;;
      "$top"/*) [ "$MOVES${#FILES[@]}" = 00 ] || no "the call can change a hook that is in the work tree" ;;
    esac
  done
  # A redirect may touch a plain file under /tmp that is outside this repo and outside any git or hooks folder.
  for f in ${FILES[@]+"${FILES[@]}"}; do
    f="${f#[<>]}"
    [[ $f =~ ^(/private)?/tmp/[A-Za-z0-9._/@+-]+$ ]] || no "a redirect to $f"
    d="$(lower <<< "$f")" && [ -n "$d" ] || no "a redirect to $f"
    case "$d" in *..*|*.git*|*hooks*|*config*) no "a redirect to $f" ;; esac
    [ ! -L "$f" ] && d="$(folder "${f%/*}")" || no "a redirect to $f"
    case $'\n'"$dirs" in *$'\n'"$d/"$'\n'*) no "a redirect beside the hook" ;; esac
    case "$d/" in "$top"/*|"$common"/*) no "a redirect into the repo" ;; /tmp/*|/private/tmp/*) ;; *) no "a redirect to $f" ;; esac
  done
}

case "${1:-} $#" in
  'active 2') [ -n "$2" ] && active "$2" ;;
  'covers 4') [ -n "$2" ] && covers "$2" "$3" "$4" ;;
  *) echo "usage: push-guard.sh active <repo-root> | covers <repo-root> <cwd> <raw command>" >&2; exit 2 ;;
esac
