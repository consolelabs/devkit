#!/usr/bin/env bash
# test-ship-gate-policy-once.sh -- one push reads the [gate] switches with one gate-policy.sh call and the run
# ledger with one `show`, and the one call answers what single calls answer.
#
# A counter stands in front of gate-policy.sh and gate-ledger.sh in a copy of the kit. KIT_UNDER_TEST points the
# suite at another kit tree: on the code before this suite the policy count of a push is 3 and the suite fails.
#
# Run: bash tests/test-ship-gate-policy-once.sh   (exit 0 = all green)
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd -P)"
SRC="${KIT_UNDER_TEST:-$HERE}"
T="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
unset KIT_SHIP_GATE_STAGE KIT_ALLOW_DEFAULT_PUSH KIT_PROJECT_ROOT GIT_DIR GH_REPO
export GIT_CONFIG_NOSYSTEM=1 HOME="$T/home" KIT_LEDGER_DIR="$T/ledger" DEVKIT_LOG_DIR="$T/ledger"
mkdir -p "$HOME" "$T/kit"
PASS=0; FAIL=0
ok() { if [ "$2" = "$3" ]; then echo "ok - $1"; PASS=$((PASS + 1)); else echo "NOT ok - $1 (got '$2', want '$3')"; FAIL=$((FAIL + 1)); fi; }

cp -R "$SRC/hooks" "$SRC/lib" "$SRC/bin" "$SRC/defaults" "$T/kit/"
KIT="$T/kit"
export CLAUDE_PLUGIN_ROOT="$KIT" KIT_CONFIG_ROOT="$KIT" KIT_CONFIG_OPERATOR="$HERE/tests/fixtures/gates-on"
for f in gate-policy gate-ledger; do
  mv "$KIT/lib/gate/$f.sh" "$KIT/lib/gate/$f.real.sh"
  printf '#!/usr/bin/env bash\necho "%s ${1:-}" >> "%s/calls"\nexec bash "%s/lib/gate/%s.real.sh" "$@"\n' "$f" "$T" "$KIT" "$f" > "$KIT/lib/gate/$f.sh"
done

# An adopted repo with a GitHub-like origin. feat/x changes code and has no proof and no ledger.
R="$T/r"; git init -q -b main "$R"; git -C "$R" config user.email dev@users.noreply.github.com; git -C "$R" config user.name Dev
mkdir -p "$R/docs/verification" "$R/lib"; echo '# V' > "$R/docs/verification/README.md"; echo a > "$R/lib/a.sh"
git -C "$R" add -A; git -C "$R" commit -qm init
git init -q --bare -b main "$T/o.git"; git -C "$T/o.git" fetch -q "$R" main:main
git -C "$R" remote add origin "$T/o.git"; git -C "$R" fetch -q; git -C "$R" remote set-head origin main
git -C "$R" switch -q -c feat/x; echo b > "$R/lib/a.sh"; git -C "$R" commit -qam 'feat: b'

run() {   # run [VAR=val ...]: one push of the current branch; sets RC, ERR, POLICY (calls) and SHOW (calls)
  : > "$T/calls"
  local p; p="$(jq -n --arg d "$R" --arg c "git push -u origin $(git -C "$R" branch --show-current)" '{cwd: $d, tool_input: {command: $c}}')"
  ERR="$(cd "$R" && printf '%s' "$p" | env "$@" bash "$KIT/hooks/ship-gate.sh" 2>&1 >"$T/out")"; RC=$?
  POLICY="$(grep -c '^gate-policy ' "$T/calls")"; SHOW="$(grep -c '^gate-ledger show' "$T/calls")"
}

notice() { jq -r '.systemMessage // ""' "$T/out" 2>/dev/null | grep -c 'a fresh reader checked its spec'; }

echo "== one call per push =="
run; ok "push, no spec: the feature push goes through" "$RC" 0
ok "push, no spec: policy calls" "$POLICY" 1
ok "push, no spec: ledger show calls" "$SHOW" 1
for lane in normal full; do
  git -C "$R" switch -q -C "feat/$lane" feat/x
  # no countable task makes a normal-lane spec large, so the size rule reads the ledger too
  mkdir -p "$R/docs/specs"; printf '# S\nLane: %s\n' "$lane" > "$R/docs/specs/SPEC-001-$lane.md"; git -C "$R" add -A; git -C "$R" commit -qm 'docs: spec'
  run; ok "push, $lane spec: policy calls" "$POLICY" 1
  ok "push, $lane spec: ledger show calls" "$SHOW" 1
