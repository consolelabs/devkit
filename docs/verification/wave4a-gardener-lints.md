# Verification: Wave 4A (gardener lints and live weeds)

Six deterministic lints run in `scripts/check.sh` and in the always-on set of `tests/run-all.sh`. The weeds they and the audit found are pulled. No command or agent body was pruned.

## Green run

| Check | Command | Exit | Result |
|---|---|---|---|
| agent text links | `bash tests/test-agent-text-links.sh` | 0 | 88 docs, 374 refs, 0 dead; 3 passed |
| runtime manifest parity | `bash tests/test-runtime-manifest-parity.sh` | 0 | claude, codex, agy, devin: 12 guards each (9 PreToolUse, 3 Stop); 6 passed |
| count claims | `bash tests/test-count-claims.sh` | 0 | disk: 39 commands, 14 skills, 26 hooks, 32 agents; 3 passed |
| description parity | `bash tests/test-desc-parity.sh` | 0 | 95 descriptions, 10 adapters; 5 passed |
| listing budget | `bash tests/test-listing-budget.sh` | 0 | 25,973 B of 26,500 B; 3 passed |
| settings parity | `bash tests/test-settings-parity.sh` | 0 | 28 hooks in each table; 4 passed |
| all six together | same six, one after another | 0 | about 3 seconds |
| repokit harness | `go run ./cmd/repokit check <repo>` | 0 | `Level: M2 enforced`, `31 of 32 pass, 1 waived` (BLD-05), no BLD-04 warning |

```
Command: the six lints, one after another (`ok` lines dropped)
Exit: 0
Output:
  agent text: 88 docs, 374 refs checked
  test-agent-text-links.sh: 3 passed, 0 failed
  claude: 12 guards (9 PreToolUse, 3 Stop)
  codex: 12 guards
  agy: 12 guards
  devin: 12 guards
  test-runtime-manifest-parity.sh: 6 passed, 0 failed
  on disk: 39 commands, 14 skills, 26 hooks, 32 agents
  test-count-claims.sh: 3 passed, 0 failed
  95 descriptions read, 10 adapters compared
  test-desc-parity.sh: 5 passed, 0 failed
  commands: 39 entries, 10191 B
  skills: 14 entries, 5788 B
  agents: 32 entries, 9994 B
  listing: 25973 B of 26500 B
  test-listing-budget.sh: 3 passed, 0 failed
  hooks/hooks.json: 28 hooks, settings.json: 28 hooks
  test-settings-parity.sh: 4 passed, 0 failed
Verdict: PASS
```

Each suite also passes under stock macOS `/bin/bash` 3.2.

## CI reliability fixes

Three suites were red or flaky on master before this branch. All three are fixed here.

| Suite | Cause | Fix |
|---|---|---|
| `test-hooks` (two `stack-merge` checks) | The test ran inside devkit, so it correctly read devkit's own `[dev.merge] command` | The test runs in a temp repo with an empty operator layer |
| `test-wrap-land` (`PW6`) | A fast land took and dropped the lock between two 0.5 s polls | A `gh` shim marks the lock state at `pr create` and at the checks wait |
| `test-wrap-sweep` (SIGTERM) | Product bug: a signal inside the lock handshake found no lock dir to release, so the lock leaked | `_sweep_lock_signal` holds the signal until the handshake ends; a `ps` stub pins the signal inside it |

Negative control for the sweep fix, the same test block against the old and the new `lib/wrap/wrap-sweep.sh`:

```
Command: the SIGTERM block of tests/test-wrap-sweep.sh, old lib/wrap/wrap-sweep.sh
Exit: 1 check failed of 6
Output:
  ok   SIGTERM inside the lock handshake: the sweep got there with its lock dir in place
  ok   SIGTERM inside the lock handshake: the sweep exits 143
  FAIL SIGTERM inside the lock handshake: cleaned up lock dir
Verdict: RED, as expected
```

With the new file the block passes 6 of 6, three times under bash 3.2 and once under bash 5.

## Negative controls (must go RED)

Each lint takes a tree as its argument. Every run below lints a clone of this branch with one planted fault.

```
Command: bash tests/test-agent-text-links.sh <clone: dead path added to commands/wrap.md>
Exit: 1
Output:
  commands/wrap.md:171: dead path `docs/research/2099-01-01-missing.md`
  agent text: 88 docs, 375 refs checked

Command: bash tests/test-runtime-manifest-parity.sh <clone: money-gate dropped from devin-hooks.json>
Exit: 1
Output:
  claude: 12 guards (9 PreToolUse, 3 Stop)
  codex: 12 guards
  agy: 12 guards
  devin: 11 guards
  hooks/devin-hooks.json: missing PreToolUse money-gate

Command: bash tests/test-count-claims.sh <clone: 99 commands added to README.md>
Exit: 1
Output:
  on disk: 39 commands, 14 skills, 26 hooks, 32 agents
  README.md:88: claims 99 commands, disk has 39 (fix it, date the sentence, or spell out a number that is not an inventory)

Command: bash tests/test-desc-parity.sh <clone: description removed from agents/advisor.md>
Exit: 1
Output:
  agents/advisor.md: missing or empty description
  95 descriptions read, 10 adapters compared

Command: bash tests/test-listing-budget.sh <clone: one 3,000-byte description added>
Exit: 1
Output:
  commands: 40 entries, 13211 B
  skills: 14 entries, 5788 B
  agents: 32 entries, 9994 B
  listing: 28993 B of 26500 B
  listing budget exceeded by 2493 B

Command: bash tests/test-settings-parity.sh <clone: citation-guard removed from settings.json>
Exit: 1
Output:
  hooks/hooks.json: 28 hooks, settings.json: 27 hooks
  only in hooks/hooks.json: Stop - command KIT/hooks/anchor-root.sh KIT/hooks/citation-guard.sh timeout=5 async=false
```

Verdict: RED, as expected, six of six. Each suite also runs its own negative control on every pass and checks the reason, not only the exit code.

## Weeds

| Weed | What was true | What changed |
|---|---|---|
| Two research citations | Not dead: both resolve at the public tag `history/2026-10-27`. They read like tree paths | Each now says "archived, not in the tree" and gives the `git show` command |
| `12 PreToolUse/Stop guards` in `AGENTS.md` | Correct: the manifests wire 12 | No edit; the parity lint now holds every live guard count to the manifests |
| `11 of 29 commands` in `docs/WORKFLOW.md` | A dated audit figure with its date on another line | Marked as a dated snapshot; the `9 commands` line beside it too |
| `_meta/megagoals/` in `commands/wayfind.md` | Adopters have no `_meta/` | One note: use `docs/plans/<slug>/` |
| Two invalid YAML descriptions (found by the new lint) | `ui-acceptance-verifier` and `system-design` held an unquoted colon-space | Quoted one, reworded the other by one character |
| Three memory notes over budget | 1,340, 1,623 and 1,290 characters | 1,052, 1,149 and 1,059 characters |

## Limits

- A path with the wrong letter case passes on a case-insensitive macOS disk. Ubuntu CI catches it, as it did once on this branch.
- The link lint reads backticked paths outside code fences. Paths inside a longer backticked command are not checked.
- `history/<tag>:<path>` pointers are skipped, because a CI clone may lack the tag.
- The listing budget counts 20 bytes of overhead per entry, as the audit did.

## Rollback

Revert the merge commit. Tests, `scripts/check.sh`, text and the signal handler in `lib/wrap/wrap-sweep.sh` change; no hook, gate or installer does.
