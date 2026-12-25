# A shell command that prints a .env file, and a stale .pyc in the negative control

Headless hook and tool change, no visible surface. All commands in the hook tests are strings; nothing runs them, and no real secret is involved.

## 1. secrets-guard: printing a .env file in Claude Code

`hooks/hooks.json` and `settings.json` run `secrets-guard.sh` without `--check-paths`, so `cat .env` was let through on both install paths. Passing the flag as it is would also block `git add .env`, `cp .env.example .env`, `source .env` and commit messages. Without the flag the hook now runs the same path test, but only on the files that a command prints. The adapters of the other agents keep the check of every word.

The suite reads the wired command lines from both files and runs each case through them. The control puts the hook of a1ccbff back.

```text
## Negative control (negctl)
Command: bash tests/test-secrets-guard-env.sh
Exit: 0 (green before mutation)
Output:
  secrets-guard-env: 156 passed, 0 failed

Mutation: git show a1ccbff:hooks/secrets-guard.sh > hooks/secrets-guard.sh
Changed: hooks/secrets-guard.sh
Exit: 1 (under mutation, RED expected)
Output:
  FAIL settings.json: want 2, got 0: diff .env.example .env
  FAIL hooks/hooks.json: want 2, got 0: echo ok # don't stop here\ncat .env
  FAIL settings.json: want 2, got 0: echo ok # don't stop here\ncat .env
  FAIL hooks/hooks.json: want 2, got 0: cat \\n  .env
  FAIL settings.json: want 2, got 0: cat \\n  .env
  FAIL hooks/hooks.json: want 2, got 0: cat > out <<EOF\nit's text\nEOF\ncat .env
  FAIL settings.json: want 2, got 0: cat > out <<EOF\nit's text\nEOF\ncat .env
  FAIL hooks/hooks.json: want 2, got 0: bash <<'EOF'\ncat .env\nEOF
  FAIL settings.json: want 2, got 0: bash <<'EOF'\ncat .env\nEOF
  secrets-guard-env: 74 passed, 82 failed

Restore: git checkout HEAD -- hooks/secrets-guard.sh
Exit: 0 (green after restore)
Verdict: PASS
```

The suite and 47 more commands gave the same result with mawk, gawk, busybox awk and the BWK awk that macOS uses.

### Time per command

Median of 60 runs each, old and new hook in turn, on the cloud container (Linux, mawk).

```text
git status                   before   16.2 ms   after   16.6 ms
npm test                     before   15.6 ms   after   15.7 ms
grep one file                before   14.4 ms   after   23.4 ms
cat | head                   before   17.0 ms   after   26.2 ms
commit heredoc 60 lines      before   18.5 ms   after   23.8 ms
python heredoc 2000 lines    before   30.9 ms   after   40.9 ms
```

## 2. negctl: a stale .pyc in Python repos

A throwaway repo, `python3 check.py`, and a mutation of the same length in the same second, three times through `bin/gate proof-ledger negctl`: on a1ccbff each run said `Verdict: FAIL: test stayed green under the mutation (the check is vacuous)`. With the change each run says `Verdict: PASS`. In the suite, cases 58 to 60 force the same second, so they do not hang on the clock. They also drop `PYTHONDONTWRITEBYTECODE`, so the new modification times carry them alone.

```text
## Negative control (negctl)
Command: bash tests/test-proof-negctl.sh
Exit: 0 (green before mutation)
Output:
    ok: setpgid warning filtered, the three real error lines kept, serial-equal blocks, no copies left
  [58] python: a same-size mutation in the same second as the green run is seen
    ok: stale .pyc not used for the mutation
  [59] python: the same with a __pycache__ from an earlier run, which stays on disk
    ok: earlier cache not used, not deleted
  [60] python: a restore in the same second as the mutated run is seen
    ok: stale .pyc not used after the restore
  [61] python: the runs write no .pyc of their own
    ok: no __pycache__ left behind
  test-proof-negctl: all 62 passed

Mutation: git show a1ccbff:lib/gate/negctl.sh > lib/gate/negctl.sh
Changed: lib/gate/negctl.sh
Exit: 1 (under mutation, RED expected)
Output:
        assert add(2, 2) == 4
               ^^^^^^^^^^^^^^
    AssertionError
  
  Restore: git checkout HEAD -- calc.py
  Exit: 1 (green after restore)
  Verdict: FAIL: test not green after restore
  [61] python: the runs write no .pyc of their own
    ok: no __pycache__ left behind
  test-proof-negctl: 59 passed, 3 FAILED

Restore: git checkout HEAD -- lib/gate/negctl.sh
Exit: 0 (green after restore)
Verdict: PASS
```

A control on a `.py` file can wait up to one second for the clock at the mutation and at each of the two restores. Other files do not wait.

## Not proven

- The shell check reads command text and is best effort. A copy of the file, a recursive search, `git show`, a script, or a program that opens the file itself gets through.
- `scripts/negative-control.sh` has the same `.pyc` fault (3 of 3 runs wrong). It comes from the repokit template, so it is not changed here.
- No run on macOS or Bash 3.2.
