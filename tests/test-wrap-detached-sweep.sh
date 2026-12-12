#!/usr/bin/env bash
# shellcheck disable=SC2319 # test assertions capture [ ... ] exit status via $?
# test-wrap-detached-sweep.sh -- clean, idle, unlocked detached-HEAD worktrees reachable from
# origin/<default> or matching a merged PR head are swept by `wrap apply --worktrees` and
# `wrap sweep --apply --worktrees`; unsafe detached worktrees are preserved.
# Shares tests/lib/wrap-stub.sh.
# modules under test: lib/gate/branch-merged.sh lib/wrap/wrap.sh lib/wrap/wrap-common.sh lib/wrap/wrap-apply.sh lib/wrap/wrap-sweep.sh
KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/wrap-stub.sh
source "$KIT_DIR/tests/lib/wrap-stub.sh"

OLD_DATE="2026-01-01T00:00:00"
old_git() { GIT_COMMITTER_DATE="$OLD_DATE" GIT_AUTHOR_DATE="$OLD_DATE" git "$@"; }

age_wt() { # age_wt <wt>
  local wt="$1" gd
  gd="$(git -C "$wt" rev-parse --path-format=absolute --git-dir)"
  find "$wt" -path "$wt/.git" -prune -o -exec touch -h -t 202601010000 {} + 2>/dev/null || true
  touch -t 202601010000 "$gd/HEAD" "$gd/commondir"
  [ ! -e "$gd/locked" ] || touch -t 202601010000 "$gd/locked"
}

mk_det_repo() { # mk_det_repo <name> -- creates bare origin + clone on main, prints clone path
  local name="$1"
  local work="$TMPD_P/dwork-$name" bare="$TMPD_P/dbare-$name" clone="$TMPD_P/dclone-$name"
  mkdir -p "$work"
  git -C "$work" init -q
  gitc "$work"
  git -C "$work" symbolic-ref HEAD refs/heads/main
  echo base > "$work/a.txt"
  git -C "$work" add -A
  old_git -C "$work" commit -q -m "chore: base"
  git clone -q --bare "$work" "$bare"
  git clone -q "$bare" "$clone"
  gitc "$clone"
  git -C "$clone" config core.excludesFile "$TMPD_P/no-excludes"
  git -C "$clone" remote set-head origin main >/dev/null 2>&1
  printf '%s\n' "$clone"
}

OP_CFG="$TMPD_P/op-cfg"
mkdir -p "$OP_CFG"
SEAM_LOG="$TMPD_P/workspace-rm.log"
SEAM_SCRIPT="$TMPD_P/wrap-orca-workspace-rm.sh"
cat > "$SEAM_SCRIPT" <<EOF
#!/usr/bin/env bash
printf '%s\t%s\n' "\$1" "\$2" >> "$SEAM_LOG"
EOF
chmod +x "$SEAM_SCRIPT"

# ===========================================================================
echo "=== 01 ancestor detached worktree: dry-run, apply, workspace_rm hook ==="
# ===========================================================================
R1="$(mk_det_repo anc)"
WT_ANC="$TMPD_P/wt-anc-ok"
old_git -C "$R1" worktree add -q --detach "$WT_ANC" origin/main >/dev/null 2>&1
age_wt "$WT_ANC"
ANC_SHA="$(git -C "$WT_ANC" rev-parse HEAD)"

printf '[wrap]\nworkspace_rm = "%s"\n' "$SEAM_SCRIPT" > "$OP_CFG/kit.toml"
: > "$SEAM_LOG"
out="$(KIT_CONFIG_ROOT="$OP_CFG" "$WRAP" apply --worktrees "$R1" 2>&1)"; rc=$?
chk "ancestor dry-run exits 0" "$rc"
chk_has "ancestor dry-run prints WOULD remove" "$out" \
  "WOULD remove worktree $WT_ANC [detached, unlocked] (ancestor of origin/main)"
chk "ancestor dry-run preserves worktree" "$([ -d "$WT_ANC" ]; echo $?)"
chk "ancestor dry-run does not invoke wrap.workspace_rm hook" \
  "$([ "$(wc -l < "$SEAM_LOG" | tr -d ' ')" -eq 0 ]; echo $?)"

: > "$SEAM_LOG"
out="$(KIT_CONFIG_ROOT="$OP_CFG" "$WRAP" apply --apply --worktrees "$R1" 2>&1)"; rc=$?
chk "ancestor apply exits 0" "$rc"
chk_has "ancestor apply logs removal" "$out" \
  "[APPLY] remove worktree $WT_ANC [detached, unlocked] (ancestor of origin/main)"
chk "ancestor apply removes worktree directory" "$([ ! -e "$WT_ANC" ]; echo $?)"
chk "ancestor apply triggers wrap.workspace_rm hook once" \
  "$([ "$(wc -l < "$SEAM_LOG" | tr -d ' ')" -eq 1 ]; echo $?)"
