# Proof: the block for `.key` says the way through

Result: works. What `secrets-guard` blocks and what passes is the same as on `master`. When `.key` is the only secret pattern in a blocked command, the reason has one more sentence: write that text with the Write tool, or use `.["key"]` in a jq filter. The same with `--check-paths`. Headless, no visible surface.

Two earlier versions released commands in which `.key` is text. They are gone: they added much code to a security control and helped too few real commands.

## Green

```text
Command: bash tests/test-secrets-guard-env.sh
Exit: 0
Output:
secrets-guard-env: 501 passed, 0 failed

Command: bash tests/test-ssh-identity.sh
Exit: 0
Output:
ssh identity: 751 passed, 0 failed
```

The first gives the same result with mawk, gawk and the BWK awk. All 13 test files that name the hook exit 0, and `test-kit-contract`. The changed test file passed 30 of 30 repeat runs, four at a time.

## Same answer as `master`

1,214 commands (the case lists of the test file and 1,000 random ones), each with and without `--check-paths`: 2,428 answers, 1,709 of them blocks, 1,094 with the hint. Exit code and output are the same as with the hook of `master` in all of them, apart from the hint sentence.

## Negative control: the hint line removed

```text
Command: bash tests/test-secrets-guard-env.sh
Exit: 1
Output:
FAIL hint normal: want yes, got no (exit 2): jq '.items[] | .key' a.json | head
FAIL hint --check-paths: want yes, got no (exit 2): jq '.items[] | .key' a.json | head
FAIL hint normal: want yes, got no (exit 2): cat > a.js <<'EOF'
if (event.key) close(process.env.X)
EOF
FAIL hint --check-paths: want yes, got no (exit 2): cat > a.js <<'EOF'
if (event.key) close(process.env.X)
EOF
FAIL hint normal: want yes, got no (exit 2): cat a.key
FAIL hint --check-paths: want yes, got no (exit 2): cat a.key
secrets-guard-env: 495 passed, 6 failed
Verdict: RED, as expected

Broke: perl -pi -e 's/^ *HINT=. When.*$/        :/' hooks/secrets-guard.sh (changed: hooks/secrets-guard.sh). Restored with git checkout; the tree is clean and the test is green again (exit 0).
```

## Review

A fresh reviewer found that a first draft kept a copy of the command in a new variable. With a variable of that name already in the environment and a command over 128 KB, a block became a pass. The copy is gone, and the hint is worked out only after the block is decided. The same input blocks now. A command of 25 MB takes about 5 s in the old hook and in the new one, which is the limit of the hook.

## Limits

- The hint also stands under a real read such as `cat a.key`. It names no other way to read the file.
- A command that also names `.env`, `.pfx`, `.docker/config`, `.codex/` or a keychain gets no hint, though those are not in the pattern of this check. A call over 100,000 characters gets none either.
- Commands that read a key without a reader word (`awk 1 a.key`, `grep . a.key`) pass, as on `master`.
