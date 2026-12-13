# Precedent records SIGPIPE fix

Replaces early-closing `head` pipelines in `lib/precedent/precedent.sh` (`_keywords`, `_records_find`, and headline truncation) with draining `awk` filters and Bash slicing so `precedent find --surface records` never fails with `rc=141` under `set -euo pipefail`. Also isolates `KIT_LEDGER_DIR`, `XDG_STATE_HOME`, `HOME`, and `REPO_ROOT` in `tests/test-bin-forwarders.sh` so the empty-repo dispatch check never scans host run ledgers, and wraps the SIGPIPE tests in `tests/test-precedent.sh` with `run_with_sigpipe_dfl` so CI runners inheriting `SIGPIPE=SIG_IGN` still test POSIX `SIGPIPE` (`rc=141`) rather than `EPIPE`.

Surface: CLI text (`precedent find --surface records`, headless/text run-tables below).

Rollback: revert the branch commits (`git revert <sha>`). No persistent state, schema, or install-time layout is modified.

## Negative control

Restoring `lib/precedent/precedent.sh` to `origin/master` fails both new SIGPIPE regression assertions in `tests/test-precedent.sh` with `rc=141`, and the in-suite negative control reproduces `rc=141` on 10/10 runs against the 801-file synthetic fixture. Under simulated GitHub Actions `SIG_IGN` before adding `run_with_sigpipe_dfl`, the negative control also fails RED with `EPIPE` (`rcs= 2 2 2 2 2 2 2 2 2 2`) instead of `rc=141`.

```text
Command: git checkout origin/master -- lib/precedent/precedent.sh && bash tests/test-precedent.sh
Exit: 1
Output:
  FAIL SIGPIPE regression: 10/10 runs exit 0 on >64 KiB records output and long headline truncates to 100 chars
      fails=10 bad_rc= 141 141 141 141 141 141 141 141 141 141 hits=5 top= 2x  docs/specs/sigpipe-top-heading.md head_len=100
  FAIL SIGPIPE regression: >64 KiB keyword stream exits 0 and returns 5 hits
      rc=141 hits=5
  PASS SIGPIPE negative control: pre-fix head -max pipeline reproduces rc=141 (10/10 runs)

== summary ==
  91/93 passed

Command: python3 -c 'import signal, subprocess, sys; signal.signal(signal.SIGPIPE, signal.SIG_IGN); sys.exit(subprocess.run(["bash", "tests/test-precedent.sh"], restore_signals=False).returncode)'   # pre-wrapper commit 7659ff40
Exit: 1
Output:
  PASS SIGPIPE regression: 10/10 runs exit 0 on >64 KiB records output and long headline truncates to 100 chars
  PASS SIGPIPE regression: >64 KiB keyword stream exits 0 and returns 5 hits
  FAIL SIGPIPE negative control: pre-fix head -max pipeline reproduces rc=141 (0/10 runs)
      rcs= 2 2 2 2 2 2 2 2 2 2

== summary ==
  92/93 passed
Verdict: RED, as expected
```

## Green run

All targeted suites, both `SIG_DFL` and simulated CI `SIG_IGN` runs, lints, features sync, and `shellcheck -S warning` pass on the fixed tree.

```text
Command: bash tests/test-bin-forwarders.sh
Exit: 0
Output:
== precedent: forwarder reaches precedent.sh (records + inventory surfaces, SPEC-245) ==
  ok: precedent forwarder reaches precedent.sh usage
  ok: precedent --help prints precedent.sh's own usage
  ok: precedent find --surface records dispatches end to end (empty repo, no hits)
  ok: precedent find --surface records emits no hits in an isolated empty repo
  ok: precedent find rejects an unknown surface (exit 64)
test-bin-forwarders: all 48 passed, 0 skipped

Command: bash tests/test-precedent.sh
Exit: 0
Output:
  PASS records surface byte-parity with the pre-move script
  PASS SIGPIPE regression: 10/10 runs exit 0 on >64 KiB records output and long headline truncates to 100 chars
  PASS SIGPIPE regression: >64 KiB keyword stream exits 0 and returns 5 hits
  PASS SIGPIPE negative control: pre-fix head -max pipeline reproduces rc=141 (10/10 runs)

== summary ==
  93/93 passed

Command: python3 -c 'import signal, subprocess, sys; signal.signal(signal.SIGPIPE, signal.SIG_IGN); sys.exit(subprocess.run(["bash", "tests/test-precedent.sh"], restore_signals=False).returncode)'
Exit: 0
Output:
  PASS records surface byte-parity with the pre-move script
  PASS SIGPIPE regression: 10/10 runs exit 0 on >64 KiB records output and long headline truncates to 100 chars
  PASS SIGPIPE regression: >64 KiB keyword stream exits 0 and returns 5 hits
  PASS SIGPIPE negative control: pre-fix head -max pipeline reproduces rc=141 (10/10 runs)

== summary ==
  93/93 passed

Command: bash tests/test-pipefail-sigpipe-lint.sh
Exit: 0
Output:
pipefail-sigpipe: 238 files scanned (166 with pipefail), 24 baseline, 0 new
ok - the kit tree is clean
test-pipefail-sigpipe-lint.sh: 5 passed, 0 failed

Command: bash tests/test-mktemp-template-guard.sh
Exit: 0
Output:
=== G1: the live tree has no bare mktemp and no unguarded test use ===
  PASS scanned 920 files
  PASS no violations
=== 11 passed, 0 failed ===

Command: bash scripts/check-features-sync.sh
Exit: 0
Output:
feature-registry: docs/reference/FEATURES.md is fresh

Command: shellcheck --norc -S warning lib/precedent/precedent.sh tests/test-bin-forwarders.sh tests/test-precedent.sh
Exit: 0
Output:
(clean, 0 findings)
Verdict: PASS
```