chk_has "ancestor apply passes worktree and repo to workspace_rm" "$(cat "$SEAM_LOG")" \
  "$(printf '%s\t%s' "$WT_ANC" "$R1")"

# ===========================================================================
echo "=== 02 sweep --apply --worktrees --json on ancestor detached worktree ==="
# ===========================================================================
WT_SW="$TMPD_P/wt-anc-sweep"
old_git -C "$R1" worktree add -q --detach "$WT_SW" origin/main >/dev/null 2>&1
age_wt "$WT_SW"
: > "$SEAM_LOG"
SW_JSON="$TMPD_P/sweep-anc.json"
KIT_CONFIG_ROOT="$OP_CFG" "$WRAP" sweep --apply --worktrees --json "$R1" > "$SW_JSON" 2>/dev/null; rc=$?
chk "sweep --apply --worktrees exits 0" "$rc"
chk "sweep removes detached worktree" "$([ ! -e "$WT_SW" ]; echo $?)"
chk "sweep JSON records removed detached worktree with workspace_rm=ok and deleted_tip" \
  "$(jq -e --arg wt "$WT_SW" --arg tip "$ANC_SHA" '
    .mode == "apply" and
    (.repos[0].rows[] | select(.kind == "worktree" and .path == $wt)
      | .branch == null and .verdict == "removed" and .workspace_rm == "ok" and .deleted_tip == $tip)
  ' "$SW_JSON" >/dev/null 2>&1; echo $?)"
chk "sweep triggers workspace_rm hook once" \
  "$([ "$(wc -l < "$SEAM_LOG" | tr -d ' ')" -eq 1 ]; echo $?)"

# ===========================================================================
echo "=== 03 squash-merged PR head detached worktree: removed; closed/wrong-base kept ==="
# ===========================================================================
R2="$(mk_det_repo prhead)"
WT_PR="$TMPD_P/wt-pr-merged"
old_git -C "$R2" worktree add -q --detach "$WT_PR" origin/main >/dev/null 2>&1
echo "pr feature" > "$WT_PR/feat.txt"
git -C "$WT_PR" add feat.txt
old_git -C "$WT_PR" commit -q -m "feat: review snapshot"
PR_SHA="$(git -C "$WT_PR" rev-parse HEAD)"
age_wt "$WT_PR"

# Closed-unmerged PR at PR_SHA must NOT be swept.
export GH_STUB_MERGED_ALL="[{\"number\":41,\"headRefName\":\"feat/closed\",\"headRefOid\":\"$PR_SHA\",\"baseRefName\":\"main\",\"mergedAt\":null,\"isCrossRepository\":false}]"
out="$("$WRAP" apply --apply --worktrees "$R2" 2>&1)"; rc=$?
chk "closed-unmerged PR detached worktree: apply exits 0" "$rc"
chk_has "closed-unmerged PR detached worktree is skipped" "$out" \
  "SKIP $WT_PR: detached HEAD (removal could orphan the commit)"
chk "closed-unmerged PR detached worktree stays" "$([ -d "$WT_PR" ]; echo $?)"

# Merged PR into a non-default base must NOT be swept.
export GH_STUB_MERGED_ALL="[{\"number\":41,\"headRefName\":\"feat/child\",\"headRefOid\":\"$PR_SHA\",\"baseRefName\":\"feat/parent\",\"mergedAt\":\"2026-01-02T00:00:00Z\",\"isCrossRepository\":false}]"
out="$("$WRAP" apply --apply --worktrees "$R2" 2>&1)"; rc=$?
chk "non-default-base merged PR detached worktree: apply exits 0" "$rc"
chk_has "non-default-base merged PR detached worktree is skipped" "$out" \
  "SKIP $WT_PR: detached HEAD (removal could orphan the commit)"
chk "non-default-base merged PR detached worktree stays" "$([ -d "$WT_PR" ]; echo $?)"

# Merged PR into main at exact PR_SHA IS swept (even though PR_SHA is not an ancestor of origin/main).
export GH_STUB_MERGED_ALL="[{\"number\":42,\"headRefName\":\"feat/reviewed\",\"headRefOid\":\"$PR_SHA\",\"baseRefName\":\"main\",\"mergedAt\":\"2026-01-02T00:00:00Z\",\"isCrossRepository\":false}]"
out="$("$WRAP" apply --worktrees "$R2" 2>&1)"; rc=$?
chk "merged PR head dry-run exits 0" "$rc"
chk_has "merged PR head dry-run prints WOULD remove" "$out" \
  "WOULD remove worktree $WT_PR [detached, unlocked] (squash-merged per gh (#42))"
