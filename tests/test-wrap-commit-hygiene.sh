#!/usr/bin/env bash
# test-wrap-commit-hygiene.sh -- commit-message hygiene enforcement in lib/wrap/:
# strips AI Co-Authored-By: trailers before squash-merging (preserving human
# Co-Authored-By: lines and trimming trailing blank lines), always passes
# explicit cleaned --subject and --body to gh pr merge --squash, and fails
# closed on internal orchestration tokens in PR merge titles/scopes.
# modules under test: lib/wrap/wrap-common.sh lib/wrap/wrap-merge.sh lib/wrap/wrap-land.sh
# Every temp dir this suite makes lives under one root, removed on exit (a suite that forgot its own cleanup left them in the host temp dir).
TEST_TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/kit-suite.XXXXXX")" || exit 1
trap 'rm -rf "${TEST_TMP_ROOT:?}"' EXIT
export TMPDIR="$TEST_TMP_ROOT"
KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=lib/wrap-stub.sh
source "$KIT_DIR/tests/lib/wrap-stub.sh"

# Source wrap-common.sh directly for unit tests of the pure helpers.
# shellcheck disable=SC2034
SELF_DIR="$KIT_DIR/lib/wrap"
# shellcheck source=../lib/wrap/wrap-common.sh
source "$KIT_DIR/lib/wrap/wrap-common.sh"

chk_eq() {
  local label="$1" got="$2" want="$3"
  if [ "$got" = "$want" ]; then chk "$label" 0; else chk "$label" 1; fi
}

chk_nz() {
  local label="$1" rc="$2"
  if [ "$rc" -ne 0 ]; then chk "$label" 0; else chk "$label" 1; fi
}

echo "--- strip_ai_coauthors: removes every AI/bot Co-Authored-By pattern (case-insensitive)"
ai_body=$'Add per-repo routing overrides.\n\nCo-Authored-By: Claude <noreply@anthropic.com>\nCo-Authored-By: Claude Opus 4.6 <claude@anthropic.com>\nco-authored-by: devin-ai-integration[bot] <158243242+devin-ai-integration[bot]@users.noreply.github.com>\nCO-AUTHORED-BY: Devin <bot@cognition.ai>\nCo-Authored-By: Devin Bot <eng@devin.ai>\nCo-Authored-By: Codex <codex@openai.com>\nCo-Authored-By: OpenAI Assistant <bot@openai.com>\nCo-Authored-By: Gemini <gemini@google.com>\nCo-Authored-By: Antigravity <noreply@google.com>\nCo-Authored-By: gemini-code-assist[bot] <176961590+gemini-code-assist[bot]@users.noreply.github.com>\nCo-Authored-By: GitHub Copilot <copilot@github.com>\nCo-Authored-By: copilot-swe-agent[bot] <198982749+copilot-swe-agent[bot]@users.noreply.github.com>\nCo-Authored-By: Cursor <cursoragent@cursor.com>\nCo-Authored-By: Cursor Agent <noreply@cursor.sh>\nCo-Authored-By: aider <aider@aider.chat>\n\n'
stripped="$(printf '%s' "$ai_body" | _wrap_strip_ai_coauthors)"
chk_eq "strip_ai: keeps body text and trims trailing blank lines" \
  "$stripped" "Add per-repo routing overrides."
chk_no "strip_ai: no Co-Authored-By remains" "$stripped" "Co-Authored-By"
chk_no "strip_ai: no co-authored-by remains" "$stripped" "co-authored-by"

