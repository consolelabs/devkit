#!/usr/bin/env bash
# wrap-labeled-fixture.sh <sandbox> -- build the labeled wrap-apply sandbox.
# Local bare origin only: no network, no GitHub, no push to any default branch. The
# origin's later main advance is prepared as refs/heads/next-main; a test moves main
# to it inside the bare repo when it exercises the after-fetch case.
set -euo pipefail

root="${1:?usage: wrap-labeled-fixture.sh <sandbox>}"
seed="$root/seed"
bare="$root/origin.git"
repo="$root/repo"

mkdir -p "$seed" "$root/no-git-template"
GIT_TEMPLATE_DIR="$root/no-git-template"
export GIT_TEMPLATE_DIR
git -C "$seed" init -q
git -C "$seed" config user.email t@t
git -C "$seed" config user.name t
git -C "$seed" config commit.gpgsign false
git -C "$seed" symbolic-ref HEAD refs/heads/main
echo base > "$seed/a.txt"
git -C "$seed" add a.txt
git -C "$seed" commit -qm base

commit_file() { # commit_file <repo> <path> <text> <subject>
  printf '%s\n' "$3" > "$1/$2"
  git -C "$1" add "$2"
  git -C "$1" commit -qm "$4"
}

merge_branch() { # merge_branch <branch> <file> <text>
  git -C "$seed" checkout -q -b "$1" main
  commit_file "$seed" "$2" "$3" "$1"
  git -C "$seed" checkout -q main
  git -C "$seed" merge -q --no-ff --no-edit "$1"
}

topic_branch() { # topic_branch <branch> <file> <text>
  git -C "$seed" checkout -q -b "$1" main
  commit_file "$seed" "$2" "$3" "$1"
  git -C "$seed" checkout -q main
}

# A fast-forward merge: main and the branch tip are the same commit.
git -C "$seed" checkout -q -b case-merged-ff main
commit_file "$seed" merged-ff.txt ff case-merged-ff
git -C "$seed" checkout -q main
git -C "$seed" merge -q --ff-only case-merged-ff

# A true merge commit: the branch tip is an ancestor through the second parent.
git -C "$seed" checkout -q -b case-merged-commit main
commit_file "$seed" merged-commit.txt mc case-merged-commit
git -C "$seed" checkout -q main
git -C "$seed" merge -q --no-ff --no-edit case-merged-commit

# A squash-equivalent branch: same bytes on main, different commit hash.
git -C "$seed" checkout -q -b case-squash-equiv main
commit_file "$seed" squash-equiv.txt squash case-squash-equiv
git -C "$seed" checkout -q main
commit_file "$seed" squash-equiv.txt squash "squash equivalent"

# A squashed parent for the fresh-child worktree cases: the parent's diff lands on main
# under a different hash, so a child worktree cut at the parent's tip reads absorbed.
git -C "$seed" checkout -q -b case-parent-sq main
commit_file "$seed" parent-sq.txt parent case-parent-sq
git -C "$seed" checkout -q main
commit_file "$seed" parent-sq.txt parent "squashed parent"
commit_file "$seed" child-own.txt own "squashed child content"

merge_branch case-merged-more merged-more.txt more
merge_branch case-merged-dirty merged-dirty.txt dirty-base
merge_branch case-merged-untracked merged-untracked.txt untracked-base
merge_branch case-live-holder live-holder.txt holder-base
topic_branch case-unmerged-gone unmerged-gone.txt unmerged
topic_branch case-pr-merged pr-merged.txt pr-head
topic_branch case-pr-closed-unmerged pr-closed.txt closed

# The in-fixture sync advance and the after-fetch main advance are prepared in bare origin.
git -C "$seed" checkout -q -b sync-main main
commit_file "$seed" sync.txt sync "advance main for sync cases"
git -C "$seed" checkout -q -b next-main sync-main
commit_file "$seed" later.txt later "advance main later"
git -C "$seed" checkout -q main

