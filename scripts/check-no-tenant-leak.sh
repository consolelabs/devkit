#!/usr/bin/env bash
# check-no-tenant-leak.sh - fail closed if personal home paths, personal emails,
# or optional repo-local denylist patterns appear in tracked text files (BLD-06).
#
#   bash scripts/check-no-tenant-leak.sh [repo-root]
#
# Generic structural rules only (no private tenant names in git).
# Optional repo-local config files (newline-separated; blank lines and lines
# starting with # are ignored), read from ${REPOKIT_CONFIG_DIR:-.}:
#   .repokit/tenant-allowlist.txt (path prefixes or file-path EREs to skip)
#   .repokit/tenant-denylist.txt  (extra ERE patterns to flag, and path lines)
#   TENANT_DENYLIST_FILE=/path/to/patterns.txt (same format, when set)
# A denylist line `path:<glob> # <redirect>` flags every tracked file whose
# path matches the glob and prints the redirect (where that file belongs). A
# glob with no / matches the file name at any depth; one with a / matches the
# whole path, and * crosses folders. Example:
#   path:PRICING-*  # keep pricing in the commercial repo, not here
# In CI the job sets REPOKIT_CONFIG_DIR=../base, so the lists come from the base
# branch and a PR cannot delete or allowlist the rule that would catch it.
# A false positive gets `tenant-leak: allow <reason>` on the same line.
# Exit 0 clean, 1 leaks found or scan error, 2 not in a git work tree.
set -euo pipefail
export LC_ALL=C

if [ "${1-}" != "" ]; then
    cd "$1" 2>/dev/null || {
        echo "check-no-tenant-leak: cannot enter $1" >&2
        exit 2
    }
fi

ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || {
    echo "check-no-tenant-leak: run it inside a git work tree" >&2
    exit 2
}
cd "$ROOT" || exit 2

CFG="${REPOKIT_CONFIG_DIR:-.}"
ALLOWLIST_FILE="$CFG/.repokit/tenant-allowlist.txt"
DENYLIST_FILE="$CFG/.repokit/tenant-denylist.txt"

work="$(mktemp -d "${TMPDIR:-/tmp}/tenant-leak.XXXXXX")" || exit 1
trap 'rm -rf "$work"' EXIT

scan_failed() {
    echo "check-no-tenant-leak: SCAN_FAILED (BLD-06): $1" >&2
    [ ! -s "$work/err" ] || sed -n 1,5p "$work/err" >&2
    exit 1
}

base_excludes=(
    ":(exclude)scripts/check-no-tenant-leak.sh"
    ":(exclude)harness/scripts/check-no-tenant-leak.sh"
    ":(exclude).repokit/tenant-denylist.txt"
    ":(exclude).repokit/tenant-allowlist.txt"
)
allowlist_regexes=()
ALLOWLIST_COMBINED=""

