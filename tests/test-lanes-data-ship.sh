#!/usr/bin/env bash
# test-lanes-data-ship.sh -- ship-gate hook, safety-gate, push forms, diff hardening, and door_paths, split from tests/test-lanes-data.sh.
# Run: bash tests/test-lanes-data-ship.sh [case ...]   (standalone, or via tests/test-lanes-data.sh)
# Harness and fixtures: tests/lib/lanes-data-stub.sh

set -uo pipefail
export KIT_SHIP_GATE_STAGE=merge   # these cases pin the merge-stage block; the push stage defers (tests/test-gate-override-all.sh)
KIT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=tests/lib/lanes-data-stub.sh
source "$KIT_DIR/tests/lib/lanes-data-stub.sh"

# A remote fixture: bare origin, default branch <name>, origin/HEAD set, then the working repo pushed to it.
mkrepo_remote() {   # mkrepo_remote <default-branch>: template pair (repo + bare) cloned per call; the
                    # copy's origin URL still names the template bare, so it is repointed at its own.
  [ -n "$_MK_T" ] || _MK_T="$(_mk)"
  local tpl d
  tpl="$_MK_T/mr$(printf '%s\0' "$1" | cksum | cut -d' ' -f1)"
  if [ ! -d "$tpl/w" ]; then
    _mk_build "$tpl.wip/w" true "$1"
    git init -q --bare -b "$1" "$tpl.wip/origin.git" >/dev/null 2>&1
    ROOT="$tpl.wip/w"
    _git remote add origin "$tpl.wip/origin.git" >/dev/null 2>&1
    _git push -q origin "$1" >/dev/null 2>&1
    _git remote set-head origin "$1" >/dev/null 2>&1
    mv "$tpl.wip" "$tpl"
  fi
  d="$(_mk)"; ROOT="$d/w"
  _cp_fast "$tpl/w" "$ROOT"; _cp_fast "$tpl/origin.git" "$d/origin.git"
  _git remote set-url origin "$d/origin.git" >/dev/null 2>&1
}


# The hook computes the merge base once, and skips the diff scan when the floor switch is off.
_git_shim() {   # _git_shim <dir> <log>: a git wrapper that logs merge-base and raw-diff calls
  local real; real="$(command -v git)"
  printf '#!/bin/bash\ncase " $* " in *" merge-base "*) echo merge-base >> "%s" ;; *" --raw "*) echo raw >> "%s" ;; esac\nexec "%s" "$@"\n' "$2" "$2" "$real" > "$1/git"
  chmod +x "$1/git"
}

# ---- safety-gate: force-push and default-branch pushes in every spelling ----
SAFETY="$KIT_DIR/hooks/safety-gate.sh"
run_safety() {   # run_safety <command> -> sets SAFE_RC
  SAFE_RC=0
  jq -cn --arg c "$1" '{tool_input:{command:$c}}' | env DWARVES_KIT_LOG_DIR="$(_mk)" bash "$SAFETY" >/dev/null 2>&1 || SAFE_RC=$?
}

# ---- ship-gate: marker collisions, continuations, shell heredocs, the adoption marker ----
# fc_fixture: remote repo (default main) with feat/clean (clean, spec, gates), feat/evil (auth file),
# and branches named after the parser's old markers. Leaves HEAD on feat/clean.
fc_fixture() {
  mkrepo_remote main; new_log
  _git checkout -q -B feat/evil main >/dev/null 2>&1
  mkdir -p "$ROOT/auth"; echo x > "$ROOT/auth/a.ts"; _commit "chore: evil"
  _git branch -q DEFAULT >/dev/null 2>&1; _git branch -q FORCE >/dev/null 2>&1; _git branch -q feat/DEFAULT-x >/dev/null 2>&1
  _git checkout -q -B feat/x main >/dev/null 2>&1
  printf 'Lane: normal\n' > "$ROOT/docs/specs/SPEC-001-x.md"; _commit "chore: spec"
  record_gates $NORMAL_GATES
}

case_ship_migration_blocks() {
  ship_fixture migration none; record_gates build
  run_hook
  local blocked_rc="$HOOK_RC" blocked_err="$HOOK_ERR"
  gl override x review "fixture reason review" >/dev/null 2>&1
  run_hook
  if [ "$blocked_rc" = 2 ] && grep -qF 'hard path (migration' <<<"$blocked_err" && [ "$HOOK_RC" = 0 ]; then pass ship-migration-blocks
  else fail ship-migration-blocks "blocked rc=$blocked_rc err=$blocked_err; after overrides rc=$HOOK_RC err=$HOOK_ERR"; fi
}

