#!/usr/bin/env bash
# kit-verb: push-refs | names where each push in a shell command lands, and refuses any push it cannot prove stays off a default branch, used by the ship-gate
# push-refs.sh -- which refs does a shell command push? The ship-gate's parser.
#
# Usage: push-refs.sh <repo-root> <command> <current-branch> <default-branch-name> [<cwd>]
#
# The rule: a push is answered only when every place it could land is known and none is a default branch.
# When the parser is not sure, it refuses. What stands beside the push (a redirect, a pipe, a commit, an env
# prefix, a wrapper) does not matter while the destination stays certain. A command that holds no push is
# answered @@NONE.
#
# It is a best-effort reader of a shell string from a PreToolUse hook. A native git pre-push hook
# receives the exact refs on stdin; server-side branch protection is the backstop for a program that
# builds its push text itself.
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
#   @@MERGE <pr|-> <repo|-> <dir>      a PR merge: the PR number, URL or branch (`-` for the current branch), run in <dir>
#   @@BLOCK <reason>                   the push could reach a default branch, or runs a program in git's place
#   @@BLOCK-MERGE <reason>             a PR merge the gate cannot tie to one PR head
# A nested run also prints @@HEAD, @@DIR, @@TAINT, @@RETRACK, @@ALIAS and @@LATE: what its steps leave behind.
# Every line starts with @@ and a ref name appears only after a marker word, so a branch called
# DEFAULT or FORCE cannot be mistaken for a marker when the caller matches the line start.
# No output at all means the parser died; the ship-gate refuses that ("no answer").
#
# A default branch is main, master, production, <default-branch-name>, or the branch the target
# remote's HEAD names. A push with no refspec is resolved the way git resolves it:
# remote.<remote>.push when set, else push.default (simple and current push the current branch,
# upstream pushes to branch.<cur>.merge, matching also counts every local default branch). A refspec with no
# `:` is mapped through the same two settings.
#
# A push from a throwaway repo in a temp directory to a remote in a temp directory is never refused
# (scratch-repo.sh): a test fixture's main is nobody's default branch.
#
# How a command is read:
#   - It is split at unquoted separators and ( ) groups.
#   - The parser keeps every directory and every branch a step could leave the call in. A switch or a cd may
#     fail or never run, so the old branch and directory stay possible. Only `switch x && push`, or
#     `switch x || exit`, drops them; so does a plain `cd` to a directory that exists.
#   - NAME=value, export and `for NAME in a b` give a variable its values; every value is tried. One set
#     inside an if, a loop, a group, a pipe or after && may be unset later, so the empty value is tried too.
#     `$(git branch --show-current)` is the current branch. Any other value is unknown: it is refused where
#     it could spell a default branch (`"$B"` could, `"feat/$B"` could not) or split into more words.
#   - A body in $( ), backticks or <( ), and the string of `bash -c`, `eval` or `ssh`, is read as a command.
#   - Text that runs nothing (echo, grep, a commit message, `orca orchestration`) is data. Text a shell reads
#     from a pipe is a command when echo printed it, and refused otherwise. Push text handed to any other
#     program is refused when it names a default branch.
# Refused beside any push: --all, --mirror, --prune, an unknown option, an option or transport that
# runs a program, and an earlier step that can re-point a push (git config on remote, branch, push, url,
# alias, include or hook keys, a write into .git or a git config file, GIT_CONFIG*, GIT_DIR, HOME).
set -uo pipefail
root0="${1:-}"; cmd="${2:-}"; def0="${4:-}"; depth="${PUSH_REFS_DEPTH:-0}"
US=$'\037'; RS=$'\036'; NLC=$'\035'; NL=$'\n'; UNK=$'\001'   # UNK stands for text the parser cannot read
root="$root0"

# shellcheck source=lib/gate/scratch-repo.sh
source "${BASH_SOURCE[0]%/*}/scratch-repo.sh" 2>/dev/null || scratch_push() { return 1; }

pend=""; mpend=""   # the first refusal of a push, and of a merge
pblock() { [ -n "$pend" ] || pend="$*"; }
mblock() { [ -n "$mpend" ] || mpend="$*"; }
gcfg() { git -C "$root" config --get "$1" 2>/dev/null || true; }
uniq_lines() { awk '$0 != "" && !s[$0]++'; }

# The branch <remote>/HEAD names, empty when it cannot be read.
remote_head() {
  local h; h="$(git -C "$root" symbolic-ref -q --short "refs/remotes/$1/HEAD" 2>/dev/null || true)"
  [ -n "$h" ] && printf '%s' "${h#"$1"/}"
}

