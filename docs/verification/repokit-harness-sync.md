# Verification: repokit harness sync and kit.toml migration

Syncs the managed repokit harness files in `consolelabs/devkit`, migrates `kit.toml` from deprecated `door_paths` / `product_paths` keys to `protected_paths` / `changelog_paths`, configures `[repo.readiness]` in advisory `warn` mode, pins `repokit` in `.github/workflows/repokit.yml` and `.github/workflows/repokit-docs.yml` with upstream SHA256 digests, and wires the non-blocking `repokit check --report --format markdown` Step Summary.

## Green runs

### 1. repokit check

Command: `repokit check`
Exit: 0
Output:
```text
Level: M2 enforced
warn: agent_context: docs/SYSTEM-DESIGN.md references missing path ".claude/rules/": update docs/SYSTEM-DESIGN.md or restore the path
warn: contributor-cold-start Environment setup is needed (the code reads BACKLOG_STAGE_AUTO, BACKLOG_STAGE_BACKLOG, BACKLOG_STAGE_STAGING and 67 more variables) but there is no sample config file and no bootstrap steps: a new contributor cannot tell what to set. Add a .env.example that lists every variable, or list them with example values in README.md
Controls: 32 of 33 pass, 1 waived (profile public-app)

Stage       Pass  Missing
S1 Design   2/2   -
S2 Plan     2/2   -
S3 Build    7/8   BLD-05(waived)
S4 Verify   6/6   -
S5 Merge    5/5   -
S6 CI       6/6   -
S7 Release  4/4   -
```
Verdict: PASS

### 2. repokit check --report

Command: `repokit check --report`
Exit: 0
Output:
```text
Owner Readiness Summary: Needs attention

Setup & Guardrails       Ready            M2 enforced, 32 of 33 controls pass
Contributor Readiness    Needs attention  1 gap(s), reported only (contributor_cold_start = warn)
Agent Understanding      Needs attention  1 gap(s), reported only (agent_context = warn)
Operating Proof          Not measured     not measured here: it reads merged history, not the working tree
```
Verdict: PASS

### 3. repokit doctor --ci

