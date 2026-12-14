#!/usr/bin/env bash
# shellcheck disable=SC2034  # some captures only swallow output
# test-ceremony-fits-diff-workflow.sh -- additive workflow sizing (Rule A) cases, split from tests/test-ceremony-fits-diff.sh.
# Run: bash tests/test-ceremony-fits-diff-workflow.sh [case ...]   (standalone, or via tests/test-ceremony-fits-diff.sh)
# Harness and fixtures: tests/lib/ceremony-fits-diff-stub.sh

set -uo pipefail
KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/ceremony-fits-diff-stub.sh
source "$KIT/tests/lib/ceremony-fits-diff-stub.sh"

case_floor_additive_workflow_is_sized() {
  wfrepo; put "$WFP" "$WF_OK"; _commit "ci: add lint"
  local out err; out="$(floor_out)"; err="$(lcx floor "$ROOT" main 2>&1 >/dev/null)"
  [ -z "$out" ] && printf '%s' "$err" | grep -q "^floor-sized	ci	additive-workflow	-	.*	-	$WFP\$" \
    && pass floor-additive-workflow-is-sized || fail floor-additive-workflow-is-sized "out='$out' err='$err'"
}

case_ship_rule_floor_sizes_workflow_add() {
  local led logd out rc
  led="$(_mk)/ledger.sh"; printf '#!/bin/bash\necho "  gap: validate"\nexit 1\n' > "$led"; logd="$(_mk)"
  # shellcheck disable=SC1090  # reason: dynamic path via $SR fixture override
  source "$SR"
  wfrepo; put "$WFP" "$WF_OK"; _commit "ci: add lint"
  out="$(SHIP_RULES_LOG=1 SHIP_RULES_LOG_DIR="$logd" KIT_CONFIG_OPERATOR=/nonexistent ship_rule_floor "$ROOT" main HEAD rid-1 "" "$led" 2>&1)"; rc=$?
  [ "$rc" = 0 ] && grep -q "SIZED | floor | rid-1 (ci: $WFP; additive-workflow)" "$logd/ship-gate.log" \
    && printf '%s' "$out" | grep -q "hard-path sized ci: $WFP" && ! grep -q BLOCKED "$logd/ship-gate.log" 2>/dev/null \
    && pass ship-rule-floor-sizes-workflow-add || fail ship-rule-floor-sizes-workflow-add "rc=$rc out=$out log=$(cat "$logd/ship-gate.log" 2>/dev/null)"
}

case_sized_workflow_still_owes_proof() {
  local bad="" cls1 rc1 rc2 b
  wfrepo; put "$WFP" "$WF_OK"; _commit "ci: add lint"; b="$(_git rev-parse main)"
  [ -z "$(floor_out)" ] || bad="$bad [not sized]"
  cls1="$(env KIT_CONFIG_OPERATOR=/nonexistent bash "$PL" classify "$ROOT" "$b")"
  [ "$cls1" = behavioral ] || bad="$bad [class $cls1]"
  env KIT_CONFIG_OPERATOR=/nonexistent bash "$PL" check "$ROOT" "$b" new >/dev/null 2>&1; rc1=$?
  [ "$rc1" = 1 ] || bad="$bad [no proof, check rc=$rc1]"
  put docs/verification/new.md $'# proof\n\nCommand: bash tests/x.sh\nOutput:\n```\nok 1\n```\nExit: 0\n\nNEGATIVE CONTROL\nCommand: restore, run\nOutput:\n```\nFAIL\n```\nExit: 1\n\nVerdict: PASS'
  _commit "docs: proof"
  env KIT_CONFIG_OPERATOR=/nonexistent bash "$PL" check "$ROOT" "$b" new >/dev/null 2>&1; rc2=$?
  [ "$rc2" = 0 ] || bad="$bad [with proof, check rc=$rc2]"
  [ -z "$bad" ] && pass sized-workflow-still-owes-proof || fail sized-workflow-still-owes-proof "$bad"
}