# split_segments: the command on stdin -> one line per segment, five \037-separated fields:
#   words     the shell words with their quotes removed, joined by \036; a newline inside quotes is \035
#   flags     one digit per word: 1 an unquoted expansion (it can split), 2 a single-quoted one, 3 both, 0 neither
#   targets   the files it redirects to, joined by \036; input files start with <, here-strings with <<<
#   bodies    the body of each $( ), backtick pair and <( ) in it, joined by \036
#   sep       the separator after it: ; nl | || |& & && ( ) or end
# It splits at unquoted separators and at ( ) that group commands, and drops comments. A $'..' with a
# backslash and a {a,b} brace list turn into \001, text the parser cannot read. A quote or substitution it
# cannot close prints the single line @@UNPARSED.
split_segments() {
  awk '
    function bad() { print "@@UNPARSED"; failed = 1; exit }
    function addw() {
      if (inw && rd) { if (wd != "/dev/null" || rd != 1) tgt = tgt (tgt == "" ? "" : "\036") (rd == 1 ? "" : rd) wd; rd = 0 }
      else if (inw) { words = words (nw ? "\036" : "") wd; flags = flags (nw ? "\036" : "") fl; nw++ }
      wd = ""; inw = 0; fl = 0; bo = 0; bc = 0
    }
    function emit(t) {
      addw()
      if (nw || tgt != "" || bod != "" || t == "(" || t == ")" || last == ")") { out = out words "\037" flags "\037" tgt "\037" bod "\037" t "\n"; last = t }
      words = flags = tgt = bod = ""; nw = 0; rd = 0
    }
    function keep(x) { gsub(/[\036\037\001]/, " ", x); gsub(/\n/, "\035", x); return x }
    function body(x) { bod = bod (bod == "" ? "" : "\036") keep(x) }
    function quoted(x) {   # a quoted ~ is not the home directory
      x = keep(x); if (substr(x, 1, 1) == "~" && (wd == "" || wd ~ /=$/)) x = "\001" x
      wd = wd x; inw = 1
    }
    function flag(b) { if (b == 1 && fl % 2 == 0) fl += 1; if (b == 2 && fl < 2) fl += 2 }
    function close1(j, esc,   d) {   # index of the closing single quote from j, 0 if none
      for (; j <= n; j++) { d = substr(s, j, 1); if (esc && d == "\\") { j++; continue }; if (d == "\047") return j }
      return 0
    }
    function closet(j,   d) {   # the closing backtick
      for (; j <= n; j++) { d = substr(s, j, 1); if (d == "\\") { j++; continue }; if (d == "`") return j }
      return 0
    }
    # sub_end: the end of the $( ), ${ } or backtick that starts at j, recording each command body when rec is set;
    # j itself when nothing starts there, 0 when it never closes.
    function sub_end(j, rec,   d, e) {
      d = substr(s, j, 1)
      if (d == "$" && substr(s, j + 1, 1) == "(") { e = closep(j + 2); if (e && rec) body(substr(s, j + 2, e - j - 2)); return e }
      if (d == "$" && substr(s, j + 1, 1) == "{") return closeb(j + 2, rec)
      if (d == "`") { e = closet(j + 1); if (e && rec) body(substr(s, j + 1, e - j - 1)); return e }
      return j
    }
    function close2(j, rec,   d) {   # the closing double quote
      for (; j <= n; j++) {
        d = substr(s, j, 1)
        if (d == "\\") { j++; continue }
        if (d == "\"") return j
        j = sub_end(j, rec); if (!j) return 0
      }
      return 0
    }
    function closeb(j, rec,   d) {   # the } that closes a ${ whose body starts at j
      for (; j <= n; j++) {
        d = substr(s, j, 1)
        if (d == "\\") { j++; continue }
        if (d == "}") return j
        if (d == "\"") { j = close2(j + 1, rec); if (!j) return 0; continue }
        j = sub_end(j, rec); if (!j) return 0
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
        if (d == "#" && substr(s, j - 1, 1) ~ /[ \t\n;(]/) { while (j <= n && substr(s, j, 1) != "\n") j++; continue }
        if (d == "(") k++
        if (d == ")") { if (!k) return j; k-- }
      }
      return 0
    }
    { s = (NR == 1 ? $0 : s "\n" $0) }
    END {
      n = length(s); i = 1; nw = 0; inw = 0; rd = 0; fl = 0; bo = 0; bc = 0; last = ""
      while (i <= n) {
        c = substr(s, i, 1); nx = substr(s, i + 1, 1)
        if (c == "\\") { if (nx != "\n") { wd = wd nx; inw = 1 }; i += 2; continue }
        if (c == "\047" || (c == "$" && nx == "\047")) {
          q = (c == "$"); j = close1(i + 1 + q, q); if (!j) bad()
          b = substr(s, i + 1 + q, j - i - 1 - q)
          if (b ~ /[$`]/) flag(2)
          b = keep(b); if (q) gsub(/\\/, "\001", b)   # an escape in $\047..\047 is not decoded
          if (q) { wd = wd b; inw = 1; i = j + 1; continue }
          quoted(b); i = j + 1; continue
        }
        if (c == "\"") {
          j = close2(i + 1, 1); if (!j) bad()
          b = substr(s, i + 1, j - i - 1); gsub(/\\\n/, "", b); gsub(/\\"/, "\"", b); quoted(b); i = j + 1; continue
        }
        if ((c == "<" || c == ">") && nx == "(") {
          j = closep(i + 2); if (!j) bad()
          body(substr(s, i + 2, j - i - 2)); wd = wd keep(substr(s, i, j - i + 1)); inw = 1; i = j + 1; continue
        }
        j = sub_end(i, 1); if (!j) bad()
        if (j > i) { wd = wd keep(substr(s, i, j - i + 1)); inw = 1; flag(1); i = j + 1; continue }
        if (c == "#" && !inw) { while (i <= n && substr(s, i, 1) != "\n") i++; continue }
        if (c == "(" || c == ")") { emit(c); i++; continue }
        if (c == "\n") { emit("nl"); i++; continue }
        if (c == ";") { emit(";"); i++; continue }
        if (c == "|") { emit((nx == "|" || nx == "&") ? c nx : c); i++; if (nx == "|" || nx == "&") i++; continue }
        if (c == "&" && nx != ">") { emit(nx == "&" ? "&&" : "&"); i++; if (nx == "&") i++; continue }
        both = 0
        if (c == "&") { addw(); i++; c = ">"; nx = substr(s, i + 1, 1); both = 1 }   # &> redirects stdout and stderr
        if (c == ">" || c == "<") {
          if (inw && !rd && wd ~ /^[0-9]+$/) { wd = ""; inw = 0 } else addw()         # N>file: the digits are the fd
          if (substr(s, i, 3) == "<<<") { i += 3; r = "<<<" }
          else if (c == "<" && nx == "<") { wd = "<<"; inw = 1; addw(); i += 2; continue }   # a heredoc opener: its delimiter is the next word
          else {
            r = (c == "<" && nx != ">") ? "<" : 1; i++
            if ((c == ">" && (nx == ">" || nx == "|")) || (c == "<" && nx == ">")) i++
            else if (nx == "&" && !both) { i++; if (match(substr(s, i), /^[0-9]*-?/) && RLENGTH > 0) { i += RLENGTH; continue } }
          }
          while (substr(s, i, 1) ~ /[ \t]/) i++
          if (i > n || substr(s, i, 1) ~ /[\n;&|]/) bad()
          rd = r; continue
        }
        if (c == " " || c == "\t") { addw(); i++; continue }
        if (c == "{" && !bo) bo = length(wd) + 1
        if (bo && (c == "," || (c == "." && nx == "."))) bc = 1
        if (c == "}" && bo && bc) { wd = substr(wd, 1, bo - 1) "\001"; inw = 1; bo = 0; bc = 0; i++; continue }   # {a,b} is several words
        if (c == "}") bo = 0
        if (c == "$") flag(1)
        wd = wd c; inw = 1; i++
      }
      if (!failed) { emit("end"); printf "%s", out }
    }'
}

# `git push`, `gh pr create`, `gh pr merge` or a gh api merge somewhere in a text, quoted or not.
PUSH_TXT='(^|[^[:alnum:]_-])(git[^[:alnum:]_](.*[^[:alnum:]_-])?(push|send-pack|http-push)|gh[^[:alnum:]_-](.*[^[:alnum:]_-])?(pr[^[:alnum:]_-](.*[^[:alnum:]_-])?(create|new|merge)|api[^[:alnum:]_-].*(merge|mergePullRequest|refs/heads/.*)))([^[:alnum:]_-]|$)'
has_push() { [[ ${1//\\n/ } =~ $PUSH_TXT ]]; }
# A step that can change the branch, the config or the directory a later push sees.
STATE_TXT='(^|[^[:alnum:]_-])((git[^[:alnum:]_](.*[^[:alnum:]_-])?(switch|checkout|rebase|branch|config|remote|stash|symbolic-ref|commit|merge|pull|reset|cherry-pick|revert|am))|cd|pushd|gh[^[:alnum:]_-](.*[^[:alnum:]_-])?checkout)([^[:alnum:]_-]|$)'

# names_default <text>: push text whose refspec is a default branch. Only for text handed to a program the
# parser does not know.
re_esc() { printf '%s' "$1" | sed 's/[].[*^$+?(){}|\\]/\\&/g'; }
names_default() {
  local d="main|master|production" h gap="['\",[:space:]]+" opts prose ref t="${1//$NLC/ }"
  h="$(remote_head origin)"
  [ -z "$def0" ] || d="$d|$(re_esc "$def0")"; [ -z "$h" ] || d="$d|$(re_esc "$h")"
  opts="push(${gap}-[^[:space:]]+)*$gap"
  # The word after push is the remote, so prose ("git push to main") is not a command.
  prose="$opts(to|on|onto|into|the|from|a|is|of|and|or|in)[[:space:]]"
  ref="${opts}[^[:space:];&|]+${gap}(-[^[:space:]]+[[:space:]]+)*[+]?([^[:space:]]*:)?(refs/heads/|heads/)?($d)([^[:alnum:]_./-]|\$)"
  [[ $t =~ $prose ]] && return 1
  [[ $t =~ $ref ]]
}
opaque() { has_push "$1" && names_default "$1" && pblock "push text handed to '$2' names a default branch"; return 0; }

# Where the call can be. dirs: every directory the current step could run in. bset: "root US branch" lines,
# every branch each checkout could be on. dpend and bpend hold what a cd or switch replaced: it stays
# possible unless the steps after it are joined with &&.
dirs="${PUSH_REFS_DIRS:-${5:-$root0}}"; dpend=""
bset="${PUSH_REFS_BSET:-}"; bpend=""
[ -n "$bset" ] || [ -z "$root0" ] || bset="$root0$US${3:-HEAD}$NL"
start_dirs="${PUSH_REFS_START-$dirs}"   # where the whole call began
facts=""      # what a nested run reports back
settle() {
  [ -z "$dpend" ] || { dirs="$(printf '%s\n%s' "$dirs" "$dpend" | uniq_lines)"; dpend=""; }
  [ -z "$bpend" ] || { bset="$(printf '%s%s' "$bset" "$bpend" | uniq_lines)$NL"; bpend=""; }
}
tops=""
top() {   # top <dir>: TOP is its checkout root, empty when it cannot be read
  local t="$NL$tops"
  case "$1" in ''|*"$UNK"*) TOP=""; return 0 ;; esac
  case "$t" in *"$NL$1$US"*) t="${t#*"$NL$1$US"}"; TOP="${t%%"$NL"*}"; return 0 ;; esac
  TOP="$(git -C "$1" rev-parse --show-toplevel 2>/dev/null)" || TOP=""
  tops="$tops$1$US$TOP$NL"
}
bget() {   # bget <root>: BR is every branch that checkout could be on, one per line
  local r b; BR=""
  while IFS="$US" read -r r b; do [ -z "$b" ] || [ "$r" != "$1" ] || BR="$BR$b$NL"; done <<< "$bset"
  [ -z "$BR" ] || return 0
  if [ -z "$1" ]; then BR="$UNK$NL"; return 0; fi
  b="$(git -C "$1" symbolic-ref -q --short HEAD 2>/dev/null)" || b=HEAD
  BR="$b$NL"; bset="$bset$1$US$b$NL"
}
cur_branches() {   # every branch the current step could be on
  local d
  while IFS= read -r d; do top "$d"; bget "$TOP"; printf '%s' "$BR"; done <<< "$dirs" | sort -u
}
switch_to() {   # switch_to <branches, one per line>: each checkout the step can run in moves there
  local d b r o new
  while IFS= read -r d; do
    top "$d"; r="$TOP"; bget "$r"; new=""
    while IFS= read -r b; do [ -z "$b" ] || bpend="$bpend$r$US$b$NL"; done <<< "$BR"
    while IFS="$US" read -r o b; do [ -z "$o$b" ] || [ "$o" = "$r" ] || new="$new$o$US$b$NL"; done <<< "$bset"
    while IFS= read -r b; do new="$new$r$US${b:-$UNK}$NL"; facts="$facts@@HEAD $r$US${b:-$UNK}$NL"; done <<< "$1"
    bset="$new"
  done <<< "$dirs"
  proven_only_by_and
}
proven_only_by_and() { if [ "$piped" = 1 ] || [ "$orseen" = 1 ] || [ "$negated" = 1 ]; then settle; fi; }
enter() {   # enter <dirs, one per line>: later steps run there
  local d o new="" sure=1 old="$dirs"
  while IFS= read -r d; do
    d="${d/#\~/${HOME:-}}"
    case "$d" in
      '') new="$new$old$NL" ;;
      -|*"$UNK"*) new="$new$UNK$NL$old$NL"; sure=0 ;;
      /*) new="$new$d$NL"; [ -d "$d" ] || sure=0 ;;
      *) while IFS= read -r o; do
           case "$o" in *"$UNK"*) new="$new$UNK$NL"; sure=0 ;; *) new="$new$o/$d$NL"; [ -d "$o/$d" ] || sure=0 ;; esac
         done <<< "$old" ;;
    esac
  done <<< "$1"
  dirs="$(printf '%s' "$new" | uniq_lines)"; facts="$facts@@DIR ${dirs//$NL/$NL@@DIR }$NL"
  # A plain cd to a directory that exists succeeds. Any other may fail or be skipped.
  if [ "$sure" = 1 ] && [ "$blocks" = 0 ] && [ "$chained" = 0 ] && [ "$piped" = 0 ]; then return 0; fi
  dpend="$dpend$old$NL"; proven_only_by_and
}

# ctx: the open blocks (if, loop, group, subshell) around the current step, as /1/4/. A value set in a block
# that is closed by now may never have been set.
ctx="${PUSH_REFS_CTX:-/}"; nctx=0; blocks=0
chain=0; chained=0   # the && || list the current step is in, and whether a step before it in the list can skip it
open_block() { nctx=$((nctx + 1)); blocks=$((blocks + 1)); ctx="$ctx$depth.$nctx/"; }
close_block() { [ "$blocks" = 0 ] || { blocks=$((blocks - 1)); ctx="${ctx%/}"; ctx="${ctx%/*}/"; }; }

# vars: "NAME US value US ctx" lines, every value a name was given; UNK for a value the parser cannot read.
vars="${PUSH_REFS_VARS:-}"
setvar() {
  local c="$ctx"; [ "$chained" = 0 ] || c="${ctx}c$chain/"
  vars="$vars$1$US$2$US${vctx:-$c}$NL"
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
DEFAULT_RE='\$\{([A-Za-z_][A-Za-z0-9_]*):?-([A-Za-z0-9_./-]*)\}'
VAR_RE='\$\{([A-Za-z_][A-Za-z0-9_]*)\}|\$([A-Za-z_][A-Za-z0-9_]*)'
# expand <word>: EX is every reading of it, one per line.
expand() {
  EX="$1"; local next w m r v n=0
  while :; do
    case "$EX" in *'$'*|*'`'*) ;; *) return 0 ;; esac
    n=$((n + 1)); [ "$n" -le 8 ] || { EX="$UNK"; return 0; }
    next=""
    while IFS= read -r w; do
      if [[ $w =~ $SUB_RE ]]; then
        m="${BASH_REMATCH[0]}"; r="${BASH_REMATCH[1]}${BASH_REMATCH[2]}"
        if [[ $r =~ $CURB_RE ]]; then v="$(cur_branches)"; else v="$UNK"; fi
      elif [[ $w =~ $DEFAULT_RE ]]; then   # ${NAME:-word}: the word, or what NAME holds
        m="${BASH_REMATCH[0]}"; r="${BASH_REMATCH[2]}"; v="$r$NL$(getvar "${BASH_REMATCH[1]}")" || v="$r$NL$UNK"
      elif [[ $w =~ $VAR_RE ]]; then
        m="${BASH_REMATCH[0]}"; v="$(getvar "${BASH_REMATCH[1]}${BASH_REMATCH[2]}")" || v="$UNK"
      else
        case "$w" in *'$'*|*'`'*) w="${w%%[\$\`]*}$UNK" ;; esac
        next="$next$w$NL"; continue
      fi
      while IFS= read -r r; do next="$next${w%%"$m"*}$r${w#*"$m"}$NL"; done <<< "$v"
    done <<< "$EX"
    EX="$(printf '%s' "$next" | sort -u)"
  done
}
# is_word <index>: EX holds the readings of tok[index]. Fails when the word can split into several, or a
# reading of it cannot be told: "$@", an array, an unquoted unknown.
ALLARGS_RE='\$[@*]|\$\{[@*]|\[[@*]\]'
is_word() {
  expand "${tok[$1]}"
  [[ ${tok[$1]} =~ $ALLARGS_RE ]] && return 1
  case "${flg[$1]:-0}" in 1|3) ;; *) return 0 ;; esac
  case "${EX//$NL/}" in *"$UNK"*|*[[:space:]]*) return 1 ;; esac
}

is_default() {   # is_default <branch> <remote>
  case "$1" in main|master|production) return 0 ;; '') return 1 ;; esac
  [ "$root" != "$root0" ] || [ "$1" != "$def0" ] || return 0
  [ "$1" = "$(remote_head "$2")" ] || [ "$1" = "$(remote_head origin)" ]
}
# could_be_default <branch> <remote>: <branch> holds an unreadable part or a glob, and the text before it is
# the start of a default branch name.
could_be_default() {
  local lit="${1%%["$UNK"*?[{]*}" b full="refs/heads/"
  [ "$lit" != "$1" ] || return 1
  case "$full" in "$lit"*) return 0 ;; esac
  lit="${lit#refs/heads/}"; lit="${lit#heads/}"
  for b in main master production "$def0" "$(remote_head "$2")" "$(remote_head origin)"; do
    [ -n "$b" ] && case "$b" in "$lit"*) return 0 ;; esac
  done
  return 1
}

