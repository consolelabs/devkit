# Proof of done: codex-approve test mktemp guard form

Test-only fix, no visible surface. `tests/test-codex-approve.sh` line 11 assigned `T="$(mktemp -d ...)"` with no `|| exit 1`, which rule R3 of `tests/test-mktemp-template-guard.sh` rejects (an empty `T` would run the fixture in the current directory).

## Green run

Command: `bash tests/test-mktemp-template-guard.sh && bash tests/test-codex-approve.sh`
Exit: 0
Output:
```
=== 11 passed, 0 failed ===
test-codex-approve: 99 passed, 0 failed
```

## Negative control

Reverted line 11 to the old form and re-ran `bash tests/test-mktemp-template-guard.sh`: it fails, then restored the fix.
Output:
```
  FAIL violations:
R3 tests/test-codex-approve.sh:11: T="$(mktemp -d "${TMPDIR:-/tmp}/test-codex-approve.XXXXXX")"
=== 10 passed, 1 failed ===
```
Verdict: RED