case_floor_workflow_mixed_diffs_keep_full() {
  WF_OK_X="$WF_OK" tryx full wf-plus-hook "printf '%s\n' \"\$WF_OK_X\" > $WFP; sed -i.bak 's/exit 2/exit 0/' hooks/guard.sh; rm hooks/guard.sh.bak"
  WF_OK_X="$WF_OK" tryx full wf-plus-gate-off "printf '%s\n' \"\$WF_OK_X\" > $WFP; sed -i.bak 's/lane_gates = true/lane_gates = false/' .kit.toml; rm .kit.toml.bak"
  WF_OK_X="$WF_OK" tryx full two-workflows "printf '%s\n' \"\$WF_OK_X\" > $WFP; printf '%s\n' \"\$WF_OK_X\" | sed 's/lint/lint2/g' > .github/workflows/two.yml"
  # a comment-only .github file is dropped before the workflow rule runs; the workflow must still see it
  WF_OK_X="$WF_OK" tryx full wf-plus-comment-only-gh-file "printf '%s\n' \"\$WF_OK_X\" > $WFP; printf '# a\n# b\n' > .github/dependabot.yml"
  WF_OK_X="$WF_OK" tryx full wf-plus-gh-markdown "printf '%s\n' \"\$WF_OK_X\" > $WFP; printf 'notes\n' > .github/NOTES.md"
  done_case floor-workflow-mixed-diffs-keep-full
}

case_floor_workflow_existing_workflow_keeps_full() {
  local mod=$'name: renamed\non:\n  push:\n    branches:\n      - main\npermissions:\n  contents: read\njobs:\n  other:\n    name: other check\n    runs-on: self-hosted\n    steps:\n      - run: make other'
  MOD="$mod" tryx full modified-every-name-changed "printf '%s\n' \"\$MOD\" > .github/workflows/ci.yml"
  MOD="$mod" tryx full renamed-with-new-names "git rm -q .github/workflows/ci.yml; mkdir -p .github/workflows; printf '%s\n' \"\$MOD\" > .github/workflows/moved.yml"
  done_case floor-workflow-existing-workflow-keeps-full
}

case_floor_workflow_escapes_keep_full() {
  try full escape-permission "$WFP" "$(wf_sub '  contents: read' '  contents: "\x77rite"')"
  try full escape-key "$WFP" "$(wf_sub '  contents: read' '  "id-\x74oken": "\x77rite"')"
  try full escape-expression "$WFP" "$(wf_sub 'make lint' '"${{ \x73ecrets.X }}"')"
  # inside a block scalar the grammar admits any text, so only the byte rules stop these
  try full block-backslash "$WFP" "$(wf_sub '        run: make lint' $'        run: |\n          echo \\x77rite')"
  try full block-tab "$WFP" "$(wf_sub '        run: make lint' $'        run: |\n          echo\tx')"
  try full block-cr "$WFP" "$(wf_sub '        run: make lint' $'        run: |\n          echo x\r')"
  try full block-non-ascii "$WFP" "$(wf_sub '        run: make lint' $'        run: |\n          echo caf\xc3\xa9')"
  done_case floor-workflow-escapes-keep-full
}

case_floor_workflow_on_block_tricks_keep_full() {
  try full complex-key "$WFP" "$(wf_sub '  pull_request:' '  ? pull_request_target')"
  try full pr-target "$WFP" "$(wf_sub '  pull_request:' '  pull_request_target:')"
  try full schedule "$WFP" "$(wf_sub '  pull_request:' '  schedule:')"
  try full workflow-run "$WFP" "$(wf_sub '  pull_request:' '  workflow_run:')"
  try full alias-on "$WFP" "$(wf_sub $'on:\n  pull_request:\n    paths:\n      - src/**' 'on: *t')"
  try full flow-on "$WFP" "$(wf_sub $'on:\n  pull_request:\n    paths:\n      - src/**' 'on: {push: null}')"
  try full inline-on "$WFP" "$(wf_sub $'on:\n  pull_request:\n    paths:\n      - src/**' 'on: [push]')"
  try full second-document "$WFP" "$WF_OK"$'\n---\nname: x'
  try full filter-under-dispatch "$WFP" "$(wf_sub '  pull_request:' $'  workflow_dispatch:\n    paths:\n      - a')"
  done_case floor-workflow-on-block-tricks-keep-full
}

