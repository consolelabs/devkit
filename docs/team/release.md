# Releasing

Channel: GitHub Releases (consolelabs/devkit) and Claude Code plugin marketplace (kit@devkit)

## Versioning

SemVer (`MAJOR.MINOR.PATCH`): patch for fixes only, minor for backward-compatible additions, major for breaking changes.

| Field | Where | Rule |
|---|---|---|
| Version | `VERSION` and `.claude-plugin/plugin.json` | SemVer string, e.g. `2.4.0` |
| Tag | git | `v<MAJOR.MINOR.PATCH>` on the release commit |

## Compatibility matrix

| Part | Where the version lives | How it ships | Compatibility |
|---|---|---|---|
| Claude Code plugin (`kit@devkit`) | `.claude-plugin/plugin.json` | GitHub Release, marketplace | Claude Code with plugin support |
| Bash installer (`install.sh`) | `VERSION` | `git archive` tarball on the GitHub Release | Open: minimum bash and jq versions are not recorded |
| Codex plugin | `.codex-plugin/plugin.json` | Pinned to one commit by `lib/codex/approve.sh` | Takes a release only at step 5 below |

## Before you release

- All work is merged to the default branch on a clean tree.
- Every fragment in `changelog.d/` and every entry under `## [Unreleased]` in `CHANGELOG.md` starts with a lowercase tag (`- tag: summary`, REL-01).
- `bash scripts/check.sh` passes on the release commit.
- `gh` is signed in with tag and release permissions.

## Steps

1. Confirm `bash tests/run-all.sh --all` is green via `.github/workflows/test.yml` (`gh workflow run test`) and run `/kit:kit-health` against `docs/reference/PHILOSOPHY.md`.
2. Bump `VERSION` and `.claude-plugin/plugin.json`, and move entries under `## [Unreleased]` into `## [<version>]`: `bin/release <version>` does all of it. It first runs `scripts/fragments-rollup.sh`, which moves each `changelog.d/<slug>.md` bullet into `## [Unreleased]` (under `### Added`, `### Fixed` and so on) and deletes the folded files, then commits the deletions with the release. A failing rollup stops the release before anything moves. `bin/release <version> --dry-run` keeps the fragments. Preview the fold alone with `bash scripts/fragments-rollup.sh --keep`. Only a release PR edits `CHANGELOG.md`.
3. Generate or review release notes from `CHANGELOG.md` (for tagged changelog sections, `bash scripts/release-notes.sh <version>` per REL-02) and publish them on the GitHub Release (attaching any screenshots there rather than committing them under `docs/`).
4. Push the `v<version>` tag on `master`: `.github/workflows/release.yml` verifies the tag against `VERSION`, extracts the matching `CHANGELOG.md` section, builds a checksummed `git archive` tarball, and creates or updates the GitHub Release so `kit@devkit` serves the new version. To re-publish an existing tag, dispatch the workflow with the tag name.
5. On each machine that runs Codex, run `bash lib/codex/approve.sh update v<version>` from a devkit checkout. Codex is pinned to one commit, so it takes a release only here, and the same run approves the new hooks (`docs/reference/install.md`, "Codex plugin").

## If a release stops partway

- Before merge: fix the cause on the release branch and re-run checks.
- After merge, before tag: pull the default branch, create the annotated tag on the merge commit and push it.
- Bad release already published: ship a new patch release. Never move or delete a pushed release tag.
