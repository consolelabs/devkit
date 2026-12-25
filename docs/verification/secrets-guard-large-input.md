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
FAIL hooks/hooks.json: want 2, got 0: grep 'id_token' .env
FAIL settings.json: want 2, got 0: grep 'id_token' .env
FAIL hooks/hooks.json: want 2, got 0: grep 'aws.key' .env.production
FAIL settings.json: want 2, got 0: grep 'aws.key' .env.production
FAIL hooks/hooks.json: want 2, got 0: grep -n "my.pem" .env
FAIL settings.json: want 2, got 0: grep -n "my.pem" .env
FAIL hooks/hooks.json: want 2, got 0: rg 'user_id_' app/.env
FAIL settings.json: want 2, got 0: rg 'user_id_' app/.env
FAIL 400 matches: realpath started 1600 times in 4 runs
FAIL 100 KB line: two runs took 31 s
FAIL 100 KB line, .env last: two runs took 21 s
secrets-guard-env: 180 passed, 11 failed
Verdict: RED, as expected

Broke: git show 09cd2ebe:hooks/secrets-guard.sh > hooks/secrets-guard.sh (changed: hooks/secrets-guard.sh). Restored with git checkout; the tree is clean and the test is green again (exit 0).
```

Green: `secrets-guard-env: 191 passed, 0 failed`

### Time per command

Median of 11 runs each, one run where it took over a second, on the cloud container (Linux). `original-awk` is the BWK awk that macOS uses.

```text
mawk
  git status             before         16 ms   after    15 ms
  grep one file          before         24 ms   after    24 ms
  cat | head             before         24 ms   after    25 ms
  glob, 3,000 files      before       8441 ms   after   130 ms
  glob with ../, 3,000   before       8565 ms   after   119 ms
  glob, 1,000 links      before       2886 ms   after    54 ms
  100 KB line, words     before over 12000 ms   after   258 ms
  100 KB line, quoted    before        192 ms   after    69 ms
original-awk
  git status             before         17 ms   after    18 ms
  grep one file          before         25 ms   after    26 ms
  cat | head             before         27 ms   after    28 ms
  glob, 3,000 files      before       8308 ms   after   122 ms
  glob with ../, 3,000   before       8530 ms   after   135 ms
  glob, 1,000 links      before       2942 ms   after    62 ms
  100 KB line, words     before over 12000 ms   after   284 ms
  100 KB line, quoted    before over 12000 ms   after   130 ms
```

A 1 MB line of different words takes about 2 to 3 seconds with mawk, gawk and the BWK awk, and about 5 seconds with busybox awk.

### Same decisions as before

Old hook against new, 995 commands: 295 from the test suites and 700 made at random from readers, paths, links, patterns and operators. Each ran with and without `--check-paths`, and once more with the path for long lists forced on.

```text
with --check-paths:     0 differences
without --check-paths:  4 differences, the 4 new blocked cases of point 1
Bash 3.2.57 (GNU source, Linux): the same result
```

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

## Not proven

- No run on macOS. The BWK awk and Bash 3.2.57 were run on Linux.
- Why Codex makes a skill from `test-write` and not from the other commands is not known. Another command would be accepted only if its skill has the same shape; otherwise the install is refused, as before.
