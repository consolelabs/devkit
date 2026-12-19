# Proof: remove the seven idle hooks and the explain script

Plan: `docs/design/kit-orca-unified-lifecycle.md` section 9, the hook rows.

## Rows

Removed: `auto-format`, `prose-rag`, `statusline`, `codebase-index`, `citation-guard`, `tool-policy-guard`, `slop-cleaner` hooks, and `lib/explain.sh` (its only caller was its own test).

Kept:

| Row | Why |
|---|---|
| `bin/prose-rag`, `lib/prose-rag`, the `prose_rag` module | the weekly index job and the CLI use them; only the recall hook is gone |
| `tool-policy.json` in the installer's legacy data list | a user's own file is still carried across the root rename |
| old hook log names in `lib/telemetry/kit-migrate.sh` | old logs still migrate |
| two comments in `lib/gate/coverage-delta.sh` naming `explain.sh` | `lib/gate/` is left to the open ship-gate change |

Changes the cut needed:

| Change | Why |
|---|---|
| `hooks/anchor-root.sh` skips the removed guard names | the runtime entry fails closed on a missing file, so a stale agy or Devin manifest would deny every tool call |
| `install.sh` drops a `statusLine` naming the removed script | it would point at no file |
| `install.sh` copies `hooks/*.jq` | the agy and Devin entry reads `entry-normalize.jq`; a copy install lacked it before this change |

## Install check

`install.sh` into a throwaway HOME with the hook modules on, over settings that named a removed hook and statusLine.

| Check | Result |
|---|---|
| removed names in installed settings and manifests | none |
| hook paths named by settings and four manifests | 0 missing |
| `agent-hooks check` for claude, agy, devin, codex | 9/9 each, no dead path |
| installed agy entry, `echo hi` then a force push | allowed, then denied |

## Negative control

One removed row restored in `hooks/hooks.json` with no file.

| Suite | Result |
|---|---|
| `test-meta`, `test-settings-parity` | hook count parity failed |
| `test-modules-table` | `Stop:slop-cleaner.sh is in no module` |
| `test-runtime-manifest-parity` | the other three manifests reported missing it |
| `test-meta-plugin-hooks` | `every hook file a manifest names exists` failed on `hooks.json:hooks/slop-cleaner.sh` |

The row was removed again and the tree was clean.

## Suites

| Run | Result |
|---|---|
| `test-meta`, `test-agent-skills`, `test-hooks`, the manifest and Codex suites | passed |
| `nice -n 10 bash tests/run-all.sh` | 168 suites; 3 failed on stale pins to removed things |
| those 3, fixed and rerun | passed |

The same run reported two writes to live kit state (a gate cache and another branch's run log) while suites were running. Other sessions share this host; the writer was not traced.

## Recorded runs

Temp paths are shortened.

Command: `bash dk-install-check.sh` (runs `install.sh` into a throwaway HOME, then the checks above)
Exit: 0
Verdict: PASS
Output:
```
install rc=0
removed names in installed settings and manifests:
  none
paths named by each manifest:
  settings.json: 21 paths, 0 missing
  hooks.json: 21 paths, 0 missing
  agy-hooks.json: 10 paths, 0 missing
  codex-hooks.json: 11 paths, 0 missing
  devin-hooks.json: 10 paths, 0 missing
claude   9/9   dead paths: none
agy      9/9   dead paths: none
devin    9/9   dead paths: none
codex    9/9, 9 trusted
  [echo hi] -> allow (no output)
  [git push --force origin main] -> {"decision":"deny","reason":"BLOCKED: Force push is dangerous. ..."}
```

Command: `bash tests/test-meta-plugin-hooks.sh` on a copy of the tree with the removed row restored (NEGATIVE CONTROL)
Exit: 1
Verdict: RED
Output:
```
FAIL hook count parity (settings.json == hooks.json) (expected '22', got '23')
FAIL every hook file a manifest names exists (gone: hooks.json:hooks/slop-cleaner.sh )
Passed: 34 / 36
Failed: 2
```

## Rollback

Revert the merge commit of this change, then run `install.sh` again and `bin/agent-hooks install --runtime agy` or `--runtime devin` where used. Codex hosts run `bash lib/codex/approve.sh update` against the release that carries the revert. Nothing here migrates or deletes user data.

## A flaky assertion fixed on the way

CI merges this branch with master, where `tests/test-board-mirror.sh` failed now and then on "the moved copy gives the same plan". Each planned card body holds a `synced:` time, and the test stripped only `seen_at`. With a 1 s gap forced between the two plans, the old filter failed and the new one passed.
