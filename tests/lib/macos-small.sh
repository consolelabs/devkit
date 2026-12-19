#!/usr/bin/env bash
# macos-small.sh -- the suites of the small macOS CI job, then run them. This file is the one place
# that list lives. A PR gets this job when it touches a macOS-sensitive path (MACOS_PATHS in
# ci-plan.sh). The full macOS suite runs nightly, on v* tags, on dispatch and on a `macos` label.
#
# Usage: bash tests/lib/macos-small.sh [--list]
# Env:   PR_BASE_SHA  the PR base. It decides whether the ship-gate bypass suites join; an unset or
#                     unreadable base adds them.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1

# The installer, deploy/macos, the runner and CI lane, and the bash 3.2 parse check.
SUITES='
tests/test-install-clis.sh
tests/test-install-compat.sh
tests/test-install-contract.sh
tests/test-install-fixes.sh
tests/test-install-lib-copy.sh
tests/test-install-mods.sh
tests/test-install-modules.sh
tests/test-install-plugin-detect.sh
tests/test-install-self-symlink.sh
tests/test-install-state-machine.sh
tests/test-devkit-rename-compat.sh
tests/test-meta-contract.sh
tests/test-meta-plugin-hooks.sh
tests/test-skills-root.sh
tests/test-harvest-sweep.sh
tests/test-kit-weekly.sh
tests/test-ci-summary.sh
tests/test-ci-test-workflow.sh
tests/test-host-slots.sh
tests/test-host-state-guard.sh
tests/test-job-count.sh
tests/test-macos-small.sh
tests/test-run-all-cache-schedule.sh
tests/test-run-all-changed.sh
tests/test-run-all-shard.sh
tests/test-run-all-time.sh
tests/test-run-all-timeout.sh
tests/test-run-all-times.sh
tests/test-run-all-tmpdir.sh
tests/test-run-all-unknown-flag.sh
tests/test-run-lock.sh
tests/test-suites-collect.sh
tests/test-bash32-parse.sh
'

# Slow (about 2 minutes each on macOS), so they join only when the diff touches them.
BYPASS_SUITES='
tests/test-ship-gate-bypasses.sh
tests/test-ship-gate-bypasses-merge.sh
'
BYPASS_PATHS='^"?(tests/test-ship-gate-bypasses[^/]*\.sh$|tests/fixtures/ship-gate-bypasses/|tests/lib/ship-gate-bypasses\.sh$)'

base="${PR_BASE_SHA:-}"
files=""
case "$base" in
  ""|-*) ;;
  *) files="$(git -c core.quotepath=off diff --name-only --no-renames "$base...HEAD" -- 2>/dev/null)" || files="" ;;
esac
if [ -z "$files" ] || env LC_ALL=C grep -aEq "$BYPASS_PATHS" <<<"$files"; then
  SUITES="$SUITES$BYPASS_SUITES"
fi

if [ "${1:-}" = "--list" ]; then
  awk 'NF' <<<"$SUITES"
  exit 0
fi
list="$(mktemp "${TMPDIR:-/tmp}/macos-small.XXXXXX")" || exit 1
trap 'rm -f "$list"' EXIT
awk 'NF' <<<"$SUITES" >"$list"
bash tests/run-all.sh --suites "$list" --time
