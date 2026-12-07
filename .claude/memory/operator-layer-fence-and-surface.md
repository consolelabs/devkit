---
name: operator-layer-fence-and-surface
description: Pin KIT_CONFIG_OPERATOR to an empty dir in config-reading tests; resolve every config surface through kit-config.sh.
metadata:
  type: feedback
---

`adopt.single_source = true` in the operator kit.toml exposed two faults. test-adopt read the live file: 14 cases failed on clean master. `bin/config get|explain|list` had its own chain without the operator layer, so it always printed `false` where the resolver returned `true`.

**Why:** that file is a per-machine preference. A test inheriting it asserts the operator's taste; a CLI skipping it shows a value nothing runs with.

**How to apply:** a config-reading test exports `KIT_CONFIG_OPERATOR="$(mktemp -d)"` at the top (copy `tests/test-adopt.sh`; config-seams, config-registry, wrap-carry, wrap-apply do it, `tests/test-wrap.sh` does not). A section with its own operator file restores the pin, never `unset`. Surfaces that report or act on a knob call `kit_config_get` / `kit_config_get_root`. Negative control for a new knob: set it in a scratch operator file, run unpinned, see red, pin. Related: [[gate-ledger-keys-by-spec-slug]].
