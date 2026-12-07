#!/usr/bin/env bash
# pr-merge.sh - the merge guard (MRG-03, MRG-04, MRG-06). Squash-merge a PR only when it is safe.
#
#   bash scripts/pr-merge.sh <number>            check, then merge and delete the branch
#   bash scripts/pr-merge.sh --wait <number>     wait for pending checks, then check and merge
#   bash scripts/pr-merge.sh --dry-run <number>  print the verdict, merge nothing
#   bash scripts/pr-merge.sh --allow-harness-change=<head sha> <number>
#   bash scripts/pr-merge.sh --help
#
# Refuses a draft, a failing or pending check, and a merge conflict. --wait polls
# the PR's check rollup until a check has registered, none is pending and GitHub
# has computed mergeability, then judges as usual; --timeout <seconds> (default 900) bounds
# the wait: on a timeout it exits 1 and names the checks still pending.
# PR_MERGE_POLL_SECS sets the poll interval (default 15).
# It also refuses (MRG-06) a PR that changes the harness: scripts/, .github/,
# .githooks/, .claude/, .repokit/, .cursor/rules/, _meta/next-id, a
# .gitattributes, kit.toml or repokit.toml (the settings the guards read, the
# secret-scan exclusions among them) or the preset file they name, unless a
# person who read that diff names the PR head sha in the flag above: the guard
# cannot be edited by the change it judges.
# A changed-file list that cannot be read in full is refused, and no flag
# clears that: the part that was not read could hold a door.
# And it refuses (MRG-04) a PR that changes a path in door_paths of kit.toml
# ([repo], or legacy repokit.toml, read from the PR's base branch, so the PR
# cannot edit its own door) unless the body has a line
# `One-way door: <door>. Second yes: #<login>` and <login>, who is not the
# author, approved the PR head (their latest review is an approval of that
# commit, not of an older one). <login> is one of `maintainers`; with no list,
# GitHub says <login> is an owner, member or collaborator of the repo.
# A repo whose kit.toml (or legacy repokit.toml, read from the base branch)
# lists exactly one login in `maintainers` has a sole maintainer: a door PR
# (MRG-04) then needs no `Second yes:` line and no second approval, because the
# maintainer's own merge is the yes. The mode comes from that file alone, never
# from who runs this.
# MRG-06 is not relaxed: a harness PR still needs --allow-harness-change=<head sha>.
# With two or more maintainers, or no list, the rules above stand.
# The merge is pinned to the head that was judged, so a push after the check
# makes GitHub refuse it.
# Needs gh. Exit 0 merged (or dry run clean), 1 refused, 2 bad usage.

# Dual mode: a repokit binary on PATH does this job in Go (typed TOML, gh JSON).
# REPOKIT_FORCE_BASH=1 keeps the hardened Bash fallback below for tests and
# hosts without repokit. The --help probe keeps an older repokit (one without
# this verb) on the Bash path instead of delegating into an unknown command.
if [ "${REPOKIT_FORCE_BASH:-0}" != "1" ] && repokit pr-merge --help </dev/null >/dev/null 2>&1; then
    exec repokit pr-merge "$@"
fi

set -euo pipefail

dry=0
wait=0
allow=""
timeout=900
timeout_set=0
number=""
while [ $# -gt 0 ]; do
    arg="$1"
    shift
    case "$arg" in
    -h | --help)
        # Print the comment block at the top of this file, however far down it ends.
        awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "$0"
        exit 0
        ;;
    --dry-run) dry=1 ;;
    --wait) wait=1 ;;
    --allow-harness-change=*) allow="${arg#--allow-harness-change=}" ;;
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

view() { gh pr view "$number" --json "$1" --jq "$2"; }

