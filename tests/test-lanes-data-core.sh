#!/usr/bin/env bash
# test-lanes-data-core.sh -- lane reader parity, classifier, floor basics, and config overrides, split from tests/test-lanes-data.sh.
# Run: bash tests/test-lanes-data-core.sh [case ...]   (standalone, or via tests/test-lanes-data.sh)
# Harness and fixtures: tests/lib/lanes-data-stub.sh

set -uo pipefail
KIT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=tests/lib/lanes-data-stub.sh
source "$KIT_DIR/tests/lib/lanes-data-stub.sh"

# ---------------------------------------------------------------------------
# capture: plan + required for every lane, plus progress + descent against a canned
# fixture ledger (fixed rid; ran, skipped, bare skip, override, one out-of-order record).
# ---------------------------------------------------------------------------
capture() {
  new_log
  local rid=fixture-rid l
  {
    printf '%s\n' "2026-01-01T00:00:00Z | START | lane=normal classified=normal type=spec-feature repo=fx"
    printf '%s\n' "2026-01-01T00:00:01Z | GATE | grill | ran | fixture"
    printf '%s\n' "2026-01-01T00:00:02Z | GATE | build | ran | out of order on purpose"
    printf '%s\n' "2026-01-01T00:00:03Z | GATE | spec | ran | fixture"
    printf '%s\n' "2026-01-01T00:00:04Z | GATE | think | skipped | fixture reason"
    printf '%s\n' "2026-01-01T00:00:05Z | GATE | review | skipped | "
    printf '%s\n' "2026-01-01T00:00:06Z | GATE | validate | override | fixture override"
  } > "$LOGD/runs/$rid.log"
  for l in $LANES; do
    echo "== plan $l";     gl plan "$l" 2>&1
    echo "== required $l"; gl required "$l" 2>&1
    echo "== progress $l"; gl progress "$rid" "$l" 2>&1
    echo "== descent $l";  gl descent "$rid" "$l" 2>&1
  done
}


# After the normal-lane flip only normal's validate and review may differ from the baseline.
# Each output line is prefixed with its section header so a changed line names its lane.
_annotate() { awk '/^== /{sec=$2" "$3; next} {print sec ": " $0}'; }

# The WORKFLOW.md lane x phase matrix is the human view of kit.toml [lane.*]: for every lane the
# non-skip cells, in order, equal `plan` (minus the grill intake line). LANES_WORKFLOW points the
# case at a mutated copy for the negative control.
WORKFLOW_VIEW="${LANES_WORKFLOW:-$KIT_DIR/docs/WORKFLOW.md}"
_view_rows() {  # <lane> -> "phase level" from the matrix
  awk -v lane="$1" '
    /^## Lane.*depth matrix/ {inmx=1; next}
    inmx && /^## / {exit}
    inmx && /^\| *Phase *\|/ { n=split($0,h,"|"); for(i=1;i<=n;i++){gsub(/^ +| +$/,"",h[i]); if(h[i]==lane) col=i}; next }
    inmx && col>0 && /^\|/ {
      if ($0 ~ /^\| *-+/) next
      split($0,c,"|"); ph=c[2]; cell=c[col]; gsub(/^ +| +$/,"",ph); gsub(/^ +| +$/,"",cell)
      sub(/ *\(.*\)/,"",ph); ph=tolower(ph); gsub(/ /,"-",ph)
      if (cell=="measure-twice") print ph " required"; else if (cell=="run-lite") print ph " lite"
    }' "$WORKFLOW_VIEW"
}

case_baseline() { mkdir -p "$(dirname "$BASELINE")"; capture > "$BASELINE"; echo "wrote $BASELINE ($(wc -l < "$BASELINE") lines)"; }

case_parity() {
  local d; d="$(diff "$BASELINE" <(capture))" && pass parity || fail parity "reader output differs from the baseline: $(printf '%s' "$d" | head -6 | tr '\n' '~')"
}

