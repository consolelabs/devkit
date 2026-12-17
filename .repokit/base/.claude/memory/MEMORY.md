# Lessons

Durable repo lessons, one line each. Read matching notes before related work.

Add a lesson as `.claude/memory/<slug>.md` with YAML `name` and `description` frontmatter (<=1,200 chars, no personal names/dates), then append `- [Title](slug.md): one sentence` below. Keep this index <=10,000 chars.

- [Guards match command text](guards-match-command-text.md): a guard reads the text, so test the exact words and keep CI as the wall.
- [Checks go stale after a CI-rule change](checks-go-stale-after-ci-rule-change.md): re-run or update the branch after a base rule changes.
- [CI=true in tests](ci-true-in-tests.md): run the tests with CI=true before a push.
- [Queued runs missing from gh run list](queued-runs-missing-from-gh-run-list.md): a missing check is pending, not green.
- [A negative control must compile](negative-control-must-compile.md): a RED from a build failure proves nothing, so read the output lines.
