# Verification: hook false-block fixes (safety-gate, commit-format, secrets-guard)

Surface: headless, no visible surface.

## Green run

Command: `bash tests/test-safety-gate-false-blocks.sh`
Exit: 0
Output:
safety-gate-false-blocks: 192 passed, 0 failed

Command: `bash tests/test-commit-format-false-blocks.sh`
Exit: 0
Output:
commit-format-false-blocks: 52 passed, 0 failed

Command: `bash tests/test-secrets-guard-false-blocks.sh`
Exit: 0
Output:
secrets-guard-false-blocks: 74 passed, 0 failed

Command: `bash tests/test-ssh-identity.sh`
Exit: 0
Output:
ssh identity: 751 passed, 0 failed

Command: `bash tests/test-entry.sh && bash tests/test-guard-hardening.sh && bash tests/test-gate-opt-out.sh && bash tests/test-gate-opt-in.sh && bash tests/test-secrets-guard-no-jq.sh`
Exit: 0
Output:
Results: 81 passed, 0 failed
PASS=130 FAIL=0
ALL PASS
ALL PASS
secrets-guard-no-jq: 47 passed, 0 failed

Command: `bash tests/test-ship-gate-hardening.sh && bash tests/test-lanes-data-ship.sh`
Exit: 0
Output:
PASS=45 FAIL=0
PASS unified-kit-toml-exempt-and-lane (all 27 cases in test-lanes-data-ship.sh)

Command: `bash tests/test-bash32-parse.sh`
Exit: 0
Output:
test-bash32-parse: PASS under /bin/bash (3.2) (284 shipped shell files parsed; wrap session and report-lint runtime verified)

Command: `bash scripts/check.sh --static`
Exit: 0
Output:
Passed: 971 / 971
All meta tests passed.
check: all clear

## Negative control (negctl)
Command: bash tests/test-safety-gate-false-blocks.sh && bash tests/test-commit-format-false-blocks.sh && bash tests/test-secrets-guard-false-blocks.sh
Exit: 0 (green before mutation)
Output:
    PASS  [bash/direct] SCN4: base64 < ~/.ssh/id_rsa (exit 2)
    PASS  [bash/direct] SCN5: wc -l < .env (exit 2)
    PASS  [bash/direct] SCN6: cat < .env (exit 2)
    PASS  [bash/direct] SCN7: base64 < /proj/.env.local (exit 2)
    PASS  [bash/direct] SCN8: tr <.env (no space) (exit 2)
    PASS  [bash/direct] SCN9: cat 0<.env (exit 2)
    PASS  [bash/direct] SCN10: while read < .env (exit 2)
    PASS  [bash/direct] SCN11: cat server.key filename token (exit 2)
  
  secrets-guard-false-blocks: 74 passed, 0 failed

Mutation: git checkout origin/master -- hooks/safety-gate.sh hooks/commit-format.sh hooks/secrets-guard.sh
Changed: hooks/commit-format.sh, hooks/safety-gate.sh, hooks/secrets-guard.sh
Exit: 1 (under mutation, RED expected)
Output:
    PASS  [bash] SGN7: push origin main (exit 2)
    PASS  [bash] SGN7b: push peel into main (exit 2)
    PASS  [bash] SGN8: push glob refspec (exit 2)
    PASS  [bash] SGN8b: push peel + brace glob (exit 2)
    PASS  [bash] SGN-wrap1: bash -c split push to main (exit 2)
    PASS  [bash] SGN-wrap2: sh -c split rm -rf src (exit 2)
    PASS  [bash] SGN-wrap3: zsh -c split rm -rf src (exit 2)
    PASS  [bash] SGN-wrap4: eval split rm -rf src (exit 2)
  
  safety-gate-false-blocks: 160 passed, 32 failed

Restore: git checkout HEAD -- hooks/commit-format.sh hooks/safety-gate.sh hooks/secrets-guard.sh
Exit: 0 (green after restore)
Verdict: PASS