# lane-rank-one-source: the strictness rank is declared once (lane-data.sh) and both callers
# wrap it: the classifier maps an unknown lane to -1, the ledger leaves it empty.
case_lane_rank_one_source() {
  local out want="tiny=1 small=2 normal=3 bug=3 backfill=3 full=4 nope=<empty>"
  out="$(bash -c '
    source "$1/lib/gate/lane-data.sh"
    for l in tiny small normal bug backfill full nope; do printf "%s=%s " "$l" "$(lane_rank_of "$l" || true)"; done' _ "$KIT_DIR" | sed -e 's/nope= /nope=<empty> /')"
  [ "${out% }" = "$want" ] && pass "lane-rank-one-source: lane-data ranks" || fail "lane-rank-one-source" "lane-data got [$out]"
  out="$(bash -c '
    source "$1/lib/classify/lane-classify.sh"
    for l in tiny small normal bug backfill full nope; do printf "%s=%s " "$l" "$(lane_rank "$l")"; done' _ "$KIT_DIR")"
  [ "${out% }" = "tiny=1 small=2 normal=3 bug=3 backfill=3 full=4 nope=-1" ] \
    && pass "lane-rank-one-source: classifier keeps -1 for an unknown lane" || fail "lane-rank-one-source" "classifier got [$out]"
  out="$(bash -c '
    source "$1/lib/gate/lane-data.sh"
    eval "$(sed -n "/^_lane_rank() {/,/^}/p" "$1/lib/gate/gate-ledger.sh")"
    for l in tiny small normal bug backfill full nope; do printf "%s=%s " "$l" "$(_lane_rank "$l")"; done' _ "$KIT_DIR" | sed -e 's/nope= /nope=<empty> /')"
  [ "${out% }" = "$want" ] && pass "lane-rank-one-source: ledger keeps empty for an unknown lane" || fail "lane-rank-one-source" "ledger got [$out]"
  if grep -qE '^[[:space:]]*(tiny\)|small\)|normal\|bug\|backfill\))' "$LC" "$GL"; then
    fail "lane-rank-one-source" "a second rank table survives in lane-classify.sh or gate-ledger.sh"
  else
    pass "lane-rank-one-source: no second rank table"
  fi
}

case_parity_after_flip() {
  local d bad
  d="$(diff <(_annotate < "$BASELINE") <(capture | _annotate) | grep -E '^[<>]' || true)"
  [ -n "$d" ] || { fail parity-after-flip "no difference: the flip did not land"; return; }
  # The docs cut also drops docs from normal, full and backfill, which renumbers ship/reflect and shortens step N/M.
  # The small lane has no baseline; workflow-view and small-lane pin it.
  # The full lane lists think, design, design-critique, design-record and reflect as light.
  bad="$(printf '%s\n' "$d" | grep -vE '^> (plan|required|progress|descent) small: ' \
    | grep -vE '^[<>] (plan|required|progress|descent) normal: .*(validate|review)' \
    | grep -vE '^[<>] (plan|required|progress|descent) full: .*(think|design|reflect)' \
    | grep -vE '^[<>] (plan|required|progress|descent) (normal|full|backfill): .*(docs|ship|reflect|step [0-9]+/[0-9]+|review +\(|▶review)' || true)"
  if [ -z "$bad" ]; then pass parity-after-flip
  else fail parity-after-flip "unexpected changed lines: $(printf '%s' "$bad" | head -4 | tr '\n' '~')"; fi
}

# The small lane is the default, requires no ledger row, and its front-door text holds: the size in AGENTS.md
# is the one in policy/review-policy.toml, and the reviewer and the size check it names exist.
case_small_lane() {
  new_log
  local bad="" max sec out
  out="$(lcx classify "add an optional argument to parse()" 2>&1)"; [ "$out" = small ] || bad="$bad [default => $out]"
  [ "$(gl required small 2>/dev/null)" = "" ] && gl check small none >/dev/null 2>&1 || bad="$bad [small requires a row]"
  grep -q grill <<< "$(gl plan small 2>/dev/null)" && bad="$bad [small plans a grill]"
  out="$(lcx check small "fix the off-by-one in parse()" 2>&1)"; [ -z "$out" ] || bad="$bad [a bug fix warns on small: $out]"
  out="$(lcx check tiny "add an optional argument to parse()" 2>&1)"
  grep -q 'LANE-DOWNGRADE: chosen=tiny suggested=small' <<<"$out" || bad="$bad [tiny under small is silent: $out]"
  out="$(gl start --amend s1 small small doc 2>&1; gl start --amend s1 tiny small doc 2>&1)"
  grep -q 'refused' <<<"$out" || bad="$bad [small -> tiny needs no reason: $out]"
  max="$(sed -n 's/^light_max_lines = \([0-9]*\).*/\1/p' "$KIT_DIR/policy/review-policy.toml")"
  sec="$(sed -n '/^\*\*Small change/,/^\*\*Everything else/p' "$KIT_DIR/AGENTS.md")"
  grep -qF "Up to $max changed lines" <<<"$sec" || bad="$bad [AGENTS.md does not say $max]"
  grep -qF 'kit:small-reviewer' <<<"$sec" && [ -f "$KIT_DIR/agents/small-reviewer.md" ] || bad="$bad [no small-reviewer]"
  grep -qF 'lib/gate/battery-gate.sh' <<<"$sec" || bad="$bad [the size check is not named]"
  [ -z "$bad" ] && pass small-lane || fail small-lane "$bad"
}

