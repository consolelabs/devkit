#!/usr/bin/env bash
# pr-merge.sh - the merge guard (MRG-03, MRG-04, MRG-06). Squash-merge a PR only when it is safe.
#
#   bash scripts/pr-merge.sh <number>            check, then merge and delete the branch
#   bash scripts/pr-merge.sh --wait <number>     wait for pending checks, then check and merge
#   bash scripts/pr-merge.sh --dry-run <number>  print the verdict, merge nothing
#   bash scripts/pr-merge.sh --allow-harness-change=<head sha> <number>
#   bash scripts/pr-merge.sh --help
#
# Refuses a draft, zero registered checks, a failing or pending check, and a merge
# conflict. --wait polls the PR's check rollup until a check has registered, none is
# pending and GitHub has computed mergeability, then judges as usual; --timeout <seconds>
# (default 900) bounds the wait: on a timeout it exits 1 and names the checks still
# pending. PR_MERGE_POLL_SECS sets the poll interval (default 15).
# It also refuses (MRG-06) a PR that changes scripts/, .github/, .githooks/,
# .claude/, .repokit/, kit.toml, defaults/kit.toml, repokit.toml, _meta/next-id or .gitattributes
# unless another maintainer (not the PR author) has submitted a latest APPROVED
# review on the exact PR head commit. --allow-harness-change=<head sha> names the
# commit you read: any other head refuses. It only adds a check; it never stands in
# for the recorded yes, because an agent could pass it too.
# And it refuses (MRG-04) a PR that changes a path in door_paths of kit.toml [repo]
# (read from the PR's base branch, so the PR cannot edit its own door) unless
# the body has a line `One-way door: <door>. Second yes: #<login>` and <login>,
# who is not the author, approved the exact PR head commit (latest review). With no
# kit.toml, or a kit.toml with no [repo] table, the settings are the top-level keys
# of repokit.toml. A settings file this script cannot read with certainty is a
# refusal, and so is a kit.toml with no [repo] and no repokit.toml beside it.
#
# Two optional keys in that same settings file change who can say yes:
#   maintainers = ["<login>", ...]   only these logins' approvals count. With
#       exactly one, a door PR that login wrote needs no second yes (MRG-04).
#   agent_author = "<login>"         the account the agents open PRs from.
# An owner comment is a PR comment with the line `Second yes: <full head sha>`
# from a login in maintainers. On a PR by the sole maintainer or by agent_author
# it stands in for the approving review, for MRG-06 and MRG-04. With two or more
# maintainers the PR author's own comment never counts, and an edited comment
# never counts. The comment records who
# read which commit; it cannot tell a person from an agent on the same account.
# The merge is pinned to the head that was judged, so a push after the check
# makes GitHub refuse it.
# Needs gh and jq. Exit 0 merged (or dry run clean), 1 refused, 2 bad usage.

