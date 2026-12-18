#!/usr/bin/env bash
# shellcheck disable=SC2034  # some captures only swallow output
# nightly: reruns the ceremony cases under lib mutations; in CI --all it runs on schedule, tags and dispatch, else only when its scans change
# scans: lib/classify/ lib/gate/ship-rules.sh lib/gate/lane-data.sh lib/gate/gate-policy.sh lib/gate/proof-ledger.sh lib/config/kit-config.sh lib/telemetry/kit-log-dir.sh defaults/kit.toml tests/test-ceremony-fits-diff*.sh tests/lib/ceremony-fits-diff-stub.sh
# test-ceremony-fits-diff-mutations-review.sh -- Rule A review-round and single-fault mutation checks, split from tests/test-ceremony-fits-diff.sh.
# Run: bash tests/test-ceremony-fits-diff-mutations-review.sh [case ...]   (standalone, or via tests/test-ceremony-fits-diff.sh)
# Harness and fixtures: tests/lib/ceremony-fits-diff-stub.sh

set -uo pipefail
KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/ceremony-fits-diff-stub.sh
source "$KIT/tests/lib/ceremony-fits-diff-stub.sh"

case_rule_a_checks_are_load_bearing_review() {
  mut_red R3 "review 3 unclassifiable base" - - floor-workflow-base-unclassifiable-keeps-full
  mut_red R4 "review 4 replace objects" 's/git --no-replace-objects/git/; s/export GIT_NO_REPLACE_OBJECTS=1/:/' - floor-workflow-replaced-objects-keep-full
  mut_red R5 "review 5 digits" - - floor-workflow-byte-count-must-be-digits
  mut_red R6 "review 6 tools" 's/_floor_tools_ok \|\| return 0/true/' - floor-tools-missing-prints-a-hit
  mut_red R7 "review 7 action allowlist" 's/\(checkout\|setup-/(checkout|cache|upload-artifact|github-script|download-artifact|setup-/' - floor-workflow-action-allowlist
  mut_red R8 "round 2 row 1 name continuation" - - floor-workflow-base-name-continues
  mut_red R9 "round 2 row 2 glob braces" - - floor-workflow-base-glob-braces
  mut_red R10 "round 3 base byte rule" - - floor-workflow-base-byte-rule
  WANT=quoted-permission-value mut_red PERM "single fault: permission" - - floor-workflow-single-fault-rows
  WANT=quoted-permission-key mut_red PERM "single fault: permission key" - - floor-workflow-single-fault-rows
  WANT=unpinned-checkout mut_red PIN "single fault: unpinned" - - floor-workflow-single-fault-rows
  WANT=third-party-action mut_red PIN "single fault: third party" - - floor-workflow-single-fault-rows
  WANT=empty-file mut_red EMPTY "single fault: empty" - - floor-workflow-single-fault-rows
  WANT=executable-mode mut_red MODE "single fault: mode" - - floor-workflow-single-fault-rows
  WANT=expression-in-a-comment mut_red F3 "single fault: expression" - - floor-workflow-single-fault-rows
  WANT=second-document-marker mut_red F2 "single fault: document" - - floor-workflow-single-fault-rows
  WANT=extra-hard-path-also-matches mut_red EXTRA "single fault: extra path" - - floor-workflow-single-fault-rows
  done_case rule-a-checks-are-load-bearing-review
}

ALL="rule-a-checks-are-load-bearing-review"
if [ "$#" -eq 0 ]; then set -- $ALL; fi
for c in "$@"; do run_case "$c"; done
[ "$FAILS" -eq 0 ]
