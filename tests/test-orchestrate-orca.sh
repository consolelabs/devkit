#!/usr/bin/env bash
# test-orchestrate-orca.sh
# Pins the opt-in Orca backend of lib/queue/orchestrate.sh against the stub in
# tests/fixtures/orca-stub/. Every case is hermetic: a temp git repo with a local bare origin, a
# temp state dir for the stub, a temp DWARVES_KIT_LOG_DIR. The live Orca runtime is never touched.
# Each case prints `PASS <name>` or `FAIL <name>: ...`; the suite ends with a Results line.
set -uo pipefail
unset ORCA_PERMISSION_MODE
KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ORCH="$KIT/lib/queue/orchestrate.sh"
STUB="$KIT/tests/fixtures/orca-stub/orca"
passed=0; failed=0; cfail=0; cname=""; cdetail=""

TMP="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT
export DWARVES_KIT_LOG_DIR="$TMP/kitlogs" CLAUDE_FLAGS="" TIER4_CLOSE=0 WAVE_CAP=2 ORCA_POLL_SECS=0
mkdir -p "$TMP/cfgroot" "$TMP/cfgproj"
export KIT_CONFIG_OPERATOR="$TMP/no-operator" KIT_CONFIG_ROOT="$TMP/cfgroot" KIT_PROJECT_ROOT="$TMP/cfgproj"

case_begin() { cname="$1"; cfail=0; cdetail=""; }
# A failed assertion prints its detail line AND keeps it for the FAIL line: tests/run-all.sh keeps only the
# FAIL lines of a failed suite plus a short tail, so a detail line printed earlier is lost from a nightly log.
fail_detail() {  # message
  cfail=$((cfail + 1)); echo "  [$cname] $1"
  cdetail="${cdetail:+$cdetail | }$(printf '%s' "$1" | tr '\n' ' ' | head -c 300)"
}
expect() {  # actual expected description
  [ "$1" = "$2" ] && return 0
  fail_detail "$3: expected '$2' got '$1'"
}
expect_match() {  # text regex description
  printf '%s' "$1" | grep -Eq -- "$2" && return 0
  fail_detail "$3: no match for /$2/ in: $(printf '%s' "$1" | head -c 300)"
}
expect_no_match() {
  printf '%s' "$1" | grep -Eq -- "$2" || return 0
  fail_detail "$3: unexpected match for /$2/"
}
case_end() {
  if [ "$cfail" = 0 ]; then echo "PASS $cname"; passed=$((passed + 1)); else echo "FAIL $cname: ${cdetail:0:900}"; failed=$((failed + 1)); fi
}

# Poison binaries: a sentinel proves they were called.
mkdir -p "$TMP/poison"
for b in orca gh; do
  printf '#!/usr/bin/env bash\necho "%s $*" >> "$POISON_SENTINEL"\nexit 0\n' "$b" > "$TMP/poison/$b"
  chmod +x "$TMP/poison/$b"
done
printf '#!/usr/bin/env bash\nexit 1\n' > "$TMP/failing-orca"; chmod +x "$TMP/failing-orca"
# BOARD_WORK_CMD fake: prints $BW_JSON when set, else an empty schema-1 view; BW_FAIL=1 exits 1.
cat > "$TMP/bw" <<'EOF'
#!/usr/bin/env bash
[ "${BW_FAIL:-0}" = 1 ] && exit 1
if [ -n "${BW_JSON:-}" ]; then printf '%s\n' "$BW_JSON"; else echo '{"schema":1,"orca":"ok","items":[]}'; fi
EOF
chmod +x "$TMP/bw"

# ---- fixture ---------------------------------------------------------------------------------
# SG-01 auto; SG-02 auto, depends SG-01; SG-03 gate, depends SG-02. A local bare origin; the mega
# dir sits inside the working clone.
build_case_tree() {  # DIR: the pristine fixture, built once; mkcase clones it per case
  local W="$1" REPO="$1/repo" MEGA="$1/repo/mega"
  git init -q --template= --bare -b master "$W/origin.git"
  git init -q --template= -b master "$REPO"
  git -C "$REPO" config user.email t@t.t; git -C "$REPO" config user.name t
  mkdir -p "$MEGA/goals"
  cat > "$MEGA/ROADMAP.md" <<'EOF'
# Mega-goal: orca fixture
## Sub-goals
- [ ] SG-01 first , auto , PR #__
- [ ] SG-02 second , auto , depends SG-01 , PR #__
- [ ] SG-03 third , gate , depends SG-02 , PR #__
EOF
  echo "POINTER: resume from ROADMAP" > "$MEGA/POINTER_PROMPT.md"
  printf '**Branch:** feat/orca-sg-01\nDone = one\n' > "$MEGA/goals/01-first.md"
  printf '**Branch:** feat/orca-sg-02\nDone = two\n' > "$MEGA/goals/02-second.md"
  printf '**Branch:** feat/orca-sg-03\nDone = three\n' > "$MEGA/goals/03-third.md"
  git -C "$REPO" add -A >/dev/null; git -C "$REPO" commit -qm init
  git -C "$REPO" remote add origin "$W/origin.git"; git -C "$REPO" push -q origin master
}
new_case_dirs() {  # sets W REPO MEGA STATE for a fresh case dir
  W="$(mktemp -d "$TMP/c.XXXXXX")" || exit 1; REPO="$W/repo"; MEGA="$REPO/mega"; STATE="$W/state"
}
# Fill the fresh case dir from a built tree. Each case still owns its copy of both repos. Only the
# clone's origin URL names the old path, so one set-url retargets it.
clone_case_tree() {  # SRC_DIR
  command cp -R "$1/." "$W/"
  git -C "$REPO" remote set-url origin "$W/origin.git"
}
mkcase() {  # sets W REPO MEGA STATE
  if [ -z "${CASE_TREE:-}" ]; then
    CASE_TREE="$(mktemp -d "$TMP/tree.XXXXXX")" || exit 1; build_case_tree "$CASE_TREE"
  fi
  new_case_dirs
  clone_case_tree "$CASE_TREE"
}
oenv() {  # run a command with the Orca env
  ORCA_CMD="$STUB" ORCA_STUB_STATE="$STATE" BOARD_WORK_CMD="$TMP/bw" GH_CMD="${GH_CMD:-$TMP/poison/gh}" \
  CLAUDE_CMD="$TMP/poison/claude" POISON_SENTINEL="$W/sentinel" ORCA_PERMISSION_MODE="${ORCA_PERMISSION_MODE-bypass}" "$@"
}
TO=$(command -v timeout || command -v gtimeout || true)   # bounds a run that must halt, when a timeout binary exists
orun()  { oenv bash "$ORCH" run "$MEGA" --backend orca "$@"; }
orun_t() { oenv ${TO:+"$TO" 60} bash "$ORCH" run "$MEGA" --backend orca; }
tick()  { ORCA_MAX_TICKS=1 orun >"$W/tick.out" 2>&1; }
ostat() { oenv bash "$ORCH" status "$MEGA" 2>/dev/null; }
sset()  { ORCA_STUB_STATE="$STATE" "$STUB" _set "$@"; }
st()    { ostat | awk -F'\t' -v s="$1" '$1==s{print $2" "$3}'; }
jqs()   { jq -r "$@" "$STATE/state.json"; }
calls() { cat "$STATE/calls.log" 2>/dev/null; }
tid()   { jqs --arg t "$1" '.tasks[]|select(.title==$t)|.id'; }   # "mega SG-01" -> task id
did()   { jqs --arg t "$(tid "$1")" '[.dispatches[]|select(.taskId==$t)][0].dispatchId // empty'; }
push_branch() { git -C "$REPO" push -q origin "master:refs/heads/$1"; }
flip()  { bash "$ORCH" flip "$MEGA" "$1" >/dev/null 2>&1; }
events() { cat "$MEGA/.orchestrate/events.log" 2>/dev/null; }
# Finish auto sub-goal N the way a good worker does: push the branch, flip the box, Orca completes the Task.
finish_auto() {  # NN
  push_branch "feat/orca-sg-$1"; flip "SG-$1"; sset task-status "$(tid "mega SG-$1")" completed
}

# Two independent sub-goals (no deps) with disjoint Touches; $1 is the first policy.
mk_indep() {  # policy1
  printf '# Mega-goal: independent\n## Sub-goals\n- [ ] SG-01 first , %s , PR #__\n- [ ] SG-02 second , auto , PR #__\n' "$1" > "$MEGA/ROADMAP.md"
  printf '**Branch:** feat/orca-sg-01\nDone = one\n\n## Touches\n- alpha/**\n' > "$MEGA/goals/01-first.md"
  printf '**Branch:** feat/orca-sg-02\nDone = two\n\n## Touches\n- beta/**\n' > "$MEGA/goals/02-second.md"
  mv -f "$MEGA/goals/03-third.md" "$W/03-third.md.unused"
}

