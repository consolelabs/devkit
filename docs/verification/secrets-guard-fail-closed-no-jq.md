# Secrets guard fail-closed when jq is missing

Headless hook change, no visible surface.

`hooks/secrets-guard.sh` previously exited `0` when `jq` was missing from `PATH`. It now fails closed (exit `2`, valid single-line `{"decision":"block","reason":"secrets-guard: jq is not installed..."}` JSON on stdout, matching diagnostic on stderr, and `| BLOCKED | PreToolUse | jq missing` logged cleanly without path or secret contents) before reading stdin. All tests use synthetic payloads and isolated temporary directories.

## Negative control

Isolated copy of pre-fix `origin/master:hooks/secrets-guard.sh` (`34e56ecc`) tested against `tests/test-secrets-guard-no-jq.sh`:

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

## Green run

```text
Command: /opt/homebrew/bin/bash tests/test-secrets-guard-no-jq.sh && /bin/bash tests/test-secrets-guard-no-jq.sh
Exit: 0
Output:
GNU bash, version 5.3.20(1)-release (aarch64-apple-darwin27.0.0)
secrets-guard-no-jq: 39 passed, 0 failed
GNU bash, version 3.2.57(1)-release (arm64-apple-darwin26)
secrets-guard-no-jq: 39 passed, 0 failed

Command: /opt/homebrew/bin/bash tests/test-hooks.sh && /bin/bash tests/test-hooks.sh
Exit: 0
Output:
Passed: 843 / 843 (bash 5.3)
Passed: 843 / 843 (bash 3.2)

Command: /opt/homebrew/bin/bash tests/test-ssh-identity.sh && /bin/bash tests/test-ssh-identity.sh
Exit: 0
Output:
ssh identity: 751 passed, 0 failed (bash 5.3)
ssh identity: 751 passed, 0 failed (bash 3.2)

Command: bash bin/test-affected --no-cache
Exit: 0
Output:
PASS tests/test-codex-approve.sh
PASS tests/test-codex-hooks.sh
PASS tests/test-codex-manifest.sh
PASS tests/test-contributor-contract.sh
PASS tests/test-entry.sh
PASS tests/test-hook-anchor.sh
PASS tests/test-hooks.sh
PASS tests/test-install-modules.sh
PASS tests/test-meta-docs-registry.sh
PASS tests/test-meta-hard-claims.sh
PASS tests/test-meta-plugin-hooks.sh
PASS tests/test-meta-vmodel-dispatch.sh
PASS tests/test-mktemp-cleanup.sh
PASS tests/test-registry-freshness-guard.sh
PASS tests/test-runtime-manifest-parity.sh
PASS tests/test-secrets-guard-no-jq.sh
PASS tests/test-ssh-identity.sh
PASS tests/test-sync-generated.sh
PASS tests/test-wrap-land-gate.sh
PASS tests/test-wrap-merge-gate.sh
test-affected: 20 selected, 20 pass, 0 cached, 0 fail, 0 timeout, 0 uncovered

Command: bash tests/test-mktemp-template-guard.sh && bash tests/test-pipefail-sigpipe-lint.sh && bash tests/test-locale-temp-env-lint.sh && bash tests/test-bash32-parse.sh && bash tests/test-mktemp-cleanup.sh && bash tests/test-suppression-creep.sh && bash tests/test-operator-pin.sh && bash scripts/check-features-sync.sh && bash scripts/sync-generated.sh --check && bash lib/codex/repin.sh check && shellcheck -S warning hooks/secrets-guard.sh tests/test-secrets-guard-no-jq.sh
Exit: 0
Output:
test-mktemp-template-guard: 11 passed, 0 failed
test-pipefail-sigpipe-lint.sh: 6 passed, 0 failed
test-locale-temp-env-lint.sh: 5 passed, 0 failed
test-bash32-parse: PASS under /bin/bash (3.2) (281 shipped shell files parsed; wrap session and report-lint runtime verified)
test-mktemp-cleanup: PASS: 267 shell files scanned, 251 mktemp sites, 32 baselined, 0 new unguarded
test-suppression-creep.sh: 5 passed, 0 failed
operator-pin: 4 passed, 0 failed
feature-registry: docs/reference/FEATURES.md is fresh
sync-generated: all generated files are in sync
repin: all pins fresh in hooks/codex-hooks.json
shellcheck -S warning: clean (exit 0)
Verdict: PASS
```

## Rollback

Revert this commit to restore the previous `hooks/secrets-guard.sh` and `hooks/codex-hooks.json` trust pin together.