echo "--- strip_ai_coauthors: preserves human Co-Authored-By lines (standalone, named Claude/Devin/Gemini, and mixed)"
human_only=$'Summary line.\n\nDetails paragraph.\n\nCo-Authored-By: Jane Doe <jane@example.com>\nCo-Authored-By: Han Ngo <han@d.foundation>\nCo-Authored-By: John Raider <john@example.com>\nCo-Authored-By: Claude Monet <claude@example.com>\nCo-Authored-By: Devin Smith <devin@company.com>\nCo-Authored-By: Gemini Nguyen <gemini@d.foundation>'
stripped_human="$(printf '%s\n' "$human_only" | _wrap_strip_ai_coauthors)"
chk_eq "strip_human: standalone human trailers (incl Claude/Devin/Gemini) preserved verbatim" \
  "$stripped_human" "$human_only"

mixed_body=$'Summary line.\n\nDetails paragraph.\n\nCo-Authored-By: Jane Doe <jane@example.com>\nCo-Authored-By: Claude <noreply@anthropic.com>\nCo-Authored-By: Claude Monet <claude@example.com>\nCo-Authored-By: Devin Smith <devin@company.com>\nCo-Authored-By: devin-ai-integration[bot] <158243242+devin-ai-integration[bot]@users.noreply.github.com>\nCo-Authored-By: Gemini Nguyen <gemini@d.foundation>\nCo-Authored-By: Gemini <gemini@google.com>\nCo-Authored-By: Han Ngo <han@d.foundation>\nCo-Authored-By: copilot-swe-agent[bot] <copilot@github.com>\n\n'
expected_mixed=$'Summary line.\n\nDetails paragraph.\n\nCo-Authored-By: Jane Doe <jane@example.com>\nCo-Authored-By: Claude Monet <claude@example.com>\nCo-Authored-By: Devin Smith <devin@company.com>\nCo-Authored-By: Gemini Nguyen <gemini@d.foundation>\nCo-Authored-By: Han Ngo <han@d.foundation>'
stripped_mixed="$(printf '%s' "$mixed_body" | _wrap_strip_ai_coauthors)"
chk_eq "strip_mixed: keeps human trailers (incl Claude/Devin/Gemini) and strips AI trailers cleanly" \
  "$stripped_mixed" "$expected_mixed"

only_ai=$'Co-Authored-By: Claude <noreply@anthropic.com>\n\n'
stripped_only_ai="$(printf '%s' "$only_ai" | _wrap_strip_ai_coauthors)"
chk_eq "strip_only_ai: body with only AI trailers becomes empty" \
  "$stripped_only_ai" ""

echo "--- validate_merge_title: rejects empty/whitespace titles (fail closed)"
for empty_t in "" "   "; do
  err="$(_wrap_validate_merge_title "$empty_t" 2>&1)"; rc=$?
  chk_nz "reject_empty_title: rejects '${empty_t}'" "$rc"
  chk_has "reject_empty_title: explains empty/unreadable title for '${empty_t}'" "$err" \
    "PR title is empty or unreadable"
done

echo "--- validate_merge_title: rejects offending orchestration tokens (fail closed)"
bad_titles=(
  "feat(v07): wave 7a routing"
  "feat(wave6d): v0.6 desktop UI"
  "docs(design): Phase 0 architecture"
  "fix(hub): wave 6b fix"
  "chore(w5a): ledger"
  "feat(hub): w5a ledger"
  "docs(design): p0 draft"
  "feat(hub): v07 routing"
  "feat(hub): v0.6 metrics"
  "feat(wrap): wave1 cleanup"
  "feat(wrap): wave 1 cleanup"
  "feat(wrap): wave-5b integration"
  "feat(w6d): panel"
  "feat(wave7a): routing"
  "chore(phase0): bootstrap"
  "feat(p0): bootstrap"
  "docs: phase-1 design"
  "docs: phase2 notes"
  "feat(core): ship v0.7.0"
  "feat(core): bump v2.4.0"
  "FEAT(W5A): UPPERCASE TOKEN"
)
for t in "${bad_titles[@]}"; do
  err="$(_wrap_validate_merge_title "$t" 2>&1)"; rc=$?
  chk_nz "reject_title: rejects '$t'" "$rc"
  chk_has "reject_title: shows valid example for '$t'" "$err" \
    "feat(routing,otel): add per-repo routing overrides and OTLP export"