case_plan_flip() {
  local out; new_log
  out="$(gl required normal | tr '\n' ' ')"
  [ "$out" = "spec build review ship " ] && pass plan-flip || fail plan-flip "required normal = '$out'"
}

case_four_false_hits() {
  local t out bad=""
  for t in "add token count column" "add queue timeout" "add webhook retry log line" "add user role label"; do
    out="$(lcx classify "$t" 2>&1)"; [ "$out" = small ] || bad="$bad [$t => $out]"
  done
  [ -z "$bad" ] && pass four-false-hits || fail four-false-hits "$bad"
}

case_webhook_signature_suggests() {
  local err; err="$(lcx classify "add webhook signature check" 2>&1 >/dev/null)"
  case "$err" in *"LANE-SUGGEST: full (external-provider)"*) pass webhook-signature-suggests ;; *) fail webhook-signature-suggests "stderr: $err" ;; esac
}

case_suggest_records() {
  new_log
  local out err led extra
  out="$(lcx classify --rid sr-1 "add a users table migration" 2>/dev/null)"
  err="$(lcx classify --rid sr-1 "add a users table migration" 2>&1 >/dev/null)"
  led="$(cat "$LOGD/runs/sr-1.log" 2>/dev/null)"
  lcx classify "add a users table migration" >/dev/null 2>&1
  extra="$(find "$LOGD/runs" -mindepth 1 -maxdepth 1 ! -name '.*' ! -name sr-1.log 2>/dev/null | wc -l | tr -d ' ')"
  if [ "$out" = small ] && grep -qF 'LANE-SUGGEST: full (data-model)' <<<"$err" \
     && grep -qF '| ACTION | lane-suggest full flags=data-model' <<<"$led" && [ "$extra" = 0 ]; then pass suggest-records
  else fail suggest-records "out=$out err=$err ledger=$led extra-ledgers=$extra"; fi
}

case_explain_suggest_line() {
  local out; out="$(lcx explain "add webhook signature check" 2>/dev/null)"
  grep -qF 'suggest: full (external-provider)' <<<"$out" && pass explain-suggest-line || fail explain-suggest-line "$out"
}

case_classify_files_full() {
  local out; out="$(lcx classify --files "db/migrations/0001_users.sql" "add a users table migration" 2>/dev/null)"
  [ "$out" = full ] && pass classify-files-full || fail classify-files-full "got $out"
}

case_escalate_suggest() {
  local d f out err; d="$(_mk)"; f="$d/spec.md"
  printf '# spec\nAdd jwt authentication for the api.\n' > "$f"
  out="$(lcx escalate normal "$f" 2>/dev/null)"; err="$(lcx escalate normal "$f" 2>&1 >/dev/null)"
  if [ "$out" = "HOLD normal" ] && grep -q 'LANE-SUGGEST' <<<"$err"; then pass escalate-suggest
  else fail escalate-suggest "out=$out err=$err"; fi
}

case_floor_paths() {
  local p bad="" out
  for p in alembic/versions/x.py drizzle/0001.sql db/changelog/db.changelog-master.xml .github/workflows/ci.yml .kit.toml \
           db/migrations/0001_users.sql src/auth/login.py src/auth/login.ts lib/session.ts config/secrets/prod.txt certs/site.pem app/.env \
           src/authentication/x.go src/auth_service.py .github/actions/a/action.yml Dockerfile terraform/iam.tf; do
    mkrepo; addfile "$p" "x"
    out="$(floor_out)"; case "$out" in "full "*": $p"*) ;; *) bad="$bad [$p => '$out']" ;; esac
  done
  for p in .env.example CHANGELOG.md src/app.py docs/notes.md src/authors.go terraform/main.tf; do
    mkrepo; addfile "$p" "x"
    out="$(floor_out)"; [ -z "$out" ] || bad="$bad [$p should not hit: '$out']"
  done
  [ -z "$bad" ] && pass floor-paths || fail floor-paths "$bad"
}

