#!/usr/bin/env bash
# kit-verb: push-refs | names where each push in a shell command lands, and refuses only what could reach a default branch, used by the ship-gate
# push-refs.sh -- which refs does a shell command push? The ship-gate's parser.
#
# Usage: push-refs.sh <repo-root> <command> <current-branch> <default-branch-name> [<cwd>]
#
# The rule: a push is refused only when it could land on a default branch. A push to a branch the
# parser can name is answered, whatever stands beside it in the same call (cd, an env prefix, a
# redirect, a pipe, a commit, a wrapper). A destination it cannot read is refused, because it could
# be the default branch. A command that holds no push is answered @@NONE.
#
# It is a best-effort reader of a shell string from a PreToolUse hook. A native git pre-push hook
# receives the exact refs on stdin; server-side branch protection is the backstop.
#
# Output, one line per fact (the exit code is always 0):
#   @@NONE                             the command holds no push, PR create or PR merge
#   @@REF <commit-sha> <branch-name>   one resolved ref the command would push
#   @@UNSEEN <branch-name>             a push to a branch that is not a default branch, whose commit cannot be read
#                                      yet (made earlier in the same call, another repo, a ref that does not resolve)
#   @@DEFAULT-PUSH <branch> <remote>   a git push lands on a default branch (the ship-gate refuses it)
#   @@DEFAULT                          gh pr create names a default branch as its head
#   @@FORCE                            a plain force push: --force, -f or a +refspec
#   @@DELETE <branch> <remote>         a push deletes one remote branch (sends no commit)
#   @@MERGE <pr|-> <repo|->            gh pr merge: the PR number, URL or branch, `-` for the current branch
#   @@BLOCK <reason>                   the push could reach a default branch, or runs a program in git's place
# Every line starts with @@ and a ref name appears only after a marker word, so a branch called
# DEFAULT or FORCE cannot be mistaken for a marker when the caller matches the line start.
# No output at all means the parser died; the ship-gate refuses that ("no answer").
#
# A default branch is main, master, production, <default-branch-name>, or the branch the target
# remote's HEAD names. A push with no refspec is resolved the way git resolves it:
# remote.<remote>.push when set, else push.default (simple and current push the current branch,
# upstream pushes to branch.<cur>.merge, matching also counts every local default branch).
#
# A push from a throwaway repo in a temp directory to a remote in a temp directory is never refused
# (scratch-repo.sh): a test fixture's main is nobody's default branch.
#
# How a command is read:
#   - It is split at unquoted separators and ( ) groups. `cd`, `git -C`, checkout, switch and
#     `branch -m` move the directory and the current branch that later steps see.
#     A cd is taken to succeed.
#   - NAME=value, export and `for NAME in a b` give a variable its values; every value is tried. One set
#     inside an if, a loop, a group, a pipe or after && may be unset later, so the empty value is tried too.
#     `$(git branch --show-current)` is the current branch. Any other value is unknown: it is refused
#     only where it could spell a default branch (`$B` could, `feat/$B` could not).
#   - A body in $( ), backticks or <( ), and the string of `bash -c`, `eval` or `ssh`, is read as a command.
#   - Text that runs nothing (echo, grep, a commit message, `orca orchestration`) is data, unless it is
#     piped into a shell. Push text handed to any other program is refused only when it names a default branch.
# Refused beside any push: --all, --mirror, --prune, an unknown option, an option or transport that
# runs a program, and an earlier step that can re-point a push (git config on remote, branch, push, url,
# alias, include or hook keys, a write into .git or a git config file, GIT_CONFIG*, GIT_DIR, HOME).
set -uo pipefail
root="${1:-}"; cmd="${2:-}"; cur="${3:-HEAD}"; defname="${4:-}"; cwd="${5:-$root}"
root0="$root"; cur0="${PUSH_REFS_CUR0-$cur}"; depth="${PUSH_REFS_DEPTH:-0}"
US=$'\037'; RS=$'\036'; NLC=$'\035'; UNK=$'\001'   # UNK stands for text the parser cannot read

# shellcheck source=lib/gate/scratch-repo.sh
source "${BASH_SOURCE[0]%/*}/scratch-repo.sh" 2>/dev/null || scratch_push() { return 1; }

pend=""   # the first refusal; held until the default-branch pass has run, which is reported first
pblock() { [ -n "$pend" ] || pend="$*"; }
gcfg() { git -C "$root" config --get "$1" 2>/dev/null || true; }

# The remote a push with no remote argument goes to, the order git reads it in.
push_remote() {
  local r
  r="$(gcfg "branch.$cur.pushRemote")"; [ -n "$r" ] || r="$(gcfg remote.pushDefault)"
  [ -n "$r" ] || r="$(gcfg "branch.$cur.remote")"
  printf '%s' "${r:-origin}"
}

# The branch <remote>/HEAD names, empty when it cannot be read.
remote_head() {
  local h; h="$(git -C "$root" symbolic-ref -q --short "refs/remotes/$1/HEAD" 2>/dev/null || true)"
  [ -n "$h" ] && printf '%s' "${h#"$1"/}"
}

# implicit_specs <remote> <push.default override>: the refspecs a push without one uses, one per line.
implicit_specs() {
  local r="$1" conf up b
  conf="$(git -C "$root" config --get-all "remote.$r.push" 2>/dev/null || true)"
  if [ -n "$conf" ]; then printf '%s\n' "$conf"; return; fi
  up="$(gcfg "branch.$cur.merge")"; up="${up#refs/heads/}"
  case "${2:-$(gcfg push.default)}" in
    nothing) ;;
    upstream|tracking) if [ "$cur" = HEAD ]; then printf 'HEAD\n'; else printf 'HEAD:%s\n' "${up:-$cur}"; fi ;;
    matching)
      printf 'HEAD\n'
      for b in main master production "$defname" "$(remote_head "$r")"; do
        [ -n "$b" ] && git -C "$root" show-ref --verify -q "refs/heads/$b" 2>/dev/null && printf '%s:%s\n' "$b" "$b"
      done ;;
    *) printf 'HEAD\n' ;;   # simple (git's default) and current push the branch of the same name
  esac
}

