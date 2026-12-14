#!/usr/bin/env bash
# test-agent-skills.sh -- the generated skill adapters (lib/registry/agent-skills.sh over
# integrations/agent-skills/manifest.tsv) and the links install.sh makes for them.
# Every negative control edits a temp copy and runs install.sh under a temp HOME.
set -uo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$KIT_DIR" || exit 1
# Per-case HOME decides where install.sh and adopt write state; an exported XDG_STATE_HOME would override it and reach the host (tests/test-host-state-guard.sh).
unset XDG_STATE_HOME XDG_CACHE_HOME XDG_CONFIG_HOME

PASS=0; FAIL=0
ok()  { PASS=$((PASS + 1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$1"; }
check() { # <label> <command...>
  local label="$1"; shift
  if "$@"; then ok "$label"; else bad "$label"; fi
}

T="$(mktemp -d "${TMPDIR:-/tmp}/agent-skills-test.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
GEN="$KIT_DIR/lib/registry/agent-skills.sh"
NAMES="debug design docs grill retro review ship think verify wrap"

echo "=== Generator ==="

fresh_tree() { # a temp kit root holding only what the generator reads; sets R
  R="$T/tree"; rm -rf "$R"; mkdir -p "$R/integrations"
  cp -R "$KIT_DIR/commands" "$R/commands"
  cp -R "$KIT_DIR/integrations/agent-skills" "$R/integrations/agent-skills"
}
# The tree must fail, and for the named reason: a padded or renamed adapter also drifts, so the
# exit code alone would not show which check caught it.
fails_with() { # <verb> <reason>
  local out rc
  out="$(bash "$GEN" "$1" "$R" 2>&1)"; rc=$?
  [ "$rc" -eq 1 ] || return 1
  case "$out" in *"$2"*) return 0 ;; *) printf '%s\n' "$out"; return 1 ;; esac
}

check "check passes on the committed tree" bash "$GEN" check
check "the manifest lists the 10 core commands" \
  test "$(cut -f1 integrations/agent-skills/manifest.tsv | env LC_ALL=C sort | xargs)" = "$NAMES"

fresh_tree; check "control: the untouched copy passes check" bash "$GEN" check "$R"

fresh_tree
sed 's/^description: "/description: "Changed. /' commands/wrap.md > "$R/commands/wrap.md"
check "a changed command description fails check" fails_with check "kit-wrap/SKILL.md differ"
check "generate repairs it" bash "$GEN" generate "$R"
check "check passes after generate" bash "$GEN" check "$R"

fresh_tree
printf 'no-such-command\tNone\n' >> "$R/integrations/agent-skills/manifest.tsv"
check "a manifest row with no command fails check" fails_with check "no commands/no-such-command.md"

fresh_tree
F="$R/integrations/agent-skills/kit-debug/SKILL.md"
BODY=$(awk 'c >= 2 { print } /^---$/ { c++ }' "$F" | env LC_ALL=C wc -c)
head -c $((24001 - BODY)) /dev/zero | tr '\0' x >> "$F"
check "an adapter body of 24,001 bytes fails check on size" fails_with check "over the 24000 limit"

fresh_tree
awk 'BEGIN { printf "debug\t"; for (i = 0; i < 24001; i++) printf "x"; print "" }' > "$R/integrations/agent-skills/manifest.tsv"
check "generate refuses an oversized adapter" fails_with generate "over the 24000 limit"
check "a refused generate leaves the old adapters" test -f "$R/integrations/agent-skills/kit-wrap/SKILL.md"

fresh_tree
sed 's/^name: kit-ship$/name: ship/' integrations/agent-skills/kit-ship/SKILL.md > "$R/integrations/agent-skills/kit-ship/SKILL.md"
check "a name that differs from its folder fails check" fails_with check "kit-ship: name field does not match"

fresh_tree
mkdir "$R/integrations/agent-skills/kit-orphan"
check "an adapter folder with no manifest row fails check" fails_with check "kit-orphan"

fresh_tree
F="$R/integrations/agent-skills/kit-docs/SKILL.md"
mv "$F" "$T/docs-skill.md"; ln -s "$T/docs-skill.md" "$F"
check "a symlinked SKILL.md fails check (Codex ignores one)" fails_with check "kit-docs: SKILL.md is not a real file"

run_install() { # <home> [install.sh args]
  local home="$1"; shift
  HOME="$home" CLAUDE_DIR="$home/.claude" bash "${INSTALLER:-$KIT_DIR/install.sh}" "$@" > "$T/install.log" 2>&1
}
links_in() { # <skills folder> -> "name -> target" per kit-* entry
  local e
  for e in "$1"/kit-*; do [ -L "$e" ] && printf '%s -> %s\n' "${e##*/}" "$(readlink "$e")"; done
  return 0
}
EXPECTED="$(for n in $NAMES; do printf 'kit-%s -> %s\n' "$n" "$KIT_DIR/integrations/agent-skills/kit-$n"; done)"
all_real_files() { local n; for n in $NAMES; do [ -f "$1/kit-$n/SKILL.md" ] && [ ! -L "$1/kit-$n/SKILL.md" ] || return 1; done; }
# Run step 1 exactly as each adapter prints it, under the temp HOME.
root_step_resolves() {
  local n cmd k
  for n in $NAMES; do
    cmd="$(sed -n 's/^1\. Run `\(.*\)`\. Call the result K\.$/\1/p' "$1/.agents/skills/kit-$n/SKILL.md")"
    [ -n "$cmd" ] || return 1
    k="$(cd / && HOME="$1" sh -c "$cmd")" && [ -f "$k/commands/$n.md" ] || return 1
  done
}

for MODE in bash plugin; do
  echo "=== install.sh, $MODE mode ==="
  H="$T/home-$MODE"; S="$H/.agents/skills"; mkdir -p "$H/.claude"
  if [ "$MODE" = plugin ]; then
    mkdir -p "$H/.claude/plugins"
    printf '%s\n' '{"version":2,"plugins":{"kit@dwarves-marketplace":[{"scope":"user"}]}}' > "$H/.claude/plugins/installed_plugins.json"
  fi
  check "$MODE: install exits 0" run_install "$H"
  if grep -q 'COMPAT-ONLY' "$T/install.log"; then GOT=plugin; else GOT=bash; fi
  check "$MODE: the install took the $MODE path" test "$GOT" = "$MODE"
  check "$MODE: exactly the 10 adapter links in ~/.agents/skills" test "$(links_in "$S")" = "$EXPECTED"
  check "$MODE: no kit-* entry in ~/.claude/skills" test -z "$(find "$H/.claude/skills" -name 'kit-*' 2>/dev/null)"
  check "$MODE: every SKILL.md behind a link is a real file" all_real_files "$S"
  check "$MODE: step 1 of every adapter finds the kit root" root_step_resolves "$H"

  check "$MODE: second install exits 0" run_install "$H"
  check "$MODE: second install changes no link" test "$(links_in "$S")" = "$EXPECTED"
  check "$MODE: second install links nothing again" test "$(grep -c 'Linked agent skill' "$T/install.log")" = 0

  # A stale link into the kit goes; a dangling link to somewhere else stays.
  ln -s "$KIT_DIR/integrations/agent-skills/kit-retired" "$S/kit-retired"
  ln -s "$T/gone/kit-elsewhere" "$S/kit-elsewhere"
  check "$MODE: install with dangling links exits 0" run_install "$H"
  check "$MODE: the kit's dangling link is pruned" test ! -L "$S/kit-retired"
  check "$MODE: a dangling link elsewhere survives" test "$(readlink "$S/kit-elsewhere")" = "$T/gone/kit-elsewhere"

  # Foreign entries under the adapters' own names survive install and uninstall.
  rm "$S/kit-wrap" "$S/kit-ship"
  mkdir "$S/kit-wrap"; printf 'mine\n' > "$S/kit-wrap/SKILL.md"
  ln -s /tmp "$S/kit-ship"
  check "$MODE: install over foreign entries exits 0" run_install "$H"
  check "$MODE: install warns about both" test "$(grep -cE "^\[warn\] .*/kit-(wrap|ship) is not the kit's" "$T/install.log")" = 2
  check "$MODE: uninstall exits 0" run_install "$H" --uninstall
  check "$MODE: uninstall leaves only the two foreign links" \
    test "$(links_in "$S")" = "kit-elsewhere -> $T/gone/kit-elsewhere
kit-ship -> /tmp"
  check "$MODE: the foreign kit-wrap folder is intact" test "$(cat "$S/kit-wrap/SKILL.md")" = mine

  rm -rf "$S/kit-wrap" "$S/kit-ship"
  run_install "$H"
  check "$MODE: reinstall restores the 10 links" test "$(links_in "$S" | grep -v '^kit-elsewhere')" = "$EXPECTED"
  run_install "$H" --uninstall
  check "$MODE: uninstall removes all 10" test "$(links_in "$S")" = "kit-elsewhere -> $T/gone/kit-elsewhere"
done

echo "=== Edge cases ==="
# The skills root is Claude's own folder: linking there would list each command twice.
H="$T/home-alias"; mkdir -p "$H/.claude/skills" "$H/.agents"; ln -s "$H/.claude/skills" "$H/.agents/skills"
check "aliased root: install exits 0" run_install "$H"
check "aliased root: nothing is linked into ~/.claude/skills" test -z "$(links_in "$H/.claude/skills")"
check "aliased root: install says so" grep -q 'agent skill adapters not linked' "$T/install.log"

# A checkout with no adapters folder owns no link, so uninstall must not touch any.
B="$T/bare-kit"; mkdir -p "$B"; cp install.sh "$B/"
H="$T/home-bare"; mkdir -p "$H/.claude" "$H/.agents/skills"; ln -s /tmp "$H/.agents/skills/kit-mine"
INSTALLER="$B/install.sh" run_install "$H" --uninstall
check "a kit with no adapters folder leaves a foreign link" test -L "$H/.agents/skills/kit-mine"

check "install never writes into the repo's skill folders" \
  test -z "$(find .agents/skills integrations/agent-skills \( -type l -o -path '.agents/skills/kit-*' \) 2>/dev/null)"

printf '\ntest-agent-skills.sh: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
