#!/usr/bin/env bash
# agent-guard.sh - Claude Code PreToolUse hook for the Bash tool. It stops three
# wrong actions at the moment they happen and says what to do instead.
#
#   1. a bare `gh pr merge`            -> merge with: bash scripts/pr-merge.sh <number>
#   2. `git push` that targets main    -> push a branch and open a PR
#      (also --all, --mirror, --branches or a prefix of one, the : refspec,
#      a * refspec that can match main, and a push with no refspec from a
#      branch whose upstream is main)
#   3. `git commit` while on main      -> create a branch first
# (main means main or master; rule BLD-03 in AGENTS.md)
#
# Wired in .claude/settings.json. Claude Code sends the hook JSON on stdin
# (tool_input.command, cwd) and treats exit 2 as "block", with stderr shown to
# the agent. Exit 0 allows. Any other failure also allows, so a broken guard
# never traps a session.
#
# JSON is read with jq when present, else python3, else the command is allowed
# with a one-line note on stderr. Nothing else is needed: no network, and no git
# call unless the command contains the word commit or push.
#
# A branch change earlier in the same command counts for the later parts, per work
# tree: `git switch main && git commit` is blocked, a file restore such as
# `git checkout main README.md` changes nothing, and `git -C other switch feat`
# says nothing about this work tree.
#
# Limits: this is text matching on the command line, not a shell parser. It
# splits on && || ; | and newlines outside quotes, skips heredoc bodies, and
# judges the first word of each part, so `echo "gh pr merge"` and `rg 'git push'`
# pass. It also looks inside `bash -c` and `eval`. It cannot see a command built
# from variables or a script that runs git itself. CI (`pr-shape`) is the second
# line; a check on the PR catches what a text match misses.

# Dual mode: a repokit binary on PATH does this job in Go (stdlib JSON, no jq or
# python3). REPOKIT_FORCE_BASH=1 keeps the Bash fallback below for tests and
# hosts without repokit. The --help probe keeps an older repokit (one without
# this verb) on the Bash path instead of delegating into an unknown command.
if [ "${REPOKIT_FORCE_BASH:-0}" != "1" ] && repokit agent-guard --help </dev/null >/dev/null 2>&1; then
    exec repokit agent-guard "$@"
fi

set -o pipefail

input="$(cat)"

cmd="" cwd=""
parsed=""
if command -v jq >/dev/null 2>&1; then
    parsed="$(printf '%s' "$input" | jq -r '(.cwd // ""), (.tool_input.command // "")' 2>/dev/null)" || {
        echo "agent-guard: could not read the hook input, allowing" >&2
        exit 0
    }
elif command -v python3 >/dev/null 2>&1; then
    parsed="$(printf '%s' "$input" | python3 -c 'import json,sys
d = json.load(sys.stdin)
print(d.get("cwd") or "")
print((d.get("tool_input") or {}).get("command") or "")' 2>/dev/null)" || {
        echo "agent-guard: could not read the hook input, allowing" >&2
        exit 0
    }
else
    echo "agent-guard: neither jq nor python3 is installed, so the guard is off" >&2
    exit 0
fi
case "$parsed" in
*"
"*)
    cwd="${parsed%%
*}"
    cmd="${parsed#*
}"
    ;;
esac
[ -n "$cmd" ] || exit 0

# Fast path: most commands never mention gh, git or a shell string.
case "$cmd" in
*gh* | *git* | *" -c"* | *eval*) ;;
*) exit 0 ;;
esac

eff_dir="${cwd:-$PWD}"
switches="" # one line per branch change in this command: <git dir><tab><branch>
depth=0

block() { # block <rule> <fix>
    printf 'agent-guard: %s\nFix: %s\n' "$1" "$2" >&2
    exit 2
}

