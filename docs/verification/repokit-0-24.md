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

This run was one commit before the last change to `secret-scan.sh`. The scan ran again after it, on a machine with no Repokit and no network:

```
Command: bash scripts/secret-scan.sh
Exit: 0
Output:
secret-scan: 2515 tracked files, no secret found
Verdict: PASS
```

`master` and this branch, before its last two commits, ran side by side in fresh clones, with an empty home, no Repokit and no network. Exit codes and messages were compared. The files below did not change after that.

| What ran | Runs | Result |
|---|---|---|
| 14 hooks of the plugin: 8 before a command (7 commands each), 6 at session start, prompt and stop, on `master` and on a branch | 126 | the same |
| The merge command that `wrap` reads from `kit.toml` | 2 | the same |
| `scripts/agent-guard.sh` as Claude Code, Codex and Gemini start it, 7 commands each | 42 | the same |
| `scripts/agent-lessons.sh` for the three agents | 6 | the same |
| `.githooks/pre-commit`, on `master` and on a branch | 2 | the same |

The four short scripts gave the same exit codes as before in nine calls with network. In two of them the help text has other words.

## Negative control

Broke, one at a time: the key `agent_files` taken out of the list in `secret-scan.sh`, an owner row, and a machine with no Repokit and no network.

```
Command: bash scripts/secret-scan.sh, with the old list of settings
Exit: 1
Output:
secret-scan: kit.toml is malformed (fix kit.toml and run again; put every repokit key under [repo], with no unknown key)
Verdict: RED, as expected
```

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
- The test suite did not run on the machine of the author. CI runs it on the pull request.
- The whole `.githooks/pre-push` with no network did not run again after the repair of the secret scan. Its other steps were green there, one by one.