case_floor_workflow_name_tricks_keep_full() {
  # base job name: test (${{ matrix.os }}); each new name could satisfy a required check of that name
  try full prefix-of-matrix-name "$WFP" "$(wf_sub 'lint check' 'test')"
  try full job-key-equals-base-key "$WFP" "$(wf_sub '  lint:' '  build:')"
  try full workflow-name-equals-base "$WFP" "$(wf_sub 'name: lint' 'name: ci')"
  try full case-insensitive "$WFP" "$(wf_sub 'lint check' 'CI')"
  try full matrix-shaped "$WFP" "$(wf_sub 'lint check' 'test (ubuntu-latest)')"
  try full reusable-call-shaped "$WFP" "$(wf_sub 'lint check' 'build / test')"
  try full expression-name "$WFP" "$(wf_sub 'lint check' "\${{ 'te' }}st")"
  done_case floor-workflow-name-tricks-keep-full
}

case_floor_workflow_reuse_and_privilege_keep_full() {
  try full job-level-uses "$WFP" "$(wf_sub '    runs-on: self-hosted' $'    uses: ./.github/workflows/release.yml\n    runs-on: self-hosted')"
  try full unpinned-action "$WFP" "$(wf_sub '      - name: build' $'      - uses: actions/checkout@v4\n      - name: build')"
  try full short-pin-action "$WFP" "$(wf_sub '      - name: build' $'      - uses: actions/checkout@'"${SHA40%?}"$'\n      - name: build')"
  try full third-party-action "$WFP" "$(wf_sub '      - name: build' $'      - uses: some/action@'"$SHA40"$'\n      - name: build')"
  try sized pinned-first-party-action "$WFP" "$(wf_sub '      - name: build' $'      - uses: actions/checkout@'"$SHA40"$'\n      - name: build')"
  # a name equal to a target in a base workflow_run list fires that privileged workflow
  wfrepo; _git checkout -q main; put .github/workflows/rel.yml $'name: privileged\non:\n  workflow_run:\n    workflows: [Release Gate]\npermissions:\n  contents: read\njobs:\n  go:\n    runs-on: self-hosted\n    steps:\n      - run: make go'
  _commit "ci: rel"; _git update-ref refs/remotes/origin/main main; _git checkout -q -B feat/x main
  put "$WFP" "$(wf_sub 'name: lint' 'name: Release Gate')"; _commit "ci: add"; chk full workflow-run-target-name "$(floor_out)"
  done_case floor-workflow-reuse-and-privilege-keep-full
}

case_floor_workflow_read_failures_keep_full() {
  try full newline-in-name $'.github/workflows/a\nb.yml' "$WF_OK"
  tryx full empty-file ": > $WFP"
  WF_OK_X="$WF_OK" tryx full nul-byte "{ printf '%s\n' \"\$WF_OK_X\"; printf '# a\\0b\n'; } > $WFP"
  WF_OK_X="$WF_OK" tryx full oversized-file "{ printf '%s\n' \"\$WF_OK_X\"; for i in \$(seq 1 150); do printf '# %0190d\n' \$i; done; } | head -199 > $WFP"
  tryx sized control-valid-file "printf '%s\n' \"\$WF_OK\" > $WFP" 2>/dev/null
  done_case floor-workflow-read-failures-keep-full
}

case_floor_workflow_collision_read_points() {
  local c0 c1 out req=$'name: gate\non:\n  push:\n    branches:\n      - main\npermissions:\n  contents: read\njobs:\n  required:\n    runs-on: self-hosted\n    steps:\n      - run: make gate'
  local new; new="$(wf_sub '  lint:' '  required:')"
  # 1. the branch was cut before the required workflow landed on the default branch: only origin/main sees it
  wfrepo; c0="$(_git rev-parse HEAD)"; _git checkout -q main; put .github/workflows/req.yml "$req"; _commit "ci: req"; c1="$(_git rev-parse HEAD)"
  _git update-ref refs/remotes/origin/main "$c1"; _git checkout -q feat/x; put "$WFP" "$new"; _commit "ci: add"
  out="$(lcx floor "$ROOT" "$c0" 2>/dev/null)"; chk full stale-base-collides-with-origin-tip "$out"
  # 2. KIT_FLOOR_CONFIG_AT names the revision the names are read at (origin tip left at the old base)
  _git update-ref refs/remotes/origin/main "$c0"
  out="$(KIT_FLOOR_CONFIG_AT="$c1" lcx floor "$ROOT" "$c0" 2>/dev/null)"; chk full collision-at-config-rev "$out"
  out="$(lcx floor "$ROOT" "$c0" 2>/dev/null)"; chk sized control-no-collision-anywhere "$out"
  # 3. no origin ref: the default-branch tip cannot be resolved, the floor stands
  wfrepo noorigin; put "$WFP" "$WF_OK"; _commit "ci: add"; chk full no-origin-keeps-floor "$(floor_out)"
  done_case floor-workflow-collision-read-points
}