# One part per line; separators inside quotes become control characters, so a
# quoted `;` or `&&` does not split. Heredoc bodies are dropped.
split_parts() {
    awk '
    BEGIN { inq = ""; hd = "" }
    function flush() { if (seg ~ /[^ \t]/) print seg; seg = "" }
    {
        if (hd != "") {
            t = $0
            gsub(/^[ \t]+|[ \t]+$/, "", t)
            if (t == hd) hd = ""
            next
        }
        line = $0
        n = length(line)
        pending = ""
        for (i = 1; i <= n; i++) {
            c = substr(line, i, 1)
            if (inq != "") {
                if (c == inq) { inq = ""; seg = seg c }
                else if (inq == "\"" && c == "\\") { seg = seg c substr(line, i + 1, 1); i++ }
                else if (c == ";") seg = seg "\001"
                else if (c == "&") seg = seg "\002"
                else if (c == "|") seg = seg "\003"
                else seg = seg c
                continue
            }
            if (c == "\\") { seg = seg c substr(line, i + 1, 1); i++; continue }
            if (c == "\"" || c == "\047") { inq = c; seg = seg c; continue }
            if (c == "#" && (i == 1 || substr(line, i - 1, 1) ~ /[ \t]/)) break
            if (c == ";" || c == "&" || c == "|") { flush(); continue }
            if (c == "<" && substr(line, i, 2) == "<<" && substr(line, i, 3) != "<<<") {
                j = i + 2
                if (substr(line, j, 1) == "-") j++
                while (substr(line, j, 1) == " ") j++
                q = substr(line, j, 1)
                if (q == "\"" || q == "\047") j++
                w = ""
                while (j <= n && substr(line, j, 1) ~ /[A-Za-z0-9_]/) { w = w substr(line, j, 1); j++ }
                if (w != "") pending = w
                seg = seg "<<"
                i++
                continue
            }
            seg = seg c
        }
        if (inq != "") seg = seg "\004"
        else flush()
        if (pending != "") hd = pending
    }
    END { flush() }'
}

is_main() { [ "$1" = "main" ] || [ "$1" = "master" ]; }

may_match_main() { # may_match_main <refspec destination with a *>
    local m
    for m in main master refs/heads/main refs/heads/master; do
        # shellcheck disable=SC2254
        case "$m" in $1) return 0 ;; esac
    done
    return 1
}

tree_key() { # tree_key <dir>: the git dir, one per work tree, else the folder itself
    git -C "$1" rev-parse --absolute-git-dir 2>/dev/null || printf '%s' "$1"
}

switched_to() { # switched_to <dir>: the branches this command moved <dir> to, in order
    local key line
    [ -n "$switches" ] || return 0
    key="$(tree_key "$1")"
    while IFS= read -r line; do
        [ "${line%%$'\t'*}" != "$key" ] || printf '%s\n' "${line#*$'\t'}"
    done <<<"$switches"
}

branch_of() { # branch_of <dir>
    local moved
    moved="$(switched_to "$1")"
    if [ -n "$moved" ]; then
        printf '%s' "${moved##*$'\n'}"
        return
    fi
    git -C "$1" symbolic-ref --short -q HEAD 2>/dev/null || true
}

# earlier_branch <dir> <n>: what @{-n} is when git gets there. The moves of this
# command come first, then the branch of now, then git's own record. A name that
# cannot be found counts as main, so a guess never opens the door.
earlier_branch() {
    local n="$2" ref moved count=0
    moved="$(switched_to "$1")"
    [ -z "$moved" ] || count="$(printf '%s\n' "$moved" | wc -l | tr -d ' ')"
    if [ "$n" -lt "$count" ]; then
        printf '%s\n' "$moved" | sed -n "$((count - n))p"
        return
    elif [ "$count" -gt 0 ] && [ "$n" -eq "$count" ]; then
        ref="$(git -C "$1" symbolic-ref -q HEAD 2>/dev/null)" || ref=""
    else
        ref="$(git -C "$1" rev-parse --symbolic-full-name "@{-$((n - count))}" 2>/dev/null)" || ref=""
    fi
    case "$ref" in
    refs/heads/*) printf '%s' "${ref#refs/heads/}" ;;
    *) printf 'main' ;;
    esac
}

# switch_target <dir> <switch|checkout> <words...>: print the branch the command
# moves to, (detached) for a commit, or nothing when the branch stays: a file
# restore, or no target at all.
switch_target() {
    local dir="$1" sub="$2" a letters letter new="" take="" track=0 detach=0 restore=0 dashes=0 after=0
    shift 2
    local -a ops=()
    for a in "$@"; do
        if [ -n "$take" ]; then
            [ "$take" = "skip" ] || new="$a"
            take=""
            continue
        fi
        if [ "$dashes" -eq 1 ]; then
            after=1
            continue
        fi
        case "$a" in
        --) dashes=1 ;;
        --create=* | --force-create=* | --orphan=*) new="${a#*=}" ;;
        --c | --cr* | --force-c* | --or*) take="new" ;;
        --conflict) take="skip" ;;
        --track | --track=*) track=1 ;;
        --detach) detach=1 ;;
        --patch | --ours | --theirs | --pathspec-from-file*) restore=1 ;;
        --*) ;;
        -) ops+=("$a") ;;
        -*)
            # A group of short flags: the letter that takes a name ends the group.
            letters="${a#-}"
            while [ -n "$letters" ]; do
                letter="${letters%"${letters#?}"}"
                letters="${letters#?}"
                case "$sub$letter" in
                switchc | switchC | checkoutb | checkoutB)
                    if [ -n "$letters" ]; then new="$letters"; else take="new"; fi
                    break
                    ;;
                switcht | checkoutt) track=1 ;;
                switchd | checkoutd) detach=1 ;;
                checkoutp) restore=1 ;;
                esac
            done
            ;;
        *) ops+=("$a") ;;
        esac
    done
    if [ -n "$new" ]; then
        printf '%s' "$new"
        return
    fi
    if [ "$restore" -eq 1 ] || [ "$after" -eq 1 ] || [ "${#ops[@]}" -gt 1 ]; then return; fi
    if [ "${#ops[@]}" -eq 0 ]; then
        [ "$detach" -eq 0 ] || printf '(detached)'
        return
    fi
    local op="${ops[0]}"
    if [ "$detach" -eq 1 ]; then
        printf '(detached)'
    elif [ "$op" = "-" ]; then
        earlier_branch "$dir" 1
    elif [[ "$op" =~ ^@\{-([0-9]+)\}$ ]]; then
        earlier_branch "$dir" "${BASH_REMATCH[1]}"
    elif [ "$track" -eq 1 ]; then
        op="${op#refs/}"
        op="${op#remotes/}"
        printf '%s' "${op#*/}"
    elif [ "$op" = "HEAD" ] || [ "$op" = "@" ]; then
        return
    elif [ "$sub" = "checkout" ] && [ "$dashes" -eq 0 ] &&
        ! git -C "$dir" show-ref --verify -q "refs/heads/$op" 2>/dev/null &&
        git -C "$dir" ls-files --error-unmatch -- "$op" >/dev/null 2>&1; then
        return
    else
        printf '%s' "$op"
    fi
}

