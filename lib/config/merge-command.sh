#!/usr/bin/env bash
# merge-command.sh -- the project's own PR merge command (`[merge] command`).
#
# WHY: a repo may require its own merge script (it refuses a draft, a red or pending check, a
# conflict, a one-way door without a second approval). Every place the kit merges a PR itself
# (wrap land, wrap merge, mega-merge, stack-merge) asks this file first. With `[merge] command`
# unset the callers keep their plain squash merge; with it set they run the project command
# instead and never fall back to the plain merge when it refuses or cannot be read.
#
# Contract (safe under set -euo pipefail, no output on load):
#   kit_merge_command <repo-dir> [<default-branch>]
#       prints the command. exit 0 set, 1 unset, 2 the key could not be read, is written in a form
#       the reader cannot parse, or is not a single simple command: the caller must refuse, never
#       merge the plain way.
#   kit_merge_command_slug <slug> <default-branch>
#       the same, read through `gh api` for a repo with no checkout.
#   kit_merge_default_branch <repo-dir>
#       prints the repo's default branch as GitHub names it (`gh repo view`); empty when gh cannot
#       say, and the callers then fall back to origin/HEAD.
#   kit_merge_exec <repo-dir> <cmd> <pr> [<head-oid>] [<default-branch>] [<repo-url>]
#       runs `<cmd> <pr>` with its output streamed as-is and returns its own exit code. 2 when it
#       could not be started (no default-branch checkout to run it in), 3 when the PR head moved
#       off <head-oid> before the start.
#   kit_merge_verify <repo-dir> <pr> [<repo-url>] [<head-oid>]
#       exit 0 only when GitHub reports the PR MERGED and, given <head-oid>, the merged PR's head
#       is that gated head.
#
# Trust. The command is a line of code the kit runs, so it is read only from places a PR cannot
# change for its own merge:
#   - the project `.kit.toml` as COMMITTED on the default branch (refs/remotes/origin/<default>,
#     fully qualified so a tag or branch named like it cannot stand in), never the working tree,
#     never HEAD, never the PR being merged;
#   - then the operator `kit.toml`, then the kit-root `kit.toml` (project > operator > kit-root).
#   - the script the command names runs from a clean detached checkout of that same commit, not
#     from the working tree the PR (or a stack-merge reconcile) may have changed.
# Who can set the key: anyone who can push to the default branch (project file), or the operator
# (their own kit.toml). Code pushed to the default branch runs on the operator's machine at the
# next merge, without a local pull: the kit fetches the ref itself.
# The fetch of the default branch is best effort. If it fails the local ref may be stale, and a
# key added since the last fetch is not seen; the merge itself needs the network, so a failed
# fetch normally fails the merge too.
# Where the default branch's commit cannot be resolved, a project key cannot be verified: a
# working-tree `[merge] command` then means exit 2, not "unset", and `kit_merge_exec` will not
# run anything (it needs that commit to check out).
# The reader reads one shape: `command = "..."` under a plain `[merge]` header, a double-quoted
# value without a backslash or a `#`. The dotted form (`merge.command = ...`), an inline table
# (`merge = { ... }`), `[[merge]]`, a triple-quoted or single-quoted value, a repeated key and a
# `#` inside the value are all REFUSED (exit 2): the reader cannot read them, and unset would
# mean the plain merge. So are, anywhere in the file, a header that is not plain (quoted,
# escaped, or a multi-line array line opening with `[`), a multi-line string, a `\` in a key and
# a blank other than space or tab; and, in kit.toml, a key under a parent table that lands in
# `dev.merge` (`[dev]` + `merge.command`) or any value on `dev` itself (`dev = { ... }`). An empty
# value is a plain "unset".
# The value must also be one simple command: no `;` `&` `|` `<` `>` backtick `$(` or newline.
# That denylist guards against mistakes. It is NOT a security boundary: whoever can write the
# value can also write the script it names. The PR number is appended as the last argument.
# The command has no timeout; it runs until it exits or the operator interrupts.
#
# Idempotent-source guard.
[ -n "${_KIT_MERGE_CMD_SOURCED:-}" ] && return 0 2>/dev/null || true
_KIT_MERGE_CMD_SOURCED=1

