#!/usr/bin/env bash
# test-board-all-perf.sh -- parity and bad-condition stress tests for:
#   - board.sh all --help / -h short-circuit
#   - single-pass board_all.py parity vs bash fallback across 25 repos (incl. broken git states)
#   - --no-stale flag
#
# Run: bash tests/test-board-all-perf.sh
set -uo pipefail
KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BOARD_SH="$KIT_DIR/lib/board/board.sh"

PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); PASS=$((PASS+1)); echo "  PASS $1"; }
bad() { TOTAL=$((TOTAL+1)); FAIL=$((FAIL+1)); echo "  FAIL $1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | head -n 15 | sed 's/^/       /'; }

T="$(mktemp -d "${TMPDIR:-/tmp}/kit-board-all-perf.XXXXXX")" || exit 1
T="$(cd "$T" && pwd -P)"
trap 'rm -rf "$T"' EXIT

export HOME="$T/home"
export XDG_CACHE_HOME="$T/xdg-cache"
export XDG_CONFIG_HOME="$T/xdg-config"
export XDG_STATE_HOME="$T/xdg-state"
export KIT_CONFIG_OPERATOR="$T/no-operator-config"
mkdir -p "$HOME" "$XDG_CACHE_HOME" "$XDG_CONFIG_HOME" "$XDG_STATE_HOME"

echo "=== board all --help + 25-repo parity & broken git stress ==="
help_root="$(bash "$BOARD_SH" --help)"
help_all="$(bash "$BOARD_SH" all --help)"
help_all_h="$(bash "$BOARD_SH" all -h)"
if [ "$help_all" = "$help_root" ] && [ "$help_all_h" = "$help_root" ]; then
  ok "board all --help and -h match board --help byte-for-byte"
else
  bad "board all --help differs from board --help" "$(diff <(printf '%s\n' "$help_root") <(printf '%s\n' "$help_all") || true)"
fi

BROOT="$T/boards"
BREG="$T/boards.txt"
mkdir -p "$BROOT/upstream.git"
git init -q --bare "$BROOT/upstream.git"
seed_repo="$BROOT/seed"
git clone -q "$BROOT/upstream.git" "$seed_repo" 2>/dev/null
git -C "$seed_repo" config user.email t@t
git -C "$seed_repo" config user.name t
mkdir -p "$seed_repo/_meta"
printf '# Backlog\n| ID | Item | Notes | Status |\n|---|---|---|---|\n| SD-001 | Seed #u-hi #f-hi | n | queued |\n' > "$seed_repo/_meta/BACKLOG.md"
git -C "$seed_repo" add -A && git -C "$seed_repo" commit -q -m c1
echo "next" > "$seed_repo/next.txt"
git -C "$seed_repo" add -A && git -C "$seed_repo" commit -q -m c2
git -C "$seed_repo" push -q -u origin HEAD

: > "$BREG"
for i in $(seq 1 25); do
  name="$(printf 'repo-%02d' "$i")"
  rd="$BROOT/$name"
  if [ "$i" -eq 25 ]; then
    printf '%s %s/_meta/BACKLOG.md\n' "$name" "$rd" >> "$BREG"
    continue
  elif [ "$i" -eq 1 ]; then
    git clone -q "$BROOT/upstream.git" "$rd" 2>/dev/null
    git -C "$rd" reset -q --hard HEAD~1
  elif [ "$i" -eq 2 ]; then
    git clone -q "$BROOT/upstream.git" "$rd" 2>/dev/null
  elif [ "$i" -eq 3 ]; then
    git clone -q "$BROOT/upstream.git" "$rd" 2>/dev/null
    git -C "$rd" checkout -q --detach
  elif [ "$i" -eq 4 ]; then
    mkdir -p "$rd/_meta"
    git init -q "$rd"
    git -C "$rd" remote add origin "http://127.0.0.1:1/nonexistent.git"
    git -C "$rd" config user.email t@t; git -C "$rd" config user.name t
  elif [ "$i" -eq 5 ]; then
    mkdir -p "$rd/_meta"
  else
    mkdir -p "$rd/_meta"
    git init -q "$rd"
    git -C "$rd" config user.email t@t; git -C "$rd" config user.name t
  fi
  mkdir -p "$rd/_meta"
  {
    printf '# Backlog\n\n| ID | Title | Source | Target | Lane | Status |\n|----|-------|--------|--------|------|--------|\n'
    printf '| RP-%03d | **Bold** task %d #u-hi #f-hi #backend | test | TBD | normal | queued |\n' "$i" "$i"
    printf '| RP-%03d | Eval item %d #eval #u-mid #f-hi | test | TBD | tiny | queued |\n' "$((i+100))" "$i"
    printf '| RP-%03d | Active item %d deadline | test | TBD | normal | executing [in progress] |\n' "$((i+200))" "$i"
    printf '| RP-%03d | Odd status %d | test | TBD | normal | mysterious |\n' "$((i+300))" "$i"
  } > "$rd/_meta/BACKLOG.md"
  printf '%s %s/_meta/BACKLOG.md\n' "$name" "$rd" >> "$BREG"
done

# Compare board_all.py directly against bash fallback (python3 absent from PATH)
NO_PY_PATH="$T/no-py-bin"
mkdir -p "$NO_PY_PATH"
for tool in bash git awk sed grep tr paste cut cat printf dirname basename; do
  tp="$(command -v "$tool" 2>/dev/null || true)"
  [ -n "$tp" ] && ln -sf "$tp" "$NO_PY_PATH/$tool"
done

for sub_args in "board" "next" "states" "priority overview" "priority overview work" "priority overview learn" "priority matrix"; do
  # shellcheck disable=SC2086 # word-split intentional
  py_out="$(bash "$BOARD_SH" all $sub_args --registry "$BREG" 2>&1)"
  py_rc=$?
  # shellcheck disable=SC2086 # word-split intentional
  sh_out="$(PATH="$NO_PY_PATH" bash "$BOARD_SH" all $sub_args --registry "$BREG" 2>&1)"
  sh_rc=$?
  if [ "$py_rc" -eq 0 ] && [ "$sh_rc" -eq 0 ] && [ "$py_out" = "$sh_out" ]; then
    ok "board all $sub_args: Python matches bash fallback byte-for-byte across 25 repos"
  else
    bad "board all $sub_args mismatch (py_rc=$py_rc sh_rc=$sh_rc)" "$(diff <(printf '%s\n' "$sh_out") <(printf '%s\n' "$py_out") || true)"
  fi
done

# BACKLOG_ID_RE is an awk pattern: alternation and POSIX classes must keep every row.
for re in 'SD-[0-9]+|RP-[0-9]+' '[[:upper:]]+-[0-9]+'; do
  py_out="$(BACKLOG_ID_RE="$re" bash "$BOARD_SH" all board --registry "$BREG" 2>&1)"
  sh_out="$(PATH="$NO_PY_PATH" BACKLOG_ID_RE="$re" bash "$BOARD_SH" all board --registry "$BREG" 2>&1)"
  if [ "$py_out" = "$sh_out" ] && grep -q 'RP-006' <<<"$py_out"; then ok "BACKLOG_ID_RE='$re' keeps the rows"
  else bad "BACKLOG_ID_RE='$re' lost rows"; fi
done

nostale_out="$(bash "$BOARD_SH" all board --no-stale --registry "$BREG" 2>&1)"
if grep -q 'STALE' <<<"$nostale_out"; then
  bad "--no-stale still emitted STALE marker/trailer"
else
  ok "--no-stale skips STALE marker and trailer"
fi

echo
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