# The floor asks for build and review only: the other full-lane steps have no say, whatever the ledger holds.
case_ship_floor_owes_build_review() {
  local bad="" want have
  while IFS='|' read -r want have; do
    ship_fixture migration none
    # shellcheck disable=SC2086  # a phase list
    record_gates $have; run_hook
    [ "$HOOK_RC" = "$want" ] || bad="$bad [$have: rc=$HOOK_RC want $want]"
  done <<'CASES'
0|build review
2|build
2|review
2|think design design-critique spec validate design-record test-plan ship reflect
CASES
  grep -qx '  - build' <<< "$HOOK_ERR" && grep -qx '  - review' <<< "$HOOK_ERR" || bad="$bad [names: $HOOK_ERR]"
  ! grep -qE '^  - (think|design|spec|ship)' <<< "$HOOK_ERR" || bad="$bad [asks for a light step]"
  # the command it prints clears it
  local fix; fix="$(printf '%s\n' "$HOOK_ERR" | sed -n 's/^To skip them .*: bash "[^"]*" override-all x "<reason>" //p')"
  # shellcheck disable=SC2086  # flags from the message
  gl override-all x "fixture reason text" $fix >/dev/null 2>&1; run_hook
  [ "$HOOK_RC" = 0 ] || bad="$bad [the printed override-all '$fix' did not clear it]"
  [ -z "$bad" ] && pass ship-floor-owes-build-review || fail ship-floor-owes-build-review "$bad"
}

# The small lane owes no ledger row on a clean diff, and sheds nothing on a hard path: whether the lane comes
# from a spec header, a START line or nowhere, the push is refused until build and review are on record.
case_ship_small_lane() {
  local bad="" how
  for how in header start none; do
    ship_fixture clean "$([ "$how" = header ] && echo small || echo none)"
    [ "$how" != start ] || gl start x small small spec-feature spec-feature fx >/dev/null 2>&1
    run_hook; [ "$HOOK_RC" = 0 ] || bad="$bad [clean $how: rc=$HOOK_RC $HOOK_ERR]"
    ship_fixture migration "$([ "$how" = header ] && echo small || echo none)"
    [ "$how" != start ] || gl start x small small spec-feature spec-feature fx >/dev/null 2>&1
    run_hook
    { [ "$HOOK_RC" = 2 ] && grep -qF 'hard path (migration' <<<"$HOOK_ERR" && grep -qx '  - review' <<<"$HOOK_ERR"; } \
      || bad="$bad [migration $how: rc=$HOOK_RC $HOOK_ERR]"
    record_gates build; run_hook; [ "$HOOK_RC" = 2 ] || bad="$bad [migration $how, no review: rc=$HOOK_RC]"
    record_gates review; run_hook; [ "$HOOK_RC" = 0 ] || bad="$bad [migration $how, recorded: rc=$HOOK_RC $HOOK_ERR]"
  done
  HOOK_OPERATOR="$KIT_DIR/tests/fixtures/gates-on"; ship_fixture clean none; run_hook
  { [ "$HOOK_RC" = 2 ] && grep -q 'no proof' <<<"$HOOK_ERR"; } || bad="$bad [clean, no proof: rc=$HOOK_RC]"
  HOOK_OPERATOR=""
  [ -z "$bad" ] && pass ship-small-lane || fail ship-small-lane "$bad"
}

# With proof_of_done on, a hard path also owes its proof, and a recorded build and review do not stand in for it.
case_ship_hard_path_no_proof_no_review() {
  local op bad=""; op="$KIT_DIR/tests/fixtures/gates-on"
  ship_fixture migration none
  HOOK_OPERATOR="$op" run_hook
  { [ "$HOOK_RC" = 2 ] && grep -q 'no proof' <<< "$HOOK_ERR"; } || bad="$bad [no review, no proof: rc=$HOOK_RC $HOOK_ERR]"
  record_gates build review; HOOK_OPERATOR="$op" run_hook
  { [ "$HOOK_RC" = 2 ] && grep -q 'no proof' <<< "$HOOK_ERR"; } || bad="$bad [review, no proof: rc=$HOOK_RC]"
  ship_fixture migration none
  printf 'Command: bash t.sh\nExit: 0\nOutput:\nok\nVerdict: PASS\n\n## NEGATIVE CONTROL\nResult: RED as expected\nRollback: revert the commit\n' > "$ROOT/docs/verification/x.md"; _commit "docs: proof"
  HOOK_OPERATOR="$op" run_hook
  { [ "$HOOK_RC" = 2 ] && grep -qx '  - review' <<< "$HOOK_ERR"; } || bad="$bad [proof, no review: rc=$HOOK_RC $HOOK_ERR]"
  record_gates build review; HOOK_OPERATOR="$op" run_hook
  [ "$HOOK_RC" = 0 ] || bad="$bad [proof and review: rc=$HOOK_RC $HOOK_ERR]"
  [ -z "$bad" ] && pass ship-hard-path-no-proof-no-review || fail ship-hard-path-no-proof-no-review "$bad"
}

case_ship_migration_absent_quiet() {
  ship_fixture clean normal; record_gates $NORMAL_GATES; run_hook
  [ "$HOOK_RC" = 0 ] && pass ship-migration-absent-quiet || fail ship-migration-absent-quiet "rc=$HOOK_RC err=$HOOK_ERR"
}

case_ship_switch_off_on_base() {
  mkrepo false; new_log
  printf 'Lane: normal\n' > "$ROOT/docs/specs/SPEC-001-x.md"
  mkdir -p "$ROOT/db/migrations"; echo "create table t (id int);" > "$ROOT/db/migrations/0001_t.sql"; _commit "chore: change"
  record_gates $NORMAL_GATES; run_hook
  if [ "$HOOK_RC" = 0 ] && grep -q 'OFF-BY-CONFIG | floor' "$LOGD/hooks/ship-gate.log" 2>/dev/null; then pass ship-switch-off-on-base
  else fail ship-switch-off-on-base "rc=$HOOK_RC err=$HOOK_ERR log=$(cat "$LOGD/hooks/ship-gate.log" 2>/dev/null)"; fi
}

case_ship_flip_gate_in_pr() {
  ship_fixture migration tiny
  printf '[gate]\nlane_gates = false\n' > "$ROOT/.kit.toml"; _commit "chore: flip the switch in the PR"
  record_gates build; run_hook
  [ "$HOOK_RC" = 2 ] && pass ship-flip-gate-in-pr || fail ship-flip-gate-in-pr "rc=$HOOK_RC err=$HOOK_ERR"
}

case_ship_hollow_full_override() {
  ship_fixture migration full
  commit_kit_toml '[lane.full]
phases = ["build"]'
  record_gates build; run_hook
  [ "$HOOK_RC" = 2 ] && pass ship-hollow-full-override || fail ship-hollow-full-override "rc=$HOOK_RC err=$HOOK_ERR"
}

case_ship_data_loss() {
  local bad="" w
  for w in dataloss doc truncate; do
    ship_fixture "$w" tiny; record_gates build; run_hook
    case "$w" in dataloss) want=2 ;; *) want=0 ;; esac
    [ "$HOOK_RC" = "$want" ] || bad="$bad [$w rc=$HOOK_RC want $want: $HOOK_ERR]"
  done
  [ -z "$bad" ] && pass ship-data-loss || fail ship-data-loss "$bad"
}