_KIT_MC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/config/kit-config.sh
source "$_KIT_MC_DIR/kit-config.sh"

# Every git call here ignores GIT_DIR, GIT_WORK_TREE, GIT_INDEX_FILE and GIT_COMMON_DIR left in
# the caller's environment (a git hook context exports them) so `-C <repo-dir>` means what it says.
_kit_mc_git() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR git "$@"; }

# kit_merge_default_branch <repo-dir> -- the default branch GitHub names. origin/HEAD can be stale
# (it is set at clone time), so mega-merge and stack-merge ask GitHub.
kit_merge_default_branch() {
  [ -d "${1:-}" ] || return 0
  ( cd "$1" && gh repo view --json defaultBranchRef 2>/dev/null | jq -r '.defaultBranchRef.name // empty' 2>/dev/null ) || :
}

# _kit_mc_base_ref <repo-dir> [<default-branch>] -- the fully qualified remote-tracking ref of
# the default branch; exit 1 when none resolves. Never a short name, never HEAD.
_kit_mc_base_ref() {
  local repo="$1" def="${2:-}" ref
  if [ -n "$def" ]; then
    ref="refs/remotes/origin/$def"
  else
    ref="$(_kit_mc_git -C "$repo" symbolic-ref -q refs/remotes/origin/HEAD 2>/dev/null)" || ref=""
    if [ -z "$ref" ]; then
      for ref in refs/remotes/origin/main refs/remotes/origin/master; do
        _kit_mc_git -C "$repo" rev-parse --verify -q "$ref^{commit}" >/dev/null 2>&1 && break
        ref=""
      done
    fi
  fi
  [ -n "$ref" ] || return 1
  _kit_mc_git -C "$repo" fetch -q origin "+refs/heads/${ref#refs/remotes/origin/}:$ref" >/dev/null 2>&1 || :
  _kit_mc_git -C "$repo" rev-parse --verify -q "$ref^{commit}" >/dev/null 2>&1 || return 1
  printf '%s' "$ref"
}

