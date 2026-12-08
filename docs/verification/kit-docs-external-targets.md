# Verification: kit-docs-external-targets

`/kit:docs` and `/kit:ship` cross-check a diff against public docs that live outside the repo, declared as `[[dev.docs.external_targets]]` in `kit.toml`. The checker is `lib/docdrift/external.sh`; the schema and rules are in `lib/docdrift/README.md`. A repo with no declaration sees no output and exit 0.

## Green run

```
Command: bash tests/test-docdrift-external.sh
Exit: 0
Output (excerpt, 49 assertions):
  PASS no kit.toml: exit 0
  PASS no kit.toml: no output at all
  PASS synced target: exit 0
  PASS synced target: OK line names the target
  PASS synced target: summary has no blocking
  PASS required + missing: exit 1
  PASS optional + missing: exit 0 (offline clone still passes)
  PASS stale required target: exit 1
  PASS control: the same repo passes once the target documents the tokens
  PASS stale optional target: WARN only, exit 0
  PASS failing sync_cmd: exit 1
  PASS control: a passing sync_cmd gives a clean pass
  PASS an uncommitted kit.toml never runs its sync_cmd (fails closed when required)
  PASS CONFIG error exits 1: paths = ["../secret.md"]
  PASS negative control: a ship.md without the call is caught
  Results: 46 passed, 0 failed, 46 total
Verdict: PASS
```

The suite covers: no declaration (clean pass, also with an unrelated `kit.toml`), a synced target, a required target with no checkout (exit 1 with a `gh repo clone` fix and the files to cross-check), an optional missing target (WARN, exit 0, `--strict` fails it), a stale target (flag, endpoint and MCP tool named, then the same repo passes once the doc has them), a failing `sync_cmd` (exit 1 with the command's output, then a passing one), an uncommitted or symlinked `kit.toml` (never runs `sync_cmd`), `sync_cmd` run as plain argv (a `$(...)` is refused and never expanded), five `CONFIG` errors (escaping and absolute `paths`, empty `paths`, bad `required`, compound `sync_cmd`), the unprefixed header, table-key name, multi-line `paths` and legacy `.kit.toml` spellings, the noise filter (tests, markdown, `--help`, unquoted flags), and a wiring check on both commands.

## Negative control

The token comparison removed from `external.sh` (`lib/gate/negctl.sh`): 7 assertions go RED, among them the stale-target ones, so a drifted target no longer fails.

```
Command: bash tests/test-docdrift-external.sh
Mutation: the line `grep -qF -e "$token" "$content" ... && continue` replaced by `continue`
Exit: 1 (under mutation, RED expected)
Output:
  FAIL a changelog flag, route and env name are tokens
  Results: 42 passed, 7 failed, 49 total
Restore: git checkout HEAD -- lib/docdrift/external.sh
Exit: 0 (green after restore)
Verdict: PASS
```

The wiring check carries its own planted control: a copy of `commands/ship.md` with the call renamed fails the same grep.

## Other checks

```
Command: bash tests/test-meta-docs-registry.sh
Exit: 0
Output:
  Passed: 124 / 124
Verdict: PASS
```

`bash lib/registry/agent-skills.sh check` prints `agent-skills: 10 adapters fresh`: the `kit-docs` and `kit-ship` adapters read `commands/docs.md` and `commands/ship.md`, so they pick up the new step with no adapter edit. `docs/reference/FEATURES.md` was regenerated (`feature-registry.sh check --fix`) for the new test file's counts.

## Not covered

- No network call is made: `repo = "owner/name"` names the sibling `../name` and the clone command. A target with no local checkout cannot be compared.
- Tokens are heuristic and come from added lines. A prose-only change, a removed flag or a renamed command carries no token; `/kit:docs` reads the target's files for those.
- `sync_cmd` has no timeout, like `[dev.merge] command`.
- `--run-sync` executes this checkout's code (the command and the script it names) with the trust of the test suite `/kit:ship` already runs. It is not a sandbox: do not pass it on a branch you did not write or review. A guard that compared the config to the merge base was tried and dropped, because the script the command names can change in the same branch, so it would only have implied safety.
