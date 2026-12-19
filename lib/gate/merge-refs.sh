#!/usr/bin/env bash
# kit-verb: merge-refs | finds every PR merge in the text of a shell call and names its PR number, or says it cannot, used by the ship-gate
# merge-refs.sh -- which PRs does a shell call merge? It reads the call as text, not as shell, so a function, a loop,
# xargs, `npx -c`, a script written in the same call or `tmux send-keys` cannot hide a merge.
#
# Usage: merge-refs.sh <command> <code> [<default-branch-name>] [<text>]
#   <code> is the command with heredoc bodies removed and quoted text blanked to `_` (the ship-gate builds it).
#   Empty means it could not be built: then no merge text counts as a mere mention.
#   <text> is <code> before the blanking, character for character. It shows which words are real arguments: a -R or
#   --repo counts only there, never in a message or a comment. Without it every merge is read as one in this repo.
#
# Output (the exit code is always 0):
#   @@NONE                      no merge text, or the call only mentions one (a commit message, a search, agent mail)
#   @@MERGE <number> <repo|->   one merge with its PR number written out, and the owner/name it names
#   @@MERGE - -                 a plain `gh pr merge` of the current branch, with nothing beside it that could change it
#   @@DIR <path|?>              the directory the merge runs in: one leading `cd <path>`, or `?` when it is not certain
#   @@UNSURE <reason>           merge text whose PR the gate cannot name
# No output means this script died; the ship-gate refuses that.
#
# A call only mentions a merge when the words sit in quoted text or a heredoc body and every command in the call is on
# a short list of programs that never run their text. Anything else counts as a merge.
set -uo pipefail
raw="${1:-}"; code="${2:-}"; def="${3:-}"; text="${4:-}"
unsure() { printf '@@UNSURE %s\n' "$*"; exit 0; }

# One view: continuations joined, quotes and backslashes dropped, list punctuation and $IFS read as spaces.
view="$(printf '%s\n' "$raw" | awk '{ while ($0 ~ /\\$/) { sub(/\\$/, ""); if ((getline nxt) > 0) $0 = $0 nxt; else break } print }' \
  | env LC_ALL=C sed -E -e 's/\$\{IFS[^}]*\}|\$IFS/ /g' -e "s/[\\\\\"']//g" -e 's/[],[]/ /g')" || view=""
[ -n "$view" ] || { [ -z "$raw" ] || unsure "its text could not be read"; echo @@NONE; exit 0; }

PR_RE='(^|[^[:alnum:]_])pr([[:space:]]+-[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*)?)*[[:space:]]+[{(]?merge([^[:alnum:]_-]|$)'
VERB_RE='(^|[^[:alnum:]_])pr[[:space:]]+[$%{]'                       # `gh pr $V 12`: the verb is only known at run time
API_RE='pulls/[^[:space:]]+/merge([^[:alnum:]_/-]|$)'
GQL_RE='mergePullRequest|enablePullRequestAutoMerge|enqueuePullRequest|mergeBranch'
BRANCH_RE='repos/[^[:space:]]+/merges([^[:alnum:]_/-]|$)|git/refs/heads/(main|master|production|[$]'"${def:+|$def}"')'
WRITE_RE='(^|[^[:alnum:]]|-X)([Pp][Uu][Tt]|[Pp][Oo][Ss][Tt]|[Pp][Aa][Tt][Cc][Hh])([^[:alnum:]]|$)|(^|[[:space:]])(-[fFd]|-X[[:space:]]*[$]|--(raw-)?field|--input|--data|--method[[:space:]=]+[$])'

BUILT="a gh api call writes to an address that is only known when it runs"
api=0; other=""
if [[ $view =~ $WRITE_RE ]]; then   # without a write method or a field, the API only reads
  [[ $view =~ $API_RE ]] && api=1
  [[ $view =~ $BRANCH_RE ]] && other="it changes the default branch through the GitHub API, with no PR"
