#!/usr/bin/env bash
# pr-shape.sh - check the shape of one pull request. Runs in CI (job pr-shape)
# and by hand.
#
#   PR_TITLE='feat(x): y' PR_BODY='...' BASE_SHA=<sha> HEAD_SHA=<sha> bash scripts/pr-shape.sh
#
# Checks, each with a reason and a fix (rule IDs are in AGENTS.md):
#   1. title      MRG-02   conventional commit subject, 72 characters or less
#   2. proof      VER-02   a behavior path changed, so the PR adds or changes a
#                 VER-03   proof file under docs/verification/ (not README.md)
#                 VER-05   that holds an `Exit:` line, an `Output:` line followed
#                          by a non-empty line, a line that starts `Verdict: RED`
#                          and the words "negative control". Or the body has a
#                          line `no-proof: <reason of 10+ characters>`, for a
#                          change with no behavior effect. A `no-proof:` line
#                          whose reason is shorter fails (VER-05)
#   3. board      PLAN-04  a behavior path changed, so one of: _meta/BACKLOG.md
#                          changes; the body has a line `Closes #<n>` (also
#                          Fixes, Resolves); or the body has a line
#                          `no-board-row: <reason of 10+ characters>`
#   4. dashes              no em dash or en dash in added lines
#   5. shellcheck          severity warning on changed shell scripts
#   6. evidence   VER-04   the body links no file on an evidence branch
#   7. changelog  REL-01   kit.toml ([repo], or legacy repokit.toml) at BASE_SHA
#                          lists product_paths; a PR that changes one adds a
#                          tagged entry under ## [Unreleased] in CHANGELOG.md
#                          (`- tag: text`), or the body has a line
#                          `no-changelog: <reason, 10+ characters>`. No
#                          product_paths: no check
#   8. mirror     BLD-02   when AGENTS.md or docs/team/TEAM-WORKFLOW.md changes,
#                          both cite the same set of rule IDs
# Behavior path: any changed file that is not documentation. A doc is *.md,
# *.txt, *.markdown, or a file under docs/ with a document or image extension.
# The diff is BASE_SHA...HEAD_SHA. Without shellcheck on PATH that check is
# skipped with a note. Exit 1 on any failure, 2 on bad usage.
set -uo pipefail

title="${PR_TITLE-}"
body="${PR_BODY-}"
if [ -z "${BASE_SHA-}" ] || [ -z "${HEAD_SHA-}" ]; then
    echo "pr-shape: set BASE_SHA and HEAD_SHA (and PR_TITLE, PR_BODY)" >&2
    exit 2
fi

if ! name_status="$(git diff --name-status -M "$BASE_SHA...$HEAD_SHA" 2>&1)"; then
    echo "pr-shape: git diff $BASE_SHA...$HEAD_SHA failed: $name_status" >&2
    exit 2
fi

fails=0
ok() { printf 'ok    %s\n' "$1"; }
note() { printf 'note  %s\n' "$1"; }
fail() { # fail <reason> <fix>
    printf 'FAIL  %s\n      fix: %s\n' "$1" "$2"
    fails=$((fails + 1))
}

# nondoc_paths: stdin paths minus the documentation.
nondoc_paths() {
    awk '$0 ~ /\.(md|txt|markdown)$/ { next }
        $0 ~ /(^|\/)docs\// && $0 ~ /\.(rst|adoc|png|jpe?g|gif|webp|pdf|csv)$/ { next }
        $0 ~ /^docs\// && $0 ~ /\.(html?|svg)$/ { next }
        { print }'
}

# marker_reason <marker> prints the reason of the first `<marker> <reason>`
# body line whose reason is 10+ characters, else nothing.
marker_reason() {
    local line reason
    while IFS= read -r line; do
        line="${line%$'\r'}"
        case "$line" in
        "$1"*)
            reason="${line#"$1"}"
            reason="${reason#"${reason%%[![:space:]]*}"}"
            if [ "${#reason}" -ge 10 ]; then
                printf '%s' "$reason"
                return 0
            fi
            ;;
        esac
    done <<EOF
$body
EOF
    return 0
}