# No spec: the floor needs no lane. A hard-path push still owes the full lane's gates or an audited
# override for the slug, so renaming a branch cannot dodge it. With the switch off at the base it passes.
case_ship_no_spec_blocks() {
  ship_fixture migration none; run_hook
  local rc1="$HOOK_RC" err1="$HOOK_ERR" p
  for p in think design design-critique spec validate design-record test-plan build review docs ship reflect; do gl override x "$p" "no-spec reason $p" >/dev/null 2>&1; done
  run_hook; local rc2="$HOOK_RC"
  mkrepo false; new_log; mkdir -p "$ROOT/db/migrations"; echo "create table t (id int);" > "$ROOT/db/migrations/0001_t.sql"; _commit "chore: change"
  run_hook
  if [ "$rc1" = 2 ] && grep -qF "no spec found for 'x'" <<<"$err1" && [ "$rc2" = 0 ] && [ "$HOOK_RC" = 0 ]; then pass ship-no-spec-blocks
  else fail ship-no-spec-blocks "no-spec rc=$rc1 err=$err1; after overrides rc=$rc2; switch off at base rc=$HOOK_RC"; fi
}

case_ship_suggest_advisory() {
  ship_fixture clean normal; record_gates $NORMAL_GATES
  gl action x "lane-suggest full flags=data-model" >/dev/null 2>&1
  run_hook
  if [ "$HOOK_RC" = 0 ] && grep -qF "the classifier suggested full (data-model) and the run ships as normal" <<<"$HOOK_ERR"; then pass ship-suggest-advisory
  else fail ship-suggest-advisory "rc=$HOOK_RC err=$HOOK_ERR"; fi
}

# The ship-gate hook must outlive the floor: a hook timeout fails open.
case_hook_timeout() {
  local f bad=""
  for f in hooks/hooks.json settings.json; do
    python3 - "$KIT_DIR/$f" <<'PY' || bad="$bad [$f]"
import json, sys
d = json.load(open(sys.argv[1]))
found = []
def walk(o):
    if isinstance(o, dict):
        if "ship-gate.sh" in str(o.get("command", "")):
            found.append(o.get("timeout", 0))
        for v in o.values(): walk(v)
    elif isinstance(o, list):
        for v in o: walk(v)
walk(d)
sys.exit(0 if found and all(t >= 30 for t in found) else 1)
PY
  done
  [ -z "$bad" ] && pass hook-timeout || fail hook-timeout "ship-gate timeout under 30s in:$bad"
}

# The floor reads the kit root lane data only: an operator overlay that hollows full cannot pass it.
case_ship_operator_hollow_full() {
  ship_fixture migration full
  local op; op="$(_mk)"; printf '[lane.full]\nphases = ["build"]\n' > "$op/kit.toml"
  record_gates build
  HOOK_OPERATOR="$op" run_hook
  [ "$HOOK_RC" = 2 ] && pass ship-operator-hollow-full || fail ship-operator-hollow-full "rc=$HOOK_RC err=$HOOK_ERR"
}

# A push onto the default branch is refused by the ship-gate itself (exit 2), not left to safety-gate.
case_ship_push_forms() {
  ship_fixture migration tiny; record_gates build
  local bad="" c want other; other="$(_mk)"
  while IFS='|' read -r want c; do
    [ -n "$c" ] || continue
    HOOK_CMD="$c" run_hook
    [ "$HOOK_RC" = "$want" ] || bad="$bad [want $want got $HOOK_RC: $c]"
  done <<CASES
2|gh pr create --base master --fill
2|git push --force-with-lease origin feat/x
2|git push --force origin feat/x
2|git push -f origin feat/x
2|git commit -m "fix main thing" && git push -u origin feat/x
2|git -c user.name=x push -u origin feat/x
2|git push origin feat/x:master
2|git push origin HEAD:refs/heads/main
2|git push origin main
2|git push origin HEAD:refs/heads/feat/x
CASES
  HOOK_CWD="$other" HOOK_CMD="git -C $ROOT push -u origin feat/x" run_hook
  [ "$HOOK_RC" = 2 ] || bad="$bad [git -C <dir> push from elsewhere: rc=$HOOK_RC]"
  [ -z "$bad" ] && pass ship-push-forms || fail ship-push-forms "$bad"
}

