# preview: a link to the pages of any branch

```text
Command: bash tests/test-preview.sh
Exit: 0
Output:
test-preview: 75 passed, 0 failed
Verdict: PASS
```

NEGATIVE CONTROL: each line was broken alone in a copy of the tree, and the same suite ran. All 23 went red, the last five in the second round (number of failed checks):

```text
Command: bash tests/test-preview.sh (once per broken line)
Exit: 1
Output:
fork ref 4, branch name 5, clean environment 2, page rule in the server 9, page rule in the command 4, hidden files 1,
link to outside 1, output folder 1, lock 2, swap in one step 1, failed build 2, commit check 1, two branches with one name 2,
listen address 1, service worker 1, lockfile line 1, copy and not a link 3, mark before --clean 1,
host of the link 1, host of the page 1, host of the server id 1, absolute link in the packages 1, ps without -ww 1
Verdict: RED, as expected
```

A real Vite app, pushed to a local remote, through the link, with `lib/ui-verify/run.mjs` and its Chromium:

```text
http://127.0.0.1:18450/_p/feat-new-start?to=/settings  (c7291b1, 1 s)
preview-identity matched playwright 1.65.1; counts PASS 1 FAIL 0 NO-CHECK 0; Exit: 0
```

The suite also passes with bash 3.2.57 on Linux (75 passed). The owner ran the 69 checks of the first round on macOS, with the APFS clone. Rollback: revert the commit; `preview --clean` first.