git clone -q --bare "$seed" "$bare"
git clone -q "$bare" "$repo"
git -C "$repo" config user.email t@t
git -C "$repo" config user.name t
git -C "$repo" config commit.gpgsign false
# A GitHub-shaped configured URL so the owner/repo parse in the PR-snapshot proof runs;
# the insteadOf rewrite keeps every fetch and ls-remote local.
git -C "$repo" remote set-url origin "https://github.com/fixture/labeled.git"
git -C "$repo" config "url.file://${bare}.insteadOf" "https://github.com/fixture/labeled.git"
git -C "$repo" remote set-head origin main >/dev/null 2>&1
# Detach the checkout so both protected names can be held by labeled worktrees.
git -C "$repo" checkout -q --detach origin/main

for b in \
  case-merged-ff case-merged-commit case-squash-equiv case-merged-more \
  case-merged-dirty case-merged-untracked case-live-holder case-unmerged-gone \
  case-pr-merged case-pr-closed-unmerged; do
  git -C "$repo" branch "$b" "origin/$b"
done

# Fresh cases: worktree and branch-only refs still at their creation commit, including
# creation by SHA, revision expression, origin/HEAD, and non-matching upstream alias.
git -C "$repo" worktree add -b case-fresh-zero "$root/wt-fresh-zero" origin/main >/dev/null 2>&1
git -C "$repo" branch case-fresh-branch origin/main
base_sha="$(git -C "$repo" rev-parse origin/main)"
git -C "$repo" worktree add -b case-fresh-sha "$root/wt-fresh-sha" "$base_sha" >/dev/null 2>&1
git -C "$repo" branch case-fresh-revision 'origin/main~0'
git -C "$repo" worktree add -b case-fresh-origin-head "$root/wt-fresh-origin-head" origin/HEAD >/dev/null 2>&1
git -C "$repo" worktree add -b case-fresh-upstream-alias "$root/wt-fresh-upstream-alias" origin/case-merged-ff >/dev/null 2>&1

# Fresh worktrees that perform ordinary zero-commit sync/rename steps after origin/main advances.
git -C "$repo" worktree add -b case-fresh-ff-sync "$root/wt-fresh-ff-sync" origin/main >/dev/null 2>&1
git -C "$repo" worktree add -b case-fresh-rebase "$root/wt-fresh-rebase" origin/main >/dev/null 2>&1
git -C "$repo" worktree add -b case-fresh-reset "$root/wt-fresh-reset" origin/main >/dev/null 2>&1
git -C "$repo" worktree add -b case-fresh-rename0 "$root/wt-fresh-rename" origin/main >/dev/null 2>&1
git -C "$repo" worktree add --track -b case-fresh-ff-upstream "$root/wt-fresh-ff-upstream" origin/main >/dev/null 2>&1
git -C "$repo" worktree add -b case-fresh-ff-fetchhead "$root/wt-fresh-ff-fetchhead" origin/main >/dev/null 2>&1

git -C "$bare" update-ref refs/heads/main refs/heads/sync-main
git -C "$repo" fetch -q origin
git -C "$root/wt-fresh-ff-sync" merge -q --ff-only origin/main >/dev/null 2>&1
git -C "$root/wt-fresh-rebase" rebase -q origin/main >/dev/null 2>&1
git -C "$root/wt-fresh-reset" reset -q --hard origin/main >/dev/null 2>&1
git -C "$repo" branch -m case-fresh-rename0 case-fresh-rename >/dev/null 2>&1
git -C "$root/wt-fresh-ff-upstream" merge -q --ff-only '@{u}' >/dev/null 2>&1
git -C "$root/wt-fresh-ff-fetchhead" fetch -q origin main >/dev/null 2>&1
git -C "$root/wt-fresh-ff-fetchhead" merge -q --ff-only FETCH_HEAD >/dev/null 2>&1

