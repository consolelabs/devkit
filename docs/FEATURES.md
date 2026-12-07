# Features

The canonical feature list for this kit is generated, not hand-written. It lives at [`reference/FEATURES.md`](reference/FEATURES.md).

```text
This page (docs/FEATURES.md)      The registry (docs/reference/FEATURES.md)
------------------------------    -----------------------------------------
Pointer, how the registry         Generated inventory of every shipped
works, how to refresh it          feature: path, kind, first tag, status
```

## How the registry works

- `bash lib/registry/feature-registry.sh generate` scans the repo (commands, agents, skills, hooks, `lib/` modules, scripts, tests) and rewrites `docs/reference/FEATURES.md` from the real tree, not from prose.
- `bash lib/registry/feature-registry.sh check` regenerates in memory and diffs: it fails if the committed file is stale. Ship-gate runs the same check on kit-repo pushes, so a new feature without a registry refresh cannot ship quietly.
- `docs/figures/MODEL.md` and `docs/figures/MANIFEST.tsv` play the same generated-and-checked role for the doc figures: `bash lib/system-design/doc-figures check` proves the PNGs match the model.

## Why a pointer page

Docs readers land on `docs/FEATURES.md` expecting a human-maintained list; the registry is the honest version. Keep the pointer stable so links from outside the repo (marketplace listings, blog posts, other Console Labs repos) never break when the inventory format evolves.

Related: [`product/ROADMAP.md`](product/ROADMAP.md) for what is planned, [`SYSTEM-DESIGN.md`](SYSTEM-DESIGN.md) for how the parts fit, [`README.md`](README.md) for the docs index.
