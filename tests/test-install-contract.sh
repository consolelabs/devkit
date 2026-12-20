#!/usr/bin/env bash
# test-install-contract.sh -- gate-ledger works from an INSTALL that has AGENTS.md +
# WORKFLOW.md (+ docs/WORKFLOW.md bulk, SPEC-185) + kit.toml (the lane data, SPEC-368) deployed
# (SPEC-049). Simulates install.sh's out-of-place symlink layout.
set -uo pipefail
# Fence off the host operator kit.toml: a real operator file must not change what this suite asserts.
export KIT_CONFIG_OPERATOR="${TMPDIR:-/tmp}/kit-no-operator.$$"
# Host state: install.sh and the hook-log resolver write under ${XDG_STATE_HOME:-$HOME/.local/state},
# so HOME and the XDG dirs are a throwaway home that goes away on exit (tests/test-host-state-guard.sh).
ISO_HOME="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
trap 'rm -rf "$ISO_HOME"' EXIT
export HOME="$ISO_HOME" XDG_STATE_HOME="$ISO_HOME/.local/state" XDG_CACHE_HOME="$ISO_HOME/.cache" XDG_CONFIG_HOME="$ISO_HOME/.config"
KIT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "ok - $1"; }
no() { FAIL=$((FAIL + 1)); echo "NOT ok - $1"; }

mkinstall() { # $1=dir  $2=with-contract(yes/no/stub-only/no-lane-data): mirror install.sh's out-of-place symlinks
  mkdir -p "$1"
  ln -s "$KIT/lib" "$1/lib"
  # lane data lives in kit.toml since lanes-as-data (148c6923); gate-ledger reads it from the install
  [ "$2" = no-lane-data ] || ln -s "$KIT/defaults/kit.toml" "$1/kit.toml"
  if [ "$2" = yes ] || [ "$2" = no-lane-data ]; then
    ln -s "$KIT/AGENTS.md" "$1/AGENTS.md"
    ln -s "$KIT/WORKFLOW.md" "$1/WORKFLOW.md"
    mkdir -p "$1/docs"
    ln -s "$KIT/docs/WORKFLOW.md" "$1/docs/WORKFLOW.md"
  elif [ "$2" = stub-only ]; then
    # the root stub deployed, but NOT the docs/ bulk -- the exact SPEC-185 install-copy gap
    ln -s "$KIT/AGENTS.md" "$1/AGENTS.md"
    ln -s "$KIT/WORKFLOW.md" "$1/WORKFLOW.md"
  fi
}

INSTALL="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1; INSTALL="$INSTALL/dwarves-kit"; mkinstall "$INSTALL" yes

# 1. gate-ledger reads the lane matrix from the install's kit.toml (lane data, 148c6923)
N=$(CLAUDE_PLUGIN_ROOT="$INSTALL" bash "$INSTALL/lib/gate/gate-ledger.sh" required full 2>/dev/null | wc -l | tr -d ' ')
[ "${N:-0}" -ge 5 ] && ok "gate-ledger reads the lane matrix from the install ($N gates)" || no "gate-ledger could not read the lane data from the install (got $N)"

# 2. NEGATIVE CONTROL: an install with the full contract (stub + docs/ bulk) but WITHOUT kit.toml ->
# gate-ledger must FAIL to resolve the lane matrix, proving the kit.toml read is real (SPEC-185 made
# docs/WORKFLOW.md the human view; 148c6923 moved the lane data into kit.toml, so a reader pointed
# at WORKFLOW.md gets nothing from the contract files alone).
NOLD="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1; NOLD="$NOLD/dwarves-kit"; mkinstall "$NOLD" no-lane-data
N4=$(CLAUDE_PLUGIN_ROOT="$NOLD" bash "$NOLD/lib/gate/gate-ledger.sh" required full 2>/dev/null | wc -l | tr -d ' ')
[ "${N4:-0}" -lt 5 ] && ok "NC: gate-ledger fails against an install with no kit.toml lane data (got $N4 rows)" \
  || no "NC: gate-ledger should NOT resolve the lane matrix without kit.toml (got $N4 rows, expected <5)"

echo "---"
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
