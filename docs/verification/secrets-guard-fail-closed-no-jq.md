# Secrets guard fail-closed when jq is missing or unusable

Headless hook change, no visible surface.

`hooks/secrets-guard.sh` previously exited `0` when `jq` was missing, and its first `command -v jq` guard still exited `0` for a non-executable `jq` (`chmod 644`) or broken `jq` shim (e.g. exit `3`) on `PATH`. It now probes runnable `jq` with `if ! jq -n true </dev/null >/dev/null 2>&1; then` and fails closed (exit `2`, valid single-line `{"decision":"block","reason":"secrets-guard: jq is missing or unusable..."}` JSON on stdout, matching diagnostic on stderr, and `| BLOCKED | PreToolUse | jq missing` logged safely) before reading stdin. All tests use synthetic payloads and isolated temporary directories.

## Negative control

### 1. Pre-fix `origin/master` (`34e56ecc`) missing-`jq` control

```text
Command: NC_DIR="$(mktemp -d "${TMPDIR:-/tmp}/kit-nc.XXXXXX")" && git show origin/master:hooks/secrets-guard.sh > "$NC_DIR/secrets-guard.sh" && chmod +x "$NC_DIR/secrets-guard.sh" && SECRETS_GUARD_BIN="$NC_DIR/secrets-guard.sh" bash tests/test-secrets-guard-no-jq.sh
Exit: 1
Output:
=== 1. Restricted PATH without jq or python3 (fail-closed) ===
  FAIL  no-jq Read ~/.ssh/id_rsa (expected exit 2, got 0)
  FAIL  no-jq Read /proj/.env (expected exit 2, got 0)
  FAIL  no-jq Edit /proj/secrets.pem (expected exit 2, got 0)
  FAIL  no-jq Bash cat ~/.ssh/id_rsa (expected exit 2, got 0)
  FAIL  no-jq Bash with synthetic credential fixtures (expected exit 2, got 0)
  FAIL  no-jq benign Read /proj/src/main.go (expected exit 2, got 0)
  FAIL  no-jq benign Bash ls -la (expected exit 2, got 0)
=== 2. Empty PATH without jq, python3, cat, mkdir, or date (fail-closed) ===
  FAIL  empty-PATH Read ~/.ssh/id_rsa (expected exit 2, got 0)
  FAIL  empty-PATH benign Bash ls -la (expected exit 2, got 0)
=== 3. Normal PATH with jq present (regression check) ===
  PASS  jq-present blocks Read ~/.ssh/id_rsa (exit 2 + valid block JSON)
  PASS  jq-present allows malformed JSON (exit 0)
secrets-guard-no-jq: 11 passed, 28 failed
Verdict: RED, as expected
```

### 2. Pre-fix `1b74ed7f` (`command -v jq`) non-executable and broken `jq` control

Tested against `1b74ed7f:hooks/secrets-guard.sh` on both `/opt/homebrew/bin/bash` (5.3.20) and `/bin/bash` (3.2.57):

```text
Command: NC_DIR="$(mktemp -d "${TMPDIR:-/tmp}/kit-nc.XXXXXX")" && git show 1b74ed7f:hooks/secrets-guard.sh > "$NC_DIR/secrets-guard.sh" && chmod +x "$NC_DIR/secrets-guard.sh" && SECRETS_GUARD_BIN="$NC_DIR/secrets-guard.sh" /opt/homebrew/bin/bash tests/test-secrets-guard-no-jq.sh && SECRETS_GUARD_BIN="$NC_DIR/secrets-guard.sh" /bin/bash tests/test-secrets-guard-no-jq.sh
Exit: 1
Output:
=== NEGATIVE CONTROL 1b74ed7f (bash 5.3) ===
=== 2b. Non-executable and broken jq on PATH (fail-closed) ===
  FAIL  noexec-jq (chmod 644) Read ~/.ssh/id_rsa (expected exit 2, got 0)
  FAIL  noexec-jq (chmod 644) Read ~/.ssh/id_rsa (missing or invalid block JSON on stdout: )
  FAIL  noexec-jq (chmod 644) Read ~/.ssh/id_rsa (missing diagnostic on stderr: )
  FAIL  broken-jq (exit 3) Read ~/.ssh/id_rsa (expected exit 2, got 0)
  FAIL  broken-jq (exit 3) Read ~/.ssh/id_rsa (missing or invalid block JSON on stdout: )
  FAIL  broken-jq (exit 3) Read ~/.ssh/id_rsa (missing diagnostic on stderr: )
secrets-guard-no-jq: 41 passed, 6 failed
NC_1B74_BASH5_EXIT=1
=== NEGATIVE CONTROL 1b74ed7f (bash 3.2) ===
  FAIL  noexec-jq (chmod 644) Read ~/.ssh/id_rsa (expected exit 2, got 0)
  FAIL  broken-jq (exit 3) Read ~/.ssh/id_rsa (expected exit 2, got 0)
secrets-guard-no-jq: 41 passed, 6 failed
NC_1B74_BASH3_EXIT=1
Verdict: RED, as expected
```

## Green run

```text
Command: /opt/homebrew/bin/bash tests/test-secrets-guard-no-jq.sh && /bin/bash tests/test-secrets-guard-no-jq.sh
Exit: 0
Output:
GNU bash, version 5.3.20(1)-release (aarch64-apple-darwin27.0.0)
secrets-guard-no-jq: 47 passed, 0 failed
GNU bash, version 3.2.57(1)-release (arm64-apple-darwin26)
secrets-guard-no-jq: 47 passed, 0 failed

Command: /opt/homebrew/bin/bash tests/test-hooks.sh && /opt/homebrew/bin/bash tests/test-ssh-identity.sh
Exit: 0
Output:
Passed: 843 / 843 (test-hooks.sh)
ssh identity: 751 passed, 0 failed (test-ssh-identity.sh)

Command: bash tests/test-codex-hooks.sh && bash tests/test-codex-manifest.sh
Exit: 0
Output:
117 passed, 0 failed (test-codex-hooks.sh)
Results: 8 passed, 0 failed (test-codex-manifest.sh)

Command: bash tests/test-mktemp-template-guard.sh && bash tests/test-pipefail-sigpipe-lint.sh && bash tests/test-locale-temp-env-lint.sh && bash tests/test-bash32-parse.sh && bash tests/test-mktemp-cleanup.sh && bash tests/test-suppression-creep.sh && bash tests/test-operator-pin.sh && bash scripts/sync-generated.sh --check && bash lib/codex/repin.sh check && shellcheck -S warning hooks/secrets-guard.sh tests/test-secrets-guard-no-jq.sh
Exit: 0
Output:
test-mktemp-template-guard: 11 passed, 0 failed
test-pipefail-sigpipe-lint.sh: 6 passed, 0 failed
test-locale-temp-env-lint.sh: 5 passed, 0 failed
test-bash32-parse: PASS under /bin/bash (3.2) (281 shipped shell files parsed; wrap session and report-lint runtime verified)
test-mktemp-cleanup: PASS: 267 shell files scanned, 251 mktemp sites, 32 baselined, 0 new unguarded
test-suppression-creep.sh: 5 passed, 0 failed
operator-pin: 4 passed, 0 failed
sync-generated: all generated files are in sync
repin: all pins fresh in hooks/codex-hooks.json
shellcheck -S warning: clean (exit 0)
Verdict: PASS
```

## Rollback

Revert the commits on this branch to restore the previous `hooks/secrets-guard.sh` and `hooks/codex-hooks.json` trust pin together.