# cfg_risky <key>: a git config key that can re-point a push, or run a program in its place.
cfg_risky() {
  case "$(printf '%s' "$1" | tr 'A-Z' 'a-z')" in
    remote.*.url|remote.*.fetch|push.autosetupremote) return 1 ;;
    remote.*|branch.*|push.*|url.*|include.*|includeif.*|receive.*|core.hookspath|core.sshcommand|core.gitproxy|core.worktree|*'$'*|*'`'*|*"$UNK"*) return 0 ;;
  esac
  return 1
}

specs=""      # "remote US branch US late US root US push.default US retracked US refspec" lines; no refspec: a bare push
extra=""      # marker lines from nested commands and PR merges
heads=""      # "branch US late US root US head" lines from gh pr create
force=0; sawship=0; sawpush=0
late="${PUSH_REFS_LATE:-0}"       # an earlier step makes commits: the commit a later push sends does not exist yet
retrack="${PUSH_REFS_RETRACK:-0}" # an earlier step sets the upstream of a branch
aliased="${PUSH_REFS_ALIAS:-0}"   # an earlier step defines a git or gh alias
tamper="${PUSH_REFS_TAMPER:-}"    # why an earlier step can re-point a push
ptamper=""                        # the same, for the env prefix of this one command
names="/"                         # shell aliases defined in this call, as /a/b/
taint() { tamper="$1"; facts="$facts@@TAINT $1$NL"; }   # a change that outlives the shell that made it
carry=""; carried=1               # the text a pipe carries, and whether echo printed all of it
written=""    # push text written to a file, run when a later step runs a file
wfiles="/"    # the names of those files, as /a/b/
stack=""      # directories and pending changes saved at each (
wrapper=""    # the unknown program in front of the current command

