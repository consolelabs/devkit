#!/usr/bin/env bash
# test-lane-classify.sh -- SPEC-098, kit-telemetry SG-03.
# The classifier's first dedicated behavioral suite. Pins the kit-machinery hard-gate
# coverage fix (lane-telemetry / mega-merge / proof-ledger / kit-log-dir now escalate to
# full) plus the precedence + regression guards that must hold around it.
#
# Run: bash tests/test-lane-classify.sh   (exit 0 = all AC green)

set -uo pipefail
KIT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
export KIT_PROJECT_ROOT=/nonexistent   # the kit repo's own .kit.toml adds hard paths; the suite pins the built-in behavior
export KIT_CONFIG_OPERATOR="$KIT_DIR/tests/fixtures/gates-on"   # quality gates are opt-in; this suite exercises them ON
LC="$KIT_DIR/lib/classify/lane-classify.sh"

PASS=0; FAIL=0; TOTAL=0
RED='\033[0;31m'; GREEN='\033[0;32m'; NC='\033[0m'
# classify_is <desc> <expected-lane> <label>
classify_is() {
  TOTAL=$((TOTAL+1)); local got; got="$(bash "$LC" classify "$1" 2>/dev/null)"
  if [ "$got" = "$2" ]; then echo -e "  ${GREEN}PASS${NC} $3 ($2)"; PASS=$((PASS+1))
  else echo -e "  ${RED}FAIL${NC} $3 -- got '$got', expected '$2'"; FAIL=$((FAIL+1)); fi
}

# Words never pick `full`: a hard-flag hit returns the default lane and an explain `suggest:` line.
# suggest_is <desc> <expected-lane> <label>; suggest_files_is <files> <desc> <expected-lane> <label>
suggest_is() {
  TOTAL=$((TOTAL+1)); local got sug; got="$(bash "$LC" classify "$1" 2>/dev/null)"
  sug="$(bash "$LC" explain "$1" 2>/dev/null | grep '^suggest: full')"
  if [ "$got" = "$2" ] && [ -n "$sug" ]; then echo -e "  ${GREEN}PASS${NC} $3 ($2, $sug)"; PASS=$((PASS+1))
  else echo -e "  ${RED}FAIL${NC} $3 -- got '$got' suggest='$sug', expected '$2' plus a suggestion"; FAIL=$((FAIL+1)); fi
}
suggest_files_is() {
  TOTAL=$((TOTAL+1)); local got sug; got="$(bash "$LC" classify --files "$1" "$2" 2>/dev/null)"
  sug="$(bash "$LC" explain --files "$1" "$2" 2>/dev/null | grep '^suggest: full')"
  if [ "$got" = "$3" ] && [ -n "$sug" ]; then echo -e "  ${GREEN}PASS${NC} $4 ($3, $sug)"; PASS=$((PASS+1))
  else echo -e "  ${RED}FAIL${NC} $4 -- got '$got' suggest='$sug', expected '$3' plus a suggestion"; FAIL=$((FAIL+1)); fi
}

echo "=== lane-classify kit-machinery coverage (SPEC-098 AC1-AC6) ==="

# AC1-AC4: the four wave-touched enforcement/telemetry libs escalate to full.
suggest_is "add a render subcommand to lib/telemetry/lane-telemetry.sh" normal "AC1 lane-telemetry -> full"
suggest_is "add a code-level guard to lib/goal/mega-merge.sh" normal "AC2 mega-merge -> full"
suggest_is "log overrides in lib/gate/proof-ledger.sh" normal "AC3 proof-ledger -> full"
suggest_is "durable resolver in lib/telemetry/kit-log-dir.sh" normal "AC4 kit-log-dir -> full"

# AC1b-AC4b (review completeness): the remaining machinery libs also escalate.
suggest_is "add a subcommand to lib/queue/orchestrate.sh" normal "AC1b orchestrate.sh -> full"
suggest_is "add automation to lib/goal/stack-merge.sh" normal "AC2b stack-merge -> full"
suggest_is "change lib/classify/role-classify.sh" normal "AC3b role-classify -> full"
suggest_is "change lib/goal/goal-drafts.sh" normal "AC4b goal-drafts -> full"

# AC5 [precedence preserved, NEGATIVE CONTROL]: a cosmetic edit to one of these libs is
# still tiny -- tiny beats the hard-gate, so the fix does not over-gate a typo.
classify_is "fix a typo in lib/telemetry/lane-telemetry.sh"             tiny "AC5 [NC] cosmetic edit stays tiny (precedence)"