# _kit_mc_shape <toml-file> [<section>] -- exit 0 when the file names <section> (default `merge`;
# `dev.merge` for unified project kit.toml) only in the one shape the reader reads (or not at all),
# 1 otherwise. It looks at the raw lines, because the reader returns empty for the forms it cannot
# parse and empty would read as "unset". The reader treats every line that opens with `[` as a
# header. So the check accepts such a line only as a plain header (bare-key segments, blanks, an
# optional comment), and refuses one inside a multi-line array or string where the reader would
# leave or enter the merge table by mistake; strings and arrays are found by one left-to-right
# scan per line, as TOML reads them. It also refuses a multi-line string in the merge table, a
# blank other than space or tab, and a `\` in a key. A key outside the merge table is judged by
# its full path (current table plus key), so `[dev]` + `merge.command` refuses like
# `dev.merge.command`, and so does any value on a parent (`dev = {`). Both this check and the
# reader run under LC_ALL=C, so a locale cannot change what counts as a blank.
_kit_mc_shape() {
  local f="$1" sec="${2:-merge}"
  [ -s "$f" ] || return 0
  LC_ALL=C awk -v q="'" -v sec="$sec" '
    function bad() { exit 1 }
    # key text with leading blanks and one layer of quotes around the first word removed
    function firstword(k,   w) { w = k; sub(/[ \t]*[.=].*$/, "", w); gsub(/"/, "", w); gsub(q, "", w); return w }
    function lhs_norm(k,   w) { w = k; sub(/[ \t]*=.*$/, "", w); gsub(/[ \t]/, "", w); gsub(/"/, "", w); gsub(q, "", w); return w }
    # p is the merge table or inside it; p is a parent of it (`dev` holds `dev.merge`)
    function names_sec(p) { return p == sec || index(p, sec ".") == 1 }
    function holds_sec(p) { return index(sec, p ".") == 1 }
    # the table name the reader gives a line that opens with `[`
    function rname(l,   h) { h = l; sub(/#.*/, "", h); gsub(/[][ \t]/, "", h); return h }
    # a line opening with `[` that is not a header: the reader still takes it for one
    function stray(l,   h) {
      h = rname(l); gsub(/"/, "", h); gsub(q, "", h)
      if (insec || names_sec(h) || holds_sec(h)) bad()
    }
    # scan(l): walk the line once, left to right, the way TOML does: a basic string (escapes
    # apply), a literal string (they do not), a multi-line string of either kind (ml, carried to
    # the next line), a comment. Returns the change in array depth outside strings.
    function scan(l,   i, n, c, c3, st, d) {
      n = length(l); i = 1; st = 0; d = 0
      while (i <= n) {
        c = substr(l, i, 1); c3 = substr(l, i, 3)
        if (ml == 1) {
          if (c == "\\") { i += 2; continue }
          if (c3 == "\"\"\"") { ml = 0; i += 3; while (substr(l, i, 1) == "\"") i++; continue }
          i++; continue
        }
        if (ml == 2) {
          if (c3 == q q q) { ml = 0; i += 3; while (substr(l, i, 1) == q) i++; continue }
          i++; continue
        }
        if (st == 1) { if (c == "\\") { i += 2; continue } if (c == "\"") st = 0; i++; continue }
        if (st == 2) { if (c == q) st = 0; i++; continue }
        if (c == "#") break
        if (c3 == "\"\"\"") { ml = 1; i += 3; continue }
        if (c3 == q q q) { ml = 2; i += 3; continue }
        if (c == "\"") st = 1
        else if (c == q) st = 2
        else if (c == "[") d++
        else if (c == "]") d--
        i++
      }
      return d
    }
    BEGIN {
      key = "[ \t]*[A-Za-z0-9_-]+([ \t]*[.][ \t]*[A-Za-z0-9_-]+)*[ \t]*"
      header = "^[ \t]*([[]" key "[]]|[[][[]" key "[]][]])[ \t]*(#.*)?$"
    }
    {
      line = $0; sub(/\r$/, "", line)
      t = line; gsub(/[ \t]/, "", t)
      if (t ~ /[[:space:]]/) bad()
      if (insec && (ml || index(line, "\"\"\"") || index(line, q q q))) bad()
      opens = (line ~ /^[ \t]*\[/)
      if (ml) {
        # the line starts inside a multi-line string; the reader still reads it
        if (opens) stray(line)
        depth += scan(line); if (depth < 0) depth = 0
        next
      }
    }
    line ~ /^[ \t]*#/ { next }
    {
      cont = (depth > 0)
      d = scan(line)
      if (depth > 0) {
        if (opens) stray(line)
        depth += d; if (depth < 0) depth = 0
        if (opens) next
      } else if (!opens) {
        depth += d; if (depth < 0) depth = 0
      }
    }
    line ~ /^[ \t]*\[/ {
      if (line !~ header) bad()
      hr = rname(line); arr = (line ~ /^[ \t]*\[[ \t]*\[/)
      if (hr == sec && !arr) { if (seen++) bad(); insec = 1; ncmd = 0; next }
      # an array of tables or a sub-table: the reader cannot read it; an array of tables on a
      # parent (`[[dev]]`) moves the merge table out from under the path the reader reads
      if (names_sec(hr) || (arr && holds_sec(hr))) bad()
      insec = 0; cur = hr; next
    }
    {
      # an array element line holds no key, but the reader still matches `command =` in the table
      if (cont) { if (insec && line ~ /^[ \t]*command[ \t]*=/) bad(); next }
      k = line; sub(/^[ \t]+/, "", k)
      if (index(k, "=")) { lk = k; sub(/=.*$/, "", lk); if (index(lk, "\\")) bad() }
    }
    insec {
      if (firstword(k) == "command" && k ~ /[.=]/) {
        if (++ncmd > 1) bad()
        if (line !~ /^[ \t]*command[ \t]*=[ \t]*"[^"\\#]*"[ \t]*(#.*)?$/) bad()
      }
      next
    }
    {
      if (sec == "merge" && firstword(k) == "merge" && k ~ /[.=]/) bad()
      if (!index(k, "=")) next
      lh = lhs_norm(k); full = (cur == "") ? lh : cur "." lh
      if (names_sec(full) || holds_sec(full)) bad()
    }
  ' "$f"
}

# _kit_mc_resolve <project-kit-file> <project-legacy-file> -- project kit.toml [dev.merge],
# else project .kit.toml [merge], else operator kit.toml [merge], else kit-root [merge].
# Exit 0 and the value, 1 nothing set, 2 a file names the merge section in an unreadable shape.
_kit_mc_resolve() {
  local pkit="$1" pleg="${2:-/nonexistent}" f sec v
  for pair in "dev.merge:$pkit" "merge:$pleg" "merge:$(kit_config_operator)" "merge:$(kit_config_root)"; do
    sec="${pair%%:*}"; f="${pair#*:}"
    [ -s "$f" ] || continue
    _kit_mc_shape "$f" "$sec" || { echo "merge command: $f names [$sec] in a form the kit cannot read (use a plain [$sec] table with command = \"...\", no # or backslash in the value); refusing to merge" >&2; return 2; }
    v="$(LC_ALL=C _kit_toml_get "$f" "$sec" command)"
    [ -z "$v" ] || { printf '%s' "$v"; return 0; }
  done
  return 1
}

# _kit_mc_emit <value> -- prints a valid value and returns 0; a value that is not one simple
# command prints a reason on stderr and returns 2.
_kit_mc_emit() {
  local v="$1" nl=$'\n'
  case "$v" in
    *[\;\&\|\<\>\`]*|*'$('*|*"$nl"*)
      echo "merge command: '[merge] command' must be one simple command (no ; & | < > backtick \$( or newline); refusing to merge" >&2
      return 2 ;;
  esac
  printf '%s' "$v"
}

# _kit_mc_finish <rc-of-_kit_mc_resolve> <value> -- shared tail of the two readers.
_kit_mc_finish() {
  case "$1" in
    0) _kit_mc_emit "$2" ;;
    2) return 2 ;;
    *) return 1 ;;
  esac
}

kit_merge_command() {
  local repo="${1:-}" def="${2:-}" ref tmpk tmpl v r
  [ -n "$repo" ] && [ -d "$repo" ] || { echo "merge command: no repo dir to read the project merge command from; refusing to merge" >&2; return 2; }
  tmpk="$(mktemp "${TMPDIR:-/tmp}/kit-merge-cmd.XXXXXX")" || return 2
  tmpl="$(mktemp "${TMPDIR:-/tmp}/kit-merge-cmd.XXXXXX")" || { rm -f "$tmpk"; return 2; }
  if ref="$(_kit_mc_base_ref "$repo" "$def")"; then
    # ls-tree separates "the file is not there" (exit 0, no line) from a real read failure.
    if ! v="$(_kit_mc_git -C "$repo" ls-tree --name-only "$ref" -- kit.toml 2>/dev/null)"; then rm -f "$tmpk" "$tmpl"; return 2; fi
    if [ -n "$v" ]; then
      _kit_mc_git -C "$repo" show "$ref:kit.toml" >| "$tmpk" 2>/dev/null || { rm -f "$tmpk" "$tmpl"; return 2; }
    fi
    if ! v="$(_kit_mc_git -C "$repo" ls-tree --name-only "$ref" -- .kit.toml 2>/dev/null)"; then rm -f "$tmpk" "$tmpl"; return 2; fi
    if [ -n "$v" ]; then
      _kit_mc_git -C "$repo" show "$ref:.kit.toml" >| "$tmpl" 2>/dev/null || { rm -f "$tmpk" "$tmpl"; return 2; }
    fi
    v="$(_kit_mc_resolve "$tmpk" "$tmpl")"; r=$?
    rm -f "$tmpk" "$tmpl"
    _kit_mc_finish "$r" "$v"; return $?
  fi
  # No default-branch commit to read: operator and kit-root are still read; a project key in the
  # working tree cannot be verified.
  rm -f "$tmpk" "$tmpl"
  v="$(_kit_mc_resolve /nonexistent /nonexistent)"; r=$?
  if [ "$r" -ne 1 ]; then _kit_mc_finish "$r" "$v"; return $?; fi
  if [ -n "$(LC_ALL=C _kit_toml_get "$repo/kit.toml" dev.merge command)" ] || ! _kit_mc_shape "$repo/kit.toml" dev.merge \
     || [ -n "$(LC_ALL=C _kit_toml_get "$repo/.kit.toml" merge command)" ] || ! _kit_mc_shape "$repo/.kit.toml" merge; then
    echo "merge command: $repo names [merge] but origin's default branch cannot be read to verify it (run git fetch); refusing to merge" >&2
    return 2
  fi
  return 1
}

# _kit_mc_slug_fetch <slug> <enc-ref> <filename> <dest-file> -- fetch <filename> from GitHub API.
# 404 is believed only when the root directory listing at <enc-ref> is readable and omits <filename>.
_kit_mc_slug_fetch() {
  local slug="$1" enc="$2" fname="$3" dest="$4" err out names
  err="$(mktemp "${TMPDIR:-/tmp}/kit-merge-err.XXXXXX")" || return 2
  if out="$(gh api -H 'Accept: application/vnd.github.raw' "repos/${slug}/contents/${fname}?ref=${enc}" 2>"$err")"; then
    printf '%s\n' "$out" >| "$dest"
    rm -f "$err"; return 0
  elif grep -q 'HTTP 404' "$err"; then
    if names="$(gh api "repos/${slug}/contents/?ref=${enc}" --jq '.[].name' 2>/dev/null)" \
       && ! printf '%s\n' "$names" | grep -qxF "$fname"; then
      : >| "$dest"
      rm -f "$err"; return 0
    fi
  fi
  rm -f "$err"; return 2
}

kit_merge_command_slug() {
  local slug="${1:-}" def="${2:-}" tmpk tmpl enc v r
  [ -n "$slug" ] && [ -n "$def" ] || return 2
  tmpk="$(mktemp "${TMPDIR:-/tmp}/kit-merge-cmd.XXXXXX")" || return 2
  tmpl="$(mktemp "${TMPDIR:-/tmp}/kit-merge-cmd.XXXXXX")" || { rm -f "$tmpk"; return 2; }
  enc="$(jq -rn --arg d "$def" '$d|@uri')"
  _kit_mc_slug_fetch "$slug" "$enc" "kit.toml" "$tmpk" || { rm -f "$tmpk" "$tmpl"; return 2; }
  _kit_mc_slug_fetch "$slug" "$enc" ".kit.toml" "$tmpl" || { rm -f "$tmpk" "$tmpl"; return 2; }
  v="$(_kit_mc_resolve "$tmpk" "$tmpl")"; r=$?
  rm -f "$tmpk" "$tmpl"
  _kit_mc_finish "$r" "$v"
}

# kit_merge_exec -- see the contract above. The command runs in a clean detached checkout of the
# default branch's commit (the script it names is then the reviewed one), with BASH_ENV, ENV,
# GIT_DIR, GIT_WORK_TREE, GIT_INDEX_FILE, GIT_COMMON_DIR, KIT_PROJECT_ROOT, KIT_CONFIG_ROOT and
# KIT_CONFIG_OPERATOR removed from its environment (GH_TOKEN, PATH and the rest are inherited on
# purpose: the script needs gh). `bash -o pipefail` keeps a piped command honest. The checkout and
# its worktree entry are removed on exit and on INT or TERM; the whole run sits in a subshell so
# the caller's own traps are not replaced.
kit_merge_exec() {
  local repo="$1" cmd="$2" pr="$3" head="${4:-}" def="${5:-}" url="${6:-}" ref cur
  case "$pr" in [1-9]|[1-9][0-9]|[1-9][0-9][0-9]|[1-9][0-9][0-9][0-9]|[1-9][0-9][0-9][0-9][0-9]|[1-9][0-9][0-9][0-9][0-9][0-9]) ;;
    *) echo "merge command: <pr> must be a bare PR number (got '$pr')" >&2; return 64 ;; esac
  [ -n "$cmd" ] && [ -d "$repo" ] || { echo "merge command: no command or no repo dir" >&2; return 64; }
  if [ -n "$head" ]; then
    cur="$(cd "$repo" && gh pr view "$pr" ${url:+--repo "$url"} --json headRefOid 2>/dev/null | jq -r '.headRefOid // empty' 2>/dev/null)"
    if [ "$cur" != "$head" ]; then
      echo "merge command: PR #${pr} head is ${cur:-unreadable}, not the ${head} the kit checked; nothing merged" >&2
      return 3
    fi
  fi
  ref="$(_kit_mc_base_ref "$repo" "$def")" || ref=""
  if [ -z "$ref" ]; then
    echo "merge command: the default branch cannot be resolved (run git fetch), so there is no clean checkout to run the project merge command in; nothing merged" >&2
    return 2
  fi
  (
    tmpd="$(mktemp -d "${TMPDIR:-/tmp}/kit-merge-run.XXXXXX")" || exit 2
    wt="$tmpd/checkout"
    added=0
    cleanup() {
      if [ "$added" = 1 ]; then _kit_mc_git -C "$repo" worktree remove --force "$wt" >/dev/null 2>&1 || :; fi
      rmdir "$tmpd" 2>/dev/null || :
    }
    trap cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    _kit_mc_git -C "$repo" worktree add -q --detach "$wt" "$ref" >/dev/null 2>&1 \
      || { echo "merge command: cannot check out ${ref} to run the project merge command; nothing merged" >&2; exit 2; }
    added=1
    (
      cd "$wt" || exit 2
      [ -z "$head" ] || export KIT_MERGE_HEAD_COMMIT="$head"
      export KIT_MERGE_PR="$pr"
      exec env -u BASH_ENV -u ENV -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR \
        -u KIT_PROJECT_ROOT -u KIT_CONFIG_ROOT -u KIT_CONFIG_OPERATOR \
        bash -o pipefail -c "$cmd"' "$@"' kit-merge "$pr"
    )
    exit $?
  )
}

# kit_merge_verify <repo-dir> <pr> [<repo-url>] [<head-oid>] -- a zero exit from the project command
# is not proof: a script may only arm auto-merge, or merge a head the kit never checked
# (KIT_MERGE_HEAD_COMMIT is advisory to the script). Ask GitHub. A project script should pass
# `--match-head-commit "$KIT_MERGE_HEAD_COMMIT"` to its own merge call.
kit_merge_verify() {
  local repo="$1" pr="$2" url="${3:-}" head="${4:-}" js state got
  js="$(cd "$repo" && gh pr view "$pr" ${url:+--repo "$url"} --json state,headRefOid 2>/dev/null)" # merged-ok: confirms the state of the PR number this script just merged, not a branch tip
  state="$(printf '%s' "$js" | jq -r '.state // empty' 2>/dev/null)"
  if [ "$state" != "MERGED" ]; then
    echo "merge command: the project merge command exited 0 but GitHub reports PR #${pr} as '${state:-unreadable}', not MERGED" >&2
    return 1
  fi
  if [ -n "$head" ]; then
    got="$(printf '%s' "$js" | jq -r '.headRefOid // empty' 2>/dev/null)"
    if [ "$got" != "$head" ]; then
      echo "merge command: PR #${pr} was merged at head ${got:-unreadable}, not the ${head} the kit checked; the project merge command did not honor KIT_MERGE_HEAD_COMMIT" >&2
      return 1
    fi
  fi
}