# nest <command text> [eval]: read a command held inside this one, and fold its answer into ours. Branch and
# config changes outlive any shell; a directory change outlives only an eval.
nest() {
  local l t="${1//$NLC/$NL}" r b out
  has_push "$t" || [[ $t =~ $STATE_TXT ]] || return 0
  if [ "$depth" -ge 4 ]; then pblock "a push is nested too deep to read"; return 0; fi
  out="$(PUSH_REFS_DEPTH=$((depth + 1)) PUSH_REFS_VARS="$vars" PUSH_REFS_LATE="$late" PUSH_REFS_TAMPER="$tamper$ptamper" \
    PUSH_REFS_CTX="$ctx" PUSH_REFS_DIRS="$dirs" PUSH_REFS_BSET="$bset" PUSH_REFS_START="$start_dirs" PUSH_REFS_RETRACK="$retrack" PUSH_REFS_ALIAS="$aliased" \
    bash "${BASH_SOURCE[0]}" "$root0" "$t" "${3:-}" "$def0")"
  [ -n "$out" ] || pblock "a nested command could not be read"
  while IFS= read -r l; do
    case "$l" in
      '@@DEFAULT-PUSH '*) printf '%s\n' "$l"; exit 0 ;;
      '@@BLOCK '*) pblock "${l#@@BLOCK }" ;;
      '@@BLOCK-MERGE '*) mblock "${l#@@BLOCK-MERGE }" ;;
      '@@HEAD '*) IFS="$US" read -r r b <<< "${l#@@HEAD }"; bget "$r"; bset="$bset$r$US$b$NL"; facts="$facts$l$NL" ;;
      '@@DIR '*) [ "${2:-}" != eval ] || dpend="$dpend${l#@@DIR }$NL" ;;
      '@@TAINT '*) taint "${l#@@TAINT }" ;;
      @@RETRACK) retrack=1 ;;
      @@ALIAS) aliased=1 ;;
      @@LATE) late=1 ;;
      @@FORCE) force=1; sawship=1; sawpush=1 ;;
      @@NONE|'') ;;
      '@@MERGE '*) extra="$extra$l$NL"; sawship=1; [ "$sawpush" = 0 ] || mblock "a push comes before the merge in the same call" ;;
      *) extra="$extra$l$NL"; sawship=1; sawpush=1 ;;
    esac
  done <<< "$out"
  [ "${2:-}" != eval ] || settle
}
nest_lines() { local l; while IFS= read -r l; do [ -z "$l" ] || nest "${l//\\n/$NLC}"; done <<< "$1"; }   # one command text per line; printf text holds \n
sq() { case "$1" in *[!A-Za-z0-9_./:@%+=,-]*|'') printf "'%s' " "${1//\'/\'\\\'\'}" ;; *) printf '%s ' "$1" ;; esac; }   # one word, quoted for a nested read
words_from() { local k; for ((k=$1; k<${#tok[@]}; k++)); do sq "${tok[$k]}"; done; }

addpush() {   # addpush <remote> <push.default override> <refspec, empty for a bare push>
  local d b
  sawpush=1
  while IFS= read -r d; do
    top "$d"; bget "$TOP"
    while IFS= read -r b; do [ -z "$b" ] || specs="$specs$1$US$b$US$late$US$TOP$US$2$US$retrack$US$3$NL"; done <<< "$BR"
  done <<< "$dirs"
}

KNOWN_GIT=" add am annotate apply archive bisect blame branch bundle cat-file check-attr check-ignore check-mailmap check-ref-format checkout checkout-index cherry cherry-pick clean clone commit commit-graph commit-tree config count-objects credential describe diff diff-files diff-index diff-tree difftool fast-export fast-import fetch for-each-ref format-patch fsck gc grep hash-object help init interpret-trailers lfs log ls-files ls-remote ls-tree maintenance merge merge-base merge-file merge-tree mergetool mktree mv name-rev notes pull range-diff read-tree rebase reflog remote repack replace request-pull rerere reset restore rev-list rev-parse revert rm shortlog show show-branch show-ref sparse-checkout stash status stripspace submodule svn switch symbolic-ref tag unpack-objects update-index update-ref var verify-commit verify-pack verify-tag version whatchanged worktree write-tree "
# read_git <index of git>: one git command. `git -C` moves that one command only.
read_git() { local sdirs="$dirs"; git_command "$1"; [ "$dirs" = "$sdirs" ] || { [ "$gitmoved" = 0 ] || dirs="$sdirs"; }; }
git_command() {
  local j=$(($1 + 1)) sub="" pdo="" gcx="" al="" key v t k w
  gitmoved=0
  while [ "$j" -lt "${#tok[@]}" ]; do
    t="${tok[$j]}"; v="${tok[$((j+1))]:-}"
    case "$t" in
      -C) gitmoved=1; expand "$v"; git_dir "$EX"; j=$((j+2)) ;;
      -c|--config-env|--config-env=*)
          if [ "${t#--config-env=}" != "$t" ]; then v="${t#--config-env=}"; j=$((j+1)); else j=$((j+2)); fi
          expand "${v%%=*}"; key="$(printf '%s' "$EX" | tr 'A-Z' 'a-z')"
          case "$key" in
            push.default) if [ "$t" = -c ]; then expand "${v#*=}"; pdo="$EX"; else gcx="$key"; fi ;;
            alias.*) al=1 ;;
            *) opaque "$v" "git -c"; cfg_risky "$key" && gcx="$key" ;;
          esac ;;
      --exec-path=*) gcx="--exec-path"; j=$((j+1)) ;;
      --git-dir=*) gitmoved=1; dirs="$UNK"; j=$((j+1)) ;;
      --git-dir) gitmoved=1; dirs="$UNK"; j=$((j+2)) ;;
      --work-tree|--namespace|--attr-source|--super-prefix) j=$((j+2)) ;;
      --work-tree=*|--namespace=*|--attr-source=*|--super-prefix=*|--list-cmds=*|--no-pager|-p|-P|--paginate|--bare|--no-replace-objects|--no-lazy-fetch|--no-optional-locks|--no-advice|--literal-pathspecs|--glob-pathspecs|--noglob-pathspecs|--icase-pathspecs|--exec-path|--html-path|--man-path|--info-path|-v|--version|-h|--help) j=$((j+1)) ;;
      -*) gcx="$t"; j=$((j+1)) ;;
      *) sub="$t"; break ;;
    esac
  done
  [ -n "$sub" ] || return 0
  expand "$sub"; [[ ! $sub =~ $ALLARGS_RE ]] || EX="$UNK"
  case "$sub" in
    push|send-pack) ;;
    http-push) sub=send-pack ;;
    *'$'*|*'`'*|*"$UNK"*)   # the subcommand sits in a variable: read what it holds
      while IFS= read -r w; do
        case "$w" in *"$UNK"*) pblock "the git subcommand '$(show "$sub")' is only known when it runs" ;; *) nest "git $w $(words_from $((j+1)))" ;; esac
      done <<< "$EX"
      return 0 ;;
    subtree)   # git subtree push --prefix=<dir> <repo> <ref>
      [ "${tok[$((j+1))]:-}" = push ] || return 0
      sawship=1; k=$((${#tok[@]}-1)); is_word "$k" || EX="$UNK"
      while IFS= read -r w; do addpush "${tok[$((k-1))]}" "" "HEAD:${w:-$UNK}"; done <<< "$EX"
      return 0 ;;
    *) case "$KNOWN_GIT" in *" $sub "*) git_step "$sub" "$j"; return 0 ;; esac
       if [ -n "$al" ] || [ "$aliased" = 1 ]; then pblock "git $sub runs an alias defined in the same call"; return 0; fi
       w="$(git -C "${dirs%%"$NL"*}" config --get "alias.$sub" 2>/dev/null)" || return 0
       case "$w" in '!'*) nest "${w#!} $(words_from $((j+1)))" ;; *) nest "git $w $(words_from $((j+1)))" ;; esac
       return 0 ;;
  esac
  sawship=1
  [ -z "$gcx" ] || pblock "git $gcx on a push runs config the gate cannot read"
  [ -z "$tamper$ptamper" ] || pblock "${tamper:-$ptamper}, which can change where the push lands"
  read_push $((j+1)) "$pdo"
}
git_dir() {   # git_dir <dirs>: where `git -C` or `env -C` runs the one command
  local d o new=""
  while IFS= read -r d; do
    case "$d" in ''|*"$UNK"*) new="$new$UNK$NL" ;; /*) new="$new$d$NL" ;;
      *) while IFS= read -r o; do case "$o" in *"$UNK"*) new="$new$UNK$NL" ;; *) new="$new$o/$d$NL" ;; esac; done <<< "$dirs" ;; esac
  done <<< "$1"
  dirs="$(printf '%s' "$new" | uniq_lines)"
}
show() { local s="${1//$NLC/ }"; s="${s//$UNK/...}"; printf '%s' "${s:0:60}"; }

# read_push <index of the first word after push> <push.default override>
read_push() {
  local k t w rem del=0 plain
  local -a pos=()
  for ((k=$1; k<${#tok[@]}; k++)); do
    t="${tok[$k]}"
    if ! is_word "$k"; then pblock "the push holds '$(show "$t")', which is only known when it runs"; return 0; fi
    plain="$EX"
    case "$t" in *'$'*|*'`'*)   # a variable can hold an option
      case "$NL$EX" in *"$NL"-*) case "$EX" in *"$NL"*) pblock "the push holds '$(show "$t")', which can be an option" ;; *) t="$EX" ;; esac ;; esac ;;
    esac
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
      -*) pblock "git push option '$(show "$t")' is not understood" ;;
      '}') ;;   # the end of a { } group on the same line
      '<<') k=$((k+1)) ;;   # a heredoc and its delimiter
      *) pos+=("$plain") ;;
    esac
  done
  rem="${pos[0]:-}"; rem="${rem##*"$NL"}"
  # a transport-helper remote (ext::<command>, fd::, ...) runs a program
  case "$rem" in *::*) pblock "git push to '$rem' runs a transport helper" ;; esac
  if [ "${#pos[@]}" -ge 2 ]; then
    for ((k=1; k<${#pos[@]}; k++)); do
      while IFS= read -r w; do
        if [ "$del" = 1 ]; then addpush "$rem" "$2" ":$w"
        else addpush "$rem" "$2" "$w"; bare_ok "$w"; fi   # an unset variable leaves a push of the current branch
      done <<< "${pos[$k]}"
    done
    return 0
  fi
  [ "$del" = 0 ] || pblock "git push --delete names no branch"
  addpush "$rem" "$2" ""; bare_ok ""
}
bare_ok() {   # bare_ok <refspec>: a push of the current branch needs to know where it runs
  local d save
  case "$1" in ''|HEAD|@|HEAD:|@:) ;; *) return 0 ;; esac
  [ -z "$wrapper" ] || pblock "'$wrapper' runs the push, and the branch is not named"
  # A re-pointed push may still leave from where the call began: judge that branch too.
  if [ -n "$tamper$ptamper" ]; then save="$dirs"; dirs="$start_dirs"; addpush "" "" ""; dirs="$save"; fi
}

# git_step <subcommand> <its index>: what a git command that is not a push leaves for a later one.
git_step() {
  local sub="$1" j="$2" k t nb="" new=0 paths=0 n=0 key="" d
  for ((k=j+1; k<${#tok[@]}; k++)); do case "${tok[$k]}" in -h|--help) return 0 ;; --) break ;; esac; done
  case "$sub" in
    commit|merge|cherry-pick|am|pull|revert|reset) late=1 ;;
    rebase)   # git rebase <upstream> <branch> switches to <branch>
      late=1
      for ((k=j+1; k<${#tok[@]}; k++)); do
        case "${tok[$k]}" in --onto|-x|--exec|-s|--strategy|-X|--strategy-option|-C) k=$((k+1)) ;; -*) ;; *) n=$((n+1)); nb="${tok[$k]}" ;; esac
      done
      [ "$n" -lt 2 ] || { expand "$nb"; switch_to "$EX"; } ;;
    checkout|switch)
      for ((k=j+1; k<${#tok[@]}; k++)); do
        t="${tok[$k]}"
        case "$t" in
          -b|-B|-c|-C|--create|--force-create|--orphan) nb="${tok[$((k+1))]:-}"; new=1; retrack=1; break ;;
          --create=*|--force-create=*|--orphan=*) nb="${t#*=}"; new=1; retrack=1; break ;;
          -[a-zA-Z]*[bBcC]) nb="${tok[$((k+1))]:-}"; new=1; retrack=1; break ;;   # -qb name
          -t|--track|--track=*) retrack=1; key=track ;;
          --) [ "$((k+1))" -ge "${#tok[@]}" ] || paths=1 ;;   # with nothing after it, it names no path
          -?*) ;;
          *) n=$((n+1)); [ -n "$nb" ] || nb="$t" ;;
        esac
      done
      [ "$new" = 1 ] || { [ "$n" = 1 ] && [ "$paths" = 0 ]; } || return 0   # `git checkout <ref> -- <path>` keeps the branch
      expand "$nb"
      if [ "$new" = 0 ]; then
        case "$EX" in -|*@\{*) EX="$UNK" ;; esac
        [ "$key" != track ] || EX="${EX#*/}"
        # `git checkout <file>` keeps the branch, unless a branch has that name too
        if [ "$sub" = checkout ]; then
          d="${dirs%%"$NL"*}"
          if [ -e "$d/$EX" ]; then git -C "$d" show-ref -q --verify "refs/heads/$EX" 2>/dev/null || return 0; switch_to "$EX"; settle; return 0; fi
        fi
      fi
      switch_to "$EX" ;;
    branch)
      for ((k=j+1; k<${#tok[@]}; k++)); do
        case "${tok[$k]}" in
          -m|-M|--move) new=1 ;;
          -u|-u?*|--set-upstream-to|--set-upstream-to=*|--unset-upstream|-t|--track|--track=*) retrack=1 ;;
          -*) ;;
          *) n=$((n+1)); nb="${tok[$k]}" ;;
        esac
      done
      [ "$new" = 0 ] || [ -z "$nb" ] || { expand "$nb"; switch_to "$EX"; [ "$n" = 1 ] || settle; } ;;   # `-m <old> <new>` may rename another branch
    stash) [ "${tok[$((j+1))]:-}" != branch ] || { expand "${tok[$((j+2))]:-}"; switch_to "$EX"; } ;;
    symbolic-ref) case " ${tok[*]:$j} " in *" HEAD refs/"*) taint "git symbolic-ref moves the current branch" ;; esac ;;
    remote)
      case "${tok[*]:$((j+1))}" in
        *--mirror*) taint "git remote --mirror makes every push a mirror" ;;
        set-head*-a*) ;;
        set-head*) taint "git remote set-head changes the default branch name" ;;
        rename*) taint "git remote rename moves push settings" ;;
      esac ;;
    config)
      for ((k=j+1; k<${#tok[@]}; k++)); do
        t="${tok[$k]}"
        case "$t" in
          --get*|--list|-l|get|list|--unset*|unset) return 0 ;;
          --edit|-e|edit|--remove-section|--rename-section|remove-section|rename-section) taint "git config $t rewrites git config"; return 0 ;;
          -f|--file|--blob|--type|--comment) k=$((k+1)) ;;
          -*|set) ;;
          *) n=$((n+1)); [ -n "$key" ] || key="$t" ;;
        esac
      done
      [ "$n" -ge 2 ] || return 0
      expand "$key"
      while IFS= read -r key; do
        case "$(printf '%s' "$key" | tr 'A-Z' 'a-z')" in alias.*) aliased=1 ;; esac
        if cfg_risky "$key"; then taint "an earlier step sets git config $(show "$key")"; fi
      done <<< "$EX" ;;
  esac
  # An option whose value git runs.
  for ((k=j+1; k<${#tok[@]}; k++)); do
    case "${tok[$k]}" in
      -x|--exec) nest "${tok[$((k+1))]:-}" ;;
      foreach|run) d="$dirs"; dirs="$UNK"; nest "${tok[*]:$((k+1))}"; dirs="$d"; return 0 ;;
      --exec=*) nest "${tok[$k]#*=}" ;;
      -x?*) nest "${tok[$k]#-x}" ;;
      -O*|--open-files-in-pager=*) opaque "${tok[$k]}" "git $sub" ;;
    esac
  done
}