case_floor_workflow_block_scalar_cannot_smuggle() {
  local r=$'        run: |\n          set -e\n            make lint\n\n          echo done'
  try sized block-with-deeper-and-blank-lines "$WFP" "$(wf_sub '        run: make lint' "$r")"
  # a line inside the block that reads like a key is block text, and stays text
  try sized key-shaped-text-inside-block "$WFP" "$(wf_sub '        run: make lint' $'        run: |\n          make lint\n          env: x\n          if: always()')"
  try full key-after-block-at-step-indent "$WFP" "$(wf_sub '        run: make lint' $'        run: |\n          make lint\n        if: always()')"
  try full job-key-after-block "$WFP" "$(wf_sub '        run: make lint' $'        run: |\n          make lint\n    permissions:\n      contents: write')"
  try full first-line-deeper-than-ten "$WFP" "$(wf_sub '        run: make lint' $'        run: |\n            make lint\n          env: x')"
  try full block-chomp-indicator "$WFP" "$(wf_sub '        run: make lint' $'        run: |-\n          make lint')"
  try full folded-scalar "$WFP" "$(wf_sub '        run: make lint' $'        run: >\n          make lint')"
  try full empty-block "$WFP" "$(wf_sub '        run: make lint' $'        run: |\n      - run: make x')"
  try full block-ends-at-eof-empty "$WFP" "$(wf_sub '        run: make lint' '        run: |')"
  done_case floor-workflow-block-scalar-cannot-smuggle
}

case_floor_workflow_odd_path_keeps_full() {
  local p
  for p in .github/workflows/sub/x.yml .github/workflows/x.yml.off .github/workflows/login.yml .github/workflows/x_y+z.yml \
           .github/actions/a/action.yml .github/CODEOWNERS .github/dependabot.yml .github/x.json .github/workflows/x.sh; do
    try full "path $p" "$p" "$WF_OK"
  done
  try sized control-yaml-extension .github/workflows/ok.yaml "$WF_OK"
  done_case floor-workflow-odd-path-keeps-full
}

case_floor_workflow_odd_file_keeps_full() {
  WF_OK_X="$WF_OK" tryx full symlink "ln -s ../../README.md $WFP"
  WF_OK_X="$WF_OK" tryx full executable-mode "printf '%s\n' \"\$WF_OK_X\" > $WFP; chmod +x $WFP"
  WF_OK_X="$WF_OK" tryx full cr-byte "printf '%s\r\n' \"\$WF_OK_X\" > $WFP"
  WF_OK_X="$WF_OK" tryx full tab-byte "printf '%s\n# a\tb\n' \"\$WF_OK_X\" > $WFP"
  WF_OK_X="$WF_OK" tryx full non-ascii "printf '%s\n# caf\303\251\n' \"\$WF_OK_X\" > $WFP"
  WF_OK_X="$WF_OK" tryx full trailing-space "printf '%s \n' \"\$WF_OK_X\" > $WFP"
  WF_OK_X="$WF_OK" tryx full over-200-lines "{ printf '%s\n' \"\$WF_OK_X\"; for i in \$(seq 1 200); do printf '# c\n'; done; } > $WFP"
  done_case floor-workflow-odd-file-keeps-full
}

