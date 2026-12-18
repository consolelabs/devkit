#!/usr/bin/env bash
# shellcheck disable=SC2034  # some captures only swallow output
# nightly: reruns the ceremony cases under lib mutations; in CI --all it runs on schedule, tags and dispatch, else only when its scans change
# scans: lib/classify/ lib/gate/ship-rules.sh lib/gate/lane-data.sh lib/gate/gate-policy.sh lib/gate/proof-ledger.sh lib/config/kit-config.sh lib/telemetry/kit-log-dir.sh defaults/kit.toml tests/test-ceremony-fits-diff*.sh tests/lib/ceremony-fits-diff-stub.sh
# test-ceremony-fits-diff-mutations-core.sh -- Rule A core mutation negative-control checks, split from tests/test-ceremony-fits-diff.sh.
# Run: bash tests/test-ceremony-fits-diff-mutations-core.sh [case ...]   (standalone, or via tests/test-ceremony-fits-diff.sh)
# Harness and fixtures: tests/lib/ceremony-fits-diff-stub.sh

set -uo pipefail
KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/ceremony-fits-diff-stub.sh
source "$KIT/tests/lib/ceremony-fits-diff-stub.sh"

case_rule_a_checks_are_load_bearing_core() {
  mut_red ALL "whole Rule A drop" 's/if \[ "\$bestkind" = ci \] && _floor_workflow_additive/if false \&\& _floor_workflow_additive/' - \
    floor-additive-workflow-is-sized ship-rule-floor-sizes-workflow-add
  mut_red G "grammar" - - floor-workflow-grammar-refusals floor-workflow-on-block-tricks-keep-full floor-workflow-reuse-and-privilege-keep-full
  mut_red F1 "finding 1 byte rules" - - floor-workflow-escapes-keep-full
  mut_red F2 "finding 2 on-block grammar" - - floor-workflow-on-block-tricks-keep-full
  mut_red F3 "finding 3 names" - - floor-workflow-name-tricks-keep-full
  mut_red F4 "finding 4 reuse" - - floor-workflow-reuse-and-privilege-keep-full
  mut_red F5 "finding 5 read" - - floor-workflow-read-failures-keep-full floor-workflow-odd-path-keeps-full
  mut_red F6 "finding 6 uncapped workflow line" - 's/rule != "comment-only" \|\| \+\+nz <= 20/++nz <= 20/' sized-notices-relay-and-cap
  mut_red F7 "finding 7 read points" 's/for rev in "\$base" "\$\{KIT_FLOOR_CONFIG_AT:-\}" "\$def"; do/for rev in "$base"; do/' - floor-workflow-collision-read-points
  mut_red F9 "finding 9 unblanked list" - - floor-workflow-mixed-diffs-keep-full
  mut_red F10 "finding 10 status" - - floor-workflow-existing-workflow-keeps-full
  mut_red BLK "block scalar tracking" 's/RLENGTH >= 10 && \(blkn/RLENGTH >= 14 \&\& (blkn/' - floor-workflow-block-scalar-cannot-smuggle
  mut_red NOTE "audit line" 's/^_floor_sized_note\(\) \{/_floor_sized_note() { return 0;/' - floor-additive-workflow-is-sized floor-comment-edit-is-sized-and-logged
  mut_red R1 "review 1 expression glob" 's/o = o substr\(v, 1, i - 1\) "\*"/o = o substr(v, 1, i - 1) "~"/' - floor-workflow-base-expression-names
  mut_red R2 "review 2 workflow_run anywhere" - - floor-workflow-base-workflow-run-anywhere
  done_case rule-a-checks-are-load-bearing-core
}

ALL="rule-a-checks-are-load-bearing-core"
if [ "$#" -eq 0 ]; then set -- $ALL; fi
for c in "$@"; do run_case "$c"; done
[ "$FAILS" -eq 0 ]
