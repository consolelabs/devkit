#!/usr/bin/env bash
# always: scans the whole tree for operator paths and hostnames
# test-no-personal-paths.sh -- the kit ships no operator-specific path or hostname,
# and adopt renders none into a consumer repo.
#
# Two halves:
#   1. RENDER: adopt into a throwaway repo, assert no `/Users/` string lands in any
#      file adopt wrote. lib/adopt.sh resolves KIT_ROOT to this machine's absolute
#      install path, so a template that interpolates it bakes the operator's home
#      into another repo's committed docs. KIT_REF is the portable form.
#   2. TREE: no operator path or hostname anywhere in the checkout. The kit is a
#      public repo, so a personal path is both a leak and a broken instruction for
#      every other reader.
# Every temp dir this suite makes lives under one root, removed on exit with the suite's own cleanup (a suite that forgot some left them in the host temp dir).
TEST_TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/kit-suite.XXXXXX")" || exit 1
export TMPDIR="$TEST_TMP_ROOT"
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
# Host state: install.sh, adopt.sh and the hook-log resolver write under ${XDG_STATE_HOME:-$HOME/.local/state},
# so HOME and the XDG dirs are a throwaway home that goes away on exit (tests/test-host-state-guard.sh).
ISO_HOME="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
trap 'rm -rf "$ISO_HOME"; rm -rf "${TEST_TMP_ROOT:?}"' EXIT
export HOME="$ISO_HOME" XDG_STATE_HOME="$ISO_HOME/.local/state" XDG_CACHE_HOME="$ISO_HOME/.cache" XDG_CONFIG_HOME="$ISO_HOME/.config"
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "ok - $1"; }
no() { FAIL=$((FAIL + 1)); echo "NOT ok - $1"; }

# ---------------------------------------------------------------- 1. RENDER
# Pin KIT_ROOT to a sentinel instead of trusting this machine's own install path:
# the assertion then holds wherever the suite runs, and a template that interpolates
# KIT_ROOT shows up as the sentinel rather than as a home that happens to look benign.
# Also isolate KIT_CONFIG_OPERATOR (empty dir, no kit.toml): without it, adopt.sh picks
# up this machine's real operator overlay (e.g. adopt.single_source = true), which skips
# the two-file render this check depends on -- same isolation test-adopt.sh already uses.
SENTINEL="/opt/kit-root-sentinel"
T="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1; git -C "$T" init -q
_op="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
CLAUDE_PLUGIN_ROOT="$SENTINEL" KIT_CONFIG_OPERATOR="$_op" bash lib/adopt.sh "$T" >/dev/null 2>&1
RENDERED="$(grep -rl -e "$SENTINEL" -e '/Users/' "$T" --exclude-dir=.git 2>/dev/null)"
if [ -z "$RENDERED" ]; then
  ok "adopt renders no render-time install path into the consumer repo"
else
  no "adopt baked the install path into: $(echo "$RENDERED" | tr '\n' ' ')"
fi

# The rendered kit references must still be resolvable, not merely home-free: a
# consumer shell expands ~ / $HOME itself, so both forms are portable and either
# one satisfies this check.
if grep -Fq '.claude/devkit/' "$T/CLAUDE.md" "$T/docs/verification/README.md" 2>/dev/null; then
  ok "rendered files still point at the kit (portable ~ or \$HOME form)"
else
  no "rendered files lost their kit reference"
fi

# --------------------------------------------------------------- 2. TREE
# These two files quote the patterns as data: two leak-guard tests. Skip them by name;
# matching the pattern is their job, not a leak.
SELF="tests/test-no-personal-paths.sh"
GUARD="tests/test-kit-foldin-hooks.sh"

OWNER="tieu""bao"   # split so this file is not itself a hit in a plain tree grep

# Enumerate via `git ls-files`, not a recursive walk: it is exactly the set that
# ships, plus untracked-but-not-ignored files (--others --exclude-standard): a proof
# written after the last test run is untracked until committed and must not slip past
# a local run. A walk both misses force-tracked files that .gitignore also names (kit.toml
# is one, which is why ripgrep skipped a real leak there) and drags in local build
# noise like __pycache__. -I skips binaries so a stale .pyc cannot fail the run.
LEAKS="$(git ls-files -z --cached --others --exclude-standard \
  | xargs -0 grep -IHn -F -e "/Users/$OWNER" -e "workspace/$OWNER" -e "Hans-Air" \
      -e "mini-$OWNER" 2>/dev/null \
  | grep -v -e "^$SELF:" -e "^$GUARD:")"
if [ -z "$LEAKS" ]; then
  ok "no operator path or hostname anywhere in the tree"
else
  no "operator path/hostname still present:"
  echo "$LEAKS" | head -20
