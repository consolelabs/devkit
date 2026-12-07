# wrap-scan.sh -- the scan verb and its helpers; sourced by lib/wrap/wrap.sh.
# shellcheck shell=bash


# --------------------------------------------------------------------------- scan

# _scan_verdict <repo> <def> <ghs> <branch> -- one word for a local branch: ancestor, absorbed,
# squash, contained or husk (each safe to -D), else leave. The proofs name full refs (see
# branch_merged). A squash merge needs the gh proof; any LEAVE reads the same here, apply is
# where tip, base and none part ways.
_scan_verdict() {
  local lcode lreason
  read -r lcode lreason _ <<< "$(branch_merged "$1" "$2" "$3" "$4")"
  case "${lcode} ${lreason}" in
    "SAFE ancestor")  echo ancestor ;;
    "SAFE absorbed")  echo absorbed ;;
    "SAFE squash")    echo squash ;;
    "SAFE contained") echo contained ;;
    "LEAVE fresh")    if _branch_husk "$1" "$2" "$4"; then echo husk; else echo leave; fi ;;
    *)                echo leave ;;
  esac
}

# _scan_ahead_behind <repo> <def> -- "<ahead> <behind>" of HEAD against origin/<def>, each a
# count or `?` when git cannot answer.
_scan_ahead_behind() {
  local ahead behind
  ahead="$(git -C "$1" rev-list --count "origin/${2}..HEAD" 2>/dev/null)" # merged-ok: ahead and behind counts for the scan report, which deletes nothing
  behind="$(git -C "$1" rev-list --count "HEAD..origin/${2}" 2>/dev/null)" # merged-ok: ahead and behind counts for the scan report, which deletes nothing
  case "$ahead" in ''|*[!0-9]*) ahead='?' ;; esac
  case "$behind" in ''|*[!0-9]*) behind='?' ;; esac
  printf '%s %s\n' "$ahead" "$behind"
}

_scan_repo() {
  local repo="$1" ghs="$2"
  _is_repo "$repo" || { echo "== ${repo}: not a git repo, skipped"; return 0; }
  echo "===================================================================="
  echo "== ${repo}"
  git -C "$repo" fetch --prune -q 2>/dev/null || echo "  (fetch failed; counts may be stale)"

  local def
  def="$(_default_branch "$repo")" || {
    echo "-- no default branch resolved (origin/HEAD, origin/main and origin/master all absent); skipped"
    return 0
  }

  local cur; cur="$(git -C "$repo" branch --show-current 2>/dev/null)"
  echo "-- checkout on: ${cur:-<detached>}"

  local ahead behind
  read -r ahead behind <<< "$(_scan_ahead_behind "$repo" "$def")"
  echo "-- vs origin/${def}: ahead=${ahead} behind=${behind}"

  echo "-- dirty files (do NOT assume they are yours):"
  local st; st="$(git -C "$repo" status --short 2>/dev/null)"
  if [ -n "$st" ]; then printf '%s\n' "$st" | sed -n 1,10p | sed 's/^/     /'
  else echo "     (clean)"; fi

  echo "-- worktrees:"
  git -C "$repo" worktree list 2>/dev/null | sed 's/^/     /'

  echo "-- local branches (a used branch ancestor of origin/${def} is SAFE-d; a fresh branch stays LEAVE):"
  local b
  for b in $(git -C "$repo" for-each-ref --format='%(refname:lstrip=2)' refs/heads/); do
    case "$b" in "$def"|main|master) continue ;; esac
    case "$(_scan_verdict "$repo" "$def" "$ghs" "$b")" in
      ancestor)  echo "     ${b}  [SAFE-d: ancestor of origin/${def}]" ;;
      absorbed)  echo "     ${b}  [ABSORBED: content already on origin/${def}, safe to -D]" ;;
      squash)    echo "     ${b}  [SQUASH-MERGED per gh: safe to -D]" ;;
      contained) echo "     ${b}  [CONTAINED: pull/N/head snapshot of a merged PR, safe to -D]" ;;
      husk)      echo "     ${b}  [HUSK: zero-commit branch idle >= 60m, tip on origin/${def}: safe to -D]" ;;
      *)         echo "     ${b}  [NOT merged / unknown: LEAVE]" ;;
    esac
  done

  echo "-- open PRs authored by me:"
  case "$ghs" in
    ok)
      local own
      if own="$(_open_own_prs "$(_origin_url "$repo")")"; then
        printf '%s' "$own" \
          | jq -r '.[] | "     #\(.number) \(.title) [\(.headRefName)]"' 2>/dev/null
      else
        echo "     (gh query failed)"
      fi
      ;;
    *) echo "     $(_gh_note "$ghs")" ;;
  esac
}