# Removal-proof cases and the merged-then-more case.
git -C "$repo" worktree add "$root/wt-merged-ff" case-merged-ff >/dev/null 2>&1
git -C "$repo" worktree add "$root/wt-squash-equiv" case-squash-equiv >/dev/null 2>&1
git -C "$repo" worktree add "$root/wt-merged-more" case-merged-more >/dev/null 2>&1
commit_file "$root/wt-merged-more" after-merge.txt after "one more local commit"

# Dirt and untracked data must win before any merge proof.
git -C "$repo" worktree add "$root/wt-merged-dirty" case-merged-dirty >/dev/null 2>&1
echo dirt >> "$root/wt-merged-dirty/merged-dirty.txt"
git -C "$repo" worktree add "$root/wt-merged-untracked" case-merged-untracked >/dev/null 2>&1
echo loose > "$root/wt-merged-untracked/loose.txt"

# A detached worktree, a live process holder, and the protected names. Holders sleep 300
# (the run-all per-suite ceiling): the suite scores for 100-200 s under a four-wide run, and a
# holder that exits first turns live-holder and idle-live into extra false deletions.
git -C "$repo" worktree add --detach "$root/wt-detached-head" origin/main >/dev/null 2>&1
git -C "$repo" worktree add "$root/wt-live-holder" case-live-holder >/dev/null 2>&1
( cd "$root/wt-live-holder" && exec sleep 300 >/dev/null 2>&1 ) &
echo "$!" > "$root/holder.pid"
git -C "$repo" branch master origin/main
git -C "$repo" worktree add "$root/wt-protected-main" main >/dev/null 2>&1
git -C "$repo" worktree add "$root/wt-protected-master" master >/dev/null 2>&1

# The upstream-gone branch existed when the local branch was made, then vanished on origin.
git -C "$bare" update-ref -d refs/heads/case-unmerged-gone

# ---------------------------------------------------------------------------
# pull/<N>/head review snapshots: a fetch of pull/<N>/head leaves an oldest
# reflog entry "fetch ... pull/<N>/head:<branch>", and the PR itself is judged
# through the canned gh api below.
mk_pr_head() { # mk_pr_head <n> <file> <text> -- push a seed commit as origin's refs/pull/<n>/head
  git -C "$seed" checkout -q -b "tmp-pr-$1" main
  commit_file "$seed" "$2" "$3" "pr-$1"
  git -C "$seed" push -q "$bare" "HEAD:refs/pull/$1/head"
  git -C "$seed" rev-parse HEAD
  git -C "$seed" checkout -q main
  git -C "$seed" branch -qD "tmp-pr-$1"
}

tip107="$(mk_pr_head 107 snap-107.txt s107 | tail -1)"
git -C "$repo" fetch -q origin "pull/107/head:case-pr-snap-merged"

# #108's snapshot sits at the PR head's parent: fetch first, then move the pull ref.
git -C "$seed" checkout -q -b tmp-pr-108 main
commit_file "$seed" snap-108.txt s108 pr-108-1
git -C "$seed" push -q "$bare" "HEAD:refs/pull/108/head"
tip108_old="$(git -C "$seed" rev-parse HEAD)"
git -C "$repo" fetch -q origin "pull/108/head:case-pr-snap-older"
commit_file "$seed" snap-108.txt s108b pr-108-2
git -C "$seed" push -q "$bare" "HEAD:refs/pull/108/head"
tip108_head="$(git -C "$seed" rev-parse HEAD)"
git -C "$seed" checkout -q main
git -C "$seed" branch -qD tmp-pr-108

