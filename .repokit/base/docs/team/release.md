# Releasing

Channel: (fill in where a release reaches users: GitHub releases, TestFlight, a package registry, an internal drop)

Write the channel on the line above (REL-04), then the steps below.

## Steps

1. Pick the version and move the tagged lines under `## [Unreleased]` in `CHANGELOG.md` to a new `## [<version>]` section.
2. Print the notes: `bash scripts/release-notes.sh <version>` (REL-02).
3. Tag, build and publish to the channel.