# read_gh <index of gh>: gh pr create (a PR for the current branch or --head), gh pr merge and the gh api calls
# that merge or move a branch.
read_gh() {
  local k t v stage=0 verb="" selk="" repo="" head="" host="" valued="" c w
  for ((k=$1+1; k<${#tok[@]}; k++)); do
    t="${tok[$k]}"; v="${tok[$((k+1))]:-}"
    case "$t" in
      --repo) repo="$v"; k=$((k+1)); continue ;;
      --repo=*) repo="${t#--repo=}"; continue ;;
      --hostname) host="$v"; k=$((k+1)); continue ;;
      -R) repo="$v"; k=$((k+1)); continue ;;
      -R?*) repo="${t#-R}"; continue ;;
    esac
    if [ "$stage" = 0 ]; then
      case "$t" in -*) continue ;; esac
      case "$t" in
        pr) stage=1; continue ;;
        api) read_gh_api $((k+1)); return 0 ;;
        alias) case "$v" in set|import) aliased=1 ;; esac; return 0 ;;
        issue|repo|run|workflow|release|auth|browse|gist|project|search|secret|variable|label|status|cache|config|extension|org|ruleset|codespace|attestation|event|agent-task|preview|completion|gpg-key|ssh-key) return 0 ;;
        *) [ "$aliased" = 0 ] || mblock "gh $t can run an alias defined in the same call"; return 0 ;;
      esac
    fi
    if [ "$stage" = 1 ]; then
      case "$t" in -*) continue ;; esac
      is_word "$k" || EX="$UNK"
      case "$NL$EX$NL" in
        *"$UNK"*) mblock "the gh pr command is only known when it runs"; return 0 ;;
        *"${NL}merge$NL"*) verb=merge; valued="AbFt" ;;
        *"${NL}create$NL"*|*"${NL}new$NL"*) verb=create; valued="aBbFHlmprtT" ;;
        *"${NL}checkout$NL"*|*"${NL}co$NL"*) retrack=1; switch_to "$UNK"; return 0 ;;
        *) return 0 ;;
      esac
      stage=2; continue
    fi
    case "$t" in
      --help|--disable-auto|--disable-auto=true) return 0 ;;
      --head) head="$v"; k=$((k+1)) ;;
      --head=*) head="${t#--head=}" ;;
      --title|--subject|--body|--body-file|--author-email|--match-head-commit|--base|--assignee|--label|--milestone|--project|--reviewer|--template|--recover) k=$((k+1)) ;;
      --*) ;;
      -?*)   # a cluster of short flags: the first one that takes a value ends it
        t="${t#-}"
        while [ -n "$t" ]; do
          c="${t:0:1}"; t="${t:1}"
          [ "$c" != h ] || return 0
          case "$valued" in *"$c"*) [ -n "$t" ] || { t="$v"; k=$((k+1)); }; [ "$c" != H ] || head="$t"; t="" ;; esac
        done ;;
      '<<') k=$((k+1)) ;;
      '}') ;;
      *) [ -n "$selk" ] || selk="$k" ;;
    esac
  done
  [ "$stage" = 2 ] || return 0
  sawship=1
  if [ "$verb" = merge ]; then
    [ -z "$host" ] || mblock "gh runs against another host"
    EX=""
    if [ -n "$selk" ] && ! is_word "$selk"; then EX="$UNK"; fi
    while IFS= read -r w; do merge_pr "$w" "$repo" "$selk"; done <<< "$EX"
  elif [ -z "$head" ]; then
    while IFS= read -r w; do top "$w"; bget "$TOP"; while IFS= read -r c; do [ -z "$c" ] || heads="$heads$c$US$late$US$TOP${US}HEAD$NL"; done <<< "$BR"; done <<< "$dirs"
  else
    expand "$head"; top "${dirs%%"$NL"*}"
    while IFS= read -r w; do heads="$heads${UNK}$US$late$US$TOP$US$w$NL"; done <<< "$EX"
  fi
}
# merge_pr <pr> <repo> <set when a PR is named>: one merge, tied to one PR and one checkout.
merge_pr() {
  sawship=1
  expand "$2"; set -- "$1" "$EX" "$3"
  [ "$sawpush" = 0 ] || mblock "a push comes before the merge in the same call"
  if getvar GH_REPO >/dev/null || getvar GH_HOST >/dev/null; then mblock "GH_REPO or GH_HOST picks the repo"; fi
  case "$1" in *"$UNK"*|*[[:space:]]*) mblock "the PR is only known when the command runs" ;; '') [ -z "$3" ] || mblock "the PR is only known when the command runs" ;; esac
  case "$2" in *'$'*|*'`'*|*"$UNK"*|*[[:space:]]*) mblock "the repo is only known when the command runs" ;; esac
  case "$dirs" in *"$NL"*|*"$UNK"*) mblock "the directory it runs in is not certain" ;; esac
  top "$dirs"; [ -n "$TOP" ] || mblock "the directory it runs in is not certain"
  if [ -z "$1" ] && [ -n "$TOP" ]; then
    bget "$TOP"; [ "$BR" = "$(git -C "$TOP" symbolic-ref -q --short HEAD 2>/dev/null)$NL" ] || mblock "the branch changes earlier in the same call"
  fi
  extra="$extra@@MERGE ${1:--} ${2:--} $TOP$NL"
}
# read_gh_api <first index>: PUT .../pulls/<n>/merge is a PR merge. POST .../merges, a ref update and the graphql
# merge mutations move a branch with no PR head to check.
read_gh_api() {
  local k t v m="" ep="" post=0 all rest
  for ((k=$1; k<${#tok[@]}; k++)); do
    t="${tok[$k]}"; v="${tok[$((k+1))]:-}"
    case "$t" in
      -X|--method) m="$v"; k=$((k+1)) ;;
      -X?*) m="${t#-X}" ;;
      --method=*) m="${t#--method=}" ;;
      -f|-F|--field|--raw-field|--input) post=1; k=$((k+1)) ;;
      -f?*|-F?*|--field=*|--raw-field=*|--input=*) post=1 ;;
      -H|--header|-q|--jq|-t|--template|--cache|-p|--preview|--hostname) k=$((k+1)) ;;
      -*) ;;
      *) [ -n "$ep" ] || ep="$t" ;;
    esac
  done
  [ -n "$m" ] || { m=GET; [ "$post" = 0 ] || m=POST; }
  expand "$ep"; ep="${EX%%"$NL"*}"; ep="${ep%%\?*}"; all="${tok[*]}"
  expand "$m"; m="$(printf '%s' "$EX" | tr 'a-z' 'A-Z')"
  case "$ep" in
    graphql) [[ $all =~ (mergePullRequest|enablePullRequestAutoMerge|mergeBranch|updateRef|createCommitOnBranch) ]] || return 0
             sawship=1; mblock "a graphql ${BASH_REMATCH[1]} names no PR head the gate can read" ;;
    *pulls/*/merge)
      [ "$m" != GET ] && [ "$m" != HEAD ] || return 0
      rest="${ep#/}"; rest="${rest#repos/}"; t="${rest#*/pulls/}"; rest="${rest%%/pulls/*}"
      case "$rest" in *'{'*) rest="" ;; esac
      merge_pr "${t%/merge}" "$rest" 1 ;;
    */merges) [ "$m" = GET ] || { sawship=1; mblock "gh api merges a branch with no PR"; } ;;
    */git/refs/heads/*)
      [ "$m" != GET ] && [ "$m" != HEAD ] || return 0
      t="${ep#*/git/refs/heads/}"
      if is_default "$t" origin || could_be_default "$t" origin; then sawship=1; mblock "gh api moves the branch '$(show "$t")' directly"; fi ;;
  esac
}