done

echo "--- validate_merge_title: accepts legitimate release commits and clean domain titles"
good_titles=(
  "chore(release): v2.4.0"
  "chore(release): bump to v0.6.0"
  "release: v1.0.0"
  "chore(release): prepare next cut"
  "feat(routing,otel): add per-repo routing overrides and OTLP export"
  "fix(wrap): strip AI co-author trailers on squash merge"
  "chore(ci): bump node v20"
  "chore(ci): upgrade node v18"
  "feat(audio): waveform renderer"
  "fix(physics): phase-shift calculation"
  "feat(rollout): phased rollout"
)
for t in "${good_titles[@]}"; do
  err="$(_wrap_validate_merge_title "$t" 2>&1)"; rc=$?
  chk_eq "accept_title: accepts '$t'" "$rc" "0"
done

echo "--- wrap merge --apply: passes cleaned --subject and --body with zero AI trailers"
build_remote hymerge main
M_BARE="$TMPD/bare-hymerge"
make_clone hymerge hymerge main main
M_CLONE="$TMPD/clone-hymerge"
git -C "$M_CLONE" checkout -q -b feat/hygiene-merge
echo "hygiene" > "$M_CLONE/hygiene.txt"
git -C "$M_CLONE" add hygiene.txt
git -C "$M_CLONE" commit -qm "feat(wrap): clean merge body"
git -C "$M_CLONE" push -q origin feat/hygiene-merge
M_OID="$(git -C "$M_CLONE" rev-parse HEAD)"
git -C "$M_CLONE" checkout -q main

PR_BODY_JSON="$(jq -Rs . <<'EOF'
Implement per-repo routing overrides.

Co-Authored-By: Han Ngo <han@d.foundation>
Co-Authored-By: Claude <noreply@anthropic.com>
Co-Authored-By: devin-ai-integration[bot] <devin@cognition.ai>

EOF
)"
M_TITLE="feat(routing,otel): add per-repo routing overrides and OTLP export"
M_OPEN="[{\"number\":91,\"title\":\"${M_TITLE}\",\"headRefName\":\"feat/hygiene-merge\"}]"
M_PR="{\"number\":91,\"title\":\"${M_TITLE}\",\"body\":${PR_BODY_JSON},\"headRefName\":\"feat/hygiene-merge\",\"headRefOid\":\"${M_OID}\",\"baseRefName\":\"main\",\"mergeable\":\"MERGEABLE\",\"mergeStateStatus\":\"CLEAN\",\"reviewDecision\":\"APPROVED\",\"statusCheckRollup\":[{\"conclusion\":\"SUCCESS\"}]}"

QUOTED_LOG="$TMPD/merge-quoted.log"
: > "$GH_STUB_CALLS"; : > "$QUOTED_LOG"; rm -f "$GH_STUB_CALLS".*
out="$(GH_STUB_CALLS_QUOTED="$QUOTED_LOG" GH_STUB_OPEN_PRS="$M_OPEN" GH_STUB_PR_91="$M_PR" \
  GH_STUB_LAND_REPO="$M_CLONE" GH_STUB_LAND_REMOTE="$M_BARE" GH_STUB_LAND_BRANCH=feat/hygiene-merge GH_STUB_LAND_DEF=main \
  "$WRAP" merge --apply --no-pull "$M_CLONE" 2>&1)"; rc=$?
chk_eq "merge_clean: exits 0" "$rc" "0"
chk_eq "merge_clean: called pr merge once" "$(grep -c '^pr merge 91 ' "$GH_STUB_CALLS")" "1"
merge_qlog="$(cat "$QUOTED_LOG")"
chk_has "merge_clean: passed explicit --subject" "$merge_qlog" "<--subject><${M_TITLE}>"
chk_has "merge_clean: passed explicit --body" "$merge_qlog" "<--body><Implement per-repo routing overrides."
chk_has "merge_clean: preserved human Co-Authored-By" "$merge_qlog" "Co-Authored-By: Han Ngo <han@d.foundation>"
chk_no "merge_clean: stripped Claude Co-Authored-By" "$merge_qlog" "noreply@anthropic.com"
chk_no "merge_clean: stripped Devin Co-Authored-By" "$merge_qlog" "cognition.ai"