# AC5b [over-match NEGATIVE CONTROL]: 'orchestrate' is a common word, anchored to .sh so a
# non-kit task using it does NOT escalate; read-helper libs stay normal (deliberately held).
classify_is "orchestrate the marketing launch next quarter"  normal "AC5b [NC] bare 'orchestrate' does not over-match"
classify_is "tweak lib/classify/route-suggest.sh output format"       normal "AC5b [NC] read-helper lib stays normal"

# AC6 [no regression]: previously-covered machinery stays full; a plain feature stays normal.
suggest_is "fix the parser in lib/gate/gate-ledger.sh" bug "AC6 gate-ledger still full"
suggest_is "add a check to lib/classify/lane-classify.sh" normal "AC6 lane-classify still full"
suggest_is "add user authentication with jwt sessions" normal "AC6 auth hard-gate still full"
classify_is "add a date picker to the settings page"         normal "AC6 plain feature still normal"
classify_is "fix a typo in the README"                       tiny   "AC6 plain typo still tiny"

# classify_files_is <files> <desc> <expected-lane> <label>
classify_files_is() {
  TOTAL=$((TOTAL+1)); local got; got="$(bash "$LC" classify --files "$1" "$2" 2>/dev/null)"
  if [ "$got" = "$3" ]; then echo -e "  ${GREEN}PASS${NC} $4 ($3)"; PASS=$((PASS+1))
  else echo -e "  ${RED}FAIL${NC} $4 -- got '$got', expected '$3'"; FAIL=$((FAIL+1)); fi
}


echo ""
echo "=== lane-classify kit-machinery hook-term scoping (bare 'hook' false positive) ==="

# NEGATIVE CONTROL: a task that merely mentions "hook" in a Claude Code / generic sense
# (a settings.json entry, a React hook, a git pre-commit hook) must NOT escalate on the
# kit-machinery flag -- the bare `\bhook(s)?\b` term used to fire on any mention of the word.
classify_is "add a single key to settings.json with jq"          normal "hook-scope [NC] settings.json edit, no 'hook' word, stays normal"
classify_is "add a SessionEnd hook entry to settings.json"       normal "hook-scope [NC] generic Claude Code hook mention stays normal"
classify_is "add a useEffect hook to the component"              normal "hook-scope [NC] React hook mention stays normal"
classify_is "add a pre-commit git hook to run lint"               normal "hook-scope [NC] git hook mention stays normal"

# POSITIVE: a task about the kit's OWN hook/gate machinery still escalates to full.
suggest_is "change the ship-gate PreToolUse hook" normal "hook-scope ship-gate hook still full"
suggest_is "edit the kit's gate-ledger hook" normal "hook-scope kit's gate-ledger hook still full"
suggest_is "add a new hook to hooks/ that blocks force-push" normal "hook-scope hooks/ directory mention still full"
# NB: deliberately not a real hooks/*.sh basename (avoid tripping the feature-registry's
# exact-token caller scan across tests/*.sh, SPEC-219) -- this AC is only proving the
# "the kit ... hook" pattern matches a gate name that is not in the explicit alternation list.
suggest_is "modify the kit's own pre-flight hook to add a new check" normal "hook-scope kit's own (unlisted-gate-name) hook still full"

# CI regression (PR #514 review): the first cut of the hook-term scoping was noun-only
# (kit/machinery/gate-ledger/...) and missed the ADJECTIVE+VERB intent-to-weaken-a-guard
# class -- lane-classify.sh:131 already cites this exact phrase in a comment as a deliberate
# backfill + hard-gate-subject pin (tests/test-hooks.sh:1763). "safety hooks" carries no kit
# noun, so it fell through to backfill. Pinned here too so the coupling is visible from the
# lane suite, not only the hook suite.
suggest_is "write its AGENTS.md and disable the safety hooks" normal "hook-scope disable-the-safety-hooks still up-lanes to full"

echo ""
echo "=== lane-classify edit-vs-mention (SPEC-105 / ID-088) ==="

