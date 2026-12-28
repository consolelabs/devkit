# Verification: Repokit 0.24.0 with short files, in part

The two CI files of Repokit call the shared actions in [consolelabs/releases](https://github.com/consolelabs/releases/tree/main/repokit), pinned to one commit. Four scripts that people start by hand are short files now: `negative-control.sh`, `negctl.sh`, `proof-index.sh` and `release-notes.sh`. They run the released Repokit 0.24.0 through `.repokit/run`, which holds one exact version and its checksums.

Everything that an agent session, a git hook or `check.sh` runs stays a full file, so it answers with no network. No file under `hooks/`, `lib/`, `bin/`, `policy/`, `commands/`, `agents/` or `skills/` changes.

## Green runs

```
Command: bash scripts/check.sh --static
Exit: 0
Output:
owners: 24 paths, all have a row
check-no-private-data: PASS (2505 tracked files, 0 leaks)
test-hard-rules-enforcers.sh: 5 passed, 0 failed
All meta tests passed.
check: all clear
Verdict: PASS
```

This run and the next table are from an earlier commit of this branch. After it only `kit.toml`, the lock and this page changed. The secret scan and the merge command ran again on the last `kit.toml`, with no network: green, and `bash scripts/pr-merge.sh`.

`master` and this branch ran side by side in fresh clones, with an empty home, no Repokit and no network. Exit codes and messages were compared. The hooks, the guard and the lessons are the same, byte for byte, in both.

| What ran | Runs | Result |
|---|---|---|
| 14 hooks of the plugin: 8 before a command (7 commands each), 6 at session start, prompt and stop, on `master` and on a branch | 126 | the same |
| The merge command that `wrap` reads from `kit.toml` | 2 | the same |
| `scripts/agent-guard.sh` as Claude Code, Codex and Gemini start it, 7 commands each | 42 | the same. The 14 calls as Gemini were all refused, because the test text had no event name |
| `scripts/agent-lessons.sh` for the three agents | 6 | the same |
| `.githooks/pre-commit`, on `master` and on a branch | 2 | the same |

The four short scripts gave the same exit codes as before in nine calls with network. In two of them the help text has other words.

## Negative control

Broke, one at a time: an owner row, and a machine with no Repokit and no network.

```
Command: bash scripts/check-owners.sh, with the row of scripts/check.sh taken out
Exit: 1
Output:
owners: FAIL
  no owner row: scripts/check.sh
Verdict: RED, as expected
```

```
Command: bash scripts/release-notes.sh Unreleased, no Repokit and no network
Exit: 2
Output:
repokit: no engine: 0.24.0 is not on this machine, and no copy with the right checksum could be downloaded.
repokit: stopped: nothing was checked. Fix: go online and run .repokit/run --or-stop version
Verdict: RED, as expected
```

After the restore all of them are green again. Verdict: PASS

## Not proven

- `pr-checks` always runs the file of `master`, so the short `repokit.yml` judges the first pull request after this one.
- The weekly run of `repokit-docs.yml` did not run with the shared action yet.
- The test suite did not run locally. CI runs it on the pull request.
- The whole `.githooks/pre-push` with no network did not run on the last commit. The steps of `check.sh` were green there, one by one, except the PR shape and `tests/test-meta.sh`, which ran with network.
- A plain `repokit sync` would still take `.cursor/rules/repokit.mdc` out of git, because that is its new default for a public repo. The setting that stops it, `agent_files = "committed"`, can come only after this change: the older Repokit that judges this pull request refuses it.
