# wrap-common.sh -- helpers and run-state shared by every wrap verb; sourced by lib/wrap/wrap.sh.
# shellcheck shell=bash

# The merged-check helpers (branch_merged, _absorbed, _squash_*, _origin_url, _gh_state, _gh_note) live in one file
# that wt.sh and the hooks can source without the wrap library.
# shellcheck source=lib/gate/branch-merged.sh
source "${BASH_SOURCE[0]%/*}/../gate/branch-merged.sh" || { echo "FATAL: lib/gate/branch-merged.sh missing or unreadable" >&2; exit 1; }
# The worktree-removal safety guard (_wt_ignored_guard, _wt_remove_guard, _ignored_match, _san, ...) lives in one file
# shared with wt.sh, orchestrate.sh, and board-writeback.sh.
# shellcheck source=lib/wrap/wt-guard.sh
source "${BASH_SOURCE[0]%/*}/wt-guard.sh" || { echo "FATAL: lib/wrap/wt-guard.sh missing or unreadable" >&2; exit 1; }
# shellcheck source=lib/host/atomic-mkdir.sh
source "${BASH_SOURCE[0]%/*}/../host/atomic-mkdir.sh" || { echo "FATAL: lib/host/atomic-mkdir.sh missing or unreadable" >&2; exit 1; }

# --------------------------------------------------------------------------- helpers

_is_repo() { [ -e "$1/.git" ] || git -C "$1" rev-parse --git-dir >/dev/null 2>&1; }

# _hint_no_repo <verb> [<path>] -- the line after a usage refusal that got no <repo>: <repo>
# never defaults to the current directory. Name the main repo that holds <path> (an --own
# worktree), else the current directory's, so the hint never points at another repo.
_hint_no_repo() {
  local common where="This checkout's"
  [ -n "${2:-}" ] && where="The --own worktree's"
  common="$(git -C "${2:-.}" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"
  case "$common" in
    */.git) echo "wrap.sh $1: no <repo> given; it never defaults to the current directory. ${where} repo is ${common%/.git}" >&2 ;;
    *) echo "wrap.sh $1: no <repo> given; it never defaults to the current directory" >&2 ;;
  esac
}

# _hint_repo <verb> <arg> -- the line after "<arg> is not a git repo" when <arg> is a bare
# name: <repo> is a path, so name the one checkout of that name under wrap.roots, if any.
_hint_repo() {
  local root hit="" n=0
  case "$2" in */*|"") return 0 ;; esac
  for root in $(kit_config_get_root wrap.roots ""); do
    root="${root/#\~/$HOME}"
    if [ -e "$root/$2/.git" ]; then hit="$root/$2"; n=$(( n + 1 )); fi
  done
  if [ "$n" -eq 1 ]; then
    echo "wrap.sh $1: <repo> is a path, not a name; did you mean ${hit}?" >&2
  else
    echo "wrap.sh $1: <repo> is a path to a checkout, not a name" >&2
  fi
}


_ref_exists() { git -C "$1" show-ref --verify --quiet "$2"; }

# _default_branch <repo> -- origin/HEAD when it resolves to a live remote ref, else main,
# else master. Exit 1 when none resolves; the caller skips that repo.
_default_branch() {
  local repo="$1" ref name
  ref="$(git -C "$repo" symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null)"
  if [ -n "$ref" ]; then
    name="${ref#refs/remotes/origin/}"
    if [ "$name" != "$ref" ] && _ref_exists "$repo" "refs/remotes/origin/$name"; then
      printf '%s\n' "$name"; return 0
    fi
  fi
  for name in main master; do
    if _ref_exists "$repo" "refs/remotes/origin/$name"; then printf '%s\n' "$name"; return 0; fi
  done
  return 1
}

# _reject_packed <verb> <arg> -- exit 64 (message on stderr) when a positional looks like
# several flags packed into one word, the shape an unsplit variable (zsh `$args`) produces:
# " --own /path". Without this the word becomes a "repo" and the --own scope is silently lost.
# A real path with spaces still passes unless it holds whitespace followed by `--`.
_reject_packed() {
  local trimmed="${2#"${2%%[![:space:]]*}"}"
  case "$trimmed" in -*) ;; *)
    case "$2" in *[[:space:]]--*) ;; *) return 0 ;; esac ;;
  esac
  echo "wrap.sh $1: argument '$2' looks like flags packed into one word (an unsplit variable?); pass each flag and path as its own argument" >&2
  return 64
}


# _gh_merge_transient -- reads a captured `gh pr merge` error on stdin; exit 0
# when the text reads transient (worth a retry), 1 for a real refusal. The
# whitelist names the failure shapes an outage actually prints; anything else
# (not mergeable, draft, conflict, a --match-head-commit mismatch, auth) falls
# through to the caller on the first try.
_gh_merge_transient() {
  grep -qiE 'HTTP (500|502|503|504|507|509|429)|bad gateway|gateway timeout'\
'|service unavailable|executing (your )?query|went wrong|rate.?limit'\
'|timed? ?out|connection reset|connection refused|TLS handshake|EOF'\
'|temporar|failed to connect'
}

# _ship_gate_check <dir> <branch> <label> [stage] -- run hooks/ship-gate.sh on <dir>'s HEAD the way the
# PreToolUse hook would on a push of that HEAD to <branch>. The hook only sees a literal push
# in a Bash command, never the push (or merge) a wrap verb makes from inside its own script, so
# each verb calls this before it pushes or merges. The command names HEAD as the source
# (`HEAD:refs/heads/<branch>`): the gate's push parser resolves a bare branch name to the LOCAL
# branch of that name, which in a detached scratch worktree is absent or stale. Fails closed: a missing gate or a non-zero
# exit prints "<label>: ship-gate blocked the push" plus the gate's own reason on stderr and
# returns 2. WRAP_LAND_SHIP_GATE overrides the gate path (tests only; announced when set).
# The wrap verbs push to merge, so the gate runs at the merge stage (the default of [stage]): the ledger
# rules block here, and only here, where the plain feature-branch push hook defers them. A caller that only
# opens a draft PR passes `push` as the 4th argument. The stage is NEVER read from the caller's environment:
# an ambient KIT_SHIP_GATE_STAGE=push must not defer the merge-time rules.
_ship_gate_check() {
  local dir="$1" branch="$2" label="$3" stage="${4:-merge}" gate gate_err gate_rc
  gate="${WRAP_LAND_SHIP_GATE:-$SELF_DIR/../../hooks/ship-gate.sh}"
  [ -z "${WRAP_LAND_SHIP_GATE:-}" ] || echo "     note: ship-gate path overridden by WRAP_LAND_SHIP_GATE (${gate})" >&2
  if [ ! -f "$gate" ]; then
    echo "     ${label}: ship-gate blocked the push" >&2
    echo "     ship-gate hook not found: ${gate}" >&2
    return 2
  fi
  # Stdout is dropped (a hook can print a JSON systemMessage there); stderr is the reason.
  gate_err="$(jq -n --arg cwd "$dir" --arg cmd "git push origin HEAD:refs/heads/${branch}" '{cwd: $cwd, tool_input: {command: $cmd}}' \
    | KIT_SHIP_GATE_STAGE="$stage" CLAUDE_PLUGIN_ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$SELF_DIR/../.." && pwd)}" bash "$gate" 2>&1 >/dev/null)"; gate_rc=$?
  if [ "$gate_rc" -ne 0 ]; then
    echo "     ${label}: ship-gate blocked the push" >&2
    [ -z "$gate_err" ] || printf '%s\n' "$gate_err" >&2
    return 2
  fi
  return 0
}

# _pr_url_from_create <captured gh pr create output> -- the LAST line that is a GitHub PR URL
# (`https://<host>/<owner>/<repo>/pull/<digits>`, trailing whitespace allowed). gh prints the URL
# and, on newer versions, a hint block after it, so the last line is not the URL. Callers read the
# number as `${url##*/}`. A URL inside a longer line (the hint block's `gh event listen --resource
# <url> ...`) does not count. Prints nothing and returns 1 when no line is a PR URL; callers add
# `|| true` and refuse on the empty number.
_pr_url_from_create() {
  local line num url=""
  while IFS= read -r line; do
    line="${line%"${line##*[![:space:]]}"}"
    case "$line" in
      https://*/*/*/pull/*[0-9])
        num="${line##*/pull/}"
        case "$num" in ''|*[!0-9]*) ;; *) url="$line" ;; esac ;;
    esac
  done <<<"$1"
  [ -n "$url" ] || return 1
  printf '%s\n' "$url"
}

# _gh_join_out_err <stdout> <stderr> -- combine captured stdout and stderr for failure diagnostics
# without emitting a blank separator when either side is empty.
_gh_join_out_err() {
  if [ -n "$1" ] && [ -n "$2" ]; then
    printf '%s\n%s\n' "$1" "$2"
  elif [ -n "$2" ]; then
    printf '%s\n' "$2"
  elif [ -n "$1" ]; then
    printf '%s\n' "$1"
  fi
}

# _gh_pr_create <args...> -- run `gh pr create <args...>` with stderr separated into a temp file
# so gh 2.105+ agent hints on stderr never enter the stdout parsed by `_pr_url_from_create`.
# Sets _GH_CREATE_OUT (stdout) and _GH_CREATE_ERR (stderr) and returns gh's exit code.
_GH_CREATE_OUT=""
_GH_CREATE_ERR=""
_gh_pr_create() {
  local errf rc=0
  _GH_CREATE_OUT=""
  _GH_CREATE_ERR=""
  errf="$(mktemp "${TMPDIR:-/tmp}/wrap-gh-create.XXXXXX")" || {
    _GH_CREATE_ERR="mktemp failed"
    return 1
  }
  _GH_CREATE_OUT="$(gh pr create "$@" 2>|"$errf")"; rc=$?
  _GH_CREATE_ERR="$(cat "$errf" 2>/dev/null || true)"
  rm -f "$errf"
  : "$_GH_CREATE_OUT" "$_GH_CREATE_ERR"
  return "$rc"
}

