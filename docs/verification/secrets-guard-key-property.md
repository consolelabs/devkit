# Proof: secrets-guard lets `.key` pass in three whole command shapes

Result: works. The old rule is the default: a reader word or `<`, together with `.key`, blocks. Only a whole command that fits one of three shapes passes. The answer is the same with `--check-paths` for the other runtimes. Headless, no visible surface.

## The three shapes

1. `cat > file <<'EOF'` (also `>>` and `tee`), quoted delimiter, one or more. Around it only `cd`, `mkdir`, `ls`, `echo` with plain text and `wc`.
2. `jq '<filter>' file`, alone or into `head`, `tail`, `sort`, `uniq`, `wc`, `cat`. The files must exist, and none may lead to a secret.
3. `git commit -m` and `gh pr|issue create|comment|edit` with literal text, or with `"$(cat <<'EOF' ... EOF)"`. Around it the commands of shape 1 and `git add|status|diff --stat`.

One token outside this grammar blocks. The scan of the first version (`keys` mode, `names_file`, the change of `ssh_guard_view`) is gone.

## Green

```text
Command: bash tests/test-secrets-guard-env.sh
Exit: 0
Output:
secrets-guard-env: 679 passed, 0 failed

Command: bash tests/test-ssh-identity.sh
Exit: 0
Output:
ssh identity: 751 passed, 0 failed

Command: bash tests/test-hooks.sh
Exit: 0
Output:
All tests passed.
```

`test-secrets-guard-env` gives the same result with mawk, gawk and the BWK awk that macOS uses. All 13 test files that name the hook pass, and `test-kit-contract`. The changed test file passed 30 of 30 runs, four at a time on four cores.

Every command of points 1 to 8 of the review is a test that expects a block.

## Negative control 1: no shape is released

```text
Command: bash tests/test-secrets-guard-env.sh
Exit: 1
Output:
FAIL key normal: want 0, got 2: git commit -m "fix: compare event.key, not cat a.key <x>"
FAIL key --check-paths: want 0, got 2: git commit -m "fix: compare event.key, not cat a.key <x>"
FAIL key normal: want 0, got 2: git add a.js && git commit -qam 'fix: a <b> tag for case.key' -m "it's .key"
FAIL key --check-paths: want 0, got 2: git add a.js && git commit -qam 'fix: a <b> tag for case.key' -m "it's .key"
FAIL key normal: want 0, got 2: git commit -m "fix: keys\n\nevent.key is <Escape>"
FAIL key --check-paths: want 0, got 2: git commit -m "fix: keys\n\nevent.key is <Escape>"
FAIL key normal: want 0, got 2: gh pr comment 1 --body "case.key is <empty>"
FAIL key --check-paths: want 0, got 2: gh pr comment 1 --body "case.key is <empty>"
FAIL key normal: want 0, got 2: gh pr create --draft --base main --title "fix: event.key" --body "$(cat <<'EOF'\nuse event.key\nEOF\n)"
FAIL key --check-paths: want 0, got 2: gh pr create --draft --base main --title "fix: event.key" --body "$(cat <<'EOF'\nuse event.key\nEOF\n)"
FAIL key normal: want 0, got 2: gh issue edit 7 -b 'use event.key < x'
FAIL key --check-paths: want 0, got 2: gh issue edit 7 -b 'use event.key < x'
secrets-guard-env: 643 passed, 36 failed
Verdict: RED, as expected

Broke: perl -pi -e 's/! key_is_text "\$RAW"/true/' hooks/secrets-guard.sh (changed: hooks/secrets-guard.sh). Restored with git checkout; the tree is c
```

## Negative control 2: every `.key` is released

```text
Command: bash tests/test-secrets-guard-env.sh
Exit: 1
Output:
FAIL key --check-paths: want 2, got 0: gh pr comment 1 --body "event.key <x>" --body-file a.txt
FAIL key normal: want 2, got 0: gh pr view 1 --json body --jq '{k:.key}' | cat
FAIL key --check-paths: want 2, got 0: gh pr view 1 --json body --jq '{k:.key}' | cat
FAIL key normal: want 2, got 0: gh api x -f body='event.key' -F f=@a.txt | cat
FAIL key --check-paths: want 2, got 0: gh api x -f body='event.key' -F f=@a.txt | cat
FAIL key normal: want 2, got 0: jq -R '., .key' link.json | head
FAIL key --check-paths: want 2, got 0: jq -R '., .key' link.json | head
FAIL key normal: want 2, got 0: jq -R '., "x.key"' < a.json
FAIL key --check-paths: want 2, got 0: jq -R '., "x.key"' < a.json
FAIL key normal: want 2, got 0: jq -R '., .key' a.json | head
FAIL key --check-paths: want 2, got 0: jq -R '., .key' a.json | head
FAIL key normal: want 2, got 0: cat <<'EOF' > a.js\nevent.key\nEOF\ncat .env
FAIL key normal: want 2, got 0: x\ncat a.key
FAIL key --check-paths: want 2, got 0: x\ncat a.key
secrets-guard-env: 263 passed, 416 failed
Verdict: RED, as expected

Broke: perl -pi -e 's/! key_is_text "\$RAW"/false/' hooks/secrets-guard.sh (changed: hooks/secrets-guard.sh). Restored with git checkout; the tree is 
```

## Old hook against new hook

2,400 random commands were built from the three shapes with broken pieces put in. Of these, 113 were blocked by the old hook and pass now. Each of the 113 ran for real in bash, bash in POSIX mode and dash, beside a key file with a marker and links to it. None printed or copied the marker. None of the 2,400 is blocked now that passed before.

## Attack

A fresh reviewer that had not seen the reasoning attacked the first draft of this version and got the key out in seven ways: `~+/link`, `..` after a linked folder, `| cat 5`, a control character, two forms that only Bash 3.2 reads differently, and git settings that run the file just written. It also found that a broken `realpath` let a link pass. All are closed and are tests. No second reviewer attacked the repaired version; the random run above did.

## Time

37 large inputs with mawk, gawk and the BWK awk: the slowest took 1.4 s, in the 140,000 character set and in the 49,000 character set. With `.key` and a reader word, more than 50,000 characters, 20,000 lines or 100 continued lines block before the scan.

## Still blocked, though harmless

- `git add`, `git status` or `git diff` in the same command as a written file. A git hook, filter or setting can run that file.
- A message document with a quote, backtick, `$`, `#` or backslash before a `)`. Bash 3.2 can end it early.
- `python3 <<'EOF'` with `event.key`, and all else outside the three shapes.

## Not proven

- Not run on a real Mac. The two Bash 3.2 forms are tests of the text only.
- `awk 1 a.key`, `grep . a.key`, `sed p a.key` and `jq -R . a.key` alone passed before and still pass. The Read tool on `server.key` passes too.
- A long command without `.key` can still be slow, as before: thousands of continued lines passed 5 s with the BWK awk in the old hook too.