# marker_short <marker> prints "x" and the reason of the first `<marker> <reason>`
# body line whose reason is under 10 characters (a marker that carries no
# reason), so an empty reason still prints something.
marker_short() {
    local line reason
    while IFS= read -r line; do
        line="${line%$'\r'}"
        case "$line" in
        "$1"*)
            reason="${line#"$1"}"
            reason="${reason#"${reason%%[![:space:]]*}"}"
            if [ "${#reason}" -lt 10 ]; then
                printf 'x%s' "$reason"
                return 0
            fi
            ;;
        esac
    done <<EOF
$body
EOF
    return 0
}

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

behavior=0 board=0 changelog=0 product=0
all_paths="" proof_files="" shell_files=""
cfg_name=""
cfg_toml=""
cfg_invalid=""
cfg_hint=""
need_legacy=0
if git cat-file -e "$BASE_SHA:kit.toml" 2>/dev/null; then
    if cfg_toml="$(git show "$BASE_SHA:kit.toml" 2>/dev/null)"; then
        kit_state="$(printf '%s\n' "$cfg_toml" | kit_toml_state)"
        case "$kit_state" in
        repo) cfg_name="kit.toml" ;;
        foreign)
            cfg_toml=""
            need_legacy=1
            ;;
        *)
            cfg_invalid="kit.toml"
            cfg_hint=" (put every repokit key under [repo], with no unknown key)"
            cfg_toml=""
            ;;
        esac
    else
        cfg_invalid="kit.toml"
    fi
else
    need_legacy=1
fi
if [ "$need_legacy" -eq 1 ] && git cat-file -e "$BASE_SHA:repokit.toml" 2>/dev/null; then
    if cfg_toml="$(git show "$BASE_SHA:repokit.toml" 2>/dev/null)"; then
        cfg_name="repokit.toml"
        if git cat-file -e "$BASE_SHA:kit.toml" 2>/dev/null; then
            note "kit.toml has no [repo] table, so the settings come from repokit.toml" >&2
        fi
    else
        cfg_invalid="repokit.toml"
    fi
fi
product_paths=""
if [ -n "$cfg_toml" ]; then
    if ! product_paths="$(printf '%s\n' "$cfg_toml" | toml_list product_paths)"; then
        cfg_invalid="$cfg_name"
        cfg_hint=" ($(toml_fix product_paths))"
        product_paths=""
    fi
fi
while IFS=$'\t' read -r status p1 p2; do
    [ -n "$status" ] || continue
    path="${p2:-$p1}"
    all_paths="${all_paths}${p1}
${path}
"
    while IFS= read -r pp; do
        [ -n "$pp" ] || continue
        case "$p1" in "$pp"*) product=1 ;; esac
        case "$path" in "$pp"*) product=1 ;; esac
    done <<EOF
$product_paths
EOF
    case "$status" in D*) continue ;; esac
    case "$path" in
    docs/verification/README.md | docs/verification/*/README.md) ;;
    docs/verification/*.md) proof_files="${proof_files}${path}
" ;;
    _meta/BACKLOG.md) board=1 ;;
    CHANGELOG.md) changelog=1 ;;
    esac
    first="$(git show "$HEAD_SHA:$path" 2>/dev/null | sed -n 1p)"
    if printf '%s' "$first" | grep -Eq '^#![[:space:]]*([^ ]*/)?(env +)?(ba)?sh([[:space:]]|$)'; then
        shell_files="${shell_files}${path}
"
    fi
done <<EOF
$name_status
EOF
if [ -n "$(printf '%s' "$all_paths" | nondoc_paths)" ]; then behavior=1; fi

# 1. title (MRG-02)
title_re='^(feat|fix|refactor|docs|test|chore|ci|build|perf)(\([a-z0-9._/-]+\))?: .+'
if [[ "$title" =~ $title_re ]] && [ "${#title}" -le 72 ]; then
    ok "title is a conventional commit subject"
else
    fail "title (MRG-02): \"$title\" is not type(scope): subject with a known type and 72 characters or less (${#title} now)" \
        "rename the PR, for example: gh pr edit <number> --title 'fix(scripts): short subject'"
fi

