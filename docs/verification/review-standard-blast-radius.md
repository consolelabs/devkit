# Verification -- review-standard-blast-radius

Adds `policy/review-policy.toml` as the single machine-readable source for review lanes, size thresholds, blocking kinds, round cap, and easy-path cap, alongside `docs/standards/review.md`, `skills/blast-radius/SKILL.md` (`.agents/skills/blast-radius/SKILL.md`), `tests/test-review-policy.sh`, `install.sh` deployment of `policy/` and `docs/standards/`, and wiring into `lib/gate/battery-gate.sh`, review commands, and living docs.

## Green run

```
Command: bash tests/test-review-policy.sh
Exit: 0
Output:
=== Policy schema and exact contract ===
  PASS  policy/review-policy.toml exists
OK: policy/review-policy.toml
  PASS  policy/review-policy.toml passes strict schema and exact contract values
=== Policy negative controls ===
  PASS  missing top-level version fails (INVALID: <root>.version: missing required key)
  PASS  missing rounds.max fails (INVALID: rounds.max: missing required key)
  PASS  string for int (light_max_lines) fails (INVALID: size.light_max_lines: expected int, got str)
  PASS  bool for int (rounds.max) fails (INVALID: rounds.max: expected int, got bool)
  PASS  int for bool (lanes.light.subagents) fails (INVALID: lanes.light.subagents: expected bool, got int)
  PASS  string for list (lanes.mechanical.kinds) fails (INVALID: lanes.mechanical.kinds: expected list of non-empty strings, got str)
  PASS  int inside string list fails (INVALID: lanes.mechanical.kinds[1]: expected non-empty str, got int)
  PASS  split_over_lines <= light_max_lines fails (INVALID: size.split_over_lines (100) must be > size.light_max_lines (200))
  PASS  empty blockers.kinds list fails (INVALID: blockers.kinds: list must not be empty)
  PASS  malformed TOML fails (INVALID: Expected ']' at the end of a table declaration (at line 22, column 8))
test-review-policy.sh: 73 passed, 0 failed
Verdict: PASS
```

```
Command: bash tests/test-battery-gate.sh
Exit: 0
Output:
PASS T1 small diff -> SKIP (light pass), exit 0
PASS T2a diff at light_max_lines (200) -> SKIP
PASS T2b diff over light_max_lines (201) -> RUN
PASS T3 small diff on a hard path -> RUN
PASS T4 markdown + docs/verification growth does not flip SKIP
PASS T5 uncommitted working-tree lines count
PASS T6 BATTERY_SMALL_FLOOR overrides the default
PASS T7 [battery] size_floor in .kit.toml overrides the default
PASS T8 REVIEW_POLICY_FILE light_max_lines overrides default
PASS T9 REVIEW_POLICY_FILE split_over_lines -> SPLIT
ALL PASS
Verdict: PASS
```

```
Command: bash tests/test-skills-root.sh && bash tests/test-agent-skills.sh && bash tests/test-desc-parity.sh && bash tests/test-listing-budget.sh && bash tests/test-agent-text-links.sh && bash tests/test-no-scattered-ids.sh && bash tests/test-no-personal-paths.sh && bash tests/test-count-claims.sh && bash tests/test-bash32-parse.sh && bash tests/test-worker-spec-template.sh && bash tests/test-install-lib-copy.sh && bash tests/test-install-fixes.sh && bash tests/test-meta.sh
Exit: 0
Output:
test-skills-root.sh: 13 passed, 0 failed
test-agent-skills.sh: 62 passed, 0 failed
test-desc-parity.sh: 5 passed, 0 failed (85 descriptions read, 15 adapters compared)
test-listing-budget.sh: 4 passed, 0 failed (listing: 16493 B of 17197 B)
test-agent-text-links.sh: 6 passed, 0 failed (agent text: 73 docs, 295 refs checked, 0 dead, 0 retired models)
test-no-scattered-ids: all 9 passed
test-no-personal-paths.sh: 5 / 5 passed
test-count-claims.sh: 3 passed, 0 failed
test-bash32-parse: PASS under /bin/bash (3.2) (276 shipped shell files parsed)
test-worker-spec-template.sh: 12 passed, 0 failed
test-install-lib-copy.sh: PASS
test-install-fixes.sh: PASS=31 FAIL=0
test-meta.sh: Passed: 850 / 850, All meta tests passed.
Verdict: PASS
```

