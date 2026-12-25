# A quoted pattern that hid a .env read, large input in the hook, and a refused Codex install

Headless hook and tool change, no visible surface. All commands in the hook tests are strings; nothing runs them, and no real secret is involved.

## 1 and 2. secrets-guard

- `ssh_guard_view` dropped a quoted search pattern when the command held `id_`, `.key`, `.pem` or `.ssh`, and the file after it was taken for the pattern. An empty word now stays in its place.
- A long list of paths goes through one `grep` and one `realpath`. A line is cut into tokens once instead of character by character. A line over 4,096 characters that names a key skips the view, so nothing in it is exempt. Without `--check-paths`, characters after the first 1,000,000 are not checked.

The negative control puts the hook of 09cd2ebe back.

```text
Command: bash tests/test-secrets-guard-env.sh
Exit: 1
Output:
FAIL settings.json: want 2, got 0: grep 'id_token' .env
FAIL hooks/hooks.json: want 2, got 0: grep 'aws.key' .env.production
FAIL settings.json: want 2, got 0: grep 'aws.key' .env.production
FAIL hooks/hooks.json: want 2, got 0: grep -n "my.pem" .env
FAIL settings.json: want 2, got 0: grep -n "my.pem" .env
FAIL hooks/hooks.json: want 2, got 0: rg 'user_id_' app/.env
FAIL settings.json: want 2, got 0: rg 'user_id_' app/.env
FAIL hooks/hooks.json: want 2, got 0: cat ~/link/../.en*
FAIL settings.json: want 2, got 0: cat ~/link/../.en*
FAIL hooks/hooks.json: want 2, got 0: cat $HOME/link/../.en*
FAIL settings.json: want 2, got 0: cat $HOME/link/../.en*
FAIL 400 matches: realpath started 1600 times in 4 runs
FAIL 100 KB line: two runs took 36 s
FAIL 100 KB line, .env last: two runs took 36 s
secrets-guard-env: 188 passed, 15 failed
Verdict: RED, as expected

Broke: git show 09cd2ebe:hooks/secrets-guard.sh > hooks/secrets-guard.sh (changed: hooks/secrets-guard.sh). Restored with git checkout; the tree is clean and the test is green again (exit 0).
```

Green: `secrets-guard-env: 203 passed, 0 failed`, also with Bash 3.2.57 on Linux.

### A pattern with ../ behind a linked folder

A review found that ea13f918 let `cat link/../.env*` through, which master blocks: the hook resolved `..` in the text before it looked for files, while the shell follows the link first. The hook now looks with the pattern as the shell sees it, only `~` and `$HOME` are filled in. The second control puts the hook of ea13f918 back.

```text
Command: bash tests/test-secrets-guard-env.sh
Exit: 1
Output:
FAIL hooks/hooks.json: want 2, got 0: cat link/../.env*
FAIL settings.json: want 2, got 0: cat link/../.env*
FAIL hooks/hooks.json: want 2, got 0: cd link && cat ../.env*
FAIL settings.json: want 2, got 0: cd link && cat ../.env*
FAIL hooks/hooks.json: want 2, got 0: cat ~/link/../.en*
FAIL settings.json: want 2, got 0: cat ~/link/../.en*
FAIL hooks/hooks.json: want 2, got 0: cat $HOME/link/../.en*
FAIL settings.json: want 2, got 0: cat $HOME/link/../.en*
FAIL hooks/hooks.json: want 2, got 0: cat ../.env*
FAIL settings.json: want 2, got 0: cat ../.env*
secrets-guard-env: 193 passed, 10 failed
Verdict: RED, as expected

Broke: git show ea13f918:hooks/secrets-guard.sh > hooks/secrets-guard.sh (changed: hooks/secrets-guard.sh). Restored with git checkout; the tree is clean and the test is green again (exit 0).
```

### Time per command

Median of 11 runs each, one run where it took over a second, on the cloud container (Linux). `original-awk` is the BWK awk that macOS uses.

```text
mawk
  git status             before         20 ms   after    18 ms
  grep one file          before         27 ms   after    25 ms
  cat | head             before         28 ms   after    26 ms
  glob, 3,000 files      before      10091 ms   after   164 ms
  glob with ../, 3,000   before      10805 ms   after   183 ms
  glob, 1,000 links      before       3578 ms   after    75 ms
  100 KB line, words     before over 12000 ms   after   318 ms
  100 KB line, quoted    before        228 ms   after    76 ms
original-awk
  git status             before         19 ms   after    18 ms
  grep one file          before         27 ms   after    26 ms
  cat | head             before         28 ms   after    30 ms
  glob, 3,000 files      before       9994 ms   after   152 ms
  glob with ../, 3,000   before      10228 ms   after   191 ms
  glob, 1,000 links      before       3469 ms   after    73 ms
  100 KB line, words     before over 12000 ms   after   374 ms
  100 KB line, quoted    before over 12000 ms   after   153 ms
```

The container was slower in this run than in the first one, where the 100 KB line of words took 258 and 284 ms. Run in turn with ea13f918, both hooks need the same time for it (314 and 313 ms).

A 1 MB line of different words takes about 2 to 3 seconds with mawk, gawk and the BWK awk, and about 5 seconds with busybox awk.

### Same decisions as before

Old hook against new, each command with and without `--check-paths`, and once more with the path for long lists forced on. The first set is 294 commands from the test suites and 700 made at random. The second is 900 random patterns with linked folders, `..`, `~` and `$HOME`, run from a plain and from a linked folder. The second set was missing before the review.

```text
blocked before, allowed now:         0 in both sets
with --check-paths:                  0 differences in both sets
without --check-paths, first set:    only the new blocked cases of point 1
without --check-paths, second set:   68 differences (34 results, each counted for both ways through the list)
```