case_floor_workflow_grammar_refusals() {
  local x
  try full if-key "$WFP" "$(wf_sub '        run: make lint' $'        if: always()\n        run: make lint')"
  try full step-env "$WFP" "$(wf_sub '        run: make lint' $'        env:\n          A: b\n        run: make lint')"
  try full job-needs "$WFP" "$(wf_sub '    runs-on: self-hosted' $'    needs: other\n    runs-on: self-hosted')"
  try full job-strategy "$WFP" "$(wf_sub '    runs-on: self-hosted' $'    strategy:\n      matrix:\n        os: [a]\n    runs-on: self-hosted')"
  try full continue-on-error "$WFP" "$(wf_sub '    runs-on: self-hosted' $'    continue-on-error: true\n    runs-on: self-hosted')"
  try full job-permissions "$WFP" "$(wf_sub '    runs-on: self-hosted' $'    permissions:\n      contents: write\n    runs-on: self-hosted')"
  try full write-all "$WFP" "$(wf_sub $'permissions:\n  contents: read' 'permissions: write-all')"
  try full contents-write "$WFP" "$(wf_sub '  contents: read' '  contents: write')"
  try full extra-permission "$WFP" "$(wf_sub '  contents: read' $'  contents: read\n  issues: read')"
  try full no-permissions "$WFP" "$(wf_sub $'permissions:\n  contents: read\n' '')"
  try sized permissions-empty-braces "$WFP" "$(wf_sub $'permissions:\n  contents: read' 'permissions: {}')"
  try full other-brace "$WFP" "$(wf_sub $'permissions:\n  contents: read' 'permissions: {contents: write}')"
  try full secrets-in-run "$WFP" "$(wf_sub 'make lint' 'make lint ${{ secrets.X }}')"
  try full anchor "$WFP" "$(wf_sub 'name: lint check' 'name: &a lint check')"
  try full tag "$WFP" "$(wf_sub 'make lint' '!!str make lint')"
  try full merge-key "$WFP" "$(wf_sub '    runs-on: self-hosted' $'    <<: *a\n    runs-on: self-hosted')"
  try full percent-directive "$WFP" $'%YAML 1.2\n'"$WF_OK"
  try full run-colon "$WFP" "$(wf_sub 'make lint' 'make lint: now')"
  try full run-comment "$WFP" "$(wf_sub 'make lint' 'make lint # x')"
  try full run-flow "$WFP" "$(wf_sub 'make lint' '[make, lint]')"
  try full run-and-uses "$WFP" "$(wf_sub '        run: make lint' $'        uses: actions/checkout@'"$SHA40"$'\n        run: make lint')"
  try full duplicate-run "$WFP" "$(wf_sub '        run: make lint' $'        run: make lint\n        run: make other')"
  try full duplicate-name "$WFP" "$(wf_sub 'name: lint' $'name: lint\nname: other')"
  try full runs-on-flow-other "$WFP" "$(wf_sub 'self-hosted' '[ubuntu-latest]')"
  try sized runs-on-self-hosted-labels "$WFP" "$(wf_sub 'runs-on: self-hosted' 'runs-on: [self-hosted, macOS, ARM64]')"
  try full boolean-name "$WFP" "$(wf_sub 'lint check' 'yes')"
  try full job-without-steps "$WFP" "$(wf_sub $'    steps:\n      - name: build\n        run: make lint' '    timeout-minutes: 5')"
  try full quoted-list-item "$WFP" "$(wf_sub $'  pull_request:\n    paths:\n      - src/**' $'  push:\n    branches:\n      - "main"')"
  try full odd-indent "$WFP" "$(wf_sub '    name: lint check' '   name: lint check')"
  done_case floor-workflow-grammar-refusals
}

case_floor_workflow_data_loss_line_keeps_full() {
  local out
  wfrepo; put "$WFP" "$(wf_sub 'make lint' 'psql -c "drop table users"')"; _commit "ci: add"; out="$(floor_out)"
  [ "$out" = "full data-loss: $WFP" ] && pass floor-workflow-data-loss-line-keeps-full || fail floor-workflow-data-loss-line-keeps-full "got '$out'"
}