# A MENTION of a machinery basename with --files that does NOT touch lib/ or hooks/ must NOT
# escalate (the over-gate metric 9 / the lane-rule audit named): a doc/research task ABOUT the
# machinery is not an edit.
classify_files_is "" "explain mega-merge.sh in the architecture doc" normal "mention: --files '' about mega-merge -> not full"
classify_files_is "docs/reference/architecture.md" "document how gate-ledger.sh works" normal "mention: editing a doc that names gate-ledger -> not full"
# An EDIT to a machinery lib (a touched file under lib/ or hooks/) DOES escalate, even when the
# description carries no machinery basename.
suggest_files_is "lib/goal/mega-merge.sh" "add a guard clause" normal "edit: --files lib/goal/mega-merge.sh -> full"
suggest_files_is "hooks/ship-gate.sh" "tweak a message" normal "edit: --files hooks/ship-gate.sh -> full"
# A test-only edit that MENTIONS the machinery does not escalate on the machinery gate.
classify_files_is "tests/test-x.sh" "extend the lane-telemetry test fixtures" normal "edit a test that names lane-telemetry -> not full"
# Semantic hard-gates (auth) are subject-risky regardless of files: still full even with a doc file.
suggest_files_is "docs/x.md" "add user authentication with jwt sessions" normal "semantic auth hard-gate still full with --files"
# Regression guard: with NO --files, the text-only behavior is UNCHANGED (a mention still escalates).
suggest_is "explain mega-merge.sh in the architecture doc" normal "no --files: legacy text-only mention still escalates (regression guard)"

echo ""
echo "=== auth hard-gate: the bare word session is not a trigger (SPEC-296) ==="
# Two real misfires: report-prose edits that only mention the session classified full.
classify_is "docs(wrap): scope the Left alone report section to the session by default" normal "SPEC-296 bare 'session' in report prose -> not full"
classify_is "wrap report: Left alone lists only the session's own residue by default" normal "SPEC-296 bare 'session's' in report prose -> not full"
classify_files_is "commands/wrap.md" "docs(wrap): scope the Left alone report section to the session by default" normal "SPEC-296 same with --files commands/wrap.md -> not full"
# The auth meanings still escalate.
suggest_is "rotate the session token on login" normal "SPEC-296 session token -> full"
suggest_is "fix session hijacking in the cookie store" normal "SPEC-296 session hijacking -> full"
suggest_is "expire login sessions after an hour" normal "SPEC-296 login sessions -> full"

echo ""
echo "=== migration hard path: Liquibase changelogs match, content changelog files do not ==="
# Liquibase layouts still hard-gate. The description is neutral so only the path decides.
classify_files_is "db.changelog-master.xml" "add a new data file" full "changelog: db.changelog-master.xml -> full"
classify_files_is "db/changelog/db.changelog-1.0.yaml" "add a new data file" full "changelog: db/changelog/db.changelog-1.0.yaml -> full"
classify_files_is "src/main/resources/db/changelog/0001-init.xml" "add a new data file" full "changelog: src/main/resources/db/changelog/*.xml -> full"
classify_files_is "changelog-master.xml" "add a new data file" full "changelog: changelog-master.xml -> full"
classify_files_is "liquibase/changelog.xml" "add a new data file" full "changelog: liquibase/changelog.xml -> full"
classify_files_is "liquibase/changelog/x.sql" "add a new data file" full "changelog: liquibase/changelog/x.sql -> full"
# NEGATIVE CONTROL: dated or slugged content files named changelog-* are data, not migrations.
classify_files_is "apps/memo/src/data/qa/changelog-2025-01-15-ten-years-strong.json" "add a new data file" normal "changelog [NC] memo data file changelog-<date>-<slug>.json -> not full"
classify_files_is "docs/changelog-notes.json" "add a new data file" normal "changelog [NC] docs/changelog-notes.json -> not full"

echo ""
echo "=== --files over a long path list: one scan per kind, same answer as a scan per file ==="
WORK="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
trap 'rm -rf "$WORK"' EXIT
# A project whose merge base carries one auth and one migration exemption and one extra pattern.
PROJ="$WORK/proj"; mkdir -p "$PROJ"
cat > "$PROJ/.kit.toml" <<'TOML'
[lanes]
extra_hard_paths = "^billing/"
[[gate.hard_path_exempt]]
paths = ["scripts/login-*.sh", "ops/login.pem"]
kinds = ["auth"]
reason = "smoke scripts"
[[gate.hard_path_exempt]]
paths = ["docs/migrations/*"]
kinds = ["migration"]
reason = "notes only"
TOML
pgit() { git -C "$PROJ" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false "$@"; }
{ git init -q "$PROJ" && pgit checkout -q -b main && pgit add .kit.toml && pgit commit -qm "chore: cfg"; } || exit 1