# ---- stub-contract ---------------------------------------------------------------------------
tc_stub_contract() {
  case_begin stub-contract
  mkcase
  export ORCA_STUB_STATE="$STATE"
  v=$("$STUB" --version); expect "$v" "1.4.209" "version"
  r=$("$STUB" orchestration run-create --objective mega:x --json); rid=$(printf '%s' "$r" | jq -r .id)
  expect_match "$rid" '^run_' "run-create id"
  t=$("$STUB" orchestration task-create --spec s --task-title T --run "$rid" --retry-request k1 --json)
  tid1=$(printf '%s' "$t" | jq -r .id)
  t2=$("$STUB" orchestration task-create --spec s --task-title T --run "$rid" --retry-request k1 --json)
  expect "$(printf '%s' "$t2" | jq -r .id)" "$tid1" "retry-request replays the first result"
  "$STUB" orchestration task-list --run "$rid" --json | jq -e '.tasks|length==1' >/dev/null; expect "$?" 0 "task-list json"
  "$STUB" orchestration worker-start --task "$tid1" --agent claude --run "$rid" --json | jq -e .dispatchId >/dev/null; expect "$?" 0 "worker-start json"
  "$STUB" orchestration worker-list --run "$rid" --json | jq -e '.workers[0].projection.liveness=="live"' >/dev/null; expect "$?" 0 "worker-list json"
  "$STUB" orchestration gate-create --task "$tid1" --question q --json | jq -e .id >/dev/null; expect "$?" 0 "gate-create json"
  "$STUB" orchestration gate-list --run "$rid" --json | jq -e '.gates|length==1' >/dev/null; expect "$?" 0 "gate-list json"
  "$STUB" orchestration inbox --run "$rid" --json | jq -e '.messages|type=="array"' >/dev/null; expect "$?" 0 "inbox json"
  "$STUB" orchestration check --run "$rid" --json | jq -e 'has("delivery")' >/dev/null; expect "$?" 0 "check json"
  "$STUB" orchestration task-update --id "$tid1" --status blocked --json | jq -e .ok >/dev/null; expect "$?" 0 "task-update json"
  "$STUB" orchestration worker-stop --dispatch d --json >/dev/null; expect "$?" 0 "worker-stop"
  "$STUB" worktree ps --json | jq -e '.result.worktrees|type=="array"' >/dev/null; expect "$?" 0 "worktree ps json"
  "$STUB" orchestration reset --all >/dev/null 2>&1; expect "$?" 99 "orchestration reset exits 99"
  expect_match "$(calls)" 'orchestration reset --all' "the refused verb is logged"
  unset ORCA_STUB_STATE
  case_end
}

# ---- AC1 default path unchanged --------------------------------------------------------------
tc_AC1() {
  case_begin AC1
  mkcase
  printf '# Mega-goal: default fixture\n## Sub-goals\n- [ ] SG-01 only , auto , PR #__\n' > "$MEGA/ROADMAP.md"
  # The shebang must sit in column 0: with leading spaces the kernel refuses the exec (ENOEXEC) and the
  # calling bash re-runs the file as a script in a forked child, which intermittently dies with a
  # segfault under load (Homebrew bash 5.3 on the nightly host), failing the run with rc 1.
  cat > "$TMP/claude-flip" <<'EOF'
#!/usr/bin/env bash
cat >/dev/null
bash "$ORCH_UNDER_TEST" flip "$MEGA_UNDER_TEST" SG-01
EOF
  chmod +x "$TMP/claude-flip"
  export POISON_SENTINEL="$W/sentinel"
  run_default() {  # extra args...
    ( PATH="$TMP/poison:$PATH" ORCA_CMD="$TMP/poison/orca" CLAUDE_CMD="$TMP/claude-flip" ORCH_UNDER_TEST="$ORCH" MEGA_UNDER_TEST="$MEGA" \
      bash "$ORCH" run "$MEGA" "$@" ) >"$W/def.out" 2>&1
  }
  run_default; rc=$?; expect "$rc" 0 "no flag exits 0 (run output: $(tail -c 300 "$W/def.out" | tr '\n' ' '))"
  expect "$(cat "$W/sentinel" 2>/dev/null)" "" "no flag: poison never called"
  printf '# Mega-goal: default fixture\n## Sub-goals\n- [ ] SG-01 only , auto , PR #__\n' > "$MEGA/ROADMAP.md"
  run_default --backend claude; rc=$?; expect "$rc" 0 "--backend claude exits 0 (run output: $(tail -c 300 "$W/def.out" | tr '\n' ' '))"
  expect "$(cat "$W/sentinel" 2>/dev/null)" "" "--backend claude: poison never called"
  printf '# Mega-goal: default fixture\n## Sub-goals\n- [ ] SG-01 only , auto , PR #__\n' > "$MEGA/ROADMAP.md"
  fns=$(PATH="$TMP/poison:$PATH" ORCA_CMD="$TMP/poison/orca" CLAUDE_CMD="$TMP/claude-flip" ORCH_UNDER_TEST="$ORCH" MEGA_UNDER_TEST="$MEGA" \
    bash -c '. "$1"; cmd_run "$2" >/dev/null 2>&1; declare -F | awk "{print \$3}" | grep -E "^orca_(plan|tick|gate|derive|reset)$"' _ "$ORCH" "$MEGA")
  expect "$fns" "" "no backend function is defined on the default path"
  unset POISON_SENTINEL
  case_end
}

# ---- AC2 plan --------------------------------------------------------------------------------
tc_AC2() {
  case_begin AC2
  mkcase
  ORCA_MAX_TICKS=0 orun >"$W/o.out" 2>&1; expect "$?" 0 "plan-only run exits 0"
  c=$(calls)
  expect "$(printf '%s\n' "$c" | grep -c '^orchestration run-create')" 1 "one run-create"
  expect "$(printf '%s\n' "$c" | grep -c '^orchestration task-create')" 4 "four task-create"
  order=$(printf '%s\n' "$c" | grep '^orchestration task-create' | grep -oE -- '--task-title mega SG-0[0-9](:accept)?' | sed 's/--task-title //' | tr '\n' ',')
  expect "$order" "mega SG-01,mega SG-02,mega SG-03,mega SG-03:accept," "ROADMAP order, accept Task last"
  t1=$(tid "mega SG-01"); t2=$(tid "mega SG-02"); t3=$(tid "mega SG-03")
  expect "$(jqs --arg t "mega SG-02" '.tasks[]|select(.title==$t)|.deps|join(",")')" "$t1" "SG-02 depends on SG-01"
  expect "$(jqs --arg t "mega SG-03" '.tasks[]|select(.title==$t)|.deps|join(",")')" "$t2" "SG-03 depends on SG-02"
  expect "$(jqs --arg t "mega SG-03:accept" '.tasks[]|select(.title==$t)|.deps|join(",")')" "$t3" "accept depends on SG-03"
  expect "$(printf '%s\n' "$c" | grep '^orchestration task-create' | grep -c -- '--retry-request run_[0-9]*-SG-')" 4 "every task-create carries a retry request"
  expect "$(jqs '.keys|length')" 4 "four retry keys stored"
  ORCA_MAX_TICKS=0 orun >"$W/o.out" 2>&1
  expect "$(calls | grep -c '^orchestration task-create')" 4 "a second run creates no Task"
  expect "$(calls | grep -c '^orchestration run-create')" 1 "a second run creates no Run"
  case_end
}

# ---- AC3 dispatch ----------------------------------------------------------------------------
tc_AC3() {
  case_begin AC3
  mkcase
  ORCA_MAX_TICKS=0 orun >/dev/null 2>&1
  t1=$(tid "mega SG-01"); t2=$(tid "mega SG-02")
  sset task-status "$t2" ready       # Orca says ready, but SG-01's box is open
  tick
  expect_match "$(calls)" "worker-start --task $t1 " "SG-01 (Orca ready, no deps) starts"
  expect_no_match "$(calls)" "worker-start --task $t2 " "SG-02 with an open dep box is not started"
  # a Task that already has a stopped Dispatch is never started again
  mkcase
  ORCA_MAX_TICKS=0 orun >/dev/null 2>&1
  t1=$(tid "mega SG-01"); t2=$(tid "mega SG-02")
  finish_auto 01
  ORCA_STUB_STATE="$STATE" "$STUB" orchestration worker-start --task "$t2" --agent claude --run "$(cat "$MEGA/.orchestrate/orca/run")" --retry-of x --json >/dev/null
  d2=$(did "mega SG-02"); sset dispatch-status "$d2" stopped; sset liveness "$d2" exited; sset task-status "$t2" ready
  tick
  expect "$(calls | grep -c "worker-start --task $t2 ")" 1 "only the manual start; the backend adds none (prior-Dispatch guard)"
  case_end
}

# ---- AC4 negative control: a worker stopped mid-task -------------------------------------------
ac4_row() {  # builds the scenario, prints SG-02's `status` state and reason
  mkcase
  ORCA_MAX_TICKS=0 orun >/dev/null 2>&1
  finish_auto 01
  tick                                         # consumes SG-01, starts SG-02
  local before; before=$(st SG-02)
  d2=$(did "mega SG-02")
  sset liveness "$d2" exited     # the worker exits; the Task stays `dispatched`
  printf '%s\n%s\n' "$before" "$(st SG-02)"
}
tc_AC4() {
  case_begin AC4
  out=$(ac4_row)
  expect "$(printf '%s\n' "$out" | sed -n 1p)" "RUNNING -" "before the stop SG-02 is RUNNING"
  expect "$(printf '%s\n' "$out" | sed -n 2p)" "PARKED exited" "first status after the stop"
  case_end
}