# A file moved OUT of a hard path still hits: both sides of a rename are listed.
case_floor_rename_counts_both_sides() {
  mkrepo
  _git checkout -q main >/dev/null 2>&1
  mkdir -p "$ROOT/db/migrations"; echo "select 1" > "$ROOT/db/migrations/z.sql"; _commit "chore: seed migration"
  _git checkout -q -b feat/w >/dev/null 2>&1
  mkdir -p "$ROOT/tests"; _git mv db/migrations/z.sql tests/z.sql >/dev/null 2>&1; _commit "chore: move it"
  local out; out="$(lcx floor "$ROOT" main 2>/dev/null)"
  case "$out" in "full migration: db/migrations/z.sql") pass floor-rename-counts-both-sides ;; *) fail floor-rename-counts-both-sides "got '$out'" ;; esac
}

case_floor_data_loss() {
  local bad="" out path content want
  while IFS='|' read -r path content want; do
    [ -n "$path" ] || continue
    mkrepo; addfile "$path" "$content"; out="$(floor_out)"
    if [ "$want" = hit ]; then case "$out" in "full data-loss: $path") ;; *) bad="$bad [$content in $path => '$out']" ;; esac
    else [ -z "$out" ] || bad="$bad [$content in $path should not hit: '$out']"; fi
  done <<'CASES'
app/db.py|DROP TABLE users;|hit
app/db.py|db.execute("TRUNCATE users;")|hit
app/db.js|await db.users.deleteMany({})|hit
db/reset.sql|TRUNCATE users|hit
app/db.py|DELETE FROM users|hit
app/db.py|DELETE FROM users WHERE id = 1|miss
app/db.py|DELETE FROM users WHERE 1=1|hit
app/db.py|x("DROP  TABLE users")|hit
app/db.py|x("TRUNCATE users")|hit
db/reset.sql|TRUNCATE TABLE users|hit
app/db.py|db.exec("TRUNCATE users")|hit
app/db.py|x = "truncate table orders"|hit
app/db.js|sql`TRUNCATE sessions;`|hit
app/db.py|run('TRUNCATE TABLE audit_log')|hit
ui/Row.tsx|<span className="truncate text-[13px] text-grey-400">{r.to}</span>|miss
ui/Row.tsx|<div className="truncate flex">{r.name}</div>|miss
ui/Row.tsx|const c = cn("truncate max-w-xs", extra)|miss
app/fmt.py|# truncate long names|miss
app/fmt.py|name.truncate(20)|miss
docs/notes.md|DROP TABLE users;|miss
docs/notes.md|db.execute("TRUNCATE users;")|miss
CASES
  [ -z "$bad" ] && pass floor-data-loss || fail floor-data-loss "$bad"
}

# A dirty .kit.toml that deletes an extra_hard_paths entry cannot drop it: the HEAD copy counts too.
case_floor_extra_paths_union() {
  mkrepo
  printf '[gate]\nlane_gates = true\n[lanes]\nextra_hard_paths = "^payments/"\n' > "$ROOT/.kit.toml"
  _commit "chore: extra path"
  _git checkout -q -b feat/x2 >/dev/null 2>&1
  addfile payments/charge.py "x"
  printf '[gate]\nlane_gates = true\n[lanes]\nextra_hard_paths = ""\n' > "$ROOT/.kit.toml"
  local out; out="$(lcx floor "$ROOT" feat/x 2>/dev/null)"
  case "$out" in "full extra: payments/charge.py") pass floor-extra-paths-union ;; *) fail floor-extra-paths-union "got '$out'" ;; esac
}

case_floor_invalid_extra_ere() {
  mkrepo
  printf '[gate]\nlane_gates = true\n[lanes]\nextra_hard_paths = "(unclosed"\n' > "$ROOT/.kit.toml"
  _commit "chore: bad ere"
  _git branch -q cfgbase >/dev/null 2>&1
  addfile src/app.py "x"
  local out err; out="$(lcx floor "$ROOT" cfgbase 2>/dev/null)"; err="$(lcx floor "$ROOT" cfgbase 2>&1 >/dev/null)"
  if [ -z "$out" ] && grep -q 'not a valid ERE' <<<"$err"; then pass floor-invalid-extra-ere; else fail floor-invalid-extra-ere "out='$out' err='$err'"; fi
}

case_override_drop_review() {
  mkrepo; new_log
  commit_kit_toml '[lane.normal]
phases = ["think", "spec", "validate", "design-record", "test-plan", "build", "ship", "docs"]
light  = ["think", "design-record", "test-plan", "docs"]'
  local plan; plan="$(plan_phases normal)"
  KIT_PROJECT_ROOT="$ROOT" gl start ov-1 normal normal feature >/dev/null 2>&1
  local led; led="$(gl show ov-1 2>/dev/null)"
  if ! grep -qw review <<<"$plan" && grep -qF '| GATE | review | skipped | repo lane override (.kit.toml)' <<<"$led"; then pass override-drop-review
  else fail override-drop-review "plan='$plan' ledger='$led'"; fi
}