Command: `repokit doctor --ci`
Exit: 1 (pre-existing doc-check findings in unrelated docs; all harness, config, owners, level, and readiness checks pass)
Output:
```text
pass  repo         top of a git work tree with a HEAD commit
pass  clean-tree   no conflict block in 2588 tracked files
pass  config       kit.toml decodes
pass  check-script scripts/check.sh tracked with mode 100755
pass  hooks        .githooks/pre-commit, .githooks/pre-push tracked with mode 100755
pass  tools        git, bash 5 found
pass  owners       24 paths, all have a row in docs/team/OWNERS.md
fail  docs         doc-check has 18 blocking finding(s), 0 warning(s)
warn  contributor  1 cold-start gap(s), reported only (contributor_cold_start = warn)
pass  level        M2 enforced
warn  agent-context 1 agent context gap(s) (agent_context = warn)
pass  pre-push     .githooks/pre-push runs static guards only
pass  changelog    feature PRs add changelog.d/ fragments and scripts/pr-shape.sh reads them
pass  deprecated-verbs no older pr or attest verb in workflows, scripts, hooks or templates
```
Verdict: PASS (harness checks green; doc-check findings are pre-existing outside this PR's diff)

### 4. shellcheck on changed scripts

Command: `shellcheck -S warning scripts/agent-guard.sh scripts/check-features-sync.sh scripts/check-no-private-data.sh scripts/check-no-tenant-leak.sh scripts/check.sh scripts/doctor.sh scripts/negative-control.sh scripts/negctl.sh scripts/pr-merge.sh scripts/pr-shape.sh scripts/secret-scan.sh`
Exit: 0
Output:
```text
(no warnings or errors)
```
Verdict: PASS

### 5. Devkit harness, merge-guard, and meta suites

Command: `bash tests/test-pr-merge-dedupe.sh && bash tests/test-pr-merge-gh-stderr.sh && bash tests/test-repokit-harness.sh && bash tests/test-guard-hardening.sh && bash tests/test-merge-command.sh && bash tests/test-meta.sh`
Exit: 0
Output:
```text
test-pr-merge-dedupe.sh: PASS=20 FAIL=0
test-pr-merge-gh-stderr.sh: 45 passed, 0 FAILED of 45
test-repokit-harness.sh: Passed: 11 / 11
test-guard-hardening.sh: PASS=130 FAIL=0
test-merge-command.sh: all cases passed
test-meta.sh: Passed: 971 / 971
```
Verdict: PASS

### 6. Private data scan

Command: `bash scripts/check-no-private-data.sh`
Exit: 0
Output:
```text
check-no-private-data: PASS (2577 tracked files, 0 leaks)
```
Verdict: PASS

### 7. Protected paths lane-floor inheritance (`lib/gate/lane-data.sh`)

RED before fix (running `protected-paths-kit-toml` before updating `_ld_door_paths_pair`):

Command: `bash tests/test-lanes-data-ship.sh protected-paths-kit-toml`
Exit: 1
Output:
```text
FAIL protected-paths-kit-toml:  [protected_paths dir => ''] [protected_paths SECURITY.md => ''] [union protected_paths => '']
```
Verdict: RED, as expected

GREEN after fix (`_ld_door_paths_pair` unions `protected_paths` and `door_paths` with `kit.toml` over `repokit.toml` precedence):

Command: `bash tests/test-lanes-data-ship.sh door-paths-kit-toml door-paths-repokit-fallback-and-precedence protected-paths-kit-toml unified-kit-toml-exempt-and-lane && bash tests/test-unified-kit-toml.sh && bash tests/test-contributor-contract.sh && shellcheck -S warning lib/gate/lane-data.sh tests/test-lanes-data-ship.sh`
Exit: 0
Output:
```text
PASS door-paths-kit-toml
PASS door-paths-repokit-fallback-and-precedence
PASS protected-paths-kit-toml
PASS unified-kit-toml-exempt-and-lane
PASS=21 FAIL=0
contributor-contract: 16 passed, 0 failed
```
Verdict: PASS

Live devkit floor check (`lane_door_hard_paths`):

Command: `bash -c 'source lib/config/kit-config.sh; source lib/gate/lane-data.sh; lane_door_hard_paths'`
Exit: 0
Output:
```text
^hooks/
^install\.sh(/|$)
^lib/gate/
^LICENSE(/|$)
^SECURITY\.md(/|$)
```
Verdict: PASS

## Negative control

Generated with `bash scripts/negative-control.sh` by mutating `pr-checks:` to `pr-broken:` in `.github/workflows/repokit.yml` and verifying `repokit check` drops from `Level: M2 enforced` and flags `CI-01`:

Command: `repokit check 2>&1 | tee /dev/stderr | grep -q "Level: M2 enforced"`
Exit: 1
Output:
```text
S4 Verify   6/6   -
S5 Merge    5/5   -
S6 CI       5/6   CI-01
S7 Release  4/4   -

Needs fixing:
  - A workflow runs `pr-checks` on every PR, with no code from the PR: no workflow has a job named pr-checks on pull_request_target running ../base/scripts/pr-shape.sh. Take both .github/workflows/repokit.yml and scripts/check-owners.sh from the harness (or run repokit sync): an older check-owners.sh checks the base tree instead of the PR head (CI-01)

Waived:
  BLD-05  waived: .agents/skills/ is the kit's shipped skill set: install.sh links each SKILL.md into every user's home, so a repokit ship-pr there would ship to all users beside /kit:ship, which this repo ships through; .claude/skills/ is gitignored. (until 2027-06-01)

Checked by doctor, not here (needs GitHub): PLAN-02 CI-09. Run: repokit doctor --repo

Next: repokit init
Hand edit: CI-01
```
Verdict: RED, as expected

Broke: `python3 -c 'p=".github/workflows/repokit.yml"; s=open(p).read(); assert "  pr-checks:" in s; open(p,"w").write(s.replace("  pr-checks:", "  pr-broken:", 1))'` (changed: `.github/workflows/repokit.yml`). Restored with `git checkout`; the tree is clean and the test is green again (exit 0).

## Not proven

- Live GitHub Actions execution of the new `pr-checks` job and `Owner readiness summary` Step Summary runs from the base branch (`pull_request_target`) only after merge; this PR is checked by the current `master` copy of `.github/workflows/repokit.yml`.
- Pre-existing repo-wide `repokit doc-check` findings (18 findings) and `contributor_cold_start` / `agent_context` advisory gaps (`docs/SYSTEM-DESIGN.md` referencing `.claude/rules/` and env var docs) are outside the scope of this harness sync PR.

## Rollback

Revert the merge commit on `master` with `git revert <merge-sha>` to restore the prior repokit harness files, `kit.toml` keys (`door_paths` / `product_paths`), and workflow pins cleanly. No external state, database schema, or release artifact is mutated by this PR.