case_floor_workflow_base_expression_names() {
  local nm='    name: test (${{ matrix.os }})' nw
  basetry full expression-suffix "$(wf_base_sub "$nm" '    name: lint-${{ matrix.lang }}')" "$(wf_sub '  lint:' '  lint-go:')"
  basetry full expression-suffix-job-name "$(wf_base_sub "$nm" '    name: lint-${{ matrix.lang }}')" "$(wf_sub 'lint check' 'lint-py')"
  basetry full matrix-include-bare-expression "$(wf_base_sub "$nm" '    name: ${{ matrix.target }}')" "$(wf_sub '  lint:' '  linux-e2e:')"
  basetry full bare-expression-matches-any-name "$(wf_base_sub "$nm" '    name: ${{ matrix.target }}')"
  basetry full expression-in-middle "$(wf_base_sub "$nm" '    name: a-${{ matrix.x }}-z')" "$(wf_sub 'lint check' 'a-q-z')"
  basetry full unterminated-expression "$(wf_base_sub "$nm" '    name: a-${{ matrix.x')"
  basetry sized glob-does-not-match-other-name "$(wf_base_sub "$nm" '    name: unit-${{ matrix.x }}')"
  basetry sized glob-suffix-mismatch "$(wf_base_sub "$nm" '    name: ${{ matrix.x }}-unit')"
  done_case floor-workflow-base-expression-names
}

case_floor_workflow_base_workflow_run_anywhere() {
  local wr=$'name: privileged\non:\n  workflow_run:\n    workflows: [Release Gate]\npermissions:\n  contents: read\njobs:\n  go:\n    runs-on: self-hosted\n    steps:\n      - run: make go'
  basetry full workflow-run-one-line-list "$wr"
  basetry full workflow-run-multi-line-list "${wr/\[Release Gate\]/[
      \"Release Gate\"
    ]}"
  basetry full workflow-run-scalar "${wr/\[Release Gate\]/Release Gate}"
  basetry full workflow-run-unrelated-new-name "$wr" "$WF_OK"
  basetry full workflow-run-in-a-comment "${WF_BASE}"$'\n# triggered by workflow_run elsewhere'
  basetry full workflow-run-upper-case "${wr/workflow_run/Workflow_Run}"
  basetry sized control-no-workflow-run "$WF_BASE"
  done_case floor-workflow-base-workflow-run-anywhere
}

case_floor_workflow_base_unclassifiable_keeps_full() {
  local j='  build:'
  basetry full quoted-job-key "$(wf_base_sub "$j" '  "required":')"
  basetry full single-quoted-job-key "$(wf_base_sub "$j" "  'required':")"
  basetry full folded-name "$(wf_base_sub '    name: test (${{ matrix.os }})' $'    name: >-\n      Required Check')"
  basetry full literal-name "$(wf_base_sub '    name: test (${{ matrix.os }})' $'    name: |\n      Required Check')"
  basetry full empty-name "$(wf_base_sub '    name: test (${{ matrix.os }})' '    name:')"
  basetry full anchored-name "$(wf_base_sub '    name: test (${{ matrix.os }})' '    name: &n Required')"
  basetry full alias-name "$(wf_base_sub '    name: test (${{ matrix.os }})' '    name: *n')"
  basetry full flow-job-map "$(wf_base_sub "$j" '  build: {runs-on: self-hosted, name: Required}')"
  basetry full anchored-job "$(wf_base_sub "$j" '  build: &b')"
  basetry full inline-jobs $'name: ci\non:\n  push:\npermissions:\n  contents: read\njobs: {required: {runs-on: x}}'
  basetry full job-key-with-dot "$(wf_base_sub "$j" '  build.x:')"
  basetry full job-level-uses "$(wf_base_sub '    runs-on: self-hosted' '    uses: ./.github/workflows/call.yml')"
  basetry full complex-key "$(wf_base_sub '    runs-on: self-hosted' $'    ? required\n    runs-on: self-hosted')"
  basetry full merge-key "$(wf_base_sub '    runs-on: self-hosted' $'    <<: *x\n    runs-on: self-hosted')"
  basetry full tab-in-base "$(wf_base_sub '    runs-on: self-hosted' $'\truns-on: self-hosted')"
  basetry full document-marker "$WF_BASE"$'\n---\nname: x'
  basetry full flow-document $'{"name": "ci", "jobs": {"b": {}}}'
  basetry full quoted-workflow-name-with-escape $'name: "a\\x41"\non:\n  push:\npermissions:\n  contents: read\njobs:\n  build:\n    runs-on: self-hosted\n    steps:\n      - run: make'
  basetry full unclassified-top-level $'name: ci\n- x\njobs:\n  build:\n    runs-on: self-hosted'
  basetry sized control-quoted-plain-name "$(wf_base_sub '    name: test (${{ matrix.os }})' '    name: "Unit"')"
  done_case floor-workflow-base-unclassifiable-keeps-full
}

