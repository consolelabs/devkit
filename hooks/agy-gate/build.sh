#!/usr/bin/env bash
# build.sh -- build the compiled agy gate beside run.sh, for the guards that are in this hooks folder now.
#   build.sh           build, try it, then put it in place (exit 3: no Go here, agy keeps the bash guards)
#   build.sh --check   print current, stale or absent; exit 0 only for current
set -euo pipefail
export LC_ALL=C
cd "$(dirname "${BASH_SOURCE[0]}")"

pins=""
for f in main.go ../anchor-root.sh ../entry-normalize.jq ../safety-gate.sh ../ship-gate.sh ../commit-format.sh \
  ../board-row-gate.sh ../batch-debt-warn.sh ../secrets-guard.sh ../money-gate.sh; do
  sum="$(if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$f"; else sha256sum "$f"; fi)"
  pins="$pins${pins:+ }${f##*/}=${sum%% *}"
done

if [ "${1:-}" = --check ]; then
  [ -x devkit-agy-gate ] || { echo absent; exit 1; }
  [ "$(./devkit-agy-gate --pins 2>/dev/null)" = "$pins" ] || { echo stale; exit 1; }
  echo current; exit 0
fi

command -v go >/dev/null 2>&1 || { echo "agy-gate: Go is not installed, so agy keeps the bash guards (slower, same answers)" >&2; exit 3; }
find . -maxdepth 1 -name '.build.*' -mmin +60 -exec rm -rf {} + # left by a killed build
tmp="$(mktemp -d "$PWD/.build.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
CGO_ENABLED=0 GOTOOLCHAIN=local GOFLAGS='' GOWORK=off go build -trimpath -ldflags "-s -w -X 'main.pins=$pins'" -o "$tmp/gate" main.go

# A binary that cannot run or does not refuse must never replace a working one.
try() { # <command line>: sets OUT; fails unless the gate says it gave an answer
  local rc=0
  OUT="$(jq -cn --arg c "$1" '{cwd:"/",toolCall:{name:"run_command",args:{CommandLine:$c}}}' | "$tmp/gate" .. ../safety-gate.sh)" || rc=$?
  [ "$rc" = 10 ]
}
if ! try 'ls -la' || [ -n "$OUT" ]; then
  echo "agy-gate: the new build stops a harmless call; not installed" >&2; exit 1
fi
if ! try 'rm -rf /' || [[ "$OUT" != '{"decision":"deny"'* ]]; then
  echo "agy-gate: the new build lets a blocked call through; not installed" >&2; exit 1
fi
mv -f "$tmp/gate" devkit-agy-gate
echo "agy-gate: built $PWD/devkit-agy-gate"
