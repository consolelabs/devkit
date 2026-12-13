#!/usr/bin/env bash
# test-job-count.sh -- pins what makes parallel suites safe on Linux.
#
#   1. job_count (tests/lib/job-count.sh): an empty or `auto` request is the core count capped
#      at 4 on Linux, as on macOS; an explicit number is used as is. Platform and core count are
#      faked with uname and nproc shims, so the result does not depend on this host.
#   2. The suites that used to write into the checkout no longer do: one staged a planted file
#      into the real index, one pinned the mtimes of tracked fixtures. No mutating git call
#      lands in this checkout, and the tracked files (content and mtime), the untracked files
#      and the index come out as they went in.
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

# ---- 2. the suite that used to plant a file in the real index ---------------------------------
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

# fingerprint: what a suite must leave as it found it (tracked and untracked files, the index).
fingerprint() {
  git -C "$KIT_DIR" status --porcelain=v1 -uall
  git -C "$KIT_DIR" ls-files -s | cksum
}
# mtimes: "<seconds> <path>" for every tracked file, so a pin to an older time shows up too.
mtimes() {
  local fmt='%Y %n'
  stat -c "$fmt" / >/dev/null 2>&1 || fmt=''
  if [ -n "$fmt" ]; then git -C "$KIT_DIR" ls-files -z | (cd "$KIT_DIR" && xargs -0 stat -c "$fmt" 2>/dev/null)
  else git -C "$KIT_DIR" ls-files -z | (cd "$KIT_DIR" && xargs -0 stat -f '%m %N' 2>/dev/null)
  fi
}
# touched <marker>: tracked files written since <marker> was made, plus the index itself.
touched() {
  local f
  while IFS= read -r -d '' f; do
    [ "$KIT_DIR/$f" -nt "$1" ] && printf '%s\n' "$f"
  done < <(git -C "$KIT_DIR" ls-files -z)
  f="$(git -C "$KIT_DIR" rev-parse --absolute-git-dir)/index"
  [ "$f" -nt "$1" ] && printf '%s\n' "$f"
  return 0
}

# leaves_repo_alone <suite>: runs the suite and prints how it disturbed this checkout, if it did.
leaves_repo_alone() {
  local suite="$1" marker log before after times_before times_after
  marker="$(mktemp "$TMP/marker.XXXXXX")"; log="$TMP/git-calls.$$.$RANDOM"; : >"$log"
  fingerprint >/dev/null; before="$(fingerprint)"; times_before="$(mtimes)"
  touch "$marker"; sleep 1
  PATH="$SHIM:$PATH" GIT_CALL_LOG="$log" bash "$suite" >/dev/null 2>&1
  after="$(fingerprint)"; times_after="$(mtimes)"
  [ "$times_before" = "$times_after" ] || echo "mtime changed: $(diff <(echo "$times_before") <(echo "$times_after") | grep '^>' | head -3 | tr '\n' ' ')"
  repo_writes "$log" "$KIT_DIR"
  [ "$before" = "$after" ] || echo "tree changed: $(diff <(echo "$before") <(echo "$after") | head -5 | tr '\n' ' ')"
  touched "$marker" | sed 's/^/written: /'
}

for suite in tests/test-lint-scattered-ids.sh lib/session/observe/tests/smoke.sh; do
  DISTURBED="$(leaves_repo_alone "$KIT_DIR/$suite")"
  if [ -z "$DISTURBED" ]; then
    ok "$suite leaves the repo tree and index alone"
  else
    no "$suite disturbed the repo: $DISTURBED"
  fi
done

# NC: a stand-in that stages a file into the real index the way the old suite did is flagged.
cat >"$TMP/plant.sh" <<SH
#!/usr/bin/env bash
cd "$KIT_DIR" || exit 1
printf '# planted\n' >hooks/zzz-job-count-nc-fixture.sh
git add hooks/zzz-job-count-nc-fixture.sh
git rm --cached -q hooks/zzz-job-count-nc-fixture.sh
rm -f hooks/zzz-job-count-nc-fixture.sh
SH
NC_OUT="$(leaves_repo_alone "$TMP/plant.sh")"
if printf '%s\n' "$NC_OUT" | grep -q 'git add'; then
  ok "NC: staging a file into the real index is flagged"
else
  no "NC: the planting stand-in went unnoticed: $NC_OUT"
fi
[ -z "$(git -C "$KIT_DIR" ls-files -- hooks/zzz-job-count-nc-fixture.sh)" ] && [ ! -e "$KIT_DIR/hooks/zzz-job-count-nc-fixture.sh" ] \
  || no "NC cleanup left the planted fixture behind"

# NC: pinning the mtime of a tracked file, as the old fixture setup did, is flagged.
printf '#!/usr/bin/env bash\ntouch -t 202001010000 "%s/VERSION"\n' "$KIT_DIR" >"$TMP/pin.sh"
PIN_OUT="$(leaves_repo_alone "$TMP/pin.sh")"
if printf '%s\n' "$PIN_OUT" | grep -q 'mtime changed: .*VERSION'; then
  ok "NC: a tracked file with a pinned mtime is flagged"
else
  no "NC: the mtime pin stand-in went unnoticed"
fi
touch "$KIT_DIR/VERSION"   # NC cleanup: the pin set VERSION to an older mtime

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
printf 'x="$(cat f)"\ngrep -A9 head f | grep -qi tail || RC=1\n' >"$TMP/old-site.sh"
if [ -n "$(early_exit_sites "$TMP/old-site.sh")" ]; then
  ok "NC: a producer piped into a quiet grep is flagged"
else
  no "NC: the early-exit pipe stand-in was not flagged"
fi

echo "---"
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
