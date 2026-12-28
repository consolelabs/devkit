# Verification: repokit sync leaves the agent files in git

`agent_files = "committed"` in `kit.toml` stops a plain `repokit sync` from taking `.cursor/rules/repokit.mdc` out of git. `secret-scan.sh` and `pr-shape.sh` know the key, so they also read `kit.toml` on a machine with no Repokit.

`.gitignore` stays as it is. Without the key, sync would add rules there that hide the agent folders. With it, sync leaves the file alone, and the rules of this repo already keep the right files in git.

This repo follows the signed stable channel of Repokit: `.repokit/run` starts at 0.24.0, and a later version can run with no commit here.

## Green run

```
Command: repokit sync --dry-run
Exit: 0
Output:
repokit sync (v0.24.0 -> v0.24.0): 0 files to change
Verdict: PASS
```

```
Command: bash scripts/secret-scan.sh, no Repokit and no network
Exit: 0
Output:
secret-scan: 2515 tracked files, no secret found
Verdict: PASS
```

## Negative control

Broke, one at a time: `kit.toml` without the key, and the scan with its old list of keys.

```
Command: repokit sync --dry-run, without agent_files
Exit: 0
Output:
  would update   .gitignore  (local agent folder ignore rules)
  would untrack  1 files in .cursor  (git rm --cached; keeps files on disk)
Verdict: RED, as expected
```

```
Command: bash scripts/secret-scan.sh with the old list, no Repokit and no network
Exit: 1
Output:
secret-scan: kit.toml is malformed (fix kit.toml and run again; put every repokit key under [repo], with no unknown key)
Verdict: RED, as expected
```

With the change both are green again. Verdict: PASS

## Not proven

`pr-shape.sh` got the same word in its list. No run here went red without it. The test suite runs in CI.