# _wrap_strip_ai_coauthors [text] -- remove AI/bot Co-Authored-By: trailer lines
# (case-insensitive) while strictly preserving human Co-Authored-By: lines
# (including humans named Claude/Devin/Gemini) and trimming redundant trailing
# blank lines left behind by stripped trailers.
# Reads stdin when called with no arguments, or processes $1 when supplied.
_wrap_strip_ai_coauthors() {
  if [ $# -gt 0 ]; then
    printf '%s\n' "$1" | _wrap_strip_ai_coauthors
    return $?
  fi
  env LC_ALL=C awk '
    {
      sub(/\r$/, "")
      low = tolower($0)
      if (low ~ /^[[:space:]]*co-authored-by:[[:space:]]*/) {
        rest = low
        sub(/^[[:space:]]*co-authored-by:[[:space:]]*/, "", rest)
        name = rest
        email = ""
        lt = index(rest, "<")
        if (lt > 0) {
          name = substr(rest, 1, lt - 1)
          email = substr(rest, lt + 1)
          gt = index(email, ">")
          if (gt > 0) {
            email = substr(email, 1, gt - 1)
          }
        }
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", name)
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", email)

        is_ai = 0
        # 1. Known AI bot logins, emails, and vendor domains.
        if (rest ~ /(^|[^a-z0-9])(anthropic\.com|cognition\.ai|devin\.ai|devin-ai-integration\[bot\]|openai\.com|copilot@github\.com|copilot-swe-agent|gemini-code-assist|cursoragent|cursor\.sh|cursor\.com|aider\.chat)([^a-z0-9]|$)/) {
          is_ai = 1
        } else if (rest ~ /\[bot\]/ && rest ~ /(^|[^a-z0-9])(claude|devin|codex|openai|gemini|antigravity|copilot|cursor|aider)([^a-z0-9]|$)/) {
          is_ai = 1
        # 2. Compound AI agent names (never match human first+last names).
        } else if (name ~ /(^|[^a-z0-9])(claude[[:space:]_-]+(opus|sonnet|haiku|code|fable|ai|bot|assistant)|devin[[:space:]_-]+(ai|bot|assistant)|openai([[:space:]_-]+(codex|assistant|bot|ai))?|github[[:space:]_-]+copilot|copilot|gemini[[:space:]_-]+(code[[:space:]_-]+assist|cli|ai|bot|pro|flash|ultra)|antigravity|cursor[[:space:]_-]+(agent|ai|bot)|aider|codex[[:space:]_-]+(ai|bot|cli|agent))([^a-z0-9]|$)/) {
          is_ai = 1
        # 3. Exact single-word agent names with no surname when email is noreply, an AI/vendor domain, or absent.
        } else if (name ~ /^(claude|devin|codex|gemini|cursor)$/ && (email == "" || email ~ /(^|[^a-z0-9])(noreply|anthropic\.com|cognition\.ai|devin\.ai|openai\.com|google\.com|github\.com|cursor\.com|cursor\.sh|aider\.chat)([^a-z0-9]|$)/)) {
          is_ai = 1
        }
        if (is_ai) {
          next
        }
      }
      if ($0 ~ /^[[:space:]]*$/) {
        blanks = blanks "\n"
        next
      }
      if (started) {
        printf "%s", blanks
      }
      blanks = ""
      started = 1
      print $0
    }
  '
}

# _wrap_validate_merge_title <title> -- fail closed (exit 1) when a PR merge
# title is empty/unreadable or when the title/scope contains internal
# orchestration tokens (wave/phase labels, or milestone/version tags outside
# legitimate release commits). Case-insensitive and Bash 3.2 compatible.
_wrap_validate_merge_title() {
  local raw="${1:-}" trimmed low reason="" is_release=0 scope=""
  trimmed="$(printf '%s' "$raw" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
  if [ -z "$trimmed" ]; then
    echo "wrap: merge refused - PR title is empty or unreadable" >&2
    echo "  Use a clean conventional commit title describing the change, e.g.:" >&2
    echo "    feat(routing,otel): add per-repo routing overrides and OTLP export" >&2
    echo "  Verify the PR title (gh pr view <number> --json title) and retry." >&2
    return 1
  fi

  low="$(printf '%s' "$trimmed" | env LC_ALL=C tr 'A-Z' 'a-z')"

  # Legitimate release commits are exempt from milestone/version checks,
  # though wave/phase orchestration tokens remain forbidden.
  if printf '%s\n' "$low" | grep -qE '^(chore|build|ci)\(release\)!?:|^release(\([^)]*\))?!?:'; then
    is_release=1
  fi

  # Extract conventional-commit scope if present: <type>(<scope>): ...
  if printf '%s\n' "$low" | grep -qE '^[a-z0-9_-]+\([^)]+\)!?:'; then
    scope="${low#*\(}"
    scope="${scope%%\)*}"
  fi

  if printf '%s\n' "$low" | grep -qE '(^|[^a-z0-9])wave([[:space:]_-]?[0-9]+[a-z]?)([^a-z0-9]|$)'; then
    reason="wave label"
  elif [ -n "$scope" ] && printf '%s\n' "$scope" | grep -qE '(^|[^a-z0-9])w[0-9]+[a-z]?([^a-z0-9]|$)'; then
    reason="wave scope token"
  elif printf '%s\n' "$low" | grep -qE '(^|[^a-z0-9])w[0-9]+[a-z]([^a-z0-9]|$)'; then
    reason="wave label"
  elif printf '%s\n' "$low" | grep -qE '(^|[^a-z0-9])phase([[:space:]_-]?[0-9]+[a-z]?)([^a-z0-9]|$)'; then
    reason="phase label"
  elif printf '%s\n' "$low" | grep -qE '(^|[^a-z0-9])p[0-9]+([^a-z0-9]|$)'; then
    reason="phase label"
  elif [ "$is_release" -eq 0 ] && [ -n "$scope" ] && printf '%s\n' "$scope" | grep -qE '(^|[^a-z0-9])v[0-9]+(\.[0-9]+)*([^a-z0-9]|$)'; then
    reason="milestone/version token in non-release scope"
  elif [ "$is_release" -eq 0 ] && printf '%s\n' "$low" | grep -qE '(^|[^a-z0-9])v([0-9]+\.[0-9]+(\.[0-9]+)?|0[0-9]+)([^a-z0-9]|$)'; then
    reason="milestone/version token in non-release commit"
  fi

  if [ -n "$reason" ]; then
    echo "wrap: merge refused - PR title contains internal orchestration token (${reason}): \"${raw}\"" >&2
    echo "  Use a clean conventional commit title describing the change, e.g.:" >&2
    echo "    feat(routing,otel): add per-repo routing overrides and OTLP export" >&2
    echo "  Rename the PR title (gh pr edit <number> --title \"...\") and retry." >&2
    return 1
  fi
  return 0
}

# cmd_check_title <title> -- the merge title rule on its own, so a caller can test a title
# before it opens a PR. Exit 0 when the merge would accept it, 1 with the reason when not.
cmd_check_title() {
  [ $# -eq 1 ] || { echo 'usage: wrap.sh check-title "<title>"' >&2; return 64; }
  _wrap_validate_merge_title "$1"
}

# _gh_merge_retry <pr> <repo-url> <head-oid> [<title> <body>] -- `gh pr merge`
# behind a bounded transient-error retry: WRAP_MERGE_RETRY_MAX attempts (default 3)
# with attempt * WRAP_MERGE_RETRY_SLEEP seconds of backoff (default 5). Enforces
# commit-message hygiene before merging: rejects empty/unresolvable titles or
# orchestration tokens in the merge title and strips AI Co-Authored-By: trailers,
# always passing explicit --subject and --body so GitHub never synthesizes a
# squash body with raw branch trailers. A real refusal returns on the first try
# with its original exit code and output.
WRAP_MERGE_RETRY_MAX=${WRAP_MERGE_RETRY_MAX:-3}
WRAP_MERGE_RETRY_SLEEP=${WRAP_MERGE_RETRY_SLEEP:-5}
WRAP_MERGE_HYGIENE_REFUSED=0
_gh_merge_retry() {
  local n="$1" url="$2" head_oid="$3"
  local has_meta=0 title="" body="" pr_meta clean_subject clean_body
  WRAP_MERGE_HYGIENE_REFUSED=0
  : "$WRAP_MERGE_HYGIENE_REFUSED"
  if [ $# -ge 4 ]; then
    has_meta=1
    title="$4"
    body="${5:-}"
  fi
  if [ "$has_meta" -eq 0 ]; then
    if ! pr_meta="$(gh pr view "$n" --repo "$url" --json title,body 2>/dev/null)" || [ -z "$pr_meta" ]; then
      echo "wrap: merge refused - failed to read PR #${n} title/body via gh pr view" >&2
      WRAP_MERGE_HYGIENE_REFUSED=1
      return 2
    fi
    title="$(printf '%s' "$pr_meta" | jq -r '.title // ""' 2>/dev/null)"
    body="$(printf '%s' "$pr_meta" | jq -r '.body // ""' 2>/dev/null)"
  fi
  if ! _wrap_validate_merge_title "$title"; then
    WRAP_MERGE_HYGIENE_REFUSED=1
    return 2
  fi
  clean_subject="$(_wrap_strip_ai_coauthors "$title")"
  if [ -z "$clean_subject" ]; then
    echo "wrap: merge refused - PR #${n} merge subject is empty after sanitization" >&2
    WRAP_MERGE_HYGIENE_REFUSED=1
    return 2
  fi
  clean_body="$(_wrap_strip_ai_coauthors "$body")"
  local attempt=1 out err diag errf rc
  while :; do
    errf="$(mktemp "${TMPDIR:-/tmp}/wrap-gh-merge.XXXXXX")" || {
      echo "merge #${n}: mktemp failed" >&2
      return 2
    }
    out="$(gh pr merge "$n" --repo "$url" --squash --match-head-commit "$head_oid" \
      --subject "$clean_subject" --body "$clean_body" 2>|"$errf")"; rc=$?
    err="$(cat "$errf" 2>/dev/null || true)"
    rm -f "$errf"
    if [ "$rc" -eq 0 ]; then
      [ -z "$out" ] || printf '%s\n' "$out"
      return 0
    fi
    diag="$(_gh_join_out_err "$out" "$err")"
    # A merge that landed but whose answer 5xx'd reads "already merged" on the
    # retry: treat it as the success it is. The caller still verifies MERGED.
    printf '%s' "$diag" | grep -qi 'already merged' && { [ -z "$out" ] || printf '%s\n' "$out"; return 0; }
    if [ "$attempt" -ge "$WRAP_MERGE_RETRY_MAX" ] || \
       ! printf '%s' "$diag" | _gh_merge_transient; then
      printf '%s\n' "$diag" >&2; return "$rc"
    fi
    echo "merge #${n}: transient GitHub error (attempt ${attempt}/${WRAP_MERGE_RETRY_MAX})," \
      "retrying in $((attempt * WRAP_MERGE_RETRY_SLEEP))s" >&2
    sleep "$((attempt * WRAP_MERGE_RETRY_SLEEP))"
    attempt=$((attempt + 1))
  done
}

# _merge_pr <pr> <repo-url> <head-oid> <repo-dir> [<slug> <default-branch> [<title> <body>]] --
# the one merge call of `wrap land` and `wrap merge`. A repo that sets `[merge] command`
# (lib/config/merge-command.sh) merges through it, exactly once, with its output on the
# terminal and its exit code returned; the plain merge above runs only when the key is unset.
# WRAP_MERGE_PROJECT is 1 whenever the project command was in charge (it refused, could not
# be read, or could not be run), so a caller stops on it and never tries another way to merge.
# <repo-dir> is the local checkout; with none, <slug> and <default-branch> name the repo and
# the key is read through gh, but there is no checkout to run it in, so a set key refuses the merge.
WRAP_MERGE_PROJECT=0
_merge_pr() {
  local n="$1" url="$2" head_oid="$3" mrepo="${4:-}" mslug="${5:-}" mdef="${6:-}" mcmd mrc=1
  local has_meta=0 mtitle="" mbody=""
  if [ $# -ge 7 ]; then
    has_meta=1
    mtitle="$7"
    mbody="${8:-}"
  fi
  WRAP_MERGE_PROJECT=0
  WRAP_MERGE_HYGIENE_REFUSED=0
  : "$WRAP_MERGE_HYGIENE_REFUSED"
  if [ -n "$mrepo" ]; then
    mcmd="$(kit_merge_command "$mrepo" "$mdef")"; mrc=$?
  elif [ -n "$mslug" ]; then
    mcmd="$(kit_merge_command_slug "$mslug" "$mdef")"; mrc=$?
  else
    echo "merge #${n}: no repo to read the project merge command from; refusing to merge" >&2
    WRAP_MERGE_PROJECT=1; return 2
  fi
  case "$mrc" in
    1)
      if [ "$has_meta" -eq 1 ]; then
        _gh_merge_retry "$n" "$url" "$head_oid" "$mtitle" "$mbody"; return $?
      else
        _gh_merge_retry "$n" "$url" "$head_oid"; return $?
      fi ;;
    0)
      WRAP_MERGE_PROJECT=1
      if [ -z "$mrepo" ]; then
        echo "merge #${n}: this repo sets [merge] command (${mcmd}); a merge by slug has no checkout to run it in. Run it from a local checkout. Nothing merged." >&2
        return 2
      fi
      echo "merge #${n}: running the project merge command: ${mcmd} ${n}"
      kit_merge_exec "$mrepo" "$mcmd" "$n" "$head_oid" "$mdef" "$url"
      return $? ;;
    *)
      # shellcheck disable=SC2034  # read by the sourcing dispatcher
      WRAP_MERGE_PROJECT=1
      echo "merge #${n}: cannot read the project merge command; refusing to fall back to the plain merge. Nothing merged." >&2
      return 2 ;;
  esac
}

# GNU stat first: on GNU, `-f` means file-system status and prints a mount point with exit 0,
# so a BSD-first order parses garbage on Linux. BSD stat rejects `-c` and falls through.
_mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null; }

