#!/usr/bin/env bash
# test-pr-merge-gh-stderr.sh -- regression and negative-control suite for gh 2.105+ stderr agent hints.
# Proves scripts/pr-merge.sh and lib/wrap/ (land, merge squash-fallback, apply autoland carry,
# _gh_merge_retry) parse stdout cleanly when gh emits multi-line `gh event listen` hints on stderr,
# and preserve stderr diagnostics when gh exits non-zero.
# modules under test: scripts/pr-merge.sh lib/wrap/wrap-common.sh lib/wrap/wrap-land.sh lib/wrap/wrap-merge.sh lib/wrap/wrap-carry.sh

set -uo pipefail

KIT="${KIT_UNDER_TEST:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/pr-merge-gh-stderr.XXXXXX")" || exit 1
TMPROOT="$(cd "$TMPROOT" && pwd)"
trap 'chmod -R u+w "$TMPROOT" 2>/dev/null; rm -rf "$TMPROOT"' EXIT

export HOME="$TMPROOT/home"
export XDG_CONFIG_HOME="$TMPROOT/home/.config"
export XDG_STATE_HOME="$TMPROOT/xdg-state"
export KIT_CONFIG_OPERATOR="$TMPROOT/no-operator-config"
export KIT_LEDGER_DIR="$TMPROOT/ledger"
export GIT_CONFIG_GLOBAL="$TMPROOT/home/.gitconfig"
export GIT_CONFIG_NOSYSTEM=1
export GIT_TEMPLATE_DIR="$TMPROOT/no-git-template"
export GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=maintenance.auto GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=gc.auto GIT_CONFIG_VALUE_1=0

mkdir -p "$HOME/.config" "$XDG_STATE_HOME" "$KIT_LEDGER_DIR" "$GIT_TEMPLATE_DIR"
git config --global user.name "Test Runner"
git config --global user.email "runner@test.example"

PASS=0
FAIL=0
TOTAL=0

chk() {
  TOTAL=$((TOTAL + 1))
  if [ "$2" -eq 0 ] 2>/dev/null; then
    printf '  PASS  %s\n' "$1"
    PASS=$((PASS + 1))
  else
    printf '  FAIL  %s\n' "$1"
    FAIL=$((FAIL + 1))
  fi
}

chk_eq() {
  local label="$1" got="$2" want="$3"
  if [ "$got" = "$want" ]; then
    chk "$label" 0
  else
    printf '    got:  %s\n    want: %s\n' "$got" "$want" >&2
    chk "$label" 1
  fi
}

chk_has() {
  local label="$1" hay="$2" needle="$3"
  if { trap '' PIPE; printf '%s' "$hay" 2>/dev/null || :; } | grep -qF -- "$needle"; then
    chk "$label" 0
  else
    printf '    missing needle: %s\n    in: %s\n' "$needle" "$hay" >&2
    chk "$label" 1
  fi
}

chk_no() {
  local label="$1" hay="$2" needle="$3"
  if { trap '' PIPE; printf '%s' "$hay" 2>/dev/null || :; } | grep -qF -- "$needle"; then
    printf '    unexpected needle: %s\n    in: %s\n' "$needle" "$hay" >&2
    chk "$label" 1
  else
    chk "$label" 0
  fi
}

# =============================================================================
# Part 1: scripts/pr-merge.sh with gh 2.105 stderr hints
# =============================================================================
echo "=== pr-merge.sh: gh 2.105 stderr hints separated from parsed stdout ==="

PM_DIR="$TMPROOT/pm"
mkdir -p "$PM_DIR/bin" "$PM_DIR/tmp"

cat > "$PM_DIR/bin/gh" <<'PM_STUB'
#!/usr/bin/env bash
d="$(cd "$(dirname "$0")/.." && pwd)"
emit_hint() {
  local url="${1:-https://github.com/consolelabs/devkit/pull/42}"
  cat >&2 <<EOF
hint: if you need to wait for this pull request to be reviewed, merged, or closed before continuing, use this instead of polling:
    gh event listen --resource ${url} --event com.github.pull_request.review.submitted.v1,com.github.pull_request.state.changed.v1
  - It prints the first event as a JSON line on stdout and exits; run it again to wait for the next one.
  - Event subscriptions are in preview and may not be enabled for your account.
EOF
}

