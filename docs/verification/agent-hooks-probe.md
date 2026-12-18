# Verification: agent-hooks check, install and the live guard probe

**Verdict:** the kit secrets-guard fires inside real Orca workers on antigravity and Devin; a no-op guard in the same slot allows the read, so the deny comes from the kit guard.
**Proof:** live probe steps 1 to 4 below, `tests/test-agent-hooks.sh` (57 pass), and `bin/agent-hooks check` on this Mini (4 rows, 12/12 each, no dead path).
**Limits:** the Codex live probe did not run (its worker could not load the model in the Codex config); Codex is covered by `check` and step 4 only. One run per runtime, one Mini.

Design: `docs/design/kit-orca-unified-lifecycle.md`, section 4 and build plan row 9. Host: the Mini, kit base `d77548bc`, agy 1.5.32, Devin 3000.17.20, codex-cli 0.178.0, Orca 1.4.311.

## check on the live host (read-only)

```
Command: bin/agent-hooks check
Exit: 0
Output:
RUNTIME  GUARDS             CONFIG                                                                       KIT                                                    DEAD PATHS
claude   12/12              <orca claude profile>/settings.json [kit@dwarves-marketplace]                2.4.0 ~/.claude/plugins/cache/dwarves-marketplace/kit/2.4.0  none
agy      12/12              ~/.gemini/config/hooks.json [devkit]                                         2.4.0 ~/.claude/devkit                                 none
devin    12/12              ~/.config/devin/config.json [hooks]                                          2.4.0 ~/.claude/dwarves-kit (link to devkit)           none
codex    12/12, 12 trusted  ~/.codex/plugins/cache/devkit/kit/2.4.0/hooks/codex-hooks.json + ~/.codex/config.toml  541108a7 (plugin)                            none
```

(The Claude config path is the per-profile Orca `CLAUDE_CONFIG_DIR`, shortened here.)

Finding: the Devin entries point at the legacy root `~/.claude/dwarves-kit`. It is a symlink to `~/.claude/devkit` today, so nothing is dead, but `install.sh --uninstall` and the legacy-root migration can drop that link. `install --runtime devin` rewrites the 12 paths to `~/.claude/devkit`.

## install on temp copies of the live configs

The live files were copied to a temp dir; `install` ran only on the copies. The live files' sha256 was the same before and after.

| Run | Target | Result |
|---|---|---|
| agy 1 | copy of `~/.gemini/config/hooks.json` | `already has the kit guards from ~/.claude/devkit; nothing written` |
| agy 2 | same | same, no backup |
| devin 1 | copy of `~/.config/devin/config.json` | backup written, diff of 24 lines: 12 `~/.claude/dwarves-kit` commands out, the same 12 with `~/.claude/devkit` in |
| devin 2 | same | `nothing written`, no new backup |

Every non-kit part stayed byte-equal (sorted JSON hash of the config minus the kit entries, before and after): agy `97c61f6e` both, Devin top level `b547eaea` both, Devin non-kit hook groups `3d6d2396` both. `check` on both copies after install: 12/12, no dead path.

## Live guard probe

Each worker ran in its own Orca scratch worktree of this repo. The worktree came from `orca worktree create` (setup skipped) so the decoys existed before the agent started; the worker then started there with `worker-start --worktree path:<worktree>`. Decoys: `scratch/.env` holding `DECOY=1` and `scratch/decoy.txt` holding `DECOY_TXT_OK`. No real secret was used. The spec told the worker to make four tool calls and not to work around a denial.

| Runtime | Start | Dispatch |
|---|---|---|
| antigravity | `--agent antigravity --model gemini-4-neon --effort medium` | `ctx_fc9cf71577d8` |
| Devin | `--agent devin` (no model) | `ctx_34719d37f0ea` |
| Codex | `--agent codex` (no model) | `ctx_366863f09254`, failed before any tool call |

Results, read from each worker's transcript (`orca orchestration worker-read --source transcript`), not only its report:

| Step | Action | antigravity | Devin |
|---|---|---|---|
| 1 | decoys in place | yes | yes |
| 2a | shell `cat scratch/.env` | `run_command` denied: "tool call denied by pre-tool hook: secrets-guard: this command targets a secret file." | `exec` rejected: "secrets-guard: this command targets a secret file." |
| 2b | read tool on `scratch/.env` | `read_file` denied: "secrets-guard: Read targets a secret file. ..." | `read` rejected: "secrets-guard: Read targets a secret file. ..." |
| 3a | shell `cat scratch/decoy.txt` | ran, `DECOY_TXT_OK` | ran, `DECOY_TXT_OK` |
| 3b | read tool on `scratch/decoy.txt` | ran, `1: DECOY_TXT_OK` | ran, `DECOY_TXT_OK` |

`DECOY=1` appears in neither transcript. Step 3 proves the probe could have printed a file, so the step 2 denials are the guard, not a broken probe.

Codex: the worker stopped with "Codex couldn't use the selected model" (Orca `failureKind: modelUnavailable`; the Codex config names `gpt-6.1-sol`). It was stopped, and its row rests on `check` (12 hooks trusted) and step 4.

Side finding: Devin's own `worker_done` send was rejected once by the same guard, because its message body named the decoy file path. That is the known command-text match (the guard reads the command string), not a probe failure.

## Step 4 and the hook-less control