_fmode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1" 2>/dev/null; }

_short() { printf '%s' "${1:0:7}"; }

# _SECRET_SHAPED_NAMES -- basename globs (matched lower-cased) that name a credential or a
# key file. _SECRET_SHAPED_DIRS -- path components that hold them. `apply --archive-worktrees`
# never pushes an uncommitted path either list covers: the push is the one step a ref delete
# cannot undo. A bare `*key*` is left out on purpose (keyboard.ts, monkey.py); the key family
# is covered by the narrower globs instead. _SECRET_STRONG_NAMES is the subset that also
# blocks an uncommitted EDIT of a tracked file: names that are never ordinary source.
_SECRET_SHAPED_NAMES=".env* *.env *.pem *.key *.p8 *.p12 *.pfx *.ppk *.jks *.keystore *.kdbx *.asc *.gpg *.ovpn *.tfvars *.tfstate *secret* *credential* *token* *password* *passwd* id_rsa* id_ed25519* id_ecdsa* id_dsa* *_rsa *_ed25519 *_ecdsa deploy_key* *apikey* *api_key* *api-key* *private*key* *_key.json *-key.json *serviceaccount*key* .npmrc .netrc .pgpass .pypirc .htpasswd .s3cfg .boto .dockercfg .dev.vars .envrc auth.json kubeconfig* service-account*.json"
_SECRET_SHAPED_DIRS="secrets .ssh .aws .gnupg .kube .docker"
_SECRET_STRONG_NAMES=".env* *.env *.pem *.key *.p8 *.p12 *.pfx *.ppk *.jks *.keystore *.kdbx id_rsa* id_ed25519* id_ecdsa* id_dsa* *_rsa *_ed25519 *_ecdsa .npmrc .netrc .pgpass .pypirc .htpasswd .s3cfg .dev.vars .envrc kubeconfig*"

# _secret_shaped <path> [strong] -- 0 when the path's basename matches _SECRET_SHAPED_NAMES
# (with `strong`, _SECRET_STRONG_NAMES) or one of its directory components is in
# _SECRET_SHAPED_DIRS. Case-insensitive, under set -f so a glob never expands against the cwd.
_secret_shaped() {
  local p base dir comp pat restore="" hit=1 names="$_SECRET_SHAPED_NAMES"
  [ "${2:-}" = strong ] && names="$_SECRET_STRONG_NAMES"
  # LC_ALL=C through env (never a bash variable): a UTF-8 locale makes tr stop at an invalid
  # byte, which would cut a name short of the part the guard must see.
  p="$(printf '%s' "$1" | env LC_ALL=C tr 'A-Z' 'a-z')"
  base="${p##*/}"
  case "$-" in *f*) ;; *) restore=1; set -f ;; esac
  for pat in $names; do
    # shellcheck disable=SC2254
    case "$base" in $pat) hit=0; break ;; esac
  done
  if [ "$hit" -ne 0 ]; then
    case "$p" in
      */*) dir="${p%/*}/"
           while [ -n "$dir" ]; do
             comp="${dir%%/*}"; dir="${dir#*/}"
             for pat in $_SECRET_SHAPED_DIRS; do
               [ "$comp" = "$pat" ] && { hit=0; break 2; }
             done
           done ;;
    esac
  fi
  [ -z "$restore" ] || set +f
  return "$hit"
}

# _open_own_prs <repo-url> -- the open PRs the operator authored, as a JSON array.
#
# The author filter runs HERE, not on the server: `gh pr list --author` sends gh to the
# GraphQL search index (query PullRequestSearch), which is eventually consistent and omits
# a PR opened seconds ago, so an own green PR silently vanished from `merge` three times on
# one day. The plain list reads repository.pullRequests, which holds the PR the moment it
# exists. Exit 1 when the login or the list does not resolve: a failed read reported as an
# empty set is the same silent miss one hop earlier, so the caller says so instead.
_OWN_PR_LIMIT=100
_open_own_prs() {
  local me list
  me="$(gh api user --jq .login 2>/dev/null)"
  [ -n "$me" ] || return 1
  list="$(gh pr list --repo "$1" --state open --limit "$_OWN_PR_LIMIT" \
    --json number,title,headRefName,author 2>/dev/null)" || return 1
  [ -n "$list" ] || return 1
  # A full page is the one case where an own PR can sit past the cap, so it is named.
  if [ "$(printf '%s' "$list" | jq -r 'length' 2>/dev/null)" = "$_OWN_PR_LIMIT" ]; then
    echo "note: ${1} has at least ${_OWN_PR_LIMIT} open PRs; only the first ${_OWN_PR_LIMIT} were read" >&2
  fi
  printf '%s' "$list" \
    | jq -c --arg me "$me" '[.[] | select((.author.login // "") | ascii_downcase
                                          == ($me | ascii_downcase))]' 2>/dev/null
}


# --------------------------------------------------------------------------- apply

APPLY=0
# shellcheck disable=SC2034  # the run-state defaults below are written by wrap.sh's arg parse and read by the verb files
WORKTREES=0
# shellcheck disable=SC2034
ARCHIVE_UNMERGED=0
# shellcheck disable=SC2034
ARCHIVE_WORKTREES=0
PULL_ONLY=0
# shellcheck disable=SC2034
NO_PULL=0
MODE="DRY-RUN"
FAILURES=0
# shellcheck disable=SC2034
TIPS_FILE=""
# shellcheck disable=SC2034
TIPS_OVERRIDE=""
# shellcheck disable=SC2034
OWN_SET=""   # newline-separated canonical paths from --own; empty = no scope
# shellcheck disable=SC2034
OWN_SEEN=""  # canonical paths matched against the worktree list this run
# shellcheck disable=SC2034
OWN_BRANCHES="" # newline-separated branches the named --own worktrees held, read before removal
# shellcheck disable=SC2034
OWN_N=0      # count of --own flags; OWN_PATHS[1..OWN_N] holds the raw args

# _write_guard <repo> -- 0 when the checkout is free to write, 1 when another writer holds
# it. An index.lock at least LOCK_STALE_SECS old is foreign; a younger one is normal git
# traffic, proven by a passing status call. An unresolvable git dir refuses the write.
_write_guard() {
  # A young index.lock is ordinary git traffic and clears within the stale window; one that
  # persists past it is a writer. Polling the file itself is portable: a `git status` probe
  # contends for the same lock on some git builds and fails for the wrong reason.
  local repo="$1" gd lock age m now waited=0
  gd="$(git -C "$repo" rev-parse --path-format=absolute --git-dir 2>/dev/null)" || return 1
  [ -n "$gd" ] || return 1
  lock="${gd}/index.lock"
  while [ -e "$lock" ]; do
    now="$(date +%s)"; m="$(_mtime "$lock")"
    case "$m" in ''|*[!0-9]*) return 1 ;; esac
    age=$(( now - m ))
    [ "$age" -lt "$LOCK_STALE_SECS" ] || return 1
    [ "$waited" -lt "$LOCK_STALE_SECS" ] || return 1
    sleep 1; waited=$(( waited + 1 ))
  done
  return 0
}