if [ -e "$ALLOWLIST_FILE" ]; then
    if [ ! -f "$ALLOWLIST_FILE" ] || [ ! -r "$ALLOWLIST_FILE" ]; then
        echo "check-no-tenant-leak: $ALLOWLIST_FILE cannot be read" >&2
        exit 1
    fi
    while IFS= read -r line || [ -n "$line" ]; do
        line="${line%$'\r'}"
        trimmed="$(printf '%s' "$line" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
        case "$trimmed" in
        "" | \#*) continue ;;
        esac
        case "$trimmed" in
        *[\^\$\*\+\?\[\(\|\\]*)
            allowlist_regexes+=("$trimmed")
            ;;
        *)
            p="${trimmed#./}"
            case "$p" in
            "" | . | /* | :* | *..*)
                echo "check-no-tenant-leak: invalid path in $ALLOWLIST_FILE: $trimmed" >&2
                exit 1
                ;;
            esac
            base_excludes+=(":(exclude,literal)$p")
            ;;
        esac
    done <"$ALLOWLIST_FILE"
    if [ "${#allowlist_regexes[@]}" -gt 0 ]; then
        ALLOWLIST_COMBINED="$(IFS='|'; printf '%s' "${allowlist_regexes[*]}")"
    fi
fi

is_allowlisted_path() {
    [ -n "$ALLOWLIST_COMBINED" ] && printf '%s\n' "$1" | grep -Eq "$ALLOWLIST_COMBINED"
}

# Collect all tracked files (respecting allowlist path exclusions) and find
# files marked binary (-diff) in .gitattributes that are actually non-NUL text.
git ls-files -z -- . "${base_excludes[@]}" >"$work/files" 2>"$work/err" || scan_failed "git ls-files failed"
[ ! -s "$work/err" ] || scan_failed "git ls-files reported an error"

git check-attr -z --stdin diff <"$work/files" >"$work/attrs" 2>"$work/err" || scan_failed "git check-attr failed"
if grep -qE '^(error|fatal):' "$work/err"; then
    scan_failed "git check-attr reported an error"
fi

: >"$work/marked"
while IFS= read -r -d '' f && IFS= read -r -d '' _ && IFS= read -r -d '' value; do
    if [ "$value" = "unset" ] && [ -f "$f" ] && [ ! -L "$f" ]; then
        if ! is_allowlisted_path "$f"; then
            printf './%s\0' "$f" >>"$work/marked"
        fi
    fi
done <"$work/attrs"

: >"$work/text"
if [ -s "$work/marked" ]; then
    : >"$work/err"
    xargs -0 grep -Il --null -e '' -- <"$work/marked" >"$work/text" 2>"$work/err" || true
    [ ! -s "$work/err" ] || scan_failed "a file marked binary could not be read"
fi

# find_in <outfile> <git grep args...>: exit 1 means no match, unless stderr
# reports an error (e.g. an unreadable tracked file), which fails closed.
find_in() {
    local out="$1" rc=0
    shift
    : >"$work/err"
    git grep --no-color "$@" >>"$out" 2>"$work/err" || rc=$?
    if [ "$rc" -gt 1 ] || grep -qE '^(error|fatal):' "$work/err"; then
        scan_failed "git grep exited $rc"
    fi
}

in_batches() {
    local fn="$1" file="$2" f=""
    local -a batch=()
    while IFS= read -r -d '' f; do
        batch+=(":(literal)${f#./}")
        if [ "${#batch[@]}" -eq 200 ]; then
            "$fn" "${batch[@]}"
            batch=()
        fi
    done <"$file"
    [ "${#batch[@]}" -eq 0 ] || "$fn" "${batch[@]}"
}

FOUND=0
CURRENT_PATTERN=""

scan_marked_batch() {
    find_in "$work/hits" -anzE -e "$CURRENT_PATTERN" -- "$@"
}

# scan_rule <label> <line-ere> [token-ere] [allow-exact-ere] [strip-urls] [anchored-token-ere]
scan_rule() {
    local label="$1" pattern="$2" token_re="${3-}" allow_exact="${4-}" strip_urls="${5-0}" anchored_re="${6-}"
    local line="" file="" rest="" lineno="" body="" scan_body="" bad_toks=""

    CURRENT_PATTERN="$pattern"
    : >"$work/hits"
    find_in "$work/hits" -InzE -e "$pattern" -- . "${base_excludes[@]}"
    if [ -s "$work/text" ]; then
        in_batches scan_marked_batch "$work/text"
    fi
    [ -s "$work/hits" ] || return 0

    tr '\000' '\001' <"$work/hits" >"$work/rows" 2>"$work/err" || scan_failed "tr failed"

    while IFS= read -r line; do
        [ -n "$line" ] || continue
        case "$line" in *$'\001'*) ;; *) continue ;; esac
        file="${line%%$'\001'*}"
        rest="${line#*$'\001'}"
        lineno="${rest%%$'\001'*}"
        body="${rest#*$'\001'}"
        if is_allowlisted_path "$file"; then
            continue
        fi
        case "$body" in
        *"tenant-leak: allow"*) continue ;;
        esac
        if [ -z "$allow_exact" ]; then
            printf 'LEAK[%s] %s:%s\n' "$label" "$file" "$lineno" >&2
            FOUND=1
            continue
        fi
        scan_body="$body"
        if [ "$strip_urls" = "1" ]; then
            scan_body="$(printf '%s\n' "$body" | sed -E 's|https?://[^[:space:]"'\''<>)]*||g')"
        fi
        if [ -n "$anchored_re" ]; then
            bad_toks="$(printf '%s\n' "$scan_body" | grep -oE "$anchored_re" | grep -oE "$token_re" | grep -Eiv "^(${allow_exact})$" || true)"
        else
            bad_toks="$(printf '%s\n' "$scan_body" | grep -oE "$token_re" | grep -Eiv "^(${allow_exact})$" || true)"
        fi
        if [ -n "$bad_toks" ]; then
            printf 'LEAK[%s] %s:%s\n' "$label" "$file" "$lineno" >&2
            FOUND=1
        fi
    done <"$work/rows"
}

# 1. Personal home directory paths (/Users/<name>/, /home/<name>/, C:\Users\<name>\)
# Accept start-of-line, non-word char, JSON escapes (\n, \r, \t) and compiler
# flags (-I, -L, etc.) as left boundaries; exclude placeholders and system dirs.
HOME_ANCHORED_RE='(^|[^A-Za-z0-9._-]|\\[nrt]|(^|[^A-Za-z0-9._-])-[A-Za-z])(/Users/[A-Za-z0-9._<>-]+/|/home/[A-Za-z0-9._<>-]+/|C:\\+Users\\+[A-Za-z0-9._<>-]+\\)'
HOME_TOKEN_RE='(/Users/[A-Za-z0-9._<>-]+/|/home/[A-Za-z0-9._<>-]+/|C:\\+Users\\+[A-Za-z0-9._<>-]+\\)'
HOME_ALLOW_RE='(/Users/|/home/|C:\\+Users\\+)(<user>|<name>|alice|bob|you|user|runner|x|example|example-user|ciuser|lume)(/|\\)|/home/linuxbrew/|/Users/Shared/'

scan_rule "home-path" \
    "$HOME_ANCHORED_RE" \
    "$HOME_TOKEN_RE" \
    "$HOME_ALLOW_RE" \
    1 \
    "$HOME_ANCHORED_RE"

# 2. Personal / non-noreply email addresses.
# Allow RFC 2606 example domains and reserved TLDs (.test, .example, .invalid,
# .localhost), GitHub noreply, noreply@*, localhost.localdomain, retina asset
# suffixes (@2x.png etc.), and git@<host> SSH remotes.
scan_rule "email" \
    '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' \
    '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}' \
    '(git|noreply)@[A-Za-z0-9.-]+\.[A-Za-z]{2,}|[A-Za-z0-9._%+-]+@(users\.noreply\.github\.com|example\.(com|org|net|invalid)|localhost\.localdomain|[A-Za-z0-9.-]+\.(test|example|invalid|localhost)|[0-9]+x\.(png|jpg|jpeg|webp|icns))' \
    0

# 3. Optional repo-local denylist files (tenant-denylist.txt and TENANT_DENYLIST_FILE)

# scan_path_rule <glob> <redirect>: flag each tracked file whose path matches.
scan_path_rule() {
    local glob="$1" redirect="$2" f=""
    while IFS= read -r -d '' f; do
        is_allowlisted_path "$f" && continue
        # shellcheck disable=SC2254 # reason: the allowlist glob must expand as a pattern
        case "$glob" in
        */*) case "$f" in $glob) ;; *) continue ;; esac ;;
        *) case "${f##*/}" in $glob) ;; *) continue ;; esac ;;
        esac
        printf 'LEAK[commercial-file] %s: %s\n' "$f" "${redirect:-matches path:$glob}" >&2
        FOUND=1
    done <"$work/files"
}