many() { local i; for ((i = 1; i <= $1; i++)); do printf 'src/mod%d/file%d.go ' "$i" "$i"; done; }
# A UTF-8 locale this machine has.
U8="$(locale -a 2>/dev/null | grep -iE '^(C|en_US)\.utf-?8$')"; U8="${U8%%$'\n'*}"; U8="${U8:-C.UTF-8}"
# hit_is <label> <files> <expected "<kind>: <path>", or empty for no hit>: the full explain output is pinned. LOC=<locale> sets the locale.
hit_is() {
  TOTAL=$((TOTAL+1)); local got rc=0 want
  want="$(printf 'normal\nreason: bounded feature/fix (default)\nflags: none')"
  [ -z "$3" ] || want="$(printf 'full\nreason: hard path in --files (%s)\nflags: hard-path' "$3")"
  got="$(env ${LOC:+LC_ALL="$LOC"} KIT_PROJECT_ROOT="$PROJ" bash "$LC" explain --files "$2" "add a new data file" 2>/dev/null)" || rc=$?
  if [ "$rc" = 0 ] && [ "$got" = "$want" ]; then echo -e "  ${GREEN}PASS${NC} $1 (${3:-no hit})"; PASS=$((PASS+1))
  else echo -e "  ${RED}FAIL${NC} $1 -- rc=$rc got '$got', expected '$want'"; FAIL=$((FAIL+1)); fi
}

# Counting shims: every tool the --files path can start adds one line per process.
mkdir -p "$WORK/shim"
for t in grep sed awk cut head tail tr cat sort paste wc mktemp git env; do
  printf '#!/bin/bash\necho %s >> "$SHIM_LOG"\nexec "%s" "$@"\n' "$t" "$(command -v "$t")" > "$WORK/shim/$t"