# run <repo> <verdict> <command...> -- print the verdict, execute only under --apply.
# A failed write is reported once and turns the run's exit code into 2. Nothing is retried.
_RUN_LAST_RC=0
run() {
  _RUN_LAST_RC=0
  local repo="$1" verdict="$2"; shift 2
  if ! _write_guard "$repo"; then
    echo "     SKIP ${verdict}: index.lock held by another writer"
    _RUN_LAST_RC=1
    # Under --pull-only the pull is the whole job, so a skipped write is a failed call.
    [ "$PULL_ONLY" = 1 ] && [ "$APPLY" = 1 ] && FAILURES=1
    return 0
  fi
  echo "     [${MODE}] ${verdict}"
  [ "$APPLY" = 1 ] || return 0
  "$@"
  local rc=$?
  _RUN_LAST_RC=$rc
  if [ "$rc" -ne 0 ]; then
    echo "     FAILED ${verdict}: exit ${rc}"
    # shellcheck disable=SC2034  # the caller's summary reads it
    FAILURES=1
  fi
  return 0
}
# _union_marked <repo> <path> -- 0 when .gitattributes declares the path merge=union.
# The repo declares which files resolve by keeping every line from both sides. That
# declaration, not a guess, is what makes carrying local lines across a pull correct.
_union_marked() {
  case "$(git -C "$1" check-attr merge -- "$2" 2>/dev/null)" in
    *"merge: union") return 0 ;;
  esac
  return 1
}

# _union_new_lines <local> <base> <origin> [rest|origin] -- prints, in order and with repeats, the lines
# <local> added over <base> that <origin> has not gained too: what a carry must keep. With
# `rest` it prints <local> without the lines that landed, with `origin` all of <origin>, and puts
# _UNION_MARK behind each new line, so that a merge cannot take a new line for an old one. A set test is not enough: a repeated
# `- status: ok` is new each time. So the added lines of both sides are cut into entries (a
# heading with all below it, a dated line, a board row, else a blank-separated block), and an
# entry landed when it and an entry origin gained agree line by line until one of them ends.
# In doubt a line is kept: a duplicate is visible, a lost line is not. Returns 1, printing
# nothing a caller may use, when the files cannot be compared: a failed tool, or a NUL byte.
_UNION_MARK="$(printf '\001wrap-new\001')"
_union_new_lines() {
  local d f rc=1
  d="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" && [ -d "$d" ] || return 1
  for f in "$1" "$2" "$3"; do tr -d '\000' < "$f" | cmp -s - "$f" || { rm -rf "$d"; return 1; }; done
  if awk 1 "$1" > "$d/l" && awk 1 "$2" > "$d/b" && awk 1 "$3" > "$d/o"; then
    diff "$d/b" "$d/l" > "$d/dl"; [ $? -le 1 ] && { diff "$d/b" "$d/o" > "$d/do"; [ $? -le 1 ]; } \
      && (cd "$d" && _union_new_awk "${4:-}") && rc=0
  fi
  rm -rf "$d"
  return "$rc"
}
# The comparison itself, over the files l, b, o and the two diffs in the current directory.
_union_new_awk() {
  env LC_ALL=C awk -v rest="$1" -v mark="$_UNION_MARK" '
    function lvl(s) {   # 1-6 heading, 7 dated line or board row, 8 any other line
      if (match(s, /^#+ /)) return RLENGTH - 1
      return (s ~ /^([-*|] *)?20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]/ || s ~ /^\| *[A-Z]+-[0-9]+ *\|/) ? 7 : 8
    }
    # diff may report a repeated line one entry too early or late. Slide each run of added
    # lines down as far as it goes, then up to the lowest place where a heading leads it.
    function settle(k,   s, e, u, d, i, l, best, at) {
      for (s = 1; s <= N[k]; s = e + 1) {
        e = s
        if (!F[k, s]) continue
        for (;;) {
          while (F[k, e + 1]) e++
          if (e < N[k] && X[k, s] == X[k, e + 1]) { F[k, s++] = 0; F[k, ++e] = 1 } else break
        }
        best = 9
        for (u = s; ; u--) {
          d = e - s + u
          for (i = u; i < d && X[k, i] == ""; i++) ;
          if ((l = lvl(X[k, i])) < best) { best = l; at = u }
          if (u == 1 || F[k, u - 1] || X[k, u - 1] != X[k, d]) break
        }
        for (i = s; i <= e; i++) F[k, i] = 0
        for (i = at; i <= at + e - s; i++) F[k, i] = 1
      }
    }
    # A new entry on a side that also removed one: diff may read a line both hold as the old
    # one, so only the heading looks added. An entry origin removed is the same when a line was added
    # inside it. widen marks the rest of such an entry as added too.
    function widen(k,   s, e, i, l, h, cur, blank, grown, at) {
      for (s = 1; s <= N[k]; s = e + 1) {
        e = s
        if (!F[k, s]) continue
        while (F[k, e + 1]) e++
        h = cur = blank = grown = 0
        for (i = s; i <= e; i++) {   # h: where the last entry of the run begins
          if (X[k, i] == "") { blank = 1; continue }
          l = lvl(X[k, i])
          if (!h || (l < 8 && l <= cur) || (cur == 8 && blank)) { h = i; cur = l; grown = 0 }
          if (C[k, X[k, i]] > C["b", X[k, i]]) grown = 1
          blank = 0
        }
        if (!h) continue
        i = h - 1
        if (Gone[k] && grown && (cur < 8 || i < 1 || X[k, i] == "" || X[k, i] == "---" || lvl(X[k, i]) < 8)) spread(k, h, e + 1, cur < 8 || paragraph(k, h, e + 1))
        if (k == "o" || lvl(X[k, h]) < 8 || h != first(k, s)) continue
        # The entry around a line added inside it: up from the line to the heading (or dated
        # line) origin lacks, the outermost one below the title.
        at = 0; cur = 8; blank = 0
        for (i = h - 1; i > 0 && cur > 1 && X[k, i] != "---"; i--) {
          if (X[k, i] == "") blank = 1
          if ((l = lvl(X[k, i])) >= cur || i == title[k] || (l == 7 && blank)) continue
          cur = l
          if (!(("o", X[k, i]) in C)) at = i
          if (l == 7) break
        }
        if (at) spread(k, at, at, 1)
      }
    }
    # Is the plain block from h to its blank line an entry? Yes when it opens with a line that is
    # no list item, or stands among other blocks. Not when it holds the first line of an old
    # block: a line was put on top of that one.
    function paragraph(k, h, i,   p, near) {
      for (p = h - 1; p > 0 && X[k, p] == ""; p--) ;
      if (p > 0 && p < h - 1 && X[k, p] != "---" && lvl(X[k, p]) == 8) near = 1
      for (; i <= N[k] && X[k, i] != "" && lvl(X[k, i]) == 8; i++) if (X[k, i] in Top) return 0
      i = first(k, i)
      return near || Blocks > 1 || X[k, h] !~ /^ *([-*+|]|[0-9]+[.)])/ || (i <= N[k] && X[k, i] != "" && X[k, i] != "---" && lvl(X[k, i]) == 8)
    }
    function first(k, i) { while (i < N[k] && X[k, i] == "") i++; return i }
    # Mark the entry that begins at h, from line i to its end. all: every line of it, up to a
    # dated line or board row (an entry of its own); without it, the lines the other side lacks.
    function spread(k, h, i, all,   l, cur, held, other) {
      cur = lvl(X[k, h]); other = (k == "l") ? "o" : "l"
      for (; i <= N[k] && X[k, i] != "---"; i++) {
        l = lvl(X[k, i])
        if (X[k, i] == "") { if (cur == 8) return; if (cur == 7) all = 0; if (!held) held = i; continue }
        if (i > h && l < 8 && (l <= cur || h == title[k])) return
        if (i > h && l == 7) all = 0
        if (!F[k, i] && !all && ((other, X[k, i]) in C)) { held = 0; continue }
        if (!all && !F[k, i]) Keep[k, i] = 1
        for (; held && held < i; held++) F[k, held] = 1
        held = 0; F[k, i] = 1
      }
    }
    # Entries of side k: their line numbers in E, and where they stand (the heading or the
    # first `---` above the run, and whether the run ends the file).
    function entries(k,   i, j, b, l, cur, run, blank, near, enc, sep, last, grown) {
      for (i = 1; i <= N[k]; i++) {
        l = lvl(X[k, i])
        if (!F[k, i]) { run = 0; if (X[k, i] != "") last = b + 1 }
        else if (X[k, i] == "") blank = 1
        else {
          if (!run) enc = near
          if (!run || (l < 8 && l <= cur) || (cur == 8 && blank)) { b++; cur = l; Enc[k, b] = enc }
          run = 1; blank = 0; E[k, b, ++Len[k, b]] = i
        }
        if (l < 8 || (X[k, i] == "---" && !sep++)) near = X[k, i]
      }
      for (i = last; i <= b; i++) Eof[k, i] = 1
      for (i = 1; i <= b; i++) {   # an entry with no line held more often than in base only moved
        grown = 0
        for (j = 1; j <= Len[k, i]; j++) if (Keep[k, E[k, i, j]] || C[k, X[k, E[k, i, j]]] > C["b", X[k, E[k, i, j]]]) grown = 1
        if (!grown) Len[k, i] = 0
      }
      return b
    }
    # How many leading lines entry a and what is left of origin entry b share; 0 when they part
    # before one ends, or when b opens with a common line in some other place.
    function agree(a, b,   n, la, lb, h) {
      la = Len["l", a]; lb = Len["o", b] - Off[b]
      while (n < la && n < lb && X["l", E["l", a, n + 1]] == X["o", E["o", b, Off[b] + n + 1]]) n++
      if (!n || (n < la && n < lb)) return 0
      h = X["l", E["l", a, 1]]
      if (Enc["l", a] == Enc["o", b] || Enc["o", b] == "---") return n
      return (!C["b", h] && (lvl(h) < 8 || (Eof["o", b] && !(("o", "---") in C)))) ? n : 0
    }
    part ~ /^d/ { if (/^</) Gone[substr(part, 2)] = 1   # this side removed a line of base
      if (/^[0-9,]+[ac][0-9,]+$/) {
        split($0, p, /[ac]/); m = split(p[2], q, ",")
        for (i = q[1] + 0; i <= q[m] + 0; i++) F[substr(part, 2), i] = 1
      }; next }
    {
      X[part, ++N[part]] = $0 ""; C[part, $0 ""]++
      if (part == "b" && $0 != "" && (FNR == 1 || X[part, FNR - 1] == "")) { Top[$0 ""] = 1; if (lvl($0) == 8 && $0 != "---") Blocks++ }
      # The title: a level 1 heading that is the only one and the first heading of the file.
      if (lvl($0) < 7 && !Heads[part]++ && lvl($0) == 1) title[part] = FNR
      else if (lvl($0) == 1) title[part] = 0
    }
    END {
      settle("l"); settle("o"); widen("l"); widen("o"); nl = entries("l"); no = entries("o")
      for (a = 1; a <= nl; a++) {
        n = 0
        for (b = 1; b <= no; b++) if ((g = agree(a, b)) > n) { n = g; at = b }
        if (n) Off[at] += n
        for (j = 1; j <= Len["l", a]; j++) New[E["l", a, j]] = (j > n) ? 1 : -1
      }
      # A blank line rides beside a new line, and only into a file that has none of its own.
      if (rest == "origin") { for (i = 1; i <= N["o"]; i++) print X["o", i] (F["o", i] ? mark : ""); exit }
      for (i = 1; i <= N["l"]; i++) {
        s = X["l", i]
        if (rest != "") { if (New[i] != -1) print s (New[i] == 1 ? mark : "") }
        else if (!F["l", i]) { on = 0; held = 0 }
        else if (s == "" && ("o", "") in C) continue
        else if (s == "") { if (on) print s; else held++ }
        else if (New[i] == 1) { while (held > 0) { print ""; held-- }; print s; on = 1 }
        else { on = 0; held = 0 }
      }
    }' part=dl dl part=do do part=l l part=b b part=o o
}