resolve_dir() { # resolve_dir <path>: relative to the current effective dir
    local d="$1"
    case "$d" in
    "~"*) d="$HOME${d#\~}" ;;
    esac
    case "$d" in
    /*) printf '%s' "$d" ;;
    *) printf '%s/%s' "$eff_dir" "$d" ;;
    esac
}

check_git() { # check_git <words...>, the words after `git`
    local dir="$eff_dir" sub="" i=0 word skip_next=0
    local -a w=()
    # A redirection is not an operand: `git switch feat 2>/dev/null` names one branch.
    for word in "$@"; do
        if [ "$skip_next" -eq 1 ]; then
            skip_next=0
        elif [[ "$word" =~ ^[0-9]*[\<\>]+$ ]]; then
            skip_next=1
        elif ! [[ "$word" =~ ^[0-9]*[\<\>] ]]; then
            w+=("$word")
        fi
    done
    while [ "$i" -lt "${#w[@]}" ]; do
        case "${w[$i]}" in
        -C)
            dir="$(resolve_dir "${w[$((i + 1))]:-.}")"
            i=$((i + 2))
            ;;
        -c)
            i=$((i + 2))
            ;;
        -*) i=$((i + 1)) ;;
        *)
            sub="${w[$i]}"
            i=$((i + 1))
            break
            ;;
        esac
    done
    local -a rest=(${w[@]+"${w[@]:$i}"})

    case "$sub" in
    switch | checkout)
        # A branch change decides the later parts, so it matters only before one of these.
        case "$cmd" in
        *commit* | *push*) ;;
        *) return 0 ;;
        esac
        local target
        target="$(switch_target "$dir" "$sub" ${rest[@]+"${rest[@]}"})"
        [ -z "$target" ] || switches="${switches}${switches:+$'\n'}$(tree_key "$dir")"$'\t'"$target"
        ;;
    commit)
        local b
        b="$(branch_of "$dir")"
        if is_main "$b"; then
            block "you are on $b, and nothing commits to main directly." \
                "git switch -c <type>/<slug>   (your changes come with you), then commit again"
        fi
        ;;
    push)
        local a skip=0 dry=0 tags=0 remote_seen=0 every=""
        local -a refs=()
        for a in "${rest[@]}"; do
            if [ "$skip" -eq 1 ]; then
                skip=0
                continue
            fi
            case "$a" in
            -n | --dry-run) dry=1 ;;
            --tags) tags=1 ;;
            -o | --push-option | --repo | --receive-pack | --exec) skip=1 ;;
            --?*)
                # git takes any unambiguous prefix of a long flag, --mir for --mirror.
                local f
                for f in --all --mirror --branches; do
                    case "$f" in "${a%%=*}"*) every="$f" ;; esac
                done
                ;;
            -*) ;;
            *)
                if [ "$remote_seen" -eq 0 ]; then
                    remote_seen=1
                else
                    refs+=("$a")
                fi
                ;;
            esac
        done
        [ "$dry" -eq 0 ] || return 0
        local b
        b="$(branch_of "$dir")"
        local msg="a push to main skips review, and nothing lands on main except through a PR."
        local fix="git switch -c <type>/<slug>; git push -u origin <type>/<slug>; gh pr create   (open a PR from a branch)"
        if [ -n "$every" ]; then
            block "git push $every pushes every branch, main included; $msg" \
                "git push -u origin <type>/<slug>   (name the one branch), then gh pr create"
        fi
        if [ "${#refs[@]}" -eq 0 ]; then
            [ "$tags" -eq 0 ] || return 0
            if is_main "$b"; then block "$msg" "$fix"; fi
            # With no refspec git can push to the upstream, whatever the branch is called.
            local up
            up="$(git -C "$dir" config --get "branch.$b.merge" 2>/dev/null || true)"
            if [ -n "$b" ] && is_main "${up#refs/heads/}"; then
                block "the upstream of $b is ${up#refs/heads/}, so a push with no branch name can land there; $msg" \
                    "git push -u origin $b   (name the branch, which also moves its upstream), then gh pr create"
            fi
            return 0
        fi
        local r dst
        for r in "${refs[@]}"; do
            r="${r#+}"
            if [ "$r" = ":" ]; then
                block "the refspec : pushes every branch that exists on both sides, main included; $msg" \
                    "git push -u origin <type>/<slug>   (name the one branch), then gh pr create"
            fi
            case "$r" in
            *:*) dst="${r#*:}" ;;
            *) dst="$r" ;;
            esac
            case "$dst" in
            *'*'*)
                if may_match_main "$dst"; then
                    block "the refspec $r can update main; $msg" \
                        "git push -u origin <type>/<slug>   (name the one branch), then gh pr create"
                fi
                continue
                ;;
            esac
            dst="${dst#refs/heads/}"
            if is_main "$dst"; then block "$msg" "$fix"; fi
            if [ "$dst" = "HEAD" ] && is_main "$b"; then block "$msg" "$fix"; fi
        done
        ;;
    esac
    return 0
}

check_segment() { # check_segment <one part>
    local seg="$1" word i=0
    local -a w=()
    # shellcheck disable=SC2162
    read -a w <<<"$seg" || true
    local n="${#w[@]}"
    local -a c=()
    for ((i = 0; i < n; i++)); do
        word="${w[$i]//\"/}"
        c+=("${word//\'/}")
    done

    i=0
    while [ "$i" -lt "$n" ]; do
        word="${c[$i]#(}"
        case "$word" in
        "" | sudo | env | command | exec | nohup | time | if | then | else | do | while | until | '!' | '{') i=$((i + 1)) ;;
        [A-Za-z_]*=*) i=$((i + 1)) ;;
        *) break ;;
        esac
    done
    [ "$i" -lt "$n" ] || return 0
    local first="${c[$i]#(}"
    first="${first##*/}"
    local -a args=("${c[@]:$((i + 1))}")

    case "$first" in
    cd | pushd)
        case "${args[0]:-}" in
        "" | - | *'$'*) ;;
        *) eff_dir="$(resolve_dir "${args[0]}")" ;;
        esac
        ;;
    gh)
        local j=0 m="${#args[@]}"
        while [ "$j" -lt "$m" ]; do
            if [ "${args[$j]}" = "pr" ] && [ "${args[$((j + 1))]:-}" = "merge" ]; then
                block "a bare gh pr merge skips the merge guard (checks, conflicts, one-way doors)." \
                    "bash scripts/pr-merge.sh <number>"
            fi
            j=$((j + 1))
        done
        ;;
    git)
        check_git "${args[@]+"${args[@]}"}"
        ;;
    bash | sh | zsh | dash | ksh | eval)
        [ "$depth" -lt 3 ] || return 0
        local k=0 m="${#args[@]}" found=0
        if [ "$first" = "eval" ]; then
            found=1
        else
            while [ "$k" -lt "$m" ]; do
                case "${args[$k]}" in
                -c | -[a-z]*c)
                    found=1
                    k=$((k + 1))
                    break
                    ;;
                esac
                k=$((k + 1))
            done
        fi
        if [ "$found" -eq 1 ]; then
            local payload="${args[*]:$k}"
            payload="$(printf '%s' "$payload" | tr '\001\002\003\004' ';&|\n')"
            depth=$((depth + 1))
            check_command "$payload"
            depth=$((depth - 1))
        fi
        ;;
    esac
    return 0
}

check_command() { # check_command <command string>
    local line
    while IFS= read -r line; do
        check_segment "$line"
    done <<EOF
$(printf '%s\n' "$1" | split_parts)
EOF
    return 0
}

check_command "$cmd"
exit 0
