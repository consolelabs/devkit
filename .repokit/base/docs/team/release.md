# Releasing

Channel: (fill in where a release reaches users: GitHub releases, TestFlight, a package registry, an internal drop)

Write the channel on the line above (REL-04), then fill in the sections below for this repo.

## Versioning

SemVer (`MAJOR.MINOR.PATCH`): patch for fixes only, minor for backward-compatible additions, major for breaking changes.

| Field | Where | Rule |
|---|---|---|
| Version | (e.g. `package.json`, `Cargo.toml`, build ldflags) | SemVer string, e.g. `0.2.0` |
| Tag | git | `v<MAJOR.MINOR.PATCH>` on the release commit |

## Compatibility matrix

List each deliverable shipped from this repo, where its version lives and what works with what. Mark unknown gaps explicitly under Open instead of guessing.

| Part | Where the version lives | How it ships | Compatibility |
|---|---|---|---|
| (main artifact) | (file or tag) | (channel) | (compatibility note) |

## Before you release

- All work is merged to the default branch on a clean tree.
- Every fragment in `changelog.d/` and every entry under `## [Unreleased]` in `CHANGELOG.md` starts with a lowercase tag (`- tag: summary`, REL-01).
- `bash scripts/check.sh` passes on the release commit.
- `gh` is signed in with tag and release permissions.

## Steps

1. Pick the version (`X.Y.Z`). Fold the `changelog.d/*.md` fragments (not `README.md`) and any tagged lines under `## [Unreleased]` into a new `## [X.Y.Z] - YYYY-MM-DD` section of `CHANGELOG.md`, and delete the folded fragments. `bash scripts/release-notes.sh Unreleased` previews them first. Only this release PR edits `CHANGELOG.md` (`changelog.d/README.md`).
2. Print the user-facing release notes: `bash scripts/release-notes.sh X.Y.Z` (REL-02; omits `dev:` lines).
3. Open and merge the release PR, then tag the merge commit (`git tag -a vX.Y.Z -m "Release vX.Y.Z"` and `git push origin vX.Y.Z`).
4. Build, verify checksums (`SHA256SUMS`), and publish artifacts to the channel named above.

## If a release stops partway

- Before merge: fix the cause on the release branch and re-run checks.
- After merge, before tag: pull the default branch, create the annotated tag on the merge commit and push it.
- Bad release already published: ship a new patch release. Never move or delete a pushed release tag.