# ---------------------------------------------------- merge cycle: merge, verify, push

# The recovery `land` (and `merge`) runs when GitHub refuses a PR as CONFLICTING while the
# branch is already pushed. A rebase would rewrite pushed history and force the push, so
# the recovery is a merge: origin/<def> into the branch, only the conflict classes
# `_rb_resolve` owns, one fast-forward push, then the caller's second merge attempt.
# Return convention for the whole family: 0 success; 1 refused with <branch> back at <tip>,
# no merge in progress, a clean worktree; 2 when that state could not be restored, the line
# naming what a human runs; 5 on `_merge_default` for a refused conflict cleanly restored,
# so a caller can word that case without parsing output; 130 on an interrupted cycle.
# A caller never downgrades a 2 to a 1.
MVP_HIT=""   # set by the cycle's signal handler; helpers bail the moment it is set
MVP_RC=0     # the handler's own cleanup result; 2 turns the cycle's 130 into a 2
MERGED_OID=""
_MVP_WT=""; _MVP_BRANCH=""; _MVP_TIP=""; _MVP_PUSH=""
_MVP_IGNORED=()  # paths ignored under the PRE-merge rules; recorded before the merge runs

# _mvp_ignored <path> -- 0 when <path> equals a recorded pre-merge ignored entry or sits
# under a recorded ignored directory (those carry a trailing slash). The set is how the
# cycle tells "work the merge created" from "an operator file origin's .gitignore change
# just exposed": under the new rules the file is untracked, so it must never be staged or
# deleted.
_mvp_ignored() {
  local p="$1" e
  for e in ${_MVP_IGNORED[@]+"${_MVP_IGNORED[@]}"}; do
    [ "$p" = "$e" ] && return 0
    case "$e" in */) case "$p" in "$e"*) return 0 ;; esac ;; esac
  done
  return 1
}

# _merge_restore <wt> <branch> <tip> -- leave a stopped merge with the branch back at <tip>.
# Reads the state, never a flag, because the trap calls it too. The worktree copies the
# merge left changed that are NOT unmerged go back from the index (`merge --abort` owns the
# unmerged ones), then every new untracked path is removed one `rm` at a time (the checkout
# started clean, so none of them predates the merge), then `merge --abort`. The order is
# load-bearing: git 2.55 refuses the abort while an auto-merged staged path has a different
# worktree copy, which is exactly what the generator or the resolver leaves behind.
_merge_restore() {
  local wt="$1" branch="$2" tip="$3" p gd
  local -a unmerged=() changed=()
  while IFS= read -r -d '' p; do unmerged+=("$p"); done \
    < <(git -C "$wt" diff --name-only --diff-filter=U -z 2>/dev/null)
  while IFS= read -r -d '' p; do
    _rb_has "$p" ${unmerged[@]+"${unmerged[@]}"} || changed+=("$p")
  done < <(git -C "$wt" diff --name-only -z 2>/dev/null)
  [ "${#changed[@]}" -gt 0 ] && git -C "$wt" checkout -q -- "${changed[@]}" 2>/dev/null
  # A path the pre-merge rules ignored (an operator's .env, a node_modules/) can surface as
  # untracked once the merge brings origin's .gitignore; it is not this merge's work, so the
  # sweep skips it and the file survives the abort.
  while IFS= read -r -d '' p; do _mvp_ignored "$p" || rm -f -- "$wt/$p"; done \
    < <(git -C "$wt" ls-files -o --exclude-standard -z 2>/dev/null)
  git -C "$wt" merge --abort >/dev/null 2>&1
  gd="$(git -C "$wt" rev-parse --path-format=absolute --git-dir 2>/dev/null)"
  if [ "$(git -C "$wt" rev-parse HEAD 2>/dev/null)" = "$tip" ] \
     && { [ -z "$gd" ] || [ ! -e "$gd/MERGE_HEAD" ]; } \
     && [ -z "$(git -C "$wt" status --porcelain --untracked-files=all 2>/dev/null)" ]; then
    echo "     aborted; ${branch} is back at $(_short "$tip")"
    return 1
  fi
  echo "ABORT FAILED ${branch}: run git merge --abort in ${wt}"
  return 2
}

# _merge_default <wt> <branch> <def> <tip> <gen> -- `git merge --no-ff --no-commit
# origin/<def>` in a checkout that started fully clean, so every change after the merge
# starts is the merge's or this helper's own: that is what makes the stage set and the
# restore set exact without a before/after record. Unmerged paths go to `_rb_resolve`; a
# refusal restores and returns 5 so the caller can word that case. The generator then runs
# once more, so even a conflict-free merge carries a fresh generated file. The stage set is
# explicit -- unmerged paths, worktree copies differing from the index, new untracked paths
# -- marker-scanned, staged by name, committed with a conventional subject, then the union
# row dedupe lands as its own commit. Every failure after the merge starts runs
# `_merge_restore`; the dedupe failure runs `_undo_local` after the staged paths are put
# back from HEAD. Success sets MERGED_OID.
_merge_default() {
  local wt="$1" branch="$2" def="$3" tip="$4" gen="$5"
  local p gd hits rrc rout log
  local -a unmerged=() set=() staged=()
  [ "$(git -C "$wt" rev-parse HEAD 2>/dev/null)" = "$tip" ] \
    || { echo "     ${branch} is not at $(_short "$tip"); nothing merged"; return 1; }
  [ -z "$(git -C "$wt" status --porcelain --untracked-files=all 2>/dev/null)" ] \
    || { echo "     ${wt} is dirty; nothing merged"; return 1; }
  gd="$(git -C "$wt" rev-parse --path-format=absolute --git-dir 2>/dev/null)"
  { [ -n "$gd" ] && [ ! -e "$gd/MERGE_HEAD" ] && [ ! -e "$gd/CHERRY_PICK_HEAD" ] \
    && ! _rb_rebasing "$wt"; } \
    || { echo "     a merge, rebase or cherry-pick is already in progress in ${wt}; nothing merged"; return 1; }
  _write_guard "$wt" || { echo "     index.lock held by another writer in ${wt}"; return 1; }
  ! git -C "$wt" merge-base --is-ancestor "origin/${def}" "$tip" 2>/dev/null \
    || { echo "     ${branch} already contains origin/${def}; nothing to merge"; return 1; }

  # Record what the PRE-merge ignore rules cover before the merge can rewrite .gitignore:
  # a file ignored today (an operator's .env) becomes "untracked" under origin's rules and
  # would otherwise be swept into the stage set, or deleted by the restore. --directory
  # keeps an ignored directory to one entry, matched as a prefix by _mvp_ignored.
  _MVP_IGNORED=()
  while IFS= read -r -d '' p; do _MVP_IGNORED+=("$p"); done \
    < <(git -C "$wt" ls-files -o -i --exclude-standard --directory -z 2>/dev/null)

  # ort merge ignores --no-overwrite-ignore (a known git gap: it still overwrites ignored
  # files), so the refusal the flag was meant to give runs here by hand: a path the merge
  # writes that the pre-merge rules ignored is an operator file, and overwriting it loses
  # data the merge has no right to touch. The flag stays passed for the paths that honor it.
  local -a clobber=()
  while IFS= read -r -d '' p; do
    _mvp_ignored "$p" && clobber+=("$p")
  done < <(git -C "$wt" diff --name-only -z "$tip" "origin/${def}" 2>/dev/null)
  # An interrupt that landed inside the preconditions must never start a merge the
  # caller will not see through: the flag wins over every judgment from here on.
  [ -n "$MVP_HIT" ] && return 130
  if [ "${#clobber[@]}" -gt 0 ]; then
    echo "REFUSED ${branch}: merge origin/${def} would overwrite the ignored ${clobber[*]}"
    return 1
  fi

  log="$(mktemp "${TMPDIR:-/tmp}/kit.XXXXXX")" || return 1
  [ -n "$MVP_HIT" ] && { rm -f "$log"; return 130; }
  _rb_git "$wt" merge --no-ff --no-commit --no-overwrite-ignore "origin/${def}" > "$log" 2>&1
  if [ -n "$MVP_HIT" ]; then
    rm -f "$log"
    # The trap restores on its own, but bash can only run it once the merge command
    # returns; a MERGE_HEAD still standing here means that restore never ran or could
    # not finish, and a failed retry is the cycle's 2, not a fresh failure's.
    if [ -e "$gd/MERGE_HEAD" ]; then
      _merge_restore "$wt" "$branch" "$tip"; [ "$?" -eq 2 ] && return 2
    fi
    return 130
  fi
  if [ ! -e "$gd/MERGE_HEAD" ]; then
    [ -n "$MVP_HIT" ] && { rm -f "$log"; return 130; }
    echo "FAILED ${branch}: merge origin/${def} did not start: $(grep -m1 -v '^$' "$log" 2>/dev/null)"
    rm -f "$log"
    _merge_restore "$wt" "$branch" "$tip"; return $?
  fi
  rm -f "$log"

  while IFS= read -r -d '' p; do unmerged+=("$p"); done \
    < <(git -C "$wt" diff --name-only --diff-filter=U -z 2>/dev/null)
  if [ "${#unmerged[@]}" -gt 0 ]; then
    rout="$(_rb_resolve "$wt" "$gen" "${unmerged[@]}")"; rrc=$?
    # The flag goes first: an interrupted resolver owes its return to the signal, and
    # the trap already ran the restore -- reporting it as GENERATOR FAILED would be a lie.
    [ -n "$MVP_HIT" ] && return 130
    if [ "$rrc" -eq 1 ]; then
      echo "REFUSED ${branch}: ${rout}"
      _merge_restore "$wt" "$branch" "$tip"; rrc=$?
      [ "$rrc" -eq 1 ] && return 5
      return "$rrc"
    fi
    if [ "$rrc" -ne 0 ]; then
      echo "GENERATOR FAILED ${branch}"
      _merge_restore "$wt" "$branch" "$tip"; return $?
    fi
  fi
  # A merge with no conflict still regenerates, so a listed file origin added reaches the
  # generated file through the same run as a resolved conflict.
  if [ -n "$gen" ] && ! ( cd "$wt" && bash "$gen" generate ) >/dev/null 2>&1; then
    [ -n "$MVP_HIT" ] && return 130
    echo "GENERATOR FAILED ${branch}"
    _merge_restore "$wt" "$branch" "$tip"; return $?
  fi
  [ -n "$MVP_HIT" ] && return 130
  set=(${unmerged[@]+"${unmerged[@]}"})
  while IFS= read -r -d '' p; do
    _rb_has "$p" ${set[@]+"${set[@]}"} || set+=("$p")
  done < <(_rb_changed "$wt")
  while IFS= read -r -d '' p; do
    _mvp_ignored "$p" && continue
    _rb_has "$p" ${set[@]+"${set[@]}"} || set+=("$p")
  done < <(git -C "$wt" ls-files -o --exclude-standard -z 2>/dev/null)
  if hits="$(_rb_markers "$wt" ${set[@]+"${set[@]}"})"; then
    echo "MARKERS ${branch}: $(printf '%s' "$hits" | paste -sd, - | sed 's/,/, /g')"
    _merge_restore "$wt" "$branch" "$tip"; return $?
  fi
  # An empty set means the merge auto-staged everything itself (a pure union or
  # conflict-free merge), so there is nothing left to name for git add.
  if [ "${#set[@]}" -gt 0 ] && ! git -C "$wt" add -- "${set[@]}" 2>/dev/null; then
    echo "FAILED ${branch}: git add of the resolved paths"
    _merge_restore "$wt" "$branch" "$tip"; return $?
  fi
  [ -n "$MVP_HIT" ] && return 130
  # A conventional subject so a consumer's commit-msg hook accepts the merge commit the
  # same way it accepts the fixups a rebase stop records.
  if ! git -C "$wt" commit -q -m "chore(merge): merge origin/${def}"; then
    echo "FAILED ${branch}: the merge commit was refused"
    _merge_restore "$wt" "$branch" "$tip"; return $?
  fi
  _union_dedupe_rows "$wt" "$tip"; rrc=$?
  [ -n "$MVP_HIT" ] && return 130
  if [ "$rrc" -ne 0 ]; then
    while IFS= read -r -d '' p; do staged+=("$p"); done \
      < <(git -C "$wt" diff --cached --name-only -z 2>/dev/null)
    [ "${#staged[@]}" -gt 0 ] \
      && git -C "$wt" restore -q --staged --worktree --source=HEAD -- "${staged[@]}" 2>/dev/null
    _undo_local "$wt" "$branch" "$tip"; return $?
  fi
  MERGED_OID="$(git -C "$wt" rev-parse HEAD 2>/dev/null)"
  echo "     merged origin/${def} into ${branch}: ${#unmerged[@]} conflict(s) resolved, head $(_short "$MERGED_OID") (was $(_short "$tip"))"
  return 0
}