echo "--- wrap merge --apply: aborts BEFORE calling gh pr merge on offending title"
BAD_TITLE="feat(v07): wave 7a routing"
BAD_OPEN="[{\"number\":92,\"title\":\"${BAD_TITLE}\",\"headRefName\":\"feat/hygiene-merge\"}]"
BAD_PR="{\"number\":92,\"title\":\"${BAD_TITLE}\",\"body\":\"clean body\",\"headRefName\":\"feat/hygiene-merge\",\"headRefOid\":\"${M_OID}\",\"baseRefName\":\"main\",\"mergeable\":\"MERGEABLE\",\"mergeStateStatus\":\"CLEAN\",\"reviewDecision\":\"APPROVED\",\"statusCheckRollup\":[{\"conclusion\":\"SUCCESS\"}]}"
: > "$GH_STUB_CALLS"; rm -f "$GH_STUB_CALLS".*
out="$(GH_STUB_OPEN_PRS="$BAD_OPEN" GH_STUB_PR_92="$BAD_PR" \
  "$WRAP" merge --apply --no-pull "$M_CLONE" 2>&1)"; rc=$?
chk_nz "merge_bad_title: exits non-zero" "$rc"
chk_has "merge_bad_title: prints hygiene refusal reason" "$out" "PR title contains internal orchestration token"
chk_eq "merge_bad_title: aborts BEFORE calling gh pr merge" "$(grep -c '^pr merge' "$GH_STUB_CALLS")" "0"

echo "--- wrap land: strips AI trailers and aborts before gh pr merge on offending title"
build_land hy1
HY1_WT="$(cd "$TMPD/ld-repo-hy1/wt" && pwd -P)"
HY1_BARE="$TMPD/ld-bare-hy1"
cat > "$TMPD/hy1-body.md" <<'EOF'
Clean PR description.

Co-Authored-By: Jane Doe <jane@example.com>
Co-Authored-By: Cursor <cursoragent@cursor.com>
Co-Authored-By: aider <aider@aider.chat>
EOF
: > "$GH_STUB_CALLS"; : > "$QUOTED_LOG"; rm -f "$GH_STUB_CALLS".*
out="$(GH_STUB_CALLS_QUOTED="$QUOTED_LOG" GH_STUB_OPEN_PRS='[]' GH_STUB_CREATE_NUM=95 \
  GH_STUB_LAND_REPO="$HY1_WT" GH_STUB_LAND_REMOTE="$HY1_BARE" GH_STUB_LAND_BRANCH=feat/land GH_STUB_LAND_DEF=main \
  "$WRAP" land "$HY1_WT" --no-pull --title "fix(wrap): strip AI co-author trailers on squash merge" --body-file "$TMPD/hy1-body.md" 2>&1)"; rc=$?
chk_eq "land_clean: exits 0" "$rc" "0"
land_qlog="$(cat "$QUOTED_LOG")"
chk_has "land_clean: passed explicit --subject" "$land_qlog" "<--subject><fix(wrap): strip AI co-author trailers on squash merge>"
chk_has "land_clean: preserved human Co-Authored-By" "$land_qlog" "Co-Authored-By: Jane Doe <jane@example.com>"
chk_no "land_clean: stripped Cursor Co-Authored-By" "$land_qlog" "cursor.com"
chk_no "land_clean: stripped aider Co-Authored-By" "$land_qlog" "aider.chat"