# split_segments: the command on stdin -> one line per segment, five \037-separated fields:
#   masked    the text with every quoted or escaped character blanked to `_`
#   words     the shell words with their quotes removed, joined by \036
#   targets   the files it redirects to or from, joined by \036 (an fd copy and /dev/null are not files)
#   bodies    the body of each $( ), backtick pair and <( ) in it, joined by \036, newlines as \035
#   sep       the separator after it: ; nl | || |& & && ( ) or end
# It splits at unquoted separators and at ( ) that group commands, drops comments, and flattens newlines
# inside quotes to spaces. A quote or substitution it cannot close prints the single line @@UNPARSED.
split_segments() {
  awk '
    function bad() { print "@@UNPARSED"; failed = 1; exit }
    function addw() {
      if (inw && rd) { if (wd != "/dev/null") tgt = tgt (tgt == "" ? "" : "\036") wd; rd = 0 }
      else if (inw) words = words (nw++ ? "\036" : "") wd
      wd = ""; inw = 0
    }
    function emit(t) {
      addw()
      if (msk ~ /[^ \t]/ || t == "(" || t == ")") out = out msk "\037" words "\037" tgt "\037" bod "\037" t "\n"
      msk = words = tgt = bod = ""; nw = 0; rd = 0
    }
    function flat(x) { gsub(/[\n\036\037]/, " ", x); return x }
    function blank(x) { gsub(/./, "_", x); return x }
    function body(x) { gsub(/[\036\037]/, " ", x); gsub(/\n/, "\035", x); bod = bod (bod == "" ? "" : "\036") x }
    function quoted(x) { msk = msk blank(x) "_"; wd = wd x; inw = 1 }
    function close1(j, esc,   d) {   # index of the closing single quote from j, 0 if none
      for (; j <= n; j++) { d = substr(s, j, 1); if (esc && d == "\\") { j++; continue }; if (d == "\047") return j }
      return 0
    }
    function closet(j,   d) {   # the closing backtick
      for (; j <= n; j++) { d = substr(s, j, 1); if (d == "\\") { j++; continue }; if (d == "`") return j }
      return 0
    }
    # close2: the closing double quote. With rec set it records each substitution body on the way.
    function close2(j, rec,   d, e) {
      for (; j <= n; j++) {
        d = substr(s, j, 1)
        if (d == "\\") { j++; continue }
        if (d == "\"") return j
        if (d == "$" && substr(s, j + 1, 1) == "(") { e = closep(j + 2); if (!e) return 0; if (rec) body(substr(s, j + 2, e - j - 2)); j = e }
        else if (d == "`") { e = closet(j + 1); if (!e) return 0; if (rec) body(substr(s, j + 1, e - j - 1)); j = e }
      }
      return 0
    }
    function closep(j,   d, k) {   # the ) that closes a $( whose body starts at j
      k = 0
      for (; j <= n; j++) {
        d = substr(s, j, 1)
        if (d == "\\") { j++; continue }
        if (d == "\047") { j = close1(j + 1, 0); if (!j) return 0; continue }
        if (d == "\"") { j = close2(j + 1, 0); if (!j) return 0; continue }
        if (d == "(") k++
        if (d == ")") { if (!k) return j; k-- }
      }
      return 0
    }
    function take(j, b,   w) {   # s[i..j] is a substitution with body b: it stays in the word as text
      body(b); w = flat(substr(s, i, j - i + 1)); msk = msk "$" blank(w); wd = wd w; inw = 1; i = j + 1
    }
    { s = (NR == 1 ? $0 : s "\n" $0) }
    END {
      n = length(s); i = 1; nw = 0; inw = 0; rd = 0
      while (i <= n) {
        c = substr(s, i, 1); nx = substr(s, i + 1, 1)
        if (c == "\\") { if (nx != "\n") { msk = msk "__"; wd = wd nx; inw = 1 }; i += 2; continue }
        if (c == "\047" || (c == "$" && nx == "\047")) {
          q = (c == "$"); j = close1(i + 1 + q, q); if (!j) bad()
          quoted(flat(substr(s, i + 1 + q, j - i - 1 - q))); i = j + 1; continue
        }
        if (c == "\"") {
          j = close2(i + 1, 1); if (!j) bad()
          b = flat(substr(s, i + 1, j - i - 1)); gsub(/\\"/, "\"", b); quoted(b); i = j + 1; continue
        }
        if ((c == "$" || c == "<" || c == ">") && nx == "(") { j = closep(i + 2); if (!j) bad(); take(j, substr(s, i + 2, j - i - 2)); continue }
        if (c == "`") { j = closet(i + 1); if (!j) bad(); take(j, substr(s, i + 1, j - i - 1)); continue }
        if (c == "#" && !inw) { while (i <= n && substr(s, i, 1) != "\n") i++; continue }
        if (c == "(" || c == ")") { emit(c); i++; continue }
        if (c == "\n") { emit("nl"); i++; continue }
        if (c == ";") { emit(";"); i++; continue }
        if (c == "|") { emit((nx == "|" || nx == "&") ? c nx : c); i++; if (nx == "|" || nx == "&") i++; continue }
        if (c == "&" && nx != ">") { emit(nx == "&" ? "&&" : "&"); i++; if (nx == "&") i++; continue }
        both = 0
        if (c == "&") { addw(); i++; c = ">"; nx = substr(s, i + 1, 1); both = 1 }   # &> redirects stdout and stderr
        if (c == "<" && nx == "<") { addw(); msk = msk "<<"; i += 2; continue }       # a heredoc opener: its delimiter stays a word
        if (c == ">" || c == "<") {
          if (inw && !rd && wd ~ /^[0-9]+$/) { wd = ""; inw = 0 } else addw()         # N>file: the digits are the fd
          i++
          if ((c == ">" && (nx == ">" || nx == "|")) || (c == "<" && nx == ">")) i++
          else if (nx == "&" && !both) { i++; if (match(substr(s, i), /^[0-9]*-?/) && RLENGTH > 0) { i += RLENGTH; msk = msk " "; continue } }
          while (substr(s, i, 1) ~ /[ \t]/) i++
          if (i > n || substr(s, i, 1) ~ /[\n;&|]/) bad()
          msk = msk " "; rd = 1; continue
        }
        if (c == " " || c == "\t") { addw(); msk = msk c; i++; continue }
        msk = msk c; wd = wd c; inw = 1; i++
      }
      if (!failed) { emit("end"); printf "%s", out }
    }'
}