case_floor_workflow_replaced_objects_keep_full() {
  local evil benign out
  wfrepo
  put "$WFP" $'name: lint\non:\n  pull_request:\npermissions:\n  contents: write\njobs:\n  lint:\n    runs-on: self-hosted\n    steps:\n      - run: make lint'
  _commit "ci: add"
  evil="$(_git rev-parse HEAD:"$WFP")"; benign="$(printf '%s\n' "$WF_OK" | _git hash-object -w --stdin)"
  _git replace "$evil" "$benign" >/dev/null 2>&1
  out="$(floor_out)"; chk full replaced-blob-hides-write-permission "$out"
  _git replace -d "$evil" >/dev/null 2>&1
  try sized control-no-replace "$WFP" "$WF_OK"
  done_case floor-workflow-replaced-objects-keep-full
}

case_floor_workflow_byte_count_must_be_digits() {
  local d; d="$(_mk)"; printf '#!/bin/sh\necho x\n' > "$d/wc"; chmod +x "$d/wc"
  wfrepo; put "$WFP" "$WF_OK"; _commit "ci: add"
  chk full wc-prints-garbage "$(PATH="$d:$PATH" floor_out)"
  printf '#!/bin/sh\necho\n' > "$d/wc"
  chk full wc-prints-nothing "$(PATH="$d:$PATH" floor_out)"
  chk sized control-real-wc "$(floor_out)"
  done_case floor-workflow-byte-count-must-be-digits
}

case_floor_workflow_action_allowlist() {
  local sha="$SHA40" a
  for a in cache upload-artifact github-script download-artifact; do
    try full "actions/$a" "$WFP" "$(wf_sub '      - name: build' $'      - uses: actions/'"$a"$'@'"$sha"$'\n      - name: build')"
  done
  try full third-party "$WFP" "$(wf_sub '      - name: build' $'      - uses: docker/login-action@'"$sha"$'\n      - name: build')"
  try sized actions-checkout "$WFP" "$(wf_sub '      - name: build' $'      - uses: actions/checkout@'"$sha"$'\n      - name: build')"
  try sized actions-setup-node "$WFP" "$(wf_sub '      - name: build' $'      - uses: actions/setup-node@'"$sha"$'\n      - name: build')"
  done_case floor-workflow-action-allowlist
}

# Each fixture below is the one valid sized workflow with exactly one thing changed, so only its own check refuses it.
case_floor_workflow_single_fault_rows() {
  try full quoted-permission-value "$WFP" "$(wf_sub '  contents: read' '  contents: "read"')"
  try full quoted-permission-key "$WFP" "$(wf_sub '  contents: read' '  "contents": read')"
  try full expression-in-a-comment "$WFP" "$WF_OK"$'\n# ${{ github.sha }}'
  try full unpinned-checkout "$WFP" "$(wf_sub '      - name: build' $'      - uses: actions/checkout@v4\n      - name: build')"
  try full third-party-action "$WFP" "$(wf_sub '      - name: build' $'      - uses: some/action@'"$SHA40"$'\n      - name: build')"
  tryx full empty-file ": > $WFP"
  WF_OK_X="$WF_OK" tryx full executable-mode "printf '%s\n' \"\$WF_OK_X\" > $WFP; chmod +x $WFP"
  try full second-document-marker "$WFP" "$WF_OK"$'\n---'
  WFR_EXTRA='^hooks/|^\.github/workflows/ex-' try full extra-hard-path-also-matches ".github/workflows/ex-a.yml" "$WF_OK"
  try sized control-one-valid-file "$WFP" "$WF_OK"
  done_case floor-workflow-single-fault-rows
}