fi
[[ $view =~ $GQL_RE ]] && other="a graphql merge names no PR number"
[[ $view =~ $VERB_RE && $view =~ (^|[^[:alnum:]_])merge([^[:alnum:]_]|$) ]] && other="the gh pr verb is only known when it runs"
[[ $view =~ (^|[^[:alnum:]_])gh[[:space:]]+([$%{]|alias[[:space:]]+(set|import)([[:space:]]|$)) && $view =~ (^|[^[:alnum:]_])(merge|PUT|put)([^[:alnum:]_]|$) ]] && other="a gh word is only known when it runs"
# The call as arguments: a quoted text is one word here, its spaces and separators turned to \002, and comments are gone.
# It has no heredoc bodies. Empty when <text> and <code> do not line up.
args="$(printf '%s\036%s' "$text" "$code" | awk '
  BEGIN { RS = "\036" } { t[NR] = $0 }
  END {
    if (NR != 2 || (n = length(t[1])) != length(t[2])) exit
    for (i = 1; i <= n; i++) {
      c = substr(t[2], i, 1); s = substr(t[1], i, 1)
      if (c == "\"" || c == "\047" || (c == "_" && s == "\\")) continue
      if (c == "_" && s !~ /[A-Za-z0-9._\/:=${}%?+@~*!^-]/) c = "\002"; else if (c == "_") c = s
      printf "%s", c
    }
  }' | env LC_ALL=C sed -E -e 's/(^|[[:space:];&|()])#.*$/\1/' -e 's/[],[]/ /g')" || args=""
# calls <readonly 0|1> [api]: 0 when every command in <code> is a program that never runs its text. readonly 1 asks for
# more: nothing that changes the branch either, with a plain `gh pr merge` allowed. `api` allows `gh api` too.
HOOK_RE='\.git/(hooks|config)|gitconfig|hooksPath|hooks/(pre|post|commit|prepare|update|push|reference)-|gh/config'
# GNU sed runs text with its e command or the e flag of s///.
sedok=1; [[ ! $view =~ (^|[^[:alpha:]])e[[:space:]]+[^[:space:]]*(gh|sh)[[:space:]]|/[gpIiMm0-9]*e[gpIiMm0-9]*($|[[:space:]\;}]) ]] || sedok=0
calls() {
  [ -n "$code" ] || return 1
  ! [[ $raw =~ $HOOK_RE ]] || return 1
  printf '%s\n' "$code" | env LC_ALL=C awk -v ro="$1" -v api="${2:-}" -v sedok="$sedok" '
    # certain <segment>: 0 when the step may run text that a substitution prints, or may add words to a gh api call.
    function certain(x,   q) {
      while (match(x, /^((if|then|elif|else|while|until|do|!|time)[ \t]+|[A-Za-z_][A-Za-z0-9_]*=[^ \t]*[ \t]+)/)) x = substr(x, RLENGTH + 1)
      if (x ~ /^"*[$]/) return 0                                  # $(...) or $x where a command starts
      if (x ~ /^"([ \t]|$)/) return x !~ /[$]/                     # the words behind a closed "$(...)"
      if (x !~ /^gh[ \t]+api([ \t]|$)/) return 1
      sub(/[ \t]\/?repos\/[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+\/[^ \t]*/, " ", x)   # the address is judged by itself
      if (x ~ /[$]$/) { q = x; if (gsub(/"/, "", q) % 2) sub(/[$]$/, "", x) }   # it ends in an open "$(
      return x !~ /[$]/                                          # an unquoted $x can split into more words
    }
    { s = s $0 "\n" }
    END {
      if (s ~ /--(exec|receive-pack|upload-pack|ext-diff|pre|open-files-in-pager|extcmd|compress-program)|[ \t]-O/) exit 1
      if (s ~ /(^|[^A-Za-z0-9_])([A-Z_]*(EDITOR|PAGER|BROWSER)|GIT_[A-Z_]*|GH_[A-Z_]*|ORCA_[A-Z_]*|PATH|BASH_ENV|ENV|VISUAL)=/) exit 1
      gsub(/\$\{[A-Za-z_][A-Za-z0-9_]*\}/, "$v", s)
      if (api != "") gsub(/\$\{#?[A-Za-z_][A-Za-z0-9_]*(:[0-9]+)*\}/, "$v", s)   # a length or a cut: it reads only
      if (api != "" && s ~ /`|\([ \t]*\)|(^|[^A-Za-z0-9_])IFS([^A-Za-z0-9_]|$)/) exit 1   # backticks, a function, IFS
      n = split(s, line, "\n"); s = ""
      for (i = 1; i <= n; i++) { sub(/(^|[ \t;&|()])#.*$/, "", line[i]); s = s line[i] "\n" }
      gsub(/[0-9]*>&[0-9-]/, " ", s); gsub(/&>/, " >", s)
      n = split(s, seg, /[;&|()`{}\n]/)
      for (i = 1; i <= n; i++) {
        t = seg[i]; sub(/^[ \t]+/, "", t)
        if (api != "" && !certain(t)) exit 1
        if (t == "\"$") exit 1               # "$(...)" as the command word
        if (t ~ /^"([ \t]|$)/) continue     # the closing quote of a "$(...)" argument
        sub(/[ \t$]+$/, "", t)
        while (match(t, /^(if|then|elif|else|while|until|do|!|time)[ \t]+/)) t = substr(t, RLENGTH + 1)
        while (match(t, /^[A-Za-z_][A-Za-z0-9_]*=[A-Za-z0-9_.\/:@%+,-]*[ \t]+/)) t = substr(t, RLENGTH + 1)
        if (t == "" || t ~ /^[A-Za-z_][A-Za-z0-9_]*=[^ \t]*$/ || t ~ /^(then|else|do|done|fi)([ \t]|$)/ || t ~ /^for[ \t]+[A-Za-z_][A-Za-z0-9_]*[ \t]+in([ \t]|$)/) continue
        if (api != "" && t ~ /^set([ \t]|$)/ && t !~ /^set[ \t]+-[eux]*(o[ \t]+pipefail)?$/) exit 1   # zsh: set -A NAME ..
        if (t ~ /^(echo|printf|cat|grep|egrep|fgrep|rg|head|tail|wc|sort|uniq|cut|tr|jq|ls|pwd|test|\[|\[\[|true|false|:|sleep|date|diff|cmp|basename|dirname|exit|set)([ \t]|$)/) continue
        if (t ~ /^gh[ \t]+(-R[ \t]+[^ \t]+[ \t]+)?(pr[ \t]+(create|edit|comment|review|view|list|checks|diff|ready|status|close|reopen)|issue|run|release|search|label)([ \t]|$)/) continue
        if (api != "" && (t == "<" || t ~ /^(gh[ \t]+api|comm)([ \t]|$)/)) continue   # "<" stands before a second <(...)
        if (ro) {
          if (t ~ /^cd[ \t]/) continue   # the caller judges the directory
          if (t ~ /^gh[ \t].*[ \t]merge([ \t]|$)/ && t !~ /[$]/) continue
          if (t ~ /^git[ \t]+(status|log|diff|show|fetch|rev-parse|ls-remote|ls-files|branch[ \t]+--show-current)([ \t]|$)/) continue
          exit 1
        }
        if (t ~ /^(cd|mkdir|touch|cp|mv|rm|tee)([ \t]|$)/) continue
        if (t ~ /^orca[ \t]+orchestration([ \t]|$)/) continue
        if (sedok && t ~ /^sed([ \t]|$)/) continue
        if (t ~ /^git[ \t]+(-C[ \t]+[^ \t]+[ \t]+)?(add|commit|status|log|diff|show|push|fetch|pull|switch|checkout|branch|tag|rev-parse|remote|ls-files|ls-remote|grep|merge|worktree|blame|rev-list|stash|mv|rm|restore)([ \t]|$)/) continue
        exit 1
      }
    }'
}
# certain_vars: the variables that surely hold a commit id, for a commit status write
# (repos/<owner>/<repo>/statuses/$SHA, with the repo written out). Such a variable is set once, as its own step, to a
# commit id, to the output of `gh pr view .. --json headRefOid -q .headRefOid` or to that of `git rev-parse HEAD`.
# Every command in the call must be one that cannot set a variable another way, or run text. The name must be one
# letter or say sha, head, oid or commit, so no variable that the shell sets itself ($_, $PWD) counts.
certain_vars() {
  local line name val pr
  [[ $view == *statuses/* && -n $args ]] && calls 1 api || return 0
  # An assignment by indirection, or "$S"HA, which reads as $SHA with the quotes gone.
  [[ ! $raw =~ :=|\$\{[!\(]|\$[A-Za-z0-9_]+[\"\'\\]+[A-Za-z0-9_] && ! $code =~ \$\' ]] || return 0
  # printf takes -v as an option: only a letter or % may stand right behind it, so no redirect can hide one.
  [[ ! $(printf '%s\n' "$view" | env LC_ALL=C sed -E 's/printf[[:space:]]+[A-Za-z%]//g') == *printf* ]] || return 0
  pr='gh pr view( [A-Za-z0-9_./:@#=-]+)* --json headRefOid (-q|--jq) \.headRefOid( 2>/dev/null)?( \| grep -E \^.0-9a-f.\{40\}\$)?'
  while IFS= read -r line; do   # in <args> a ; or && inside quotes is \002, so it cannot end the value here
    [[ $line =~ ^[[:space:]]*([A-Za-z]|[A-Za-z0-9_]*(SHA|sha|HEAD|head|OID|oid|COMMIT|commit)[A-Za-z0-9_]*)=([^[:space:]].*)$ ]] || continue
    name="${BASH_REMATCH[1]}"; val="${BASH_REMATCH[3]}"; val="${val%"${val##*[![:space:]]}"}"
    [[ $val =~ ^([0-9a-f]{7,64}|\$\(($pr|git rev-parse HEAD)\))$ ]] || continue
    [ "$(printf '%s\n' "$view" | env LC_ALL=C grep -oE "(^|[^A-Za-z0-9_])$name([+]?=|[[:space:]]+in([[:space:]]|\$))" | wc -l)" -eq 1 ] || continue
    printf '%s ' "$name"
  done <<< "$(printf '%s\n' "$args" | sed -e 's/&&/;/g' | tr ';' '\n')"
}
# The rule for gh api: a call that writes must write out its address. One that does not (a variable, a substitution,
# a pattern, a word from xargs) could be a merge, whatever words stand in it. A commit status write may hold
# variable that certain_vars knows, behind a repo that is written out.
# apis <text>: one word per gh api call in it. read; ok: it writes to an address written out; bad: it writes to one that
# is not; cut: a $( or a backtick stands in its way.
HIDDEN_RE=$'(^|[[:space:]\002=])(-X|--method)|(^|[^[:alnum:]])(PUT|POST|PATCH)([^[:alnum:]]|$)'
vars=""; hidden=0; [[ ! $view =~ $HIDDEN_RE ]] || hidden=1   # a method stands somewhere in the call: a variable could carry it
apis() {
  printf '%s\n' "$1" | tr '\n' ';' | env LC_ALL=C sed -E -e 's/<<<[[:space:]]*[^][:space:];&|()<>]+/ /g' -e 's/<<-?[[:space:]]*[A-Za-z_][A-Za-z0-9_]*/ /g' \
      -e 's/[0-9]*&?>[>|]?(&[0-9-]+|[[:space:]]*[^[:space:];&|()<>]+)/ /g' -e 's/[0-9]*<[[:space:]]*[^[:space:];&|()<>]+/ /g' \
    | env LC_ALL=C awk -v hidden="$hidden" -v vars="$vars" '
    BEGIN { nv = split(vars, v, " "); for (i = 1; i <= nv; i++) sure[v[i]] = 1 }
    function status(e,   name) {   # repos/<owner>/<repo>/statuses/$NAME, with a certain NAME as the whole last part
      sub(/^https:\/\/api\.github\.com\//, "", e)
      if (e !~ /^\/?repos\/[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+\/statuses\/[$]([A-Za-z_][A-Za-z0-9_]*|[{][A-Za-z_][A-Za-z0-9_]*[}])$/ || e ~ /\/\.\.?\//) return 0
      name = e; sub(/^.*[$][{]?/, "", name); sub(/[}]$/, "", name)
      return (name in sure)
    }
    function sep(x) { return x ~ /^[;&|()<>`]$/ }
    function whole(e,   x) {   # an address written out: no sign of a shell, a format or a path trick
      x = e; gsub(/\{(owner|repo|branch)\}/, "x", x); sub(/^https:\/\/api\.github\.com\//, "", x)
      if (tolower(e) ~ /pulls\/[^\/]+\/merge/ && e !~ /pulls\/[^\/]+\/merge/) return 0
      if (x ~ /^\/?(graphql|user|gists|markdown|notifications)$/) return 1
      return x ~ /^\/?[A-Za-z0-9_][A-Za-z0-9._:@~-]*(\/[A-Za-z0-9_:@~.-]+)+(\?[A-Za-z0-9_.=-]+)?$/ && x !~ /(^|\/)\.\.?(\/|$)/
    }
    { gsub(/[;&|()<>`]/, " & "); n = split($0, w, /[ \t]+/)
      for (i = 2; i <= n; i++) {
        p = w[i - 1]; gh = p ~ /(^|[^A-Za-z0-9_])gh$/
        if (w[i] == "api") known = (gh || p ~ /[$)`]/); else if (gh && w[i] ~ /^\$/) known = 0; else continue
        m = ""; has = field = odd = pos = var = 0; e = ""
        for (j = i + 1; j <= n && !sep(w[j]); j++) {
          x = w[j]
          if (x == "") continue
          if (x == "-X" || x == "--method") { has = 1; m = sep(w[j + 1]) ? "?" : w[++j]; continue }
          if (x ~ /^-X./) { has = 1; m = substr(x, 3); sub(/^=/, "", m); continue }
          if (x ~ /^--method=/) { has = 1; m = substr(x, 10); continue }
          if (x ~ /^(-f|-F|--field|--raw-field|--input)$/) { field = 1; if (!sep(w[j + 1])) j++; continue }
          if (x ~ /^(-[fF].|--field=|--raw-field=|--input=)/) { field = 1; continue }
          if (x ~ /^(-H|--header|-q|--jq|-t|--template|--cache|-p|--preview|--hostname)$/) { if (!sep(w[j + 1])) j++; continue }
          if (x ~ /^-[Hqtp]./ || x ~ /^(-|--.*)$/) continue
          if (x ~ /^-/) { if (x ~ /[XfF]/) odd = 1; continue }   # a bundle such as -iX
          pos++; e = x; if (x ~ /^\$/) var = 1
        }
        m = toupper(m)
        if (has) write = (m !~ /^(GET|HEAD|DELETE)$/)
        else write = (known && (field || odd)) || (hidden && (var || (known && pos == 0) || w[i] != "api" || (j <= n && w[j] == "(" && w[j - 1] == "$")))
        if (!write) { print "read"; continue }
        if ((w[j] == "(" && w[j - 1] ~ /\$$/) || w[j] == "`") print "cut"
        else print (pos == 1 && (whole(e) || status(e))) ? "ok" : "bad"
      }
    }'
}
# built <text>: 0 when a gh api call in it writes to an address that is not written out. Each round reads the calls,
# then puts one word in place of the innermost $(...) and backticks, so what stands behind them is read too.
built() {
  local t r c k=0
  t="$(printf '%s\n' "$1" | tr '\n' ';')"
  while :; do
    r="$(apis "$t")" || return 0
    [[ $r != *bad* ]] || return 0
    c="$(printf '%s\n' "$t" | env LC_ALL=C sed -E -e 's/\$\(\([^()]*\)\)/$SUB/g' -e 's/\$\([^()]*\)/$SUB/g' -e 's/`[^`]*`/$SUB/g')" || return 0
    k=$((k + 1))
    if [ "$c" = "$t" ] || [ "$k" -gt 20 ]; then [[ $r == *cut* ]]; return; fi
    t="$c"
  done
}
if [[ $view =~ (^|[^[:alnum:]_])(api|gh)([^[:alnum:]_]|$) ]]; then
  # The arguments show the calls of this shell exactly. A call inside a quoted text or a heredoc is only in the view.
  vars="$(certain_vars)" || vars=""
  in_args="$(apis "$args" | wc -l)"; in_view="$(apis "$view" | wc -l)"
  if built "$args" || { [ "$((in_view))" -gt "$((in_args))" ] && built "$view"; }; then other="$BUILT"; fi
fi
# The same merge through another client (curl, a script): a pulls path and a merge part that are not one written path.
if [ -z "$other" ] && [[ $view == *api.github.com* && $view =~ $WRITE_RE ]]; then
  left="$args"; [[ -n $args && $raw != *'<<'* ]] || left="$view"
  left="$(printf '%s\n' "$left" | env LC_ALL=C sed -E -e 's#pulls/[0-9]+/merge([^[:alnum:]_/-]|$)# \1#g')" || left="$view"
  [[ $left =~ (^|[^[:alnum:]_])pulls([^[:alnum:]_]|$) && $left =~ (^|[^[:alnum:]_-]|:-)merge([^[:alnum:]_-]|$) ]] && other="the merge path is put together when it runs"
fi
has_pr=0; [[ $view =~ $PR_RE ]] && has_pr=1
[ "$has_pr$api$other" != 00 ] || { echo @@NONE; exit 0; }

bare="$(printf '%s\n' "$code" | env LC_ALL=C sed -E -e 's/(^|[[:space:];&|()])#.*$/\1/' -e "s/[\\\\\"']//g" -e 's/[],[]/ /g')"
inline=0   # 1 when the merge words stand in the code itself, outside quotes and heredoc bodies
[[ $bare =~ $PR_RE || $bare =~ $API_RE || $bare =~ $GQL_RE || $bare =~ $BRANCH_RE || $bare =~ $VERB_RE ]] && inline=1
if [ "$inline" = 0 ] && calls 0; then echo @@NONE; exit 0; fi

[ -z "$other" ] || unsure "$other"
[[ ! $view =~ (^|[^[:alnum:]_-])git([^[:alnum:]_-][^\;\&\|]*)?[[:space:]](push|send-pack)([^[:alnum:]_-]|$) ]] || unsure "a push stands in the same call, so the PR head can change before the merge"
[[ ! $view =~ (GH_REPO|GH_HOST)= ]] || unsure "GH_REPO or GH_HOST picks the repo"

# scan <text>: the merges in it, one line each, then what is not certain, then the directory.
scan() { printf '%s\n' "$1" | env LC_ALL=C awk '
  function sep(x) { return x ~ /^[;&|()<>`]+$/ }
  function repo(x) { return (x ~ /^([A-Za-z0-9.-]+\/)?[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/) ? x : "-" }
  { gsub(/[;&|()<>`]+/, " & "); n0 = split($0, a, /[ \t]+/); for (i = 1; i <= n0; i++) if (a[i] != "") w[++n] = a[i]; w[++n] = ";" }
  END {
    for (i = 1; i <= n; i++) {
      # a merge through the API path
      if (match(w[i], /pulls\/.*\/merge/)) {
        p = substr(w[i], RSTART + 6); sub(/\/merge.*/, "", p)
        r = substr(w[i], 1, RSTART - 2); sub(/^.*repos\//, "", r)
        if (p ~ /^[0-9]+$/) print "@@MERGE " p " " repo(r); else bad = "the PR number is only known when it runs"
        last = i; continue
      }
      if (w[i] !~ /(^|[^A-Za-z0-9_])pr$/) continue
      r = "-"
      for (j = i + 1; j <= n && w[j] ~ /^-/; j++) {
        if (w[j] ~ /^--repo=/) { r = substr(w[j], 8); continue }
        if (w[j] ~ /^-R./) { r = substr(w[j], 3); continue }
        if (w[j + 1] !~ /^-/ && !sep(w[j + 1]) && w[j + 1] !~ /^[{(]?merge/) { if (w[j] == "-R" || w[j] == "--repo") r = w[j + 1]; j++ }
      }
      if (w[j] !~ /^[{]?merge([^A-Za-z0-9_-]|$)/) continue
      for (k = i - 1; k > 1 && !sep(w[k]); k--) if (w[k] == "-R" || w[k] == "--repo") r = w[k + 1]
      last = i; num = ""; stop = 0
      if (w[j + 1] ~ /^(-h|--help)$/ && sep(w[j + 2])) { helps++; continue }
      if (w[j] !~ /^merge$/) bad = "the PR number is only known when it runs"
      for (k = j + 1; k <= n && !sep(w[k]); k++) {
        if (w[k] ~ /^#/) {   # a comment, or a quoted #12: which one is not visible here
          if (num == "" && !stop && w[k] ~ /^#[0-9]/) bad = "the PR number stands behind a #"
          break
        }
        if (w[k] ~ /^(--body|--body-file|--subject|--author-email|--match-head-commit|-[smrd]*[bFtA])$/) {   # its value is no flag
          if (num == "") stop = 1
          if (!sep(w[k + 1])) k++
          continue
        }
        if (w[k] == "-R" || w[k] == "--repo") { r = w[++k]; continue }
        if (w[k] ~ /^--repo=/) { r = substr(w[k], 8); continue }
        if (w[k] ~ /^-R./) { r = substr(w[k], 3); continue }
        if (num != "" || stop) continue
        # flags with no value can stand before the number; any other option may hide it inside its own text
        if (w[k] ~ /^(-[smrd]+|--squash|--merge|--rebase|--auto|--admin|--delete-branch|--disable-auto)$/) continue
        if (w[k] ~ /^-/) { stop = 1; continue }
        num = w[k]
      }
      if (num ~ /^https:\/\/[^\/]+\/[^\/]+\/[^\/]+\/pull\/[0-9]+$/) { r = num; sub(/^https:\/\//, "", r); sub(/\/pull\/.*/, "", r); sub(/^.*\/pull\//, "", num) }
      if (num ~ /^[0-9]+$/) print "@@MERGE " num " " repo(r)
      else if (num == "" && !stop) { none++; if (r != "-") bad = "it names a repo and no PR number" }
      else bad = (num == "") ? "the PR number does not come first" : "the PR number is only known when it runs"
    }
    if (bad != "") { print "@@UNSURE " bad; exit }
    if (none) print "@@NONUM"
    if (helps) print "@@HELP"
    # The directory: no cd before the merge, or one that surely runs.
    for (i = 1; i <= n; i++) if (w[i] ~ /^(for|while|until|function|xargs|parallel|eval|trap)$/ || (w[i] ~ /^\(+$/ && w[i + 1] ~ /^\)/)) last = n
    for (i = 1; i <= last; i++) {
      if (w[i] ~ /^(GIT_DIR|GIT_WORK_TREE)=|^--(git-dir|work-tree|chdir)/ || w[i] ~ /^(popd|-C)$/) { print "@@DIR ?"; exit }
      if (w[i] ~ /^[{$(]*(cd|pushd)$/) {
        if (seen++ || w[i] != "cd" || !sep(w[i + 2]) || (i > 1 && w[i - 1] != ";") || w[i + 1] !~ /^[A-Za-z0-9_.\/~@%+,=-]+$/ || w[i + 1] ~ /^-/) { print "@@DIR ?"; exit }
        for (k = 1; k < i; k++) if (w[k] ~ /^(if|then|else|case|do|[{(].*)$/) { print "@@DIR ?"; exit }
        dir = w[i + 1]
      }
    }
    if (dir != "") print "@@DIR " dir
  }'; }
out="$(scan "$view")" || unsure "its text could not be read"
if [[ $out =~ @@MERGE\ [0-9]+\ [^-] ]]; then
  # A repo is named. Keep it only when the same merge names it as a real argument.
  out="$({ scan "$args"; echo @@VIEW; printf '%s\n' "$out"; } | awk '
    $0 == "@@VIEW" { v = 1; next }
    !v { if ($1 == "@@MERGE") { na[$2]++; a[$2, $3] = 1; l[$2] = l[$2] $0 "\n" } next }
    $1 == "@@MERGE" { nv[$2]++; line[++m] = $0; next }
    { rest = rest $0 "\n" }
    END {
      for (i = 1; i <= m; i++) {
        split(line[i], f, " ")
        printf "%s", l[f[2]]
        # as many merges of this PR in the arguments as in the text: none of them sits in a string, and all are printed
        if (na[f[2]] != nv[f[2]]) print (f[3] == "-" || (f[2], f[3]) in a) ? line[i] : "@@MERGE " f[2] " -"
      }
      printf "%s", rest
    }')" || unsure "its text could not be read"
fi
case "$out" in
  *'@@UNSURE '*) printf '%s\n' "$out" | grep '^@@UNSURE '; exit 0 ;;
  @@HELP) echo @@NONE; exit 0 ;;
  '') unsure "the PR number is only known when it runs" ;;
  *@@NONUM*)   # the PR of the current branch: certain only when nothing beside it can switch the branch
    [ "$inline" = 1 ] && calls 1 || unsure "it names no PR number, and other steps can change the branch"
    out="${out/@@NONUM/@@MERGE - -}" ;;
esac
printf '%s\n' "$out" | awk '!s[$0]++'