case "$1 ${2:-}" in
  "pr view")
    field="" jq_expr=""
    shift 3
    while [ $# -gt 0 ]; do
      case "$1" in
        --json) field="$2"; shift 2 ;;
        --jq) jq_expr="$2"; shift 2 ;;
        *) shift ;;
      esac
    done
    emit_hint
    case "$field" in
      isDraft) echo "false" ;;
      headRefOid) echo "deadbeef1234567890" ;;
      mergeable) echo "MERGEABLE" ;;
      baseRefName) echo "main" ;;
      changedFiles) jq 'length' "$d/files.json" ;;
      author) cat "$d/author" ;;
      body) cat "$d/body" ;;
      statusCheckRollup) jq -r "$jq_expr" "$d/checks.json" ;;
      *) exit 1 ;;
    esac
    ;;
  "api repos/{owner}/{repo}/pulls/42/files")
    emit_hint
    jq -r '.[] | "F " + .filename' "$d/files.json"
    ;;
  "api repos/{owner}/{repo}/contents/kit.toml"*)
    rc="$(cat "$d/kit_rc" 2>/dev/null || echo 1)"
    if [ "$rc" -ne 0 ]; then
      cat "$d/kit_err" >&2
      exit "$rc"
    fi
    emit_hint
    cat "$d/kit.toml"
    ;;
  "api repos/{owner}/{repo}/contents/repokit.toml"*)
    rc="$(cat "$d/repokit_rc" 2>/dev/null || echo 1)"
    if [ "$rc" -ne 0 ]; then
      cat "$d/repokit_err" >&2
      exit "$rc"
    fi
    emit_hint
    cat "$d/repokit.toml"
    ;;
  "api repos/{owner}/{repo}/pulls/42/reviews")
    rc="$(cat "$d/reviews_rc" 2>/dev/null || echo 0)"
    if [ "$rc" -ne 0 ]; then
      cat "$d/reviews_err" >&2
      exit "$rc"
    fi
    emit_hint
    cat "$d/reviews.json"
    ;;
  "api repos/{owner}/{repo}/issues/42/comments")
    emit_hint
    echo "[]"
    ;;
  "pr merge")
    emit_hint
    exit 0
    ;;
  *)
    exit 1
    ;;
esac
PM_STUB
chmod +x "$PM_DIR/bin/gh"

run_pm() {
  local author="$1" files="$2" kit_rc="$3" kit_body="$4" kit_err="$5" \
        rk_rc="$6" rk_body="$7" rk_err="$8" rev_rc="$9" rev_body="${10}" rev_err="${11}"
  printf '%s\n' "$author" > "$PM_DIR/author"
  printf '%s\n' "$files" > "$PM_DIR/files.json"
  printf '%s\n' '{"statusCheckRollup":[{"name":"pr-shape","conclusion":"SUCCESS"}]}' > "$PM_DIR/checks.json"
  printf '%s\n' "" > "$PM_DIR/body"
  printf '%s' "$kit_rc" > "$PM_DIR/kit_rc"
  printf '%s\n' "$kit_body" > "$PM_DIR/kit.toml"
  printf '%s\n' "$kit_err" > "$PM_DIR/kit_err"
  printf '%s' "$rk_rc" > "$PM_DIR/repokit_rc"
  printf '%s\n' "$rk_body" > "$PM_DIR/repokit.toml"
  printf '%s\n' "$rk_err" > "$PM_DIR/repokit_err"
  printf '%s' "$rev_rc" > "$PM_DIR/reviews_rc"
  printf '%s\n' "$rev_body" > "$PM_DIR/reviews.json"
  printf '%s\n' "$rev_err" > "$PM_DIR/reviews_err"
  TMPDIR="$PM_DIR/tmp" PATH="$PM_DIR/bin:$PATH" bash "$KIT/scripts/pr-merge.sh" --dry-run 42 >"$PM_DIR/last.out" 2>"$PM_DIR/last.err"
}

KIT_TOML=$'[repo]\ndoor_paths = ["hooks/"]\nmaintainers = ["owner"]'
REPOKIT_TOML=$'door_paths = ["hooks/"]\nmaintainers = ["owner"]'
BOB_APPROVAL='[{"user":{"login":"bob"},"state":"APPROVED","commit_id":"deadbeef1234567890","submitted_at":"2026-12-01T00:02:00Z"}]'
HARNESS_FILES='[{"filename":"scripts/pr-shape.sh"}]'
DOOR_FILES='[{"filename":"hooks/safety-gate.sh"}]'
PLAIN_FILES='[{"filename":"README.md"}]'

# 1a. Harness PR reviews parsing with stderr hint noise
run_pm "alice" "$HARNESS_FILES" 1 "" "HTTP 404 Not Found" 1 "" "HTTP 404 Not Found" 0 "$BOB_APPROVAL" ""
rc=$?
chk_eq "pr-merge reviews with gh 2.105 stderr hints: exits 0" "$rc" "0"
chk_has "pr-merge reviews with gh 2.105 stderr hints: dry-run clean" "$(cat "$PM_DIR/last.out")" "would merge"
chk_no "pr-merge reviews with gh 2.105 stderr hints: no jq parse error" "$(cat "$PM_DIR/last.err")" "Invalid numeric literal"

# 1b. base_file kit.toml with stderr hint noise (plain path, non-maintainer door refusal, sole maintainer door pass)
run_pm "alice" "$PLAIN_FILES" 0 "$KIT_TOML" "" 1 "" "HTTP 404 Not Found" 0 '[]' ""
rc=$?
chk_eq "pr-merge base_file kit.toml plain path with stderr hints: exits 0" "$rc" "0"
chk_no "pr-merge base_file kit.toml plain path: no TOML parse refusal" "$(cat "$PM_DIR/last.err")" "not written in the plain TOML"