chk "merged PR head dry-run preserves worktree" "$([ -d "$WT_PR" ]; echo $?)"

: > "$SEAM_LOG"
SW_PR_JSON="$TMPD_P/sweep-pr.json"
KIT_CONFIG_ROOT="$OP_CFG" "$WRAP" sweep --apply --worktrees --json "$R2" > "$SW_PR_JSON" 2>/dev/null; rc=$?
chk "merged PR head sweep exits 0" "$rc"
chk "merged PR head worktree is removed" "$([ ! -e "$WT_PR" ]; echo $?)"
chk "merged PR head sweep JSON records pr=42, pr_state=MERGED, workspace_rm=ok" \
  "$(jq -e --arg wt "$WT_PR" --arg tip "$PR_SHA" '
    .repos[0].rows[] | select(.kind == "worktree" and .path == $wt)
      | .branch == null and .verdict == "removed" and .pr == 42 and .pr_state == "MERGED"
        and .workspace_rm == "ok" and .deleted_tip == $tip
  ' "$SW_PR_JSON" >/dev/null 2>&1; echo $?)"
chk "merged PR head triggers workspace_rm hook once" \
  "$([ "$(wc -l < "$SEAM_LOG" | tr -d ' ')" -eq 1 ]; echo $?)"
unset GH_STUB_MERGED_ALL

# ===========================================================================
echo "=== 04 unsafe detached worktrees: unmerged, dirty, locked, busy, fresh, bisect ==="
# ===========================================================================
R3="$(mk_det_repo guards)"

# 4a. Unmerged/unreachable commit -> SKIPPED
WT_UNM="$TMPD_P/wt-det-unmerged"
old_git -C "$R3" worktree add -q --detach "$WT_UNM" origin/main >/dev/null 2>&1
echo unmerged > "$WT_UNM/unm.txt"
git -C "$WT_UNM" add unm.txt
old_git -C "$WT_UNM" commit -q -m "wip: unmerged"
age_wt "$WT_UNM"

# 4b. Dirty detached worktree at origin/main -> SKIPPED
WT_DIRTY="$TMPD_P/wt-det-dirty"
old_git -C "$R3" worktree add -q --detach "$WT_DIRTY" origin/main >/dev/null 2>&1
echo dirty > "$WT_DIRTY/dirty.txt"
age_wt "$WT_DIRTY"

# 4c. Locked detached worktree at origin/main (plain lock, no pid) -> SKIPPED
WT_LOCK="$TMPD_P/wt-det-locked"
old_git -C "$R3" worktree add -q --detach "$WT_LOCK" origin/main >/dev/null 2>&1
git -C "$R3" worktree lock "$WT_LOCK" >/dev/null 2>&1
age_wt "$WT_LOCK"

# 4d. Fresh (idle < 60m) detached worktree at origin/main -> SKIPPED in unscoped sweep
WT_FRESH="$TMPD_P/wt-det-fresh"
git -C "$R3" worktree add -q --detach "$WT_FRESH" origin/main >/dev/null 2>&1

# 4e. Sequencer/bisect in progress on detached HEAD at origin/main -> SKIPPED
WT_SEQ="$TMPD_P/wt-det-seq"
old_git -C "$R3" worktree add -q --detach "$WT_SEQ" origin/main >/dev/null 2>&1
age_wt "$WT_SEQ"
SEQ_GD="$(git -C "$WT_SEQ" rev-parse --path-format=absolute --git-dir)"
printf 'main\n' > "$SEQ_GD/BISECT_START"

# 4f. Busy detached worktree at origin/main (live process cwd inside) -> SKIPPED
WT_BUSY="$TMPD_P/wt-det-busy"
old_git -C "$R3" worktree add -q --detach "$WT_BUSY" origin/main >/dev/null 2>&1
age_wt "$WT_BUSY"
BUSY_PID=""
if command -v lsof >/dev/null 2>&1; then
  ( cd "$WT_BUSY" && exec sleep 30 ) </dev/null >/dev/null 2>&1 &
  BUSY_PID="$!"
  sleep 0.2
fi

out="$("$WRAP" apply --apply --worktrees "$R3" 2>&1)"; rc=$?
if [ -n "$BUSY_PID" ]; then
  kill "$BUSY_PID" 2>/dev/null || true
  wait "$BUSY_PID" 2>/dev/null || true
fi

chk "guards apply exits 0" "$rc"
chk_has "unmerged detached worktree skipped with exact message" "$out" \
  "SKIP $WT_UNM: detached HEAD (removal could orphan the commit)"
chk "unmerged detached worktree preserved" "$([ -d "$WT_UNM" ]; echo $?)"

chk_has "dirty detached worktree skipped as dirty" "$out" \
  "SKIP $WT_DIRTY: dirty (another session's work stays)"
