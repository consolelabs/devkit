# Proof: secrets-guard counts `.key` only as the name of a file

Result: works. A `.key` property in code, a jq filter or a message passes. A command that prints or takes in a `*.key` file stays blocked, in Claude Code and with `--check-paths` for the other runtimes. Headless, no visible surface.

## How it decides

The first question is the old one: a reader word or `<`, and `.key` in the text. Only then the scan that already finds the files of `cat` and `grep` (`printed_files`) reads the role of each word that holds `.key`. The answer is "clear" only when each one is known data. Everything else blocks: an unknown role, open quotes, a failed scan, a text over 150,000 characters. So the new check can release a command, and cannot block one on `.key` that passed before.

A heredoc body that may run is read as commands. Only a body that goes to a code or prose file, or to python, node and similar, gets a lighter test for a file name.

One more fault was in the way. `ssh_guard_view` moved the body of `cat <<'EOF' > file` below the next command, so that command looked like a part of the document. The old loose `.key` match hid this. Without the fix, a document with `event.key` followed by `cat .env` would pass. The view keeps the order of lines now.

## Green

```text
Command: bash tests/test-secrets-guard-env.sh
Exit: 0
Output:
secrets-guard-env: 475 passed, 0 failed

Command: bash tests/test-ssh-identity.sh
Exit: 0
Output:
ssh identity: 751 passed, 0 failed
```

The same result with mawk, gawk and the BWK awk that macOS uses. All 13 test files that name the hook pass. The new test file passed 30 times in a row beside a busy computer.

## Negative control 1: the old rule put back

```text
Command: bash tests/test-secrets-guard-env.sh
Exit: 1
Output:
FAIL key normal: want 0, got 2: git log --oneline -S event.key | head -3
FAIL key --check-paths: want 0, got 2: git log --oneline -S event.key | head -3
FAIL key normal: want 0, got 2: cat > notes.md <<'EOF'\nBoth have the same `case.key`.\nEOF\nnpm run lint
FAIL key --check-paths: want 0, got 2: cat > notes.md <<'EOF'\nBoth have the same `case.key`.\nEOF\nnpm run lint
FAIL key normal: want 0, got 2: cat > a.js <<'EOF'\nconst k = event.key \\\nEOF
FAIL key --check-paths: want 0, got 2: cat > a.js <<'EOF'\nconst k = event.key \\\nEOF
FAIL key normal: want 0, got 2: kubectl get pods -o json | jq '.items[] | .key' | head
FAIL key --check-paths: want 0, got 2: kubectl get pods -o json | jq '.items[] | .key' | head
FAIL key normal: want 0, got 2: git add a.js\ngit commit -m "$(cat <<'EOF'\nfix: compare event.key\nEOF\n)"\ngit push
FAIL key --check-paths: want 0, got 2: git add a.js\ngit commit -m "$(cat <<'EOF'\nfix: compare event.key\nEOF\n)"\ngit push
FAIL key normal: want 0, got 2: git commit -m "fix: keys\n\nevent.key is <Escape>"
FAIL key --check-paths: want 0, got 2: git commit -m "fix: keys\n\nevent.key is <Escape>"
FAIL key normal: want 0, got 2: cat > a.js <<'EOF'\nif (event.key === "Escape") { close(item.key) }\nif (event.key === "Escape") { close(item.key) }\n
FAIL key --check-paths: want 0, got 2: cat > a.js <<'EOF'\nif (event.key === "Escape") { close(item.key) }\nif (event.key === "Escape") { close(item.k
secrets-guard-env: 407 passed, 68 failed
Verdict: RED, as expected

Broke: perl -pi -e 's/^.*keys\)" = clear.*$/        HIT=1/' hooks/secrets-guard.sh (changed: hooks/secrets-guard.sh). Restored with git checkout; the tree is clean and the test is green again (exit 0).
```

## Negative control 2: the new rule removed

