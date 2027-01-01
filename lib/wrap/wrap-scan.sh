# wrap-scan.sh -- the scan verb and its helpers; sourced by lib/wrap/wrap.sh.
# shellcheck shell=bash


# --------------------------------------------------------------------------- scan

# _scan_verdict <repo> <def> <ghs> <branch> [<merged prs json>] -- one word for a local branch:
# ancestor, absorbed, squash, contained or husk (each safe to -D), else leave. The proofs name full
# refs (see branch_merged). A squash merge needs the gh proof, read from the batched PR file when
# the caller has one; any LEAVE reads the same here, apply is where tip, base and none part ways.
_scan_verdict() {
  local lcode lreason
  local -a pj_args=()
  [ -z "${5:-}" ] || pj_args=(--prs-json "$5")
  read -r lcode lreason _ <<< "$(branch_merged ${pj_args[@]+"${pj_args[@]}"} "$1" "$2" "$3" "$4")"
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

# _scan_fetch_lock <repo> -- under the pool, worktrees of one repo fetch one after the other: two
# fetches into the same refs fail on git's ref locks. Sets _SCAN_LOCK, empty when no lock is held.
_scan_fetch_lock() {
  local key miss=0
  _SCAN_LOCK=""
  [ -n "${_SCAN_POOL_TMP:-}" ] || return 0
  key="$(cd "$1" && cd "$(git rev-parse --git-common-dir)" && pwd -P | cksum)" 2>/dev/null || return 0
  key="$_SCAN_POOL_TMP/fetch.${key%% *}"
  until mkdir "$key" 2>/dev/null; do
    [ -d "$key" ] || miss=$(( miss + 1 ))
    [ "$miss" -lt 50 ] || return 0
    sleep 0.1
  done
  _SCAN_LOCK="$key"
}

# _scan_gather <repo> <gh state> <workdir> -- `git fetch --prune` and the one batched GraphQL read
# of the repo's merged and open PRs, run at the same time. Sets _SCAN_FETCH_RC (0 fetched, 124
# timed out, else failed) and _SCAN_BATCH (1 when <workdir>/merged.json and open.json hold a
# verified answer; 0 sends the callers to the per-branch gh reads). The batch names every local
# branch except main and master: a superset of the branches the report judges, never fewer.
_scan_gather() {
  local repo="$1" ghs="$2" wd="$3" b n=0 bp=""
  local -a bl=()
  _SCAN_BATCH=0
  if [ "$ghs" = ok ] && [ -n "$wd" ]; then
    for b in $(git -C "$repo" for-each-ref --format='%(refname:lstrip=2)' refs/heads/); do
      case "$b" in main|master) continue ;; esac
      bl[n]="$b"; n=$(( n + 1 ))
    done
    if [ "$n" -gt 0 ]; then
      ( branch_merged_batch_fetch "$repo" "$ghs" "$wd/merged.json" "$wd/open.json" "" -- "${bl[@]}" ) >/dev/null 2>&1 &
      bp=$!
    fi
  fi
  _scan_fetch_lock "$repo"
  _net_run "${WRAP_FETCH_TIMEOUT:-120}" git -C "$repo" fetch --prune -q 2>/dev/null
  _SCAN_FETCH_RC=$?
  [ -z "$_SCAN_LOCK" ] || rmdir "$_SCAN_LOCK" 2>/dev/null
  if [ -n "$bp" ] && wait "$bp" && [ -s "$wd/merged.json" ]; then _SCAN_BATCH=1; fi
  return 0
}

# _scan_fetch_note -- the report line for a fetch that did not finish, empty when it did.
_scan_fetch_note() {
  case "$_SCAN_FETCH_RC" in
    0) ;;
    124) printf '(fetch timed out after %ss; counts may be stale)\n' "${WRAP_FETCH_TIMEOUT:-120}" ;;
    *) printf '(fetch failed; counts may be stale)\n' ;;
  esac
}