# 2. proof (VER-02, VER-03). The file is read from HEAD_SHA.
proof_missing() { # proof_missing <path>: one missing part per line, nothing when complete
    local text
    text="$(git show "$HEAD_SHA:$1" 2>/dev/null | tr -d '\r')"
    printf '%s\n' "$text" | grep -Eq '^[[:space:]]*Exit:' ||
        echo 'an "Exit:" line (the real exit code of a command)'
    printf '%s\n' "$text" | awk '
        prev && /[^[:space:]]/ { found = 1 }
        { prev = ($0 ~ /^[[:space:]]*Output:/) }
        END { exit !found }' ||
        echo 'an "Output:" line followed by a non-empty line (the pasted output)'
    printf '%s\n' "$text" | grep -Eq '^[[:space:]]*Verdict: RED' ||
        echo 'a line that starts "Verdict: RED" (the end of the negative control block)'
    printf '%s\n' "$text" | grep -Eiq 'negative control' ||
        echo 'the words "negative control"'
}
noproof_reason="$(marker_reason 'no-proof:')"
noproof_short="$(marker_short 'no-proof:')"
proof_howto="how to write one: docs/verification/README.md"
if [ -n "$noproof_short" ] && [ -z "$noproof_reason" ]; then
    noproof_short="${noproof_short#x}"
    fail "no-proof (VER-05): the reason \"$noproof_short\" has ${#noproof_short} characters and needs 10 or more" \
        "write the real reason on the line: no-proof: <what changed and why it has no behavior effect, 10+ characters>. A change that does have a behavior effect adds docs/verification/<slug>.md instead"
elif [ "$behavior" -eq 0 ]; then
    ok "proof: no behavior path changed"
elif [ -n "$noproof_reason" ]; then
    ok "proof: skipped by the body line no-proof: $noproof_reason"
elif [ -z "$proof_files" ]; then
    fail "proof (VER-02): a behavior path changed and the PR adds or changes no proof file (docs/verification/<slug>.md, not README.md)" \
        "add docs/verification/<slug>.md with Command/Exit/Output/Verdict blocks and a negative control that ends \`Verdict: RED, as expected\`; $proof_howto. A change with no behavior effect puts \`no-proof: <reason, 10+ characters>\` in the PR body"
else
    proof_ok=0
    proof_good=""
    proof_report=""
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        miss="$(proof_missing "$f")"
        if [ -z "$miss" ]; then
            proof_ok=1
            proof_good="$f"
            break
        fi
        proof_report="${proof_report}      $f lacks:
$(printf '%s\n' "$miss" | sed 's/^/        - /')
"
    done <<EOF
$proof_files
EOF
    if [ "$proof_ok" -eq 1 ]; then
        ok "proof: $proof_good has Exit, Output, Verdict: RED and a negative control"
    else
        fail "proof (VER-03): no proof file in this PR holds the blocks CI looks for" \
            "complete one of these files; $proof_howto. Missing:"
        printf '%s' "$proof_report"
    fi
fi

# 3. board link (PLAN-04)
nobrd_reason="$(marker_reason 'no-board-row:')"
closes=0
if grep -Eiq '^(closes|fixes|resolves) #[0-9]+' <<<"$body"; then closes=1; fi
if [ "$behavior" -eq 0 ]; then
    ok "board: no behavior path changed"
elif [ "$board" -eq 1 ]; then
    ok "board: _meta/BACKLOG.md changed"
elif [ "$closes" -eq 1 ]; then
    ok "board: body has a Closes #<n> line"
elif [ -n "$nobrd_reason" ]; then
    ok "board: no-board-row line with a reason"
else
    fail "board (PLAN-04): a behavior path changed, _meta/BACKLOG.md did not, and the body has no issue link" \
        "do one of: change the row in _meta/BACKLOG.md; add a body line Closes #<n> for the issue that holds the work; add a body line no-board-row: <reason, 10+ characters>"
fi

# 4. dashes in added lines (binary files have no added lines in the diff)
em="$(printf '\342\200\224')"
en="$(printf '\342\200\223')"
dashes="$(git diff -U0 --no-color --no-ext-diff "$BASE_SHA...$HEAD_SHA" 2>/dev/null |
    env LC_ALL=C awk -v em="$em" -v en="$en" '
        /^diff --git / { hdr = 1; next }
        hdr && /^\+\+\+ / { f = substr($0, 7); hdr = 0; next }
        /^\+/ { if (index($0, em) || index($0, en)) print "      " f ": " substr($0, 2, 80) }')"