run_pm "alice" "$DOOR_FILES" 0 "$KIT_TOML" "" 1 "" "HTTP 404 Not Found" 0 '[]' ""
rc=$?
chk_eq "pr-merge base_file kit.toml door path non-maintainer: exits 1" "$rc" "1"
chk_has "pr-merge base_file kit.toml door path non-maintainer: enforces MRG-04 door" "$(cat "$PM_DIR/last.err")" "MRG-04 the PR changes a one-way door"

run_pm "owner" "$DOOR_FILES" 0 "$KIT_TOML" "" 1 "" "HTTP 404 Not Found" 0 '[]' ""
rc=$?
chk_eq "pr-merge base_file kit.toml sole maintainer door path with stderr hints: exits 0" "$rc" "0"

# 1c. base_file fallback to repokit.toml with stderr hint noise
run_pm "alice" "$DOOR_FILES" 1 "" "HTTP 404 Not Found" 0 "$REPOKIT_TOML" "" 0 '[]' ""
rc=$?
chk_eq "pr-merge base_file repokit.toml door path: exits 1" "$rc" "1"
chk_has "pr-merge base_file repokit.toml door path: enforces MRG-04 door" "$(cat "$PM_DIR/last.err")" "MRG-04 the PR changes a one-way door"

run_pm "alice" "$PLAIN_FILES" 1 "" "HTTP 404 Not Found" 0 "$REPOKIT_TOML" "" 0 '[]' ""
rc=$?
chk_eq "pr-merge base_file repokit.toml plain path with stderr hints: exits 0" "$rc" "0"

# 1d. Non-zero gh api .../reviews preserves stderr diagnostic
run_pm "alice" "$HARNESS_FILES" 1 "" "HTTP 404 Not Found" 1 "" "HTTP 404 Not Found" 1 "" "HTTP 500: reviews endpoint unavailable"
rc=$?
chk_eq "pr-merge reviews non-zero exit: exits 1" "$rc" "1"
chk_has "pr-merge reviews non-zero exit: surfaces stderr error" "$(cat "$PM_DIR/last.err")" "MRG-06 could not read PR reviews from the GitHub API (HTTP 500: reviews endpoint unavailable)"

# 1e. Non-zero gh api .../contents/kit.toml (non-404) preserves stderr diagnostic
run_pm "alice" "$PLAIN_FILES" 1 "" "HTTP 503: base contents unavailable" 1 "" "HTTP 404 Not Found" 0 '[]' ""
rc=$?
chk_eq "pr-merge base_file non-404 error: exits 1" "$rc" "1"
chk_has "pr-merge base_file non-404 error: surfaces stderr error" "$(cat "$PM_DIR/last.err")" "MRG-04 kit.toml could not be read from the base branch, so the door paths are unknown: HTTP 503: base contents unavailable"

# 1f. Temp file cleanup check
leftover_pm="$(find "$PM_DIR/tmp" -name 'pr-merge-err.*' 2>/dev/null || true)"
chk_eq "pr-merge cleans up temp stderr files" "$leftover_pm" ""

# =============================================================================
# Part 2: lib/wrap helpers with gh 2.105 stderr hints + misleading stderr URL
# =============================================================================
echo "=== lib/wrap: gh 2.105 stderr hints separated from parsed stdout ==="

WRAP_BIN="$KIT/bin/wrap"
W_STUB="$TMPROOT/wrap-stub"
mkdir -p "$W_STUB/bin" "$W_STUB/tmp" "$W_STUB/gate"
printf '#!/usr/bin/env bash\ncat >/dev/null\nexit 0\n' > "$W_STUB/gate/pass.sh"
chmod +x "$W_STUB/gate/pass.sh"
export WRAP_LAND_SHIP_GATE="$W_STUB/gate/pass.sh"

cat > "$W_STUB/bin/gh" <<'WRAP_GH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${W_CALLS:-/dev/null}"
emit_hint_and_trap_url() {
  local url="${1:-https://github.com/o/r/pull/42}"
  cat >&2 <<EOF
hint: if you need to wait for this pull request to be reviewed, merged, or closed before continuing, use this instead of polling:
    gh event listen --resource ${url} --event com.github.pull_request.review.submitted.v1,com.github.pull_request.state.changed.v1
  - It prints the first event as a JSON line on stdout and exits; run it again to wait for the next one.
  - Event subscriptions are in preview and may not be enabled for your account.
EOF
  if [ "${W_ERR_TRAP_URL:-0}" = "1" ]; then
    printf 'https://github.com/o/r/pull/999\n' >&2
  fi
}