# toml reader: start (a test keeps this block the same in pr-merge.sh, pr-shape.sh and secret-scan.sh)
# toml_read <mode> [key] [list|string] reads a TOML file on stdin, by line, with strings,
# arrays and comments told apart. Repokit owns [repo] and [repo.*] in kit.toml, or its own
# keys at the top level when there is no [repo]; every other table belongs to another tool.
toml_read() {
    awk -v mode="$1" -v want="${2-}" -v kind="${3-list}" '
        # keypath reads the dotted key at the start of s into kpath, without the quotes,
        # and returns what follows it. A dot inside quotes is kept apart as \001.
        function keypath(s,    seg) {
            kpath = ""; kquoted = 0
            for (;;) {
                sub(/^[ \t]+/, "", s)
                if (match(s, /^[A-Za-z0-9_-]+/)) seg = substr(s, 1, RLENGTH)
                else if (match(s, /^"([^"\\]|\\.)+"/) || match(s, /^\047[^\047]+\047/)) {
                    seg = substr(s, 2, RLENGTH - 2)
                    gsub(/\./, "\001", seg)
                    kquoted = 1
                } else { kpath = ""; return "" }
                kpath = kpath (kpath == "" ? "" : ".") seg
                s = substr(s, RLENGTH + 1)
                sub(/^[ \t]+/, "", s)
                if (substr(s, 1, 1) != ".") return s
                s = substr(s, 2)
            }
        }
        function top(p) { sub(/\..*/, "", p); return p }
        # typo: a table name that reads like one of ours. Keep in step with typoTable in config.go.
        function typo(name) {
            name = tolower(name)
            gsub(/[-_]/, "", name)
            sub(/s$/, "", name)
            return name ~ /^(repo|repokit|repository|waiver|wavier|ci)$/
        }
        # classify files the full path p of a key or a table under ours, foreign or unknown.
        function classify(p, table,    t) {
            t = top(p)
            if (index(t, "\\")) malformed = 1
            else if (t == "repo") {
                repo_sec = 1
                p = substr(p, 6)
                if (p != "" && !(p in known && (!table || p in tables))) unknown = 1
            } else if (t in known) {
                top_cfg = 1
                if (!(p in known && (!table || p in tables))) unknown = 1
            } else if (tolower(t) == "repo" || tolower(t) in known) unknown = 1
            else if (typo(t)) typos = 1
        }
        # skip walks a value nobody asked for, so its end is known.
        function skip(s,    i, n, ch, ch3) {
            n = length(s)
            i = 1
            while (i <= n) {
                ch = substr(s, i, 1)
                ch3 = substr(s, i, 3)
                if (ml != "") {
                    if (ch3 == ml) {
                        ml = ""
                        i += 3
                        # up to two quotes more belong to the text of the string
                        if (substr(s, i, 1) == ch) i++
                        if (substr(s, i, 1) == ch) i++
                        continue
                    }
                    i += (ch == "\\" && ml == "\"\"\"") ? 2 : 1
                    continue
                }
                if (quote != "") {
                    if (ch == "\\" && quote == "\"") { i += 2; continue }
                    if (ch == quote) quote = ""
                    i++
                    continue
                }
                if (ch == "#") break
                if (ch3 == "\"\"\"" || ch3 == "\047\047\047") { ml = ch3; i += 3; continue }
                if (ch == "\"" || ch == "\047") quote = ch
                else if (ch == "[") arr++
                else if (ch == "]") arr--
                else if (ch == "{") brace++
                else if (ch == "}") brace--
                if (arr < 0 || brace < 0) { malformed = 1; arr = 0; brace = 0; return }
                i++
            }
            if (quote != "") { malformed = 1; quote = "" }
        }
        # take reads the wanted value: double-quoted strings with no escape, in one array
        # (kind list) or alone (kind string). Anything else is unsupported, never skipped.
        function take(s,    v) {
            for (;;) {
                sub(open ? "^[ \t,]+" : "^[ \t]+", "", s)
                if (s == "" || s ~ /^#/) break
                if (s ~ /^\[/ && kind == "list" && !open && !done) { open = 1; s = substr(s, 2); continue }
                if (s ~ /^\]/ && open) { open = 0; done = 1; s = substr(s, 2); continue }
                if (!done && (open || kind == "string") && s !~ /^"""/ && match(s, /^"[^"\\]*"/)) {
                    v = substr(s, 2, RLENGTH - 2)
                    s = substr(s, RLENGTH + 1)
                    if (v ~ /^[ \t]*$/ || (want ~ /_paths$/ && (v ~ /^\.?\// || v ~ /^[ \t]|[ \t]$/ || index(v, "..")))) unsupported = 1
                    out[scope] = out[scope] v "\n"
                    if (kind == "string") done = 1
                    continue
                }
                unsupported = 1
                open = 0
                return
            }
            if (!open && !done) unsupported = 1
        }
        BEGIN {
            n = split("profile preset ci door_paths product_paths runner_labels maintainers test_commands secret_scan_exclude waiver ci.mode ci.trust ci.cancel_superseded ci.affected_only ci.nightly_cold ci.xcode ci.xcode.logic_target waiver.id waiver.reason waiver.expires", names, " ")
            for (i = 1; i <= n; i++) known[names[i]] = 1
            tables["ci"] = 1; tables["ci.xcode"] = 1; tables["waiver"] = 1
        }
        {
            raw = $0
            sub(/\r$/, "", raw)
            if (open) { take(raw); next }
            if (ml != "" || arr > 0 || brace > 0) { skip(raw); next }
            if (raw ~ /^[ \t]*(#|$)/) next
            if (raw ~ /^[ \t]*\[/) {
                many = (raw ~ /^[ \t]*\[\[/)
                sub(/^[ \t]*\[\[?/, "", raw)
                rest = keypath(raw)
                tbl = kpath
                if (tbl == "" || rest !~ (many ? "^\\]\\][ \t]*(#.*)?$" : "^\\][ \t]*(#.*)?$") || (many && tbl == "repo")) malformed = 1
                else classify(tbl, 1)
                if (tbl == want || tbl == "repo." want) unsupported = 1
                next
            }
            rest = keypath(raw)
            rhs = substr(rest, 2)
            sub(/^[ \t]+/, "", rhs)
            if (kpath == "" || substr(rest, 1, 1) != "=" || rhs == "" || rhs ~ /^#/) { malformed = 1; next }
            path = (tbl == "" ? "" : tbl ".") kpath
            if (tbl == "" && top(path) == "repo") unknown = 1
            if (tbl == "" && !(top(path) in known) && path !~ /\./ && rhs !~ /^\{/) unknown = 1
            if (tbl == "" || top(tbl) == "repo" || top(tbl) in known) classify(path, 0)
            if (path == want || path == "repo." want) {
                scope = (tbl == "" ? "top" : "repo")
                if (kquoted || tbl !~ /^(repo)?$/ || seen[scope]++) unsupported = 1
                done = 0
                take(rhs)
                next
            }
            skip(rhs)
        }
        END {
            if (open || ml != "" || arr > 0 || brace > 0) malformed = 1
            if (mode == "state") {
                if (malformed || unknown || (repo_sec && top_cfg) || (typos && !repo_sec)) print "invalid"
                else if (repo_sec || top_cfg) print "repo"
                else print "foreign"
                exit 0
            }
            if (malformed || unsupported) exit 1
            printf "%s", out[repo_sec ? "repo" : "top"]
        }'
}

# kit_toml_state classifies kit.toml on stdin as:
#   repo    - holds [repo]/[repo.*], or repokit keys at the top level, never both
#   foreign - valid TOML that holds only tables of other tools (read repokit.toml instead)
#   invalid - malformed, an unknown key in our scope, a stray key outside every table, a
#             top-level repo.* key, repokit keys beside [repo], or no [repo] and a table
#             that reads like a typo of ours, such as [repos] (fail closed)
kit_toml_state() { toml_read state; }

# toml_list <key> [string] prints the strings of `key = ["a", "b"]` (or of `key = "a"`),
# one per line, from [repo], or from the top level when there is no [repo]. A value it
# cannot read exits 1, so it never passes for an empty list; toml_fix says what to write.
toml_list() { toml_read value "$1" "${2-list}"; }
toml_fix() { echo "write $1 as a bare key with double-quoted values: no single quotes, no escapes, no empty value, and a path starts at the repo root with no ./, / or .."; }
# toml reader: end

lower() { printf '%s' "$1" | tr 'A-Z' 'a-z'; }

# Keep only the newest entry per (type, workflow, check name), ordered by start
# time then completion time with unfinished/zero-time checks ("0001-...") ranked
# newest, so an earlier CANCELLED run superseded by a newer SUCCESS does not
# block merge while an in-progress run or a newer FAILURE always blocks.
# shellcheck disable=SC2016
latest_checks='(def ts($d): map(select(. != null and . != "" and (startswith("0001-") | not))) | first // $d; (.statusCheckRollup // []) | group_by([.__typename // "", .workflowName // "", .name // .context // ""]) | map(sort_by([([.startedAt, .createdAt] | ts("9999")), ([.completedAt] | ts("9999"))]) | last))'

# A check run that has not concluded, or a status that is pending, is pending.
# An empty rollup is pending too: right after a PR opens no check has registered
# yet, and the harness always installs the pr-shape job.
# shellcheck disable=SC2016
pending_expr="if (${latest_checks} | length) == 0 then \"(no check has registered yet)\" else [${latest_checks}"'[] | select(((.conclusion // "") == "") and (((.state // "") == "") or .state == "PENDING" or .state == "EXPECTED")) | (.name // .context)] | join(", ") end'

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
# A check is good when its newest entry concluded SUCCESS, SKIPPED or NEUTRAL.
# A check run still in progress has an empty conclusion, so it counts as not good.
# shellcheck disable=SC2016
not_green_expr="[${latest_checks}"'[] | select((.conclusion // .state // "") as $c | ($c != "SUCCESS" and $c != "SKIPPED" and $c != "NEUTRAL")) | (.name // .context)] | join(", ")'
not_green="$(view statusCheckRollup "$not_green_expr")"

# The changed files come from the REST API, all pages, with the old name of a
# renamed file, so a script moved out of scripts/ still counts. A list that
# cannot be read in full is its own refusal, which no flag clears, because the
# part that was not read could hold a harness path or a door. A newline in a file
# name prints as ?, so one file is one line and the count cannot be padded.
harness_hits=""
files_unread=""
door_candidates=""
listed=0
if changed="$(gh api "repos/{owner}/{repo}/pulls/$number/files" --paginate --jq '.[] | "F " + (.filename | gsub("\n"; "?")), (if .previous_filename then "P " + (.previous_filename | gsub("\n"; "?")) else empty end)')"; then
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        path="${line#? }"
        [ "${line%% *}" = "F" ] && listed=$((listed + 1))
        door_candidates="${door_candidates}${path}
"
        case "$path" in
        scripts/* | .github/* | .githooks/* | .claude/* | .repokit/* | .cursor/rules/* | _meta/next-id | .gitattributes | */.gitattributes | kit.toml | repokit.toml) harness_hits="${harness_hits}${harness_hits:+, }$path" ;;
        esac
    done <<EOF
$changed
EOF
    changed_total="$(view changedFiles '.changedFiles // empty')"
    if [ -z "$changed_total" ] || [ "$listed" -ne "$changed_total" ]; then
        files_unread="only $listed of ${changed_total:-an unknown number of} changed files could be read from the GitHub API"
    fi
else
    files_unread="the changed files could not be read from the GitHub API"
fi

# MRG-04: the door paths come from kit.toml (or legacy repokit.toml) on the
# base branch. A kit.toml that holds only other tools' tables (no [repo], no
# top-level repokit keys) falls back to repokit.toml when repokit.toml exists.
# Missing files mean no doors; any config or list that is unreadable or
# malformed fails closed.
door_hits=""
door_unreadable=""
door_fix="gh auth status, then run again"
door_cfg_name=""
base="$(view baseRefName '.baseRefName // empty')"
ref=""
[ -z "$base" ] || ref="?ref=$base"
solo=""
toml=""
need_legacy=0
if toml="$(gh api "repos/{owner}/{repo}/contents/kit.toml$ref" -H 'Accept: application/vnd.github.raw' 2>&1)"; then
    kit_state="$(printf '%s\n' "$toml" | kit_toml_state)"
    case "$kit_state" in
    repo)
        door_cfg_name="kit.toml"
        ;;
    foreign)
        need_legacy=1
        ;;
    *)
        door_unreadable="kit.toml"
        toml="kit.toml is malformed, holds an unknown key, or holds repokit keys outside [repo]"
        door_fix="on the base branch, put every repokit key under [repo] in kit.toml, then run again"
        ;;
    esac
else
    case "$toml" in
    *404* | *"Not Found"*) need_legacy=1 ;;
    *) door_unreadable="kit.toml" ;;
    esac
fi
if [ "$need_legacy" -eq 1 ]; then
    if legacy_toml="$(gh api "repos/{owner}/{repo}/contents/repokit.toml$ref" -H 'Accept: application/vnd.github.raw' 2>&1)"; then
        door_cfg_name="repokit.toml"
        if [ "${kit_state-}" = "foreign" ]; then
            echo "pr-merge: note: kit.toml has no [repo] table, so the settings come from repokit.toml" >&2
        fi
        toml="$legacy_toml"
    else
        case "$legacy_toml" in
        *404* | *"Not Found"*) toml="" ;;
        *)
            door_unreadable="repokit.toml"
            toml="$legacy_toml"
            ;;
        esac
    fi
fi
door_paths=""
maintainers=""
preset=""
if [ -n "$door_cfg_name" ]; then
    cfg_bad=""
    door_paths="$(printf '%s\n' "$toml" | toml_list door_paths)" || cfg_bad="door_paths"
    maintainers="$(printf '%s\n' "$toml" | toml_list maintainers)" || cfg_bad="maintainers"
    preset="$(printf '%s\n' "$toml" | toml_list preset string)" || cfg_bad="preset"
    if [ -n "$cfg_bad" ]; then
        door_unreadable="$cfg_bad in $door_cfg_name"
        toml="the value is not in the form this script reads"
        door_fix="on the base branch, $(toml_fix "$cfg_bad"), then run again"
    elif [ -n "$maintainers" ] && [ "$(printf '%s\n' "$maintainers" | wc -l | tr -d ' ')" -eq 1 ]; then
        # Exactly one maintainer declared: a sole maintainer (MRG-04 needs no second yes).
        solo="$maintainers"
    fi
fi
# The preset file holds CI levels the checks read, so it is harness too (MRG-06).
# A roundabout path (a//b, a/../b) cannot be compared: its file name decides.
while [ "${preset#./}" != "$preset" ]; do preset="${preset#./}"; done
case "$preset" in
'' | /*) ;;
*)
    while IFS= read -r path; do
        hit=0
        if [ "$path" = "$preset" ]; then hit=1; fi
        case "$preset" in
        *..* | *//* | */./*) if [ "${path##*/}" = "${preset##*/}" ]; then hit=1; fi ;;
        esac
        if [ "$hit" -eq 1 ]; then harness_hits="${harness_hits}${harness_hits:+, }$path (the preset)"; fi
    done <<EOF
$door_candidates
EOF
    ;;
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
if [ -n "$not_green" ]; then refuse "checks are red or pending: $not_green. Fix: gh pr checks $number, fix the failure or wait (or run this again with --wait)"; fi
case "$mergeable" in
MERGEABLE) ;;
CONFLICTING) refuse "the PR has a merge conflict. Fix: gh pr update-branch $number, or merge main into the branch and resolve" ;;
*) refuse "GitHub has not computed mergeability yet ($mergeable). Fix: wait a minute and run again, or run with --wait" ;;
esac
if [ -n "$files_unread" ]; then refuse "MRG-04 $files_unread, so a door or harness path could be missed; --allow-harness-change does not clear this. Fix: gh auth status, then run again; a PR over the 3000 files GitHub lists has to be split"; fi
if [ -n "$harness_hits" ] && [ "$allow" != "$head" ]; then
    if [ -n "$allow" ]; then
        refuse "MRG-06 the flag names $allow but the PR head is now $head, so the PR changed after it was read. Fix: read the new diff (gh pr diff $number), then pass the new head sha"
    else
        refuse "MRG-06 the PR changes the harness: $harness_hits. Fix: a person reads the diff (gh pr diff $number), then runs bash scripts/pr-merge.sh --allow-harness-change=<head sha> $number (the head is $head: --allow-harness-change=$head)"
    fi
fi

if [ -n "$door_unreadable" ]; then
    refuse "MRG-04 $door_unreadable could not be read from the base branch, so the door paths are unknown: $toml. Fix: $door_fix"
elif [ -n "$door_hits" ] && [ -z "$solo" ]; then
    body="$(view body '.body // ""')"
    author="$(view author '.author.login')"
    second=""
    while IFS= read -r line; do
        line="${line%$'\r'}"
        if [[ "$line" =~ ^One-way\ door:\ .+\.\ Second\ yes:\ \#([A-Za-z0-9][A-Za-z0-9-]*)[[:space:]]*$ ]]; then
            second="${BASH_REMATCH[1]}"
            break
        fi
    done <<EOF
$body
EOF
    # The latest decision of each reviewer counts; a comment does not change it.
    # One line per approver: login, the commit they approved, their tie to the repo.
    # shellcheck disable=SC2016
    approvers="$(view reviews '(.reviews // []) | map(select(.state == "APPROVED" or .state == "CHANGES_REQUESTED" or .state == "DISMISSED")) | group_by(.author.login)[] | sort_by(.submittedAt) | last | select(.state == "APPROVED") | "\(.author.login) \(.commit.oid // "unknown") \(.authorAssociation // "NONE")"')"
    door_fix="add one body line: One-way door: <door>. Second yes: #<github-login>, and ask that person to approve the PR"
    if [ -z "$second" ]; then
        refuse "MRG-04 the PR changes a one-way door ($door_hits) and the body has no line \"One-way door: <door>. Second yes: #<login>\". Fix: $door_fix"
    elif [ "$(lower "$second")" = "$(lower "$author")" ]; then
        refuse "MRG-04 the second yes (#$second) is the author of the PR. Fix: a different person says yes: $door_fix"
    elif [ -n "$maintainers" ] && ! printf '%s\n' "$maintainers" | grep -Fixq -- "$second"; then
        refuse "MRG-04 the second yes (#$second) is not in maintainers of $door_cfg_name. Fix: name one of these: $(printf '%s' "$maintainers" | tr '\n' ' ')"
    else
        yes_sha=""
        yes_tie=""
        while read -r who sha tie; do
            if [ "$(lower "$who")" = "$(lower "$second")" ]; then
                yes_sha="$sha"
                yes_tie="$tie"
            fi
        done <<EOF
$approvers
EOF
        if [ -z "$yes_sha" ]; then
            refuse "MRG-04 #$second has not approved the PR (door paths changed: $door_hits). Fix: ask #$second to approve it (their latest review must be an approval), then run again"
        elif [ "$yes_sha" != "$head" ]; then
            refuse "MRG-04 #$second approved an older commit ($yes_sha), and the PR head is now $head. Fix: ask #$second to read the new commits and approve again"
        elif [ -z "$maintainers" ]; then
            case "$yes_tie" in
            OWNER | MEMBER | COLLABORATOR) ;;
            *) refuse "MRG-04 #$second is not an owner, member or collaborator of this repo (GitHub says $yes_tie). Fix: ask a person with access to approve, or list maintainers in $door_cfg_name" ;;
            esac
        fi
    fi
fi

if [ -n "$solo" ] && [ -n "$door_hits" ]; then
    echo "pr-merge: #$solo is the sole maintainer (maintainers in $door_cfg_name), so the door change ($door_hits) needs no second yes (MRG-04)"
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