# env_step <NAME=value> <1 when it prefixes a command>: an assignment, and what it does to a later push.
ASSIGN_RE='^([A-Za-z_][A-Za-z0-9_]*)(\[[^]]*\])?([+]?)=(.*)$'
env_step() {
  [[ $1 =~ $ASSIGN_RE ]] || return 0
  local name="${BASH_REMATCH[1]}" odd="${BASH_REMATCH[2]}${BASH_REMATCH[3]}" val="${BASH_REMATCH[4]}" v vctx="" why=""
  # a prefix of a command, or a step in a pipe or the background, sets nothing for later steps
  if [ "$2" = 1 ] || [ "$piped" = 1 ]; then vctx=x; fi
  # an array, an element or an append: the value is not this text alone
  if [ -n "$odd" ] || { [ -z "$val" ] && [ "$term" = "(" ]; }; then setvar "$name" "$UNK"
  else expand "$val"; while IFS= read -r v; do setvar "$name" "$v"; done <<< "$EX"; fi
  case "$name" in
    GIT_CONFIG_NOSYSTEM) ;;
    IFS) why="IFS is set, so words split in another place" ;;
    GIT_CONFIG*|GIT_DIR|GIT_COMMON_DIR|GIT_NAMESPACE|GIT_EXEC_PATH|HOME|XDG_CONFIG_HOME)
      [ "$val" = /dev/null ] || why="$name is set, so git reads other config" ;;
  esac
  if [ "$2" = 1 ]; then ptamper="${why:-$ptamper}"; opaque "$val" "$name"   # an editor, pager or ssh command in the environment is run
  elif [ -n "$why" ]; then tamper="$why"; fi
}

GITFILE_RE='(^|/)\.git(/|$)|gitconfig$|(^|/)git/config$'
GITCODE_RE='\.git/(config|hooks|HEAD|refs)|\.gitconfig'
git_file() {   # git_file <path>: a write there changes git config, hooks or refs
  case "$1" in *.lock|*://*) return 1 ;; esac
  expand "$1"
  local p d
  while IFS= read -r p; do
    [[ $p =~ $GITFILE_RE ]] && return 0
    case "$p" in *"$UNK"*config|*"$UNK"*/hooks/*) return 0 ;; /*) ;; *) while IFS= read -r d; do [[ $d =~ $GITFILE_RE ]] && return 0; done <<< "$dirs" ;; esac
  done <<< "$EX"
  return 1
}

KNOWN_WRAP=" nice timeout gtimeout stdbuf gstdbuf ionice caffeinate env sudo doas setsid arch chronic unbuffer script "
# read_at <index>: the command that starts at that word. Sets runs=shell when it is a shell that reads stdin.
read_at() {
  local i="$1" n=${#tok[@]} first word k v t save
  # assignments, and the keywords and wrappers that only start the next command
  while [ "$i" -lt "$n" ]; do
    case "${tok[$i]}" in
      if|while|until|'{') open_block; i=$((i+1)) ;;
      else|elif) close_block; open_block; i=$((i+1)) ;;
      'fi'|'done'|'esac'|'}') close_block; i=$((i+1)) ;;
      '!') negated=1; i=$((i+1)) ;;
      do|then|time|command|builtin|exec|nohup|noglob|nocorrect|coproc) i=$((i+1)) ;;
      *) [[ ${tok[$i]} =~ $ASSIGN_RE ]] || break
         env_step "${tok[$i]}" "$(( i + 1 < n ))"; i=$((i+1)) ;;
    esac
  done
  [ "$i" -lt "$n" ] || return 0
  first="${tok[$i]}"; word="${first##*/}"   # /usr/bin/git is git
  case "$names" in *"/$word/"*) pblock "'$word' runs an alias defined in the same call"; return 0 ;; esac
  case "$word" in
    cp|mv|ln|tee|install|rsync|sed|perl|chmod|dd|truncate) for t in "${tok[@]:$i}"; do ! git_file "$t" || wrote=1; done ;;
  esac
  case "$word" in
    git-*) tok[$i]=git; tok=("${tok[@]:0:$((i+1))}" "${word#git-}" ${tok[@]+"${tok[@]:$((i+1))}"}); flg=("${flg[@]:0:$((i+1))}" 0 ${flg[@]+"${flg[@]:$((i+1))}"}); read_git "$i" ;;
    git) if [ "$term" = "(" ] && [ "$((i+1))" = "$n" ]; then tamper="git is redefined as a function"; else read_git "$i"; fi ;;
    gh) read_gh "$i" ;;
    cd|pushd)
      [ "$piped" = 0 ] || return 0   # in a pipe it moves nothing
      k=$((i+1)); while [ "$k" -lt "$n" ]; do case "${tok[$k]}" in -P|-L|-q|--) k=$((k+1)) ;; *) break ;; esac; done
      expand "${tok[$k]:-}"; enter "$EX" ;;
    popd) enter - ;;
    case) open_block ;;
    unset) for ((k=i+1; k<n; k++)); do setvar "${tok[$k]}" ""; done ;;
    set) case "${tok[$((i+1))]:-}" in --|[!-+]*) setvar 1 "$UNK" ;; esac ;;
    alias)
      for ((k=i+1; k<n; k++)); do
        case "${tok[$k]}" in git=*) tamper="an alias stands in for git" ;; *=*) has_git "${tok[$k]#*=}" && names="$names${tok[$k]%%=*}/" ;; esac
      done ;;
    function) [ "${tok[$((i+1))]:-}" != git ] || tamper="git is redefined as a function"
              [ "${tok[$((i+2))]:-}" != '{' ] || read_at $((i+2)) ;;   # its body starts on the same line
    at|batch) runs=shell ;;   # a shell runs its stdin later
    export|declare|local|readonly|typeset) for ((k=i+1; k<n; k++)); do env_step "${tok[$k]}" 0; done ;;
    read|mapfile|readarray) for ((k=i+1; k<n; k++)); do case "${tok[$k]}" in -*) ;; *) setvar "${tok[$k]}" "$UNK"; [ -z "$carry" ] || setvar "${tok[$k]}" "${carry%"$NL"}" ;; esac; done ;;
    for|select)
      open_block
      for ((k=i+3; k<n; k++)); do
        v=0; is_word "$k" || v=1
        if [ "$v" = 1 ]; then setvar "${tok[$((i+1))]}" "$UNK"
        else while IFS= read -r v; do setvar "${tok[$((i+1))]}" "$v"; done <<< "$EX"; fi
      done ;;
    source|.) ! has_push "$bods" || pblock "'$word' runs push text the gate cannot read"; nest_lines "$written"; forget_vars
              case "${tok[$((i+1))]:-}" in -|/dev/stdin|/dev/fd/0) runs=shell ;; esac ;;
    trap) nest "${tok[$((i+1))]:-}" ;;
    eval)
      v="${tok[*]:$((i+1))}"
      case " ${flg[*]:$((i+1))} " in *' 2 '*|*' 3 '*) nest "$v" eval ;; *) run_string "$v" eval ;; esac   # single-quoted text expands when it runs
      forget_vars ;;
    printf) if [ "${tok[$((i+1))]:-}" = -v ]; then setvar "${tok[$((i+2))]:-}" "$UNK"; setvar "${tok[$((i+2))]:-}" "${tok[*]:$((i+3))}"; fi ;;
    sed) v="${tok[*]:$((i+1))}"; if has_push "$v" && [[ $v =~ $SED_E_RE ]]; then pblock "a sed script runs push text"; fi ;;
    echo|cat|grep|egrep|fgrep|rg|jq|head|tail|cut|sort|wc|tee|test|'['|'[['|:|true|false|return|exit|sleep|mkdir|touch|ls|rm) ;;   # runs nothing
    orca) [ "${tok[$((i+1))]:-}" = orchestration ] || opaque "${tok[*]}" orca ;;
    ssh)   # another machine: its directory and branch are unknown
      save="$dirs"; dirs="$UNK"
      for ((k=i+1; k<n; k++)); do
        case "${tok[$k]##*/}" in
          *[[:space:]]*|*"$NLC"*) nest "${tok[$k]}" ;;
          git) read_git "$k"; break ;;
          gh) read_gh "$k"; break ;;
          '<<') return 0 ;;   # the heredoc that follows runs there
        esac
      done
      dirs="$save" ;;
    env) read_env $((i+1)) ;;
    bash|sh|zsh|dash|ksh|fish) read_shell "$i" ;;
    xargs|parallel|find) read_feeder "$i" "$word" ;;
    python|python[0-9]*|perl|ruby|node|deno|bun|php|osascript|awk|gawk|mawk) read_code "$i" "$word" ;;
    *'$'*|*'`'*|*"$UNK"*) read_unnamed "$i" ;;
    *) read_wrapped "$i" "$word" ;;
  esac
}
has_git() { [[ $1 =~ (^|[^[:alnum:]_-])(git|gh|push|merge)([^[:alnum:]_-]|$) ]]; }

# run_string <text> [eval]: a shell runs this text.
run_string() {
  local v
  expand "$1"; v="$EX"
  if has_push "$bods"; then case "$1" in *'$('*|*'`'*) pblock "a shell runs push text built by another command"; return 0 ;; esac; fi
  while IFS= read -r v; do
    case "$v" in
      "$UNK") case "$1" in *'$('*|*'`'*) ;; *) pblock "a shell runs '$(show "$1")', which is only known when it runs" ;; esac ;;
      *) nest "$v" "${2:-}" ;;
    esac
  done <<< "$v"
}

# read_shell <index> [fed]: a shell. With -c it runs its string; with a file, its other words are data.
POSITIONAL_RE='\$[0-9@*#]|\$\{[0-9@*#]'
read_shell() {
  local g=$(($1 + 1)) n=${#tok[@]} c=0 t
  while [ "$g" -lt "$n" ]; do
    t="${tok[$g]}"
    case "$t" in
      --) g=$((g+1)); break ;;
      --version|--help) return 0 ;;
      --rcfile|--init-file) g=$((g+2)) ;;
      --*) g=$((g+1)) ;;
      -?*|+?*)
        case "$t" in -*c*) c=1 ;; esac
        case "$t" in *[oO]) g=$((g+2)) ;; *) g=$((g+1)) ;; esac ;;   # -o pipefail, -euo pipefail, -O extglob
      *) break ;;
    esac
  done
  if [ "$c" = 1 ]; then
    if [ "$g" -ge "$n" ]; then pblock "a shell runs text the gate cannot read"; return 0; fi
    t="${tok[*]:$g}"
    if [[ ${tok[$g]} =~ $POSITIONAL_RE ]] && has_push "${t//$NLC/ }"; then pblock "a shell builds its push from arguments"; return 0; fi
    # a single-quoted string sees only exported names, so a value set here may be unset there
    if [ "${flg[$g]:-0}" -ge 2 ]; then t="$ctx"; ctx="~"; nest "${tok[$g]}"; ctx="$t"; else run_string "${tok[$g]}"; fi
    return 0
  fi
  case "${tok[$g]:-}" in
    ''|-|/dev/stdin|'<<') runs=shell; [ "${tok[$g]:-}" != '<<' ] || runs=heredoc ;;
    '<('*) ! has_push "$bods" || pblock "a shell runs push text the gate cannot read" ;;
    *) case " ${tok[*]} " in *' << '*) runs=heredoc ;; esac; nest_lines "$written" ;;
  esac
  # `bash -s <args> <<EOF` reads stdin too
  case " ${tok[*]:$1} " in *' -s '*) [ "$runs" = heredoc ] || runs=shell ;; esac
}