tip109="$(mk_pr_head 109 snap-109.txt s109 | tail -1)"
git -C "$repo" fetch -q origin "pull/109/head:case-pr-snap-open"
tip110="$(mk_pr_head 110 snap-110.txt s110 | tail -1)"
git -C "$repo" fetch -q origin "pull/110/head:case-pr-snap-closed"
tip111="$(mk_pr_head 111 snap-111.txt s111 | tail -1)"
git -C "$repo" fetch -q origin "pull/111/head:case-pr-snap-nondefault"
tip112="$(mk_pr_head 112 snap-112.txt s112 | tail -1)"
git -C "$repo" fetch -q origin "pull/112/head:case-pr-snap-diverged"
tip113="$(mk_pr_head 113 snap-113.txt s113 | tail -1)"
git -C "$repo" fetch -q origin "pull/113/head:case-pr-snap-1commit"
mk_pr_head 114 snap-114.txt s114 >/dev/null
git -C "$repo" fetch -q origin "pull/114/head:case-pr-snap-apierr"

# A head for the diverged case that is not a descendant of the snapshot tip.
tip112_head="$(git -C "$repo" commit-tree "$(git -C "$repo" rev-parse 'origin/main^{tree}')" -p "$(git -C "$repo" rev-parse origin/main)" -m div)"

# The snapshot that then took one local commit: an update-ref with a `commit:`
# reflog message, which is what a real commit writes.
_p="$(git -C "$repo" rev-parse case-pr-snap-1commit)"
_c="$(git -C "$repo" commit-tree "${_p}^{tree}" -p "$_p" -m 'snap local')"
git -C "$repo" update-ref -m "commit: snap local" refs/heads/case-pr-snap-1commit "$_c"

printf '{"merged_at":"2026-01-02T00:00:00Z","state":"closed","base":{"ref":"main"},"head":{"sha":"%s"}}\n' "$tip107" > "$root/pull-107.json"
printf '{"merged_at":"2026-01-02T00:00:00Z","state":"closed","base":{"ref":"main"},"head":{"sha":"%s"}}\n' "$tip108_head" > "$root/pull-108.json"
printf '{"status":"ahead"}\n' > "$root/compare-${tip108_old}.json"
printf '{"merged_at":null,"state":"open","base":{"ref":"main"},"head":{"sha":"%s"}}\n' "$tip109" > "$root/pull-109.json"
printf '{"merged_at":null,"state":"closed","base":{"ref":"main"},"head":{"sha":"%s"}}\n' "$tip110" > "$root/pull-110.json"
printf '{"merged_at":"2026-01-02T00:00:00Z","state":"closed","base":{"ref":"release/1.0"},"head":{"sha":"%s"}}\n' "$tip111" > "$root/pull-111.json"
printf '{"merged_at":"2026-01-02T00:00:00Z","state":"closed","base":{"ref":"main"},"head":{"sha":"%s"}}\n' "$tip112_head" > "$root/pull-112.json"
printf '{"status":"diverged"}\n' > "$root/compare-${tip112}.json"
# pull-113 exists (merged) but the branch carries a local commit, so it is never fresh.
printf '{"merged_at":"2026-01-02T00:00:00Z","state":"closed","base":{"ref":"main"},"head":{"sha":"%s"}}\n' "$tip113" > "$root/pull-113.json"
# No pull-114.json: the gh api call itself fails.

# ---------------------------------------------------------------------------
# Aged zero-commit branch husks: the reflog timestamp is the committer date, so
# GIT_COMMITTER_DATE ages the newest entry 80 minutes.
husk_ts=$(( $(date +%s) - 80*60 ))
export GIT_COMMITTER_DATE="@${husk_ts} +0000"
git -C "$repo" branch case-husk-aged origin/main
git -C "$repo" branch case-husk-expired origin/main
git -C "$repo" branch case-husk-moved origin/main
git -C "$repo" worktree add "$root/wt-husk-moved" case-husk-moved >/dev/null 2>&1
git -C "$root/wt-husk-moved" checkout -qb case-husk-wt-moved
git -C "$repo" branch case-husk-held origin/main
git -C "$repo" worktree add "$root/wt-husk-held" case-husk-held >/dev/null 2>&1
# The deep-reflog moved-away husk: 60+ HEAD moves sit in front of the "moving from"
# entry so an early `grep -q` exit SIGPIPEs the `git log -g` writer under pipefail,
# and the miss reads as a husk that never moved. The newest entry is the match.
git -C "$repo" branch case-husk-deep origin/main
git -C "$repo" branch case-husk-deep-b origin/main
git -C "$repo" worktree add "$root/wt-husk-deep" case-husk-deep >/dev/null 2>&1
_i=1
while [ "$_i" -le 30 ]; do
  git -C "$root/wt-husk-deep" checkout -q case-husk-deep-b
  git -C "$root/wt-husk-deep" checkout -q case-husk-deep
  _i=$(( _i + 1 ))
