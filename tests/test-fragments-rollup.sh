#!/usr/bin/env bash
# test-fragments-rollup.sh -- scripts/fragments-rollup.sh folds changelog.d fragments into
# CHANGELOG.md [Unreleased]: empty dir, one fragment, ordering, idempotent rerun, bad input.
# Every case runs in a throwaway root, so the suite stays well under a second.
set -uo pipefail
KIT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$KIT/scripts/fragments-rollup.sh"
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "ok - $1"; }
no() { FAIL=$((FAIL + 1)); echo "NOT ok - $1"; }

TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
trap 'rm -rf "$TMPROOT"' EXIT
mkroot() { # prints a fresh root holding a small CHANGELOG.md and an empty changelog.d
  local d; d="$(mktemp -d "$TMPROOT/kit.XXXXXX")" || return 1
  mkdir -p "$d/changelog.d"
  printf '# c\n' > "$d/changelog.d/README.md"
  cat > "$d/CHANGELOG.md" <<'EOF'
# Changelog

## [Unreleased]

### Added
- old added

### Fixed
- old fixed

## [1.0.0] - 2026-01-01

### Added
- first release
EOF
  printf '%s' "$d"
}
roll() { bash "$SCRIPT" --root "$1" "${@:2}"; }

# 1. empty dir: only README.md present -> exit 0, CHANGELOG untouched
R="$(mkroot)"; cp "$R/CHANGELOG.md" "$R/before"
OUT="$(roll "$R")"; RC=$?
{ [ "$RC" -eq 0 ] && cmp -s "$R/CHANGELOG.md" "$R/before" && printf '%s' "$OUT" | grep -q 'nothing to do'; } \
  && ok "1 no fragments: exit 0, CHANGELOG unchanged" || no "1 no fragments"
R="$(mkroot)"; rm -rf "$R/changelog.d"
roll "$R" >/dev/null 2>&1 && ok "1b missing changelog.d: exit 0" || no "1b missing changelog.d"

# 2. one fragment: lands at the end of its subsection, fragment is deleted, README stays
R="$(mkroot)"
printf -- '- added: new thing\n' > "$R/changelog.d/one.md"
roll "$R" >/dev/null 2>&1
EXP="$(printf '%s\n' '### Added' '- old added' '- new thing' '' '### Fixed')"
awk '/^### Added/{p=1} /^## \[1.0.0\]/{p=0} p' "$R/CHANGELOG.md" | head -5 | cmp -s - <(printf '%s\n' "$EXP") \
  && ok "2 one fragment lands after the last Added bullet" || { no "2 placement"; cat "$R/CHANGELOG.md"; }
{ [ ! -e "$R/changelog.d/one.md" ] && [ -f "$R/changelog.d/README.md" ]; } \
  && ok "2b the folded fragment is deleted, README.md stays" || no "2b fragment cleanup"
[ "$(grep -c 'first release' "$R/CHANGELOG.md")" -eq 1 ] \
  && ok "2c released sections are not touched" || no "2c released section"

# 3. ordering: file-name order, then file order; new headings in canonical order
R="$(mkroot)"
printf -- '- fixed: z-fix\n- security: z-sec\n' > "$R/changelog.d/b-second.md"
printf -- '- added: a-add\n- compat: a-compat\n  more compat\n- fixed: a-fix\n' > "$R/changelog.d/a-first.md"
printf -- '- dev: tooling only\n' > "$R/changelog.d/c-dev.md"
OUT="$(roll "$R")"
FIXED="$(awk '/^### Fixed/{p=1;next} /^### |^## /{p=0} p && /^- /' "$R/CHANGELOG.md" | tr '\n' '|')"
[ "$FIXED" = "- old fixed|- a-fix|- z-fix|" ] \
  && ok "3 bullets follow file-name order" || { no "3 order (got $FIXED)"; }
HEADS="$(awk '/^## \[Unreleased\]/{p=1;next} /^## \[1/{p=0} p && /^### /' "$R/CHANGELOG.md" | awk "{print \$2}" | tr '\n' '|')"
[ "$HEADS" = "Added|Fixed|Security|COMPAT|" ] \
  && ok "3b missing headings are created in canonical order" || no "3b heading order (got $HEADS)"
grep -q 'tooling only' "$R/CHANGELOG.md" && no "3c dev bullet leaked" || ok "3c dev: bullets stay out of the changelog"
grep -qx '  more compat' "$R/CHANGELOG.md" && ok "3d a continuation line stays with its bullet" || no "3d continuation"
printf '%s' "$OUT" | grep -q '1 dev skipped' && ok "3e the summary counts the dev skip" || no "3e summary"