chk "dirty detached worktree preserved" "$([ -d "$WT_DIRTY" ]; echo $?)"

chk_has "locked detached worktree skipped as locked" "$out" \
  "SKIP $WT_LOCK: detached HEAD, locked (leave it)"
chk "locked detached worktree preserved" "$([ -d "$WT_LOCK" ]; echo $?)"

chk_has "fresh detached worktree skipped inside 60m grace" "$out" \
  "SKIP $WT_FRESH: detached HEAD, fresh worktree, idle "
chk "fresh detached worktree preserved" "$([ -d "$WT_FRESH" ]; echo $?)"

chk_has "bisect detached worktree skipped" "$out" \
  "SKIP $WT_SEQ: detached HEAD (a merge, rebase, cherry-pick, revert or bisect is in progress)"
chk "bisect detached worktree preserved" "$([ -d "$WT_SEQ" ]; echo $?)"

if [ -n "$BUSY_PID" ]; then
  chk_has "busy detached worktree skipped as busy" "$out" \
    "SKIP $WT_BUSY: busy, held by pid "
  chk "busy detached worktree preserved" "$([ -d "$WT_BUSY" ]; echo $?)"
fi

# 4g. Explicit --own removes a fresh detached worktree at origin/main immediately
out="$("$WRAP" apply --apply --own "$WT_FRESH" "$R3" 2>&1)"; rc=$?
chk "--own apply on fresh detached worktree exits 0" "$rc"
chk "--own apply removes named fresh detached worktree" "$([ ! -e "$WT_FRESH" ]; echo $?)"

# ===========================================================================
echo "=== 05 reflog-only unmerged commit kept; reflog commit reachable from branch swept ==="
# ===========================================================================
R4="$(mk_det_repo reflog)"

# 5a. Detached worktree makes commit X, then detaches back to origin/main: X lives only in
# logs/HEAD reflog, so removal MUST SKIP and preserve X.
WT_RF_KEEP="$TMPD_P/wt-det-reflog-unmerged"
old_git -C "$R4" worktree add -q --detach "$WT_RF_KEEP" origin/main >/dev/null 2>&1
echo "orphan-risk" > "$WT_RF_KEEP/orphan.txt"
git -C "$WT_RF_KEEP" add orphan.txt
old_git -C "$WT_RF_KEEP" commit -q -m "wip: detached commit X"
ORPHAN_SHA="$(git -C "$WT_RF_KEEP" rev-parse HEAD)"
old_git -C "$WT_RF_KEEP" checkout -q --detach origin/main >/dev/null 2>&1
age_wt "$WT_RF_KEEP"

# 5b. Detached worktree makes commit Y that IS saved on a local branch, then detaches back
# to origin/main: Y is reachable from refs/heads/saved-y, so worktree IS safely swept.
WT_RF_OK="$TMPD_P/wt-det-reflog-saved"
old_git -C "$R4" worktree add -q --detach "$WT_RF_OK" origin/main >/dev/null 2>&1
echo "saved-y" > "$WT_RF_OK/saved.txt"
git -C "$WT_RF_OK" add saved.txt
old_git -C "$WT_RF_OK" commit -q -m "feat: saved commit Y"
SAVED_SHA="$(git -C "$WT_RF_OK" rev-parse HEAD)"
git -C "$R4" branch saved-y "$SAVED_SHA"
old_git -C "$WT_RF_OK" checkout -q --detach origin/main >/dev/null 2>&1
age_wt "$WT_RF_OK"

out="$("$WRAP" apply --apply --worktrees "$R4" 2>&1)"; rc=$?
chk "reflog guard apply exits 0" "$rc"
chk_has "reflog-only unmerged commit X is skipped with reflog reason" "$out" \
  "SKIP $WT_RF_KEEP: detached HEAD (reflog holds unmerged commit ${ORPHAN_SHA:0:7})"
chk "reflog-only unmerged detached worktree preserved" "$([ -d "$WT_RF_KEEP" ]; echo $?)"
chk "commit X remains reachable in preserved worktree reflog" \
  "$(git -C "$WT_RF_KEEP" rev-parse --verify --quiet "${ORPHAN_SHA}^{commit}" >/dev/null 2>&1; echo $?)"
chk "detached worktree whose reflog commit Y is saved on a branch is removed" \
  "$([ ! -e "$WT_RF_OK" ]; echo $?)"
chk_has "reflog-saved detached worktree logs removal" "$out" \
  "[APPLY] remove worktree $WT_RF_OK [detached, unlocked] (ancestor of origin/main)"

echo
if [ "$FAIL" -gt 0 ]; then
  echo "test-wrap-detached-sweep: $PASS passed, $FAIL FAILED of $TOTAL" >&2
  exit 1
fi
echo "test-wrap-detached-sweep: all $PASS passed"