# `git push`, `gh pr create` or `gh pr merge` somewhere in a text, quoted or not.
PUSH_TXT='(^|[^[:alnum:]_-])(git[^[:alnum:]_-](.*[^[:alnum:]_-])?push|gh[^[:alnum:]_-](.*[^[:alnum:]_-])?pr[^[:alnum:]_-](.*[^[:alnum:]_-])?(create|new|merge))([^[:alnum:]_-]|$)'
has_push() { [[ $1 =~ $PUSH_TXT ]]; }

# names_default <text>: push text whose refspec is a default branch. Only for text the parser cannot read
# as a command: an argument of an unknown program, or a line with a quote it cannot close.
re_esc() { printf '%s' "$1" | sed 's/[].[*^$+?(){}|\\]/\\&/g'; }
names_default() {
  local d="main|master|production" h gap="['\",[:space:]]+" opts prose ref
  h="$(remote_head origin)"
  [ -z "$defname" ] || d="$d|$(re_esc "$defname")"; [ -z "$h" ] || d="$d|$(re_esc "$h")"
  opts="push(${gap}-[^[:space:]]+)*$gap"
  # The word after push is the remote, so prose ("git push to main") is not a command.
  prose="$opts(to|on|onto|into|the|from|a|is|of|and|or|in)[[:space:]]"
  ref="${opts}[^[:space:];&|]+${gap}(-[^[:space:]]+[[:space:]]+)*[+]?([^[:space:]]*:)?(refs/heads/|heads/)?($d)([^[:alnum:]_./-]|\$)"
  [[ $1 =~ $prose ]] && return 1
  [[ $1 =~ $ref ]]
}
opaque() { has_push "$1" && names_default "$1" && pblock "push text handed to '$2' names a default branch"; return 0; }

# ctx: the open blocks (if, loop, group, subshell) around the current step, as /1/4/. A value set in a block
# that is closed by now may never have been set.
ctx="${PUSH_REFS_CTX:-/}"; nctx=0
chain=0; chained=0   # the && || list the current step is in, and whether a step before it in the list can skip it
open_block() { nctx=$((nctx + 1)); ctx="$ctx$depth.$nctx/"; }
close_block() { [ "$ctx" = / ] || { ctx="${ctx%/}"; ctx="${ctx%/*}/"; }; }

# vars: "NAME US value US ctx" lines, every value a name was given; UNK for a value the parser cannot read.
vars="${PUSH_REFS_VARS:-}"
setvar() {
  local c="$ctx"; [ "$chained" = 0 ] || c="${ctx}c$chain/"
  vars="$vars$1$US$2$US${vctx:-$c}"$'\n'
}
# getvar <name>: its readings, one per line. Fails when the command never sets it.
getvar() {
  case "$1" in _|IFS|PWD|OLDPWD|HOME|CDPATH|RANDOM|SRANDOM|SECONDS|LINENO|UID|EUID|PPID|BASH*|ZSH*|FUNCNAME|EPOCH*|status|pipestatus|argv|path|options) return 1 ;; esac
  awk -F"$US" -v n="$1" -v c="${ctx}c$chain/" '$1 == n { if ($2 == "") e = 1; else v = v $2 "\n"; f = 1; if (index(c, $3) == 1) set = 1 }
    END { if (e || (f && !set)) print ""; printf "%s", v; exit !f }' <<< "$vars"
}
# forget_vars: a sourced file or an eval may have set any name again.
forget_vars() { local v; while IFS= read -r v; do [ -z "$v" ] || setvar "$v" "$UNK"; done <<< "$(awk -F"$US" '!s[$1]++ { print $1 }' <<< "$vars")"; }
CURB_RE='^[[:space:]]*git[[:space:]]+(branch[[:space:]]+--show-current|rev-parse[[:space:]]+--abbrev-ref[[:space:]]+(HEAD|@)|symbolic-ref[[:space:]]+(-q[[:space:]]+)?--short[[:space:]]+(-q[[:space:]]+)?HEAD)[[:space:]]*(2>/dev/null)?[[:space:]]*$'
SUB_RE='\$\(([^()]*)\)|`([^`]*)`'
VAR_RE='\$\{([A-Za-z_][A-Za-z0-9_]*)\}|\$([A-Za-z_][A-Za-z0-9_]*)'
# expand <word>: every reading of a word, one per line.
expand() {
  local todo="$1" next w m r v n=0
  while [ "$n" -lt 8 ]; do
    case "$todo" in *'$'*|*'`'*) ;; *) break ;; esac
    n=$((n + 1)); next=""
    while IFS= read -r w; do
      if [[ $w =~ $SUB_RE ]]; then
        m="${BASH_REMATCH[0]}"; r="${BASH_REMATCH[1]}${BASH_REMATCH[2]}"
        if [[ $r =~ $CURB_RE ]] && [ "$cur" != HEAD ]; then r="$cur"; else r="$UNK"; fi
        next="$next${w%%"$m"*}$r${w#*"$m"}"$'\n'
      elif [[ $w =~ $VAR_RE ]]; then
        m="${BASH_REMATCH[0]}"; r="${BASH_REMATCH[1]}${BASH_REMATCH[2]}"
        v="$(getvar "$r")" || v="$UNK"
        while IFS= read -r r; do next="$next${w%%"$m"*}$r${w#*"$m"}"$'\n'; done <<< "$v"
      else
        case "$w" in *'$'*|*'`'*) w="${w%%[\$\`]*}$UNK" ;; esac
        next="$next$w"$'\n'
      fi
    done <<< "$todo"
    todo="$(printf '%s' "$next" | sort -u)"
  done
  [ "$n" -lt 8 ] || todo="$UNK"
  printf '%s\n' "$todo"
}
expand1() { local e; e="$(expand "$1")"; case "$e" in *$'\n'*) e="$UNK" ;; esac; printf '%s' "$e"; }   # one reading, else unknown