# read_env <index>: env's own options, then the command.
read_env() {
  local i="$1" n=${#tok[@]} t save="$dirs"
  while [ "$i" -lt "$n" ]; do
    t="${tok[$i]}"
    case "$t" in
      -C|--chdir) expand "${tok[$((i+1))]:-}"; git_dir "$EX"; i=$((i+2)) ;;
      --chdir=*) expand "${t#--chdir=}"; git_dir "$EX"; i=$((i+1)) ;;
      -C?*) expand "${t#-C}"; git_dir "$EX"; i=$((i+1)) ;;
      -S|--split-string) nest "${tok[$((i+1))]:-} $(words_from $((i+2)))"; dirs="$save"; return 0 ;;
      -S?*) nest "${t#-S} $(words_from $((i+1)))"; dirs="$save"; return 0 ;;
      --split-string=*) nest "${t#--split-string=} $(words_from $((i+1)))"; dirs="$save"; return 0 ;;
      -u|-P|--unset) i=$((i+2)) ;;
      -*) i=$((i+1)) ;;
      *) [[ $t =~ $ASSIGN_RE ]] || break; env_step "$t" 1; i=$((i+1)) ;;
    esac
  done
  [ "$i" -ge "$n" ] || read_at "$i"
  dirs="$save"
}

# read_feeder <index> <program>: xargs, parallel and find add words of their own to the command they run.
read_feeder() {
  local k n=${#tok[@]}
  for ((k=$1+1; k<n; k++)); do
    case "${tok[$k]##*/}" in
      git|git-push) case " ${tok[*]:$((k+1))} " in *' push '*|*' send-pack '*|'  ') pblock "$2 adds words to the push that the gate cannot read" ;; esac; [ "${tok[$k]##*/}" != git-push ] || pblock "$2 adds words to the push"; return 0 ;;
      gh) case " ${tok[*]:$((k+1))} " in *' merge '*|*'/merge '*|'  ') mblock "$2 picks the PR" ;; esac; return 0 ;;
      bash|sh|zsh|dash|ksh|fish) if has_push "${tok[*]:$k}" && [[ "${tok[*]:$k}" == *'{}'* ]]; then pblock "$2 adds words to the push that the gate cannot read"; mblock "$2 picks the PR"; fi; read_shell "$k"; runs=""; return 0 ;;
    esac
  done
}

# GNU sed runs text with its e command or the e flag of s///.
SED_E_RE='(^|[]0-9$/;{}! ])e[[:space:]]+[^[:space:]]*(git|gh|sh)[[:space:]]|/[gpIiMm0-9]*e[gpIiMm0-9]*($|[[:space:];}])'
# read_code <index> <interpreter>: an inline program that starts a push is refused; its text cannot be followed.
RUNS_RE='system|subprocess|popen|exec|spawn|run\(|call\(|do shell script|`'
read_code() {
  local k t prev=""
  case "$2" in awk|gawk|mawk|osascript) prev=-e ;; esac
  for ((k=$1+1; k<${#tok[@]}; k++)); do
    t="${tok[$k]}"
    case "$prev" in
      -*[ceEpr]|--eval|--print)
        ! [[ $t =~ $GITCODE_RE ]] || [[ ! $t =~ (open|write|print|system|exec|fs\.) ]] || wrote=1
        if has_push "${t//$NLC/ }" && [[ $t =~ $RUNS_RE ]]; then pblock "a $2 program runs a push the gate cannot read"; mblock "a $2 program runs the merge"; fi ;;
      *) opaque "$t" "$2" ;;
    esac
    case "$2" in awk|gawk|mawk|osascript) ;; *) prev="$t" ;; esac
  done
}

# read_unnamed <index>: the command word is a variable or a substitution. `${TOOL:-orca}` is read as orca: the
# call names the program it means.
read_unnamed() {
  local i="$1" w next="${tok[$(($1+1))]:-}" named=""
  expand "${tok[$i]}"
  while IFS= read -r w; do case "$w" in ''|*"$UNK"*) ;; *) named=1 ;; esac; done <<< "$EX"
  while IFS= read -r w; do
    case "$w" in
      '') [ -z "$next" ] || read_at $((i+1)) ;;
      *"$UNK"*)
        case "$next" in
          push|send-pack) tok[$i]=git; read_git "$i" ;;
          pr|api) tok[$i]=gh; read_gh "$i" ;;
          *) case "$w" in *git-push) pblock "git-push is run by path" ;; esac
             ! has_push "$bods" || [ -n "$named" ] || pblock "the command is push text that another command prints"
             if [ -z "$named" ] && { has_push "${tok[*]:$((i+1))}" || has_push "$vars"; }; then pblock "the command '$(show "${tok[$i]}")' is only known when it runs"; fi ;;
        esac ;;
      *) nest "$w $(words_from $((i+1)))" ;;
    esac
  done <<< "$EX"
}

# read_wrapped <start> <program>: a program in front of another command (nice, timeout, sudo ...), or one the
# parser does not know.
read_wrapped() {
  local i="$1" k g n=${#tok[@]}
  case "$wfiles" in *"/$2/"*) nest_lines "$written" ;; esac
  for ((k=i+1; k<n; k++)); do
    case "${tok[$k]##*/}" in
      git|git-push|gh|bash|sh|zsh|dash|ksh|fish|env|xargs)
        for ((g=i+1; g<k; g++)); do env_step "${tok[$g]}" 1; done
        case "$KNOWN_WRAP" in *" $2 "*) ;; *) wrapper="$2" ;; esac
        read_at "$k"; wrapper=""; return 0 ;;
    esac
  done
  for ((k=i+1; k<n; k++)); do opaque "${tok[$k]}" "$2"; done
}

ASSIGN_OP_RE='\$\{([A-Za-z_][A-Za-z0-9_]*)(:|::)?='
SEGS="$(printf '%s\n' "$cmd" | split_segments)" || SEGS="@@UNPARSED"
if [ "$SEGS" = "@@UNPARSED" ] || { [ -z "$SEGS" ] && [ -n "${cmd//[[:space:]]/}" ]; }; then
  # A quote the parser cannot close. Nothing in it is certain, so push text is refused; the line-by-line read
  # below only looks for a push that names a default branch, which is refused in any repo.
  ! has_push "$cmd" || { sawship=1; pblock "the command has a quote the gate cannot close"; }
  SEGS=""
  while IFS= read -r l; do
    read -ra fw <<< "${l//[\"\']/}"; ws=""; for t in ${fw[@]+"${fw[@]}"}; do ws="$ws${ws:+$RS}$t"; done
    [ -z "$ws" ] || SEGS="$SEGS$ws$US$US$US$US;$NL"
  done <<< "$(printf '%s\n' "$cmd" | tr ';&|()' '\n\n\n\n\n')"
fi