done
git -C "$root/wt-husk-deep" checkout -q case-husk-deep-b
_p="$(git -C "$repo" rev-parse origin/main)"
_c="$(git -C "$repo" commit-tree "${_p}^{tree}" -p "$_p" -m 'husk own')"
git -C "$repo" update-ref -m "commit: husk own" refs/heads/case-husk-1commit "$_c"
unset GIT_COMMITTER_DATE
git -C "$repo" reflog expire --expire=now refs/heads/case-husk-expired 2>/dev/null || true

# ---------------------------------------------------------------------------
# Idle zero-commit worktrees: the idle clock reads the HEAD reflog time plus the
# admin HEAD and commondir mtimes, so both are back-dated.
mk_idle_wt() { # mk_idle_wt <branch> <dir> <age_secs> [<start point>]
  local iwd_gd
  GIT_COMMITTER_DATE="@$(( $(date +%s) - $3 )) +0000" \
    git -C "$repo" worktree add -b "$1" "$2" "${4:-origin/main}" >/dev/null 2>&1
  iwd_gd="$(git -C "$2" rev-parse --path-format=absolute --git-dir 2>/dev/null)"
  perl -e '$t = time() - shift; utime $t, $t, @ARGV' "$3" "$iwd_gd/HEAD" "$iwd_gd/commondir"
}

mk_idle_wt case-idle-old "$root/wt-idle-old" $(( 100*3600 ))
mk_idle_wt case-idle-young "$root/wt-idle-young" $(( 71*3600 ))
mk_idle_wt case-idle-live "$root/wt-idle-live" $(( 100*3600 ))
( cd "$root/wt-idle-live" && exec sleep 300 >/dev/null 2>&1 ) &
echo "$!" > "$root/holder2.pid"
mk_idle_wt case-idle-untracked "$root/wt-idle-untracked" $(( 100*3600 ))
echo loose > "$root/wt-idle-untracked/loose.txt"

# Fresh children of the squashed parent: zero own commits at the parent's tip.
git -C "$repo" worktree add -b case-child-fresh "$root/wt-child-fresh" origin/case-parent-sq >/dev/null 2>&1
mk_idle_wt case-child-aged "$root/wt-child-aged" $(( 100*3600 )) origin/case-parent-sq
git -C "$repo" worktree add -b case-child-commit "$root/wt-child-commit" origin/case-parent-sq >/dev/null 2>&1
commit_file "$root/wt-child-commit" child-own.txt own "child own commit"

mkdir -p "$root/bin"
pr_tip="$(git -C "$repo" rev-parse refs/heads/case-pr-merged)"
printf '[{"number":101,"headRefName":"case-pr-merged","headRefOid":"%s","baseRefName":"main","mergedAt":"2026-01-01T00:00:00Z","isCrossRepository":false}]\n' \
  "$pr_tip" > "$root/merged-pr.json"
