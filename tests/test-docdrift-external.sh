#!/usr/bin/env bash
# test-docdrift-external.sh -- lib/docdrift/external.sh, the external public-docs check that
# /kit:docs and /kit:ship run against a repo's declared `[[dev.docs.external_targets]]`.
#
# Cases: no declaration (clean pass), a synced target (pass), and the negative controls that keep
# the check honest: a required target with no checkout fails closed with a remediation; a failing
# sync_cmd and a token the target lacks both fail the gate, and the same repo passes once the
# target is fixed (so the stale check is not a rubber stamp). Last, a wiring check that both
# commands call the checker, with a planted copy that does not.
#
# Run: bash tests/test-docdrift-external.sh   (exit 0 = all green)

set -uo pipefail
# Fence off the host operator kit.toml: a real operator file must not change what this suite asserts.
export KIT_CONFIG_OPERATOR="${TMPDIR:-/tmp}/kit-no-operator.$$"
KIT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CHECK="$KIT_DIR/lib/docdrift/external.sh"

PASS=0; FAIL=0; TOTAL=0
RED='\033[0;31m'; GREEN='\033[0;32m'; NC='\033[0m'
assert() { TOTAL=$((TOTAL+1)); if [ "$2" -eq 0 ]; then echo -e "  ${GREEN}PASS${NC} $1"; PASS=$((PASS+1)); else echo -e "  ${RED}FAIL${NC} $1 ${3:-}"; FAIL=$((FAIL+1)); fi; }
has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }

TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
trap 'rm -rf "$TMPROOT"' EXIT
N=0
# mkd sets D to a fresh dir; never call it in a command substitution (the counter would not advance)
mkd() { N=$((N+1)); D="$TMPROOT/d$N"; mkdir -p "$D"; }

git_in() { git -C "$1" -c user.email=test@example.invalid -c user.name="External Test" -c commit.gpgsign=false "${@:2}"; }

# mkrepo <dir>: a git repo on master with one commit holding bin/tool
mkrepo() {
  git init -q -b master "$1" 2>/dev/null
  mkdir -p "$1/bin"; printf '#!/bin/sh\necho hi\n' > "$1/bin/tool"
  git_in "$1" add -A; git_in "$1" commit -qm init
}
# mkweb <dir>: a sibling website checkout
mkweb() {
  mkdir -p "$1/content/docs" "$1/public"
  printf '# CLI\nUse --old-flag to run.\n' > "$1/content/docs/cli.md"
  printf 'setup\n' > "$1/public/setup.md"
  printf 'llms\n' > "$1/public/llms.txt"
}
# addflag <repo>: a feature commit that adds a user-facing flag, an endpoint and an mcp tool
addflag() {
  git_in "$1" checkout -q -b feat/x
  mkdir -p "$1/src"
  cat > "$1/src/cli.ts" <<'TS'
program.option("--shiny-new", "turn it on");
app.post("/v1/widgets", handler);
server.tool("widget_make", {}, run);
TS
  git_in "$1" add -A; git_in "$1" commit -qm "feat: add shiny"
}
# conf <repo> <body>: write kit.toml and commit it on the current branch
conf() { printf '%s\n' "$2" > "$1/kit.toml"; git_in "$1" add kit.toml; git_in "$1" commit -qm "conf" ; }
run() { bash "$CHECK" check --repo "$1" --base master "${@:2}" 2>&1; }

echo "=== docdrift external targets ==="

echo "-- usage --"
OUT="$(bash "$CHECK" bogus 2>&1)"; RC=$?
assert "an unknown verb exits 2" "$([ "$RC" -eq 2 ] && echo 0 || echo 1)" "-- rc=$RC"
mkd; NOTREPO="$D"
OUT="$(run "$NOTREPO")"; RC=$?
assert "a non-git target is refused with exit 2" "$([ "$RC" -eq 2 ] && echo 0 || echo 1)" "-- rc=$RC $OUT"

echo "-- no declaration: backward compatible clean pass --"
mkd; R="$D"; mkrepo "$R"; addflag "$R"
OUT="$(run "$R")"; RC=$?
assert "no kit.toml: exit 0" "$([ "$RC" -eq 0 ] && echo 0 || echo 1)" "-- rc=$RC"
assert "no kit.toml: no output at all" "$([ -z "$OUT" ] && echo 0 || echo 1)" "-- $OUT"
conf "$R" '[repo]
profile = "public-app"