case_override_uncommitted() {
  mkrepo; new_log
  printf '[gate]\nlane_gates = true\n[lane.normal]\nphases = ["spec", "build", "ship"]\n[lanes]\ndefault = "bug"\n' > "$ROOT/.kit.toml"
  local plan err cls cerr
  plan="$(plan_phases normal)"; err="$(KIT_PROJECT_ROOT="$ROOT" gl plan normal 2>&1 >/dev/null)"
  cls="$(KIT_PROJECT_ROOT="$ROOT" lcx classify "add a users page" 2>/dev/null)"
  cerr="$(KIT_PROJECT_ROOT="$ROOT" lcx classify "add a users page" 2>&1 >/dev/null)"
  if grep -qw review <<<"$plan" && [ "$cls" = small ] \
     && grep -q 'not committed and clean' <<<"$err" && grep -qF '[lanes] default' <<<"$cerr"; then pass override-uncommitted
  else fail override-uncommitted "plan='$plan' classify='$cls' err='$err' cerr='$cerr'"; fi
}

case_override_typo() {
  mkrepo; new_log
  commit_kit_toml '[lane.normal]
phases = ["spec", "reveiw", "build", "ship"]'
  local kit got err
  kit="$(KIT_PROJECT_ROOT=/nonexistent gl plan normal 2>/dev/null)"; got="$(KIT_PROJECT_ROOT="$ROOT" gl plan normal 2>/dev/null)"
  err="$(KIT_PROJECT_ROOT="$ROOT" gl plan normal 2>&1 >/dev/null)"
  if [ "$kit" = "$got" ] && grep -q "reveiw" <<<"$err"; then pass override-typo
  else fail override-typo "plans differ or stderr misses the phase: '$err'"; fi
}

case_override_no_light() {
  mkrepo; new_log
  commit_kit_toml '[lane.normal]
phases = ["spec", "build", "ship"]'
  local got; got="$(KIT_PROJECT_ROOT="$ROOT" gl required normal 2>/dev/null | tr '\n' ' ')"
  [ "$got" = "spec build ship " ] && pass override-no-light || fail override-no-light "required normal = '$got'"
}

case_pinned_root() {
  new_log
  local evil; evil="$(_mk)"
  printf '[lane.normal]\nphases = ["spec", "build"]\nlight = []\n' > "$evil/kit.toml"
  local got; got="$(KIT_PROJECT_ROOT=/nonexistent KIT_CONFIG_ROOT="$evil" DWARVES_KIT="$evil" gl required normal 2>/dev/null | tr '\n' ' ')"
  [ "$got" = "spec build review ship " ] && pass pinned-root || fail pinned-root "required normal = '$got'"
}