case_floor_workflow_base_name_continues() {
  local nm='    name: test (${{ matrix.os }})'
  basetry full job-name-plain-continues "$(wf_base_sub "$nm" $'    name: Required\n      Check')" "$(wf_sub 'lint check' 'Required Check')"
  basetry full job-name-continues-with-expression "$(wf_base_sub "$nm" $'    name: Lint\n      ${{ matrix.v }}')" "$(wf_sub 'lint check' 'Lint go' | sed 's/^  lint:/  other:/')"
  basetry full job-name-continues-unrelated-new-name "$(wf_base_sub "$nm" $'    name: Required\n      Check')"
  basetry full workflow-name-continues "$(printf '%s' "$WF_BASE" | sed '1s/.*/name: Required\n  Check/')" "$(wf_sub 'name: lint' 'name: Required Check')"
  basetry full continuation-after-a-comment-line "$(wf_base_sub "$nm" $'    name: Required\n    # note\n      Check')"
  basetry full continuation-after-a-blank-line "$(wf_base_sub "$nm" $'    name: Required\n\n      Check')"
  basetry sized control-next-key-same-indent "$(wf_base_sub "$nm" $'    name: Required')"
  basetry sized control-comment-then-same-indent-key "$(wf_base_sub "$nm" $'    name: Required\n      # deeper comment\n    # same-level comment')"
  done_case floor-workflow-base-name-continues
}

case_floor_workflow_base_glob_braces() {
  local nm='    name: test (${{ matrix.os }})'
  basetry full brace-inside-an-expression-string "$(wf_base_sub "$nm" "    name: \${{ '}}' && 'Required' }}")" "$(wf_sub 'lint check' 'Required')"
  basetry full stray-closing-braces "$(wf_base_sub "$nm" '    name: lint-}}')" "$(wf_sub 'lint check' 'lint-x')"
  basetry full nested-opening "$(wf_base_sub "$nm" '    name: a-${{ ${{ x }} }}')"
  basetry sized control-plain-expression "$(wf_base_sub "$nm" '    name: unit-${{ matrix.x }}')"
  done_case floor-workflow-base-glob-braces
}

case_floor_workflow_base_byte_rule() {
  local rn='    runs-on: self-hosted' nel=$'\xc2\x85'
  basetry full bare-cr-hides-a-name "$(wf_base_sub "$rn" $'    timeout-minutes: 5\r    name: Required')" "$(wf_sub 'lint check' 'Required')"
  basetry full nel-hides-a-name "$(wf_base_sub "$rn" "    timeout-minutes: 5${nel}    name: Required")" "$(wf_sub 'lint check' 'Required')"
  basetry full tab-in-a-comment "${WF_BASE}"$'\n# a\tb'
  basetry full utf8-letter-in-a-comment "${WF_BASE}"$'\n# caf\xc3\xa9'
  basetry full byte-order-mark $'\xef\xbb\xbf'"$WF_BASE"
  basetry full bare-cr-inside-a-comment "${WF_BASE}"$'\n# note\rmore'
  basetry sized crlf-file-still-classifies "${WF_BASE//$'\n'/$'\r\n'}"
  basetry sized control-plain-ascii "$WF_BASE"
  done_case floor-workflow-base-byte-rule
}

ALL="floor-additive-workflow-is-sized ship-rule-floor-sizes-workflow-add sized-workflow-still-owes-proof floor-workflow-mixed-diffs-keep-full floor-workflow-existing-workflow-keeps-full floor-workflow-escapes-keep-full floor-workflow-on-block-tricks-keep-full floor-workflow-name-tricks-keep-full floor-workflow-reuse-and-privilege-keep-full floor-workflow-read-failures-keep-full floor-workflow-collision-read-points floor-workflow-block-scalar-cannot-smuggle floor-workflow-odd-path-keeps-full floor-workflow-odd-file-keeps-full floor-workflow-grammar-refusals floor-workflow-data-loss-line-keeps-full floor-workflow-base-expression-names floor-workflow-base-workflow-run-anywhere floor-workflow-base-unclassifiable-keeps-full floor-workflow-replaced-objects-keep-full floor-workflow-byte-count-must-be-digits floor-workflow-action-allowlist floor-workflow-single-fault-rows floor-workflow-base-name-continues floor-workflow-base-glob-braces floor-workflow-base-byte-rule"
if [ "$#" -eq 0 ]; then set -- $ALL; fi
for c in "$@"; do run_case "$c"; done
[ "$FAILS" -eq 0 ]
