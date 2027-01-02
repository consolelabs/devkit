# Worker spec template

A bot (or a person) writes the task, the scope and the Done line. The kit lines below replace the restated method: a worker spec calls kit steps by name and never copies their text. Design and evidence: `docs/design/kit-orca-unified-lifecycle.md` sections 5 to 7. `<...>` marks a field the author fills.

The same lines run in an Orca worker (`worker-start --agent <agent>`), in a plain Claude Code session (builder steps 1 to 6), or as the prompt `lib/queue/orchestrate.sh` hands to `harness_argv <vendor>`.

## Shared head (every builder)

```text
Kit root: K=$(cd -P "$(dirname "$(command -v gate)")/.." 2>/dev/null && pwd) && test -f "$K/commands/execute.md" || { echo 'kit bin/ not on PATH'; exit 1; }
Lane: <tiny|small|normal|full|bug>
Spec: <repo>/docs/specs/SPEC-<NNN>-<slug>.md (Status: VALIDATED), or the task text below for tiny or small
Base: origin/<default branch>
Done: <one observable outcome>
Never: push to <default branch>, force-push, delete files, add AI co-author trailers, request independent-check.
Hooks and gates: a PR that edits hooks or gates carries one risky change only.
Commits: conventional `type(scope): subject`; no wave, phase, PR-number or v0.x tokens in the subject; no AI Co-Authored-By trailers.
Report: worker_done and the PR body open with the Result card (Verdict, Proof, Risk, Needs Han, Shape), one sentence per line, STE-lite: verdict first, short plain sentences, no em or en dashes.
```

`HOME` is not a safe way to find the kit: an Orca Claude worker runs with a per-profile `HOME`. The kit's `bin/` must be on `PATH` (`install.sh` does not put it there); if it is not, the line stops with `kit bin/ not on PATH` instead of pointing `K` at the wrong folder.

## Claude worker (`--agent claude`)

```text
1. Run /kit:execute SPEC-<NNN>. Commit the build. If a task still FAILs after its 2 fix rounds, stop and report it in worker_done.
2. Run kit:slop-stripper as a subagent with base `git merge-base origin/<default> HEAD`. Commit its edits as `refactor: strip slop`. Put its final Verdict line in worker_done.
3. Run `bash "$K/lib/gate/battery-gate.sh" . origin/<default>`. On RUN, run /kit:final-review and commit the lead fixes; on SPLIT, split before review; on SKIP, run the light pass from "$K/policy/review-policy.toml".
4. Write the changelog fragment (`changelog.d/<slug>.md`, tagged bullets) and update the docs the diff touches. Run `bin/test-affected`. Rebase on origin/<default> (`bin/wrap rebase <worktree>`), re-run `bin/test-affected` on the rebased head, then run `bash tests/run-all.sh --changed` once (it adds the always-on lints; `bin/test-affected` passes are cache hits there). Then push the branch and open the PR with Proof and a negative control (/kit:ship steps for the PR body; no version bump unless the spec says so).
5. Wait for CI. On red, run /kit:greenlight <PR>; after each fix commit run /kit:verify SPEC-<NNN>, then push.
6. Send worker_done when CI is green and no more commits are planned. Name the PR and its head SHA.
```

## Non-Claude worker (`--agent antigravity|devin|codex`)

```text
1. Read "$K/commands/execute.md" to its last line and follow it (or use the kit-execute skill if listed). Where it says to dispatch a kit:<agent> subagent, read "$K/agents/<agent>.md" and run it as a separate pass; label every such result "self-checked, not independent". Commit the build.
2. Read "$K/agents/slop-stripper.md" to its last line (or use the kit-slop-stripper skill if listed). Apply it as one separate pass over `git diff $(git merge-base origin/<default> HEAD)...HEAD`. Commit its edits as `refactor: strip slop`. Put its final Verdict line in worker_done.
3. Skip /kit:final-review. The Claude review worker runs it.
4. Write the changelog fragment (`changelog.d/<slug>.md`, tagged bullets) and update the docs the diff touches. Run `bin/test-affected`. Rebase on origin/<default> (`bin/wrap rebase <worktree>`), re-run `bin/test-affected` on the rebased head, then run `bash tests/run-all.sh --changed` once (it adds the always-on lints; `bin/test-affected` passes are cache hits there). Then push the branch and open the PR with Proof and a negative control.
5. Wait for CI. On red, read "$K/commands/greenlight.md" to its last line and follow it; after each fix commit, follow "$K/commands/verify.md" (kit-verify skill) and report "self-checked", never PASS; then push.
6. Send worker_done when CI is green and no more commits are planned. Name the PR and its head SHA.
```

In a repo other than the kit, `bin/test-affected` becomes that repo's own diff-scoped check, the `run-all --changed` step its pre-PR check, and the changelog fragment follows that repo's changelog rule.

## Review worker (other family than the builder)

```text
Review PR <owner/repo#N> under "$K/policy/review-policy.toml" and "$K/docs/standards/review.md". Start when the PR opens; do not wait for CI.
1. Pick the lane from "$K/policy/review-policy.toml" (`mechanical` skips AI review, `light` at or under `size.light_max_lines` with no `always_full` area uses 1 pass with `subagents = false`, `full` for everything else; split over `size.split_over_lines`). List every blocker from `[blockers] kinds` together in one pass; everything else is a note. Post the list on the PR.
2. If the builder was not Claude and you are Claude: run /kit:final-review on the PR branch (target <owner/repo#N>) in the same pass.
3. Enforce `[rounds] max` from "$K/policy/review-policy.toml": the builder answers with fix commits in one round, and round 2 uses the same reviewer for fixes only. A blocker still open after the cap means the builder cuts what fails; do not open a third round.
4. When CI is green and no more commits are planned, take the live head: <sha> = headRefOid. Re-run the PR's proof command and its negative control yourself. Both must behave as the PR says.
5. On pass: repokit pr record-review <owner/repo#N> --sha <sha> --description "<what you re-ran>" --reviewer-provider <your agent>.
6. On fail: post findings on the PR; record nothing.
```

A new commit voids a recorded pass on an older SHA, so every step that edits code (strip, review fixes, greenlight fixes) runs before step 4.

## Wrap verbs

After the PR is green and reviewed, the bot lands it with `bin/wrap` (`wrap.sh --help` is the full text). One verb per job:

| Verb | Job |
|---|---|
| `scan` | report every repo's state, read-only |
| `session` | one read-only gather of what a session touched |
| `apply` | tidy a repo: pull, stray commits, merged worktrees (dry run by default) |
| `sweep` | `apply` over every repo under the configured roots |
| `merge` | merge one own green PR |
| `land` | publish, open the PR, wait for checks, merge and tidy one worktree |
| `start` | start one hand-made worktree on a branch |
| `ship` | `start --carry`, commit the named paths, then `land` |
| `log` | append one line to the wrap log |
| `default-branch` | print the repo's default branch |
| `knowledge-root` | print the fenced knowledge dir |
| `follow-mode` | print step 10's mode and lanes |
| `deploy-wait` | wait for a push deploy on a sha |
| `stage` | stage a candidate for distill |
| `rebase` | rebase a worktree onto origin/<default>, safe conflicts only |
| `flick-7b` | step 7b's flick shadow call |
