# Verification -- review-ui-smell-pass

`/kit:review` Step 2 gains a diff-gated 8-point UI smell pass. It runs only when the changed files include UI or copy files, and each `ui-smell:` finding must cite `File: path:line` with a concrete `Fix:`. The frontmatter `description:` is unchanged, so the `kit-review` adapter and the listing budget do not move. `commands/review.md` dispatches no agents, so no agent prompt changed.

## Green run

```
Command: bash tests/test-meta-review-verifiers.sh
Exit: 0
Output:
=== /kit:review UI smell pass (diff-gated, 8 points) ===
  PASS review.md carries the UI smell pass section
  PASS UI smell pass is diff-gated on the changed-file list
  PASS UI smell pass is skipped on a non-UI diff
  PASS UI smell gate names .tsx
  ... (one PASS per extension: .jsx .html .css .scss .vue .svelte .swift .xib .storyboard)
  PASS UI smell point present: 1. Unmotivated decoration
  PASS UI smell point present: 2. Monospace eyebrows
  PASS UI smell point present: 3. Fake telemetry
  PASS UI smell point present: 4. Context leakage in copy
  PASS UI smell point present: 5. Performative copy
  PASS UI smell point present: 6. Card inception
  PASS UI smell point present: 7. Emojis used as icons
  PASS UI smell point present: 8. The "tasteful AI" cliche
  PASS UI smell findings use the ui-smell: finding-key prefix
  PASS UI smell output contract demands file:line and a concrete fix
  PASS UI smell section holds no em or en dash
=== Results ===
Passed: 236 / 236
All meta tests passed.
Verdict: PASS
```

```
Command: bash lib/registry/agent-skills.sh check
Exit: 0
Output:
agent-skills: 10 adapters fresh
Verdict: PASS
```

The assertions read only the extracted section (from `**UI smell pass` to `### Step 2b`), because `review.md` already holds `Fix:` and "smell" elsewhere and a whole-file grep would pass with the section deleted.

## Negative control

Each control ran through `lib/gate/negctl.sh`: green before, RED under the mutation, green after `git checkout HEAD -- commands/review.md`.

A missing smell point:

```
Command: bash tests/test-meta-review-verifiers.sh
Mutation: perl -i -ne 'print unless /^7\. Emojis used as icons/' commands/review.md
Exit: 1 (under mutation)
Output:
    FAIL UI smell point present: 7. Emojis used as icons (expected '0', got '1')
  Passed: 235 / 236
  Failed: 1
Restore: git checkout HEAD -- commands/review.md
Exit: 0 (green after restore)
Verdict: RED under mutation, control PASS
```

An em dash planted in the section:

```
Command: bash tests/test-meta-review-verifiers.sh
Mutation: perl -i -pe 's/^(6\. Card inception)/$1 <U+2014>/' commands/review.md
Exit: 1 (under mutation)
Output:
    FAIL UI smell section holds no em or en dash (expected '0', got '1')
  Passed: 235 / 236
  Failed: 1
Restore: git checkout HEAD -- commands/review.md
Exit: 0 (green after restore)
Verdict: RED under mutation, control PASS
```

A stale generated adapter (the description changed without `generate`):

```
Command: bash lib/registry/agent-skills.sh check
Mutation: perl -i -pe 's/Produces actionable TODOS\./Produces actionable TODOS and UI smells./' commands/review.md
Exit: 1 (under mutation)
Output:
  agent-skills: drift, run: bash lib/registry/agent-skills.sh generate
  Files generated/kit-review/SKILL.md and committed/kit-review/SKILL.md differ
Restore: git checkout HEAD -- commands/review.md
Exit: 0 (green after restore)
Verdict: RED under mutation, control PASS
```

## Not proven

- A live `/kit:review` run on a real UI diff and a real non-UI diff. The suite pins the prompt contract, not model judgement.
