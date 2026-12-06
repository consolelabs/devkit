# Verification: merge-shape-differential

`lib/config/merge-command.sh` has two parsers for the project merge command. `_kit_mc_shape` (the check) refuses forms the reader cannot read. `_kit_toml_get` (the reader) produces the value `kit_merge_exec` runs. They found and named table headers differently, and the check judged keys outside the merge table by their own text, not by their full path. So valid TOML that names the command could pass the check and still read as unset. Unset means `wrap merge`, `wrap land`, `mega-merge` and `stack-merge` fall back to the plain squash, which skips the project's merge guard. The contract says such forms refuse with exit 2.

## Differential, before the fix

Probe at `origin/master` `1facce9d`: shape rc (0 = accepted), reader value, Python `tomllib` value.

| Form (section) | Check | Reader | tomllib | Origin |
|---|---|---|---|---|
| `[dev]` + `merge.command = "guard.sh"` (dev.merge) | 0 | empty | guard.sh | PR 1277 |
| `[dev]` + `merge = { command = "guard.sh" }` | 0 | empty | guard.sh | PR 1277 |
| `dev = { merge = { command = "guard.sh" } }` | 0 | empty | guard.sh | PR 1277 |
| `["dev".merge]` / `[dev."merge"]` + `command = ...` | 0 | empty | guard.sh | PR 1277 |
| `["merge"]` / `['merge']` + `command = ...` (merge) | 0 | empty | g.sh | before 1277 |
| `[merge]#c` + `command = "g.sh #x"` | 0 | g.sh (cut) | g.sh #x | before 1277 |
| `[merge]#c` + `command = 'g.sh'` | 0 | 'g.sh' | g.sh | before 1277 |

The first five rows fail open: the check accepts, the reader says unset, the kit merges plain. The last two run a value the check never looked at: it skipped a header with `#` right after `]`, which the reader enters. A quoted key such as `"[x]" = 1` inside the table had the reverse effect: the check took it for a header and stopped looking, the reader did not.

The key is read from the default branch, so a PR cannot use this for its own merge. A config edit that looks like a no-op to anyone reading TOML (moving `command` under `[dev]`) would turn the guard off for every later merge, with no error.

## Fix

The reader treats every line that opens with `[` as a header. The check now accepts such a line only as a plain header (bare-key segments, blanks, an optional `#` comment) and refuses anything else: a quoted or escaped header, or a nested-array line. It also refuses, anywhere in the file, what the reader would misplace: a multi-line string (it can hide a header or hold one the reader enters), a blank other than space or tab, and a `\` in a key. Outside the merge table a key is judged by its full path (current table plus key), and any value on `dev` itself refuses. So `[dev]` + `merge.command`, `[dev]` + `merge = {...}` and `dev = { ... }` refuse like the dotted form.

An independent review of the first version found more fail-open input: nested-array lines, multi-line strings, `\u` escapes in keys and headers, a `dev = {` inline table spanning lines, and form-feed blanks. It also found one regression: a carriage return inside a header. All of them are now test rows. The reviewer's 44-case corpus gives identical results under macOS awk, GNU Awk 5.4.2 and mawk 1.3.4. Every input the check accepts now reads the same in the reader and in `tomllib`.

## Red run (new tests on the old code)

`lib/config/merge-command.sh` from `origin/master` with the new tests. The "carriage return inside the header" row passes here: the old code refused that form. It guards against the regression the review found in the first version of this fix.

```
Command: bash tests/run-all.sh --only test-merge-command
Exit: 1
Output:
  FAIL slug: kit.toml [dev] with merge.command refuses (exit 2), not unset
  FAIL check/reader differential (kit: [dev] then a dotted merge.command): refuses (exit 2)
  FAIL check/reader differential (kit: [dev] then an inline merge table): refuses (exit 2)
  FAIL check/reader differential (kit: top-level dev inline table): refuses (exit 2)
  FAIL check/reader differential (kit: quoted header ["dev".merge]): refuses (exit 2)
  FAIL check/reader differential (kit: quoted header [dev."merge"]): refuses (exit 2)
  FAIL check/reader differential (kit: header comment with no blank, # in the value): refuses (exit 2)
  FAIL check/reader differential (kit: header comment with no blank, single-quoted value): refuses (exit 2)
  FAIL check/reader differential (kit: a quoted key that looks like a header): refuses (exit 2)
  FAIL check/reader differential (legacy: quoted header ["merge"]): refuses (exit 2)
  FAIL check/reader differential (legacy: single-quoted header ['merge']): refuses (exit 2)
  FAIL check/reader differential (legacy: header comment with no blank, # in the value): refuses (exit 2)
  FAIL check/reader differential (legacy: a quoted key that looks like a header): refuses (exit 2)
  FAIL check/reader differential (kit: a nested-array line inside the table): refuses (exit 2)
  FAIL check/reader differential (kit: a nested-array line, then [dev] merge.command): refuses (exit 2)
  FAIL check/reader differential (kit: a multi-line string holding a header): refuses (exit 2)
  FAIL check/reader differential (kit: an escaped key under [dev]): refuses (exit 2)
  FAIL check/reader differential (kit: an escaped header): refuses (exit 2)
  FAIL check/reader differential (kit: a dev inline table over two lines): refuses (exit 2)
  FAIL check/reader differential (legacy: a form feed before the key): refuses (exit 2)
  FAIL check/reader differential (legacy: a multi-line string holding a command): refuses (exit 2)
  FAIL check/reader differential (legacy: an escaped header): refuses (exit 2)
test-merge-command: 145 passed, 22 FAILED of 167
Verdict: RED, as expected
```

## Green run

```
Command: bash tests/run-all.sh --only test-merge-command --time
Exit: 0
Output:
run-all: all 1 suites passed, 0 skipped for missing tooling
Verdict: PASS
```

```
Command: bash tests/run-all.sh --time
Exit: 0
Output:
run-all: all 25 suites passed, 0 skipped for missing tooling
Verdict: PASS
```

```
Command: bash tests/run-all.sh --only <suite>   (one run each)
Exit: 0
Output:
test-unified-kit-toml rc=0
test-mega-merge rc=0
test-wrap-merge rc=0
test-wrap-land rc=0
test-gate-opt-in rc=0
Verdict: PASS
```

## Negative controls

Both pass before and after the fix, so the fix does not over-refuse:

- A `[repo]` multi-line string array, `[dev]` keys, `[ dev.merge ]   # comment` and `command = "..."  # trailing` still read (exit 0).
- `[dev] merge_own_prs`, `[dev] lane = { ... }`, `[dev.wrap] merge_own_prs`, `[dev.gate] merge_gate` are not the merge table (exit 1).
- The repo's own `kit.toml` and `.kit.toml` and the operator `kit.toml` pass the check for both sections.
- 37 real `kit.toml` / `.kit.toml` files under the local workspace give the same check result before and after the fix, for both sections.
- Over-refusal this fix adds: any value on `dev` itself (`dev = { wrap = ... }`). The kit writes `[dev.*]` tables, so this form does not occur. A legacy `[wrap]` + `merge = ...` was already refused and is unchanged.

## Guard settings

`[dev.gate]` keys have one reader (`_kit_project_get`) and no separate check, so there is no check/runner split. An unreadable form (`[dev]` + `gate.proof_of_done = false`) reads as empty and falls back to the operator or kit-root value, so a project cannot switch a gate off that way. The same form cannot switch a default-off gate on either: it is ignored without a warning. That is a separate config-UX gap, outside this file.

## Rollback

Revert the commit. The change touches one shell function and its tests, and stores no state.