# ---- AC5 unknown stays unknown -----------------------------------------------------------------
tc_AC5() {
  case_begin AC5
  mkcase
  tick; d1=$(did "mega SG-01")
  expect "$(st SG-01)" "RUNNING -" "control: a live worker is RUNNING"
  sset liveness "$d1" unverifiable
  expect_match "$(st SG-01)" '^INDETERMINATE' "liveness unverifiable"
  expect_no_match "$(st SG-01)" 'RUNNING|PARKED|DONE' "unverifiable never reads as RUNNING, PARKED or DONE"
  sset liveness "$d1" live
  grep -v 'SG-02' "$MEGA/.orchestrate/orca/map.tsv" > "$W/map.tmp"; cat "$W/map.tmp" > "$MEGA/.orchestrate/orca/map.tsv"
  expect "$(st SG-02)" "INDETERMINATE no-map-row" "no map row"
  out=$(ORCA_CMD="$TMP/failing-orca" ORCA_STUB_STATE="$STATE" BOARD_WORK_CMD="$TMP/bw" bash "$ORCH" status "$MEGA" 2>/dev/null | awk -F'\t' '$1=="SG-01"{print $2}')
  expect "$out" "INDETERMINATE" "ORCA_CMD exiting nonzero"
  case_end
}

# ---- AC6 DONE-UNSEEN then DONE ------------------------------------------------------------------
tc_AC6() {
  case_begin AC6
  mkcase
  tick; t1=$(tid "mega SG-01"); d1=$(did "mega SG-01")
  sset task-status "$t1" completed
  expect "$(st SG-01)" "DONE-UNSEEN -" "completed, box open, no shipped event"
  push_branch feat/orca-sg-01; flip SG-01
  tick
  expect "$(st SG-01)" "DONE -" "after the flip and one tick"
  expect_match "$(events)" $'\tSG-01\tshipped\t' "events.log has shipped for SG-01"
  expect_match "$(calls)" "worker-release --dispatch $d1" "worker-release for that dispatch"
  case_end
}

# ---- AC7 HELD and accept ------------------------------------------------------------------------
to_gate_pending() {  # drives the fixture until SG-03 finished and its gate is open
  # The ticks are the slow part, so the first call builds the state and every call gets its own
  # copy. The state the ticks wrote names the build dir (stub state, call log, worker prompts):
  # the copy rewrites that path to its own.
  if [ -z "${GATE_TREE:-}" ]; then
    mkcase
    ORCA_MAX_TICKS=0 orun >/dev/null 2>&1
    tick; finish_auto 01; tick; finish_auto 02; tick
    push_branch feat/orca-sg-03; sset task-status "$(tid "mega SG-03")" completed
    tick
    GATE_TREE="$W"
  fi
  new_case_dirs
  clone_case_tree "$GATE_TREE"
  local f
  grep -rlF --exclude-dir=.git -- "$GATE_TREE" "$W" | while IFS= read -r f; do
    sed "s|$GATE_TREE|$W|g" "$f" >| "$f.new" && mv -f "$f.new" "$f"
  done
}
tc_AC7() {
  case_begin AC7
  to_gate_pending
  t3a=$(tid "mega SG-03:accept")
  expect "$(calls | grep -c "gate-create --task $t3a ")" 1 "one gate-create on the accept Task"
  expect_match "$(st SG-03)" '^HELD gate gate_' "SG-03 is HELD"
  tick; tick
  expect "$(calls | grep -c "gate-create --task $t3a ")" 1 "gate-create issued once across ticks"
  expect_match "$(grep -c '^- \[ \] SG-03' "$MEGA/ROADMAP.md")" '^1$' "SG-03 box stays open while held"
  gid=$(jqs '.gates[0].id')
  sset gate-resolve "$gid" accept
  tick
  expect_match "$(grep '^- \[.\] SG-03' "$MEGA/ROADMAP.md")" '^- \[x\]' "the tick flipped the box"
  expect_match "$(events)" $'\tSG-03\tshipped\tgate '"$gid"' accept' "shipped event names the gate"
  expect "$(jqs --arg t "$t3a" '.tasks[]|select(.id==$t)|.status')" completed "accept Task completed"
  expect "$(st SG-03)" "DONE -" "SG-03 DONE after accept"
  expect "$(ls "$W/sentinel" 2>/dev/null)" "" "no gh call"
  # rework
  to_gate_pending
  gid=$(jqs '.gates[0].id'); sset gate-resolve "$gid" rework
  expect "$(st SG-03)" "BLOCKED rework" "rework reads BLOCKED rework"
  tick
  expect_match "$(grep '^- \[.\] SG-03' "$MEGA/ROADMAP.md")" '^- \[ \]' "rework leaves the box open"
  case_end
}

# ---- AC8 no self-claim ---------------------------------------------------------------------------
tc_AC8() {
  case_begin AC8
  mkcase
  tick; t1=$(tid "mega SG-01"); t2=$(tid "mega SG-02")
  sset task-status "$t1" completed      # box never flipped
  tick
  expect "$(st SG-01)" "BLOCKED no self-claim" "completed with an open box"
  expect_no_match "$(calls)" "worker-start --task $t2 " "the dependent is not started"
  case_end
}