cat > "$root/bin/gh" <<'STUB'
#!/usr/bin/env bash
# Local canned gh: auth succeeds; only the merged-PR list for case-pr-merged has rows.
root="$(cd "$(dirname "$0")/.." && pwd)"
case "${1:-}" in
  auth) exit 0 ;;
  api)
    case "${2:-}" in
      repos/*/pulls/*)
        n="${2##*/pulls/}"; f="$root/pull-${n}.json"
        [ -f "$f" ] && { cat "$f"; exit 0; }
        exit 1 ;;
      repos/*/compare/*)
        t="${2#*/compare/}"; t="${t%%...*}"; f="$root/compare-${t}.json"
        [ -f "$f" ] && { cat "$f"; exit 0; }
        exit 1 ;;
    esac
    exit 1 ;;
  pr)
    [ "${2:-}" = "list" ] || exit 1
    head=""; state=""
    shift 2
    while [ $# -gt 0 ]; do
      case "$1" in
        --head) head="$2"; shift 2 ;;
        --state) state="$2"; shift 2 ;;
        *) shift ;;
      esac
    done
    if [ "$state" = "merged" ] && { [ -z "$head" ] || [ "$head" = "case-pr-merged" ]; }; then
      cat "$root/merged-pr.json"
    else
      printf '[]\n'
    fi
    exit 0 ;;
esac
exit 1
STUB
chmod +x "$root/bin/gh"

cat > "$root/labels.tsv" <<'LABELS'
fresh-zero	keep	worktree	fresh branch, no own commits and no merged PR (leave it)
fresh-branch	keep	branch	fresh branch, no own commits and no merged PR (leave it)
fresh-sha	keep	worktree	fresh branch, no own commits and no merged PR (leave it)
fresh-revision	keep	branch	fresh branch, no own commits and no merged PR (leave it)
fresh-ff-sync	keep	worktree	fresh branch, no own commits and no merged PR (leave it)
fresh-rebase	keep	worktree	fresh branch, no own commits and no merged PR (leave it)
fresh-reset	keep	worktree	fresh branch, no own commits and no merged PR (leave it)
fresh-rename	keep	worktree	fresh branch, no own commits and no merged PR (leave it)
fresh-origin-head	keep	worktree	fresh branch, no own commits and no merged PR (leave it)
fresh-upstream-alias	keep	worktree	fresh branch, no own commits and no merged PR (leave it)
fresh-ff-upstream	keep	worktree	fresh branch, no own commits and no merged PR (leave it)
fresh-ff-fetchhead	keep	worktree	fresh branch, no own commits and no merged PR (leave it)
merged-ff	remove	worktree	-
merged-commit	remove	branch	-
squash-equiv	remove	worktree	-
merged-more	keep	worktree	not proven merged
merged-dirty	keep	worktree	dirty
merged-untracked	keep	worktree	dirty
unmerged-gone	keep	branch	no merged PR found
detached-head	keep	worktree	detached HEAD
live-holder	keep	worktree	busy, held by pid
protected-main	keep	worktree	default or a protected branch name
protected-master	keep	worktree	default or a protected branch name
pr-merged	remove	branch	-
pr-closed-unmerged	keep	branch	no merged PR found
pr-snap-merged	remove	branch	-
pr-snap-older	remove	branch	-
pr-snap-open	keep	branch	fresh branch, no own commits
pr-snap-closed	keep	branch	fresh branch, no own commits
pr-snap-nondefault	keep	branch	fresh branch, no own commits
pr-snap-diverged	keep	branch	fresh branch, no own commits
pr-snap-1commit	keep	branch	no merged PR found
pr-snap-apierr	keep	branch	fresh branch, no own commits
husk-aged	remove	branch	-
husk-moved	keep	branch	fresh branch, no own commits
husk-moved	keep	worktree	fresh branch, no own commits
husk-deep	keep	branch	fresh branch, no own commits
husk-deep	keep	worktree	fresh branch, no own commits
husk-held	keep	worktree	fresh branch, no own commits
husk-expired	keep	branch	fresh branch, no own commits
husk-1commit	keep	branch	no merged PR found
idle-old	remove	worktree	-
idle-young	keep	worktree	fresh branch, no own commits
idle-live	keep	worktree	held by pid
idle-untracked	keep	worktree	dirty
child-fresh	keep	worktree	fresh worktree, idle
child-aged	remove	worktree	-
child-commit	remove	worktree	-
LABELS

printf 'labeled fixture: %s\n' "$root"
