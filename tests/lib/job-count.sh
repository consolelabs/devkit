#!/usr/bin/env bash
# job-count.sh -- how many suites a parallel test runner runs at once. Sourced by tests/run-all.sh
# and bin/test-affected, so both share one default and one cap.
#
#   source tests/lib/job-count.sh; JOBS="$(job_count "$RUN_ALL_JOBS")"
#
# job_count <requested>: a number is used as is; `auto` or an empty value is the core count
# capped at 4, on every platform.
#
# The cap is 4, not the core count: the heaviest suites spawn 100-800 subprocesses each, so one
# worker per core oversubscribes the box several times over. At -P 10 on a 10-core M4, three
# suites blew past the 300s ceiling.
#
_cores() {
  if command -v nproc >/dev/null 2>&1; then nproc
  elif command -v sysctl >/dev/null 2>&1; then sysctl -n hw.ncpu
  else echo 2
  fi
}
# Linux once defaulted to 1 because parallel runs flaked on ubuntu, on a different content-grep
# suite each time, while each suite passed alone. No suite was rewriting a tracked file. The
# cause was an early-exit pipe under pipefail: a producer piped into a quiet grep dies of
# SIGPIPE when the grep exits on its first match while the producer is still writing, and the
# pipeline then fails on a correct match. Host load decides whether the producer finishes
# first, so the flake only showed up in a parallel run on a busy runner. Those suites now
# capture the producer's output before matching; tests/test-job-count.sh pins that, the default
# below, and that the suite which used to stage a file into the real index no longer does.
job_count() {
  local jobs="${1:-}"
  if [ -z "$jobs" ]; then
    jobs=auto
  fi
  if [ "$jobs" = "auto" ]; then
    jobs="$(_cores)"
    [ "$jobs" -gt 4 ] && jobs=4
  fi
  printf '%s\n' "$jobs"
}