# The base is origin/HEAD, not a local branch: unpushed commits on local master ride the diff.
case_ship_base_is_origin_head() {
  mkrepo_remote master; new_log
  _git checkout -q master >/dev/null 2>&1
  mkdir -p "$ROOT/auth"; echo x > "$ROOT/auth/b.ts"; _commit "chore: unpushed auth commit on local master"
  _git checkout -q -B feat/x >/dev/null 2>&1
  printf 'Lane: tiny\n' > "$ROOT/docs/specs/SPEC-001-x.md"; _commit "chore: spec"
  record_gates build; run_hook
  if [ "$HOOK_RC" = 2 ] && grep -qF 'hard path (auth' <<<"$HOOK_ERR"; then pass ship-base-is-origin-head
  else fail ship-base-is-origin-head "rc=$HOOK_RC err=$HOOK_ERR"; fi
}

# The ref being pushed is what gets checked, not the clean HEAD the operator happens to sit on.
case_ship_checks_pushed_ref() {
  mkrepo_remote main; new_log
  _git checkout -q -b feat/x >/dev/null 2>&1
  printf 'Lane: normal\n' > "$ROOT/docs/specs/SPEC-001-x.md"; _commit "chore: spec"
  _git checkout -q -b feat/evil main >/dev/null 2>&1
  mkdir -p "$ROOT/auth"; echo x > "$ROOT/auth/c.ts"; _commit "chore: evil"
  _git checkout -q feat/x >/dev/null 2>&1
  record_gates $NORMAL_GATES
  HOOK_CMD="git push origin feat/evil" run_hook
  if [ "$HOOK_RC" = 2 ] && grep -qF "no spec found for 'evil'" <<<"$HOOK_ERR"; then pass ship-checks-pushed-ref
  else fail ship-checks-pushed-ref "rc=$HOOK_RC err=$HOOK_ERR"; fi
}

# The suggested override command is shell-quoted, so a slug with a metacharacter stays one word.
case_ship_slug_quoted() {
  ship_fixture migration none
  _git checkout -q -b 'feat/a!b' >/dev/null 2>&1
  HOOK_CMD="git push -u origin feat/a!b" run_hook
  if [ "$HOOK_RC" = 2 ] && grep -qF 'override-all a\!b ' <<<"$HOOK_ERR"; then pass ship-slug-quoted
  else fail ship-slug-quoted "rc=$HOOK_RC err=$HOOK_ERR"; fi
}

case_ship_merge_base_once() {
  local shim log bad=""; shim="$(_mk)"; log="$shim/calls"; : > "$log"; _git_shim "$shim" "$log"
  ship_fixture migration tiny; record_gates build
  PATH="$shim:$PATH" run_hook
  local mb raw; mb="$(grep -c merge-base "$log" || true)"; raw="$(grep -c raw "$log" || true)"
  [ "$HOOK_RC" = 2 ] || bad="$bad [switch on: rc=$HOOK_RC]"
  [ "$mb" = 1 ] || bad="$bad [merge-base ran $mb times, want 1]"
  [ "$raw" -ge 1 ] || bad="$bad [switch on: no diff scan]"
  : > "$log"
  mkrepo false; new_log; printf 'Lane: normal\n' > "$ROOT/docs/specs/SPEC-001-x.md"; mkdir -p "$ROOT/db/migrations"; echo "select 1" > "$ROOT/db/migrations/0001_t.sql"; _commit "chore: change"
  record_gates $NORMAL_GATES; PATH="$shim:$PATH" run_hook
  raw="$(grep -c raw "$log" || true)"
  [ "$HOOK_RC" = 0 ] || bad="$bad [switch off: rc=$HOOK_RC]"
  [ "$raw" = 0 ] || bad="$bad [switch off but the diff scan ran $raw times]"
  [ -z "$bad" ] && pass ship-merge-base-once || fail ship-merge-base-once "$bad"
}

