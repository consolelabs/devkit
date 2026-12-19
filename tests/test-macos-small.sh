#!/usr/bin/env bash
# test-macos-small.sh -- the small macOS job's list (tests/lib/macos-small.sh) names only suites
# that exist, and adds the bypass suites only for a diff that touches them.
# always: deleting or renaming a suite can leave the macOS list naming a file that is gone
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIST="$DIR/tests/lib/macos-small.sh"

PASS=0
FAIL=0
ok() { echo "  ok: $*"; PASS=$((PASS + 1)); }
no() { echo "  FAIL: $*" >&2; FAIL=$((FAIL + 1)); }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/kit-mac-small.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
# shellcheck source=tests/lib/suites.sh
source "$DIR/tests/lib/suites.sh"

# Every listed path, bypass suites included (no base adds them), is a suite on disk.
missing_in() {
  local root="$1" s out=""
  for s in $(env -u PR_BASE_SHA bash "$root/tests/lib/macos-small.sh" --list); do
    { is_suite "$s" && [ -f "$root/$s" ] && ! grep -q '^# runner:' "$root/$s"; } || out="$out $s"
  done
  printf '%s' "$out"
}
missing="$(missing_in "$DIR")"
if [ -z "$missing" ]; then ok "every listed suite exists"; else no "listed but not a suite on disk:$missing"; fi

# Negative control: a copy of the tree missing one listed suite is reported.
mkdir -p "$TMP/copy/tests/lib"
cp "$LIST" "$TMP/copy/tests/lib/"
for s in $(env -u PR_BASE_SHA bash "$LIST" --list); do : >"$TMP/copy/$s"; done
rm -f "$TMP/copy/tests/test-install-mods.sh"
gone="$(missing_in "$TMP/copy")"
if [ "$gone" = " tests/test-install-mods.sh" ]; then ok "a removed suite is reported"; else no "removed suite not reported (got '$gone')"; fi

# The bypass suites follow the diff. Scratch repo: the list script reads git from its own root.
R="$TMP/repo"
mkdir -p "$R/tests/lib"
cp "$LIST" "$R/tests/lib/"
git -C "$TMP" init -q -b master repo
git -C "$R" config user.name t
git -C "$R" config user.email t@example.com
git -C "$R" add -A
git -C "$R" commit -q -m init
bypass_count() {
  local path="$1" base
  base="$(git -C "$R" rev-parse HEAD)"
  mkdir -p "$R/$(dirname "$path")"
  printf '%s\n' "$RANDOM" >>"$R/$path"
  git -C "$R" add -- "$path"
  git -C "$R" commit -q -m "touch $path"
  PR_BASE_SHA="$base" bash "$R/tests/lib/macos-small.sh" --list | grep -c 'ship-gate-bypasses'
}
for p in tests/test-ship-gate-bypasses.sh tests/test-ship-gate-bypasses-merge.sh \
  tests/fixtures/ship-gate-bypasses/merge.txt tests/lib/ship-gate-bypasses.sh; do
  n="$(bypass_count "$p")"
  if [ "$n" = 2 ]; then ok "diff touching $p adds both bypass suites"; else no "$p: $n bypass suites, want 2"; fi
done
n="$(bypass_count install.sh)"
if [ "$n" = 0 ]; then ok "an install.sh diff adds no bypass suite"; else no "install.sh: $n bypass suites, want 0"; fi
n="$(PR_BASE_SHA=deadbeef bash "$R/tests/lib/macos-small.sh" --list | grep -c 'ship-gate-bypasses')"
if [ "$n" = 2 ]; then ok "an unreadable base adds both bypass suites"; else no "bad base: $n, want 2"; fi

# run-all.sh --suites runs exactly the listed files, and refuses a list naming a missing one.
printf 'tests/test-job-count.sh\n' >"$TMP/one"
got="$(bash "$DIR/tests/run-all.sh" --suites "$TMP/one" --list)"
if [ "$got" = "tests/test-job-count.sh" ]; then ok "run-all --suites selects the listed suite"; else no "run-all --suites picked '$got'"; fi
printf 'tests/test-job-count.sh\ntests/test-gone.sh\n' >"$TMP/bad"
if out="$(bash "$DIR/tests/run-all.sh" --suites "$TMP/bad" --list 2>&1)"; then
  no "run-all --suites accepted a missing suite ($out)"
else
  ok "run-all --suites refuses a missing suite"
fi

echo ""
if [ "$FAIL" -gt 0 ]; then
  echo "test-macos-small: $PASS passed, $FAIL FAILED" >&2
  exit 1
fi
echo "test-macos-small: all $PASS passed"