build_land hy2
HY2_WT="$(cd "$TMPD/ld-repo-hy2/wt" && pwd -P)"
: > "$GH_STUB_CALLS"; rm -f "$GH_STUB_CALLS".*
out="$(GH_STUB_OPEN_PRS='[]' GH_STUB_CREATE_NUM=96 \
  "$WRAP" land "$HY2_WT" --no-pull --title "feat(wave6d): v0.6 desktop UI" --body-file "$TMPD/hy1-body.md" 2>&1)"; rc=$?
chk_nz "land_bad_title: exits non-zero" "$rc"
chk_has "land_bad_title: prints hygiene refusal reason" "$out" "PR title contains internal orchestration token"
chk_eq "land_bad_title: aborts BEFORE calling gh pr merge" "$(grep -c '^pr merge' "$GH_STUB_CALLS")" "0"

echo "--- _gh_merge_retry direct fallback: reads title/body via gh pr view when omitted"
: > "$GH_STUB_CALLS"; : > "$QUOTED_LOG"; rm -f "$GH_STUB_CALLS".*
GH_STUB_CALLS_QUOTED="$QUOTED_LOG" GH_STUB_PR_97="{\"number\":97,\"title\":\"feat(audio): waveform renderer\",\"body\":${PR_BODY_JSON}}" \
  _gh_merge_retry 97 "o/r" "1111111111111111111111111111111111111111" >/dev/null 2>&1; rc=$?
chk_eq "retry_fallback_clean: exits 0" "$rc" "0"
fb_qlog="$(cat "$QUOTED_LOG")"
chk_has "retry_fallback_clean: passed explicit --subject" "$fb_qlog" "<--subject><feat(audio): waveform renderer>"
chk_has "retry_fallback_clean: preserved human trailer" "$fb_qlog" "Co-Authored-By: Han Ngo <han@d.foundation>"
chk_no "retry_fallback_clean: stripped AI trailer" "$fb_qlog" "noreply@anthropic.com"

: > "$GH_STUB_CALLS"; rm -f "$GH_STUB_CALLS".*
out="$(GH_STUB_PR_98='{"number":98,"title":"chore(w5a): ledger","body":"text"}' \
  _gh_merge_retry 98 "o/r" "2222222222222222222222222222222222222222" 2>&1)"; rc=$?
chk_nz "retry_fallback_bad: exits non-zero" "$rc"
chk_eq "retry_fallback_bad: aborts BEFORE calling gh pr merge" "$(grep -c '^pr merge' "$GH_STUB_CALLS")" "0"

: > "$GH_STUB_CALLS"; rm -f "$GH_STUB_CALLS".*
out="$(GH_STUB_FAIL_VIEW_99_1=1 \
  _gh_merge_retry 99 "o/r" "3333333333333333333333333333333333333333" 2>&1)"; rc=$?
chk_nz "retry_fallback_view_fail: exits non-zero when gh pr view fails" "$rc"
chk_has "retry_fallback_view_fail: prints refusal reason" "$out" "failed to read PR #99 title/body"
chk_eq "retry_fallback_view_fail: aborts BEFORE calling gh pr merge" "$(grep -c '^pr merge' "$GH_STUB_CALLS")" "0"

: > "$GH_STUB_CALLS"; rm -f "$GH_STUB_CALLS".*
out="$(GH_STUB_PR_100='{"number":100,"title":"","body":"text"}' \
  _gh_merge_retry 100 "o/r" "4444444444444444444444444444444444444444" 2>&1)"; rc=$?
chk_nz "retry_fallback_empty_title: exits non-zero when PR title is empty" "$rc"
chk_has "retry_fallback_empty_title: prints refusal reason" "$out" "PR title is empty or unreadable"
chk_eq "retry_fallback_empty_title: aborts BEFORE calling gh pr merge" "$(grep -c '^pr merge' "$GH_STUB_CALLS")" "0"

echo "---"
echo "test-wrap-commit-hygiene: $PASS passed, $FAIL FAILED"
[ "$FAIL" -eq 0 ]