if [ -z "$dashes" ]; then
    ok "dashes: none in added lines"
else
    fail "dashes: an em dash or en dash in added lines (the rule is no dashes of either kind)" \
        "replace each with a comma, colon, semicolon, parentheses or a new sentence; lines:"
    printf '%s\n' "$dashes" | sed -n 1,10p
fi

# 5. shellcheck on changed shell scripts, read from HEAD_SHA, not the checkout
if [ -z "$shell_files" ]; then
    ok "shellcheck: no shell script changed"
elif ! command -v shellcheck >/dev/null 2>&1; then
    note "shellcheck: skipped, shellcheck is not installed on this machine"
else
    work="$(mktemp -d "${TMPDIR:-/tmp}/pr-shape.XXXXXX")"
    # --norc: a .shellcheckrc from the PR must not steer shellcheck (for
    # example external-sources to read runner files). Older shellcheck lacks it.
    norc=""
    if shellcheck --help 2>&1 | grep -q -- '--norc'; then norc="--norc"; fi
    findings=""
    count=0
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        count=$((count + 1))
        mkdir -p "$work/$(dirname "$f")"
        git show "$HEAD_SHA:$f" >"$work/$f" 2>/dev/null
        if ! out="$(cd "$work" && shellcheck ${norc:+"$norc"} -S warning -- "$f" 2>&1)"; then
            findings="${findings}${out}
"
        fi
    done <<EOF
$shell_files
EOF
    if [ -z "$findings" ]; then
        ok "shellcheck: $count shell script(s) clean at severity warning"
    else
        fail "shellcheck: findings at severity warning in a changed shell script" \
            "run shellcheck -S warning <file> and fix each finding; findings:"
        printf '%s' "$findings" | sed -n 1,30p | sed 's/^/      /'
    fi
fi

# 6. evidence stays in the PR (VER-04). A link into an evidence branch fails the
# PR: a blob, tree or raw URL on a branch named pr-evidence or evidence/..., or
# on any ref with a pr-<n>/ top folder.
evidence_urls="$(printf '%s\n' "$body" |
    { grep -oE "https?://[^])\"'<> [:space:]]+" || true; } |
    { grep -E '/(blob|tree|raw|blame|commits)/(pr-evidence|evidence/)|/(blob|tree|raw)/[^/]+/pr-[0-9]+/|^https?://raw\.githubusercontent\.com/[^/]+/[^/]+/[^/]+/pr-[0-9]+/' || true; } |
    sort -u)"
if [ -z "$evidence_urls" ]; then
    ok "evidence: the body links no evidence branch"
else
    fail "evidence (VER-04): the body links a file on an evidence branch (pr-evidence, evidence/..., or a pr-<n>/ folder); nothing goes to a side branch" \
        "commit the image under docs/verification/<slug>/ in this PR and link it by the head sha: https://github.com/<owner>/<repo>/blob/$HEAD_SHA/docs/verification/<slug>/<file>.png?raw=true . Links:"
    printf '%s\n' "$evidence_urls" | sed -n 1,10p | sed 's/^/      /'
fi

# 7. product code changes carry a tagged changelog line (REL-01). Product code
# is a path under product_paths in kit.toml ([repo], or legacy repokit.toml),
# read at BASE_SHA so a PR cannot switch the check off for itself. The tag
# check reads the new-side line numbers of the CHANGELOG.md diff, so only lines
# this PR adds count.
nochangelog_reason="$(marker_reason 'no-changelog:')"
tag_re='^[-*] [a-z][a-z0-9-]*: '
if [ -n "$cfg_invalid" ]; then
    fail "changelog (REL-01): $cfg_invalid at the base commit is malformed or unreadable, so product_paths is unknown" \
        "fix $cfg_invalid on the base branch$cfg_hint, then re-run pr-shape"
elif [ -z "$product_paths" ]; then
    ok "changelog: ${cfg_name:-kit.toml} lists no product_paths, so the check is off"
elif [ "$product" -eq 0 ]; then
    ok "changelog: no product path changed"
elif [ -n "$nochangelog_reason" ]; then
    ok "changelog: skipped by the body line no-changelog: $nochangelog_reason"
