# Docs engine stamp for the repokit-docs workflow

The scheduled `repokit-docs` run 50762484795 on master failed at "Run doc precheck" because `kit.toml` had no `[docs.engine]` table. Checked with repokit v0.11.0, the release and checksum `.github/workflows/repokit-docs.yml` pins, from master at 6f093e45.

`repokit doc stamp --init` generated both changes: the `[docs.engine]` table appended to `kit.toml`, and `.repokit/doc-state.json`. Neither was edited by hand.

## Negative control: master without the stamp

Command: `repokit doc precheck --manifest "$RUNNER_TEMP/doc-manifest.json"`
Exit: 2
Output:
```
repokit: doc precheck: no [docs.engine] table in kit.toml; run repokit doc stamp --init
See https://github.com/consolelabs/repokit/blob/main/docs/manual/troubleshooting.md#doc-state-missing
```
Verdict: RED (the same failure as the scheduled run)

## With the stamp committed

Command: `repokit doc precheck --manifest "$RUNNER_TEMP/doc-manifest.json"`
Exit: 1
Output:
```
doc precheck: quiet (nothing to sync); 1 commits, 2 files since 6f093e4
```
Verdict: PASS (the workflow maps exit 1 to `wake=false` and ends green)