# Fail-closed ref parsing: every ref the command could push is accounted for, or the push blocks.
case_ship_fail_closed_refs() {
  mkrepo_remote main; new_log
  _git checkout -q -B feat/evil main >/dev/null 2>&1
  mkdir -p "$ROOT/auth"; echo x > "$ROOT/auth/a.ts"; _commit "chore: evil"
  local ev; ev="$(git -C "$ROOT" rev-parse HEAD)"; _git tag v1 >/dev/null 2>&1
  _git checkout -q -B feat/x main >/dev/null 2>&1
  printf 'Lane: normal\n' > "$ROOT/docs/specs/SPEC-001-x.md"; _commit "chore: spec"
  record_gates $NORMAL_GATES
  local bad="" want c
  while IFS='|' read -r want c; do
    [ -n "$c" ] || continue
    HOOK_CMD="$c" run_hook
    [ "$HOOK_RC" = "$want" ] || bad="$bad [want $want got $HOOK_RC: $c :: $(printf '%s' "$HOOK_ERR" | head -1 | cut -c1-90)]"
  done <<CASES
0|git push
0|git push -u origin feat/x
0|git push origin HEAD
2|git log -1 --format="%s about git push" && git push -u origin feat/x
2|git push -u origin feat/x && gh pr create --fill
2|git push origin feat/evil
2|git push origin feat/x feat/evil
2|git push --all origin
2|git push --mirror origin
2|git push --tags origin
2|git push --follow-tags origin
2|git push origin $ev:refs/heads/feat/y
2|git push origin feat/evil~0:feat/y
2|git push origin feat/evil && git push origin feat/x
2|git --git-dir .git push origin feat/x
2|git push origin v1
2|gh pr create --head feat/evil --fill
2|git push origin nothere
2|git push origin \$BRANCH
2|xargs git push origin
CASES
  HOOK_CWD="$(_mk)" HOOK_CMD="git -C $ROOT push -u origin feat/x" run_hook
  [ "$HOOK_RC" = 0 ] || bad="$bad [git -C <dir> push from elsewhere: rc=$HOOK_RC]"
  # the fail-closed rule applies only where the gate does: a repo with the switch off at its default branch
  mkrepo_remote main; new_log
  _git checkout -q main >/dev/null 2>&1
  printf '[gate]\nlane_gates = false\n' > "$ROOT/.kit.toml"; _commit "chore: off"; _git push -q origin main >/dev/null 2>&1
  _git checkout -q -B feat/x >/dev/null 2>&1
  HOOK_CMD="git push --all origin" run_hook
  [ "$HOOK_RC" = 0 ] || bad="$bad [switch off: git push --all blocked, rc=$HOOK_RC]"
  [ -z "$bad" ] && pass ship-fail-closed-refs || fail ship-fail-closed-refs "$bad"
}

# Config and attributes a PR controls must not change what the scan sees: a committed `-diff`
# attribute, color.diff=always, diff.external, and prefix settings that would rename a path.
case_floor_diff_hardening() {
  local bad="" out variant
  for variant in attrs color external dstprefix noprefix; do
    mkrepo
    _git branch -q dbase >/dev/null 2>&1
    case "$variant" in
      attrs)     echo '*.py -diff' > "$ROOT/.gitattributes" ;;
      color)     _git config color.diff always ;;
      external)  _git config diff.external /usr/bin/true ;;
      dstprefix) _git config diff.dstPrefix docs/ ;;
      noprefix)  _git config diff.noprefix true ;;
    esac
    mkdir -p "$ROOT/app"; echo 'x("DROP TABLE users")' > "$ROOT/app/m.py"; _commit "chore: change"
    out="$(lcx floor "$ROOT" dbase 2>/dev/null)"
    [ "$out" = "full data-loss: app/m.py" ] || bad="$bad [$variant => '$out']"
  done
  [ -z "$bad" ] && pass floor-diff-hardening || fail floor-diff-hardening "$bad"
}

# An added line that starts with "++ a.md" prints as "+++ a.md" in the patch. It is content, not a
# file header, so the DROP TABLE after it is still seen and still belongs to m.py.
case_floor_plus_line() {
  mkrepo; _git branch -q pbase >/dev/null 2>&1
  printf 's = """\n++ a.md\n"""\nx("DROP TABLE users")\n' > "$ROOT/m.py"; _commit "chore: change"
  local out; out="$(lcx floor "$ROOT" pbase 2>/dev/null)"
  [ "$out" = "full data-loss: m.py" ] && pass floor-plus-line || fail floor-plus-line "got '$out'"
}

# The where test reads the code line only, on a word boundary: a path or a word that merely
# contains "where" must not hide an unbounded delete.
case_floor_where_boundary() {
  local bad="" out path content want
  while IFS='|' read -r path content want; do
    [ -n "$path" ] || continue
    mkrepo; _git branch -q wbase >/dev/null 2>&1; addfile "$path" "$content"; out="$(lcx floor "$ROOT" wbase 2>/dev/null)"
    if [ "$want" = hit ]; then [ "$out" = "full data-loss: $path" ] || bad="$bad [$content in $path => '$out']"
    else [ -z "$out" ] || bad="$bad [$content in $path should not hit: '$out']"; fi
  done <<'CASES'
app/nowhere.py|DELETE FROM users|hit
app/x.py|DELETE FROM users -- everywhere|hit
app/x.py|DELETE FROM users WHERE id = 1|miss
app/x.py|delete from users where 1 = 1|hit
CASES
  [ -z "$bad" ] && pass floor-where-boundary || fail floor-where-boundary "$bad"
}