is_default() {   # is_default <branch> <remote>
  case "$1" in main|master|production) return 0 ;; esac
  [ -n "$defname" ] && [ "$1" = "$defname" ] && return 0
  [ -n "$1" ] && [ "$1" = "$(remote_head "$2")" ]
}
# could_be_default <branch> <remote>: <branch> holds an unreadable part or a glob, and the text before it is
# the start of a default branch name.
could_be_default() {
  local lit="${1%%["$UNK"*?[{]*}" b
  [ "$lit" != "$1" ] || return 1
  local full="refs/heads/"; case "$full" in "$lit"*) return 0 ;; esac
  lit="${lit#refs/heads/}"; lit="${lit#heads/}"
  for b in main master production "$defname" "$(remote_head "$2")"; do
    [ -n "$b" ] && case "$b" in "$lit"*) return 0 ;; esac
  done
  return 1
}

# cfg_risky <key>: a git config key that can re-point a push, or run a program in its place.
cfg_risky() {
  case "$(printf '%s' "$1" | tr 'A-Z' 'a-z')" in
    remote.*.url|remote.*.fetch|push.autosetupremote) return 1 ;;
    remote.*|branch.*|push.*|url.*|alias.*|include.*|includeif.*|receive.*|core.hookspath|core.sshcommand|core.gitproxy|core.worktree|*'$'*|*'`'*) return 0 ;;
  esac
  return 1
}

specs=""      # "remote US branch US late US root US refspec" lines, one per pushed ref
extra=""      # marker lines from nested commands and gh pr merge
heads=""      # "branch US late US root US head" lines from gh pr create
force=0; sawship=0
late="${PUSH_REFS_LATE:-0}"   # an earlier step makes commits: the commit a later push sends does not exist yet
tamper="${PUSH_REFS_TAMPER:-}"   # why an earlier step can re-point a push
carry=""      # push text printed into a pipe, read by the shell at its end
written=""    # push text written to a file, run when a later step runs a file
wfiles="/"    # the names of those files, as /a/b/
stack=""      # branch, directory, root and default name saved at each (

# nest <command text>: read a command held inside this one, and fold its answer into ours.
nest() {
  local l t="${1//$NLC/$'\n'}"
  has_push "$t" || return 0
  if [ "$depth" -ge 4 ]; then pblock "a push is nested too deep to read"; return 0; fi
  while IFS= read -r l; do
    case "$l" in
      '@@DEFAULT-PUSH '*) printf '%s\n' "$l"; exit 0 ;;
      '@@BLOCK '*) pblock "${l#@@BLOCK }" ;;
      @@FORCE) force=1; sawship=1 ;;
      @@NONE|'') ;;
      *) extra="$extra$l"$'\n'; sawship=1 ;;
    esac
  done <<< "$(PUSH_REFS_DEPTH=$((depth + 1)) PUSH_REFS_VARS="$vars" PUSH_REFS_LATE="$late" PUSH_REFS_TAMPER="$tamper" PUSH_REFS_CUR0="$cur0" PUSH_REFS_CTX="$ctx" \
    bash "${BASH_SOURCE[0]}" "$root" "$t" "$cur" "$defname" "$cwd")"
}

nest_lines() { local l; while IFS= read -r l; do nest "${l//\\n/$NLC}"; done <<< "$1"; }   # one command text per line; printf text holds \n

