---
description: "Alias for /kit:spec-critique."
disable-model-invocation: true
---

Renamed to `/kit:spec-critique`. Run `/kit:spec-critique $ARGUMENTS` now: invoke that command from the kit plugin with the same arguments and follow it verbatim.

Its ledger contract stays unchanged:
- `gate-ledger.sh outcome <rid> Validate start` / `gate-ledger.sh record <rid> Validate ran` / `gate-ledger.sh outcome <rid> Validate end`
- `gate-ledger.sh outcome <rid> design-record start` / `gate-ledger.sh record <rid> design-record ran` / `gate-ledger.sh outcome <rid> design-record end`