sub="${1:-}"; [ $# -gt 0 ] && shift
case "$sub" in
  auth)
    exit 0 ;;
  api)
    case "${1:-}" in
      graphql) exit 1 ;;
      user)
        emit_hint_and_trap_url
        printf 'me\n'
        exit 0 ;;
      *)
        emit_hint_and_trap_url
        printf 'me\n'
        exit 0 ;;
    esac ;;
  pr)
    verb="${1:-}"; [ $# -gt 0 ] && shift
    case "$verb" in
      list)
        head="" state=""
        while [ $# -gt 0 ]; do
          case "$1" in
            --head) head="${2:-}"; shift 2 ;;
            --state) state="${2:-}"; shift 2 ;;
            *) shift ;;
          esac
        done
        emit_hint_and_trap_url
        if [ -n "$head" ] && [ "$state" = "open" ]; then
          printf '%s\n' "${W_OPEN_HEAD:-[]}"
        elif [ -n "$head" ]; then
          printf '%s\n' "${W_MERGED_HEAD:-[]}"
        elif [ "$state" = "merged" ]; then
          printf '[]\n'
        else
          printf '%s\n' "${W_OPEN_PRS:-[]}"
        fi
        exit 0 ;;
      create)
        create_url="https://github.com/o/r/pull/${W_CREATE_NUM:-45}"
        if [ "${W_CREATE_RC:-0}" -ne 0 ]; then
          printf '%s\n' "${W_CREATE_ERR:-pull request create failed}" >&2
          exit "$W_CREATE_RC"
        fi
        printf '%s\n' "$create_url"
        emit_hint_and_trap_url "$create_url"
        exit 0 ;;
      view)
        n="${1:-}"; [ $# -gt 0 ] && shift
        fields="" repo=""
        while [ $# -gt 0 ]; do
          case "$1" in
            --json) fields="${2:-}"; shift 2 ;;
            --repo) repo="${2:-}"; shift 2 ;;
            *) shift ;;
          esac
        done
        emit_hint_and_trap_url "https://github.com/o/r/pull/${n}"
        [ "$n" = "999" ] && exit 1
        case "$fields" in
          state,mergeCommit)
            m_oid="$(git -C "$repo" rev-parse -q --verify HEAD 2>/dev/null || true)"
            printf '{"state":"MERGED","mergeCommit":{"oid":"%s"}}\n' "${m_oid:-1a2b3c4d5e6f}"
            ;;
          *)
            val="$(eval "printf '%s' \"\${W_PR_${n}:-}\"")"
            [ -n "$val" ] || val="{}"
            if [ -n "${W_LAND_REPO:-}" ]; then
              tip_oid="$(git -C "$W_LAND_REPO" rev-parse "${W_LAND_BRANCH:-feat/land}" 2>/dev/null || true)"
              sq_oid="$(git -C "$W_LAND_REPO" rev-parse "${W_SQUASH_BRANCH:-feat/union-squash}" 2>/dev/null || true)"
              val="${val//%HEAD_OID%/$tip_oid}"
              val="${val//%SQUASH_OID%/$sq_oid}"
            fi
            if [ -n "${W_CARRY_REMOTE:-}" ]; then
              c_oid="$(git -C "$W_CARRY_REMOTE" for-each-ref --sort=-refname --count=1 --format='%(objectname)' 'refs/heads/wrap/stray-*' 2>/dev/null || true)"
              val="${val//%CARRY_OID%/$c_oid}"
            fi
            printf '%s\n' "$val"
            ;;
        esac
        exit 0 ;;
      merge)
        cnt_f="${W_CALLS:-/dev/null}.merge_cnt"
        cnt=$(( $(cat "$cnt_f" 2>/dev/null || echo 0) + 1 ))
        printf '%s' "$cnt" > "$cnt_f"
        if [ "$cnt" -le "${W_MERGE_FAILS:-0}" ]; then
          printf '%s\n' "${W_MERGE_ERR:-HTTP 502 Bad Gateway}" >&2
          exit 1
        fi
        if [ "${W_MERGE_RC:-0}" -ne 0 ]; then
          printf '%s\n' "${W_MERGE_ERR:-405 Method Not Allowed}" >&2
          exit "$W_MERGE_RC"
        fi
        m_repo=""; m_oid=""
        while [ $# -gt 0 ]; do
          case "$1" in
            --repo) m_repo="${2:-}"; shift 2 ;;
            --match-head-commit) m_oid="${2:-}"; shift 2 ;;
            *) shift ;;
          esac
        done
        if [ -n "$m_repo" ] && [ -n "$m_oid" ] && [ -d "$m_repo" ]; then
          git -C "$m_repo" update-ref "refs/heads/main" "$m_oid" >/dev/null 2>&1 || true
        fi
        emit_hint_and_trap_url
        [ -z "${W_MERGE_OUT:-}" ] || printf '%s\n' "$W_MERGE_OUT"
        exit 0 ;;
      ready|edit|close|reopen|comment)
        exit 0 ;;
      *)
        exit 1 ;;
    esac ;;
  *)
    exit 1 ;;
esac
WRAP_GH
chmod +x "$W_STUB/bin/gh"

# Helper to configure repo identity locally
gitc_local() {
  git -C "$1" config user.name "Test Runner"
  git -C "$1" config user.email "runner@test.example"
}