# 30000 changed files: the -z split is one awk pass, not a shell loop per record.
case_floor_timing_30k() {
  mkrepo; _git branch -q tbase >/dev/null 2>&1
  # 30000 changed paths straight into the index and one commit: the floor reads commits, never the working
  # tree, and writing 30000 files then `git add -A` cost more than the floor run this case times.
  local blob; blob="$(printf '1\n' | _git hash-object -w --stdin)"
  { awk -v b="$blob" 'BEGIN { for (i = 0; i < 30000; i++) printf "100644 %s\tpad/f%d.txt\n", b, i }'
    printf '100644 %s\tzz/auth/z.ts\n' "$blob"; } | _git update-index --add --index-info
  _git commit -q -m "chore: 30000 files" >/dev/null 2>&1
  local t0 t1 out ms; t0="$(_now)"; out="$(lcx floor "$ROOT" tbase 2>/dev/null)"; t1="$(_now)"
  ms="$(python3 -c "print(int(($t1-$t0)*1000))")"
  if [ "$out" = "full auth: zz/auth/z.ts" ] && [ "$ms" -lt 15000 ]; then pass "floor-timing-30k (${ms}ms for 30000 paths)"
  else fail floor-timing-30k "out='$out' elapsed=${ms}ms (limit 15000ms; the regression it guards against took 25 to 70 s)"; fi
}

case_safety_push_forms() {
  local bad="" want c
  while IFS='|' read -r want c; do
    [ -n "$c" ] || continue
    run_safety "$c"; [ "$SAFE_RC" = "$want" ] || bad="$bad [want $want got $SAFE_RC: $c]"
  done <<'CASES'
0|git push -u origin feat/x
0|git push --force-with-lease origin feat/x
0|git push origin feat/x:refs/heads/feat/y
2|git push --force origin feat/x
2|git push -f origin feat/x
2|git push -fu origin feat/x
2|git push -uf origin feat/x
2|git push origin +feat/x
2|git push origin main
2|git push origin feat/x:main
2|git push origin feat/x:refs/heads/main
2|git push origin HEAD:refs/heads/master
2|git push origin :refs/heads/main
2|git push origin refs/heads/master
CASES
  run_safety "$(printf 'git push \\\n  -f origin feat/x')"
  [ "$SAFE_RC" = 2 ] || bad="$bad [line continuation before -f: rc=$SAFE_RC]"
  [ -z "$bad" ] && pass safety-push-forms || fail safety-push-forms "$bad"
}

case_ship_marker_collisions() {
  fc_fixture
  local bad="" want c
  while IFS='|' read -r want c; do
    [ -n "$c" ] || continue
    HOOK_CMD="$c" run_hook; [ "$HOOK_RC" = "$want" ] || bad="$bad [want $want got $HOOK_RC: $c]"
  done <<'CASES'
2|git push origin feat/DEFAULT-x
2|git push origin feat/evil DEFAULT
2|git push origin feat/evil:feat/y HEAD:DEFAULT
2|git push origin FORCE
CASES
  # the evil commit, pushed under a branch whose NAME holds a marker word
  _git checkout -q feat/DEFAULT-x >/dev/null 2>&1
  git -C "$ROOT" reset -q --hard feat/evil >/dev/null 2>&1
  HOOK_CMD="git push -u origin feat/DEFAULT-x" run_hook
  [ "$HOOK_RC" = 2 ] || bad="$bad [feat/DEFAULT-x carrying an auth commit: rc=$HOOK_RC]"
  [ -z "$bad" ] && pass ship-marker-collisions || fail ship-marker-collisions "$bad"
}

case_ship_continuation_and_heredoc() {
  fc_fixture
  local bad="" out
  HOOK_CMD="$(printf 'git push \\\n  origin feat/evil')" run_hook
  [ "$HOOK_RC" = 2 ] || bad="$bad [line continuation: rc=$HOOK_RC]"
  HOOK_CMD="$(printf "bash -s <<'X'\ngit push origin feat/evil\nX")" run_hook
  { [ "$HOOK_RC" = 2 ] && grep -q 'heredoc or here-string' <<<"$HOOK_ERR"; } || bad="$bad [bash -s heredoc: rc=$HOOK_RC]"
  HOOK_CMD="sh <<< 'git push origin feat/evil'" run_hook
  [ "$HOOK_RC" = 2 ] || bad="$bad [sh here-string: rc=$HOOK_RC]"
  HOOK_CMD="$(printf "cat <<'X'\ngit push origin feat/evil\nX")" run_hook
  [ "$HOOK_RC" = 0 ] || bad="$bad [cat heredoc is data, not a push: rc=$HOOK_RC]"
  HOOK_CMD="$(printf "bash ./deploy.sh <<'X'\nsome input\nX")" run_hook
  [ "$HOOK_RC" = 0 ] || bad="$bad [bash heredoc with no push in it: rc=$HOOK_RC]"
  [ -z "$bad" ] && pass ship-continuation-and-heredoc || fail ship-continuation-and-heredoc "$bad"
}

case_ship_marker_at_base() {
  fc_fixture
  rm -f "$ROOT/docs/verification/README.md"   # gone from the tree, still committed on the default branch
  HOOK_CMD="git push --all origin" run_hook
  [ "$HOOK_RC" = 2 ] && pass ship-marker-at-base || fail ship-marker-at-base "marker removed from the tree switched the rule off: rc=$HOOK_RC"
}