Additional review, wiring, and lint suites passed (`test-lanes-data-exempt-sqli.sh`, `test-docs-wiring.sh` 30/30, `test-command-emit-sweep.sh` 16/16, `test-advisor.sh` 42/42, `test-every-step-review.sh` 17/17, `test-kri-wiring.sh` 31/31, `test-naming-aliases.sh` 45/45, `test-kit-contract.sh` 34/34, `test-mktemp-template-guard.sh` 11/11, `test-mktemp-cleanup.sh` 0 new unguarded, `test-pipefail-sigpipe-lint.sh` 13/13, `test-runtime-manifest-parity.sh` 6/6, `test-settings-parity.sh` 4/4, `test-suppression-creep.sh` 5/5, `test-hard-rules-enforcers.sh` 5/5, `test-boundary-lint.sh` 36/36, `test-locale-temp-env-lint.sh` 5/5, `test-contributor-contract.sh` 16/16, `test-config-registry.sh` 60/60, `shellcheck -S warning` clean, `scripts/check-features-sync.sh` fresh, `lib/registry/agent-skills.sh check` 15 adapters fresh).

`tests/test-install-compat.sh` passed all new compat-symlink assertions (`policy symlink created`, `policy/review-policy.toml resolves through compat symlink`, `docs/standards symlink created`, `docs/standards/review.md resolves through compat symlink`) and all prior assertions before stalling inside its pre-existing `~/.local/bin` binary grep tripwire under utility QoS on the local host.

## Negative control

Base `lib/gate/battery-gate.sh` (copied into a throwaway `lib/` tree off `HEAD` so sibling `lane-classify.sh` and `kit-config.sh` resolve cleanly) run against the updated `tests/test-battery-gate.sh`:

```
Command: BATTERY_GATE="$TMPNC/lib/gate/battery-gate.sh" bash tests/test-battery-gate.sh
Exit: 1
Output:
FAIL T1 got: SKIP: small change (10 changed lines, 1 files); owe proof of done, not the battery
exit=0
FAIL T2a got: RUN
exit=0
FAIL T8 got: SKIP: small change (10 changed lines, 1 files); owe proof of done, not the battery
exit=0
FAIL T9 got: SKIP: small change (20 changed lines, 1 files); owe proof of done, not the battery
exit=0
4 FAIL
Verdict: RED, as expected
```

Missing key `rounds.max` in a copy of `policy/review-policy.toml`:

```
Command: REVIEW_POLICY_FILE="$TMPNC/missing-rounds.toml" bash tests/test-review-policy.sh
Exit: 1
Output:
INVALID: rounds.max: missing required key
  FAIL  policy/review-policy.toml passes strict schema and exact contract values
test-review-policy.sh: 65 passed, 8 failed
Verdict: RED, as expected
```

Wrong type (`light_max_lines = "200"`) in a copy of `policy/review-policy.toml`:

```
Command: REVIEW_POLICY_FILE="$TMPNC/wrong-type.toml" bash tests/test-review-policy.sh
Exit: 1
Output:
INVALID: size.light_max_lines: expected int, got str
  FAIL  policy/review-policy.toml passes strict schema and exact contract values
test-review-policy.sh: 63 passed, 10 failed
Verdict: RED, as expected
```

`SKILL.md` padded past 120 lines (restored immediately after):

```
Command: python3 -c 'open(".agents/skills/blast-radius/SKILL.md","a").write("\n"*50)' && bash tests/test-review-policy.sh
Exit: 1
Output:
  FAIL  blast-radius SKILL.md is under 120 lines (got 128)
test-review-policy.sh: 72 passed, 1 failed
Verdict: RED, as expected
```

## Not proven

- Live AI review behavior across providers on a real PR using `policy/review-policy.toml` (tests pin the policy schema, gate behavior, installer deployment, and prompt wiring, not model judgment).
- Full `tests/run-all.sh --all` matrix runs in GitHub Actions CI after the PR opens (local `--all` is refused by policy).
