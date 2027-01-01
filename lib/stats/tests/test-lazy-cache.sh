#!/usr/bin/env bash
# requires: uv
# The lazy lens build and the disposable session cache: the same answers as a full build that
# decodes every line, from fewer reads. Self-contained fixtures; no check depends on a clock.
#   P-*  parity: the skipping parser against a parser that decodes every line, the run-ledger pass
#        against lane-telemetry.sh `_rows()`, the JSON bulk load against executemany
#   L-*  laziness: a query reads only its own sources, `tables` builds once
#   C-*  cache: only changed files are parsed, delete-and-rerun gives the same rows, no text in it
#   B-*  bad state: corrupt, truncated, locked, unwritable, killed and concurrent runs
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1
T="$(mktemp -d "${TMPDIR:-/tmp}/kit-suite.XXXXXX")" || exit 1
trap 'rm -rf "${T:?}"' EXIT
mkdir -p "$T/log/runs" "$T/sessions"
export KIT_LEDGER_DIR="$T/log" STATS_SESSIONS_DIR="$T/sessions" STATS_CACHE_DIR="$T/cache"
export STATS_GIT_REPO_DIR="$T/none" STATS_MEMORY_REPO_DIR="$T/none" STATS_MEMORY_PROJECTS_ROOT="$T/none"
export STATS_SECRET_GUARD_LOG="$T/none.log" PYTHONDONTWRITEBYTECODE=1
unset STATS_TIDE_DB STATS_TGCLEANUP_DIR STATS_LEARNED_MD STATS_REPOS
uv run --quiet python3 tests/lib/lazy_cache_checks.py "$T" "$ROOT/../telemetry/lane-telemetry.sh"