```text
Command: bash tests/test-secrets-guard-env.sh
Exit: 1
Output:
FAIL key normal: want 2, got 0: kubectl get secret web -o yaml | grep "tls\.key" | awk '{print $2}' | base64 -d
FAIL key --check-paths: want 2, got 0: kubectl get secret web -o yaml | grep "tls\.key" | awk '{print $2}' | base64 -d
FAIL key normal: want 2, got 0: cat > .git/hooks/pre-commit <<'EOF'\ncat a.key\nEOF\ngit commit -m x
FAIL key --check-paths: want 2, got 0: cat > .git/hooks/pre-commit <<'EOF'\ncat a.key\nEOF\ngit commit -m x
FAIL key normal: want 2, got 0: diff <(cat a.key) b.txt
FAIL key --check-paths: want 2, got 0: diff <(cat a.key) b.txt
FAIL key normal: want 2, got 0: echo $((x<<y))\ncat a.key
FAIL key --check-paths: want 2, got 0: echo $((x<<y))\ncat a.key
FAIL key normal: want 2, got 0: cat a.key 'open
FAIL key --check-paths: want 2, got 0: cat a.key 'open
FAIL key normal: want 2, got 0: cat <<'EOF' > a.js\nif (event.key) {}\nEOF\ncat certs/a.key
FAIL key --check-paths: want 2, got 0: cat <<'EOF' > a.js\nif (event.key) {}\nEOF\ncat certs/a.key
FAIL key normal: want 2, got 0: cat > a.js <<'EOF'\nif (event.key === "Escape") { close(item.key) }\nif (event.key === "Escape") { close(item.key) }\n
FAIL key --check-paths: want 2, got 0: cat > a.js <<'EOF'\nif (event.key === "Escape") { close(item.key) }\nif (event.key === "Escape") { close(item.k
secrets-guard-env: 287 passed, 188 failed
Verdict: RED, as expected

Broke: perl -pi -e 's/^.*keys\)" = clear.*$/        :/' hooks/secrets-guard.sh (changed: hooks/secrets-guard.sh). Restored with git checkout; the tree is clean and the test is green again (exit 0).
```

## Attack

A fresh reviewer that had not seen the reasoning tried to break the first draft and did: it found scripts that are written and then run, `<<<` into python, names from `grep` piped to `tar`, `timeout 5 ./run.sh`, `case` inside `$( )` and `grep --regex=. a.key`. All are repaired, and at least one case of each kind is a test. After the repair:

```text
170 hand-written probes:                                  0 real reads released
700 random commands, run for real against a marker file:  0 printed the key where the old hook blocked
1,000 random commands, old hook against new:              0 blocked now that passed before
200 random commands with .env or a.pem and no .key:       0 released
```

## Full suite

Full suite once (430 suites, in the cloud container): 39 red. 37 are red on clean `master` in the same container too. `test-kit-contract` was a real catch in a test line of this change and is repaired. `test-wave-rolling` was red 3 times in the first 8 runs and then green 42 times on this branch, and never red in 32 runs on `master`. It does not use this hook: its case i2 sends TERM while a session starts. I read this as a race in that test, but it was not seen on `master`.

## Time

The slowest of 20 large inputs (up to 150,000 characters of quotes, documents, backticks and sed commands) took 0.8 s, on a busy container with mawk, gawk and the BWK awk. A 1 MB document blocks after 1.8 s. The limit of the hook is 5 s.

## Still blocked, though harmless

`node -e` and `python3 -c` with a property and a pipe, `yq '.key'`, `perl -pi -e`, a string such as `"user.key"` in code that runs in the same command, and `BODY=$(cat <<'EOF' ...)` with `.key` in it. The hook cannot tell these from a file name.

## Not proven

- Not run on a real Mac, only with its kind of awk.
- `awk 1 a.key`, `grep . a.key`, `sed p a.key` and `jq -R . a.key` alone passed before and still pass. The Read tool on `server.key` passes too. This change does not touch them.
- The check reads the text of a command. A name built from parts, or a script that an earlier command wrote, gets through as before.