# _scan_own_prs <repo> <workdir> -- the open PRs the operator authored, a JSON array, exit 1 when
# they cannot be read. The batched open-PR list answers when it holds fewer than a full page (a
# full page is _open_own_prs's cap note, so it keeps that path); otherwise the login is cached
# per run and the list is one gh call.
_scan_own_prs() {
  local repo="$1" wd="$2" me="${_WRAP_GH_LOGIN:-}" list
  if [ "${_SCAN_BATCH:-0}" = 1 ] && [ -n "$me" ] && [ -s "$wd/open.json" ]; then
    list="$(jq -c --arg me "$me" --argjson lim "$_OWN_PR_LIMIT" '
      if length >= $lim then empty
      else [.[] | select((.author.login // "") | ascii_downcase == ($me | ascii_downcase))
            | {number, title, headRefName}] end' "$wd/open.json" 2>/dev/null)"
    if [ -n "$list" ]; then printf '%s\n' "$list"; return 0; fi
  fi
  _open_own_prs "$(_origin_url "$repo")"
}

# _scan_with_workdir <body fn> <repo> <gh state> -- run a per-repo body with a scratch dir and the
# per-repo gh deadfile armed. An empty dir (mktemp failed) sends the body to the per-branch path.
_scan_with_workdir() {
  local body="$1" wd rc
  wd="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX" 2>/dev/null)" || wd=""
  _WRAP_GH_DEADFILE="${wd:+$wd/gh-dead}"
  "$body" "$2" "$3" "$wd"; rc=$?
  _WRAP_GH_DEADFILE=""
  [ -z "$wd" ] || rm -rf "$wd"
  return "$rc"
}

_scan_repo() { _scan_with_workdir _scan_repo_body "$1" "$2"; }

_scan_repo_body() {
  local repo="$1" ghs="$2" wd="$3" note
  _is_repo "$repo" || { echo "== ${repo}: not a git repo, skipped"; return 0; }
  echo "===================================================================="
  echo "== ${repo}"
  _scan_gather "$repo" "$ghs" "$wd"
  note="$(_scan_fetch_note)"
  [ -z "$note" ] || echo "  $note"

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
  local b pj=""
  [ "$_SCAN_BATCH" = 1 ] && pj="$wd/merged.json"
  for b in $(git -C "$repo" for-each-ref --format='%(refname:lstrip=2)' refs/heads/); do
    case "$b" in "$def"|main|master) continue ;; esac
    case "$(_scan_verdict "$repo" "$def" "$ghs" "$b" "$pj")" in
      ancestor)  echo "     ${b}  [SAFE-d: ancestor of origin/${def}]" ;;
      absorbed)  echo "     ${b}  [ABSORBED: content already on origin/${def}, safe to -D]" ;;
      squash)    echo "     ${b}  [SQUASH-MERGED per gh: safe to -D]" ;;
      contained) echo "     ${b}  [CONTAINED: pull/N/head snapshot of a merged PR, safe to -D]" ;;
      husk)      echo "     ${b}  [HUSK: zero-commit branch idle >= 60m, tip on origin/${def}: safe to -D]" ;;
      *)         echo "     ${b}  [NOT merged / unknown: LEAVE]" ;;
    esac
  done
  if _gh_dead; then
    echo "     (gh timed out after ${WRAP_GH_TIMEOUT:-30}s: merge proofs that need gh were skipped, those branches read LEAVE)"
  fi

  echo "-- open PRs authored by me:"
  case "$ghs" in
    ok)
      local own
      if own="$(_scan_own_prs "$repo" "$wd")"; then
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
_scan_repo_json() { _scan_with_workdir _scan_repo_json_body "$1" "$2"; }

_scan_repo_json_body() {
  local repo="$1" ghs="$2" wd="$3" def="" cur ahead behind fetched=true b v brs="" prs="null" note="" pj=""
  if ! _is_repo "$repo"; then
    jq -nc --arg p "$repo" '{path: $p, error: "not a git repo"}'; return 0
  fi
  _scan_gather "$repo" "$ghs" "$wd"
  [ "$_SCAN_FETCH_RC" = 0 ] || fetched=false
  if ! def="$(_default_branch "$repo")"; then
    jq -nc --arg p "$repo" --argjson f "$fetched" \
      '{path: $p, error: "no default branch resolved (origin/HEAD, origin/main and origin/master all absent)", fetched: $f}'
    return 0
  fi
  cur="$(git -C "$repo" branch --show-current 2>/dev/null)"
  read -r ahead behind <<< "$(_scan_ahead_behind "$repo" "$def")"
  [ "$ahead" != '?' ] || ahead=null
  [ "$behind" != '?' ] || behind=null
  [ "$_SCAN_BATCH" = 1 ] && pj="$wd/merged.json"
  for b in $(git -C "$repo" for-each-ref --format='%(refname:lstrip=2)' refs/heads/); do
    case "$b" in "$def"|main|master) continue ;; esac
    v="$(_scan_verdict "$repo" "$def" "$ghs" "$b" "$pj")"
    brs="${brs}${b}"$'\t'"${v}"$'\n'
  done
  if [ "$ghs" = ok ]; then
    local own
    if own="$(_scan_own_prs "$repo" "$wd")"; then
      prs="$(printf '%s' "$own" | jq -c 'map({number, title, head: .headRefName})' 2>/dev/null)" || prs="null"
      [ -n "$prs" ] || prs="null"
    elif _gh_dead; then
      note="gh timed out after ${WRAP_GH_TIMEOUT:-30}s"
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

# _scan_pool_stop -- INT/TERM/HUP while the pool runs: stop the repo jobs, drop the scratch dir.
_scan_pool_stop() {
  local p
  for p in $_SCAN_POOL_PIDS; do kill -TERM "$p" 2>/dev/null; done
  wait 2>/dev/null
  [ -z "$_SCAN_POOL_TMP" ] || rm -rf "$_SCAN_POOL_TMP"
  exit "${1:-130}"
}

