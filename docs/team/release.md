# Releasing

Channel: GitHub Releases (consolelabs/devkit) and Claude Code plugin marketplace (kit@devkit)

## Steps

1. Confirm `bash tests/run-all.sh --all` is green via `.github/workflows/test.yml` (`gh workflow run test`) and run `/kit:kit-health` against `docs/reference/PHILOSOPHY.md`.
2. Bump `VERSION` and `.claude-plugin/plugin.json`, and move entries under `## [Unreleased]` in `CHANGELOG.md` into `## [<version>]`.
3. Generate or review release notes from `CHANGELOG.md` (for tagged changelog sections, `bash scripts/release-notes.sh <version>` per REL-02) and publish them on the GitHub Release (attaching any screenshots there rather than committing them under `docs/`).
4. Push the `v<version>` tag on `master`: `.github/workflows/release.yml` verifies the tag against `VERSION`, extracts the matching `CHANGELOG.md` section, builds a checksummed `git archive` tarball, and creates or updates the GitHub Release so `kit@devkit` serves the new version. To re-publish an existing tag, dispatch the workflow with the tag name.
5. On each machine that runs Codex, run `bash lib/codex/approve.sh update v<version>` from a devkit checkout. Codex is pinned to one commit, so it takes a release only here, and the same run approves the new hooks (`docs/reference/install.md`, "Codex plugin").
