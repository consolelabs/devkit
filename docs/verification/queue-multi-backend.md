# Verification: queue-multi-backend

Multi-backend dispatch on Orca (`docs/design/kit-orca-unified-lifecycle.md` section 8, rows 3 to 6).

## Row 3: harness.sh antigravity and devin

### Live agy -p echo run (gemini-4-neon, no G1 credits)

```
Command: bash lib/queue/harness.sh argv antigravity gemini-4-neon low
Output:
agy
--model
gemini-4-neon
--effort
low
--dangerously-skip-permissions
-p
```

```
Command: agy --model gemini-4-neon --effort low --dangerously-skip-permissions -p "Reply with exactly: AGY_ECHO_OK" </dev/null
Exit: 0
Output:
AGY_ECHO_OK
```

### Live agy -p negative control (wrong prompt mode: stdin, and -p before --model)

```
Command: printf 'Reply with exactly: AGY_ECHO_OK\n' | agy --model gemini-4-neon --effort low --dangerously-skip-permissions -p
Exit: 2
Output:
flag needs an argument: -p
Verdict: RED, as expected
```

Also verified `-p` before `--model` (`agy -p --model gemini-4-neon ... "Reply..."`) exits 2 with `Error: -p took "--model" as its prompt, so the intended prompt was left as an argument and ignored`, proving `-p` must be last for `argv` mode.

### Live devin -p echo run (no --model, --prompt-file)

```
Command: bash lib/queue/harness.sh argv devin
Output:
devin
-p
--permission-mode
dangerous
--respect-workspace-trust
false
```

```
Command: devin -p --permission-mode dangerous --respect-workspace-trust false --prompt-file "$TMP_LIVE/prompt.txt" </dev/null
Exit: 0
Output:
DEVIN_ECHO_OK
```

Note: without `--respect-workspace-trust false`, `devin -p` exits 1 (`Error: Refusing to run in an untrusted workspace`) inside fresh directories and worktrees.

### Live devin -p negative control (wrong prompt mode: argv without --prompt-file)

```
Command: devin -p --permission-mode dangerous --respect-workspace-trust false "Reply with exactly: DEVIN_ECHO_OK" </dev/null
Exit: 2
Output:
error: the argument '--print [<PROMPT>]' cannot be used with '[PATH]...'
Verdict: RED, as expected
```

Omitting `--prompt-file` with `</dev/null` also exits 1 (`Error: Print mode runs a single turn non-interactively, so it needs a prompt`). `devin -p < file` (stdin) also delivers prompts, while `file` (`--prompt-file`) is used per design so stdin stays closed.

### Row 3 unit and dispatch suites

```
Command: nice -n 10 bash tests/run-all.sh --only harness --no-cache --time && nice -n 10 bash tests/run-all.sh --only model-routing --no-cache --time && nice -n 10 bash tests/run-all.sh --only bash32-parse --no-cache --time
Exit: 0
Output:
test-harness-adapter                           ok (0s)
test-harness-dispatch                          ok (4s)
test-repokit-harness                           ok (4s)
test-model-routing                             ok (12s)
test-bash32-parse                              ok (3s)
```

## Row 4: Orca per-sub-goal agent from Harness

Covers `tc_per_sg_agent` in `tests/test-orchestrate-orca.sh`:
- Enabled `antigravity` with `Model: gemini-4-neon` and `Effort: medium` dispatches `worker-start --agent antigravity --model gemini-4-neon --effort medium`, ignoring `ORCA_AGENT=codex`.
- Enabled `devin` without `Model:` dispatches `--agent devin` with no `--model` leaked from Claude `default_model = "sonnet"`.
- Absent `Harness:` dispatches `--agent claude`.
- Negative controls: disabled `antigravity` (even with project `.kit.toml` attempting to enable it) exits 64 with zero `worker-start` calls; `pi` and `opencode` exit 64 pre-flight with zero `worker-start` calls.