prev=""; orseen=0; negated=0; piped=0; bods=""; gitmoved=0
while IFS="$US" read -r wrds flgs targets bodies term; do
  IFS="$RS" read -ra tok <<< "$wrds"; IFS="$RS" read -ra flg <<< "$flgs"
  runs=""; wrote=0; piped=0; negated=0; ptamper=""
  if [ -z "$wrds$targets$bodies" ] && [ "$prev" = ")" ]; then prev="$term"; continue; fi   # only the separator after a ( ) group
  case "$prev $term" in '|'*|*' |'|*' |&'|*' &') piped=1 ;; esac
  case "$prev" in '&&'|'||') chained=1 ;; '|'|'|&') ;; *) chained=0; chain=$((chain + 1)) ;; esac
  case "$prev" in
    '&&'|'|'|'|&'|'(') ;;
    '||') # `switch x || exit`: what follows runs only when the switch worked
          case "$orseen${tok[0]:-}" in 0exit|0return) dpend=""; bpend="" ;; *) settle ;; esac; orseen=1 ;;
    *) settle; orseen=0 ;;
  esac
  case "$prev" in '|'|'|&') ;; *) carry=""; carried=1 ;; esac

  bods="${bodies//$RS/ ; }"
  if [ -n "$bodies" ]; then
    IFS="$RS" read -ra bod <<< "$bodies"
    for b in ${bod[@]+"${bod[@]}"}; do nest "$b"; done
  fi
  IFS="$RS" read -ra tg <<< "$targets"
  for t in ${tg[@]+"${tg[@]}"}; do case "$t" in '<'*) ;; *) ! git_file "$t" || wrote=1 ;; esac; done
  for t in ${tok[@]+"${tok[@]}"}; do [[ $t =~ $ASSIGN_OP_RE ]] && setvar "${BASH_REMATCH[1]}" "$UNK"; done
  word="${tok[0]:-}"
  [ "${#tok[@]}" = 0 ] || read_at 0
  # The caller strips every heredoc it can read and keeps one only when a shell reads it. Any other opener left
  # here means the lines after it are text or commands, and the parser cannot tell which.
  case "$runs $RS$wrds$RS" in heredoc*|*"${RS}ssh$RS"*) ;; *"$RS<<$RS"*) ! has_push "$cmd" || pblock "the command has a heredoc the gate cannot read" ;; esac
  if [ "$wrote" = 1 ]; then
    taint "an earlier step writes into .git or a git config file"
    ! has_push "${wrds//$RS/ }" || pblock "push text is written into a git config file or hook"
  fi

  # A shell that reads its commands from stdin: a here-string, a pipe, or something the parser cannot see.
  if [ "$runs" = shell ]; then
    case "$targets" in
      *'<<<'*) for t in "${tg[@]}"; do case "$t" in '<<<'*) run_string "${t#<<<}" ;; esac; done ;;
      '<'*) nest_lines "$written" ;;
      *) if [ "$carried" = 1 ] && [ -n "$carry" ]; then nest_lines "$carry"; else pblock "a shell runs text the gate cannot read"; fi ;;
    esac
  fi
  # What this step prints into a pipe or a file. Only a plain echo, or printf with no format, is literal.
  text=""
  case "$word" in
    echo|printf)
      for ((k=1; k<${#tok[@]}; k++)); do expand "${tok[$k]}"; case "$EX" in *"$UNK"*|*"$NL"*) carried=0 ;; -[neE]*) ;; *) text="$text${text:+ }$EX" ;; esac; done
      case "$word$text" in printf*%*) carried=0 ;; esac
      carry="$text$NL" ;;
    tee|cat) [ "${#tok[@]}" = 1 ] || [ "$word" = tee ] || carried=0; text="$carry" ;;
    *) carried=0 ;;
  esac
  if has_push "$text"; then
    for t in ${tg[@]+"${tg[@]}"}; do case "$t" in '<'*) ;; *) written="$written$text$NL"; wfiles="$wfiles${t##*/}/" ;; esac; done
    if [ "$word" = tee ]; then written="$written$text$NL"; for t in "${tok[@]:1}"; do wfiles="$wfiles${t##*/}/"; done; fi
  fi

  [ "$piped" = 0 ] && [ "$negated" = 0 ] || settle
  case "$term" in
    '(') stack="${dirs//$NL/$RS}$US${dpend//$NL/$RS}$US${bpend//$NL/$RS$RS}$NL$stack"; dpend=""; bpend=""; open_block ;;
    ')') close_block   # with no ( before it, this is a case pattern: the next branch
         if [ -n "$stack" ]; then
           # a subshell's cd ends with it; its branch changes stay
           settle; IFS="$US" read -r d0 dp0 bp0 <<< "${stack%%"$NL"*}"; stack="${stack#*"$NL"}"
           dirs="${d0//$RS/$NL}"; dpend="${dp0//$RS/$NL}"; bpend="${bp0//$RS$RS/$NL}"
         else open_block; fi ;;
  esac
  prev="$term"
done <<< "$SEGS"
settle

# Default-branch pass first, over every push: a later unreadable refspec must not hide a push to the
# default branch, and a default push is reported in any repo. refs collects "branch US late US root US src:dst US
# remote" lines, the pushes as git resolves them.
refs=""
dest() {   # dest <dst> <branch>: the branch name a refspec destination lands on (git expands heads/x and @)
  local d="${1#refs/heads/}"; d="${d#heads/}"
  case "$d" in HEAD|@) d="$2" ;; esac
  printf '%s' "$d"
}
mapped() {   # mapped <branch> <remote.x.push lines>: where the configured refspecs send a branch pushed by name
  local s src dst
  while IFS= read -r s; do
    s="${s#+}"; case "$s" in *:*) ;; *) continue ;; esac
    src="${s%%:*}"; dst="${s#*:}"; src="${src#refs/heads/}"
    case "$src" in
      *'*'*) case "$1" in "${src%%\**}"*"${src#*\*}") src="${1#"${src%%\**}"}"; printf '%s\n' "${dst/\*/$src}" ;; esac ;;
      "$1") printf '%s\n' "$dst" ;;
    esac
  done <<< "$2"
}
while IFS="$US" read -r rem b lt root pdo rt r; do
  [ -n "$rem$b$lt" ] || continue
  if [ -z "$rem" ]; then
    rem="$(gcfg "branch.$b.pushRemote")"; [ -n "$rem" ] || rem="$(gcfg remote.pushDefault)"
    [ -n "$rem" ] || rem="$(gcfg "branch.$b.remote")"; rem="${rem:-origin}"
  fi
  conf="$(git -C "${root:-/nonexistent}" config --get-all "remote.$rem.push" 2>/dev/null || true)"
  pd="${pdo:-$(gcfg push.default)}"; list="$r"
  case "$pd" in *"$UNK"*|*"$NL"*) pblock "push.default is only known when the command runs" ;; esac
  case "$r" in
    '')
      if [ -n "$conf" ]; then list="$conf"
      else
        case "$pd" in
          nothing) continue ;;
          upstream|tracking)
            [ "$rt" = 0 ] || pblock "the upstream of the branch changes in the same call"
            up="$(gcfg "branch.$b.merge")"; list="HEAD:${up:-$b}" ;;
          matching)
            list=HEAD
            for m in main master production "$def0" "$(remote_head "$rem")"; do
              [ -n "$m" ] && git -C "$root" show-ref --verify -q "refs/heads/$m" 2>/dev/null && list="$list$NL$m:$m"
            done ;;
          *) list=HEAD ;;   # simple (git's default) and current push the branch of the same name
        esac
      fi ;;
    *:*|HEAD|@|+HEAD|+@) ;;
    *) m="${r#+}"; m="${m#refs/heads/}"
       while IFS= read -r up; do [ -z "$up" ] || list="$list$NL$m:$up"; done <<< "$(mapped "$m" "$conf")"
       case "$pd" in upstream|tracking)
         [ "$rt" = 0 ] || pblock "the upstream of the branch changes in the same call"
         up="$(gcfg "branch.$m.merge")"; [ -z "$up" ] || list="$list$NL$m:$up" ;;
       esac ;;
  esac
  while IFS= read -r r; do
    case "$r" in +*) force=1 ;; esac
    r="${r#+}"; d="${r#*:}"
    if [ -z "$d" ]; then pblock "a ':' refspec pushes every matching branch"; continue; fi
    case "$d" in *"$NLC"*) pblock "the refspec holds a line break" ;; esac
    d="$(dest "$d" "$b")"
    if is_default "$d" "$rem" || could_be_default "$d" "$rem"; then scratch_push "$root" "$rem" && { extra="$extra@@NONE$NL"; continue; }; fi
    if is_default "$d" "$rem"; then printf '@@DEFAULT-PUSH %s %s\n' "$d" "$rem"; exit 0; fi
    if could_be_default "$d" "$rem"; then
      case "${r#*:}" in
        HEAD|@)
          # Started on a default branch: read the push as one from there, in any repo.
          while IFS= read -r m; do
            top "$m"; [ -n "$TOP" ] || continue
            m="$(git -C "$TOP" symbolic-ref -q --short HEAD 2>/dev/null)"; root="$TOP"
            if is_default "$m" "$rem"; then printf '@@DEFAULT-PUSH %s %s\n' "$m" "$rem"; exit 0; fi
          done <<< "$start_dirs"
          pblock "it pushes the current branch of a place the gate cannot read, which could be the default branch" ;;
        *) pblock "the branch name '$(show "${r#*:}")' is only known when the command runs, and it could be the default branch" ;;
      esac
    fi
    refs="$refs$b$US$lt$US$root$US$r$US$rem$NL"
  done <<< "$list"
done <<< "$specs"

if [ "$depth" -gt 0 ]; then
  printf '%s' "$facts" | uniq_lines
  [ "$retrack" = 0 ] || echo @@RETRACK; [ "$aliased" = 0 ] || echo @@ALIAS; [ "$late" = 0 ] || echo @@LATE
fi
if [ -n "$pend$mpend" ]; then
  [ -z "$pend" ] || printf '@@BLOCK %s\n' "$pend"
  [ -z "$mpend" ] || printf '@@BLOCK-MERGE %s\n' "$mpend"
  exit 0
fi
[ "$sawship" = 1 ] || { printf '@@NONE\n'; exit 0; }
if [ "$force" = 1 ]; then printf '@@FORCE\n'; exit 0; fi
printf '%s' "$extra"

# resolve <branch> <late> <root> <src> <dst> <remote>: print one REF, UNSEEN or DELETE line.
resolve() {
  local b="$1" src="$4" dst sha="" br
  dst="$(show "$(dest "$5" "$b")")"
  if [ -z "$src" ]; then printf '@@DELETE %s %s\n' "$dst" "$6"; return 0; fi
  src="${src#refs/heads/}"; br="$dst"
  # HEAD on a branch an earlier step switches to: that branch's commit, or none yet when it is new.
  if [ "$src" = HEAD ] || [ "$src" = @ ]; then
    case "$b" in HEAD|*"$UNK"*) ;; *) br="$b"; git -C "${3:-/nonexistent}" show-ref --verify -q "refs/heads/$b" 2>/dev/null && src="$b" ;; esac
  elif git -C "${3:-/nonexistent}" show-ref --verify -q "refs/heads/$src" 2>/dev/null; then br="$src"; fi
  # Commits made earlier in the call, or another repo: there is nothing to read yet.
  if [ "$2" = 0 ] && [ "$3" = "$root0" ]; then sha="$(git -C "$3" rev-parse --verify -q "${src}^{commit}" 2>/dev/null)" || sha=""; fi
  if [ -z "$sha" ]; then printf '@@UNSEEN %s\n' "$dst"; else printf '@@REF %s %s\n' "$sha" "$br"; fi
}
while IFS="$US" read -r b lt root r rem; do
  [ -n "$r" ] || continue
  resolve "$b" "$lt" "$root" "${r%%:*}" "${r#*:}" "$rem"
done <<< "$refs" | uniq_lines
while IFS="$US" read -r b lt root h; do
  [ -n "$h" ] || continue
  if is_default "$(dest "$h" "$b")" origin; then echo @@DEFAULT; else resolve "$b" "$lt" "$root" "$h" "$h" origin; fi
done <<< "$heads" | uniq_lines
exit 0