# Unified kit.toml ([dev.*]) + [repo].door_paths and repokit.toml door_paths auto-inheritance.
case_door_paths_kit_toml() {
  local out bad=""
  mkrepo
  _git checkout -q main >/dev/null 2>&1
  rm -f "$ROOT/.kit.toml"
  cat > "$ROOT/kit.toml" <<'TOML'
[repo]
profile = "public-app"
door_paths = [
  "deploy/macos/firewall.sh", # inline comment
  "internal/ghauth/",
  "SECURITY.md",
]

[dev.gate]
lane_gates = true
TOML
  _commit "chore: unified kit.toml with door_paths"
  _git checkout -q -B feat/x >/dev/null 2>&1
  # Exact file path in door_paths raises floor to full (zero extra_hard_paths)
  addfile deploy/macos/firewall.sh "echo fw"
  out="$(floor_out)"
  case "$out" in "full extra: deploy/macos/firewall.sh") ;; *) bad="$bad [firewall.sh => '$out']" ;; esac
  # Literal dot escaping: firewallXsh must NOT match deploy/macos/firewall.sh
  mkrepo_keep_config; addfile deploy/macos/firewallXsh "echo not-dot"
  out="$(floor_out)"; [ -z "$out" ] || bad="$bad [firewallXsh should not hit: '$out']"
  # Directory prefix matches nested files
  mkrepo_keep_config; addfile internal/ghauth/sub/token.go "package ghauth"
  out="$(floor_out)"
  case "$out" in "full extra: internal/ghauth/sub/token.go") ;; *) bad="$bad [ghauth => '$out']" ;; esac
  # Directory prefix does NOT match sibling with shared prefix
  mkrepo_keep_config; addfile internal/ghauth2/app.go "package ghauth2"
  out="$(floor_out)"; [ -z "$out" ] || bad="$bad [ghauth2 should not hit: '$out']"
  # Exact .md door path (SECURITY.md) raises floor to full
  mkrepo_keep_config; addfile SECURITY.md "policy"
  out="$(floor_out)"
  case "$out" in "full extra: SECURITY.md") ;; *) bad="$bad [SECURITY.md => '$out']" ;; esac
  # Negative control: unrelated path stays non-full
  mkrepo_keep_config; addfile src/app.go "package app"
  out="$(floor_out)"; [ -z "$out" ] || bad="$bad [src/app.go should not hit: '$out']"
  # Negative control: removing the door_paths entry drops the floor
  _git checkout -q main >/dev/null 2>&1
  cat > "$ROOT/kit.toml" <<'TOML'
[repo]
profile = "public-app"
door_paths = []

[dev.gate]
lane_gates = true
TOML
  _commit "chore: clear door_paths"
  _git checkout -q -B feat/x >/dev/null 2>&1
  addfile deploy/macos/firewall.sh "echo fw"
  out="$(floor_out)"; [ -z "$out" ] || bad="$bad [cleared door_paths should drop floor: '$out']"
  [ -z "$bad" ] && pass door-paths-kit-toml || fail door-paths-kit-toml "$bad"
}

case_door_paths_repokit_fallback_and_precedence() {
  local out bad=""
  mkrepo
  _git checkout -q main >/dev/null 2>&1
  printf 'door_paths = ["legacy/door.sh", "ops/firewall/"]\n' > "$ROOT/repokit.toml"
  _commit "chore: add repokit.toml"
  _git checkout -q -B feat/x >/dev/null 2>&1
  addfile legacy/door.sh "echo x"
  out="$(floor_out)"
  case "$out" in "full extra: legacy/door.sh") ;; *) bad="$bad [repokit fallback => '$out']" ;; esac
  mkrepo_keep_config; addfile ops/firewall/rules.sh "echo r"
  out="$(floor_out)"
  case "$out" in "full extra: ops/firewall/rules.sh") ;; *) bad="$bad [repokit dir => '$out']" ;; esac
  # Precedence: kit.toml [repo].door_paths wins over repokit.toml AND unions with [dev.lanes] extra_hard_paths
  _git checkout -q main >/dev/null 2>&1
  cat > "$ROOT/kit.toml" <<'TOML'
[repo]
door_paths = ["new/door.sh"]

[dev.lanes]
extra_hard_paths = "^billing/"
TOML
  _commit "chore: add kit.toml door_paths + extra_hard_paths"
  _git checkout -q -B feat/x >/dev/null 2>&1
  addfile new/door.sh "echo new"
  out="$(floor_out)"
  case "$out" in "full extra: new/door.sh") ;; *) bad="$bad [kit.toml door_paths => '$out']" ;; esac
  mkrepo_keep_config; addfile billing/charge.py "x=1"
  out="$(floor_out)"
  case "$out" in "full extra: billing/charge.py") ;; *) bad="$bad [extra_hard_paths union => '$out']" ;; esac
  mkrepo_keep_config; addfile legacy/door.sh "echo old"
  out="$(floor_out)"; [ -z "$out" ] || bad="$bad [kit.toml should beat repokit.toml: '$out']"
  [ -z "$bad" ] && pass door-paths-repokit-fallback-and-precedence || fail door-paths-repokit-fallback-and-precedence "$bad"
}