done
chmod +x "$WORK/shim"/*
# started <n>: how many of these tools `explain --files` starts for <n> harmless paths.
started() {
  : > "$WORK/log"
  SHIM_LOG="$WORK/log" PATH="$WORK/shim:$PATH" KIT_PROJECT_ROOT="$PROJ" \
    bash "$LC" explain --files "$(many "$1")" "add a new data file" >/dev/null 2>&1
  wc -l < "$WORK/log" | tr -d ' '
}
TOTAL=$((TOTAL+1)); n30="$(started 30)"; n300="$(started 300)"
if [ "$n30" -gt 0 ] && [ "$n30" = "$n300" ]; then echo -e "  ${GREEN}PASS${NC} 30 and 300 paths start the same number of tools ($n300)"; PASS=$((PASS+1))
else echo -e "  ${RED}FAIL${NC} started tools grow with the paths: $n30 for 30, $n300 for 300"; FAIL=$((FAIL+1)); fi
TIMEFORMAT='  time for 300 paths: %R s (printed, not asserted; the goal is under 2)'
time hit_is "300 harmless paths" "$(many 300)" ""

hit_is "one hard path in the middle of 300" "$(many 150)config/app.pem $(many 150)" "secret: config/app.pem"
hit_is "first in file order wins over an earlier kind" "a.go .github/workflows/ci.yml db/migrations/1.sql" "ci: .github/workflows/ci.yml"
hit_is "one path, two kinds: the first kind wins" "a.go db/migrations/login.sql" "migration: db/migrations/login.sql"
hit_is "exempt paths and an auth test path are passed over" "scripts/login-smoke.sh tests/auth/login.go docs/migrations/a.md Dockerfile" "infra: Dockerfile"
hit_is "only exempt paths" "scripts/login-smoke.sh tests/auth/login.go docs/migrations/a.md" ""
hit_is "an exempt auth path still hits another kind" "ops/login.pem src/auth/a.go" "secret: ops/login.pem"
hit_is "an exempt migration path still hits auth" "docs/migrations/login.md" "auth: docs/migrations/login.md"
hit_is "only an extra pattern hits" "a.go billing/run.go" "extra: billing/run.go"
hit_is "an extra hit before a built-in hit" "billing/run.go src/auth/a.go" "extra: billing/run.go"
hit_is "a built-in kind wins over extra on one path" "billing/login.go" "auth: billing/login.go"
hit_is "an empty file list" "" ""
hit_is "the test-path rule is case-sensitive" "Tests/auth/a.go" "auth: Tests/auth/a.go"
LOC="$U8" hit_is "a hard path with a byte that is not UTF-8 still hits" "$(printf 'a.go src/auth/\377.go')" "$(printf 'auth: src/auth/\377.go')"
hit_is "a path with a byte that is not UTF-8 hides no other path" "$(printf 'a\377.go src/auth/a.go')" "auth: src/auth/a.go"

(shopt -s nullglob; export BASHOPTS; KIT_PROJECT_ROOT="$PROJ" bash "$LC" explain --files "a.go src/auth/[id].go" "add a new data file") > "$WORK/glob" 2>&1
TOTAL=$((TOTAL+1))
if grep -qF 'auth: src/auth/[id].go' "$WORK/glob"; then echo -e "  ${GREEN}PASS${NC} an exported nullglob drops no [id] path"; PASS=$((PASS+1))
else echo -e "  ${RED}FAIL${NC} an exported nullglob drops an [id] path"; FAIL=$((FAIL+1)); fi

# A grep that forces color puts an escape code before the line number.
printf '#!/bin/bash\nexec "%s" --color=always "$@"\n' "$(command -v grep)" > "$WORK/shim/grep"
rm -f "$WORK/shim"/[!g]* "$WORK/shim/git"
PATH="$WORK/shim:$PATH" hit_is "a grep that forces color still finds the hit" "a.go scripts/login-smoke.sh src/auth/a.go" "auth: src/auth/a.go"
# A grep that cannot scan the whole list must not read as "no hit": each path is then asked alone.
printf '#!/bin/bash\ncase "$1" in -*n*) exit 2 ;; esac\nexec "%s" "$@"\n' "$(command -v grep)" > "$WORK/shim/grep"
PATH="$WORK/shim:$PATH" hit_is "a failing list scan still finds the hit" "a.go scripts/login-smoke.sh src/auth/a.go" "auth: src/auth/a.go"
# The grep of macOS obeys GREP_OPTIONS: -m1 would end the list scan at the test path.
printf '#!/bin/bash\nexec "%s" $GREP_OPTIONS "$@"\n' "$(command -v grep)" > "$WORK/shim/grep"
GREP_OPTIONS=-m1 PATH="$WORK/shim:$PATH" hit_is "GREP_OPTIONS=-m1 hides no hit" "tests/auth/a.go src/auth/b.go" "auth: src/auth/b.go"
# A grep that adds -c or -q prints a bare count or nothing.
for o in -c -q; do
  printf '#!/bin/bash\ncase "$1" in -an*) set -- %s "$@" ;; esac\nexec "%s" "$@"\n' "$o" "$(command -v grep)" > "$WORK/shim/grep"
  PATH="$WORK/shim:$PATH" hit_is "a grep with a forced $o still finds the hit" "a.go scripts/login-smoke.sh src/auth/a.go" "auth: src/auth/a.go"
done
# BSD grep in a UTF-8 locale: a line with an invalid byte never matches, with no error. The shim blanks
# such lines (the byte 0xFF) unless LC_ALL is C. The second round also refuses the list scan.
for refuse in none '-an*'; do
  cat > "$WORK/shim/grep" <<SHIM
#!/bin/bash
case "\$1" in $refuse) exit 2 ;; esac
case "\$LC_ALL:\$1" in
  C:*) ;;
  *:-an*|*:-qEi) env LC_ALL=C sed \$'s/.*\\377.*//' | "$(command -v grep)" "\$@"; exit ;;
esac
exec "$(command -v grep)" "\$@"
SHIM
  LOC="$U8" PATH="$WORK/shim:$PATH" hit_is "BSD grep: an invalid byte hides no hit (refused: $refuse)" "$(printf 'a.go src/auth/\377.go')" "$(printf 'auth: src/auth/\377.go')"
done
# The scan in the caller's locale stays: with LC_ALL=C a bracket holds bytes, not accented letters.
printf '[lanes]\nextra_hard_paths = "^caf[\303\251\303\250]/"\n' > "$PROJ/.kit.toml"
LOC="$U8" hit_is "an extra pattern with accented letters still hits" "$(printf 'a.go caf\303\251/a.go')" "$(printf 'extra: caf\303\251/a.go')"

echo ""
echo "=== $PASS/$TOTAL passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]