# ---- AC9 rollback -------------------------------------------------------------------------------
tc_AC9() {
  case_begin AC9
  mkcase
  tick; t1=$(tid "mega SG-01"); t2=$(tid "mega SG-02"); run=$(cat "$MEGA/.orchestrate/orca/run"); d1=$(did "mega SG-01")
  sset task-status "$t2" ready
  ORCA_STUB_STATE="$STATE" "$STUB" orchestration worker-start --task "$t2" --agent claude --run "$run" --json >/dev/null
  d2=$(did "mega SG-02"); sset dispatch-status "$d2" stopped; sset liveness "$d2" exited
  sset task-status "$t1" completed
  # a Dispatch of another Run must never be touched
  jq '.dispatches += [{dispatchId:"disp_foreign",taskId:"task_foreign",runId:"run_other",dispatchStatus:"active",terminalState:"active",projection:{liveness:"live"},observation:{agentWait:null}}]' "$STATE/state.json" > "$STATE/s.tmp" && cat "$STATE/s.tmp" > "$STATE/state.json"
  expected_blocked=$(jqs '.tasks[]|select(.status!="completed")|.id' | sort | tr '\n' ',')
  : > "$STATE/calls.log"
  oenv bash "$ORCH" orca-reset "$MEGA" >"$W/reset.out" 2>&1; expect "$?" 0 "orca-reset exits 0"
  c=$(calls)
  expect "$(printf '%s\n' "$c" | grep -c 'worker-stop')" 1 "one worker-stop (the live Dispatch)"
  expect_match "$c" "worker-stop --dispatch $d1" "the live Dispatch is stopped"
  expect_no_match "$c" "worker-stop --dispatch $d2" "an exited Dispatch is not stopped"
  expect "$(printf '%s\n' "$c" | grep -c 'worker-release')" 2 "both of this Run's Dispatches are released"
  expect_no_match "$c" 'foreign' "the other Run's Dispatch is untouched"
  expect_no_match "$c" 'orchestration reset' "never the global reset"
  got_blocked=$(printf '%s\n' "$c" | grep -oE 'task-update --id [a-z_0-9]+ --status blocked' | awk '{print $3}' | sort | tr '\n' ',')
  expect "$got_blocked" "$expected_blocked" "every Task not completed is set to blocked"
  expect_no_match "$c" "task-update --id $t1 " "the completed Task is left alone"
  expect "$(ls "$MEGA/.orchestrate/orca/map.tsv" 2>/dev/null)" "" "map.tsv moved aside"
  local rst=( "$MEGA/.orchestrate/orca/map.tsv.reset-"* )
  expect "$([ -e "${rst[0]}" ] && printf '%s' "${#rst[@]}" || echo 0)" 1 "the moved map is kept"
  case_end
}

# ---- AC10 pre-flight -----------------------------------------------------------------------------
tc_AC10() {
  case_begin AC10
  mkcase
  oenv bash "$ORCH" run "$MEGA" --backend foo >/dev/null 2>&1; expect "$?" 64 "--backend foo"
  MEGA_BACKEND=foo oenv bash "$ORCH" run "$MEGA" >/dev/null 2>&1; expect "$?" 64 "MEGA_BACKEND=foo"
  printf 'Harness: codex\n' >> "$MEGA/goals/02-second.md"
  orun >"$W/o.out" 2>&1; expect "$?" 64 "Harness: codex under the Orca backend"
  expect "$(ls "$STATE/calls.log" 2>/dev/null)" "" "zero Orca calls"
  out=$(MEGA_BACKEND=orca oenv bash "$ORCH" run "$MEGA" --backend claude --dry-run 2>&1)
  expect_no_match "$out" 'backend orca' "the flag wins over MEGA_BACKEND"
  case_end
}

# ---- AC13 inbox ack after acting ------------------------------------------------------------------
tc_AC13() {
  case_begin AC13
  mkcase
  tick; t1=$(tid "mega SG-01"); run=$(cat "$MEGA/.orchestrate/orca/run")
  qid=$(sset message question "$t1")
  expect "$(st SG-01)" "PARKED question" "an unanswered question parks the sub-goal"
  sset message worker_done "$t1" >/dev/null
  finish_auto 01
  tick
  expect "$(calls | grep -c -- '--ack')" 0 "no ack while the question is unanswered"
  sset reply "$qid"
  tick
  expect "$(calls | grep -c -- '--ack')" 1 "exactly one ack after the reply"
  expect_match "$(calls)" 'check --run [a-z_0-9]+ --ack dlv_' "the ack names the delivery"
  tick
  expect "$(calls | grep -c -- '--ack')" 1 "no second ack"
  case_end
}

# ---- AC15 run lock ---------------------------------------------------------------------------------
tc_AC15() {
  case_begin AC15
  mkcase
  sleep 300 & live=$!
  mkdir -p "$MEGA/.orchestrate/orca/run.lock"; echo "$live" > "$MEGA/.orchestrate/orca/run.lock/pid"
  ORCA_MAX_TICKS=0 orun >"$W/o.out" 2>&1; rc=$?
  expect "$rc" 75 "a live holder blocks a second runner"
  expect_match "$(cat "$W/o.out")" "pid $live" "the message names the holder pid"
  kill "$live" 2>/dev/null; wait "$live" 2>/dev/null
  ORCA_MAX_TICKS=0 orun >"$W/o.out" 2>&1; expect "$?" 0 "a dead holder is reclaimed"
  expect "$(ls "$MEGA/.orchestrate/orca/run.lock" 2>/dev/null)" "" "the lock is released on exit"
  case_end
}

# ---- AC16 ticking and errors -------------------------------------------------------------------------
tc_AC16() {
  case_begin AC16
  to_gate_pending
  gid=$(jqs '.gates[0].id')
  ORCA_MAX_TICKS=3 orun >"$W/o.out" 2>&1; expect "$?" 0 "a pending gate keeps the runner ticking"
  expect_match "$(cat "$W/o.out")" 'tick bound reached \(3\)' "three ticks ran while the gate was pending"
  sset gate-resolve "$gid" accept
  ORCA_MAX_TICKS=1 orun >"$W/o.out" 2>&1
  expect_match "$(grep '^- \[.\] SG-03' "$MEGA/ROADMAP.md")" '^- \[x\]' "the next tick processes the accept"
  # gate timeout
  to_gate_pending
  gid=$(jqs '.gates[0].id')
  ORCA_GATE_TIMEOUT_SECS=1 ORCA_POLL_SECS=1 orun >"$W/o.out" 2>&1; expect "$?" 0 "gate timeout exits 0"
  expect_match "$(cat "$W/o.out")" "held: SG-03 awaiting gate $gid" "the held line names the SG and gate"
  expect_match "$(grep '^- \[.\] SG-03' "$MEGA/ROADMAP.md")" '^- \[ \]' "SG-03 stays open"
  # status footer
  sleep 300 & live=$!
  mkdir -p "$MEGA/.orchestrate/orca/run.lock"; echo "$live" > "$MEGA/.orchestrate/orca/run.lock/pid"
  out=$(ostat)
  expect_match "$out" "runner pid $live alive" "status prints the runner pid"
  expect_match "$out" 'last tick [0-9]+s ago' "status prints the last-tick age"
  kill "$live" 2>/dev/null; wait "$live" 2>/dev/null
  # unreachable
  mkcase
  ORCA_STUB_FAIL_VERB=task-list orun >"$W/o.out" 2>&1; expect "$?" 1 "five failed ticks halt with exit 1"
  expect_match "$(cat "$W/o.out")" 'orca-unreachable: task-list' "the halt names the verb"
  expect "$(grep -c 'tick read failed' "$W/o.out")" 5 "exactly five failed ticks"
  # version
  mkcase
  sset version 1.4.100
  ORCA_MAX_TICKS=0 orun >"$W/o.out" 2>&1; expect "$?" 64 "an old Orca fails pre-flight"
  expect_match "$(cat "$W/o.out")" 'orca-too-old: 1.4.100' "the message names the version"
  case_end
}

# ---- rule order --------------------------------------------------------------------------------------
tc_rule_order() {
  case_begin rule-order
  mkcase
  tick; t1=$(tid "mega SG-01"); run=$(cat "$MEGA/.orchestrate/orca/run"); d1=$(did "mega SG-01")
  sset task-status "$t1" completed
  tick
  expect "$(st SG-01)" "BLOCKED no self-claim" "consumed and rejected reads BLOCKED"
  ORCA_STUB_STATE="$STATE" "$STUB" orchestration worker-start --task "$t1" --agent claude --run "$run" --retry-of "$d1" --json >/dev/null
  sset task-status "$t1" completed
  expect "$(st SG-01)" "DONE-UNSEEN -" "a retry Dispatch starts clean"
  case_end
}

# ---- view fallback -----------------------------------------------------------------------------------
tc_view_fallback() {
  case_begin view-fallback
  mkcase
  tick
  good='{"schema":1,"orca":"ok","items":[{"item":"mega/SG-01","origin":"mega","flags":["PARKED"],"agent":{"state":"idle","idle_s":1500},"rung":"built","reasons":[]}]}'
  BW_JSON="$good" ostat > "$W/v1.out"
  expect "$(awk -F'\t' '$1=="SG-01"{print $2" "$3" "$6}' "$W/v1.out")" "PARKED idle 1500s built" "control: schema 1 with a PARKED flag"
  export BW_JSON="${good/\"schema\":1/\"schema\":2}"
  expect "$(awk -F'\t' '$1=="SG-01"{print $2" "$6}' <(ostat))" "RUNNING ?" "schema 2: rung ? and no idle PARKED"
  export BW_JSON="${good/\"orca\":\"ok\"/\"orca\":\"error\"}"
  expect "$(awk -F'\t' '$1=="SG-01"{print $2}' <(ostat))" "RUNNING" "top-level orca not ok: no idle signal"
  export BW_JSON="$good" BW_FAIL=1
  expect "$(awk -F'\t' '$1=="SG-01"{print $2" "$6}' <(ostat))" "RUNNING ?" "board work exits 1: rung ?"
  unset BW_JSON BW_FAIL
  expect "$(st SG-02)" "WAITING deps SG-01" "other states unchanged"
  case_end
}

# ---- mutation check: the AC4 control can fail ----------------------------------------------------------
tc_mutation_check() {
  case_begin mutation-check
  sed 's/\[ "\$live" = exited \]/false/' "$KIT/lib/queue/orca-backend.sh" > "$TMP/orca-backend.mutant.sh"
  expect "$(grep -c 'false; then _S_STATE=PARKED' "$TMP/orca-backend.mutant.sh")" 1 "the mutant drops the exited branch"
  row=$(ORCA_BACKEND_LIB="$TMP/orca-backend.mutant.sh" ac4_row | sed -n 2p)
  [ "$row" != "PARKED exited" ] || fail_detail "AC4 stayed green on the mutant"
  expect_match "$row" '^INDETERMINATE' "the mutant falls to INDETERMINATE (never a false RUNNING)"
  case_end
}

tc_start_failure() {
  case_begin start-failure
  mkcase
  ORCA_STUB_FAIL_VERB=worker-start ORCA_MAX_TICKS=1 orun >"$W/o.out" 2>&1
  expect "$(st SG-01)" "INDETERMINATE start-outcome-unknown" "a failed worker-start is unknown, not rejected"
  tick; tick
  expect "$(calls | grep -c 'worker-start')" 1 "the backend never relaunches a start of unknown outcome"
  case_end
}

tc_status_and_dry_run() {
  case_begin status-and-dry-run
  mkcase
  oenv bash "$ORCH" status "$MEGA" >/dev/null 2>&1; expect "$?" 0 "status with no Orca run prints the claude-backend report (exit 0)"
  out=$(orun --dry-run 2>&1); expect "$?" 0 "dry-run exits 0"
  expect_match "$out" 'task SG-03:accept' "dry-run names the accept Task"
  expect "$(ls "$STATE/calls.log" 2>/dev/null)" "" "dry-run makes no Orca call"
  expect "$(ls "$MEGA/.orchestrate/orca/run.lock" 2>/dev/null)" "" "dry-run takes no lock"
  case_end
}

tc_terminal_halts() {
  case_begin terminal-halts
  # start-outcome-unknown: the failed start is remembered; the next runner halts with that reason
  mkcase
  ORCA_STUB_FAIL_VERB=worker-start ORCA_MAX_TICKS=1 orun >"$W/o.out" 2>&1
  orun_t >"$W/o.out" 2>&1; expect "$?" 1 "start-outcome-unknown halts the run"
  expect_match "$(cat "$W/o.out")" 'halted: SG-01 INDETERMINATE start-outcome-unknown' "names the SG and reason"
  # no-map-row: Task creation keeps failing, so no row ever exists
  mkcase
  ORCA_STUB_FAIL_VERB=task-create orun_t >"$W/o.out" 2>&1; expect "$?" 1 "no-map-row halts the run"
  expect_match "$(cat "$W/o.out")" 'halted: SG-01 INDETERMINATE no-map-row' "names the SG and reason"
  # completed-and-consumed-but-box-open: the box was checked, consumed, then reopened
  mkcase
  tick; finish_auto 01; tick
  { sed -n '1,2p' "$MEGA/ROADMAP.md"; echo '- [ ] SG-01 first , auto , PR #__'; grep '^- \[.\] SG-0[23]' "$MEGA/ROADMAP.md"; } > "$W/rm2.tmp"
  cat "$W/rm2.tmp" > "$MEGA/ROADMAP.md"
  orun_t >"$W/o.out" 2>&1; expect "$?" 1 "consumed-but-box-open halts the run"
  expect_match "$(cat "$W/o.out")" 'halted: SG-01 INDETERMINATE completed-and-consumed-but-box-open' "names the SG and reason"
  case_end
}

tc_start_guard() {
  case_begin start-guard
  mkcase
  tick; t1=$(tid "mega SG-01"); d1=$(did "mega SG-01")
  sset dispatch-status "$d1" stopped; sset liveness "$d1" exited; sset task-status "$t1" ready
  ORCA_STUB_DROP_STOPPED=1 tick
  expect "$(calls | grep -c "worker-start --task $t1 ")" 1 "a recorded start blocks a restart even when Orca drops the stopped row"
  case_end
}

tc_occupied_unknown() {
  case_begin occupied-unknown
  mkcase; mk_indep auto
  WAVE_CAP=1 ORCA_MAX_TICKS=1 orun >"$W/o.out" 2>&1
  t2=$(tid "mega SG-02")
  sset liveness "$(did "mega SG-01")" unverifiable
  expect_match "$(st SG-01)" '^INDETERMINATE' "control: SG-01 is INDETERMINATE"
  WAVE_CAP=1 ORCA_MAX_TICKS=1 orun >"$W/o.out" 2>&1
  expect_no_match "$(calls)" "worker-start --task $t2 " "an INDETERMINATE worker still occupies the cap"
  case_end
}

tc_gate_bang() {
  case_begin gate-bang
  mkcase; mk_indep 'gate!'
  tick
  t2=$(tid "mega SG-02")
  expect_no_match "$(calls)" "worker-start --task $t2 " "a gate! sub-goal starts alone"
  sset liveness "$(did "mega SG-01")" unverifiable
  tick
  expect_no_match "$(calls)" "worker-start --task $t2 " "an INDETERMINATE gate! sub-goal blocks every other start"
  case_end
}

tc_gate_per_dispatch() {
  case_begin gate-per-dispatch
  to_gate_pending
  t3=$(tid "mega SG-03"); t3a=$(tid "mega SG-03:accept"); run=$(cat "$MEGA/.orchestrate/orca/run")
  g1=$(jqs '.gates[0].id'); d3=$(did "mega SG-03")
  sset gate-resolve "$g1" rework
  expect "$(st SG-03)" "BLOCKED rework" "rework blocks"
  ORCA_STUB_STATE="$STATE" "$STUB" orchestration worker-start --task "$t3" --agent claude --run "$run" --retry-of "$d3" --json >/dev/null
  expect "$(st SG-03)" "RUNNING -" "the retry Dispatch is RUNNING, not still BLOCKED rework"
  sset task-status "$t3" completed
  tick
  expect "$(calls | grep -c "gate-create --task $t3a ")" 2 "the retry is gated again"
  expect "$(jqs '.gates|length')" 2 "a second gate exists"
  expect_match "$(st SG-03)" '^HELD gate gate_' "SG-03 is HELD on the new gate"
  case_end
}

tc_footer_type() {
  case_begin footer-type
  mkcase
  tick; sset message escalation "$(tid "mega SG-01")" >/dev/null
  expect_match "$(ostat)" 'oldest unacked delivery: [0-9]+s \(escalation\)' "the footer names the oldest message type"
  case_end
}

tc_lock_start() {
  case_begin lock-start
  mkcase
  tail -f /dev/null & live=$!
  mkdir -p "$MEGA/.orchestrate/orca/run.lock"; echo "$live" > "$MEGA/.orchestrate/orca/run.lock/pid"
  ps -o lstart= -p "$live" | tr -s ' ' > "$MEGA/.orchestrate/orca/run.lock.start"
  ORCA_MAX_TICKS=0 orun >"$W/o.out" 2>&1; expect "$?" 75 "live pid with a matching start time holds the lock"
  echo "Thu Jan  1 00:00:00 1970" > "$MEGA/.orchestrate/orca/run.lock.start"
  ORCA_MAX_TICKS=0 orun >"$W/o.out" 2>&1; expect "$?" 0 "live pid with a different start time (recycled pid) is reclaimed"
  kill "$live" 2>/dev/null; wait "$live" 2>/dev/null
  case_end
}

tc_env_validate() {
  case_begin env-validate
  mkcase
  ORCA_POLL_SECS=abc ORCA_MAX_TICKS=0 orun >"$W/o.out" 2>&1; expect "$?" 64 "non-numeric ORCA_POLL_SECS"
  ORCA_ERROR_LIMIT=0 ORCA_MAX_TICKS=0 orun >"$W/o.out" 2>&1; expect "$?" 64 "ORCA_ERROR_LIMIT below 1"
  ORCA_GATE_TIMEOUT_SECS=-5 ORCA_MAX_TICKS=0 orun >"$W/o.out" 2>&1; expect "$?" 64 "negative ORCA_GATE_TIMEOUT_SECS"
  expect "$(ls "$STATE/calls.log" 2>/dev/null)" "" "no Orca call for any of them"
  case_end
}

tc_backoff() {
  case_begin backoff
  mkcase
  # A `sleep` shim logs its argument and returns at once, so the assertion reads the waits, not the clock.
  mkdir -p "$W/shim"
  printf '#!/bin/sh\necho "$1" >> "%s/sleeps"\n' "$W" > "$W/shim/sleep"; chmod +x "$W/shim/sleep"
  PATH="$W/shim:$PATH" ORCA_POLL_SECS=5 ORCA_ERROR_LIMIT=3 ORCA_STUB_FAIL_VERB=task-list orun >"$W/o.out" 2>&1; rc=$?
  expect "$rc" 1 "halts at the error limit"
  expect "$(tr '\n' ' ' < "$W/sleeps")" "10 20 " "the wait doubles from a nonzero poll: 5 -> 10 -> 20"
  case_end
}

tc_permission_pin() {
  case_begin permission-pin
  mkcase
  ORCA_PERMISSION_MODE=ask ORCA_MAX_TICKS=0 orun >"$W/o.out" 2>&1; expect "$?" 64 "a non-bypass attestation is refused"
  expect_match "$(cat "$W/o.out")" 'bypass-permissions' "the refusal tells the operator what to set"
  ORCA_PERMISSION_MODE='' ORCA_MAX_TICKS=0 orun >"$W/o.out" 2>&1; expect "$?" 64 "no attestation is refused"
  expect "$(ls "$STATE/calls.log" 2>/dev/null)" "" "no Orca call before the refusal"
  mkdir -p "$W/cfgroot-bypass" "$W/cfgroot-empty" "$W/cfgproj-bypass"
  printf '[mega]\norca_permission_mode = "bypass"\n' > "$W/cfgroot-bypass/kit.toml"
  printf '[mega]\norca_permission_mode = "bypass"\n' > "$W/cfgproj-bypass/.kit.toml"
  env -u ORCA_PERMISSION_MODE KIT_CONFIG_ROOT="$W/cfgroot-bypass" KIT_PROJECT_ROOT="$W/cfgproj" \
    ORCA_MAX_TICKS=0 ORCA_CMD="$STUB" ORCA_STUB_STATE="$STATE" BOARD_WORK_CMD="$TMP/bw" \
    bash "$ORCH" run "$MEGA" --backend orca >"$W/o.out" 2>&1
  expect "$?" 0 "kit-root [mega] orca_permission_mode=bypass satisfies attestation"
  mkcase
  env -u ORCA_PERMISSION_MODE KIT_CONFIG_ROOT="$W/cfgroot-empty" KIT_PROJECT_ROOT="$W/cfgproj-bypass" \
    ORCA_MAX_TICKS=0 ORCA_CMD="$STUB" ORCA_STUB_STATE="$STATE" BOARD_WORK_CMD="$TMP/bw" \
    bash "$ORCH" run "$MEGA" --backend orca >"$W/o.out" 2>&1
  expect "$?" 64 "project .kit.toml orca_permission_mode=bypass is ignored"
  case_end
}

tc_reset_safety() {
  case_begin reset-safety
  mkcase
  tick; d1=$(did "mega SG-01")
  # a stop that fails must not be followed by a release
  ORCA_STUB_FAIL_VERB=worker-stop oenv bash "$ORCH" orca-reset "$MEGA" >"$W/r.out" 2>&1; expect "$?" 1 "a failed stop makes reset exit 1"
  expect_no_match "$(calls)" "worker-release --dispatch $d1" "no release after a failed stop"
  # a live runner blocks reset
  mkcase; tick
  tail -f /dev/null & live=$!
  mkdir -p "$MEGA/.orchestrate/orca/run.lock"; echo "$live" > "$MEGA/.orchestrate/orca/run.lock/pid"
  oenv bash "$ORCH" orca-reset "$MEGA" >"$W/r.out" 2>&1; expect "$?" 75 "reset refuses while a live runner holds the lock"
  kill "$live" 2>/dev/null; wait "$live" 2>/dev/null
  expect "$(ls "$MEGA/.orchestrate/orca/map.tsv" 2>/dev/null | wc -l | tr -d ' ')" 1 "the map is untouched"
  case_end
}

# ---- per-sub-goal agent (build plan row 4) ---------------------------------------------------
tc_per_sg_agent() {
  case_begin per-sg-agent
  mkcase
  mkdir -p "$W/cfgroot" "$W/cfgroot-empty" "$W/cfgproj" \
    "$W/home-g1-ok/.gemini/antigravity-cli" "$W/home-g1-missing" \
    "$W/home-g1-empty/.gemini/antigravity-cli" "$W/home-g1-true/.gemini/antigravity-cli" \
    "$W/home-g1-str/.gemini/antigravity-cli"
  printf '{"useG1Credits":false}\n' > "$W/home-g1-ok/.gemini/antigravity-cli/settings.json"
  printf '{}\n' > "$W/home-g1-empty/.gemini/antigravity-cli/settings.json"
  printf '{"useG1Credits":true}\n' > "$W/home-g1-true/.gemini/antigravity-cli/settings.json"
  printf '{"useG1Credits":"false"}\n' > "$W/home-g1-str/.gemini/antigravity-cli/settings.json"
  printf '[mega]\nenabled_agent_clis = "antigravity devin codex"\ndefault_model = "sonnet"\n' > "$W/cfgroot/kit.toml"
  printf '**Branch:** feat/orca-sg-01\nHarness: antigravity\nModel: gemini-4-neon\nEffort: medium\nDone = one\n' > "$MEGA/goals/01-first.md"
  printf '**Branch:** feat/orca-sg-02\nHarness: devin\nModel: swe-2-1-medium\nDone = two\n' > "$MEGA/goals/02-second.md"
  printf '**Branch:** feat/orca-sg-03\nDone = three\n' > "$MEGA/goals/03-third.md"

  # Positive: per-sub-goal --agent, model, effort; global ORCA_AGENT is ignored; devin drops Model: with WARN.
  HOME="$W/home-g1-ok" ORCA_AGENT=codex KIT_CONFIG_ROOT="$W/cfgroot" KIT_PROJECT_ROOT="$W/cfgproj" tick
  expect "$?" 0 "enabled Harness: antigravity with useG1Credits=false exits 0"
  t1=$(tid "mega SG-01"); t2=$(tid "mega SG-02"); t3=$(tid "mega SG-03")
  c=$(calls)
  expect_match "$c" "worker-start --task $t1 --agent antigravity .*--model gemini-4-neon --effort medium" "SG-01 dispatches --agent antigravity --model gemini-4-neon --effort medium"
  finish_auto 01
  HOME="$W/home-g1-ok" ORCA_AGENT=codex KIT_CONFIG_ROOT="$W/cfgroot" KIT_PROJECT_ROOT="$W/cfgproj" tick
  expect "$?" 0 "enabled Harness: devin with Model: tick exits 0"
  expect "$(grep -c 'WARN:.*Model:.*ignored for devin' "$W/tick.out")" 1 "devin with Model: warns once on Orca path"
  c=$(calls)
  expect_match "$c" "worker-start --task $t2 --agent devin " "SG-02 dispatches --agent devin"
  local line2; line2=$(printf '%s\n' "$c" | grep "worker-start --task $t2 ")
  expect_no_match "$line2" '--model|swe-2-1-medium' "negative control: devin with Model: receives no --model on Orca path"
  finish_auto 02
  HOME="$W/home-g1-ok" ORCA_AGENT=codex KIT_CONFIG_ROOT="$W/cfgroot" KIT_PROJECT_ROOT="$W/cfgproj" tick
  expect_match "$(calls)" "worker-start --task $t3 --agent claude " "absent Harness: defaults to --agent claude even with ORCA_AGENT=codex"

  # Fail-closed Blocker 2 on Orca path: temp HOME checks useG1Credits == false in settings.json.
  local g1_name g1_home
  for g1_name in missing empty true string-false; do
    mkcase
    mkdir -p "$W/cfgroot-ag" "$W/cfgproj-ag"
    printf '[mega]\nenabled_agent_clis = "antigravity"\n' > "$W/cfgroot-ag/kit.toml"
    printf '**Branch:** feat/orca-sg-01\nHarness: antigravity\nModel: gemini-4-neon\nDone = one\n' > "$MEGA/goals/01-first.md"
    case "$g1_name" in
      missing)      g1_home="$TMP/home-g1-none-$RANDOM" ;;
      empty)        g1_home="$W/home-g1-e"; mkdir -p "$g1_home/.gemini/antigravity-cli"; printf '{}\n' > "$g1_home/.gemini/antigravity-cli/settings.json" ;;
      true)         g1_home="$W/home-g1-t"; mkdir -p "$g1_home/.gemini/antigravity-cli"; printf '{"useG1Credits":true}\n' > "$g1_home/.gemini/antigravity-cli/settings.json" ;;
      string-false) g1_home="$W/home-g1-s"; mkdir -p "$g1_home/.gemini/antigravity-cli"; printf '{"useG1Credits":"false"}\n' > "$g1_home/.gemini/antigravity-cli/settings.json" ;;
    esac
    HOME="$g1_home" KIT_CONFIG_ROOT="$W/cfgroot-ag" KIT_PROJECT_ROOT="$W/cfgproj-ag" ORCA_MAX_TICKS=1 orun >"$W/o.out" 2>&1
    expect "$?" 64 "antigravity fail-closed ($g1_name useG1Credits) exits 64"
    expect_match "$(cat "$W/o.out")" 'settings\.json' "antigravity fail-closed ($g1_name) names settings.json"
    expect_match "$(cat "$W/o.out")" 'useG1Credits' "antigravity fail-closed ($g1_name) names useG1Credits"
    expect "$(ls "$STATE/calls.log" 2>/dev/null)" "" "antigravity fail-closed ($g1_name) makes zero worker-start calls"
  done

  # Negative control 1: disabled Harness: antigravity exits 64 with zero worker-start calls (project .kit.toml cannot enable it).
  mkcase
  mkdir -p "$W/home-g1-dis/.gemini/antigravity-cli"
  printf '{"useG1Credits":false}\n' > "$W/home-g1-dis/.gemini/antigravity-cli/settings.json"
  printf '**Branch:** feat/orca-sg-01\nHarness: antigravity\nModel: gemini-4-neon\nEffort: medium\nDone = one\n' > "$MEGA/goals/01-first.md"
  mkdir -p "$W/cfgroot-empty" "$W/cfgproj-evil"
  printf '[mega]\nenabled_agent_clis = ""\n' > "$W/cfgroot-empty/kit.toml"
  printf '[mega]\nenabled_agent_clis = "antigravity"\n' > "$W/cfgproj-evil/.kit.toml"
  HOME="$W/home-g1-dis" KIT_CONFIG_ROOT="$W/cfgroot-empty" KIT_PROJECT_ROOT="$W/cfgproj-evil" ORCA_MAX_TICKS=1 orun >"$W/o.out" 2>&1
  expect "$?" 64 "negative control: disabled antigravity exits 64"
  expect "$(ls "$STATE/calls.log" 2>/dev/null)" "" "negative control: zero worker-start or Orca calls when disabled"

  # Negative control 2: enabled harness without an Orca agent (pi, opencode) fails pre-flight with exit 64.
  mkdir -p "$W/cfgroot-pi"
  printf '[mega]\nenabled_agent_clis = "pi opencode"\n' > "$W/cfgroot-pi/kit.toml"
  for nonorca in pi opencode; do
    mkcase
    printf '**Branch:** feat/orca-sg-01\nHarness: %s\nDone = one\n' "$nonorca" > "$MEGA/goals/01-first.md"
    KIT_CONFIG_ROOT="$W/cfgroot-pi" ORCA_MAX_TICKS=1 orun >"$W/o.out" 2>&1
    expect "$?" 64 "negative control: $nonorca under Orca exits 64 pre-flight"
    expect "$(ls "$STATE/calls.log" 2>/dev/null)" "" "negative control: $nonorca records zero worker-start calls"
  done
  case_end
}