# Dual mode: a trusted repokit binary does this job in Go, but only when
# DEVKIT_PR_MERGE_GO=1: devkit runs this Bash body by default so its stricter
# MRG-06 review requirement (including defaults/kit.toml and owner-comment
# checks) and gh stderr separation stay in force. REPOKIT_FORCE_BASH=1 forces
# the Bash body.
if [ "${REPOKIT_FORCE_BASH:-0}" != "1" ] && [ "${DEVKIT_PR_MERGE_GO:-0}" = "1" ] && rk="$(command -v repokit 2>/dev/null)" &&
    case "$rk" in /*) true ;; *) false ;; esac &&
    rk_dir="$(cd "$(dirname "$rk")" 2>/dev/null && pwd -P)" &&
    top="$(cd "$(git rev-parse --show-toplevel 2>/dev/null || pwd)" 2>/dev/null && pwd -P)" &&
    case "$rk_dir/" in "$top"/*) false ;; *) true ;; esac &&
    "$rk" pr-merge --help </dev/null 2>/dev/null | grep -qx 'pr-merge contract: 6'; then # pipefail-ok: pipefail is set after this probe; --help output is one short block
    exec "$rk" pr-merge "$@"
fi

set -euo pipefail

dry=0
wait=0
allow=""
allow_set=0
timeout=900
timeout_set=0
number=""
while [ $# -gt 0 ]; do
    arg="$1"
    shift
    case "$arg" in
    -h | --help)
        sed -n '2,41p' "$0" | sed 's/^# \{0,1\}//'
        exit 0
        ;;
    --dry-run) dry=1 ;;
    --wait) wait=1 ;;
    --allow-harness-change=*)
        allow="${arg#--allow-harness-change=}"
        allow_set=1
        ;;
    --timeout | --timeout=*)
        if [ "$arg" = "--timeout" ]; then
            [ $# -gt 0 ] || {
                echo "pr-merge: --timeout needs a number of seconds" >&2
                exit 2
            }
            val="$1"
            shift
        else
            val="${arg#--timeout=}"
        fi
        case "$val" in
        '' | *[!0-9]*)
            echo "pr-merge: --timeout needs a whole number of seconds, got \"$val\"" >&2
            exit 2
            ;;
        esac
        timeout="$val"
        timeout_set=1
        ;;
    -*)
        echo "pr-merge: unknown option $arg" >&2
        exit 2
        ;;
    *) number="$arg" ;;
    esac
done
case "$number" in
'' | *[!0-9]*)
    echo "pr-merge: give a PR number: bash scripts/pr-merge.sh <number>" >&2
    exit 2
    ;;
esac
if [ "$timeout_set" -eq 1 ] && [ "$wait" -eq 0 ]; then
    echo "pr-merge: --timeout needs --wait" >&2
    exit 2
fi

_errf="$(mktemp "${TMPDIR:-/tmp}/pr-merge-err.XXXXXX")"
trap 'rm -f "$_errf"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

view() { gh pr view "$number" --json "$1" --jq "$2"; }

# read_settings <home>: a settings file on stdin -> one "<key><TAB><value>" line per
# string of door_paths, maintainers and agent_author. <home> is the table that holds
# them: "repo" for kit.toml, "" (the top level) for repokit.toml. Exit 1, print
# nothing, when the file holds anything it cannot read with certainty: a dotted or
# quoted key, an inline table, a multi-line string, a repeated key or [repo], an
# escape or an empty string in one of the three, or one of the three outside <home>
# (in kit.toml a table other than [repo] belongs to another tool and may use the
# names). Exit 3 when kit.toml reads clean and has no [repo] table. A door list that
# reads as empty by mistake would open the door, so doubt is a refusal.
read_settings() {
    env LC_ALL=C awk -v q="'" -v home="$1" '
    function bad() { failed = 1; exit 1 }
    function blank() { sub(/^[ \t]+/, "", l) }
    function done_line() { blank(); if (l != "" && l !~ /^#/) bad() }
    # take one quoted string off the front of l into str
    function string(   c, i) {
        c = substr(l, 1, 1)
        if (substr(l, 1, 3) == c c c) bad()
        for (i = 2; i <= length(l); i++) {
            if (c == "\"" && substr(l, i, 1) == "\\") { if (want) bad(); i++; continue }
            if (substr(l, i, 1) == c) break
        }
        if (i > length(l)) bad()
        str = substr(l, 2, i - 2); l = substr(l, i + 1)
        if (want) { if (str == "" || str ~ /[\t]/) bad(); out = out key "\t" str "\n" }
    }
    # read array elements until the closing bracket or the end of the line
    function array() {
        while (1) {
            blank()
            if (l == "" || l ~ /^#/) return
            if (l ~ /^\]/) { l = substr(l, 2); open = 0; done_line(); return }
            if (l ~ /^,/) { if (!comma) bad(); comma = 0; l = substr(l, 2); continue }
            if (comma || (substr(l, 1, 1) != "\"" && substr(l, 1, 1) != q)) bad()
            string(); comma = 1
        }
    }
    { l = $0; sub(/\r$/, "", l) }
    open { array(); next }
    {
        blank()
        if (l == "" || l ~ /^#/) next
        if (l ~ /^\[/) {
            if (l !~ /^(\[[A-Za-z0-9_.-]+\]|\[\[[A-Za-z0-9_.-]+\]\])[ \t]*(#.*)?$/) bad()
            if (l ~ /^\[+(repo\.)?(protected_paths|door_paths|maintainers|agent_author)[].]/) bad()
            name = l; gsub(/^\[+|\].*$/, "", name)
            if (name == "repo" && (l ~ /^\[\[/ || repo++)) bad()
            table++; next
        }
        if (!match(l, /^[A-Za-z0-9_-]+[ \t]*=/)) bad()
        key = substr(l, 1, RLENGTH - 1); sub(/[ \t]+$/, "", key); l = substr(l, RLENGTH + 1)
        want = (key == "protected_paths" || key == "door_paths" || key == "maintainers" || key == "agent_author")
        if (key == "protected_paths") key = "door_paths"
        if (want && name != home) { if (home == "" || name == "") bad(); want = 0 }
        if ((table, key) in seen) bad()
        seen[table, key] = 1
        blank()
        if (l ~ /^\[/) {
            if (key == "agent_author") bad()
            l = substr(l, 2); open = 1; comma = 0; array(); next
        }
        if (want && key != "agent_author") bad()
        if (substr(l, 1, 1) == "\"" || substr(l, 1, 1) == q) { string(); done_line(); next }
        if (want || l !~ /^[A-Za-z0-9+:._-]+[ \t]*(#.*)?$/) bad()
    }
    END { if (failed || open) exit 1; if (home != "" && !repo) exit 3; printf "%s", out }'
}
setting() { printf '%s\n' "$settings" | sed -n "s/^$1$(printf '\t')//p"; }
lower() { printf '%s' "$1" | tr 'A-Z' 'a-z'; }

# A rerun or a body edit leaves older runs of the same check in the rollup (a
# cancelled pr-shape beside the newer one that passed). Only the latest run of each
# check is judged. A CheckRun and a StatusContext of one name stay separate groups.
# The latest run is the one that started last (a cancelled older run can complete
# after the rerun started, so completion time never orders). A zero or missing time
# is no time. The sort key is an array, never a joined string. A check that is not
# green and has no time at all counts as newest, and on an equal time a check that
# is not green beats a green one: a failure or a pending run is never masked.
# shellcheck disable=SC2016  # reason: a jq program, the $ and quotes are jq syntax
latest_def='def ts(x): if x == null or x == "" or x == "0001-01-01T00:00:00Z" then "" else x end;
def ngreen: ((.conclusion // .state // "") as $c | ($c != "SUCCESS" and $c != "SKIPPED" and $c != "NEUTRAL"));
def when: . as $e | ([ts($e.startedAt), ts($e.createdAt), ts($e.completedAt)] | map(select(. != "")) | .[0] // "");
def latest: [.statusCheckRollup[]?]
  | group_by([(.__typename // (if has("context") then "StatusContext" else "CheckRun" end)), (.workflowName // ""), (.name // .context // "")])
  | map(max_by(when as $w | ngreen as $n | [(if $w == "" and $n then 1 else 0 end), $w, (if $n then 1 else 0 end)]));'

# A check run that has not concluded, or a status that is pending, is pending.
# An empty rollup is pending too: right after a PR opens no check has registered
# yet, and the harness always installs the pr-shape job.
# shellcheck disable=SC2016
pending_expr="$latest_def"'if ((.statusCheckRollup // []) | length) == 0 then "(no check has registered yet)" else [latest[] | select(((.conclusion // "") == "") and (((.state // "") == "") or .state == "PENDING" or .state == "EXPECTED")) | (.name // .context)] | join(", ") end'

# --wait: poll until no check is pending and mergeability is computed. A draft
# is refused at once, so it is not waited on.
if [ "$wait" -eq 1 ] && [ "$(view isDraft .isDraft)" != "true" ]; then
    interval="${PR_MERGE_POLL_SECS:-15}"
    start=$SECONDS
    while :; do
        pending="$(view statusCheckRollup "$pending_expr")"
        if [ -z "$pending" ] && [ "$(view mergeable .mergeable)" = "UNKNOWN" ]; then
            pending="(GitHub has not computed mergeability yet)"
        fi
        [ -n "$pending" ] || break
        if [ $((SECONDS - start)) -ge "$timeout" ]; then
            echo "pr-merge: timed out after ${timeout}s waiting on PR #$number, still pending: $pending" >&2
            echo "pr-merge: fix: gh pr checks $number shows the state; a run stuck in the queue needs a rerun (gh run rerun <id>), then run this again" >&2
            exit 1
        fi
        echo "pr-merge: waiting on PR #$number ($((SECONDS - start))s of ${timeout}s), pending: $pending" >&2
        sleep "$interval"
    done
fi

draft="$(view isDraft .isDraft)"
head="$(view headRefOid .headRefOid)"
mergeable="$(view mergeable .mergeable)"
check_count="$(view statusCheckRollup '(.statusCheckRollup // []) | length')"
# A check is good when it concluded SUCCESS, SKIPPED or NEUTRAL. A check run
# still in progress has an empty conclusion, so it counts as not good. Only the
# latest run of each check is judged (latest_def).
# shellcheck disable=SC2016  # reason: a jq program, the $ and quotes are jq syntax
not_green="$(view statusCheckRollup "$latest_def"'[latest[] | select((.conclusion // .state // "") as $c | ($c != "SUCCESS" and $c != "SKIPPED" and $c != "NEUTRAL")) | (.name // .context)] | join(", ")')"

# The changed files come from the REST API, all pages, with the old name of a
# renamed file, so a script moved out of scripts/ still counts. A list that
# cannot be read in full counts as a hit, because the part that was not read
# could hold a harness path or a door.
harness_hits=""
door_candidates=""
listed=0
if changed="$(gh api "repos/{owner}/{repo}/pulls/$number/files" --paginate --jq '.[] | "F " + .filename, (if .previous_filename then "P " + .previous_filename else empty end)')"; then
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        path="${line#? }"
        [ "${line%% *}" = "F" ] && listed=$((listed + 1))
        door_candidates="${door_candidates}${path}
"
        case "$path" in
        scripts/* | .github/* | .githooks/* | .claude/* | .repokit/* | kit.toml | defaults/kit.toml | repokit.toml | _meta/next-id | .gitattributes) harness_hits="${harness_hits}${harness_hits:+, }$path" ;;
        esac
    done <<EOF
$changed
EOF
    changed_total="$(view changedFiles '.changedFiles // empty')"
    if [ -n "$changed_total" ] && [ "$listed" -lt "$changed_total" ]; then
        harness_hits="${harness_hits}${harness_hits:+, }(only $listed of $changed_total changed files could be read)"
    fi
else
    harness_hits="(the changed files could not be read from the GitHub API)"
fi

# MRG-04: the door paths come from kit.toml [repo] on the base branch, or from
# repokit.toml when kit.toml is absent or has no [repo]. Neither file there means no
# doors; any other read failure fails closed.
door_hits=""
door_unreadable=""
door_unreadable_fix="gh auth status, then run again"
settings=""
base="$(view baseRefName '.baseRefName // empty')"
ref=""
[ -z "$base" ] || ref="?ref=$base"
cfg="kit.toml"
read_rc=0
base_file() {
    local out="" err="" rc=0
    : >|"$_errf"
    out="$(gh api "repos/{owner}/{repo}/contents/$1$ref" -H 'Accept: application/vnd.github.raw' 2>|"$_errf")" || rc=$?
    if [ "$rc" -eq 0 ]; then
        printf '%s\n' "$out"
        return 0
    fi
    err="$(cat "$_errf")"
    if [ -n "$out" ] && [ -n "$err" ]; then
        printf '%s\n%s\n' "$out" "$err"
    elif [ -n "$err" ]; then
        printf '%s\n' "$err"
    else
        printf '%s\n' "$out"
    fi
    return "$rc"
}
absent() { case "$toml" in *404* | *"Not Found"*) return 0 ;; *) return 1 ;; esac; }
if toml="$(base_file kit.toml)"; then
    settings="$(printf '%s\n' "$toml" | read_settings repo)" || read_rc=$?
elif absent; then
    read_rc=4
else
    door_unreadable=1
fi
if [ "$read_rc" -ge 3 ]; then
    cfg="repokit.toml"
    if toml="$(base_file repokit.toml)"; then
        read_rc=0
        settings="$(printf '%s\n' "$toml" | read_settings "")" || read_rc=1
    elif ! absent; then
        door_unreadable=1
    elif [ "$read_rc" -eq 3 ]; then
        door_unreadable=1
        toml="kit.toml has no [repo] table and there is no repokit.toml"
        door_unreadable_fix="on the base branch, put door_paths under [repo] in kit.toml, then run again"
    fi
fi
if [ "$read_rc" -eq 1 ] || [ "$read_rc" -eq 2 ]; then
    settings=""
    door_unreadable=1
    toml="it is not written in the plain TOML this guard reads"
    door_unreadable_fix="on the base branch, write door_paths and maintainers as key = [\"a\", \"b\"] lists (under [repo] in kit.toml, at the top level in repokit.toml), then run again"
fi
door_paths="$(setting door_paths)"
maintainers="$(lower "$(setting maintainers)")"
agent_author="$(lower "$(setting agent_author)")"
solo=""
case "$maintainers" in
"" | *"
"*) ;;
*) solo="$maintainers" ;;
esac
if [ -n "$door_paths" ]; then
    while IFS= read -r path; do
        [ -n "$path" ] || continue
        while IFS= read -r door; do
            [ -n "$door" ] || continue
            case "$path" in
            "$door"*) door_hits="${door_hits}${door_hits:+, }$path" ;;
            esac
        done <<EOF
$door_paths
EOF
    done <<EOF
$door_candidates
EOF
fi

refusals=""
refuse() { refusals="${refusals}  refused: $1
"; }
if [ "$draft" = "true" ]; then refuse "the PR is a draft. Fix: gh pr ready $number"; fi
if [ "${check_count:-0}" -eq 0 ]; then
    refuse "no check has registered yet. Fix: run again with --wait"
elif [ -n "$not_green" ]; then
    refuse "checks are red or pending: $not_green. Fix: gh pr checks $number, fix the failure or wait (or run this again with --wait)"
fi
case "$mergeable" in
MERGEABLE) ;;
CONFLICTING) refuse "the PR has a merge conflict. Fix: gh pr update-branch $number, or merge main into the branch and resolve" ;;
*) refuse "GitHub has not computed mergeability yet ($mergeable). Fix: wait a minute and run again, or run with --wait" ;;
esac

# Who said yes to the exact head commit. head_approvers: logins, not the author,
# whose latest review is an approval of $head (a listed maintainer when the list
# exists). owner_yes: 1 when an owner comment for $head counts on this PR.
owner_fix=""
head_approvers=""
reviews_error=""
owner_yes=0
author=""
if [ -n "$harness_hits" ] || [ -n "$door_hits" ]; then
    author="$(lower "$(view author '.author.login')")"
    listed_json="$(printf '%s' "$maintainers" | jq -Rs 'split("\n") | map(select(. != ""))')"
    : >|"$_errf"
    if reviews_raw="$(gh api "repos/{owner}/{repo}/pulls/$number/reviews" --paginate 2>|"$_errf")"; then
        # The latest decision of each reviewer counts; a comment does not change it.
        # shellcheck disable=SC2016
        head_approvers="$(printf '%s\n' "$reviews_raw" | jq -rs --arg head "$head" --arg author "$author" --argjson listed "$listed_json" '
            [ (add // [])[]
              | select(.state == "APPROVED" or .state == "CHANGES_REQUESTED" or .state == "DISMISSED")
            ]
            | group_by(.user.login | ascii_downcase)
            | map(sort_by(.submitted_at) | last)
            | map(select(.state == "APPROVED" and .commit_id == $head) | .user.login | ascii_downcase)
            | map(select(. != $author and (($listed | length) == 0 or (. as $who | $listed | index($who) != null))))
            | join(" ")
        ')"
    else
        reviews_err="$(cat "$_errf")"
        if [ -n "$reviews_raw" ] && [ -n "$reviews_err" ]; then
            reviews_error="${reviews_raw}"$'\n'"${reviews_err}"
        elif [ -n "$reviews_err" ]; then
            reviews_error="$reviews_err"
        else
            reviews_error="$reviews_raw"
        fi
    fi
    if [ -n "$maintainers" ] && [ -n "$author" ] && { [ "$author" = "$solo" ] || [ "$author" = "$agent_author" ]; }; then
        owner_fix=", or a maintainer reads the diff (gh pr diff $number) and comments on the PR: Second yes: $head"
        # A comment list that cannot be read is no yes, and neither is an edited comment:
        # anyone with write access can edit another person's comment.
        if comments_raw="$(gh api "repos/{owner}/{repo}/issues/$number/comments" --paginate 2>/dev/null)"; then
            # shellcheck disable=SC2016
            owner_yes="$(printf '%s\n' "$comments_raw" | jq -rs --arg head "$head" --arg author "$author" --arg solo "$solo" --argjson listed "$listed_json" '
                [ (add // [])[]
                  | (.user.login | ascii_downcase) as $who
                  | select(($listed | index($who) != null) and ($who != $author or $who == $solo))
                  | select(.created_at != null and .updated_at == .created_at)
                  | select((.body // "") | split("\n") | map(sub("[ \t\r]+$"; "")) | (index("Second yes: " + $head) != null or index("Second approver: " + $head) != null))
                ] | if length > 0 then 1 else 0 end
            ')"
        fi
    fi
fi

# MRG-06: harness edits require a yes to the exact head commit. The flag pins the head
# the caller read and clears nothing.
if [ "$allow_set" -eq 1 ] && [ "$allow" != "$head" ]; then
    refuse "MRG-06 --allow-harness-change names \"$allow\" but the PR head is $head. Fix: read the diff (gh pr diff $number), then pass the full head sha"
fi
if [ -n "$harness_hits" ] && [ -z "$head_approvers" ] && [ "$owner_yes" != 1 ]; then
    if [ -n "$reviews_error" ]; then
        refuse "MRG-06 could not read PR reviews from the GitHub API ($reviews_error). Fix: gh auth status, then run again"
    else
        refuse "MRG-06 the PR changes the harness ($harness_hits) and has no approving review on head commit $head from a second maintainer. Fix: ask another maintainer to review and approve commit $head$owner_fix, then run again"
    fi
fi

if [ -n "$door_unreadable" ]; then
    refuse "MRG-04 $cfg could not be read from the base branch, so the door paths are unknown: $toml. Fix: $door_unreadable_fix"
elif [ -n "$door_hits" ] && [ -n "$solo" ] && [ "$author" = "$solo" ]; then
    echo "pr-merge: #$solo is the sole maintainer (maintainers in $cfg) and wrote this PR, so the door change ($door_hits) needs no second yes (MRG-04)"
elif [ -n "$door_hits" ] && [ "$owner_yes" = 1 ]; then
    echo "pr-merge: a maintainer commented Second yes: $head on this agent PR, so the door change ($door_hits) has its second yes (MRG-04)"
elif [ -n "$door_hits" ]; then
    body="$(view body '.body // ""')"
    second=""
    while IFS= read -r line; do
        line="${line%$'\r'}"
        if [[ "$line" =~ ^(One-way\ door:\ .+\.\ Second\ yes:|Protected\ path:\ .+\.\ Second\ approver:)\ \#([A-Za-z0-9][A-Za-z0-9-]*)[[:space:]]*$ ]]; then
            second="${BASH_REMATCH[2]}"
            break
        fi
    done <<EOF
$body
EOF
    door_fix="add one body line: One-way door: <door>. Second yes: #<github-login>, and ask that person to approve commit $head$owner_fix"
    if [ -z "$second" ]; then
        refuse "MRG-04 the PR changes a one-way door ($door_hits) and the body has no line \"One-way door: <door>. Second yes: #<login>\". Fix: $door_fix"
    elif [ "$(lower "$second")" = "$author" ]; then
        refuse "MRG-04 the second yes (#$second) is the author of the PR. Fix: a different person says yes: $door_fix"
    else
        found=0
        for who in $head_approvers; do
            [ "$who" = "$(lower "$second")" ] && found=1
        done
        if [ "$found" -eq 0 ]; then
            refuse "MRG-04 #$second has not approved head commit $head (door paths changed: $door_hits${reviews_error:+; reviews unreadable: $reviews_error}). Fix: ask #$second to approve that commit (an approval of an older commit does not count)$owner_fix, then run again"
        fi
    fi
fi

if [ -n "$refusals" ]; then
    printf 'pr-merge: PR #%s is not safe to merge\n%s' "$number" "$refusals" >&2
    exit 1
fi
if [ "$dry" -eq 1 ]; then
    echo "pr-merge: PR #$number would merge (green, not a draft, no conflict)"
    exit 0
fi
gh pr merge "$number" --squash --delete-branch --match-head-commit "$head"