# enter <dir>: later steps run in <dir>. A directory that cannot be read leaves the branch unknown.
enter() {
  local d="$1" r=""
  d="${d/#\~/${HOME:-}}"
  case "$d" in ''|-|*"$UNK"*) d="" ;; /*) ;; *) d="$cwd/$d" ;; esac
  [ -z "$d" ] || r="$(git -C "$d" rev-parse --show-toplevel 2>/dev/null)" || r=""
  cwd="${d:-/nonexistent}"
  if [ -z "$r" ]; then root=/nonexistent; cur="$UNK"; return 0; fi
  # The same checkout keeps the branch an earlier step switched to.
  [ "$r" != "$(git -C "$root" rev-parse --show-toplevel 2>/dev/null)" ] || return 0
  root="$r"; cur="$(git -C "$r" rev-parse --abbrev-ref HEAD 2>/dev/null)" || cur="$UNK"
  defname="$(remote_head origin)"
}

# read_git <index of git>: one git command.
read_git() {
  local sroot="$root" scur="$cur" sdef="$defname" scwd="$cwd"
  moved=0
  git_command "$1"
  # `git -C` moves one command only; a checkout it makes in another repo is not followed.
  if [ "$moved" = 1 ]; then
    [ "$root" = "$sroot" ] || { root="$sroot"; cur="$scur"; defname="$sdef"; }
    cwd="$scwd"
  fi
}
addspec() { specs="$specs$1$US$cur$US$late$US$root$US$2"$'\n'; }   # addspec <remote> <refspec>
addimplicit() { local w; while IFS= read -r w; do [ -z "$w" ] || addspec "$1" "$w"; done <<< "$(implicit_specs "$1" "$2")"; }

git_command() {
  local j=$(($1 + 1)) sub="" pdo="" gcx="" key v t k w rem del=0
  local -a pos=()
  while [ "$j" -lt "${#tok[@]}" ]; do
    t="${tok[$j]}"; v="${tok[$((j+1))]:-}"
    case "$t" in
      -C) enter "$(expand1 "$v")"; moved=1; j=$((j+2)) ;;
      -c) key="${v%%=*}"
          case "$key" in
            push.default) pdo="${v#*=}" ;;
            alias.*) case "$v" in *push*) pblock "an alias defined on the command line can be a push" ;; esac ;;
            *) opaque "$v" "git -c"; cfg_risky "$key" && gcx="$key" ;;
          esac; j=$((j+2)) ;;
      --exec-path=*) gcx="--exec-path"; j=$((j+1)) ;;
      --git-dir=*) root=/nonexistent; cur="$UNK"; moved=1; j=$((j+1)) ;;
      --git-dir) root=/nonexistent; cur="$UNK"; moved=1; j=$((j+2)) ;;
      --work-tree|--namespace) j=$((j+2)) ;;
      -*) j=$((j+1)) ;;
      *) sub="$t"; break ;;
    esac
  done
  case "$sub" in
    push) ;;
    subtree)   # git subtree push --prefix=<dir> <repo> <ref>
      [ "${tok[$((j+1))]:-}" = push ] || return 0
      sawship=1
      while IFS= read -r w; do addspec "${tok[$((${#tok[@]}-2))]}" "HEAD:$w"; done <<< "$(expand "${tok[$((${#tok[@]}-1))]}")"
      return 0 ;;
    *'$'*|*'`'*)   # the subcommand sits in a variable: read what it holds
      while IFS= read -r w; do nest "git $w ${tok[*]:$((j+1))}"; done <<< "$(expand "$sub")"
      return 0 ;;
    *) git_step "$sub" "$j"; return 0 ;;
  esac
  sawship=1
  [ -z "$gcx" ] || pblock "git $gcx on a push runs config the gate cannot read"
  [ -z "$tamper" ] || pblock "$tamper, which can change where the push lands"
  for ((k=j+1; k<${#tok[@]}; k++)); do
    t="${tok[$k]}"
    case "$t" in
      --delete|-d) del=1 ;;
      --all|--branches|--mirror|--prune) pblock "git push $t can push or delete the default branch" ;;
      --force|-f) force=1 ;;
      --force-with-lease|--force-with-lease=*|--force-if-includes|--tags|--follow-tags|-u|--set-upstream|-n|--dry-run|-q|--quiet|-v|--verbose|--no-verify|--verify|--progress|--no-progress|--atomic|--no-atomic|--no-force-with-lease|--thin|--no-thin|--signed|--signed=*|--no-signed|--porcelain|--ipv4|--ipv6|-4|-6|--recurse-submodules=check|--recurse-submodules=no|--no-recurse-submodules|--push-option=*) ;;
      -o|--push-option) k=$((k+1)) ;;   # a push option is data the server reads
      # the program git runs for the remote side: locally via sh for a path or file:// remote
      --receive-pack=*|--exec=*) pblock "git push ${t%%=*} runs a command" ;;
      --receive-pack|--exec) pblock "git push $t runs a command"; k=$((k+1)) ;;
      --repo=*) pblock "git push --repo replaces the remote the gate reads" ;;
      --repo) pblock "git push --repo replaces the remote the gate reads"; k=$((k+1)) ;;
      --recurse-submodules=*) pblock "git push $t pushes submodule refs the gate cannot list" ;;
      -[a-zA-Z][a-zA-Z]*)
        [[ $t =~ ^-[unqvdf]+$ ]] || pblock "git push option '$t' is not understood"
        case "$t" in *f*) force=1 ;; esac
        case "$t" in *d*) del=1 ;; esac ;;
      -*) pblock "git push option '$t' is not understood" ;;
      '}') ;;   # the end of a { } group on the same line
      *) pos+=("$t") ;;
    esac
  done
  rem="${pos[0]:-}"
  # a transport-helper remote (ext::<command>, fd::, ...) runs a program
  case "$rem" in *::*) pblock "git push to '$rem' runs a transport helper" ;; esac
  if [ "${#pos[@]}" -ge 2 ]; then
    for ((k=1; k<${#pos[@]}; k++)); do
      # --delete makes every name after the remote a deletion
      while IFS= read -r w; do
        if [ "$del" = 1 ]; then addspec "$rem" ":$w"
        elif [ -z "$w" ]; then addimplicit "$rem" "$pdo"   # an unset variable leaves a push of the current branch
        else addspec "$rem" "$w"; fi
      done <<< "$(expand "${pos[$k]}")"
    done
    return 0
  fi
  [ "$del" = 0 ] || pblock "git push --delete names no branch"
  # an unquoted `git push $X` can spell a remote and a branch
  case "$(expand "$rem")" in *"$UNK"*|*[[:space:]]*) case "$mseg" in *'$'*) pblock "the push target comes from a variable the gate cannot read" ;; esac ;; esac
  [ -n "$rem" ] || rem="$(push_remote)"
  addimplicit "$rem" "$pdo"
  # A re-pointed push may still leave from where the command started: judge that branch too.
  [ -z "$tamper" ] || [ -z "$cur0" ] || specs="$specs$rem$US$cur0$US$late$US$root0${US}HEAD"$'\n'
}

# git_step <subcommand> <its index>: what a git command that is not a push changes for a later one.
git_step() {
  local sub="$1" j="$2" k t nb="" new=0 track=0 paths=0 n=0 key=""
  case "$sub" in
    commit|merge|rebase|cherry-pick|am|pull|revert|reset) late=1 ;;
    checkout|switch)
      for ((k=j+1; k<${#tok[@]}; k++)); do
        t="${tok[$k]}"
        case "$t" in
          -b|-B|-c|-C|--create|--force-create|--orphan) nb="${tok[$((k+1))]:-}"; new=1; break ;;
          -t|--track) track=1 ;;
          --) [ "$((k+1))" -ge "${#tok[@]}" ] || paths=1 ;;   # with nothing after it, it names no path
          -?*) ;;
          *) n=$((n+1)); [ -n "$nb" ] || nb="$t" ;;
        esac
      done
      [ "$new" = 1 ] || { [ "$n" = 1 ] && [ "$paths" = 0 ]; } || return 0   # `git checkout <ref> -- <path>` keeps the branch
      nb="$(expand1 "$nb")"; [ "$track" = 0 ] || nb="${nb#*/}"
      case "$nb" in
        -|*@\{*|*"$UNK"*) cur="$UNK" ;;
        *) # `git checkout <file>` keeps the branch too
           if [ "$new" = 1 ] || [ "$sub" = switch ] || [ ! -e "$cwd/$nb" ] || git -C "$root" show-ref -q --verify "refs/heads/$nb" 2>/dev/null; then cur="$nb"; fi ;;
      esac ;;
    branch)
      for ((k=j+1; k<${#tok[@]}; k++)); do
        case "${tok[$k]}" in -m|-M|--move) new=1 ;; -*) ;; *) nb="${tok[$k]}" ;; esac
      done
      [ "$new" = 0 ] || [ -z "$nb" ] || cur="$(expand1 "$nb")" ;;
    symbolic-ref) case " ${tok[*]:$j} " in *" HEAD refs/"*) tamper="git symbolic-ref moves the current branch" ;; esac ;;
    remote)
      case "${tok[*]:$((j+1))}" in
        *--mirror*) tamper="git remote --mirror makes every push a mirror" ;;
        set-head*-a*) ;;
        set-head*) tamper="git remote set-head changes the default branch name" ;;
      esac ;;
    config)
      for ((k=j+1; k<${#tok[@]}; k++)); do
        t="${tok[$k]}"
        case "$t" in
          --get*|--list|-l|get|list|--unset*|unset) return 0 ;;
          --edit|-e|edit) tamper="git config $t rewrites git config"; return 0 ;;
          -f|--file|--blob|--type) k=$((k+1)) ;;
          -*|set) ;;
          *) n=$((n+1)); [ -n "$key" ] || key="$t" ;;
        esac
      done
      if [ "$n" -ge 2 ] && cfg_risky "$key"; then
        tamper="an earlier step sets git config $key"
        for t in "${tok[@]}"; do opaque "$t" "git config"; done
      fi ;;
  esac
  # An option whose value git runs.
  for ((k=j+1; k<${#tok[@]}; k++)); do
    case "${tok[$k]}" in
      -x|--exec) nest "${tok[$((k+1))]:-}" ;;
      foreach|run) nest "${tok[*]:$((k+1))}"; return 0 ;;
      --exec=*) nest "${tok[$k]#*=}" ;;
      -O*|--open-files-in-pager=*) opaque "${tok[$k]}" "git $sub" ;;
    esac
  done
}