case_malformed_array_fails_closed() {
  mkrepo; new_log
  commit_kit_toml '[lane.normal]
phases = ["spec",'
  local err rc=0
  err="$(KIT_PROJECT_ROOT="$ROOT" gl check normal mf-1 2>&1)" || rc=$?
  if [ "$rc" = 1 ] && grep -q 'unknown lane' <<<"$err"; then pass malformed-array-fails-closed
  else fail malformed-array-fails-closed "rc=$rc err=$err"; fi
}

case_policy_at_base() {
  mkrepo
  printf '[gate]\nlane_gates = false\n' > "$ROOT/.kit.toml"; _commit "chore: switch off"
  local at_rc=0 no_at_rc=0
  env KIT_CONFIG_OPERATOR=/nonexistent KIT_CONFIG_ROOT="$KIT_DIR" bash "$GP" enabled lane_gates "$ROOT" --at main >/dev/null 2>&1 || at_rc=$?
  env KIT_CONFIG_OPERATOR=/nonexistent KIT_CONFIG_ROOT="$KIT_DIR" bash "$GP" enabled lane_gates "$ROOT" >/dev/null 2>&1 || no_at_rc=$?
  if [ "$at_rc" = 0 ] && [ "$no_at_rc" = 1 ]; then pass policy-at-base
  else fail policy-at-base "--at main rc=$at_rc (want 0), no --at rc=$no_at_rc (want 1)"; fi
}

case_workflow_view() {
  new_log
  local l want got bad=""
  for l in $LANES; do
    want="$(_view_rows "$l")"
    got="$(gl plan "$l" 2>/dev/null | awk '$2!="grill"{print $2 " " $3}')"
    [ "$want" = "$got" ] || bad="$bad [$l: view='$(printf '%s' "$want" | tr '\n' ',')' data='$(printf '%s' "$got" | tr '\n' ',')']"
  done
  [ -z "$bad" ] && pass workflow-view || fail workflow-view "$bad"
}

case_floor_timing() {
  mkrepo
  printf '[gate]\nlane_gates = true\n[lanes]\nextra_hard_paths = "^payments/|^ledger/"\n' > "$ROOT/.kit.toml"; _commit "chore: extras"
  _git branch -q timebase >/dev/null 2>&1
  mkdir -p "$ROOT/pad" "$ROOT/zz/auth"
  awk -v r="$ROOT/pad" 'BEGIN{for(i=1;i<=1000;i++){f=r"/f"i".txt";for(j=1;j<=20;j++)print j>f;close(f)}}'   # 1000 files, 20000 added lines
  echo x > "$ROOT/zz/auth/z.ts"; echo 'x = 1' > "$ROOT/pad/code.py"
  _commit "chore: padding"
  local t0 t1 out; t0="$(_now)"; out="$(lcx floor "$ROOT" timebase 2>/dev/null)"; t1="$(_now)"
  local ms; ms="$(python3 -c "print(int(($t1-$t0)*1000))")"
  if [ "$out" = "full auth: zz/auth/z.ts" ] && [ "$ms" -lt 6000 ]; then pass "floor-timing (${ms}ms for 1000 paths)"
  else fail floor-timing "out='$out' elapsed=${ms}ms (limit 6000ms; typical 500ms)"; fi
}

# Non-ASCII names must be matched as written (no C-quoted octal), including in added-line scans.
case_floor_non_ascii() {
  local bad="" out p
  for p in "secrets/naïve.txt" "clé.pem" "migrations/é.sql" "src/auth/prénom.ts"; do
    mkrepo; addfile "$p" "x"; out="$(floor_out)"
    case "$out" in "full "*": $p") ;; *) bad="$bad [$p => '$out']" ;; esac
  done
  mkrepo; echo more >> "$ROOT/README.md"; mkdir -p "$ROOT/app"; echo 'db.execute("DROP TABLE users")' > "$ROOT/app/migré.py"; _commit "chore: drop"
  out="$(floor_out)"; case "$out" in "full data-loss: app/migré.py") ;; *) bad="$bad [DROP TABLE in migré.py => '$out']" ;; esac
  mkrepo; mkdir -p "$ROOT/app"; echo 'db.execute("DROP TABLE users")' > "$ROOT/app/my file.py"
  _commit "chore: spaced name"; out="$(floor_out)"
  case "$out" in "full data-loss: app/my file.py") ;; *) bad="$bad [DROP TABLE in a spaced name => '$out']" ;; esac
  mkrepo; mkdir -p "$ROOT/app"; echo 'db.execute("DROP TABLE users")' > "$ROOT/app/q\"x.py"; _commit "chore: quoted name"; out="$(floor_out)"
  case "$out" in 'full data-loss: app/q"x.py') ;; *) bad="$bad [DROP TABLE in a name with a quote => '$out']" ;; esac
  [ -z "$bad" ] && pass floor-non-ascii || fail floor-non-ascii "$bad"
}

# A submodule bump (gitlink, mode 160000) changes code the diff cannot show: a hard path.
case_floor_submodule() {
  mkrepo
  _git update-index --add --cacheinfo 160000,"$(git -C "$ROOT" rev-parse HEAD)",vendor/sub >/dev/null 2>&1
  _git commit -q -m "chore: bump submodule" >/dev/null 2>&1   # not _commit: add -A would drop a gitlink with no checkout
  local out; out="$(floor_out)"
  case "$out" in "full submodule: vendor/sub") pass floor-submodule ;; *) fail floor-submodule "got '$out'" ;; esac
}

# An override that empties a lane with required gates would waive them all: it is ignored.
case_override_empty_phases() {
  mkrepo; new_log
  commit_kit_toml '[lane.full]
phases = []'
  local got err
  got="$(KIT_PROJECT_ROOT="$ROOT" gl required full 2>/dev/null | tr '\n' ' ')"; err="$(KIT_PROJECT_ROOT="$ROOT" gl required full 2>&1 >/dev/null)"
  if [ "$got" = "spec validate test-plan build review ship " ] \
     && grep -q 'sets no phases' <<<"$err"; then pass override-empty-phases
  else fail override-empty-phases "required full = '$got' err='$err'"; fi
}