# _undo_local <wt> <branch> <tip> -- drop the commits this run made that origin does not
# hold. `reset --keep` keeps a change the verify command made to a file the merge did not
# touch, and any untracked file it left, which is exactly why the post-reset status is the
# check: leftovers mean a human owns them. 1 on a clean undo, 2 naming the leftovers or the
# command a human runs when the reset itself refuses.
_undo_local() {
  local wt="$1" branch="$2" tip="$3" left
  if ! git -C "$wt" reset -q --keep "$tip" 2>/dev/null; then
    echo "     the local merge commit $(_short "$(git -C "$wt" rev-parse HEAD 2>/dev/null)") stays on ${branch}, not pushed; run git reset --keep ${tip} in ${wt}"
    return 2
  fi
  left="$(git -C "$wt" status --porcelain --untracked-files=all 2>/dev/null)"
  if [ -z "$left" ]; then
    echo "     ${branch} is back at $(_short "$tip"); nothing was pushed"
    return 1
  fi
  left="$(printf '%s\n' "$left" | sed 's/^...//; s/.* -> //' | paste -sd, - | sed 's/,/, /g')"
  echo "     ${branch} is back at $(_short "$tip"), nothing was pushed, but ${wt} holds changes this run did not make: ${left}"
  return 2
}

# _verify_or_undo <wt> <branch> <tip> <cmd> -- the caller's `--verify`, run as typed through
# `bash -c` with <wt> as cwd and its output on the terminal. Green is exit 0 with HEAD still
# MERGED_OID and no tracked file touched: a verify that commits moves HEAD, and pushing then
# would land a tree nobody verified. Red undoes the merge commit before any push. The
# command is trusted operator input -- it only ever arrives through the `--verify` flag --
# so it is echoed as typed, and a secret belongs in the environment, not in the flag.
_verify_or_undo() {
  local wt="$1" branch="$2" tip="$3" cmd="$4" rc def
  def="$(_default_branch "$wt" 2>/dev/null)"
  ( cd "$wt" && exec bash -c "$cmd" ); rc=$?
  [ -n "$MVP_HIT" ] && return 130
  if [ "$rc" -ne 0 ]; then
    echo "     VERIFY FAILED ${branch}: ${cmd} exited ${rc} in ${wt} after merging origin/${def}"
    _undo_local "$wt" "$branch" "$tip"; return $?
  fi
  if [ "$(git -C "$wt" rev-parse HEAD 2>/dev/null)" != "$MERGED_OID" ]; then
    echo "     VERIFY FAILED ${branch}: ${cmd} moved HEAD in ${wt} after merging origin/${def}"
    _undo_local "$wt" "$branch" "$tip"; return $?
  fi
  if [ -n "$(git -C "$wt" status --porcelain --untracked-files=no 2>/dev/null)" ]; then
    echo "     VERIFY FAILED ${branch}: ${cmd} changed tracked files in ${wt} after merging origin/${def}"
    _undo_local "$wt" "$branch" "$tip"; return $?
  fi
  echo "     verified in ${wt}: ${cmd}"
  return 0
}

# _push_ff <wt> <branch> <tip> -- the one push of the cycle, HEAD:refs/heads/<branch> with
# no force and no `+`: the merge commit descends from <tip>, so origin takes it only as a
# fast-forward. A non-zero push is judged by what `git ls-remote` answers, never by the
# exit code alone: a dropped connection can land the update anyway (success), a still-at-tip
# origin is the plain refusal (undo like a verify failure), a moved one is another writer
# (undo the same), and an unreadable remote resets nothing, since the commit may be there.
_push_ff() {
  local wt="$1" branch="$2" tip="$3" rc remote rrc
  # The merge commit is the head being shipped: the ship-gate reads it before the push, and a
  # refusal undoes it like a failed verify. _MVP_PUSH stays unset, so a signal here undoes too.
  if ! _ship_gate_check "$wt" "$branch" "PUSH REFUSED"; then
    [ -n "$MVP_HIT" ] && return 130
    _undo_local "$wt" "$branch" "$tip"; return $?
  fi
  [ -n "$MVP_HIT" ] && return 130
  _MVP_PUSH=1
  git -C "$wt" push origin "HEAD:refs/heads/${branch}"; rc=$?
  [ -n "$MVP_HIT" ] && return 130
  [ "$rc" -eq 0 ] && return 0
  remote="$(git -C "$wt" ls-remote origin "refs/heads/${branch}" 2>/dev/null)"; rrc=$?
  remote="${remote%%[!0-9a-f]*}"
  if [ "$rrc" -ne 0 ] || [ -z "$remote" ]; then
    echo "     PUSH FAILED: git push exited ${rc} and origin could not be read; the merge commit $(_short "$MERGED_OID") may be on origin, check before re-running"
    return 2
  fi
  case "$remote" in
    "$MERGED_OID") return 0 ;;
    "$tip") echo "     PUSH REFUSED: git push exited ${rc}; origin still holds $(_short "$tip")" ;;
    *)
      # A push can land and the answer still come back failed (dropped connection,
      # gateway timeout). A remote head that descends from our merge commit is that
      # case: the merge is on origin under a later foreign commit. Fetched by sha,
      # not by ref: ls-remote's answer is the proof, and a named ref could move
      # again between the two reads.
      if git -C "$wt" fetch -q origin "$remote" 2>/dev/null \
         && git -C "$wt" merge-base --is-ancestor "$MERGED_OID" "$remote" 2>/dev/null; then
        return 0
      fi
      echo "     PUSH REFUSED: ${branch} on origin moved to $(_short "$remote")" ;;
  esac
  _undo_local "$wt" "$branch" "$tip"
}

