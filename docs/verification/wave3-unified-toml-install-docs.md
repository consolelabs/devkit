# Verification: Wave 3 (unified kit.toml + install hardening + product/arch docs)

One wave, two builder branches merged on `feat/wave3-unified-toml-install-docs`.
(a) Wave 3A `w3a/unified-kit-toml-install` @ `a1ede369`: unified repo-root `kit.toml`
(`[repo]` Repokit settings beside `[dev.*]` kit keys, `maintainers`, `MRG-06` waiver
retired), shipped defaults moved to `defaults/kit.toml`, `repokit.toml` and the split
`.kit.toml` removed, `install.sh` state-machine hardening.
(b) Wave 3B `w3b/product-docs-system-design` @ `19fd5bea`: product docs parity set,
`docs/SYSTEM-DESIGN.md` Rev F with four contract state machines, verified 2x UML PNGs.
Merge `0a0c0e4b` had zero conflicts; the two branches touched disjoint files.

## Green run (merged tree)

| Check | Command | Exit | Result |
|---|---|---|---|
| repokit harness | `go run ./cmd/repokit check <repo>` | 0 | `Level: M2 enforced`, `31 of 32 pass, 1 waived` (only `BLD-05` waived) |
| install state machine | `bash tests/test-install-state-machine.sh` | 0 | `PASS=79 FAIL=0` |
| unified kit.toml | `bash tests/test-unified-kit-toml.sh` | 0 | `PASS=21 FAIL=0` |
| guard hardening | `bash tests/test-guard-hardening.sh` | 0 | `PASS=130 FAIL=0` |
| repokit harness tests | `bash tests/test-repokit-harness.sh` | 0 | `11 / 11` |
| agent skill adapters | `bash tests/test-agent-skills.sh` | 0 | `56 passed, 0 failed` |
| doc figures | `bash tests/test-doc-figures.sh` | 0 | `54 passed, 0 failed` |
| tenant/path scan | `bash tests/test-no-personal-paths.sh` | 0 | `7 / 7` |
| bash 3.2 parse | `bash tests/test-bash32-parse.sh` | 0 | 275 shipped shell files parsed |
| repo gate | `bash scripts/check.sh` | 0 | `check: all clear` (meta `946/946`) |
| figures manifest | `bash lib/system-design/doc-figures check` | 0 | `ok (15 figures)` |
| feature registry | `bash lib/registry/feature-registry.sh check` | 0 | `docs/reference/FEATURES.md is fresh` |
| meta suite | `bash tests/test-meta.sh` | 0 | `946 / 946` |

Exported 2x UML PNGs under `docs/figures/` (all valid PNG magic `89504e47`, unique
md5, over 10 KB, visually inspected non-blank, listed in `MANIFEST.tsv`):

| PNG | Dimensions |
|---|---|
| `docs/figures/sm-wrap-worktree.png` | 2812 x 1168 |
| `docs/figures/sm-gate-ledger.png` | 1876 x 1292 |
| `docs/figures/sm-classify.png` | 2292 x 1072 |
| `docs/figures/sm-install.png` | 1942 x 968 |

## Negative controls (must go RED)

```
Command: cp tests/test-install-state-machine.sh <master worktree>/tests/ && \
         (cd <master worktree at 0f35aef8> && bash tests/test-install-state-machine.sh)
Exit: 1
Output:
  PASS=41 FAIL=38
  NOT ok - the caller's directory gets no .claude/rules
  NOT ok - install over {"hooks": { (exit 5, want 1)
  NOT ok - install over {} {} (exit 0, want 1)
  NOT ok - --uninstall --bogus-flag (exit 0, want 64)
  NOT ok - --uninstall --with stats (exit 0, want 64)
  NOT ok - kit.toml links to the shipped defaults
  NOT ok - the kit's CLI shims are gone
  (+31 more of the same class)
Verdict: RED, as expected (the 38 failures are exactly the Wave 3 contract
  master lacks: hardened exit codes, owned uninstall, atomic settings
  writes, no CWD .claude/rules, defaults/kit.toml linkage)
```

```
Command: bash lib/system-design/doc-figures check   (with one MANIFEST row removed, then restored)
Exit: 1
Output: sm-wrap-worktree: in the model, not in MANIFEST.tsv (run render)
Verdict: RED, as expected (restored row -> check ok, 15 figures)
```

```
Command: bash tests/test-no-personal-paths.sh   (temp-repo negative control, same run)
Exit: 0
Output:
  ok - negative control: strict scan flags planted tenant names (first, middle and last pattern)
  ok - negative control: monitor name flags in live docs, exempt in dated records
Verdict: planted strict token and planted bare monitor name both flagged
```

## Rollback

Everything ships inside one PR; nothing touches a live service or data store.
Before merge: close the PR and delete `feat/wave3-unified-toml-install-docs`.
After merge: `git revert -m 1 <merge-sha>` on master. The two builder commits
(`a1ede369`, `19fd5bea`) touch disjoint files and revert independently; the
consumer-facing change is additive (one `kit.toml`, `defaults/kit.toml`,
docs only), so a rollback restores the previous split-config behavior.

## Integration notes

- `docs/reference/FEATURES.md` needed no regeneration after the merge
  (`feature-registry.sh check` already fresh on both branches).
- One renderer fix landed on the 3B side before integration: an unquoted
  `key: value` inside a uml block's `review` list item silently skipped the
  `sm-classify` sheet; quoting the item restored it.
- `tests/test-doc-figures.sh` expected-id list updated for the four new
  `sm-*` figures (11 -> 15 ids).
- `docs/figures/MODEL.md` holds the four `sm-*` sheet texts verbatim from
  `docs/SYSTEM-DESIGN.md` Rev F; the manifest digest pins the copy so a
  sheet edit without a re-render fails `doc-figures check`.
