#!/usr/bin/env bash
# check.sh - the one local command before a push (VER-01). It runs the checks
# CI runs, so a push does not wait for CI to find them. Needs bash, git and gh.
#
#   bash scripts/check.sh
#
# PR shape reads commits, so commit first. The base is the merge base with the
# default branch: origin/HEAD, else origin/main, else origin/master
# (CHECK_BASE_REF changes the ref). The title and body come from
# the open PR when gh finds one. Else the title is the subject of the newest
# commit (git log -1). CHECK_PR_TITLE and CHECK_PR_BODY override each on its
# own, for a PR you have not opened yet: CHECK_PR_BODY='Closes #12'. Add your
# build and test commands at the end of this file, the same ones CI runs.
# Exit 0 all clear, 1 a check failed, 2 no base ref.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 2

base_ref="${CHECK_BASE_REF-}"
if [ -z "$base_ref" ]; then
    base_ref="$(git symbolic-ref -q --short refs/remotes/origin/HEAD 2>/dev/null || true)"
fi
if [ -z "$base_ref" ]; then
    for b in origin/main origin/master; do
        if git rev-parse --verify -q "$b" >/dev/null 2>&1; then
            base_ref="$b"
            break
        fi
    done
fi
base_ref="${base_ref:-origin/main}"
if ! BASE_SHA="$(git merge-base "$base_ref" HEAD 2>/dev/null)"; then
    echo "check: no merge base with $base_ref. Run: git fetch origin && git remote set-head origin --auto" >&2
    exit 2
fi
HEAD_SHA="$(git rev-parse HEAD)"
export BASE_SHA HEAD_SHA

if [ -n "$(git status --porcelain 2>/dev/null)" ]; then
    echo "note  uncommitted changes are not checked: PR shape reads commits, so commit first"
fi

PR_TITLE="${CHECK_PR_TITLE-}"
PR_BODY="${CHECK_PR_BODY-}"
pr_open=0
if { [ -z "$PR_TITLE" ] || [ -z "$PR_BODY" ]; } && command -v gh >/dev/null 2>&1 && pr_view="$(gh pr view --json title,body --jq '.title + "\n" + .body' 2>/dev/null)"; then
    pr_open=1
    if [ -z "$PR_TITLE" ]; then PR_TITLE="${pr_view%%$'\n'*}"; fi
    # CHECK_PR_TITLE alone must not lose the body: the PR's real body still wins
    # over an unset CHECK_PR_BODY.
    if [ -z "$PR_BODY" ]; then PR_BODY="${pr_view#*$'\n'}"; fi
fi
if [ -z "$PR_TITLE" ]; then
    PR_TITLE="$(git log -1 --format=%s 2>/dev/null || true)"
fi
export PR_TITLE PR_BODY

fails=0
step() { # step <label> <command...>
    local label="$1"
    shift
    echo "== $label"
    if ! "$@"; then
        fails=$((fails + 1))
        echo "== $label: FAILED"
    fi
}

if [ -f scripts/check-owners.sh ]; then step "owners (CI-05)" bash scripts/check-owners.sh; fi
if [ -f scripts/secret-scan.sh ]; then step "secret scan (BLD-06)" bash scripts/secret-scan.sh; fi
if [ -f scripts/check-no-tenant-leak.sh ]; then step "tenant leak (BLD-06)" bash scripts/check-no-tenant-leak.sh; fi
if [ -f scripts/check-features-sync.sh ] && [ -f docs/FEATURES.md ]; then step "features sync" bash scripts/check-features-sync.sh; fi
shape_fails=0
shape_out=""
if [ -f scripts/pr-shape.sh ]; then
    shape_before=$fails
    echo "== PR shape (PLAN-04, VER-02 to VER-05, MRG-02, REL-01, BLD-02)"
    shape_rc=0
    shape_out="$(bash scripts/pr-shape.sh 2>&1)" || shape_rc=$?
    printf '%s\n' "$shape_out"
    if [ "$shape_rc" -ne 0 ]; then
        fails=$((fails + 1))
        echo "== PR shape (PLAN-04, VER-02 to VER-05, MRG-02, REL-01, BLD-02): FAILED"
    fi
    shape_fails=$((fails - shape_before))
fi

# Your own commands go here, the same ones CI runs. One line each, for example:
# step "tests" make test

if [ "$fails" -ne 0 ]; then
    # No PR yet and only the PR-shape checks failed: they ran on an empty
    # title and body, so the fix is to pass them inline on the first push.
    # That holds only when every FAIL is a missing-body check (VER-02 proof,
    # PLAN-04 board, REL-01 changelog); a bad title, a dash, a shellcheck or
    # mirror finding, or an incomplete proof is a real problem, not a
    # first-push one.
    body_only=0
    if [ "$shape_fails" -gt 0 ]; then
        body_only=1
        saw_fail=0
        while IFS= read -r line; do
            case "$line" in
            "FAIL  proof (VER-02)"* | "FAIL  board (PLAN-04)"* | "FAIL  changelog (REL-01)"*)
                saw_fail=1 ;;
            "FAIL  "*)
                body_only=0 ;;
            esac
        done <<EOF
$shape_out
EOF
        [ "$saw_fail" -eq 1 ] || body_only=0
    fi
    if [ "$pr_open" -eq 0 ] && [ -z "${CHECK_PR_BODY-}" ] && [ "$shape_fails" -eq "$fails" ] && [ "$body_only" -eq 1 ]; then
        cur="$(git branch --show-current 2>/dev/null || true)"
        echo "check: only the PR-shape checks failed and no PR is open on this branch yet,"
        echo "       so the checks that read the PR title or body ran on an empty one."
        echo "       Pass the body inline on the first push:"
        printf '       CHECK_PR_BODY=$'"'"'no-proof: <reason, 10+ characters>\\nno-board-row: <reason, 10+ characters>'"'"' git push -u origin %s\n' "${cur:-<branch>}"
    fi
    echo "check: $fails failed"
    exit 1
fi
echo "check: all clear"
