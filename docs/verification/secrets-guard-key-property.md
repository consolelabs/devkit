# Proof: the block for `.key` says the way through

Result: works. What `secrets-guard` blocks and what passes is the same as on `master`. When `.key` is the only secret pattern in a blocked command, the reason has one more sentence: write that text with the Write tool, or use `.["key"]` in a jq filter. The same with `--check-paths`. Headless, no visible surface.

Two earlier versions released commands in which `.key` is text. They are gone: they added much code to a security control and helped too few real commands.

## Green

```text
Command: bash tests/test-secrets-guard-env.sh
Exit: 0
Output:
secrets-guard-env: 495 passed, 0 failed

Command: bash tests/test-ssh-identity.sh
Exit: 0
Output:
ssh identity: 751 passed, 0 failed
```

The first gives the same result with mawk, gawk and the BWK awk. All 13 test files that name the hook exit 0, and `test-kit-contract`.

## Same answer as `master`

1,214 commands (the block cases of the test file and 1,000 random ones), each with and without `--check-paths`: 2,428 answers, 1,709 of them blocks, 1,094 with the hint. Exit code and output are the same as with the hook of `master` in all of them, apart from the hint sentence.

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
secrets-guard-env: 489 passed, 6 failed
Verdict: RED, as expected

Broke: perl -pi -e 's/^ *HINT=. When.*$/        :/' hooks/secrets-guard.sh (changed: hooks/secrets-guard.sh). Restored with git checkout; the tree is clean and the test is green again (exit 0).
```

## Limits

- The hint also stands under a real read such as `cat a.key`. It names no other way to read the file.
- A command that also names `.env`, `.pfx` or `.docker/config` gets no hint, though those are not in the pattern of this check.
- Commands that read a key without a reader word (`awk 1 a.key`, `grep . a.key`) pass, as on `master`.
