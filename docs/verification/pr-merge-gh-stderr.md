# Verification: separate gh stderr from parsed stdout (consolelabs/devkit#1315)

## Audit scope

Audited every `gh ... 2>&1` and stdout-parsed `gh` invocation across `scripts/pr-merge.sh`, `lib/wrap/*.sh`, `lib/mega/mega.sh`, `lib/mega/mega-review.py`, `lib/queue/queue.sh`, and `lib/queue/orchestrate.sh`:

- Fixed in `scripts/pr-merge.sh`:
  - `base_file()` (`repos/{owner}/{repo}/contents/$1$ref` raw fetch): separated stderr into `$_errf` (`2>|"$_errf"`), returning clean stdout on exit 0 and combined stdout+stderr diagnostics on non-zero exit.
  - `reviews_raw` (`repos/{owner}/{repo}/pulls/$number/reviews --paginate`): separated stderr into `$_errf` (`2>|"$_errf"`), preserving stderr diagnostics in `reviews_error` only on non-zero exit.
- Fixed in `lib/wrap/`:
  - `lib/wrap/wrap-common.sh`: added `_gh_join_out_err` and `_gh_pr_create` (separating `gh pr create` stderr via `2>|"$errf"` and cleaning up `$errf`), and updated `_gh_merge_retry` to separate `gh pr merge` stderr via `2>|"$errf"`.
  - `lib/wrap/wrap-land.sh`, `lib/wrap/wrap-merge.sh`, `lib/wrap/wrap-carry.sh`: routed `gh pr create` calls through `_gh_pr_create` so `_pr_url_from_create` parses stdout only while preserving stderr diagnostics on failure.
- Checked and already safe:
  - `scripts/pr-merge.sh` `view()`, `changed` files API, `comments_raw` (`2>/dev/null`), and `gh pr merge` (not captured).
  - `lib/wrap/wrap-deploy.sh` (already uses `2>"$errf"`), `lib/wrap/wrap-apply.sh`, `lib/wrap/wrap-ci.sh`, `lib/wrap/wrap-session.sh` (`2>/dev/null` on JSON/jq reads).
  - `lib/config/merge-command.sh:177` (already `2>"$err"`), `lib/mega/mega.sh:552` (already `2>"$errf"`), `lib/mega/mega-review.py` (parses `res.stdout`), `lib/queue/queue.sh:855` (`2>/dev/null`), `lib/queue/orchestrate.sh` (`2>/dev/null`).

## Green runs (post-final edit)