# 2a. wrap land with gh pr create stderr hint + misleading standalone #999 URL on stderr
LAND_SEED="$TMPROOT/land-seed"
LAND_BARE="$TMPROOT/land-bare.git"
LAND_REPO="$TMPROOT/land-repo"
mkdir -p "$LAND_SEED"
git -C "$LAND_SEED" init -q -b main
gitc_local "$LAND_SEED"
printf 'base\n' > "$LAND_SEED/base.txt"
git -C "$LAND_SEED" add -A
git -C "$LAND_SEED" commit -qm "chore: base"
git clone -q --bare "$LAND_SEED" "$LAND_BARE"
git clone -q "$LAND_BARE" "$LAND_REPO"
gitc_local "$LAND_REPO"
git -C "$LAND_REPO" remote set-head origin main >/dev/null 2>&1
git -C "$LAND_REPO" worktree add -q -b feat/land "$LAND_REPO/wt" main
gitc_local "$LAND_REPO/wt"
printf 'feat\n' > "$LAND_REPO/wt/feat.txt"
git -C "$LAND_REPO/wt" add -A
git -C "$LAND_REPO/wt" commit -qm "feat: add feat"
LAND_WT="$(cd "$LAND_REPO/wt" && pwd -P)"
LAND_CALLS="$TMPROOT/land.calls"
: > "$LAND_CALLS"
out="$(TMPDIR="$W_STUB/tmp" PATH="$W_STUB/bin:$PATH" W_CALLS="$LAND_CALLS" W_ERR_TRAP_URL=1 W_CREATE_NUM=45 \
  W_LAND_REPO="$LAND_WT" W_LAND_BRANCH="feat/land" \
  W_PR_45='{"number":45,"title":"feat: add feat","headRefName":"feat/land","headRefOid":"%HEAD_OID%","baseRefName":"main","mergeable":"MERGEABLE","mergeStateStatus":"CLEAN","reviewDecision":"APPROVED","statusCheckRollup":[{"conclusion":"SUCCESS"}]}' \
  "$WRAP_BIN" land "$LAND_WT" 2>&1)"; rc=$?
chk_eq "wrap land with stderr hint + trap URL: exits 0" "$rc" "0"
chk_has "wrap land with stderr hint + trap URL: opens #45" "$out" "opened PR #45"
chk_no "wrap land with stderr hint + trap URL: ignores stderr #999" "$out" "#999"
chk_has "wrap land with stderr hint + trap URL: merges #45" "$(cat "$LAND_CALLS")" "pr merge 45 --repo"

# 2a-bf. wrap land --body-file with gh pr create stderr hint + trap URL
git -C "$LAND_REPO" worktree add -q -b feat/land-bf "$LAND_REPO/wt-bf" main
gitc_local "$LAND_REPO/wt-bf"
printf 'feat bf\n' > "$LAND_REPO/wt-bf/feat-bf.txt"
git -C "$LAND_REPO/wt-bf" add -A
git -C "$LAND_REPO/wt-bf" commit -qm "feat: add bf"
LAND_BF_WT="$(cd "$LAND_REPO/wt-bf" && pwd -P)"
printf 'Body from file\n' > "$TMPROOT/land-bf.md"
LAND_BF_CALLS="$TMPROOT/land-bf.calls"
: > "$LAND_BF_CALLS"
out="$(TMPDIR="$W_STUB/tmp" PATH="$W_STUB/bin:$PATH" W_CALLS="$LAND_BF_CALLS" W_ERR_TRAP_URL=1 W_CREATE_NUM=48 \
  W_LAND_REPO="$LAND_BF_WT" W_LAND_BRANCH="feat/land-bf" \
  W_PR_48='{"number":48,"title":"feat: add bf","headRefName":"feat/land-bf","headRefOid":"%HEAD_OID%","baseRefName":"main","mergeable":"MERGEABLE","mergeStateStatus":"CLEAN","reviewDecision":"APPROVED","statusCheckRollup":[{"conclusion":"SUCCESS"}]}' \
  "$WRAP_BIN" land "$LAND_BF_WT" --body-file "$TMPROOT/land-bf.md" 2>&1)"; rc=$?
chk_eq "wrap land --body-file with stderr hint + trap URL: exits 0" "$rc" "0"
chk_has "wrap land --body-file: opens #48" "$out" "opened PR #48"
chk_no "wrap land --body-file: ignores stderr #999" "$out" "#999"
chk_has "wrap land --body-file: merges #48" "$(cat "$LAND_BF_CALLS")" "pr merge 48 --repo"