# ---- fan-in: 2+ deps wait for merged PRs, base = default branch (build plan row 5) -----------
tc_fan_in() {
  case_begin fan-in
  mkcase
  cat > "$MEGA/ROADMAP.md" <<'EOF'
# Mega-goal: fan-in
## Sub-goals
- [ ] SG-01 first , auto , PR #101
- [ ] SG-02 second , auto , PR #102
- [ ] SG-03 join , auto , depends SG-01 SG-02 , PR #__
EOF
  printf '**Branch:** feat/orca-sg-01\nDone = one\n\n## Touches\n- alpha/**\n' > "$MEGA/goals/01-first.md"
  printf '**Branch:** feat/orca-sg-02\nDone = two\n\n## Touches\n- beta/**\n' > "$MEGA/goals/02-second.md"
  printf '**Branch:** feat/orca-sg-03\nDone = join\n' > "$MEGA/goals/03-third.md"

  cat > "$W/fake-gh" <<EOF
#!/usr/bin/env bash
[ "\$1 \$2" = "pr view" ] || exit 1
ref="\$3"
printf '%s\n' "\$ref" >> "$W/gh.calls"
awk -F= -v r="\$ref" '\$1==r {print \$2; exit}' "$W/pr-states"
EOF
  chmod +x "$W/fake-gh"
  printf '101=OPEN\n102=OPEN\n' > "$W/pr-states"

  GH_CMD="$W/fake-gh" ORCA_MAX_TICKS=0 orun >"$W/o.out" 2>&1
  expect "$?" 0 "fan-in plan-only run exits 0"
  t1=$(tid "mega SG-01"); t2=$(tid "mega SG-02"); t3=$(tid "mega SG-03")
  expect "$(jqs --arg t "mega SG-03" '.tasks[]|select(.title==$t)|.deps|join(",")')" "$t1,$t2" "SG-03 task carries both dep ids"

  GH_CMD="$W/fake-gh" tick
  finish_auto 01
  finish_auto 02

  # Negative control: one dep PR still OPEN -> WAITING deps-unmerged, no start, runner keeps ticking (exit 0).
  printf '101=MERGED\n102=OPEN\n' > "$W/pr-states"
  : > "$W/gh.calls"
  expect "$(GH_CMD="$W/fake-gh" st SG-03)" "WAITING deps-unmerged" "one OPEN dep PR puts SG-03 in WAITING deps-unmerged"
  expect_match "$(cat "$W/gh.calls")" '101' "fake-gh checked PR 101"
  expect_match "$(cat "$W/gh.calls")" '102' "fake-gh checked PR 102"
  GH_CMD="$W/fake-gh" ORCA_MAX_TICKS=1 orun >"$W/o.out" 2>&1
  expect "$?" 0 "WAITING deps-unmerged keeps runner alive instead of halting"
  expect_no_match "$(calls)" "worker-start --task $t3 " "negative control: SG-03 does not start while PR #102 is OPEN"

  # Negative control: CLOSED dependency PR marks fan-in SG-03 BLOCKED deps-closed-unmerged and halts.
  printf '101=MERGED\n102=CLOSED\n' > "$W/pr-states"
  expect "$(GH_CMD="$W/fake-gh" st SG-03)" "BLOCKED deps-closed-unmerged" "closed dep PR marks SG-03 BLOCKED deps-closed-unmerged"
  printf '101=OPEN\n102=CLOSED\n' > "$W/pr-states"
  expect "$(GH_CMD="$W/fake-gh" st SG-03)" "BLOCKED deps-closed-unmerged" "closed dep PR overrides OPEN dep PR as BLOCKED deps-closed-unmerged"
  GH_CMD="$W/fake-gh" orun_t >"$W/o.out" 2>&1
  expect "$?" 1 "closed dep PR halts runner instead of waiting forever"
  expect_match "$(cat "$W/o.out")" 'halted:.*SG-03 BLOCKED deps-closed-unmerged' "halt message names SG-03 BLOCKED deps-closed-unmerged"
  expect_no_match "$(calls)" "worker-start --task $t3 " "closed dep PR never dispatches SG-03"

  # Positive: both dep PRs MERGED -> READY -> worker-start with --base-branch master (default branch).
  printf '101=MERGED\n102=MERGED\n' > "$W/pr-states"
  expect "$(GH_CMD="$W/fake-gh" st SG-03)" "READY -" "both dep PRs MERGED makes SG-03 READY"
  GH_CMD="$W/fake-gh" tick
  expect_match "$(calls)" "worker-start --task $t3 .*--base-branch master" "fan-in SG-03 starts with --base-branch master"

  # Branch fallback when dep lines carry PR #__ instead of PR #<n>.
  mkcase
  cat > "$MEGA/ROADMAP.md" <<'EOF'
# Mega-goal: fan-in-branch
## Sub-goals
- [ ] SG-01 first , auto , PR #__
- [ ] SG-02 second , auto , PR #__
- [ ] SG-03 join , auto , depends SG-01 SG-02 , PR #__
EOF
  printf '**Branch:** feat/orca-sg-01\nDone = one\n\n## Touches\n- alpha/**\n' > "$MEGA/goals/01-first.md"
  printf '**Branch:** feat/orca-sg-02\nDone = two\n\n## Touches\n- beta/**\n' > "$MEGA/goals/02-second.md"
  printf '**Branch:** feat/orca-sg-03\nDone = join\n' > "$MEGA/goals/03-third.md"
  cat > "$W/fake-gh" <<EOF
#!/usr/bin/env bash
[ "\$1 \$2" = "pr view" ] || exit 1
ref="\$3"
printf '%s\n' "\$ref" >> "$W/gh.calls"
awk -F= -v r="\$ref" '\$1==r {print \$2; exit}' "$W/pr-states"
EOF
  chmod +x "$W/fake-gh"
  printf 'feat/orca-sg-01=MERGED\nfeat/orca-sg-02=OPEN\n' > "$W/pr-states"
  : > "$W/gh.calls"
  GH_CMD="$W/fake-gh" tick
  t3=$(tid "mega SG-03")
  finish_auto 01; finish_auto 02
  expect "$(GH_CMD="$W/fake-gh" st SG-03)" "WAITING deps-unmerged" "branch lookup: OPEN dep waits"
  expect_match "$(cat "$W/gh.calls")" 'feat/orca-sg-02' "fake-gh checked branch feat/orca-sg-02"
  printf 'feat/orca-sg-01=MERGED\nfeat/orca-sg-02=MERGED\n' > "$W/pr-states"
  GH_CMD="$W/fake-gh" tick
  expect_match "$(calls)" "worker-start --task $t3 .*--base-branch master" "branch lookup: both MERGED starts on master"
  case_end
}

