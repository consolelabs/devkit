#!/usr/bin/env bash
# test-job-count.sh -- pins what makes parallel suites safe on Linux.
#
#   1. job_count (tests/lib/job-count.sh): an empty or `auto` request is the core count capped
#      at 4 on Linux, as on macOS; an explicit number is used as is. Platform and core count are
#      faked with uname and nproc shims, so the result does not depend on this host.
#   2. The suites that used to write into the checkout no longer do: one staged a planted file
#      into the real index, one pinned the mtimes of tracked fixtures. The negative controls for
#      this write, so they run in a throwaway repo, never in this checkout. The real suites run
#      from a private clone of this checkout, so a parallel sibling suite cannot disturb the
#      check. No mutating git call lands in the repo, and the tracked files (content and mtime),
#      the untracked files and the index come out as they went in.
#   3. The suite that flaked on ubuntu has no early-exit pipe left: a producer piped into a
#      quiet grep under pipefail dies of SIGPIPE when the grep exits on its first match.
#
# Every check runs once against the real code and once against a deliberately broken stand-in,
# which must be flagged (the negative controls).
#
# Run: bash tests/test-job-count.sh
set -uo pipefail
KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
JC="$KIT_DIR/tests/lib/job-count.sh"

PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "ok - $1"; }
no() { FAIL=$((FAIL + 1)); echo "NOT ok - $1"; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/dk-job-count-test.XXXXXX")" || exit 1
TMP="$(cd "$TMP" && pwd -P)"
trap 'rm -rf "$TMP"' EXIT

# ---- 1. job_count ------------------------------------------------------------------------------
# platform <os> <cores>: a dir holding uname and nproc shims that answer as that host would.
platform() {
  local d="$TMP/plat-$1-$2"
  if [ ! -d "$d" ]; then
    mkdir -p "$d"
    printf '#!/bin/sh\necho %s\n' "$1" >"$d/uname"
    printf '#!/bin/sh\necho %s\n' "$2" >"$d/nproc"
    chmod +x "$d/uname" "$d/nproc"
  fi
  printf '%s\n' "$d"
}
# jobs <job-count.sh> <os> <cores> <request>
# shellcheck source=/dev/null
jobs() ( PATH="$(platform "$2" "$3"):$PATH"; source "$1"; job_count "$4" )

# default_misses <job-count.sh>: one line per expectation the file does not meet.
default_misses() {
  local f="$1" os cores req want got
  while read -r os cores req want; do
    [ "$req" = "-" ] && req=""
    got="$(jobs "$f" "$os" "$cores" "$req")"
    [ "$got" = "$want" ] || echo "$os/$cores cores/request '$req': got $got, want $want"
  done <<'TABLE'
Linux 16 - 4
Linux 16 auto 4
Linux 3 - 3
Linux 1 - 1
Darwin 14 - 4
Darwin 2 auto 2
Linux 16 1 1
Linux 16 7 7
Linux 2 12 12
TABLE
}

MISSES="$(default_misses "$JC")"
if [ -z "$MISSES" ]; then
  ok "job_count: Linux defaults to the core count capped at 4, like macOS; explicit numbers pass through"
else
  no "job_count default is wrong: $MISSES"
fi

# NC: the old default (one worker on anything but macOS) must be caught by the same table.
OLD="$TMP/job-count-old.sh"
sed 's/^    jobs=auto$/    case "$(uname -s)" in Darwin) jobs=auto ;; *) jobs=1 ;; esac/' "$JC" >"$OLD"
if cmp -s "$JC" "$OLD"; then
  no "NC: the stand-in with the old Linux default was not built (the default line moved)"
elif [ -n "$(default_misses "$OLD")" ]; then
  ok "NC: a Linux default of 1 is flagged by the same table"
else
  no "NC: a Linux default of 1 passed the table"
fi

# ---- 2. the suites that used to write into the checkout ---------------------------------------
# A shim ahead of git on PATH logs every call as "<cwd>|<args>" and runs the real one.
REAL_GIT="$(command -v git)"
SHIM="$TMP/shim"; mkdir -p "$SHIM"
cat >"$SHIM/git" <<SH
#!/bin/sh
printf '%s|%s\n' "\$(pwd -P)" "\$*" >>"\$GIT_CALL_LOG"
exec "$REAL_GIT" "\$@"
SH
chmod +x "$SHIM/git"

# repo_writes <log> <repo>: the git calls in <log> that change <repo>, one per line.
repo_writes() {
  local repo="$2"
  local cwd args dir verb tok skip
  while IFS='|' read -r cwd args; do
    dir="$cwd"; verb=""; skip=0
    # shellcheck disable=SC2086  # reason: split the logged args on spaces
    set -- $args
    for tok in "$@"; do
      if [ "$skip" = c ]; then dir="$(cd "$cwd" && cd "$tok" 2>/dev/null && pwd -P)"; skip=0; continue; fi
      if [ "$skip" = 1 ]; then skip=0; continue; fi
      case "$tok" in -C) skip=c ;; -c) skip=1 ;; -*) ;; *) verb="$tok"; break ;; esac
    done
    case "$dir" in "$repo"|"$repo"/*) ;; *) continue ;; esac
    case "$verb" in
      add|rm|mv|reset|checkout|switch|restore|stash|commit|clean|update-index|apply|merge|rebase|cherry-pick|branch|tag|am|pull|fetch|gc)
        printf '%s\n' "$cwd: git $args" ;;
    esac
  done <"$1"
}

# fingerprint <repo>: what a suite must leave as it found it (tracked and untracked files, the index).
fingerprint() {
  git -C "$1" status --porcelain=v1 -uall
  git -C "$1" ls-files -s | cksum
}
# mtimes <repo>: "<seconds> <path>" for every tracked file, so a pin to an older time shows up too.
mtimes() {
  local fmt='%Y %n'
  stat -c "$fmt" / >/dev/null 2>&1 || fmt=''
  if [ -n "$fmt" ]; then git -C "$1" ls-files -z | (cd "$1" && xargs -0 stat -c "$fmt" 2>/dev/null)
  else git -C "$1" ls-files -z | (cd "$1" && xargs -0 stat -f '%m %N' 2>/dev/null)
  fi
}
# touched <repo> <marker>: tracked files written since <marker> was made. The index is judged by what it
# holds (fingerprint's ls-files -s checksum and status) and by the git calls that write it (repo_writes),
# never by the mtime of .git/index: any read-only git call, the final `git status` of fingerprint or a
# parallel suite in the same checkout, rewrites the stat cache after a ctime-only change and moves that
# mtime without changing a byte of what is staged.
touched() {
  local f
  while IFS= read -r -d '' f; do
    [ "$1/$f" -nt "$2" ] && printf '%s\n' "$f"
  done < <(git -C "$1" ls-files -z)
  return 0
}

# leaves_repo_alone <repo> <suite>: runs the suite and prints how it disturbed <repo>, if it did.
leaves_repo_alone() {
  local repo="$1" suite="$2" marker log before after times_before times_after
  marker="$TMP/marker.$$.$RANDOM"; log="$TMP/git-calls.$$.$RANDOM"; : >"$log"
  fingerprint "$repo" >/dev/null; before="$(fingerprint "$repo")"; times_before="$(mtimes "$repo")"
  touch "$marker"; sleep 1
  PATH="$SHIM:$PATH" GIT_CALL_LOG="$log" bash "$suite" >/dev/null 2>&1
  after="$(fingerprint "$repo")"; times_after="$(mtimes "$repo")"
  [ "$times_before" = "$times_after" ] || echo "mtime changed: $(diff <(echo "$times_before") <(echo "$times_after") | grep '^>' | head -3 | tr '\n' ' ')"
  repo_writes "$log" "$repo"
  [ "$before" = "$after" ] || echo "tree changed: $(diff <(echo "$before") <(echo "$after") | head -5 | tr '\n' ' ')"
  touched "$repo" "$marker" | sed 's/^/written: /'
}

# The real suites only read the repo they sit in. They run from a private clone, never this checkout:
# a sibling suite running in parallel in this checkout (refreshing .git/index, leaving a temp file)
# would otherwise read as a disturbance by these suites. A clone holds committed content, which is
# all they read.
ISO="$TMP/iso"
if ! git clone -q --local --no-checkout "$KIT_DIR" "$ISO" 2>/dev/null || ! git -C "$ISO" checkout -q HEAD 2>/dev/null; then
  no "could not clone $KIT_DIR to run the real suites in isolation"
fi
for suite in tests/test-lint-scattered-ids.sh lib/session/observe/tests/smoke.sh; do
  DISTURBED="$(leaves_repo_alone "$ISO" "$ISO/$suite")"
  if [ -z "$DISTURBED" ]; then
    ok "$suite leaves the repo tree and index alone"
  else
    no "$suite disturbed the repo: $DISTURBED"
  fi
done

# The negative controls write, so they run against a throwaway repo and never touch this checkout.
NC_REPO="$TMP/nc-repo"
mkdir -p "$NC_REPO/hooks"
git -C "$NC_REPO" init -q 2>/dev/null
printf '1\n' >"$NC_REPO/VERSION"
git -C "$NC_REPO" add VERSION

# NC: a stand-in that stages a file into the index the way the old suite did is flagged.
cat >"$TMP/plant.sh" <<SH
#!/usr/bin/env bash
cd "$NC_REPO" || exit 1
printf '# planted\n' >hooks/zzz-job-count-nc-fixture.sh
git add hooks/zzz-job-count-nc-fixture.sh
git rm --cached -q hooks/zzz-job-count-nc-fixture.sh
rm -f hooks/zzz-job-count-nc-fixture.sh
SH
NC_OUT="$(leaves_repo_alone "$NC_REPO" "$TMP/plant.sh")"
if printf '%s\n' "$NC_OUT" | grep -q 'git add'; then
  ok "NC: staging a file into the index is flagged"
else
  no "NC: the planting stand-in went unnoticed: $NC_OUT"
fi

# NC: pinning the mtime of a tracked file, as the old fixture setup did, is flagged.
printf '#!/usr/bin/env bash\ntouch -t 202001010000 "%s/VERSION"\n' "$NC_REPO" >"$TMP/pin.sh"
PIN_OUT="$(leaves_repo_alone "$NC_REPO" "$TMP/pin.sh")"
if printf '%s\n' "$PIN_OUT" | grep -q 'mtime changed: .*VERSION'; then
  ok "NC: a tracked file with a pinned mtime is flagged"
else
  no "NC: the mtime pin stand-in went unnoticed: $PIN_OUT"
fi

# NC: a suite that does nothing must not read as a disturbance because git settled a racy index. A repo
# whose files and index were written in the same second keeps "racily clean" entries; the first `git status`
# after the clock moves on rewrites .git/index to resolve them, which used to read as "written: .git/index".
RACY_REPO="$TMP/racy-repo"
mkdir -p "$RACY_REPO"; git -C "$RACY_REPO" init -q 2>/dev/null
printf '1\n' >"$RACY_REPO/VERSION"; git -C "$RACY_REPO" add VERSION
printf '#!/usr/bin/env bash\nexit 0\n' >"$TMP/noop.sh"
RACY_OUT="$(leaves_repo_alone "$RACY_REPO" "$TMP/noop.sh")"
if [ -z "$RACY_OUT" ]; then
  ok "a no-op suite on a freshly written repo is not flagged for a stat-cache refresh of the index"
else
  no "a stat-cache refresh was reported as a disturbance: $RACY_OUT"
fi

# NC: staging with the real git binary, past the shim, still shows in what the index holds.
printf '#!/usr/bin/env bash\ncd "%s" || exit 1\nprintf x >zzz-staged-nc.txt\n"%s" add zzz-staged-nc.txt\n' "$NC_REPO" "$REAL_GIT" >"$TMP/stage.sh"
STAGE_OUT="$(leaves_repo_alone "$NC_REPO" "$TMP/stage.sh")"
if printf '%s\n' "$STAGE_OUT" | grep -q 'tree changed: .*zzz-staged-nc.txt'; then
  ok "NC: staging past the git shim is flagged through the index contents"
else
  no "NC: a staged file went unnoticed: $STAGE_OUT"
fi
git -C "$NC_REPO" rm -q --cached zzz-staged-nc.txt 2>/dev/null; rm -f "$NC_REPO/zzz-staged-nc.txt"

# ---- 3. early-exit pipes in the suite that flaked ---------------------------------------------
# early_exit_sites <file>: lines that pipe a producer other than printf or echo into a quiet grep.
early_exit_sites() {
  grep -nE '\|[[:space:]]*grep[^|;&]* -[A-Za-z]*q' "$1" | grep -vE '(printf|echo)[^|]*\|[[:space:]]*grep|^[0-9]+:[[:space:]]*#' || true
}
SITES="$(early_exit_sites "$KIT_DIR/tests/test-understanding-wiring.sh")"
if [ -z "$SITES" ]; then
  ok "the wiring suite captures producer output before a quiet grep reads it"
else
  no "the wiring suite pipes a producer into a quiet grep: $SITES"
fi
SELF_SITES="$(early_exit_sites "${BASH_SOURCE[0]}")"
if [ -z "$SELF_SITES" ]; then
  ok "this suite has no producer piped into a quiet grep"
else
  no "this suite pipes a producer into a quiet grep: $SELF_SITES"
fi
printf 'x="$(cat f)"\ngrep -A9 head f | grep -qi tail || RC=1\n' >"$TMP/old-site.sh"
if [ -n "$(early_exit_sites "$TMP/old-site.sh")" ]; then
  ok "NC: a producer piped into a quiet grep is flagged"
else
  no "NC: the early-exit pipe stand-in was not flagged"
fi

echo "---"
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