# _scan_repo_json <repo> <gh state> -- the same report as _scan_repo as one compact JSON object:
# path, error, fetched, default_branch, checkout, ahead, behind, dirty, worktrees, branches
# ({name, verdict, safe}), open_prs (null with gh_note when gh cannot answer). Read-only.
_scan_repo_json() {
  local repo="$1" ghs="$2" def="" cur ahead behind fetched=true b v brs="" prs="null" note=""
  if ! _is_repo "$repo"; then
    jq -nc --arg p "$repo" '{path: $p, error: "not a git repo"}'; return 0
  fi
  git -C "$repo" fetch --prune -q 2>/dev/null || fetched=false
  if ! def="$(_default_branch "$repo")"; then
    jq -nc --arg p "$repo" --argjson f "$fetched" \
      '{path: $p, error: "no default branch resolved (origin/HEAD, origin/main and origin/master all absent)", fetched: $f}'
    return 0
  fi
  cur="$(git -C "$repo" branch --show-current 2>/dev/null)"
  read -r ahead behind <<< "$(_scan_ahead_behind "$repo" "$def")"
  [ "$ahead" != '?' ] || ahead=null
  [ "$behind" != '?' ] || behind=null
  for b in $(git -C "$repo" for-each-ref --format='%(refname:lstrip=2)' refs/heads/); do
    case "$b" in "$def"|main|master) continue ;; esac
    v="$(_scan_verdict "$repo" "$def" "$ghs" "$b")"
    brs="${brs}${b}"$'\t'"${v}"$'\n'
  done
  if [ "$ghs" = ok ]; then
    local own
    if own="$(_open_own_prs "$(_origin_url "$repo")")"; then
      prs="$(printf '%s' "$own" | jq -c 'map({number, title, head: .headRefName})' 2>/dev/null)" || prs="null"
      [ -n "$prs" ] || prs="null"
    else
      note="gh query failed"
    fi
  else
    note="$(_gh_note "$ghs")"
  fi
  jq -nc --arg p "$repo" --argjson f "$fetched" --arg def "$def" --arg cur "$cur" \
    --argjson ahead "$ahead" --argjson behind "$behind" \
    --arg dirty "$(git -C "$repo" status --short 2>/dev/null)" \
    --arg wts "$(git -C "$repo" worktree list --porcelain 2>/dev/null)" \
    --arg brs "$brs" --argjson prs "$prs" --arg note "$note" '
    def lines: split("\n") | map(select(length > 0));
    {path: $p, error: null, fetched: $f, default_branch: $def,
     checkout: (if $cur == "" then null else $cur end), ahead: $ahead, behind: $behind,
     dirty: ($dirty | lines),
     worktrees: ($wts | split("\n\n") | map(lines | select(length > 0)
       | {path: (map(select(startswith("worktree "))) | first // "" | ltrimstr("worktree ")),
          head: (map(select(startswith("HEAD "))) | first // null | if . then ltrimstr("HEAD ") else null end),
          branch: (map(select(startswith("branch "))) | first // null | if . then ltrimstr("branch refs/heads/") else null end)})),
     branches: ($brs | lines | map(split("\t") | {name: .[0], verdict: .[1], safe: (.[1] != "leave")})),
     open_prs: $prs, gh_note: (if $note == "" then null else $note end)}'
}

# _add_under <root> -- appends every immediate child of <root> holding a .git file or
# directory, in sorted order, to the CALLER's `repos` array and `count` (bash dynamic scope;
# both callers declare them local). A root with none prints one line and appends nothing.
_add_under() {
  local found r
  found="$(for r in "${1%/}"/*/; do [ -e "${r}.git" ] && printf '%s\n' "${r%/}"; done | env LC_ALL=C sort)"
  if [ -z "$found" ]; then echo "== ${1}: --under found no git repos"; return 0; fi
  while IFS= read -r r; do count=$(( count + 1 )); repos[count]="$r"; done <<< "$found"
}

# _expand_bare_under <verb> -- a trailing `--under` given no directory expands to every root
# in the wrap.roots knob (tilde-expanded, listed order), appended to the CALLER's `unders`
# array and `nu` counter (same bash-dynamic-scope convention as `_add_under`'s `repos`/
# `count`). An empty knob is a hard error naming it, so a bare --under never silently means
# "nothing" -- `--under <root>` with a path is unaffected either way.
_expand_bare_under() {
  local roots r
  roots="$(kit_config_get_root wrap.roots "")"
  if [ -z "$roots" ]; then
    echo "wrap.sh ${1}: --under given no directory and wrap.roots is empty" >&2
    return 64
  fi
  for r in $roots; do
    case "$r" in
      \~) r="$HOME" ;;
      \~/*) r="$HOME/${r#\~/}" ;;
    esac
    nu=$(( nu + 1 )); unders[nu]="$r"
  done
  want_under=0
}

# _scan_json_envelope <exit code> <repos json array> <warnings text> -- the AX envelope for
# `scan --json`: {schema: devkit.wrap.scan/1, ok, code, exit_code, state: {repos}, warnings}.
_scan_json_envelope() {
  jq -n --argjson rc "$1" --argjson repos "$2" --arg w "$3" \
    '{schema: "devkit.wrap.scan/1", ok: ($rc == 0), code: (if $rc == 0 then "OK" else "ERROR" end),
      exit_code: $rc, state: {repos: $repos}, warnings: ($w | split("\n") | map(select(length > 0)))}'
}

cmd_scan() {
  local arg json=0
  for arg in "$@"; do [ "$arg" = --json ] && json=1; done
  [ "$json" = 1 ] || { _scan_run 0 "$@"; return $?; }
  local werr rc=0 objs=""
  werr="$(mktemp "${TMPDIR:-/tmp}/kit.XXXXXX")" || return 1
  objs="$(_scan_run 1 "$@" 2>"$werr")" || rc=$?
  [ "$rc" -eq 0 ] || objs=""
  _scan_json_envelope "$rc" "$(printf '%s\n' "$objs" | jq -sc '.')" "$(cat "$werr")"
  rm -f "$werr"
  return "$rc"
}

# _scan_run <json 0|1> <args...> -- the scan verb. With json=1 each repo is one JSON object on
# stdout (_scan_repo_json) and every note goes to stderr, which cmd_scan wraps in the envelope.
_scan_run() {
  local json="$1" ghs arg count=0 i=1 want_under=0 nu=0
  local repos unders
  shift
  for arg in "$@"; do
    case "$arg" in
      --json) ;;
      --under=*) nu=$(( nu + 1 )); unders[nu]="${arg#--under=}" ;;
      --under) want_under=1 ;;
      -*) echo "wrap.sh scan: unknown flag '$arg'" >&2; return 64 ;;
      *) _reject_packed scan "$arg" || return 64
         if [ "$want_under" = 1 ]; then nu=$(( nu + 1 )); unders[nu]="$arg"; want_under=0
         else count=$(( count + 1 )); repos[count]="$arg"; fi ;;
    esac
  done
  if [ "$want_under" = 1 ]; then _expand_bare_under scan || return 64; fi
  [ "$count" -ge 1 ] || [ "$nu" -ge 1 ] || { echo "usage: wrap.sh scan [--json] [--under <root>]... <repo> [<repo>...]" >&2; return 64; }
  while [ "$i" -le "$nu" ]; do
    if [ "$json" = 1 ]; then _add_under "${unders[$i]}" >&2; else _add_under "${unders[$i]}"; fi
    i=$(( i + 1 ))
  done
  ghs="$(_gh_state)"
  i=1
  if [ "$json" = 1 ]; then
    while [ "$i" -le "$count" ]; do _scan_repo_json "${repos[$i]}" "$ghs"; i=$(( i + 1 )); done
    return 0
  fi
  while [ "$i" -le "$count" ]; do _scan_repo "${repos[$i]}" "$ghs"; i=$(( i + 1 )); done
  echo "===================================================================="
  echo "Report only. Deletion, merging and pulling stay a judgment call."
  return 0
}