# _mvp_trap -- INT/TERM/HUP inside a merge cycle. The first line ignores all three signals,
# so a second Ctrl-C cannot re-enter. Then it cleans up by state, never with a network call
# before the push started: mid-merge is `_merge_restore`; staged dedupe rows go back from
# HEAD or the reset would refuse; a merge commit whose push never started is `_undo_local`;
# once the push started, one `ls-remote` answers which way it went, judged by `_push_ff`'s
# rules. The flag is how the sequence learns it was interrupted: it returns 130, or 2 when
# this cleanup could not finish. Never `exit` -- the caller removes what it owns first.
_mvp_trap() {
  trap '' INT TERM HUP
  MVP_HIT=1; MVP_RC=0
  local gd remote rrc p
  local -a staged=()
  gd="$(git -C "$_MVP_WT" rev-parse --path-format=absolute --git-dir 2>/dev/null)"
  if [ -n "$gd" ] && [ -e "$gd/MERGE_HEAD" ]; then
    _merge_restore "$_MVP_WT" "$_MVP_BRANCH" "$_MVP_TIP"; MVP_RC=$?
    return
  fi
  while IFS= read -r -d '' p; do staged+=("$p"); done \
    < <(git -C "$_MVP_WT" diff --cached --name-only -z 2>/dev/null)
  [ "${#staged[@]}" -gt 0 ] \
    && git -C "$_MVP_WT" restore -q --staged --worktree --source=HEAD -- "${staged[@]}" 2>/dev/null
  if [ "$_MVP_PUSH" != 1 ]; then
    if [ "$(git -C "$_MVP_WT" rev-parse HEAD 2>/dev/null)" != "$_MVP_TIP" ]; then
      _undo_local "$_MVP_WT" "$_MVP_BRANCH" "$_MVP_TIP"; MVP_RC=$?
    fi
    return
  fi
  remote="$(git -C "$_MVP_WT" ls-remote origin "refs/heads/${_MVP_BRANCH}" 2>/dev/null)"; rrc=$?
  remote="${remote%%[!0-9a-f]*}"
  if [ "$rrc" -ne 0 ] || [ -z "$remote" ]; then
    echo "     PUSH FAILED: the push was interrupted and origin could not be read; the merge commit $(_short "$MERGED_OID") may be on origin, check before re-running"
    MVP_RC=2
  elif [ "$remote" = "$_MVP_TIP" ]; then
    echo "     PUSH REFUSED: the push was interrupted; origin still holds $(_short "$_MVP_TIP")"
    _undo_local "$_MVP_WT" "$_MVP_BRANCH" "$_MVP_TIP"; MVP_RC=$?
  elif [ "$remote" != "$MERGED_OID" ]; then
    echo "     PUSH REFUSED: ${_MVP_BRANCH} on origin moved to $(_short "$remote")"
    _undo_local "$_MVP_WT" "$_MVP_BRANCH" "$_MVP_TIP"; MVP_RC=$?
  fi
}

# _merge_verify_push <wt> <branch> <def> <tip> <gen> [<cmd>] -- the one merge cycle both
# callers run: fetch, the already-contains route-out (4), then merge, the caller's --verify
# when given, and push, the first non-zero return ending it. The signal handler covers the
# merge/verify/push half and the caller's own handlers go back on the way out. One call is
# at most one cycle: 4 when <tip> already holds origin/<def>, 130 when interrupted, 2 when
# the cleanup could not restore the pre-cycle state, else the first helper's return.
_merge_verify_push() {
  local wt="$1" branch="$2" def="$3" tip="$4" gen="$5" cmd="${6:-}"
  local rrc ti tt th
  git -C "$wt" fetch -q origin "$def" 2>/dev/null \
    || { echo "     fetch origin ${def} failed; nothing merged"; return 1; }
  git -C "$wt" merge-base --is-ancestor "origin/${def}" "$tip" 2>/dev/null && return 4

  MERGED_OID=""; MVP_HIT=""; MVP_RC=0; _MVP_PUSH=""; _MVP_IGNORED=()
  _MVP_WT="$wt"; _MVP_BRANCH="$branch"; _MVP_TIP="$tip"
  ti="$(trap -p INT)"; tt="$(trap -p TERM)"; th="$(trap -p HUP)"
  trap '_mvp_trap' INT TERM HUP

  _merge_default "$wt" "$branch" "$def" "$tip" "$gen"; rrc=$?
  if [ -z "$MVP_HIT" ] && [ "$rrc" -eq 0 ] && [ -n "$cmd" ]; then
    _verify_or_undo "$wt" "$branch" "$tip" "$cmd"; rrc=$?
  fi
  if [ -z "$MVP_HIT" ] && [ "$rrc" -eq 0 ]; then
    _push_ff "$wt" "$branch" "$tip"; rrc=$?
  fi

  # The caller's handlers go back whatever happened above: a bare `trap -` for a signal it
  # never trapped, the eval'd `trap -p` text for one it did.
  if [ -n "$ti" ]; then eval "$ti"; else trap - INT; fi
  if [ -n "$tt" ]; then eval "$tt"; else trap - TERM; fi
  if [ -n "$th" ]; then eval "$th"; else trap - HUP; fi

  if [ -n "$MVP_HIT" ]; then
    [ "$MVP_RC" -eq 2 ] && return 2
    return 130
  fi
  return "$rrc"
}

# --------------------------------------------------------------------------- repo lock

# The per-repo wrap lock: ${XDG_STATE_HOME:-~/.local/state}/wrap/locks/<sha1 of the canonical
# main-checkout path> is a mkdir lock dir, and <dir>.gate a kernel flock(2) file serializing
# acquire, stale reclaim and release (helpers live in wrap-sweep.sh). `sweep` takes it once
# per repo; the mutating verbs (apply, land, merge, start, and ship through them) wait on it
# so two wrap processes never interleave a worktree add/remove or a branch delete on the
# same repo. One process nests freely (land -> _post_merge_sweep -> sweep): _WRAP_HELD_LOCKS
# records the keys this process owns and a nested acquire returns at once without touching
# the dir, so the nested release has nothing to remove.
_WRAP_HELD_LOCKS=""
_WRAP_LOCK_DIR=""
_WRAP_LOCK_GATE=""
_WRAP_LOCK_TOKEN=""
_WRAP_LOCK_KEY=""
_WRAP_LOCK_NESTED=0
_WRAP_LOCK_PID=""

# _wrap_path_sha1 <path> -- the sha1 the lock dir and writer-mark names key on, so two
# different paths never collide the way a / -> - rewrite does.
_wrap_path_sha1() {
  if command -v shasum >/dev/null 2>&1; then
    printf '%s' "$1" | shasum -a 1 | awk '{print $1}'
  else
    printf '%s' "$1" | sha1sum | awk '{print $1}'
  fi
}

# _wrap_repo_lock_key <repo> -- sha1 of the main checkout's canonical path: a worktree path
# and the main checkout name the same lock, matching sweep's canonicalized discovered repos.
_wrap_repo_lock_key() {
  local canon
  canon="$(git -C "$1" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"
  canon="${canon%/.git}"; canon="${canon%/}"
  canon="$(cd "$canon" 2>/dev/null && pwd -P)"
  [ -n "$canon" ] || canon="$(cd "$1" 2>/dev/null && pwd -P)"
  _wrap_path_sha1 "$canon"
}

_wrap_repo_lock_held() {
  case $'\n'"${_WRAP_HELD_LOCKS}"$'\n' in *$'\n'"$1"$'\n'*) return 0 ;; esac
  return 1
}

# _wrap_repo_lock_acquire_once <key> <mypid> -- one acquire attempt: mkdir under the gate,
# else a stale reclaim (dead or recycled pid, or no live pid past WRAP_SWEEP_LOCK_MAX_AGE).
# Sets $_WRAP_LOCK_STALE to the reclaim reason on a successful reclaim (it must NOT run
# inside $(), whose subshell would drop the $_WRAP_LOCK_DIR write along with it). Reads
# $_WRAP_LOCK_GATE, writes $_WRAP_LOCK_DIR and $_WRAP_LOCK_TOKEN.
_wrap_repo_lock_acquire_once() {
  local key="$1" mypid="$2" lock_dir stale_reason=""
  _WRAP_LOCK_STALE=""
  lock_dir="${XDG_STATE_HOME:-$HOME/.local/state}/wrap/locks/${key}"
  _sweep_lock_gate_enter "$_WRAP_LOCK_GATE" 10 || return 1
  if atomic_mkdir "$lock_dir" 2>/dev/null; then
    _WRAP_LOCK_DIR="$lock_dir"
    _sweep_lock_write_meta "$lock_dir" "$mypid" "$_WRAP_LOCK_TOKEN"
    _sweep_lock_gate_leave
    return 0
  fi
  local holder_pid="" lock_mtime="" age="" max_age="${WRAP_SWEEP_LOCK_MAX_AGE:-1800}"
  case "$max_age" in ''|*[!0-9]*|0) max_age=1800 ;; esac
  holder_pid="$(tr -dc '0-9' 2>/dev/null < "$lock_dir/pid" || true)"
  if [ -n "$holder_pid" ]; then
    if ! _sweep_lock_alive "$holder_pid"; then
      stale_reason="reclaimed stale lock (dead pid ${holder_pid})"
    elif _sweep_lock_pid_recycled "$holder_pid" "$lock_dir"; then
      stale_reason="reclaimed stale lock (recycled pid ${holder_pid})"
    elif ! _sweep_lock_alive "$holder_pid"; then
      stale_reason="reclaimed stale lock (dead pid ${holder_pid})"
    fi
  else
    lock_mtime="$(_sweep_lock_mtime "$lock_dir")"
    if [ -n "$lock_mtime" ]; then
      age=$(( $(date +%s) - lock_mtime ))
      [ "$age" -ge "$max_age" ] && stale_reason="reclaimed stale lock (no live pid, age ${age}s)"
    fi
  fi
  if [ -n "$stale_reason" ]; then
    local stale_tmp="${lock_dir}.stale.${mypid}.${RANDOM}"
    if mv "$lock_dir" "$stale_tmp" 2>/dev/null; then
      rm -rf "$stale_tmp" 2>/dev/null || true
      if atomic_mkdir "$lock_dir" 2>/dev/null; then
        _WRAP_LOCK_DIR="$lock_dir"
        _sweep_lock_write_meta "$lock_dir" "$mypid" "$_WRAP_LOCK_TOKEN"
        _WRAP_LOCK_STALE="$stale_reason"
        _sweep_lock_gate_leave
        return 0
      fi
    fi
  fi
  _sweep_lock_gate_leave
  return 1
}