# 2b. wrap land non-zero gh pr create surfaces stderr diagnostic
LAND_F_SEED="$TMPROOT/landf-seed"
LAND_F_BARE="$TMPROOT/landf-bare.git"
LAND_F_REPO="$TMPROOT/landf-repo"
mkdir -p "$LAND_F_SEED"
git -C "$LAND_F_SEED" init -q -b main
gitc_local "$LAND_F_SEED"
printf 'base\n' > "$LAND_F_SEED/base.txt"
git -C "$LAND_F_SEED" add -A
git -C "$LAND_F_SEED" commit -qm "chore: base"
git clone -q --bare "$LAND_F_SEED" "$LAND_F_BARE"
git clone -q "$LAND_F_BARE" "$LAND_F_REPO"
gitc_local "$LAND_F_REPO"
git -C "$LAND_F_REPO" remote set-head origin main >/dev/null 2>&1
git -C "$LAND_F_REPO" worktree add -q -b feat/land-fail "$LAND_F_REPO/wt" main
gitc_local "$LAND_F_REPO/wt"
printf 'feat\n' > "$LAND_F_REPO/wt/feat.txt"
git -C "$LAND_F_REPO/wt" add -A
git -C "$LAND_F_REPO/wt" commit -qm "feat: fail create"
LAND_F_WT="$(cd "$LAND_F_REPO/wt" && pwd -P)"
out="$(TMPDIR="$W_STUB/tmp" PATH="$W_STUB/bin:$PATH" W_CREATE_RC=1 W_CREATE_ERR="pull request create failed: validation error" \
  "$WRAP_BIN" land "$LAND_F_WT" 2>&1)"; rc=$?
chk_eq "wrap land non-zero pr create: exits 2" "$rc" "2"
chk_has "wrap land non-zero pr create: preserves stderr error" "$out" "PR REFUSED: gh pr create exited 1: pull request create failed: validation error"

# 2c. wrap merge squash-fallback with gh pr create stderr hint + misleading #999 URL
SQ_SEED="$TMPROOT/sq-seed"
SQ_BARE="$TMPROOT/sq-bare.git"
SQ_CLONE="$TMPROOT/sq-clone"
mkdir -p "$SQ_SEED/_meta"
git -C "$SQ_SEED" init -q -b main
gitc_local "$SQ_SEED"
printf '_meta/LAB_LOG.md merge=union\n' > "$SQ_SEED/.gitattributes"
printf 'base line\n' > "$SQ_SEED/_meta/LAB_LOG.md"
git -C "$SQ_SEED" add -A
git -C "$SQ_SEED" commit -qm "chore: base"
git -C "$SQ_SEED" checkout -q -b feat/union
printf 'branch line\nbase line\n' > "$SQ_SEED/_meta/LAB_LOG.md"
git -C "$SQ_SEED" commit -qam "docs: branch entry"
git -C "$SQ_SEED" checkout -q main
printf 'main line\nbase line\n' > "$SQ_SEED/_meta/LAB_LOG.md"
git -C "$SQ_SEED" commit -qam "docs: main entry"
git -C "$SQ_SEED" checkout -q feat/union
git -C "$SQ_SEED" merge -q --no-edit main
git -C "$SQ_SEED" checkout -q main
git clone -q --bare "$SQ_SEED" "$SQ_BARE"
git clone -q "$SQ_BARE" "$SQ_CLONE"
gitc_local "$SQ_CLONE"
git -C "$SQ_CLONE" remote set-head origin main >/dev/null 2>&1
git -C "$SQ_CLONE" checkout -q -b feat/union origin/feat/union
SQ_TIP="$(git -C "$SQ_CLONE" rev-parse feat/union)"
SQ_CALLS="$TMPROOT/sq.calls"
: > "$SQ_CALLS"
out="$(TMPDIR="$W_STUB/tmp" PATH="$W_STUB/bin:$PATH" W_CALLS="$SQ_CALLS" W_ERR_TRAP_URL=1 W_CREATE_NUM=51 \
  W_OPEN_PRS='[{"number":50,"title":"docs: log entry","headRefName":"feat/union","baseRefName":"main","author":{"login":"me"}}]' \
  W_PR_50="{\"number\":50,\"title\":\"docs: log entry\",\"body\":\"carried body\",\"headRefName\":\"feat/union\",\"headRefOid\":\"${SQ_TIP}\",\"baseRefName\":\"main\",\"mergeable\":\"CONFLICTING\",\"mergeStateStatus\":\"DIRTY\",\"reviewDecision\":\"APPROVED\",\"statusCheckRollup\":[{\"conclusion\":\"SUCCESS\"}]}" \
  W_PR_51='{"number":51,"title":"docs: log entry","headRefName":"feat/union-squash","headRefOid":"%SQUASH_OID%","baseRefName":"main","mergeable":"MERGEABLE","mergeStateStatus":"CLEAN","reviewDecision":"APPROVED","statusCheckRollup":[{"conclusion":"SUCCESS"}]}' \
  W_LAND_REPO="$SQ_CLONE" W_SQUASH_BRANCH="feat/union-squash" \
  "$WRAP_BIN" merge --apply "$SQ_CLONE" 2>&1)"; rc=$?
chk_eq "wrap merge squash fallback with stderr hint + trap URL: exits 0" "$rc" "0"
chk_has "wrap merge squash fallback: opens #51" "$out" "opened replacement PR #51 on feat/union-squash (supersedes #50)"
chk_no "wrap merge squash fallback: ignores stderr #999" "$out" "#999"
chk_has "wrap merge squash fallback: merges #51" "$(cat "$SQ_CALLS")" "pr merge 51 --repo"

