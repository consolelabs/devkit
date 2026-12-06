# Verification: gate-key-shape

`lib/gate/gate-policy.sh` reads each quality-gate key with the line reader `_kit_toml_get`. A gate key written in a valid TOML form the reader cannot read came back empty, so the layer was skipped without a word. `[dev]` + `gate.proof_of_done = true` looked like "turn proof_of_done on" to anyone reading TOML, but the gate stayed off.

## Differential, before the fix

`gate-policy.sh enabled proof_of_done` on `origin/master` `adcf7915`, project file committed, no operator file, an empty kit root:

| Project file | tomllib `proof_of_done` | Gate | Message |
|---|---|---|---|
| `kit.toml`: `[dev]` + `gate.proof_of_done = true` | true | off | none |
| `kit.toml`: `dev = { gate = { proof_of_done = true } }` | true | off | none |
| `kit.toml`: `["dev".gate]` + `proof_of_done = true` | true | off | none |
| `kit.toml`: `[dev.gate]` + `x = [` / `  [1]` / `]` + `proof_of_done = true` | true | off | none |
| `.kit.toml`: `gate.proof_of_done = true` | true | off | none |
| `kit.toml`: `[dev]` + `gate.proof_of_done = false`, operator says true | false | on | none |

The same holds in the operator and kit-root files, and in the `--at <base>` copy the ship-gate floor reads.

## Fix

- **Shared check.** The left-to-right TOML scanner from the merge-command fix moves into `lib/config/kit-config.sh` as `_kit_toml_shape <file> <section> <key> <str|bool> <table|key>`, and `_kit_mc_shape` becomes a one-line wrapper (`command str table`). Merge behavior is unchanged: the same `_kit_mc_shape` return code on all 9,231 merge corpus files in both sections, and all 183 merge tests pass.
- **Key scope.** The check guards only `<section>.<key>`, so a sibling such as `[[gate.hard_path_exempt]]` stays fine. Values must be a bare `true` or `false`.
- **Gate policy.** Before resolving a key, `enabled()` checks every layer the key can come from: project `kit.toml` `[dev.gate]` and `.kit.toml` `[gate]` (or their `--at` copies), the operator file and the kit root. A layer that writes the key in an unreadable form makes the gate ON, with a stderr line naming the file and the key. An odd `true` gets what it meant. An odd `false` cannot switch a gate off. The reader runs under `LC_ALL=C`, as the check does.

```
before:  [dev] / gate.proof_of_done = true   -> off, silent
after:   gate-policy: <repo>/kit.toml writes [dev.gate] proof_of_done in a form the kit cannot
         read (use a plain [dev.gate] table with proof_of_done = true or false); treating the gate as on
```

## Red run (new tests on the old code)

`lib/gate/gate-policy.sh`, `lib/config/kit-config.sh` and `lib/config/merge-command.sh` from `origin/master`, with the new `tests/test-gate-key-shape.sh`. The negative controls pass here too.

```
Command: bash tests/run-all.sh --only test-gate-key-shape
Exit: 1
Output:
== odd forms of a project key refuse loudly (gate ON) ==
FAIL kit.toml: [dev] then a dotted gate key: rc=1 stderr=[]
FAIL kit.toml: [dev] then an inline gate table: rc=1 stderr=[]
FAIL kit.toml: top-level dev inline table: rc=1 stderr=[]
FAIL kit.toml: top-level dotted key: rc=1 stderr=[]
FAIL kit.toml: quoted header ["dev".gate]: rc=1 stderr=[]
FAIL kit.toml: quoted key in the table: rc=1 stderr=[]
FAIL kit.toml: a string where a boolean belongs: rc=0 stderr=[]
FAIL kit.toml: a nested element alone on its line before the key: rc=1 stderr=[]
FAIL kit.toml: a repeated key: rc=0 stderr=[]
FAIL kit.toml: the key as a sub-table: rc=1 stderr=[]
FAIL .kit.toml: dotted gate key: rc=1 stderr=[]
FAIL .kit.toml: inline gate table: rc=1 stderr=[]
FAIL .kit.toml: quoted header ["gate"]: rc=1 stderr=[]
== an odd form meant as false does not switch a gate off; it stays ON loudly ==
FAIL odd false: rc=0 stderr=[]
== the operator and kit-root layers are checked too ==
FAIL operator odd: rc=1 stderr=[]
FAIL root odd: rc=1 stderr=[]
== --at <base> reads the base copy with the same rule ==
FAIL --at base with a dotted gate key: rc=1 stderr=[]
== negative controls: plain shapes keep their meaning ==
PASS no config at all: exit 1, quiet
PASS plain [dev.gate] true: exit 0, quiet
PASS plain [dev.gate] false, committed: exit 1, quiet
PASS legacy [gate] with [[gate.hard_path_exempt]] beside it: exit 1, quiet
PASS an odd form of another key leaves this key alone: exit 1, quiet
PASS a default-on key with no config: exit 0, quiet
PASS multi-line strings, nested arrays and comments elsewhere: exit 0, quiet
---
FAILS: 17
Verdict: RED, as expected
```

## Green run

```
Command: bash tests/run-all.sh --only test-gate-key-shape
Exit: 0
Output:
run-all: all 1 suites passed, 0 skipped for missing tooling
Verdict: PASS
```

```
Command: bash tests/run-all.sh --time
Exit: 0
Output:
run-all: --changed against adcf7915: 4 changed files -> 64 suites (55 named, the rest always-on)
run-all: all 64 suites passed, 0 skipped for missing tooling
Verdict: PASS
```

```
Command: bash tests/run-all.sh --only <suite>   (one run each)
Exit: 0
Output:
test-merge-command rc=0
test-gate-key-shape rc=0
test-gate-opt-in rc=0
test-gate-opt-out rc=0
test-unified-kit-toml rc=0
Verdict: PASS
```

## Fuzz against tomllib

The merge-command corpora (9,231 files) were rewritten so that `merge` becomes `gate`, `command` becomes `proof_of_done`, and each quoted value becomes a bare `true` or `false`. For every file tomllib can parse, the reader's value must match tomllib's whenever the check accepts the file.

| Section | Accepted | Disagree, with the check | Disagree, reader alone |
|---|---|---|---|
| `gate` | 6,623 | 0 | 833 |
| `dev.gate` | 6,310 | 0 | 1,078 |

## Negative controls

- The 7 control rows in the test pass on both `origin/master` and the fix: no config, plain `true`, plain `false` committed, legacy `[gate]` beside `[[gate.hard_path_exempt]]`, an odd form of another key, a default-on key, and multi-line strings, nested arrays and Vietnamese comments elsewhere.
- 40 real `kit.toml` / `.kit.toml` files (the local workspace, the operator file, this repo's own two) pass the check for all 7 gate keys, in every section they are read with.

## Cost

`gate-policy.sh enabled` now scans each layer once. Measured in this repo (two 760-line files): 22 ms per call before, 48 to 56 ms after. In an adopted repo, only the kit root is long, so the added cost is about 10 to 15 ms per call. Each hook calls it a few times at most, well inside the 500 ms hook budget.

## Not changed

`lib/gate/lane-data.sh` reads `[gate] hard_path_canaries` and the exemption tables with its own validator, and `proof-ledger.sh` reads `gate.negative_control` (a string, not a gate switch). Neither goes through `enabled()`.

## Rollback

Revert the commit. It touches three shell files and adds one test file, and stores no state.