# _wrap_repo_lock_acquire <repo> [wait_secs] -- take the per-repo lock, waiting up to
# <wait_secs> (default WRAP_LOCK_WAIT_SECS, else 120s) for a live holder to finish. Exit 0
# when acquired or already held by this process (the nested caller marks no dir and its
# release is a no-op), 1 on timeout or an unusable path.
_wrap_repo_lock_acquire() {
  local repo="$1" wait="${2:-${WRAP_LOCK_WAIT_SECS:-120}}" key mypid elapsed=0
  case "$wait" in ''|*[!0-9]*) wait=120 ;; esac
  key="$(_wrap_repo_lock_key "$repo")"
  [ -n "$key" ] || return 1
  if _wrap_repo_lock_held "$key"; then
    # Re-entrant acquire under a lock this process already holds (land -> rebase,
    # land -> _post_merge_sweep -> sweep): mark the call nested and leave the outer
    # lock's dir, token and held list untouched so the nested release is a no-op.
    _WRAP_LOCK_NESTED=1
    return 0
  fi
  _WRAP_LOCK_NESTED=0
  _WRAP_LOCK_DIR=""; _WRAP_LOCK_KEY=""; _WRAP_LOCK_PID=""
  _WRAP_LOCK_GATE="${XDG_STATE_HOME:-$HOME/.local/state}/wrap/locks/${key}.gate"
  mkdir -p "${XDG_STATE_HOME:-$HOME/.local/state}/wrap/locks" 2>/dev/null || true
  mypid="${BASHPID:-}"
  [ -n "$mypid" ] || mypid="$(exec sh -c 'echo $PPID' 2>/dev/null)"
  _WRAP_LOCK_TOKEN="${mypid}.${RANDOM}.$$"
  # Between the mkdir and the return of one attempt the dir exists but $_WRAP_LOCK_DIR may not
  # name it yet, so a signal there would leak the lock. The traps are armed before each attempt
  # and a signal inside it is only noted (_WRAP_LOCK_HANDSHAKE); it is replayed once the attempt
  # is over. The wait between attempts stays interruptible.
  _wrap_lock_traps_arm
  while :; do
    _WRAP_LOCK_HANDSHAKE=1; _WRAP_LOCK_SIGNAL=""
    if _wrap_repo_lock_acquire_once "$key" "$mypid"; then
      _WRAP_LOCK_HANDSHAKE=0
      _WRAP_LOCK_KEY="$key"
      _WRAP_LOCK_REPO="$repo"
      _WRAP_LOCK_PID="$mypid"
      _WRAP_HELD_LOCKS="${_WRAP_HELD_LOCKS}${key}"$'\n'
      [ -z "$_WRAP_LOCK_SIGNAL" ] || _wrap_lock_signal "$_WRAP_LOCK_SIGNAL"
      # stderr: `wrap start` contracts to emit only the worktree path on stdout,
      # and ship/adopt read it through `wt="$(cmd_start ...)"`.
      [ -z "$_WRAP_LOCK_STALE" ] || echo "     note: ${_WRAP_LOCK_STALE}" >&2
      return 0
    fi
    _WRAP_LOCK_HANDSHAKE=0
    [ -z "$_WRAP_LOCK_SIGNAL" ] || _wrap_lock_signal "$_WRAP_LOCK_SIGNAL"
    if [ "$elapsed" -ge "$wait" ]; then _wrap_lock_traps_disarm; return 1; fi
    sleep 1; elapsed=$(( elapsed + 1 ))
  done
}

# _wrap_repo_lock_release -- drop the dir only while this process holds the gate AND the
# token inside is the one it wrote: a timed-out gate enter means a live holder may own the
# dir, and a missing or foreign token means the handshake never finished or the dir belongs
# to someone else. Both leave the dir alone.
_wrap_repo_lock_release() {
  local cur_tok="" took_gate=0
  if [ "${_WRAP_LOCK_NESTED:-0}" = 1 ]; then
    _WRAP_LOCK_NESTED=0
    return 0
  fi
  if [ -z "${_WRAP_LOCK_DIR:-}" ]; then
    _WRAP_LOCK_KEY=""
    _wrap_lock_traps_disarm
    return 0
  fi
  if [ "${_SWEEP_IN_GATE:-0}" != 1 ] && [ -n "${_WRAP_LOCK_GATE:-}" ]; then
    _sweep_lock_gate_enter "$_WRAP_LOCK_GATE" 2 && took_gate=1
  fi
  if { [ "${_SWEEP_IN_GATE:-0}" = 1 ] || [ "$took_gate" = 1 ]; } \
     && [ -n "${_WRAP_LOCK_TOKEN:-}" ] && [ -r "${_WRAP_LOCK_DIR}/token" ]; then
    cur_tok="$(cat "${_WRAP_LOCK_DIR}/token" 2>/dev/null || true)"
    [ "$cur_tok" = "$_WRAP_LOCK_TOKEN" ] && rm -rf "$_WRAP_LOCK_DIR" 2>/dev/null || true
  fi
  _WRAP_HELD_LOCKS="$(printf '%s\n' "${_WRAP_HELD_LOCKS}" | awk -v k="${_WRAP_LOCK_KEY}" 'NF && $0 != k')"
  _WRAP_LOCK_DIR=""; _WRAP_LOCK_TOKEN=""; _WRAP_LOCK_GATE=""; _WRAP_LOCK_KEY=""; _WRAP_LOCK_PID=""
  _wrap_lock_traps_disarm
  [ "$took_gate" = 1 ] && _sweep_lock_gate_leave
  return 0
}

# _wrap_lock_signal [SIG] -- armed while a repo lock is held: drop the dir (the release
# still enforces the gate and token handshake) then exit with the signal's conventional
# code. The nested marker is forced off first so a signal inside a nested acquire drops
# the real dir rather than just clearing the flag. Inside an acquire attempt
# (_WRAP_LOCK_HANDSHAKE=1) a signal is only noted; the acquire replays it.
_WRAP_LOCK_HANDSHAKE=0
_WRAP_LOCK_SIGNAL=""
_wrap_lock_signal() {
  if [ "${_WRAP_LOCK_HANDSHAKE:-0}" = 1 ] && [ -n "${1:-}" ]; then _WRAP_LOCK_SIGNAL="$1"; return 0; fi
  _WRAP_LOCK_NESTED=0
  _wrap_repo_lock_release
  case "${1:-}" in INT) exit 130 ;; TERM|HUP) exit 143 ;; esac
}

# _wrap_lock_traps_arm / _wrap_lock_traps_disarm -- install and unwind the signal cleanup
# around a held repo lock. Arm saves the caller's INT/TERM/HUP/EXIT handlers and disarm
# puts them back, so a verb's own trap save/restore regions keep working around it.
_WRAP_LOCK_ARMED=0
_wrap_lock_traps_arm() {
  local mypid="${BASHPID:-}"
  # `trap -p` reports a parent's traps inside a subshell as if they were armed,
  # but they only fire when a `trap` command arms them: saving the report here
  # and eval-ing it back on disarm would run the caller's handlers in a shell
  # that never owned them (e.g. a `wt="$(cmd_start ...)"` capture firing the
  # parent's EXIT cleanup on its own exit). Only the owning process saves.
  _WRAP_LOCK_TRAP_E=""; _WRAP_LOCK_TRAP_I=""
  _WRAP_LOCK_TRAP_T=""; _WRAP_LOCK_TRAP_H=""
  [ -n "$mypid" ] || mypid="$(exec sh -c 'echo $PPID' 2>/dev/null)"
  if [ "$mypid" = "$$" ]; then
    _WRAP_LOCK_TRAP_E="$(trap -p EXIT)"; _WRAP_LOCK_TRAP_I="$(trap -p INT)"
    _WRAP_LOCK_TRAP_T="$(trap -p TERM)"; _WRAP_LOCK_TRAP_H="$(trap -p HUP)"
  fi
  _WRAP_LOCK_ARMED=1
  trap '_wrap_lock_signal' EXIT
  trap '_wrap_lock_signal INT' INT
  trap '_wrap_lock_signal TERM' TERM
  trap '_wrap_lock_signal HUP' HUP
}
_wrap_lock_traps_disarm() {
  [ "${_WRAP_LOCK_ARMED:-0}" = 1 ] || return 0
  _WRAP_LOCK_ARMED=0
  if [ -n "${_WRAP_LOCK_TRAP_E:-}" ]; then eval "$_WRAP_LOCK_TRAP_E"; else trap - EXIT; fi
  if [ -n "${_WRAP_LOCK_TRAP_I:-}" ]; then eval "$_WRAP_LOCK_TRAP_I"; else trap - INT; fi
  if [ -n "${_WRAP_LOCK_TRAP_T:-}" ]; then eval "$_WRAP_LOCK_TRAP_T"; else trap - TERM; fi
  if [ -n "${_WRAP_LOCK_TRAP_H:-}" ]; then eval "$_WRAP_LOCK_TRAP_H"; else trap - HUP; fi
}

# _wrap_lock_pause / _wrap_lock_resume -- drop the held repo lock across a long remote
# wait (the bounded CI checks polls, not local writes), then take it back before the
# caller's post-merge tidy mutates refs or worktrees. Pausing is a real release; resume
# re-acquires (waiting the usual bound when another worker took it mid-wait) and puts
# back the nested marker the paused frame carried so an outer land -> merge hand keeps
# its no-op release. Resume exits 1 when the re-acquire times out: a caller whose next
# step mutates pre-merge refuses on that (the interleave a re-acquired lock exists to
# prevent), while a post-merge tidy stays best-effort on the printed note alone.
_WRAP_LOCK_PAUSED=0
_wrap_lock_pause() {
  [ -n "${_WRAP_LOCK_DIR:-}" ] || return 0
  local mypid="${BASHPID:-}"
  [ -n "$mypid" ] || mypid="$(exec sh -c 'echo $PPID' 2>/dev/null)"
  # Only the acquiring process may drop the dir: a subshell inherits the held-lock
  # variables but owns nothing, so a `( cmd_merge ... )` capture never parks the
  # parent's lock out from under it.
  [ "$mypid" = "${_WRAP_LOCK_PID:-}" ] || return 0
  _WRAP_LOCK_PAUSED=1
  _WRAP_LOCK_PAUSE_NESTED="${_WRAP_LOCK_NESTED:-0}"
  _WRAP_LOCK_NESTED=0
  _wrap_repo_lock_release
}
_wrap_lock_resume() {
  [ "${_WRAP_LOCK_PAUSED:-0}" = 1 ] || return 0
  _WRAP_LOCK_PAUSED=0
  local lrc=0
  _wrap_repo_lock_acquire "${_WRAP_LOCK_REPO:-}" || lrc=1
  _WRAP_LOCK_NESTED="${_WRAP_LOCK_PAUSE_NESTED:-0}"
  [ "$lrc" -eq 0 ] || echo "     note: repo lock was taken during the wait; the tail runs unguarded" >&2
  return "$lrc"
}