# 2d. wrap merge squash-fallback non-zero gh pr create surfaces stderr diagnostic
SQ_F_CLONE="$TMPROOT/sqf-clone"
SQ_F_BARE="$TMPROOT/sqf-bare.git"
git clone -q --bare "$SQ_SEED" "$SQ_F_BARE"
git clone -q "$SQ_F_BARE" "$SQ_F_CLONE"
gitc_local "$SQ_F_CLONE"
git -C "$SQ_F_CLONE" remote set-head origin main >/dev/null 2>&1
git -C "$SQ_F_CLONE" checkout -q -b feat/union origin/feat/union
SQ_F_TIP="$(git -C "$SQ_F_CLONE" rev-parse feat/union)"
out="$(TMPDIR="$W_STUB/tmp" PATH="$W_STUB/bin:$PATH" W_CREATE_RC=1 W_CREATE_ERR="pull request create failed: branch protection" \
  W_OPEN_PRS='[{"number":50,"title":"docs: log entry","headRefName":"feat/union","baseRefName":"main","author":{"login":"me"}}]' \
  W_PR_50="{\"number\":50,\"title\":\"docs: log entry\",\"body\":\"carried body\",\"headRefName\":\"feat/union\",\"headRefOid\":\"${SQ_F_TIP}\",\"baseRefName\":\"main\",\"mergeable\":\"CONFLICTING\",\"mergeStateStatus\":\"DIRTY\",\"reviewDecision\":\"APPROVED\",\"statusCheckRollup\":[{\"conclusion\":\"SUCCESS\"}]}" \
  "$WRAP_BIN" merge --apply "$SQ_F_CLONE" 2>&1)"; rc=$?
chk_has "wrap merge squash fallback non-zero pr create: preserves stderr error" "$out" "PR REFUSED: gh pr create for feat/union-squash exited 1: pull request create failed: branch protection"

# 2e. wrap apply autoland carry with gh pr create stderr hint + misleading #999 URL
AL_OP="$TMPROOT/al-op"
mkdir -p "$AL_OP"
printf '[wrap]\nautoland_carry = true\n' > "$AL_OP/kit.toml"
AL_SEED="$TMPROOT/al-seed"
AL_BARE="$TMPROOT/al-bare.git"
AL_CLONE="$TMPROOT/al-clone"
mkdir -p "$AL_SEED"
git -C "$AL_SEED" init -q -b main
gitc_local "$AL_SEED"
printf 'base\n' > "$AL_SEED/base.txt"
git -C "$AL_SEED" add -A
git -C "$AL_SEED" commit -qm "chore: base"
git clone -q --bare "$AL_SEED" "$AL_BARE"
git clone -q "$AL_BARE" "$AL_CLONE"
gitc_local "$AL_CLONE"
git -C "$AL_CLONE" remote set-head origin main >/dev/null 2>&1
printf 'stray note\n' > "$AL_CLONE/notes.md"
git -C "$AL_CLONE" add notes.md
git -C "$AL_CLONE" commit -qm "docs: stray note"
AL_CALLS="$TMPROOT/al.calls"
: > "$AL_CALLS"
out="$(TMPDIR="$W_STUB/tmp" KIT_CONFIG_OPERATOR="$AL_OP" PATH="$W_STUB/bin:$PATH" \
  W_CALLS="$AL_CALLS" W_ERR_TRAP_URL=1 W_CREATE_NUM=42 W_CARRY_REMOTE="$AL_BARE" \
  W_OPEN_PRS='[{"number":42,"title":"docs: stray note","headRefName":"wrap/stray-commits","baseRefName":"main","author":{"login":"me"}}]' \
  W_PR_42='{"number":42,"title":"docs: stray note","headRefName":"wrap/stray-commits","headRefOid":"%CARRY_OID%","baseRefName":"main","mergeable":"MERGEABLE","mergeStateStatus":"CLEAN","reviewDecision":"APPROVED","statusCheckRollup":[{"conclusion":"SUCCESS"}]}' \
  "$WRAP_BIN" apply --apply "$AL_CLONE" 2>&1)"; rc=$?
chk_eq "wrap apply autoland carry with stderr hint + trap URL: exits 0" "$rc" "0"
chk_has "wrap apply autoland carry: opens #42" "$out" "opened PR #42"
chk_no "wrap apply autoland carry: ignores stderr #999" "$out" "#999"
chk_has "wrap apply autoland carry: merges #42" "$(cat "$AL_CALLS")" "pr merge 42 --repo"