```text
Command: bash tests/test-pr-merge-gh-stderr.sh
Exit: 0
Output:
test-pr-merge-gh-stderr: 45 passed, 0 FAILED of 45

Command: /bin/bash tests/test-pr-merge-gh-stderr.sh
Exit: 0
Output:
test-pr-merge-gh-stderr: 45 passed, 0 FAILED of 45

Command: shellcheck --norc -S warning scripts/pr-merge.sh lib/wrap/wrap-common.sh lib/wrap/wrap-land.sh tests/test-pr-merge-gh-stderr.sh
Exit: 0
Output:
(clean, 0 findings)

Command: shellcheck --norc -s bash -S warning lib/wrap/wrap-merge.sh lib/wrap/wrap-carry.sh
Exit: 1 (4 pre-existing untouched warnings on wrap-merge.sh lines 1047, 1048, 1079 and wrap-carry.sh line 378; 0 findings on changed lines)
Output:
In lib/wrap/wrap-merge.sh line 1047: SC2221
In lib/wrap/wrap-merge.sh line 1048: SC2222
In lib/wrap/wrap-merge.sh line 1079: SC2034
In lib/wrap/wrap-carry.sh line 378: SC2034

Command: bash tests/test-repokit-harness.sh
Exit: 0
Output:
Passed: 11 / 11
All repokit-harness tests passed.

Command: bash tests/test-guard-hardening.sh
Exit: 0
Output:
PASS=130 FAIL=0

Command: bash tests/test-wrap-deploy.sh
Exit: 0
Output:
test-wrap-deploy: all 176 passed

Command: bash tests/test-bash32-parse.sh
Exit: 0
Output:
test-bash32-parse: PASS under /bin/bash (3.2) (280 shipped shell files parsed; wrap session and report-lint runtime verified)

Command: bash tests/test-mktemp-cleanup.sh
Exit: 0
Output:
PASS: 267 shell files scanned, 251 mktemp sites, 32 baselined, 0 new unguarded

Command: bash tests/test-suppression-creep.sh
Exit: 0
Output:
suppressions: 944 files scanned, 272 total, 89 justified, 183 baseline, 0 new-unjustified
test-suppression-creep.sh: 5 passed, 0 failed

Command: bash tests/test-operator-pin.sh
Exit: 0
Output:
operator-pin: 4 passed, 0 failed

Command: KIT_TEST_LOCK=0 bash tests/run-all.sh --only test-wrap-land --time
Exit: 0
Output:
test-wrap-land-gate                            ok (13s)
test-wrap-land-remerge-checks                  ok (15s)
test-wrap-land                                 ok (139s)
run-all: all 3 suites passed, 0 skipped for missing tooling

Command: KIT_TEST_LOCK=0 bash tests/run-all.sh --only test-wrap-merge --time
Exit: 0
Output:
test-wrap-merge-gate                           ok (16s)
test-wrap-merge-nopull                         ok (22s)
test-wrap-merge-resync                         ok (63s)
test-wrap-merge-stacked                        ok (26s)
test-wrap-merge                                ok (95s)
run-all: all 5 suites passed, 0 skipped for missing tooling

Command: KIT_TEST_LOCK=0 bash tests/run-all.sh --only test-wrap-carry --time
Exit: 0
Output:
test-wrap-carry                                ok (48s)
run-all: all 1 suites passed, 0 skipped for missing tooling

Command: KIT_TEST_LOCK=0 bash tests/run-all.sh --only test-wrap-commit-hygiene --time
Exit: 0
Output:
test-wrap-commit-hygiene                       ok (14s)
run-all: all 1 suites passed, 0 skipped for missing tooling

Command: KIT_TEST_LOCK=0 bash tests/run-all.sh --only test-mega --time
Exit: 0
Output:
run-all: all 12 suites passed, 0 skipped for missing tooling

Command: KIT_TEST_LOCK=0 bash tests/run-all.sh --only test-queue --time
Exit: 0
Output:
test-queue-board-flip                          ok (12s)
test-queue                                     ok (17s)
run-all: all 2 suites passed, 0 skipped for missing tooling

Command: bash scripts/check-features-sync.sh
Exit: 0
Output:
feature-registry: docs/reference/FEATURES.md is fresh
```

## Negative control

Ran the exact same deterministic `gh 2.105.0` stderr-noise test suite (`tests/test-pr-merge-gh-stderr.sh`) against an untouched `master` checkout (`d66cffea`) via `KIT_UNDER_TEST`.

```text
Command: KIT_UNDER_TEST="$NC_DIR" bash tests/test-pr-merge-gh-stderr.sh   # against pre-fix master (d66cffea)
Exit: 1
Output:
=== pr-merge.sh: gh 2.105 stderr hints separated from parsed stdout ===
    got:  5
    want: 0
  FAIL  pr-merge reviews with gh 2.105 stderr hints: exits 0
...
jq: parse error: Invalid numeric literal at line 1, column 5
  FAIL  pr-merge reviews with gh 2.105 stderr hints: no jq parse error
...
  refused: MRG-04 repokit.toml could not be read from the base branch, so the door paths are unknown: it is not written in the plain TOML this guard reads.
...
  FAIL  wrap land with stderr hint + trap URL: opens #45
  FAIL  wrap merge squash fallback: opens #51
  FAIL  wrap apply autoland carry: opens #42
  FAIL  _gh_merge_retry exit 0: stdout holds only stdout
  FAIL  _gh_merge_retry exit 0: stderr hint never leaks onto stdout
  FAIL  _gh_merge_retry transient stderr 502: stdout holds only stdout
test-pr-merge-gh-stderr: 19 passed, 26 FAILED of 45
Verdict: RED (pre-fix master fails on pr-merge reviews exit 5 / jq Invalid numeric literal, base_file TOML refusal, wrap URL hijack, and _gh_merge_retry stdout leak)
```