# _scan_pool <json 0|1> <gh state> <jobs> <count> -- scan the CALLER's repos[1..count] at most
# <jobs> at a time (bash dynamic scope, like _add_under). Every repo writes its own stdout and
# stderr to a file; the files are replayed in repo order once all finish, so the report reads the
# same as the serial one. A job that died before finishing reports that line instead of vanishing.
# Returns 2 without scanning when no scratch dir can be made (the caller scans serially).
_scan_pool() {
  local json="$1" ghs="$2" jobs="$3" n="$4" i=1 p live
  local -a pids=() keep=()
  _SCAN_POOL_TMP="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX" 2>/dev/null)" || { _SCAN_POOL_TMP=""; return 2; }
  _SCAN_POOL_PIDS=""
  trap '_scan_pool_stop 130' INT
  trap '_scan_pool_stop 143' TERM HUP
  while [ "$i" -le "$n" ]; do
    while :; do
      live=0; keep=()
      for p in ${pids[@]+"${pids[@]}"}; do
        if kill -0 "$p" 2>/dev/null; then keep[live]="$p"; live=$(( live + 1 )); else wait "$p" 2>/dev/null; fi
      done
      pids=(${keep[@]+"${keep[@]}"})
      [ "$live" -lt "$jobs" ] && break
      sleep 0.05
    done
    if [ "$json" = 1 ]; then
      ( _scan_repo_json "${repos[$i]}" "$ghs" && : > "$_SCAN_POOL_TMP/$i.done" ) > "$_SCAN_POOL_TMP/$i.out" 2> "$_SCAN_POOL_TMP/$i.err" &
    else
      ( _scan_repo "${repos[$i]}" "$ghs" && : > "$_SCAN_POOL_TMP/$i.done" ) > "$_SCAN_POOL_TMP/$i.out" 2> "$_SCAN_POOL_TMP/$i.err" &
    fi
    pids[${#pids[@]}]=$!
    _SCAN_POOL_PIDS="${pids[*]}"
    i=$(( i + 1 ))
  done
  for p in ${pids[@]+"${pids[@]}"}; do wait "$p" 2>/dev/null; done
  _SCAN_POOL_PIDS=""
  trap - INT TERM HUP
  i=1
  while [ "$i" -le "$n" ]; do
    if [ -e "$_SCAN_POOL_TMP/$i.done" ]; then
      cat "$_SCAN_POOL_TMP/$i.out"
    elif [ "$json" = 1 ]; then
      jq -nc --arg p "${repos[$i]}" '{path: $p, error: "scan did not complete"}'
    else
      echo "== ${repos[$i]}: scan did not complete"
    fi
    [ ! -s "$_SCAN_POOL_TMP/$i.err" ] || cat "$_SCAN_POOL_TMP/$i.err" >&2
    i=$(( i + 1 ))
  done
  rm -rf "$_SCAN_POOL_TMP"; _SCAN_POOL_TMP=""
  return 0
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
  # A dropped connection must fail a call, not hang the verb: git's own low-speed abort, a gh
  # timeout knob, and no credential prompt in a background job. Caller-set values win.
  export GIT_HTTP_LOW_SPEED_LIMIT="${GIT_HTTP_LOW_SPEED_LIMIT:-1000}" GIT_HTTP_LOW_SPEED_TIME="${GIT_HTTP_LOW_SPEED_TIME:-15}"
  export GH_HTTP_TIMEOUT="${GH_HTTP_TIMEOUT:-15}" GIT_TERMINAL_PROMPT="${GIT_TERMINAL_PROMPT:-0}"
  ghs="$(_gh_state)"
  _WRAP_GH_LOGIN=""
  [ "$ghs" != ok ] || _WRAP_GH_LOGIN="$(_gh_run api user --jq .login 2>/dev/null)" || _WRAP_GH_LOGIN=""
  local jobs="${WRAP_SCAN_JOBS:-8}" serial=1 prc
  case "$jobs" in ''|*[!0-9]*|0) jobs=8 ;; esac
  if [ "$count" -gt 1 ] && [ "$jobs" -gt 1 ]; then
    _scan_pool "$json" "$ghs" "$jobs" "$count"; prc=$?
    [ "$prc" -eq 2 ] || serial=0
  fi
  if [ "$serial" = 1 ]; then
    i=1
    if [ "$json" = 1 ]; then
      while [ "$i" -le "$count" ]; do _scan_repo_json "${repos[$i]}" "$ghs"; i=$(( i + 1 )); done
    else
      while [ "$i" -le "$count" ]; do _scan_repo "${repos[$i]}" "$ghs"; i=$(( i + 1 )); done
    fi
  fi
  _WRAP_GH_LOGIN=""
  [ "$json" = 1 ] && return 0
  echo "===================================================================="
  echo "Report only. Deletion, merging and pulling stay a judgment call."
  return 0
}