elif [ "$changelog" -eq 0 ]; then
    fail "changelog (REL-01): a product path changed (product_paths in $cfg_name) and CHANGELOG.md did not" \
        "add a line under ## [Unreleased] in CHANGELOG.md that starts with a tag, for example: - app: what changed for a user. Or add a body line no-changelog: <reason, 10+ characters>"
else
    added_nums="$(git diff -U0 --no-color --no-ext-diff "$BASE_SHA...$HEAD_SHA" -- CHANGELOG.md 2>/dev/null |
        awk '/^@@ / { s = $3; sub(/^\+/, "", s); n = split(s, p, ","); first = p[1] + 0; cnt = (n > 1 ? p[2] + 0 : 1); for (i = 0; i < cnt; i++) print first + i }' | tr '\n' ',')"
    entries="$(git show "$HEAD_SHA:CHANGELOG.md" 2>/dev/null |
        awk -v nums="$added_nums" '
            BEGIN { n = split(nums, a, ","); for (i = 1; i <= n; i++) if (a[i] != "") add[a[i]] = 1 }
            /^## / { unrel = ($0 ~ /^## \[Unreleased\]/); next }
            unrel && (NR in add) && /^[-*] / { print NR "\t" $0 }')"
    untagged="$(printf '%s\n' "$entries" | awk -F'\t' -v re="$tag_re" 'NF >= 2 && $2 !~ re { print "      line " $1 ": " substr($2, 1, 80) }')"
    if [ -z "$entries" ]; then
        fail "changelog (REL-01): CHANGELOG.md changed but adds no entry under ## [Unreleased]" \
            "add a line under ## [Unreleased] that starts with a tag, for example: - app: what changed for a user"
    elif [ -z "$untagged" ]; then
        ok "changelog: CHANGELOG.md adds tagged Unreleased entries"
    else
        fail "changelog (REL-01): an entry added under ## [Unreleased] does not start with a tag" \
            "start each added entry with a lowercase tag and a colon, for example: - app: ...; lines:"
        printf '%s\n' "$untagged" | sed -n 1,10p
    fi
fi

# 8. rule mirror (BLD-02): AGENTS.md and docs/team/TEAM-WORKFLOW.md cite the
# same rule IDs. It runs when either file changes in the PR.
touched() { printf '%s' "$all_paths" | grep -Fxq -- "$1"; }
if touched AGENTS.md || touched docs/team/TEAM-WORKFLOW.md; then
    rule_ids() { git show "$HEAD_SHA:$1" 2>/dev/null | { grep -oE '(IDEA|DSN|PLAN|BLD|VER|MRG|CI|REL|OPS)-[0-9]{2}' || true; } | sort -u; }
    if ! git cat-file -e "$HEAD_SHA:AGENTS.md" 2>/dev/null; then
        note "mirror: AGENTS.md is not in this PR's head, so there is nothing to mirror"
    elif ! git cat-file -e "$HEAD_SHA:docs/team/TEAM-WORKFLOW.md" 2>/dev/null; then
        fail "mirror (BLD-02): docs/team/TEAM-WORKFLOW.md does not exist" \
            "add docs/team/TEAM-WORKFLOW.md: the reasons behind each rule, citing the same rule IDs as AGENTS.md"
    else
        only_agents="$(comm -23 <(rule_ids AGENTS.md) <(rule_ids docs/team/TEAM-WORKFLOW.md) | tr '\n' ' ')"
        only_workflow="$(comm -13 <(rule_ids AGENTS.md) <(rule_ids docs/team/TEAM-WORKFLOW.md) | tr '\n' ' ')"
        if [ -z "$only_agents$only_workflow" ]; then
            ok "mirror: AGENTS.md and TEAM-WORKFLOW.md cite the same rule IDs"
        else
            fail "mirror (BLD-02): AGENTS.md and docs/team/TEAM-WORKFLOW.md cite different rule IDs. Only in AGENTS.md: ${only_agents:-none}. Only in TEAM-WORKFLOW.md: ${only_workflow:-none}" \
                "give each ID that is only in AGENTS.md a row in TEAM-WORKFLOW.md (the reason for the rule), and drop or add the ID that is only in TEAM-WORKFLOW.md"
        fi
    fi
else
    ok "mirror: neither AGENTS.md nor TEAM-WORKFLOW.md changed"
fi

echo "pr-shape: $fails failed"
[ "$fails" -eq 0 ]