fi

# --------------------------------------------------------------- 3. TENANT NAMES
# The kit is public: internal repo/system names must not ship. Strict patterns
# are zero-tolerance in every tracked file except this script and the foldin
# guard (both quote the patterns as data) and CHANGELOG.md, an append-only dated
# record whose old entries cannot be rewritten. Bare `vps-mon` (the monitor's
# product name) also stays legal inside dated records -- specs, decisions,
# research, verification, proof-of-done -- where it documents the system the
# work actually integrated with at write time. Literals are ''-split so a plain
# tree grep does not match this list itself; SELF is excluded anyway.

TENANT_STRICT=(
  'family-''office'
  'dwarvesf/vps-''mon'
  'dwarvesf/whet''stone'
  'tieu''bao/ops-''toolkit'
  'tieu''bao/''til'
  'df-''memo'
  'foundation-''workers'
  'foundation-''apps'
  'foundation-''ops'
  '@tieu''bao'
  'on the ''Air'
)

# Dated-record paths where bare `vps-mon` is a recorded fact, not a live leak.
TENANT_DATED_RE='^docs/(specs|decisions|research|verification|history)/|/docs/(specs|implementation-notes)/|/proof-of-done\.md:|^CHANGELOG\.md:'

# tenant_strict_scan <dir> / tenant_vps_scan <dir>: print tracked-file hits as
# <path>:<line>:<text> relative to <dir>. Both run on the live tree and on the
# temp-repo negative control below. stdin is /dev/null so a zero-file listing
# cannot make grep block on the terminal.
tenant_strict_scan() {
  local _pat; local -a _args=()
  for _pat in "${TENANT_STRICT[@]}"; do _args+=(-e "$_pat"); done
  (cd "$1" && git ls-files -z --cached --others --exclude-standard \
    | xargs -0 grep -IHn -F "${_args[@]}" 2>/dev/null) </dev/null \
    | grep -v -e "^$SELF:" -e "^$GUARD:" -e '^CHANGELOG\.md:'
}
tenant_vps_scan() {
  (cd "$1" && git ls-files -z --cached --others --exclude-standard \
    | xargs -0 grep -IHn -F -e 'vps-''mon' 2>/dev/null) </dev/null \
    | grep -v -e "^$SELF:" -e "^$GUARD:" \
    | grep -vE "$TENANT_DATED_RE"
}

TENANT_HITS="$(tenant_strict_scan .)"
if [ -z "$TENANT_HITS" ]; then
  ok "no internal/tenant names anywhere in the tree"
else
  no "internal/tenant name still present:"
  echo "$TENANT_HITS" | head -20
fi

TENANT_VPS="$(tenant_vps_scan .)"
if [ -z "$TENANT_VPS" ]; then
  ok "no bare monitor-system name outside dated records"
else
  no "monitor-system name still present outside dated records:"
  echo "$TENANT_VPS" | head -20
fi

# Negative control: the same scans MUST fire in a throwaway repo planting a
# strict token and the bare monitor name, and MUST stay silent on the bare name
# under a dated-record path. Without this half, an emptied pattern list would
# read green forever.
NC="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
git -C "$NC" init -q
mkdir -p "$NC/docs/specs"
printf 'the family-''office rollout notes\n' > "$NC/notes.md"
printf 'df-''memo sync notes\n' > "$NC/middle.md"
printf 'on the ''Air laptop steps\n' > "$NC/last.md"
printf 'feed the vps-''mon ingest\n' > "$NC/README.md"
printf 'historic vps-''mon grounding\n' > "$NC/docs/specs/SPEC-000-sample.md"

NC_STRICT="$(tenant_strict_scan "$NC")"
NC_VPS="$(tenant_vps_scan "$NC")"
if printf '%s\n' "$NC_STRICT" | grep -q '^notes.md:' \
  && printf '%s\n' "$NC_STRICT" | grep -q '^middle.md:' \
  && printf '%s\n' "$NC_STRICT" | grep -q '^last.md:'; then
  ok "negative control: strict scan flags planted tenant names (first, middle and last pattern)"
else
  no "negative control: strict scan missed a planted tenant name"
fi
if printf '%s\n' "$NC_VPS" | grep -q '^README.md:' \
  && ! printf '%s\n' "$NC_VPS" | grep -q 'SPEC-000-sample'; then
  ok "negative control: monitor name flags in live docs, exempt in dated records"
else
  no "negative control: monitor-name scan misfired (hits: $NC_VPS)"
fi

echo ""
echo "Passed: $PASS / $((PASS + FAIL))"
[ "$FAIL" -eq 0 ] || { echo "$FAIL test(s) failed."; exit 1; }
echo "All no-personal-paths tests passed."