# ---- auto backend + pin .orchestrate/backend (build plan row 6) ------------------------------
tc_backend_auto() {
  case_begin backend-auto
  cat > "$TMP/claude-flip-auto" <<'EOF'
#!/usr/bin/env bash
prompt=$(cat)
id=$(printf '%s' "$prompt" | grep -oE 'SG-[0-9]+' | head -1)
awk -v id="$id" '{ if ($0 ~ ("^- \\[ \\] " id " ")) sub(/\[ \]/, "[x]"); print }' "$MOCK_ROADMAP" > "$MOCK_ROADMAP.tmp" && mv "$MOCK_ROADMAP.tmp" "$MOCK_ROADMAP"
EOF
  chmod +x "$TMP/claude-flip-auto"

  mk_one_sg() {
    mkcase
    printf '# Mega-goal: auto fixture\n## Sub-goals\n- [ ] SG-01 only , auto , PR #__\n' > "$MEGA/ROADMAP.md"
    mkdir -p "$W/cfgroot" "$W/cfgproj"
  }

  # 1. Stub Orca down (task-list fails) -> picks headless claude, logs why, pins claude.
  mk_one_sg
  printf '[mega]\norca_permission_mode = "bypass"\n' > "$W/cfgroot/kit.toml"
  out=$(env -u ORCA_PERMISSION_MODE ORCA_STUB_FAIL_VERB=task-list ORCA_CMD="$STUB" ORCA_STUB_STATE="$STATE" \
    CLAUDE_CMD="$TMP/claude-flip-auto" MOCK_ROADMAP="$MEGA/ROADMAP.md" KIT_CONFIG_ROOT="$W/cfgroot" \
    bash "$ORCH" run "$MEGA" --backend auto 2>&1)
  expect "$?" 0 "auto with failing task-list completes on headless claude"
  expect_match "$out" 'backend: auto -> claude \(orca orchestration task-list --json failed\)' "logs why task-list fallback happened"
  expect "$(cat "$MEGA/.orchestrate/backend" 2>/dev/null)" "claude" "pins .orchestrate/backend to claude"

  # 2. Stub Orca unreachable (--version fails) and version too old -> picks headless, logs why.
  mk_one_sg
  printf '[mega]\norca_permission_mode = "bypass"\n' > "$W/cfgroot/kit.toml"
  out=$(env -u ORCA_PERMISSION_MODE ORCA_CMD="$TMP/failing-orca" CLAUDE_CMD="$TMP/claude-flip-auto" \
    MOCK_ROADMAP="$MEGA/ROADMAP.md" KIT_CONFIG_ROOT="$W/cfgroot" bash "$ORCH" run "$MEGA" --backend auto 2>&1)
  expect "$?" 0 "auto with unreachable orca completes on headless claude"
  expect_match "$out" 'backend: auto -> claude \(orca --version failed' "logs why --version fallback happened"

  mk_one_sg
  printf '[mega]\norca_permission_mode = "bypass"\n' > "$W/cfgroot/kit.toml"
  sset version 1.4.100
  out=$(env -u ORCA_PERMISSION_MODE ORCA_CMD="$STUB" ORCA_STUB_STATE="$STATE" CLAUDE_CMD="$TMP/claude-flip-auto" \
    MOCK_ROADMAP="$MEGA/ROADMAP.md" KIT_CONFIG_ROOT="$W/cfgroot" bash "$ORCH" run "$MEGA" --backend auto 2>&1)
  expect "$?" 0 "auto with old orca completes on headless claude"
  expect_match "$out" 'backend: auto -> claude \(orca version .* < 1\.4\.209\)' "logs why old-version fallback happened"

  # 3. Stub Orca up + kit-root orca_permission_mode=bypass + no --backend flag -> picks orca, pins orca.
  mk_one_sg
  printf '[mega]\norca_permission_mode = "bypass"\n' > "$W/cfgroot/kit.toml"
  out=$(env -u ORCA_PERMISSION_MODE ORCA_MAX_TICKS=1 ORCA_CMD="$STUB" ORCA_STUB_STATE="$STATE" \
    BOARD_WORK_CMD="$TMP/bw" CLAUDE_CMD="$TMP/poison/claude" POISON_SENTINEL="$W/sentinel" \
    KIT_CONFIG_ROOT="$W/cfgroot" KIT_PROJECT_ROOT="$W/cfgproj" bash "$ORCH" run "$MEGA" 2>&1)
  expect "$?" 0 "default run (auto) with Orca up and bypass attested picks orca"
  expect_match "$out" 'backend: auto -> orca' "logs auto -> orca"
  expect "$(cat "$MEGA/.orchestrate/backend" 2>/dev/null)" "orca" "pins .orchestrate/backend to orca"
  expect_match "$(calls)" 'worker-start' "orca started a worker"
  expect "$(cat "$W/sentinel" 2>/dev/null)" "" "poison claude never called"

  # 4. Resume reads .orchestrate/backend and never re-decides (even when Orca goes down or up).
  out=$(env -u ORCA_PERMISSION_MODE ORCA_STUB_FAIL_VERB=task-list ORCA_ERROR_LIMIT=2 ORCA_CMD="$STUB" \
    ORCA_STUB_STATE="$STATE" BOARD_WORK_CMD="$TMP/bw" CLAUDE_CMD="$TMP/poison/claude" \
    POISON_SENTINEL="$W/sentinel" KIT_CONFIG_ROOT="$W/cfgroot" bash "$ORCH" run "$MEGA" 2>&1)
  expect "$?" 1 "pinned orca stays on orca when Orca goes down (halting orca-unreachable)"
  expect_match "$out" 'orca-unreachable: task-list' "resume did not switch mid-run to headless"
  expect "$(cat "$W/sentinel" 2>/dev/null)" "" "poison claude never called on pinned orca resume"

  # Conflicting explicit --backend on a pinned run refuses with exit 64.
  env -u ORCA_PERMISSION_MODE KIT_CONFIG_ROOT="$W/cfgroot" bash "$ORCH" run "$MEGA" --backend claude >"$W/c.out" 2>&1
  expect "$?" 64 "explicit --backend claude on orca-pinned run is refused"

  # Pinned claude stays on claude even when Orca comes up and bypass is attested.
  mk_one_sg
  mkdir -p "$MEGA/.orchestrate"
  printf 'claude\n' > "$MEGA/.orchestrate/backend"
  printf '[mega]\norca_permission_mode = "bypass"\n' > "$W/cfgroot/kit.toml"
  env -u ORCA_PERMISSION_MODE ORCA_CMD="$STUB" ORCA_STUB_STATE="$STATE" CLAUDE_CMD="$TMP/claude-flip-auto" \
    MOCK_ROADMAP="$MEGA/ROADMAP.md" KIT_CONFIG_ROOT="$W/cfgroot" bash "$ORCH" run "$MEGA" >"$W/c.out" 2>&1
  expect "$?" 0 "pinned claude resumes on claude even when Orca is up"
  expect "$(ls "$STATE/calls.log" 2>/dev/null)" "" "pinned claude makes zero Orca calls"

  # 5. Negative control: repo .kit.toml / kit.toml with backend key changes nothing.
  mk_one_sg
  printf '[mega]\nbackend = "orca"\norca_permission_mode = "bypass"\n' > "$W/cfgproj/.kit.toml"
  printf '[dev.mega]\nbackend = "orca"\norca_permission_mode = "bypass"\n' > "$W/cfgproj/kit.toml"
  env -u ORCA_PERMISSION_MODE ORCA_CMD="$STUB" ORCA_STUB_STATE="$STATE" CLAUDE_CMD="$TMP/claude-flip-auto" \
    MOCK_ROADMAP="$MEGA/ROADMAP.md" KIT_CONFIG_ROOT="$W/cfgroot" KIT_PROJECT_ROOT="$W/cfgproj" \
    bash "$ORCH" run "$MEGA" >"$W/c.out" 2>&1
  expect "$?" 0 "negative control: repo .kit.toml backend=orca + bypass leaves kit-root empty on claude"
  expect "$(cat "$MEGA/.orchestrate/backend" 2>/dev/null)" "claude" "negative control: pinned claude, not orca"
  expect "$(ls "$STATE/calls.log" 2>/dev/null)" "" "negative control: zero Orca calls"

  mk_one_sg
  printf '[mega]\norca_permission_mode = "bypass"\n' > "$W/cfgroot/kit.toml"
  printf '[mega]\nbackend = "claude"\n' > "$W/cfgproj/.kit.toml"
  env -u ORCA_PERMISSION_MODE ORCA_MAX_TICKS=1 ORCA_CMD="$STUB" ORCA_STUB_STATE="$STATE" \
    BOARD_WORK_CMD="$TMP/bw" KIT_CONFIG_ROOT="$W/cfgroot" KIT_PROJECT_ROOT="$W/cfgproj" \
    bash "$ORCH" run "$MEGA" >"$W/c.out" 2>&1
  expect "$?" 0 "negative control: repo .kit.toml backend=claude ignored when kit-root enables orca"
  expect "$(cat "$MEGA/.orchestrate/backend" 2>/dev/null)" "orca" "negative control: pinned orca, not claude"

  # 6. --backend auto falls back to headless when roadmap uses pi or opencode (unsupported on Orca).
  local h
  for h in pi opencode; do
    mk_one_sg
    printf '[mega]\norca_permission_mode = "bypass"\nenabled_agent_clis = "pi opencode codex"\n' > "$W/cfgroot/kit.toml"
    printf '**Branch:** feat/orca-sg-01\nHarness: %s\nDone = one\n' "$h" > "$MEGA/goals/01-first.md"
    mkdir -p "$W/vbin"
    cat > "$W/vbin/$h" <<EOF
#!/usr/bin/env bash
printf '%s\n' "$h" >> "$W/vendor.ran"
awk '{ if (\$0 ~ /^- \[ \] SG-01 /) sub(/\[ \]/, "[x]"); print }' "$MEGA/ROADMAP.md" > "$MEGA/ROADMAP.md.tmp" && mv "$MEGA/ROADMAP.md.tmp" "$MEGA/ROADMAP.md"
EOF
    chmod +x "$W/vbin/$h"
    out=$(env -u ORCA_PERMISSION_MODE PATH="$W/vbin:$PATH" ORCA_CMD="$STUB" ORCA_STUB_STATE="$STATE" \
      CLAUDE_CMD="$TMP/poison/claude" KIT_CONFIG_ROOT="$W/cfgroot" KIT_PROJECT_ROOT="$W/cfgproj" \
      bash "$ORCH" run "$MEGA" 2>&1)
    expect "$?" 0 "auto with Harness: $h falls back cleanly to headless"
    expect_match "$out" "backend: auto -> claude \(sub-goal SG-01 uses Harness: '$h' \(not supported on Orca\)\)" "logs why $h fell back from Orca"
    expect "$(cat "$MEGA/.orchestrate/backend" 2>/dev/null)" "claude" "auto pins claude for $h"
    expect "$(ls "$STATE/calls.log" 2>/dev/null)" "" "zero Orca calls for $h auto fallback"
    expect "$(cat "$W/vendor.ran" 2>/dev/null)" "$h" "headless vendor binary $h ran"
  done
  # Negative control: codex IS supported on Orca, so auto still picks orca.
  mk_one_sg
  printf '[mega]\norca_permission_mode = "bypass"\nenabled_agent_clis = "pi opencode codex"\n' > "$W/cfgroot/kit.toml"
  printf '**Branch:** feat/orca-sg-01\nHarness: codex\nDone = one\n' > "$MEGA/goals/01-first.md"
  out=$(env -u ORCA_PERMISSION_MODE ORCA_MAX_TICKS=1 ORCA_CMD="$STUB" ORCA_STUB_STATE="$STATE" \
    BOARD_WORK_CMD="$TMP/bw" CLAUDE_CMD="$TMP/poison/claude" KIT_CONFIG_ROOT="$W/cfgroot" KIT_PROJECT_ROOT="$W/cfgproj" \
    bash "$ORCH" run "$MEGA" 2>&1)
  expect "$?" 0 "negative control: auto with Harness: codex still picks orca"
  expect_match "$out" 'backend: auto -> orca' "negative control: codex auto logs orca"
  expect "$(cat "$MEGA/.orchestrate/backend" 2>/dev/null)" "orca" "negative control: codex pins orca"
  case_end
}

# ONLY="AC4 AC8" runs just those cases; unset runs every case.
CASES="stub-contract AC1 AC2 AC3 AC4 AC5 AC6 AC7 AC8 AC9 AC10 AC13 AC15 AC16 rule-order start-failure status-and-dry-run terminal-halts start-guard occupied-unknown gate-bang gate-per-dispatch footer-type lock-start env-validate backoff permission-pin reset-safety view-fallback mutation-check per-sg-agent fan-in backend-auto"
for c in $CASES; do
  if [ -z "${ONLY:-}" ] || printf ' %s ' "$ONLY" | grep -q " $c "; then "tc_${c//-/_}"; fi
done

echo "Results: $passed passed, $failed failed"
[ "$failed" = 0 ]
