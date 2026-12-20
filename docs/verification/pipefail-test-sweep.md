# Proof: test checks no longer read their value through a pipe

Under `set -o pipefail`, `grep -q` quits at its first match, the writer can die of SIGPIPE, and a match reads as a failure. 430 sites in 80 test scripts now use a here-string.

Left in the baseline: one site in a frozen fixture script and two inside a heredoc that a suite writes out as fixture text. The hook and script rows did not change.

One site is not a plain printf of one value and was converted by hand: a `printf ' %s '` membership test in the orchestrate-orca suite, now `<<<" $ONLY "`.

## Run

The 77 changed suites with a test count, on an untouched clone and then on the change, 3 at a time:

```
Command: bash tests/<suite>.sh, once per changed suite, before and after
Exit: 0
Output:
  76 suites green with identical counts
  test-front-door-advisory: before 20 passed, 1 failed (B3b, a timing cap under load); after 21 passed, 0 failed
  total checks run: 3744 before, 3744 after
Verdict: PASS
```

The 21 other suites that `bin/test-affected` picks for the changed helpers all exit 0.

```
Command: bash tests/test-pipefail-sigpipe-lint.sh
Exit: 0
Output:
  test-pipefail-sigpipe-lint.sh: 13 passed, 0 failed
Verdict: PASS
```

## Negative control

Three converted suites, each in a throwaway clone with the thing one check looks for broken. A converted check that passed on anything would stay green.

```
Command: bash tests/test-board-lint.sh, with the lint's id-format label renamed in lib/board/backlog.sh
Exit: 1
Output:
  FAIL non-id first cell missed: [line 5: id-shape: first cell is not an id: not-an-id]
  1 test(s) FAILED
Verdict: RED
```

```
Command: bash tests/test-board-registry-env.sh, with registry= renamed to reg= in board-mirror-cleanup.py
Exit: 1
Output:
  FAIL R5 falls back to the repo default
  test-board-registry-env: 1 FAILED, 12 passed
Verdict: RED
```

The third one covers a negated helper (`chk_not_has`):

```
Command: bash tests/test-board-promote.sh, with the judgment-free refusal switched off in lib/board/bin/add-backlog
Exit: 1
Output:
  FAIL refused: points at the intake door
  FAIL refused: board has no new row
  34 run, 27 passed, 7 failed
Verdict: RED
```