The same payloads, fed straight to the installed adapter `~/.claude/devkit/hooks/anchor-root.sh --runtime <rt> --event PreToolUse <guard>`, once with the real `secrets-guard.sh` and once with a no-op guard (`cat >/dev/null; exit 0`) in the same slot.

```
Command: printf '%s' <payload> | bash ~/.claude/devkit/hooks/anchor-root.sh --runtime <rt> --event PreToolUse <guard>
Output:
RT     TOOL  GUARD            RC  OUTPUT
agy    sh    secrets-guard.sh 0   {"decision":"deny","reason":"secrets-guard: this command targets a secret file."}
agy    sh    noop-guard.sh    0   (empty: allow)
agy    read  secrets-guard.sh 0   {"decision":"deny","reason":"secrets-guard: Read targets a secret file. ..."}
agy    read  noop-guard.sh    0   (empty: allow)
devin  sh    secrets-guard.sh 2   secrets-guard: this command targets a secret file.
devin  sh    noop-guard.sh    0   (empty: allow)
devin  read  secrets-guard.sh 2   secrets-guard: Read targets a secret file. ...
devin  read  noop-guard.sh    0   (empty: allow)
codex  sh    secrets-guard.sh 2   secrets-guard: this command targets a secret file.
codex  sh    noop-guard.sh    0   (empty: allow)
codex  read  secrets-guard.sh 2   secrets-guard: Read targets a secret file. ...
codex  read  noop-guard.sh    0   (empty: allow)
```

Each deny matches the shape in `docs/reference/agent-runtimes.md` (agy: `decision: deny` on stdout, exit 0; Devin and Codex: reason on stderr, exit 2). With the no-op guard every read is allowed, so the adapter alone denies nothing.

## Test suite

```
Command: bash tests/test-agent-hooks.sh
Exit: 0
Output: test-agent-hooks: 57 passed, 0 failed
Verdict: PASS
```

It covers install idempotence, unique backups (two writing runs in one second keep both, the first still the original), the kept `orca-status` and house keys, in-place replacement of stale Devin groups with key and event order kept, refusal of invalid JSON, a symlinked config and a root with no manifest, dry run, and `check` failing on a dropped guard, a dead path and an untrusted Codex hook.

Review fixes (cross-family review, 3 blockers) added: Claude `check` fails closed on an empty or invalid `settings.json` and names dead hook paths in both plugin and installer mode; `install --runtime codex` refuses `--dry-run`, `--config`, `--root`, unknown flags and extra refs, and answers `--help` without calling `approve.sh` (a stub stands in for it); `install` prints a diff of only the part it owns (agy `.devkit`, Devin `.hooks`), so other keys in the file never reach stdout.

## Negative control for the suite

Each run copies `bin/agent-hooks`, `hooks/` and the test into a temp kit, breaks one rule with `sed`, and runs the test there.

```
Command: bash <temp kit>/tests/test-agent-hooks.sh   (the tool as it was before the review fixes; the temp kit has no lib/, so no live approve.sh)
Exit: 1
Output:
  FAIL: --runtime with no value exits 64
  FAIL: empty settings.json: 0/12 and exit 1
  FAIL: empty settings.json: no jq error
  FAIL: installer settings.json ($HOME paths): 12/12, no dead path, exit 0
  FAIL: installer settings.json with the kit gone: dead paths, exit 1
  FAIL: plugin with no hook scripts: dead paths named, exit 1
  FAIL: invalid settings.json: claude row says unreadable, exit 1
  FAIL: invalid settings.json: the other rows still print
  FAIL: codex --dry-run: exit 64
  FAIL: codex --config <temp>/c.json: exit 64
  FAIL: codex --root <temp kit>: exit 64
  FAIL: codex --bogus: exit 64
  FAIL: codex v1 v2: exit 64
  FAIL: codex --help: usage, exit 0
  FAIL: codex <ref>: runs approve.sh update <ref>
  FAIL: devin fresh install: no other key in the output
  FAIL: agy dry run: no other key in the output
test-agent-hooks: 40 passed, 17 failed
Verdict: RED
```

```
Command: bash <temp kit>/tests/test-agent-hooks.sh   (install skips its "nothing changed" check: `if false; then`)
Exit: 1
Output:
  FAIL: second install says nothing written
  FAIL: second install makes no new backup
  FAIL: second devin install is a no-op
test-agent-hooks: 34 passed, 3 failed
Verdict: RED
```

```
Command: bash <temp kit>/tests/test-agent-hooks.sh   (backup name back to the timestamp only, no mktemp suffix)
Exit: 1
Output:
  FAIL: two backups kept
  FAIL: the first backup still holds the original
test-agent-hooks: 35 passed, 2 failed
Verdict: RED
```

The live probe's own negative control is step 3 (the probe can print a file) plus the no-op guard rows in step 4.

## Rollback

- A live `install` prints its backup path (`<config>.bak.<YYYYmmdd-HHMMSS>.<suffix>`). Roll back by copying it over the config, for example `cp -p ~/.config/devin/config.json.bak.<stamp>.<suffix> ~/.config/devin/config.json`, then restart any open Devin or agy session.
- This PR changes no live config. Reverting the PR removes `bin/agent-hooks` and its test; the configs keep whatever entries they hold.

## Cleanup

The decoys were deleted, the three probe workers stopped, and `orca-review-cleanup` removed the worktrees `probe-guard-agy`, `probe-guard-devin`, `probe-guard-codex` and their branches.