# 2f. wrap apply autoland carry non-zero gh pr create surfaces stderr diagnostic
AL_F_BARE="$TMPROOT/alf-bare.git"
AL_F_CLONE="$TMPROOT/alf-clone"
git clone -q --bare "$AL_SEED" "$AL_F_BARE"
git clone -q "$AL_F_BARE" "$AL_F_CLONE"
gitc_local "$AL_F_CLONE"
git -C "$AL_F_CLONE" remote set-head origin main >/dev/null 2>&1
printf 'stray fail\n' > "$AL_F_CLONE/notes.md"
git -C "$AL_F_CLONE" add notes.md
git -C "$AL_F_CLONE" commit -qm "docs: stray fail"
out="$(TMPDIR="$W_STUB/tmp" KIT_CONFIG_OPERATOR="$AL_OP" PATH="$W_STUB/bin:$PATH" \
  W_CREATE_RC=1 W_CREATE_ERR="pull request create failed: carry refused" \
  "$WRAP_BIN" apply --apply "$AL_F_CLONE" 2>&1)"; rc=$?
chk_has "wrap apply autoland carry non-zero pr create: preserves stderr error" "$out" "gh pr create exited 1: pull request create failed: carry refused"

# 2g. _gh_merge_retry unit tests: stdout isolation on exit 0, transient retry, non-transient stderr preservation
(
  export SELF_DIR="$KIT/lib/wrap"
  source "$KIT/lib/wrap/wrap-common.sh"
  export PATH="$W_STUB/bin:$PATH"
  export TMPDIR="$W_STUB/tmp"
  export WRAP_MERGE_RETRY_SLEEP=0

  # Exit 0 with gh 2.105 hint on stderr: stdout must stay clean (no hint: line)
  rm -f "$TMPROOT/mr.calls.merge_cnt"
  mr_out="$(W_CALLS="$TMPROOT/mr.calls" W_MERGE_OUT="MERGED_OK" \
    _gh_merge_retry 45 "o/r" "1111111111111111111111111111111111111111" "feat: x" "body" 2>"$TMPROOT/mr0.err")"
  mr_rc=$?
  printf '%s\n' "$mr_rc" > "$TMPROOT/mr0.rc"
  printf '%s' "$mr_out" > "$TMPROOT/mr0.out"

  # Transient 502 on stderr (1st try) -> exit 0 (2nd try)
  rm -f "$TMPROOT/mr2.calls.merge_cnt"
  mr2_out="$(W_CALLS="$TMPROOT/mr2.calls" W_MERGE_FAILS=1 W_MERGE_ERR="HTTP 502 Bad Gateway" W_MERGE_OUT="MERGED_RETRY" \
    _gh_merge_retry 46 "o/r" "2222222222222222222222222222222222222222" "feat: y" "body" 2>"$TMPROOT/mr2.err")"
  mr2_rc=$?
  printf '%s\n' "$mr2_rc" > "$TMPROOT/mr2.rc"
  printf '%s' "$mr2_out" > "$TMPROOT/mr2.out"

  # Permanent refusal on stderr -> exits 1 immediately and preserves stderr diagnostic
  rm -f "$TMPROOT/mr3.calls.merge_cnt"
  mr3_out="$(W_CALLS="$TMPROOT/mr3.calls" W_MERGE_RC=1 W_MERGE_ERR="405 Method Not Allowed" \
    _gh_merge_retry 47 "o/r" "3333333333333333333333333333333333333333" "feat: z" "body" 2>"$TMPROOT/mr3.err")"
  mr3_rc=$?
  printf '%s\n' "$mr3_rc" > "$TMPROOT/mr3.rc"
  printf '%s' "$mr3_out" > "$TMPROOT/mr3.out"
)
chk_eq "_gh_merge_retry exit 0: exits 0" "$(cat "$TMPROOT/mr0.rc")" "0"
chk_eq "_gh_merge_retry exit 0: stdout holds only stdout" "$(cat "$TMPROOT/mr0.out")" "MERGED_OK"
chk_no "_gh_merge_retry exit 0: stderr hint never leaks onto stdout" "$(cat "$TMPROOT/mr0.out")" "hint:"

chk_eq "_gh_merge_retry transient stderr 502: retries and exits 0" "$(cat "$TMPROOT/mr2.rc")" "0"
chk_eq "_gh_merge_retry transient stderr 502: stdout holds only stdout" "$(cat "$TMPROOT/mr2.out")" "MERGED_RETRY"
chk_has "_gh_merge_retry transient stderr 502: logs retry" "$(cat "$TMPROOT/mr2.err")" "transient GitHub error (attempt 1/3)"

chk_eq "_gh_merge_retry permanent stderr refusal: exits 1" "$(cat "$TMPROOT/mr3.rc")" "1"
chk_has "_gh_merge_retry permanent stderr refusal: preserves stderr diagnostic" "$(cat "$TMPROOT/mr3.err")" "405 Method Not Allowed"

# Verify zero leaked temp files from wrap helpers
leftover_wrap="$(find "$W_STUB/tmp" -name 'wrap-gh-*' 2>/dev/null || true)"
chk_eq "lib/wrap cleans up temp stderr files" "$leftover_wrap" ""

echo ""
echo "test-pr-merge-gh-stderr: $PASS passed, $FAIL FAILED of $TOTAL"
[ "$FAIL" -eq 0 ]