# `risk` answers callers that read "full" as a risk signal: full when the lane is full OR a full
# suggestion fired; otherwise the lane. A cosmetic task stays tiny even with a keyword.
case_risk_verb() {
  local bad="" got t want
  while IFS='|' read -r want t; do
    [ -n "$t" ] || continue
    got="$(lcx risk "$t" 2>/dev/null)"; [ "$got" = "$want" ] || bad="$bad [$t => $got, want $want]"
  done <<'CASES'
full|add jwt authentication
full|add webhook signature check
small|add a date picker to the settings page
small|add token count column
tiny|fix a typo in the auth README
bug|the parser crashes on empty input, fix the regression
CASES
  got="$(lcx risk --files "db/migrations/0001_users.sql" "add a users page" 2>/dev/null)"; [ "$got" = full ] || bad="$bad [hard path in --files => $got]"
  [ -z "$bad" ] && pass risk-verb || fail risk-verb "$bad"
}

# Significance keys its "full lane" leg on risk, so a keyword-only task keeps the leg it had.
case_significance_uses_risk() {
  local out; out="$(env KIT_PROJECT_ROOT=/nonexistent bash "$KIT_DIR/lib/classify/significance-classify.sh" explain "add a login rate limiter" 2>/dev/null)"
  grep -qF 'significance: high (full lane)' <<<"$out" && pass significance-uses-risk || fail significance-uses-risk "$out"
}

# The floor must not leave a RETURN trap behind in a sourcing shell, and a glob character in a
# path must not expand against the caller's directory.
case_floor_no_leaks() {
  mkrepo; addfile 'app/a*b.py' 'x = 1'
  local out; out="$(cd "$ROOT" && env KIT_CONFIG_OPERATOR=/nonexistent bash -c 'source "$1"; floor "$2" main >/dev/null 2>&1; trap -p RETURN' _ "$LC" "$ROOT")"
  if [ -z "$out" ]; then pass floor-no-leaks; else fail floor-no-leaks "RETURN trap left set: $out"; fi
}

# Only the kit lanes exist: a committed [lane.mega] block must not turn `mega` into a lane
# whose gate check passes (check fails closed on an unknown lane).
case_override_unknown_lane_name() {
  mkrepo; new_log
  commit_kit_toml '[lane.mega]
phases = ["ship"]'
  local rc=0 err
  err="$(KIT_PROJECT_ROOT="$ROOT" gl check mega um-1 2>&1)" || rc=$?
  if [ "$rc" = 1 ] && grep -q 'unknown lane' <<<"$err"; then pass override-unknown-lane-name
  else fail override-unknown-lane-name "check mega rc=$rc err=$err"; fi
}

# Both config files must parse as real TOML (a backslash in a basic string is an error that a
# tolerant reader can swallow), and the kit's own extra_hard_paths must be a valid ERE.
case_toml_valid() {
  local out
  out="$(python3 - "$KIT_DIR" <<'PY' 2>&1
import re, sys
try:
    import tomllib
except ImportError:
    print("SKIP no tomllib"); sys.exit(0)
d = sys.argv[1]
for f in ("kit.toml", "defaults/kit.toml"):
    try:
        data = tomllib.load(open(f"{d}/{f}", "rb"))
    except Exception as e:
        print(f"{f}: {e}"); sys.exit(1)
    extra = data.get("lanes", {}).get("extra_hard_paths", "")
    if extra:
        try: re.compile(extra)
        except re.error as e: print(f"{f}: extra_hard_paths is not a valid regex: {e}"); sys.exit(1)
PY
)"; local rc=$?
  case "$out" in SKIP*) echo "SKIP toml-valid: ${out#SKIP } (not a pass: install python 3.11 or newer to run it)"; return ;; esac
  [ "$rc" = 0 ] && pass toml-valid || fail toml-valid "$out"
}

# Layer precedence: project (committed) over operator over kit root, per lane, whole-lane wins.
case_override_operator_precedence() {
  mkrepo; new_log
  local op; op="$(_mk)"; printf '[lane.normal]\nphases = ["spec", "build"]\n' > "$op/kit.toml"
  local via_op via_proj
  via_op="$(GL_OPERATOR="$op" KIT_PROJECT_ROOT=/nonexistent gl required normal 2>/dev/null | tr '\n' ' ')"
  commit_kit_toml '[lane.normal]
phases = ["build"]'
  via_proj="$(GL_OPERATOR="$op" KIT_PROJECT_ROOT="$ROOT" gl required normal 2>/dev/null | tr '\n' ' ')"
  if [ "$via_op" = "spec build " ] && [ "$via_proj" = "build " ]; then pass override-operator-precedence
  else fail override-operator-precedence "operator only='$via_op' operator+project='$via_proj'"; fi
}

