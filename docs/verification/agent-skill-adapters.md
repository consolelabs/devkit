# Verification: agent-skill-adapters

Ten lifecycle commands reach Antigravity (`agy`), Codex and Devin as thin generated `kit-<name>` skills. `install.sh` links the folders into `~/.agents/skills`. Spec: `docs/specs/SPEC-435-agent-skill-adapters.md`. Every install below ran under a temp `HOME`.

## Green run

```
Command: bash tests/test-agent-skills.sh
Exit: 0
Output:
  PASS  a changed command description fails check
  PASS  a manifest row with no command fails check
  PASS  an adapter body of 24,001 bytes fails check on size
  PASS  bash: exactly the 10 adapter links in ~/.agents/skills
  PASS  bash: no kit-* entry in ~/.claude/skills
  PASS  bash: step 1 of every adapter finds the kit root
  PASS  bash: uninstall leaves only the two foreign links
  PASS  plugin: exactly the 10 adapter links in ~/.agents/skills
  PASS  plugin: no kit-* entry in ~/.claude/skills
  PASS  plugin: the kit's dangling link is pruned
  PASS  plugin: a dangling link elsewhere survives
test-agent-skills.sh: 56 passed, 0 failed
Verdict: PASS
```

(Excerpt. Each failing-`check` case also asserts its own reason line, because a padded or renamed adapter drifts too.)

## Real runtimes

The real CLIs, pointed at a temp `HOME` after `bash install.sh`. No model call.

| Runtime | Command | Result |
|---|---|---|
| Codex 0.174.0 | `codex debug prompt-input hi` | all 10, shown as `kit:kit-wrap` and so on |
| Devin 3000.16.16 | `devin skills list` | all 10, shown as `/kit-wrap` and so on |
| agy 1.5.25 | `agy plugin validate` on a probe plugin holding the 10 folders | below |

```
Command: agy plugin validate <probe holding the 10 adapters>
Exit: 0
Output:
  skills 10 · agents 0 · rules 0 · hooks 0 · mcpServers 0 · sidecars 0
✔ Validation passed
Verdict: PASS
```

The same command on a skill holding the whole `commands/wrap.md` body shows why the adapter is thin:

```
⚠ skills/kit-full/SKILL.md: the body is 28149 bytes; only the first 24000 are loaded
```

## Negative control

The previous `install.sh` against the new suite (`lib/gate/negctl.sh`):

```
Command: bash tests/test-agent-skills.sh
Mutation: git show 4c080beb:install.sh > install.sh
Exit: 1
Output:
    FAIL  plugin: step 1 of every adapter finds the kit root
    FAIL  plugin: the kit's dangling link is pruned
    FAIL  plugin: install warns about both
    FAIL  plugin: uninstall removes all 10
  test-agent-skills.sh: 37 passed, 19 failed
Verdict: RED, as expected
```

Green again after the restore (exit 0).

The ownership guard alone. With it weakened, uninstalling from a checkout that has no adapters folder deletes a foreign `kit-*` link:

```
Command: bash tests/test-agent-skills.sh
Mutation: in kit_owns_adapter_link, `adapters_real=... || return 1` becomes `|| true`
Exit: 1
Output:
    FAIL  a kit with no adapters folder leaves a foreign link
  test-agent-skills.sh: 55 passed, 1 failed
Verdict: RED, as expected
```

Green again after the restore (exit 0).

## Neighbouring suites

| Command | Result |
|---|---|
| `bash tests/test-skills-root.sh` | 13 passed, 0 failed |
| `bash tests/test-install-clis.sh` | 25 passed |
| `bash tests/test-install-compat.sh` | PASS |
| `bash tests/test-install-contract.sh` | PASS=4 FAIL=0 |
| `bash tests/test-install-fixes.sh` | PASS=31 FAIL=0 |
| `bash tests/test-install-lib-copy.sh` | PASS |
| `bash tests/test-install-mods.sh` | PASS=55 FAIL=0 |
| `bash tests/test-install-modules.sh` | 67 passed, 0 failed |
| `bash tests/test-install-plugin-detect.sh` | PASS=5 FAIL=0 |
| `bash tests/test-install-self-symlink.sh` | PASS |
| `bash tests/test-clean-room.sh` | 74 passed, 0 failed |
| `bash tests/test-bash32-parse.sh` | PASS, 275 shell files under bash 3.2 |
| `bash tests/test-test-affected.sh` | 75 passed, 0 failed |
| `bash tests/run-all.sh --changed --time` | 60 of 61 suites green; `test-registry-verbs` was red on a verb marker, since removed, and is now 11 of 11 |
| `bash scripts/check.sh` | check: all clear (meta suite 946 of 946) |

## Not covered

- No model run of an adapter in any runtime. Discovery and the kit-root step are proven, following the command text is not.
- `agy` reading `~/.agents/skills` itself. A temp `HOME` stops at its login prompt, so this needs a real install.

## Rollback

Run `bash install.sh --uninstall`, or remove the `~/.agents/skills/kit-*` links that point into `integrations/agent-skills/`. Then revert the commit. The other order leaves dangling links.