All differences of the second set are patterns after `~` or `$HOME`, such as `cat ~/link/.en*`. They print a secret file; master let them through and they are blocked now. A run of 350 such commands on Bash 3.2.57 shows the same kind only.

Long lines are the other change, in both modes, and no random command was long enough to show it. A line over 4,096 characters loses the exemptions, so these go from allowed to blocked, checked one by one:

- `ssh -i ~/.ssh/id_rsa host <long command>` and a long `scp -i` line
- `rg 'id_rsa' src | head; echo <long text>`
- `curl -d '<long JSON>' <url> | jq '.key' | head`

The new and the old word splitter gave the same files for 2,500 random inputs with mawk, gawk, busybox awk and the BWK awk.

## 3. Codex: approve.sh update refused its own fresh install

Reproduced with the real `codex` CLI 0.180.0 in an empty home, before the change:

```text
$ approve.sh update master
approve: Codex is pinned to devkit 09cd2ebe
approve:   not git data: .git/branches
approve:   not git data: .git/hooks
approve:   differs from git: .codex-plugin/migrated-command-skills/source-command-test-write/SKILL.md
approve: look at those files first; codex plugin add kit@devkit installs a clean copy
approve: REFUSED: installed files do not match consolelabs/devkit at 09cd2ebe
```

Two causes. Codex makes a skill file from `commands/test-write.md` inside the plugin folder. Its clone also keeps git's template files (`hooks/*.sample`, an empty `branches`). Codex 0.177.3 fails the same way today, so this is not new in 0.180.0.

`bundle.py` now builds the skill from the command file in git and accepts it only when the bytes are equal. Under `.git/hooks` it accepts only regular `*.sample` files, which git never runs, and `.git/branches` must be empty. After the change:

```text
codex-cli 0.180.0
Added marketplace `devkit` from https://github.com/consolelabs/devkit.git.
Installed marketplace root: $CODEX_HOME/.tmp/marketplaces/devkit
Added plugin `kit` from marketplace `devkit`.
Installed plugin root: $CODEX_HOME/plugins/cache/devkit/kit/2.4.0
$ approve.sh update master
approve: Codex is pinned to devkit 09cd2ebe
approve: saved Git metadata in $CODEX_HOME/.devkit-git-09cd2ebe7d1701ac8744263ed76aeab3d2129136.EdICdG/.git
approve: 2530 files match consolelabs/devkit at 09cd2ebe; hooks: 9 untrusted
approve: 9 kit@devkit hooks approved; restart any open Codex session
exit 0
$ approve.sh check
approve: 2530 files match consolelabs/devkit at 09cd2ebe; hooks: 9 trusted
exit 0
$ approve.sh, after a line was added to the skill
approve:   differs from git: .codex-plugin/migrated-command-skills/source-command-test-write/SKILL.md
approve: look at those files first; codex plugin add kit@devkit installs a clean copy
approve: REFUSED: installed files do not match consolelabs/devkit at 09cd2ebe
exit 1
```

0.177.3 gives the same exit codes.

The negative control puts `bundle.py` of 09cd2ebe back.

```text
Command: bash tests/test-codex-approve.sh
Exit: 1
Output:
  ok   update to an unmerged commit: says why
  ok   update to an unmerged commit: nothing written
  ok   update to 10 hooks: refused
  ok   update to 10 hooks: says why
  ok   update to 10 hooks: nothing written
  ok   a failed install puts the old pin back
  ok   a failed install approves nothing
usage and manifest
  ok   unknown argument
  ok   too many arguments
  ok   help
  ok   help shows update
  ok   HOOK_COUNT matches hooks/codex-hooks.json

test-codex-approve: 109 passed, 18 failed
Verdict: RED, as expected

Broke: git show 09cd2ebe:lib/codex/bundle.py > lib/codex/bundle.py (changed: lib/codex/bundle.py). Restored with git checkout; the tree is clean and the test is green again (exit 0).
```

Green: `test-codex-approve: 134 passed, 0 failed`

## On a Mac

macOS 27 with the system `/bin/bash` 3.2.57, awk, xargs and realpath, on 25 December 2026. `test-entry` (85 passed) and `test-codex-approve` (134 passed) are green there too. The hook of master needs minutes on this suite, so the control uses the hook of the first round.

```text
## Negative control (negctl)
Command: bash tests/test-secrets-guard-env.sh
Exit: 0 (green before mutation)
Output:
  secrets-guard-env: 203 passed, 0 failed

Mutation: git show ea13f918:hooks/secrets-guard.sh > hooks/secrets-guard.sh
Changed: hooks/secrets-guard.sh
Exit: 1 (under mutation, RED expected)
Output:
  FAIL settings.json: want 2, got 0: cat link/../.env*
  FAIL hooks/hooks.json: want 2, got 0: cd link && cat ../.env*
  FAIL settings.json: want 2, got 0: cd link && cat ../.env*
  FAIL hooks/hooks.json: want 2, got 0: cat ~/link/../.en*
  FAIL settings.json: want 2, got 0: cat ~/link/../.en*
  FAIL hooks/hooks.json: want 2, got 0: cat $HOME/link/../.en*
  FAIL settings.json: want 2, got 0: cat $HOME/link/../.en*
  FAIL hooks/hooks.json: want 2, got 0: cat ../.env*
  FAIL settings.json: want 2, got 0: cat ../.env*
  secrets-guard-env: 193 passed, 10 failed

Restore: git checkout HEAD -- hooks/secrets-guard.sh
Exit: 0 (green after restore)
Verdict: PASS
```

## Not proven

- The time per command was measured on Linux only.
- Why Codex makes a skill from `test-write` and not from the other commands is not known. Another command would be accepted only if its skill has the same shape; otherwise the install is refused, as before.