# A committed [lanes] default applies; an unknown lane name falls back to normal.
case_default_lane_layers() {
  mkrepo
  commit_kit_toml '[lanes]
default = "bug"'
  local applied; applied="$(KIT_PROJECT_ROOT="$ROOT" lcx classify "add a users page" 2>/dev/null)"
  commit_kit_toml '[lanes]
default = "mega"'
  local fallback; fallback="$(KIT_PROJECT_ROOT="$ROOT" lcx classify "add a users page" 2>/dev/null)"
  if [ "$applied" = bug ] && [ "$fallback" = normal ]; then pass default-lane-layers
  else fail default-lane-layers "committed default bug => '$applied'; invalid default => '$fallback' (want normal)"; fi
}

# start (and start --amend) records each dropped phase once.
case_start_no_duplicate_skips() {
  mkrepo; new_log
  commit_kit_toml '[lane.normal]
phases = ["think", "spec", "validate", "design-record", "test-plan", "build", "ship", "docs"]'
  KIT_PROJECT_ROOT="$ROOT" gl start dup-1 normal normal feature >/dev/null 2>&1
  KIT_PROJECT_ROOT="$ROOT" gl start --amend dup-1 normal normal feature >/dev/null 2>&1
  local n; n="$(gl show dup-1 2>/dev/null | grep -c '| GATE | review | skipped | repo lane override')"
  [ "$n" = 1 ] && pass start-no-duplicate-skips || fail start-no-duplicate-skips "review skipped line appears $n times (want 1)"
}

# tiny is not a valid default lane: it would waive the fresh review for every untagged task.
case_default_rejects_tiny() {
  mkrepo
  commit_kit_toml '[lanes]
default = "tiny"'
  local got err
  got="$(KIT_PROJECT_ROOT="$ROOT" lcx classify "add a users page" 2>/dev/null)"; err="$(KIT_PROJECT_ROOT="$ROOT" lcx classify "add a users page" 2>&1 >/dev/null)"
  if [ "$got" = normal ] && grep -q 'tiny is not allowed' <<<"$err"; then pass default-rejects-tiny
  else fail default-rejects-tiny "classify => '$got' err='$err'"; fi
}

# The kit's own kit.toml, as committed on the base branch, exempts the session transcript tooling
# (lib/session/) from the auth hard path and nothing else. Reads the repo's real file into a fixture.
case_kit_own_session_not_auth() {
  local bad="" p out
  mkrepo; _git checkout -q main >/dev/null 2>&1
  { cat "$KIT_DIR/kit.toml"; printf '\n[dev.gate]\nlane_gates = true\n'; } > "$ROOT/kit.toml"; _git rm -q --ignore-unmatch .kit.toml >/dev/null 2>&1; _commit "chore: kit own config"
  _git checkout -q -B feat/x >/dev/null 2>&1
  for p in lib/session/observe/bin/session-observe lib/session/recall/lib/final.sh; do
    mkrepo_keep_config; addfile "$p" "x"
    out="$(floor_out)"; [ -z "$out" ] || bad="$bad [$p => '$out']"
  done
  for p in lib/session.ts src/auth/login.ts app/session/store.ts lib/other/session/x.sh lib/session/.env lib/session/credentials.json; do
    mkrepo_keep_config; addfile "$p" "x"
    out="$(floor_out)"
    case "$out" in "full "*": $p") ;; *) bad="$bad [$p => '$out' (want full)]" ;; esac
  done
  [ -z "$bad" ] && pass kit-own-session-not-auth || fail kit-own-session-not-auth "$bad"
}


ALL="lane-rank-one-source parity-after-flip small-lane plan-flip four-false-hits webhook-signature-suggests suggest-records explain-suggest-line classify-files-full escalate-suggest floor-paths floor-rename-counts-both-sides floor-data-loss floor-extra-paths-union floor-invalid-extra-ere override-drop-review override-uncommitted override-typo override-no-light pinned-root malformed-array-fails-closed policy-at-base workflow-view floor-timing floor-non-ascii floor-submodule override-empty-phases risk-verb significance-uses-risk floor-no-leaks override-unknown-lane-name toml-valid override-operator-precedence default-lane-layers start-no-duplicate-skips default-rejects-tiny kit-own-session-not-auth"
if [ "$#" -eq 0 ]; then set -- $ALL; fi
for c in "$@"; do run_case "$c"; done
[ "$FAILS" -eq 0 ]