# 4. idempotent rerun: --keep twice is byte-identical; a rerun after deletion is a no-op
R="$(mkroot)"
printf -- '- added: x one\n- fixed: x two\n' > "$R/changelog.d/x.md"
roll "$R" --keep >/dev/null; cp "$R/CHANGELOG.md" "$R/run1"
roll "$R" --keep >/dev/null
cmp -s "$R/CHANGELOG.md" "$R/run1" && ok "4 rerun with --keep is byte-identical" || no "4 keep rerun"
roll "$R" >/dev/null
cmp -s "$R/CHANGELOG.md" "$R/run1" && [ ! -e "$R/changelog.d/x.md" ] \
  && ok "4b rerun after the fold stays identical and the fragment is gone" || no "4b rerun after delete"
roll "$R" >/dev/null; cmp -s "$R/CHANGELOG.md" "$R/run1" && ok "4c a third run with nothing left is a no-op" || no "4c no-op"

# 4d. negative control: without the already-present skip, a --keep rerun duplicates
R="$(mkroot)"; NC="$TMPROOT/nc.sh"
sed 's/if (first in present) { skipped++; continue }//' "$SCRIPT" > "$NC"
printf -- '- added: dup me\n' > "$R/changelog.d/d.md"
bash "$NC" --root "$R" --keep >/dev/null; bash "$NC" --root "$R" --keep >/dev/null
[ "$(grep -c '^- dup me$' "$R/CHANGELOG.md")" -eq 2 ] \
  && ok "4d negative control: dropping the dedupe line duplicates the bullet" || no "4d negative control did not bite"

# 5. empty [Unreleased]: headings are created under it, above the released section
R="$(mkroot)"
printf '# Changelog\n\n## [Unreleased]\n\n## [1.0.0] - 2026-01-01\n\n### Added\n- first release\n' > "$R/CHANGELOG.md"
printf -- '- changed: now different\n' > "$R/changelog.d/c.md"
roll "$R" >/dev/null
UNREL="$(awk '/^## \[Unreleased\]/{p=1} /^## \[1/{p=0} p' "$R/CHANGELOG.md")"
grep -qx -- '- now different' <<<"$UNREL" \
  && ok "5 an empty [Unreleased] receives the bullet under a new heading" || { no "5 empty unreleased"; cat "$R/CHANGELOG.md"; }

# 6. a tag outside the set (the repokit template names app: and cli:) lands under Changed with
# its tag kept, so a PR that passed pr-shape never breaks the release
R="$(mkroot)"
printf -- '- app: sign-in waits longer\n' > "$R/changelog.d/app.md"
roll "$R" >/dev/null 2>&1; RC=$?
CHG="$(awk '/^### Changed/{p=1;next} /^### |^## /{p=0} p' "$R/CHANGELOG.md")"
{ [ "$RC" -eq 0 ] && grep -qx -- '- app: sign-in waits longer' <<<"$CHG"; } \
  && ok "6 an unknown tag lands under Changed with its tag kept" || no "6 unknown tag (rc=$RC)"

# 6a. bad input refuses with exit 1, names file:line, and changes nothing
R="$(mkroot)"; cp "$R/CHANGELOG.md" "$R/before"
printf 'plain prose, no bullet\n' > "$R/changelog.d/bad.md"
roll "$R" >/dev/null 2>"$R/err"; RC=$?
{ [ "$RC" -eq 1 ] && cmp -s "$R/CHANGELOG.md" "$R/before" && [ -f "$R/changelog.d/bad.md" ] && grep -q 'bad.md:1' "$R/err"; } \
  && ok "6a an untagged line exits 1, names file:line, keeps the fragment" || no "6a untagged line (rc=$RC)"
printf -- '- added:   \n' > "$R/changelog.d/bad.md"
roll "$R" >/dev/null 2>&1; [ $? -eq 1 ] && cmp -s "$R/CHANGELOG.md" "$R/before" \
  && ok "6b a bullet with empty text exits 1" || no "6b empty bullet"

# 6e. CRLF fragments fold without carriage returns, blank lines included
R="$(mkroot)"
printf -- '- added: crlf one\r\n\r\n- fixed: crlf two\r\n' > "$R/changelog.d/crlf.md"
roll "$R" >/dev/null 2>&1; RC=$?
{ [ "$RC" -eq 0 ] && grep -qx -- '- crlf one' "$R/CHANGELOG.md" && ! grep -q $'\r' "$R/CHANGELOG.md"; } \
  && ok "6e a CRLF fragment folds clean, no carriage return in CHANGELOG.md" || no "6e CRLF (rc=$RC)"
R="$(mkroot)"
rm -f "$R/changelog.d/bad.md"
printf '# Changelog\n' > "$R/CHANGELOG.md"; printf -- '- added: x\n' > "$R/changelog.d/x.md"
roll "$R" >/dev/null 2>&1; [ $? -eq 1 ] && ok "6c a CHANGELOG without [Unreleased] exits 1" || no "6c no unreleased"
bash "$SCRIPT" --bogus >/dev/null 2>&1; [ $? -eq 64 ] && ok "6d an unknown flag exits 64" || no "6d usage"

echo "---"
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