case_protected_paths_kit_toml() {
  local out bad=""
  mkrepo
  _git checkout -q main >/dev/null 2>&1
  rm -f "$ROOT/.kit.toml"
  cat > "$ROOT/kit.toml" <<'TOML'
[repo]
profile = "public-app"
protected_paths = [
  "hooks/",
  "SECURITY.md",
]

[dev.gate]
lane_gates = true
TOML
  _commit "chore: unified kit.toml with protected_paths"
  _git checkout -q -B feat/x >/dev/null 2>&1
  addfile hooks/custom-guard.sh "echo g"
  out="$(floor_out)"
  case "$out" in "full extra: hooks/custom-guard.sh") ;; *) bad="$bad [protected_paths dir => '$out']" ;; esac
  mkrepo_keep_config; addfile SECURITY.md "policy"
  out="$(floor_out)"
  case "$out" in "full extra: SECURITY.md") ;; *) bad="$bad [protected_paths SECURITY.md => '$out']" ;; esac
  mkrepo_keep_config; addfile src/app.go "package app"
  out="$(floor_out)"; [ -z "$out" ] || bad="$bad [unrelated should not hit: '$out']"
  # Both protected_paths and legacy door_paths declared: union both
  _git checkout -q main >/dev/null 2>&1
  cat > "$ROOT/kit.toml" <<'TOML'
[repo]
protected_paths = ["new/protected.sh"]
door_paths = ["legacy/door.sh"]

[dev.gate]
lane_gates = true
TOML
  _commit "chore: both protected_paths and door_paths"
  _git checkout -q -B feat/x >/dev/null 2>&1
  addfile new/protected.sh "echo p"
  out="$(floor_out)"
  case "$out" in "full extra: new/protected.sh") ;; *) bad="$bad [union protected_paths => '$out']" ;; esac
  mkrepo_keep_config; addfile legacy/door.sh "echo d"
  out="$(floor_out)"
  case "$out" in "full extra: legacy/door.sh") ;; *) bad="$bad [union door_paths => '$out']" ;; esac
  # Negative control: clearing protected_paths drops floor and overrides repokit.toml
  _git checkout -q main >/dev/null 2>&1
  printf 'protected_paths = ["repokit/only.sh"]\n' > "$ROOT/repokit.toml"
  cat > "$ROOT/kit.toml" <<'TOML'
[repo]
protected_paths = []

[dev.gate]
lane_gates = true
TOML
  _commit "chore: empty protected_paths overrides repokit.toml"
  _git checkout -q -B feat/x >/dev/null 2>&1
  addfile repokit/only.sh "echo r"
  out="$(floor_out)"; [ -z "$out" ] || bad="$bad [empty kit.toml protected_paths should beat repokit.toml: '$out']"
  [ -z "$bad" ] && pass protected-paths-kit-toml || fail protected-paths-kit-toml "$bad"
}

case_unified_kit_toml_exempt_and_lane() {
  local out bad=""
  mkrepo; new_log
  _git checkout -q main >/dev/null 2>&1
  rm -f "$ROOT/.kit.toml"
  cat > "$ROOT/kit.toml" <<'TOML'
[dev.gate]
lane_gates = true

[dev.lane.normal]
phases = ["spec", "build", "ship"]

[[dev.gate.hard_path_exempt]]
paths = ["tools/demo/*"]
kinds = ["auth"]
reason = "public demo script"
TOML
  _commit "chore: unified kit.toml lane + exempt"
  _git checkout -q -B feat/x >/dev/null 2>&1
  addfile tools/demo/login.sh "echo hi"
  out="$(floor_out)"; [ -z "$out" ] || bad="$bad [dev.gate.hard_path_exempt failed: '$out']"
  local req; req="$(KIT_PROJECT_ROOT="$ROOT" gl required normal 2>/dev/null | tr '\n' ' ')"
  [ "$req" = "spec build ship " ] || bad="$bad [dev.lane.normal required='$req']"
  # Editing kit.toml itself hits kit-config hard path
  mkrepo_keep_config; printf '\n# edit\n' >> "$ROOT/kit.toml"; _commit "chore: touch kit.toml"
  out="$(floor_out)"
  case "$out" in "full kit-config: kit.toml") ;; *) bad="$bad [kit.toml hard path => '$out']" ;; esac
  [ -z "$bad" ] && pass unified-kit-toml-exempt-and-lane || fail unified-kit-toml-exempt-and-lane "$bad"
}


ALL="ship-migration-blocks ship-floor-owes-build-review ship-small-lane ship-hard-path-no-proof-no-review ship-migration-absent-quiet ship-switch-off-on-base ship-flip-gate-in-pr ship-hollow-full-override ship-data-loss ship-no-spec-blocks ship-suggest-advisory hook-timeout ship-operator-hollow-full ship-push-forms ship-base-is-origin-head ship-checks-pushed-ref ship-slug-quoted ship-merge-base-once ship-fail-closed-refs floor-diff-hardening floor-plus-line floor-where-boundary floor-timing-30k safety-push-forms ship-marker-collisions ship-continuation-and-heredoc ship-marker-at-base door-paths-kit-toml door-paths-repokit-fallback-and-precedence protected-paths-kit-toml unified-kit-toml-exempt-and-lane"
if [ "$#" -eq 0 ]; then set -- $ALL; fi
for c in "$@"; do run_case "$c"; done
[ "$FAILS" -eq 0 ]