# read_gh <index of gh>: gh pr create (a PR for the current branch or --head) and gh pr merge.
read_gh() {
  local k a=$(($1 + 1)) verb="" sel="" repo="" head="" t v w
  while [ "$a" -lt "${#tok[@]}" ]; do
    case "${tok[$a]}" in -R|--repo) repo="${tok[$((a+1))]:-}"; a=$((a+2)) ;; --hostname) a=$((a+2)) ;; -*) a=$((a+1)) ;; *) break ;; esac
  done
  [ "${tok[$a]:-}" = pr ] || return 0
  verb="${tok[$((a+1))]:-}"
  case "$verb" in create|new|merge) ;; *) return 0 ;; esac
  for ((k=a+2; k<${#tok[@]}; k++)); do
    t="${tok[$k]}"; v="${tok[$((k+1))]:-}"
    case "$verb $t" in
      *' --help'|*' -h'|*' --disable-auto') return 0 ;;
      *' -R'|*' --repo') repo="$v"; k=$((k+1)) ;;
      *' --repo='*) repo="${t#--repo=}" ;;
      'merge -m'|'merge -r') ;;   # --merge and --rebase
      'create -H'|'create --head'|'new -H'|'new --head') head="$v"; k=$((k+1)) ;;
      *' --head='*) head="${t#--head=}" ;;
      *' -t'|*' --title'|*' --subject'|*' -b'|*' --body'|*' -F'|*' --body-file'|*' -A'|*' --author-email'|*' --match-head-commit'|*' -B'|*' --base'|*' -a'|*' --assignee'|*' -l'|*' --label'|*' -m'|*' --milestone'|*' -p'|*' --project'|*' -r'|*' --reviewer'|*' -T'|*' --template') k=$((k+1)) ;;
      *' -'*|*' }') ;;
      *) [ -n "$sel" ] || sel="$t" ;;
    esac
  done
  sawship=1
  if [ "$verb" = merge ]; then
    while IFS= read -r w; do
      case "$w$repo" in
        *"$UNK"*|*'$'*) pblock "gh pr merge names its PR with a variable the gate cannot read" ;;
        *[[:space:]]*) pblock "gh pr merge names '$w', which is not one PR" ;;
        *) extra="$extra@@MERGE ${w:--} ${repo:--}"$'\n' ;;
      esac
    done <<< "$(expand "$sel")"
  elif [ -z "$head" ]; then heads="$heads$cur$US$late$US$root${US}HEAD"$'\n'
  else
    while IFS= read -r w; do heads="$heads$cur$US$late$US$root$US$w"$'\n'; done <<< "$(expand "$head")"
  fi
}

# env_step <NAME=value> <1 when it prefixes a command>: an assignment, and what it does to a later push.
ASSIGN_RE='^([A-Za-z_][A-Za-z0-9_]*)[+]?=(.*)$'
env_step() {
  [[ $1 =~ $ASSIGN_RE ]] || return 0
  local name="${BASH_REMATCH[1]}" val="${BASH_REMATCH[2]}" v vctx=""
  # a prefix of a command, or a step in a pipe or the background, sets nothing for later steps
  if [ "$2" = 1 ] || [ "$piped" = 1 ]; then vctx=x; fi
  while IFS= read -r v; do setvar "$name" "$v"; done <<< "$(expand "$val")"
  case "$name" in
    GIT_CONFIG_NOSYSTEM) ;;
    IFS) tamper="IFS is set, so words split in another place" ;;
    GIT_CONFIG*|GIT_DIR|GIT_COMMON_DIR|GIT_NAMESPACE|GIT_EXEC_PATH|HOME|XDG_CONFIG_HOME)
      [ "$val" = /dev/null ] || tamper="$name is set, so git reads other config" ;;
  esac
  [ "$2" = 0 ] || opaque "$val" "$name"   # an editor, pager or ssh command in the environment is run
}

