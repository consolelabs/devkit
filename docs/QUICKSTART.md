# Quickstart

Use this when you have never run the kit and want one full lap on your own repo: install, turn the gates on, a small change, a specced change, and landing the session. Plan on about an hour.

## 1. Install

In a Claude Code session:

```
/plugin marketplace add consolelabs/devkit
/plugin install kit@devkit
```

The plugin registers every hook, so nothing else needs wiring. Start a new session after you install, so the hooks load.

## 2. Turn the gates on in your repo

The ship-gate engages in a repo that carries `docs/verification/README.md` (the proof marker) on its default branch. The quality gates are off until the repo's committed `.kit.toml` turns them on:

```toml
[gate]
proof_of_done = true
lane_gates = true
```

Commit both files. To turn one gate off later, set it to `false` and commit.

## 3. Start a session

Run `/kit:start` at the top of every session. It reads the repo and names the next command. On a repo with no spec it says:

```
[devkit] | next: no spec found; state the task (the kit routes it), or /kit:think then /kit:spec
```

## 4. Make a small change

Say what you want in plain words: "fix a typo in the README". The kit sizes the work first. The classifier answers:

```
$ bash bin/classify lane explain "fix a typo in the README"
tiny
reason: pure cosmetic
flags: tiny
```

A change that adds behavior, such as "add a --version flag to the CLI", answers `small`, the default: up to 200 changed lines and no hard path. Both skip the spec. The agent makes the edit on a branch with a test, one fresh `small-reviewer` checks it, and the PR opens with a `## Proof` section. You never push to the default branch; the `safety-gate` and `ship-gate` hooks refuse it.

## 5. Make a specced change

A change over 200 lines, or one with an open design question, takes the normal lane. Walk the phases:

1. `/kit:think` asks six forcing questions about the idea. Answer them.
2. `/kit:spec` writes the contract to `docs/specs/SPEC-NNN-<slug>.md`, with a `Lane:` line.
3. `/kit:execute` runs one builder against the spec. Read-only verifiers then check every task. A fix-agent retries a fixable failure up to two times, then stops and asks you.
4. `/kit:review` writes a `## Review` verdict into the spec: `SHIP`, `FIX THEN SHIP` or `DO NOT SHIP`.
5. `/kit:ship` refuses `DO NOT SHIP`, then commits and opens the PR.

If a gate has not run, the push stops with a message like this:

```
BLOCKED: ship-gate. The 'normal' lane requires gates that have not run for spec '<slug>':
  ...
Run the missing gate(s), or log an explicit override (recorded for audit):
```

Run the gate it names, or see [`guides/gates-and-proof.md`](guides/gates-and-proof.md).

## 6. Land the session

After the PR is up, run `/kit:wrap`. It flips board rows, merges your own green PRs, checks the deploy, removes finished worktrees and branches, and prints one report that opens with what needs you (shortened here):

```
## Wrap: <session slug>

✅ **Needs you:** NOTHING (walked: digest 4 replies, miner 2 actions)

**What happened**
**Shipped**
| Repo | PR | Merge | Deploy |
**Left alone:**
```

Detail for every step: [`guides/wrap.md`](guides/wrap.md).

## When it breaks

| You see | Do this |
|---|---|
| A hook does not fire | Start a new Claude Code session; hooks load at session start |
| `BLOCKED: ship-gate.` on push | Run the gate it names, or follow [`guides/gates-and-proof.md`](guides/gates-and-proof.md) |
| Anything else | Turn on `DWARVES_KIT_DEBUG=1`, then read [`MANUAL.md`](MANUAL.md) "Troubleshooting and recovery" |

## Next

- [`guides/spine.md`](guides/spine.md): the map from "what should I do" to shipped.
- [`MANUAL.md`](MANUAL.md): every command, agent and recovery path.
- [`../AGENTS.md`](../AGENTS.md): the contract an agent follows.
