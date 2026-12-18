#!/usr/bin/env bash
# test-release.sh -- bin/release --dry-run against a fixture repo (ID-648).
# Pins: the root CHANGELOG.md is the roll target, the section
# header uses a hyphen separator (not a stray comma), the third version
# surface tool.toml moves with VERSION/plugin.json, and --dry-run restores
# every touched file leaving the tree clean.
# Every temp dir this suite makes lives under one root, removed on exit with the suite's own cleanup (a suite that forgot some left them in the host temp dir).
TEST_TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/kit-suite.XXXXXX")" || exit 1
export TMPDIR="$TEST_TMP_ROOT"
set -uo pipefail
KIT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "ok - $1"; }
no() { FAIL=$((FAIL + 1)); echo "NOT ok - $1"; }

# bin/release commits and tags: give git an identity so a runner with no global git config works.
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

FIX="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
trap 'rm -rf "$FIX"; rm -rf "${TEST_TMP_ROOT:?}"' EXIT

mkdir -p "$FIX/bin" "$FIX/.claude-plugin"
cp "$KIT_DIR/bin/release" "$FIX/bin/release"
chmod +x "$FIX/bin/release"
echo "1.0.0" > "$FIX/VERSION"
printf '{"name":"fixture","version":"1.0.0"}\n' > "$FIX/.claude-plugin/plugin.json"
printf 'name    = "fixture"\nversion     = "1.0.0"\n' > "$FIX/tool.toml"
cat > "$FIX/CHANGELOG.md" <<'EOF'
# Changelog

## [Unreleased]

- something pending

## [1.0.0] - 2026-01-01

- first cut
EOF

git -C "$FIX" init -q
git -C "$FIX" -c user.email=t@t -c user.name=t add -A
git -C "$FIX" -c user.email=t@t -c user.name=t commit -qm init >/dev/null

OUT="$("$FIX/bin/release" 1.1.0 --dry-run 2>&1)"

if echo "$OUT" | grep -q "tool.toml"; then
  ok "--dry-run reports the tool.toml surface"
else
  no "--dry-run silent on the tool.toml surface (SPEC-115 3-surface pin)"
fi

if echo "$OUT" | grep -q "CHANGELOG.md"; then
  ok "--dry-run reports CHANGELOG.md as the roll target"
else
  no "--dry-run did not name CHANGELOG.md as the roll target"
fi

if git -C "$FIX" diff --quiet -- VERSION .claude-plugin/plugin.json tool.toml CHANGELOG.md; then
  ok "--dry-run leaves the tree clean (files restored)"
else
  no "--dry-run left the tree dirty"
fi

# A real (non-dry) cut on a copy: verify the section header separator and
# that CHANGELOG.md actually changed on disk.
cp -R "$FIX" "$FIX.wet"
"$FIX.wet/bin/release" 1.1.0 >/dev/null 2>&1

if grep -qE '^## \[1\.1\.0\] - [0-9]{4}-[0-9]{2}-[0-9]{2}$' "$FIX.wet/CHANGELOG.md"; then
  ok "section header uses a hyphen separator, not a stray comma"
else
  no "section header separator wrong: $(grep '## \[1.1.0\]' "$FIX.wet/CHANGELOG.md" || echo '(not found)')"
fi

if grep -q '"version": "1.1.0"' "$FIX.wet/tool.toml" 2>/dev/null; then
  no "tool.toml regex over-matched plugin.json-style quoting"
elif grep -qE '^version\s*=\s*"1\.1\.0"' "$FIX.wet/tool.toml"; then
  ok "tool.toml version bumped to match VERSION (3-surface pin)"
else
  no "tool.toml version was not bumped"
fi

# Negative control: a benign file untouched by the release surfaces stays
# exactly as written -- proves the fixture isn't rigged to always pass.
if grep -q '"fixture"' "$FIX.wet/.claude-plugin/plugin.json"; then
  ok "negative control: unrelated plugin.json field left alone"
else
  no "negative control failed: unrelated field was touched"
fi

rm -rf "$FIX.wet"

# --dry-run never touches uncommitted edits in the release surfaces: it
# refuses the dirty tree and leaves the edit in place.
cp -R "$FIX" "$FIX.dirty"
printf '\n- uncommitted note\n' >> "$FIX.dirty/CHANGELOG.md"
DIRTY_BEFORE="$(cat "$FIX.dirty/CHANGELOG.md")"
"$FIX.dirty/bin/release" 1.1.0 --dry-run >/dev/null 2>&1; drc=$?
if [ "$drc" -ne 0 ] && [ "$(cat "$FIX.dirty/CHANGELOG.md")" = "$DIRTY_BEFORE" ]; then
  ok "--dry-run on a dirty release surface refuses and keeps the edit"
else
  no "--dry-run discarded or ignored a dirty release surface (rc=$drc)"
fi
rm -rf "$FIX.dirty"

# An existing tag aborts the release BEFORE the commit and before any file moves.
cp -R "$FIX" "$FIX.tagged"
git -C "$FIX.tagged" tag v1.1.0
HEAD_BEFORE="$(git -C "$FIX.tagged" rev-parse HEAD)"
"$FIX.tagged/bin/release" 1.1.0 >/dev/null 2>&1; trc=$?
if [ "$trc" -ne 0 ] \
  && [ "$(git -C "$FIX.tagged" rev-parse HEAD)" = "$HEAD_BEFORE" ] \
  && [ -z "$(git -C "$FIX.tagged" status --porcelain)" ]; then
  ok "existing tag aborts before commit, tree and HEAD untouched"