# read_words: the command in tok. Sets runs=shell when it is a shell that reads its commands from stdin.
read_words() {
  local i=0 n=${#tok[@]} first word k v t scur
  # assignments, and the keywords and wrappers that only start the next command
  while [ "$i" -lt "$n" ]; do
    case "${tok[$i]}" in
      if|while|until|'{') open_block; i=$((i+1)) ;;
      else|elif) close_block; open_block; i=$((i+1)) ;;
      'fi'|'done'|'esac'|'}') close_block; i=$((i+1)) ;;
      do|then|'!'|time|command|builtin|exec|nohup) i=$((i+1)) ;;
      *) [[ ${tok[$i]} =~ $ASSIGN_RE ]] || break
         env_step "${tok[$i]}" "$(( i + 1 < n ))"; i=$((i+1)) ;;
    esac
  done
  [ "$i" -lt "$n" ] || return 0
  first="${tok[$i]}"; word="${first##*/}"   # /usr/bin/git is git
  case "$word" in
    cp|mv|ln|tee|install|rsync|sed|perl|chmod|python|python3|dd|truncate)
      for t in "${tok[@]}"; do case "$t" in *.lock|*://*) ;; *) [[ $t =~ $GITFILE_RE ]] && wrote=1 ;; esac; done ;;
  esac
  case "$word" in
    git) if [ "$term" = "(" ] && [ "$((i+1))" = "$n" ]; then tamper="git is redefined as a function"; else read_git "$i"; fi ;;
    gh) read_gh "$i" ;;
    cd|pushd) [ "$piped" = 1 ] || enter "$(expand1 "${tok[$((i+1))]:-}")" ;;   # in a pipe it moves nothing
    case) open_block ;;
    unset) for ((k=i+1; k<n; k++)); do setvar "${tok[$k]}" ""; done ;;
    popd) enter - ;;
    alias) case "${tok[*]}" in *git=*|*push*) tamper="an alias can stand in for git" ;; esac ;;
    function) [ "${tok[$((i+1))]:-}" != git ] || tamper="git is redefined as a function" ;;
    export|declare|local|readonly|typeset) for ((k=i+1; k<n; k++)); do env_step "${tok[$k]}" 0; done ;;
    read|mapfile|readarray)   # the value is unknown, and may be text the pipe carries
      for ((k=i+1; k<n; k++)); do
        case "${tok[$k]}" in -*) continue ;; esac
        while IFS= read -r v; do setvar "${tok[$k]}" "${v:-$UNK}"; done <<< "$carry"
      done ;;
    source|.) nest_lines "$written"; forget_vars ;;
    for|select)
      open_block
      for ((k=i+3; k<n; k++)); do
        while IFS= read -r v; do setvar "${tok[$((i+1))]}" "$v"; done <<< "$(expand "${tok[$k]}")"
      done ;;
    eval) while IFS= read -r v; do nest "$v"; done <<< "$(expand "${tok[*]:$((i+1))}")"; forget_vars ;;
    printf) [ "${tok[$((i+1))]:-}" != -v ] || setvar "${tok[$((i+2))]:-}" "${tok[*]:$((i+3))}" ;;
    echo|cat|grep|egrep|fgrep|rg|sed|jq|head|tail|cut|sort|wc|tee|test|'['|'[['|:|true|false|return|exit|sleep|mkdir|touch|ls|rm) ;;   # runs nothing
    orca) [ "${tok[$((i+1))]:-}" = orchestration ] || opaque "${tok[*]}" orca ;;
    ssh)   # another machine: its current branch is unknown
      scur="$cur"; v="$cur0"; cur="$UNK"; cur0=""
      for ((k=i+1; k<n; k++)); do
        case "${tok[$k]}" in *[[:space:]]*) nest "${tok[$k]}" ;; git) read_git "$k"; break ;; esac
      done
      cur="$scur"; cur0="$v" ;;
    *) read_wrapped "$i" "$first" ;;
  esac
}

# read_wrapped <start> <command word>: a program in front of another command (nice, timeout, env, sudo,
# xargs), a shell, or a program the parser does not know.
read_wrapped() {
  local i="$1" first="$2" n=${#tok[@]} k g v
  for ((k=i; k<n; k++)); do
    case "${tok[$k]##*/}" in
      bash|sh|zsh|dash|fish)   # with -c it runs the string; with a file, its other words are data
        runs=shell
        for ((g=i; g<k; g++)); do env_step "${tok[$g]}" 1; done
        for ((g=k+1; g<n; g++)); do
          case "${tok[$g]}" in
            --*) ;;
            -*c*) [ "$((g+1))" -lt "$n" ] || return 0   # xargs sh -c: the string comes from the pipe
                  runs=""; while IFS= read -r v; do nest "$v"; done <<< "$(expand "${tok[$((g+1))]}")"; return 0 ;;
            -*) ;;
            *) case "$mseg" in *'<<'*) ;; *) runs=""; nest_lines "$written" ;; esac; return 0 ;;
          esac
        done
        return 0 ;;
      git|gh)
        for ((g=i; g<k; g++)); do env_step "${tok[$g]}" 1; done
        case "${first##*/}" in
          xargs|parallel|find)
            case "${tok[$k]##*/} ${tok[*]:$k} " in
              gh\ *' pr merge '*) pblock "gh pr merge takes its PR from a list the gate cannot read" ;;
              git\ *' push '*) pblock "$first adds words to the push that the gate cannot read" ;;
            esac ;;
          *) if [ "${tok[$k]##*/}" = git ]; then read_git "$k"; else read_gh "$k"; fi ;;
        esac
        return 0 ;;
    esac
  done
  case "$first" in
    *'$'*|*'`'*)   # the command word is a variable
      while IFS= read -r v; do case "$v" in *"$UNK"*) ;; *) nest "$v ${tok[*]:$((i+1))}" ;; esac; done <<< "$(expand "$first")" ;;
    *) case "$wfiles" in *"/${first##*/}/"*) nest_lines "$written" ;; esac
       for ((k=i; k<n; k++)); do opaque "${tok[$k]}" "$first"; done ;;
  esac
}

GITFILE_RE='(^|/)\.git(/|$)|gitconfig$|(^|/)git/config$'
SEGS="$(printf '%s\n' "$cmd" | split_segments)" || SEGS="@@UNPARSED"
if [ "$SEGS" = "@@UNPARSED" ] || { [ -z "$SEGS" ] && [ -n "${cmd//[[:space:]]/}" ]; }; then
  # A quote the parser cannot close. Read it line by line; text that names a default branch is refused.
  names_default "$cmd" && pblock "the command has a quote the gate cannot close, and it names a default branch"
  SEGS=""
  while IFS= read -r l; do
    read -ra fw <<< "${l//[\"\']/}"; ws=""; for t in ${fw[@]+"${fw[@]}"}; do ws="$ws${ws:+$RS}$t"; done
    SEGS="$SEGS$l$US$ws$US$US$US;"$'\n'
  done <<< "$(printf '%s\n' "$cmd" | tr ';&|()' '\n\n\n\n\n')"