```
Command: nice -n 10 bash tests/run-all.sh --only orchestrate-orca --no-cache --time && nice -n 10 bash tests/run-all.sh --only operator-pin --no-cache --time && nice -n 10 bash tests/run-all.sh --only bash32-parse --no-cache --time
Exit: 0
Output:
test-orchestrate-orca                          ok (94s)
test-operator-pin                              ok (5s)
test-bash32-parse                              ok (2s)
```

## Row 5: Orca fan-in waiting on merged dependency PRs

Covers `tc_fan_in` in `tests/test-orchestrate-orca.sh`:
- A 2-dep sub-goal (`SG-03 depends SG-01 SG-02`) plans with both dep task ids and passes pre-flight.
- Negative control: while PR `#101` is `MERGED` and PR `#102` is `OPEN` (and on the `PR #__` branch fallback while `feat/orca-sg-02` is `OPEN`), `status` reports `WAITING deps-unmerged`, no worker starts, and the runner stays alive instead of halting.
- Positive: when both dep PRs report `MERGED`, `SG-03` becomes `READY` and dispatches `worker-start` with `--base-branch master` (default branch).
- `tests/test-shared-lookups.sh` pins `merged-ok lib/queue/orca-backend.sh 1` and passes.

```
Command: nice -n 10 bash tests/run-all.sh --only orchestrate-orca --no-cache --time && nice -n 10 bash tests/run-all.sh --only shared-lookups --no-cache --time && nice -n 10 bash tests/run-all.sh --only suppression-creep --no-cache --time && nice -n 10 bash tests/run-all.sh --only bash32-parse --no-cache --time
Exit: 0 (note: concurrent run-all in sibling worktree wrote to shared test-cache during the first pass)
Output:
test-orchestrate-orca                          ok (105s)
test-shared-lookups                            ok (1s)
test-suppression-creep                         ok (0s)
test-bash32-parse                              ok (3s)
```

## Row 6: --backend auto, orca_permission_mode, pin .orchestrate/backend

Covers `tc_permission_pin` and `tc_backend_auto` in `tests/test-orchestrate-orca.sh`:
- `orca_permission_mode = "bypass"` in kit-root/operator `kit.toml` satisfies the bypass attestation when `ORCA_PERMISSION_MODE` is unset; project `.kit.toml` setting it is ignored (exit 64).
- `--backend auto` (default): picks headless `claude` and logs why when `task-list` fails, `--version` fails, Orca version < `1.4.209`, or `orca_permission_mode` is unset; picks `orca` when Orca >= `1.4.209` is reachable and bypass is attested.
- `.orchestrate/backend` is pinned on first non-dry run; subsequent runs read the pin and never switch mid-run when Orca goes down (`orca-unreachable`) or comes up; conflicting explicit `--backend` exits 64.
- Negative control: repo `.kit.toml` / `kit.toml` with `[mega] backend = "orca"` (plus `orca_permission_mode = "bypass"`) or `backend = "claude"` changes nothing.
- Note: `defaults/kit.toml` and `lib/config/module-registry.md` were left untouched because open PR 1338 modifies both files; `_orca_permission_mode` reads `[mega] orca_permission_mode` from operator/kit-root via `_kit_toml_get`.

```
Command: nice -n 10 bash tests/run-all.sh --only orchestrate --no-cache --time && nice -n 10 bash tests/run-all.sh --only config-registry --no-cache --time && nice -n 10 bash bin/test-affected --no-cache
Exit: 0
Output:
test-orchestrate-gate-dispatch                 ok (23s)
test-orchestrate-hardening                     ok (12s)
test-orchestrate-orca                          ok (111s)
test-orchestrate-redact-inode                  ok (1s)
test-orchestrate-serial-join                   ok (58s)
test-orchestrate-tiered                        ok (27s)
test-orchestrate                               ok (64s)
test-config-registry                           ok (14s)
test-affected: 37 selected, 37 pass, 0 cached, 0 fail, 0 timeout, 1 uncovered
Verdict: PASS
```