else
  no "existing tag left a release commit or dirty tree (rc=$trc)"
fi
rm -rf "$FIX.tagged"

# changelog.d fragments: bin/release folds them into [Unreleased] before it reads CHANGELOG.md.
# The fixture gets the real rollup script and one fragment.
mkfrag() { # <dir>
  cp -R "$FIX" "$1"
  mkdir -p "$1/scripts" "$1/changelog.d"
  cp "$KIT_DIR/scripts/fragments-rollup.sh" "$1/scripts/fragments-rollup.sh"
  printf '# c\n' > "$1/changelog.d/README.md"
  printf -- '- added: a fragment bullet\n' > "$1/changelog.d/frag.md"
  git -C "$1" add -A; git -C "$1" -c user.email=t@t -c user.name=t commit -qm frag >/dev/null
}

mkfrag "$FIX.frag"
"$FIX.frag/bin/release" 1.1.0 >/dev/null 2>&1; frc=$?
REL="$(awk '/^## \[1\.1\.0\]/{p=1;next} /^## \[1\.0\.0\]/{p=0} p' "$FIX.frag/CHANGELOG.md")"
if [ "$frc" -eq 0 ] && grep -qx -- '- a fragment bullet' <<<"$REL" \
  && [ ! -e "$FIX.frag/changelog.d/frag.md" ] && [ -z "$(git -C "$FIX.frag" status --porcelain)" ]; then
  ok "a real cut folds the fragment into the new section and commits its deletion"
else
  no "fragment not folded and committed (rc=$frc)"
fi
rm -rf "$FIX.frag"

mkfrag "$FIX.fragdry"
"$FIX.fragdry/bin/release" 1.1.0 --dry-run >/dev/null 2>&1; fdrc=$?
if [ "$fdrc" -eq 0 ] && [ -f "$FIX.fragdry/changelog.d/frag.md" ] && [ -z "$(git -C "$FIX.fragdry" status --porcelain)" ]; then
  ok "--dry-run keeps the fragment and leaves the tree clean"
else
  no "dry run lost the fragment or dirtied the tree (rc=$fdrc)"
fi
rm -rf "$FIX.fragdry"

# Fail closed: a rollup that fails stops the release before VERSION moves, a commit or a tag.
mkfrag "$FIX.bad"
printf 'plain prose, not a bullet\n' > "$FIX.bad/changelog.d/frag.md"
git -C "$FIX.bad" add -A; git -C "$FIX.bad" -c user.email=t@t -c user.name=t commit -qm badfrag >/dev/null
BAD_HEAD="$(git -C "$FIX.bad" rev-parse HEAD)"
"$FIX.bad/bin/release" 1.1.0 >/dev/null 2>"$FIX.bad.err"; brc=$?
if [ "$brc" -ne 0 ] && grep -q 'fragments-rollup' "$FIX.bad.err" \
  && [ "$(cat "$FIX.bad/VERSION")" = "1.0.0" ] \
  && [ "$(git -C "$FIX.bad" rev-parse HEAD)" = "$BAD_HEAD" ] \
  && [ -z "$(git -C "$FIX.bad" tag -l v1.1.0)" ] && [ -z "$(git -C "$FIX.bad" status --porcelain)" ]; then
  ok "a failing rollup aborts the release: VERSION, HEAD, tags and tree untouched"
else
  no "failing rollup did not fail closed (rc=$brc)"
fi

# A refused cut changes no file: the in-repo stream/ refusal runs before the rollup touches anything.
mkfrag "$FIX.stream"
mkdir -p "$FIX.stream/stream"
CL_BEFORE="$(cat "$FIX.stream/CHANGELOG.md")"
"$FIX.stream/bin/release" 1.1.0 --dry-run >/dev/null 2>&1; src=$?
if [ "$src" -ne 0 ] && [ "$(cat "$FIX.stream/CHANGELOG.md")" = "$CL_BEFORE" ] && [ -f "$FIX.stream/changelog.d/frag.md" ]; then
  ok "a refusal before the rollup (stream/ present) leaves CHANGELOG.md and fragments untouched"
else
  no "the rollup ran before a refusal (rc=$src)"
fi
rm -rf "$FIX.stream"

# Negative control: with the rollup call neutered, the same bad fragment no longer stops the cut.
sed 's|bash scripts/fragments-rollup.sh|true|' "$FIX.bad/bin/release" > "$FIX.bad/bin/release.nc"
chmod +x "$FIX.bad/bin/release.nc"
git -C "$FIX.bad" add -A; git -C "$FIX.bad" -c user.email=t@t -c user.name=t commit -qm nc >/dev/null
"$FIX.bad/bin/release.nc" 1.1.0 >/dev/null 2>&1; ncrc=$?
if [ "$ncrc" -eq 0 ]; then
  ok "negative control: without the rollup call the bad fragment does not stop the release"
else
  no "negative control did not bite (rc=$ncrc)"
fi
rm -rf "$FIX.bad" "$FIX.bad.err"

echo "---"
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