fi

# The command starts in <cwd>; the caller's <root> may be where a leading cd goes.
[ "$depth" -gt 0 ] || enter "$cwd"

prev=""
while IFS="$US" read -r mseg wrds targets bodies term; do
  IFS="$RS" read -ra tok <<< "$wrds"
  runs=""; wrote=0; piped=0
  case "$prev $term" in '|'*|*' |'|*' |&'|*' &') piped=1 ;; esac
  case "$prev" in '&&'|'||') chained=1 ;; *) chained=0; chain=$((chain + 1)) ;; esac
  prev="$term"
  if [ -n "$bodies" ]; then
    IFS="$RS" read -ra bod <<< "$bodies"
    for b in ${bod[@]+"${bod[@]}"}; do nest "$b"; done
  fi
  if [ -n "$targets" ]; then
    IFS="$RS" read -ra tg <<< "$targets"
    for t in ${tg[@]+"${tg[@]}"}; do [[ $t =~ $GITFILE_RE ]] && wrote=1; done
  fi
  [ "${#tok[@]}" = 0 ] || read_words
  if [ "$wrote" = 1 ]; then
    tamper="an earlier step writes into .git or a git config file"
    has_push "$wrds" && pblock "push text is written into a git config file or hook"
  fi
  # Text a shell reads from a pipe or a here-string is a command: echo '...' | bash
  [ "$runs" != shell ] || nest_lines "$carry${targets//$RS/$'\n'}"
  for t in ${tok[@]+"${tok[@]}"}; do if has_push "$t"; then carry="$carry$t"$'\n'; fi; done
  if [ -n "$targets" ] && [ -n "$carry" ]; then
    written="$written$carry"; for t in "${tg[@]}"; do wfiles="$wfiles${t##*/}/"; done
  fi
  case "$term" in '|'|'|&') ;; *) carry="" ;; esac
  case "$term" in
    '(') stack="$cur$US$cwd$US$root$US$defname"$'\n'"$stack"; open_block ;;
    ')') close_block   # with no ( before it, this is a case pattern: the next branch
         if [ -n "$stack" ]; then IFS="$US" read -r cur cwd root defname <<< "${stack%%$'\n'*}"; stack="${stack#*$'\n'}"
         else open_block; fi ;;
  esac
done <<< "$SEGS"

dest() {   # dest <dst> <branch>: the branch name a refspec destination lands on (git expands heads/x and @)
  local d="${1#refs/heads/}"; d="${d#heads/}"
  case "$d" in HEAD|@) d="$2" ;; esac
  printf '%s' "$d"
}

# Default-branch pass first, over every push: a later unreadable refspec must not hide a push to the
# default branch, and a default push is reported in any repo.
while IFS="$US" read -r rem scur _ sroot r; do
  [ -n "$r" ] || continue
  root="$sroot"
  case "$r" in +*) force=1 ;; esac
  r="${r#+}"; r="${r#*:}"
  if [ -z "$r" ]; then pblock "a ':' refspec pushes every matching branch"; continue; fi
  d="$(dest "$r" "$scur")"
  if is_default "$d" "$rem" || could_be_default "$d" "$rem"; then scratch_push "$root" "$rem" && continue; fi
  if is_default "$d" "$rem"; then printf '@@DEFAULT-PUSH %s %s\n' "$d" "$rem"; exit 0; fi
  if could_be_default "$d" "$rem"; then
    case "$r" in
      HEAD|@)
        # Started on a default branch: read the push as one from there, in any repo.
        root="$root0"; if [ -n "$cur0" ] && is_default "$cur0" "$rem"; then printf '@@DEFAULT-PUSH %s %s\n' "$cur0" "$rem"; exit 0; fi
        pblock "it pushes the current branch of a place the gate cannot read, which could be the default branch" ;;
      *) pblock "the branch name '${r//$UNK/...}' is only known when the command runs, and it could be the default branch" ;;
    esac
  fi
done <<< "$specs"
[ -z "$pend" ] || { printf '@@BLOCK %s\n' "$pend"; exit 0; }
[ "$sawship" = 1 ] || { printf '@@NONE\n'; exit 0; }
if [ "$force" = 1 ]; then printf '@@FORCE\n'; exit 0; fi
printf '%s' "$extra"

# resolve <branch> <late> <root> <src> <dst> <remote>: print one REF, UNSEEN or DELETE line.
resolve() {
  local scur="$1" src="$4" dst sha="" br
  dst="$(dest "$5" "$scur")"; dst="${dst//$UNK/...}"
  if [ -z "$src" ]; then printf '@@DELETE %s %s\n' "$dst" "$6"; return 0; fi
  src="${src#refs/heads/}"
  # Commits made earlier in the call, or another repo: there is nothing to read yet.
  if [ "$2" = 0 ] && [ "$3" = "$root0" ]; then sha="$(git -C "$3" rev-parse --verify -q "${src}^{commit}" 2>/dev/null)" || sha=""; fi
  if [ -z "$sha" ]; then printf '@@UNSEEN %s\n' "$dst"; return 0; fi
  br="$dst"
  if [ "$src" = HEAD ] || [ "$src" = @ ]; then case "$scur" in HEAD|"$UNK") ;; *) br="$scur" ;; esac
  elif git -C "$3" show-ref --verify -q "refs/heads/$src" 2>/dev/null; then br="$src"; fi
  printf '@@REF %s %s\n' "$sha" "$br"
}

while IFS="$US" read -r rem scur lt sroot r; do
  [ -n "$r" ] || continue
  r="${r#+}"
  case "$r" in *:*) resolve "$scur" "$lt" "$sroot" "${r%%:*}" "${r#*:}" "$rem" ;; *) resolve "$scur" "$lt" "$sroot" "$r" "$r" "$rem" ;; esac
done <<< "$specs"
while IFS="$US" read -r scur lt sroot h; do
  [ -n "$h" ] || continue
  root="$sroot"
  if is_default "$(dest "$h" "$scur")" origin; then printf '@@DEFAULT\n'; else resolve "$scur" "$lt" "$sroot" "$h" "$h" origin; fi
done <<< "$heads"
exit 0
