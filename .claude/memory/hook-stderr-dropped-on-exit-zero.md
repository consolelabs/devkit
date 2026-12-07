---
name: hook-stderr-dropped-on-exit-zero
description: A hook's stderr on exit 0 reaches neither user nor model; a notice on an allowed action must be exit-0 JSON on stdout.
metadata:
  type: project
---

On exit 0, Claude Code sends a hook's stderr to the debug log only; only exit-2 stderr reaches the model. The visible channel is one JSON object on stdout: `systemMessage` for the user, `hookSpecificOutput.additionalContext` (with `hookEventName`) for the model. `hooks/ship-gate.sh` emits it once, after `_floor_check`; `hooks/batch-debt-warn.sh` is the PreToolUse precedent. The Codex adapter drops exit-0 output, so there the log is the only record.

**Why:** the hard-path exemption rework claimed "visible on every push" for a security mitigation; two validate reviewers found its lines reached nobody. The tests captured stderr, which is green whether or not anyone sees it.

**How to apply:** a new hook advisory on an allowed path uses the JSON emitter; its test asserts stdout JSON with `jq`. Related: [[gate-ledger-keys-by-spec-slug]].