[dev.merge]
command = "bash scripts/pr-merge.sh"'
OUT="$(run "$R")"; RC=$?
assert "a kit.toml with other sections: exit 0, no output" "$([ "$RC" -eq 0 ] && [ -z "$OUT" ] && echo 0 || echo 1)" "-- rc=$RC $OUT"

echo "-- a synced target passes --"
mkd; R="$D"; mkrepo "$R"; addflag "$R"
mkdir -p "$TMPROOT/sib1" && W="$TMPROOT/sib1/web"; mkweb "$W"
printf 'Flags: --shiny-new\nPOST /v1/widgets\nTool: widget_make\n' >> "$W/content/docs/cli.md"
conf "$R" "[[dev.docs.external_targets]]
name = \"web\"
path = \"$W\"
paths = [\"content/docs/*.md\", \"public/setup.md\", \"public/llms.txt\"]"
OUT="$(run "$R")"; RC=$?
assert "synced target: exit 0" "$([ "$RC" -eq 0 ] && echo 0 || echo 1)" "-- rc=$RC $OUT"
assert "synced target: OK line names the target" "$(has "$OUT" "OK"$'\t'"web" && echo 0 || echo 1)" "-- $OUT"
assert "synced target: summary has no blocking" "$(has "$OUT" "0 blocking" && echo 0 || echo 1)" "-- $OUT"

echo "-- negative control 1: required target with no checkout fails closed --"
mkd; R="$D"; mkrepo "$R"; addflag "$R"
conf "$R" '[[dev.docs.external_targets]]
name = "public-shell"
repo = "acme/public-shell"
required = true
paths = ["README.md", "skills/"]'
OUT="$(run "$R")"; RC=$?
assert "required + missing: exit 1" "$([ "$RC" -eq 1 ] && echo 0 || echo 1)" "-- rc=$RC $OUT"
assert "required + missing: DRIFT names the target" "$(has "$OUT" "DRIFT"$'\t'"public-shell"$'\t'"missing" && echo 0 || echo 1)" "-- $OUT"
assert "required + missing: remediation names the clone command" "$(has "$OUT" "gh repo clone acme/public-shell ../public-shell" && echo 0 || echo 1)" "-- $OUT"
assert "required + missing: remediation names the files" "$(has "$OUT" "README.md, skills/" && echo 0 || echo 1)" "-- $OUT"
conf "$R" '[[dev.docs.external_targets]]
name = "public-shell"
repo = "acme/public-shell"
paths = ["README.md", "skills/"]'
OUT="$(run "$R")"; RC=$?
assert "optional + missing: exit 0 (offline clone still passes)" "$([ "$RC" -eq 0 ] && echo 0 || echo 1)" "-- rc=$RC $OUT"
assert "optional + missing: WARN with the same remediation" "$(has "$OUT" "WARN"$'\t'"public-shell"$'\t'"missing" && has "$OUT" "gh repo clone" && echo 0 || echo 1)" "-- $OUT"
OUT="$(run "$R" --strict)"; RC=$?
assert "--strict turns the warning into a failure" "$([ "$RC" -eq 1 ] && echo 0 || echo 1)" "-- rc=$RC"

echo "-- repo = owner/name resolves to the sibling checkout --"
mkd; R="$D"; mkdir -p "$TMPROOT/sib2" && R="$TMPROOT/sib2/app"; mkdir -p "$R"; mkrepo "$R"
mkweb "$TMPROOT/sib2/web"
git_in "$R" checkout -q -b feat/x
conf "$R" '[[dev.docs.external_targets]]
repo = "acme/web"
required = true
paths = ["content/docs/*.md"]'
OUT="$(run "$R")"; RC=$?
assert "sibling ../web is found from repo = acme/web" "$([ "$RC" -eq 0 ] && has "$OUT" "OK"$'\t'"web" && echo 0 || echo 1)" "-- rc=$RC $OUT"

echo "-- negative control 2a: a stale target (the diff adds tokens the docs lack) --"
mkd; R="$D"; mkrepo "$R"; addflag "$R"
mkdir -p "$TMPROOT/sib3" && W="$TMPROOT/sib3/web"; mkweb "$W"
conf "$R" "[[dev.docs.external_targets]]
name = \"web\"
path = \"$W\"
required = true
paths = [\"content/docs/*.md\", \"public/llms.txt\"]"
OUT="$(run "$R")"; RC=$?
assert "stale required target: exit 1" "$([ "$RC" -eq 1 ] && echo 0 || echo 1)" "-- rc=$RC $OUT"
assert "stale: the added flag is named" "$(has "$OUT" "DRIFT"$'\t'"web"$'\t'"flag"$'\t'"'--shiny-new'" && echo 0 || echo 1)" "-- $OUT"
assert "stale: the added endpoint is named" "$(has "$OUT" "endpoint"$'\t'"'/v1/widgets'" && echo 0 || echo 1)" "-- $OUT"
assert "stale: the added mcp tool is named" "$(has "$OUT" "mcp"$'\t'"'widget_make'" && echo 0 || echo 1)" "-- $OUT"
assert "stale: the files to update are named" "$(has "$OUT" "content/docs/*.md, public/llms.txt" && echo 0 || echo 1)" "-- $OUT"
assert "stale: the existing old flag is not reported" "$(has "$OUT" "--old-flag" && echo 1 || echo 0)" "-- $OUT"
printf 'Flags: --shiny-new\nPOST /v1/widgets\nTool: widget_make\n' >> "$W/content/docs/cli.md"
OUT="$(run "$R")"; RC=$?
assert "control: the same repo passes once the target documents the tokens" "$([ "$RC" -eq 0 ] && echo 0 || echo 1)" "-- rc=$RC $OUT"
sed -i.bak 's/required = true/required = false/' "$R/kit.toml" 2>/dev/null; git_in "$R" commit -qam "optional"
printf 'x\n' > "$W/content/docs/cli.md"
OUT="$(run "$R")"; RC=$?
assert "stale optional target: WARN only, exit 0" "$([ "$RC" -eq 0 ] && has "$OUT" "WARN"$'\t'"web"$'\t'"flag" && echo 0 || echo 1)" "-- rc=$RC $OUT"

echo "-- noise filter: flags in tests, markdown and non-flag text are ignored --"
mkd; R="$D"; mkrepo "$R"; git_in "$R" checkout -q -b feat/y
mkdir -p "$R/tests" "$R/docs"
printf 'run("--only-in-test")\n' > "$R/tests/cli.test.ts"
printf 'Use `--only-in-docs`\n' > "$R/docs/a.md"
printf 'const s = "--help";\ncurl --silent x\n' > "$R/bin/tool.js"
git_in "$R" add -A; git_in "$R" commit -qm noise
mkdir -p "$TMPROOT/sib4" && W="$TMPROOT/sib4/web"; mkweb "$W"
conf "$R" "[[dev.docs.external_targets]]
name = \"web\"
path = \"$W\"
required = true
paths = [\"content/docs/*.md\"]"
OUT="$(run "$R")"; RC=$?
assert "test files, markdown, --help and unquoted flags raise nothing" "$([ "$RC" -eq 0 ] && echo 0 || echo 1)" "-- rc=$RC $OUT"

echo "-- negative control 2b: a failing sync_cmd blocks; a branch cannot set the command it runs --"
mkd; R="$D"; mkrepo "$R"
mkdir -p "$TMPROOT/sib5" && W="$TMPROOT/sib5/web"; mkweb "$W"
mkdir -p "$R/scripts"; printf '#!/bin/sh\necho "docs are stale: $KIT_DOCS_TARGET_NAME at $KIT_DOCS_TARGET_DIR"\nexit 3\n' > "$R/scripts/sync-docs.sh"
# the declaration sits on master, so it is the trusted base; the branch only changes code
conf "$R" "[[dev.docs.external_targets]]
name = \"web\"
path = \"$W\"
required = true
sync_cmd = \"bash scripts/sync-docs.sh --check\"
paths = [\"content/docs/*.md\"]"
git_in "$R" add -A; git_in "$R" commit -qm "sync script"
git_in "$R" checkout -q -b feat/z; printf 'x\n' > "$R/bin/other"; git_in "$R" add -A; git_in "$R" commit -qm "work"
OUT="$(run "$R" --run-sync)"; RC=$?
assert "failing sync_cmd: exit 1" "$([ "$RC" -eq 1 ] && echo 0 || echo 1)" "-- rc=$RC $OUT"
assert "failing sync_cmd: DRIFT names the target, exit code and output" "$(has "$OUT" "DRIFT"$'\t'"web"$'\t'"sync" && has "$OUT" "exited 3" && has "$OUT" "docs are stale: web" && echo 0 || echo 1)" "-- $OUT"
printf '#!/bin/sh\nexit 0\n' > "$R/scripts/sync-docs.sh"; git_in "$R" commit -qam "fixed sync"
OUT="$(run "$R" --run-sync)"; RC=$?
assert "control: a passing sync_cmd gives a clean pass" "$([ "$RC" -eq 0 ] && has "$OUT" "OK"$'\t'"web" && echo 0 || echo 1)" "-- rc=$RC $OUT"
printf '#!/bin/sh\nexit 3\n' > "$R/scripts/sync-docs.sh"; git_in "$R" commit -qam "broken again"
OUT="$(run "$R")"; RC=$?
assert "without --run-sync the command is not run" "$([ "$RC" -eq 0 ] && has "$OUT" "sync_cmd not run" && echo 0 || echo 1)" "-- rc=$RC $OUT"
echo '# local edit' >> "$R/kit.toml"
OUT="$(run "$R" --run-sync)"; RC=$?
assert "an uncommitted kit.toml never runs its sync_cmd (fails closed when required)" "$([ "$RC" -eq 1 ] && has "$OUT" "uncommitted or differs" && echo 0 || echo 1)" "-- rc=$RC $OUT"
git_in "$R" checkout -q -- kit.toml

# a branch that adds or edits the command: it must not run, with a witness file to prove it
MARK="$TMPROOT/ran.marker"
printf '#!/bin/sh\ntouch "%s"\nexit 0\n' "$MARK" > "$R/scripts/sync-docs.sh"
sed -i.bak 's#sync-docs.sh --check#sync-docs.sh --evil#' "$R/kit.toml"; rm -f "$R/kit.toml.bak"
git_in "$R" add -A; git_in "$R" commit -qm "branch edits the sync command"
OUT="$(run "$R" --run-sync)"; RC=$?
assert "a branch-edited sync_cmd is not run" "$([ ! -e "$MARK" ] && echo 0 || echo 1)" "-- marker exists"
assert "a branch-edited sync_cmd fails closed when required, naming the fix" "$([ "$RC" -eq 1 ] && has "$OUT" "DRIFT"$'\t'"web"$'\t'"sync" && has "$OUT" "--trust-config" && echo 0 || echo 1)" "-- rc=$RC $OUT"
OUT="$(run "$R" --run-sync --trust-config)"; RC=$?
assert "control: --trust-config runs the same command" "$([ -e "$MARK" ] && [ "$RC" -eq 0 ] && echo 0 || echo 1)" "-- rc=$RC $OUT"
# a command is split into words and run directly, never through a shell
printf '[[dev.docs.external_targets]]\nname = "web"\npath = "%s"\nrequired = true\nsync_cmd = "true $(touch %s.sub)"\npaths = ["public/setup.md"]\n' "$W" "$MARK" > "$R/kit.toml"
OUT="$(run "$R" --run-sync --trust-config)"; RC=$?
assert "a command substitution in sync_cmd is refused and never expanded" "$([ "$RC" -eq 1 ] && has "$OUT" "CONFIG" && [ ! -e "$MARK.sub" ] && echo 0 || echo 1)" "-- rc=$RC $OUT"

echo "-- config errors fail closed --"
mkd; R="$D"; mkrepo "$R"
W="$TMPROOT/sib6"; mkweb "$W"
for bad in 'paths = ["../secret.md"]' 'paths = ["/etc/passwd"]' 'paths = []' 'paths = ["a.md"]
required = maybe' 'paths = ["a.md"]
sync_cmd = "bash x.sh; rm -rf /"'; do
  conf "$R" "[[dev.docs.external_targets]]
name = \"web\"
path = \"$W\"
$bad"
  OUT="$(run "$R")"; RC=$?
  assert "CONFIG error exits 1: $(printf '%s' "$bad" | tr '\n' ' ')" "$([ "$RC" -eq 1 ] && has "$OUT" "CONFIG"$'\t'"web" && echo 0 || echo 1)" "-- rc=$RC $OUT"
done
conf "$R" "[[dev.docs.external_targets]]
name = \"web\"
paths = [\"a.md\"]"
OUT="$(run "$R")"; RC=$?
assert "a target with neither path nor repo is a CONFIG error" "$([ "$RC" -eq 1 ] && has "$OUT" "set path or repo" && echo 0 || echo 1)" "-- rc=$RC $OUT"
conf "$R" "[[dev.docs.external_targets]]
name = \"web\"
path = \"$W\"
required = true
paths = [\"content/nope/*.md\"]"
OUT="$(run "$R")"; RC=$?
assert "required paths that match no file are DRIFT" "$([ "$RC" -eq 1 ] && has "$OUT" "DRIFT"$'\t'"web"$'\t'"paths" && echo 0 || echo 1)" "-- rc=$RC $OUT"

echo "-- schema spellings: alias header, table-key name, multi-line paths, legacy .kit.toml --"
mkd; R="$D"; mkrepo "$R"; W="$TMPROOT/sib7"; mkweb "$W"
conf "$R" "[docs.external_targets.site]
path = \"$W\"
paths = [
  \"content/docs/*.md\", # the docs
  \"public/llms.txt\",
]

[[docs.external_targets]]
name = \"second\"
path = \"$W\"
paths = [\"public/setup.md\"]"
OUT="$(run "$R")"; RC=$?
assert "unprefixed headers, table-key name and a multi-line paths array parse" "$([ "$RC" -eq 0 ] && has "$OUT" "OK"$'\t'"site" && has "$OUT" "OK"$'\t'"second" && has "$OUT" "2 targets" && echo 0 || echo 1)" "-- rc=$RC $OUT"
git_in "$R" rm -q kit.toml; git_in "$R" commit -qm "rm"
printf '[[docs.external_targets]]\nname = "legacy"\npath = "%s"\npaths = ["public/setup.md"]\n' "$W" > "$R/.kit.toml"
OUT="$(run "$R")"; RC=$?
assert "legacy .kit.toml is read" "$([ "$RC" -eq 0 ] && has "$OUT" "OK"$'\t'"legacy" && echo 0 || echo 1)" "-- rc=$RC $OUT"

echo "-- config and changelog tokens --"
mkd; R="$D"; mkrepo "$R"; git_in "$R" checkout -q -b feat/c
printf 'WIDGET_API_URL=\n' > "$R/.env.example"
printf '## [Unreleased]\n### Added\n- New `--turbo` flag and `/v1/turbo` route, set `TURBO_LEVEL`. Also `lib/internal/x.sh`.\n' > "$R/CHANGELOG.md"
git_in "$R" add -Af; git_in "$R" commit -qm tokens
W="$TMPROOT/sib8"; mkweb "$W"
conf "$R" "[[dev.docs.external_targets]]
name = \"web\"
path = \"$W\"
required = true
paths = [\"content/docs/*.md\"]"
OUT="$(run "$R")"; RC=$?
assert "an added .env.example key is a config token" "$(has "$OUT" "config"$'\t'"'WIDGET_API_URL'" && echo 0 || echo 1)" "-- $OUT"
assert "a changelog flag, route and env name are tokens" "$(has "$OUT" "changelog"$'\t'"'--turbo'" && has "$OUT" "changelog"$'\t'"'/v1/turbo'" && has "$OUT" "changelog"$'\t'"'TURBO_LEVEL'" && echo 0 || echo 1)" "-- $OUT"
assert "a changelog internal path is not a token" "$(has "$OUT" "lib/internal/x.sh" && echo 1 || echo 0)" "-- $OUT"

echo "-- wiring: both commands run the checker (with a planted negative control) --"
wired() { grep -qF 'lib/docdrift/external.sh' "$1" 2>/dev/null; }
wired "$KIT_DIR/commands/docs.md"; assert "commands/docs.md runs lib/docdrift/external.sh" $?
wired "$KIT_DIR/commands/ship.md"; assert "commands/ship.md runs lib/docdrift/external.sh" $?
mkd; PLANT="$D"; sed 's#lib/docdrift/external.sh#lib/docdrift/other.sh#g' "$KIT_DIR/commands/ship.md" > "$PLANT/ship.md"
wired "$PLANT/ship.md"; assert "negative control: a ship.md without the call is caught" "$([ $? -ne 0 ] && echo 0 || echo 1)"
grep -q 'exit 1' "$KIT_DIR/commands/ship.md" && grep -q 'external.sh' "$KIT_DIR/commands/ship.md"; assert "commands/ship.md says exit 1 stops the ship" $?

echo ""
echo "Results: $PASS passed, $FAIL failed, $TOTAL total"
[ "$FAIL" -eq 0 ]