done
run KIT_SHIP_GATE_STAGE=merge
ok "merge stage: refused without proof" "$RC" 2
ok "merge stage: policy calls" "$POLICY" 1

echo "== the reused ledger rows still count =="
for p in build review; do bash "$KIT/lib/gate/gate-ledger.real.sh" record normal "$p" ran "fixture" >/dev/null 2>&1; done
git -C "$R" switch -q feat/normal; run
ok "large normal spec with no validate row: the notice names it" "$(notice)" 1
bash "$KIT/lib/gate/gate-ledger.real.sh" override normal validate "fixture waiver text" >/dev/null 2>&1; run
ok "... and a validate override clears it" "$(notice)" 0

echo "== one call answers what single calls answer =="
GP="$KIT/lib/gate/gate-policy.real.sh"; KEYS="$(bash "$GP" keys)"
same() {   # same <label>: every key, in the working tree and at main, both ways
  local k rev one many bad=""
  for k in $KEYS; do for rev in "" main; do
    if [ -n "$rev" ]; then bash "$GP" enabled "$k" "$R" --at "$rev" 2>/dev/null; else bash "$GP" enabled "$k" "$R" 2>/dev/null; fi
    if [ "$?" -eq 1 ]; then one=off; else one=on; fi
    many="$(bash "$GP" resolve "$R" commit_format@main "$k@$rev" "$k" 2>/dev/null | awk -F'\t' -v q="$k@$rev" '$1 == q { print $2; exit }')"
    [ "$one" = "$many" ] || bad="$bad $k@$rev:$one/$many"
  done; done
  ok "$1" "$bad" ""
}
git -C "$R" switch -q main
for op in "$HERE/tests/fixtures/gates-on" /nonexistent; do
  export KIT_CONFIG_OPERATOR="$op"; o="${op##*/}"
  rm -f "$R/.kit.toml"; same "$o: no project file"
  printf '[gate]\nproof_of_done = false\nlane_gates = true\nreview_verdict = false\n' > "$R/.kit.toml"; same "$o: project values, not committed"
  git -C "$R" add -A; git -C "$R" commit -qm 'chore: gates'; same "$o: project values, committed"
  printf '[dev.gate]\nproof_of_done = true\n' > "$R/kit.toml"; same "$o: kit.toml over .kit.toml, not committed"
  printf '[dev]\ngate.lane_gates = false\n' > "$R/kit.toml"; git -C "$R" add -A; git -C "$R" commit -qm 'chore: odd'; same "$o: a form the reader cannot read"
  git -C "$R" rm -q kit.toml .kit.toml; git -C "$R" commit -qm 'chore: clean'
done
ok "an unknown key is on" "$(bash "$GP" resolve "$R" nope)" "nope@"$'\t'"on"

echo "== a reader that cannot answer means on =="
printf '[gate]\nproof_of_done = false\nlane_gates = false\n' > "$R/.kit.toml"; git -C "$R" add -A; git -C "$R" commit -qm 'chore: off'
git -C "$T/o.git" fetch -q "$R" main:main; git -C "$R" fetch -q
git -C "$R" switch -q -c feat/off; echo c > "$R/lib/a.sh"; git -C "$R" commit -qam 'feat: c'
export KIT_CONFIG_OPERATOR="$HERE/tests/fixtures/gates-on"
run KIT_SHIP_GATE_STAGE=merge; ok "switched off in the repo: the merge stage passes" "$RC" 0
printf '#!/usr/bin/env bash\nexit 2\n' > "$KIT/lib/gate/gate-policy.sh"
run KIT_SHIP_GATE_STAGE=merge; ok "a broken reader: the merge stage blocks" "$RC" 2

echo; echo "passed $PASS, failed $FAIL"
[ "$FAIL" -eq 0 ]