load_denylist() {
    local dfile="$1"
    local line="" trimmed="" glob="" redirect=""
    local -a patterns=()
    while IFS= read -r line || [ -n "$line" ]; do
        line="${line%$'\r'}"
        trimmed="$(printf '%s' "$line" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
        case "$trimmed" in
        "" | \#*) continue ;;
        path:*)
            glob="${trimmed#path:}"
            redirect=""
            case "$glob" in
            *"#"*)
                redirect="${glob#*#}"
                glob="${glob%%#*}"
                ;;
            esac
            glob="$(printf '%s' "$glob" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
            redirect="$(printf '%s' "$redirect" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
            if [ -z "$glob" ]; then
                echo "check-no-tenant-leak: empty path: glob in $dfile" >&2
                exit 1
            fi
            scan_path_rule "$glob" "$redirect"
            continue
            ;;
        esac
        patterns+=("$trimmed")
    done <"$dfile"
    if [ "${#patterns[@]}" -gt 0 ]; then
        local combined=""
        combined="$(IFS='|'; printf '%s' "${patterns[*]}")"
        scan_rule "denylist" "$combined"
    fi
}

if [ -e "$DENYLIST_FILE" ]; then
    if [ ! -f "$DENYLIST_FILE" ] || [ ! -r "$DENYLIST_FILE" ]; then
        echo "check-no-tenant-leak: $DENYLIST_FILE cannot be read" >&2
        exit 1
    fi
    load_denylist "$DENYLIST_FILE"
fi

if [ -n "${TENANT_DENYLIST_FILE-}" ]; then
    if [ ! -f "$TENANT_DENYLIST_FILE" ] || [ ! -r "$TENANT_DENYLIST_FILE" ]; then
        echo "check-no-tenant-leak: TENANT_DENYLIST_FILE ($TENANT_DENYLIST_FILE) cannot be read" >&2
        exit 1
    fi
    load_denylist "$TENANT_DENYLIST_FILE"
fi

total=0
while IFS= read -r -d '' _; do
    total=$((total + 1))
done <"$work/files"

if [ "$FOUND" -ne 0 ]; then
    echo "check-no-tenant-leak: FAILED (tenant leak detected; Fix: remove the leak, mark a false positive with 'tenant-leak: allow <reason>', or allowlist the path in .repokit/tenant-allowlist.txt)" >&2
    exit 1
fi

echo "check-no-tenant-leak: PASS ($total tracked files, 0 leaks)"
