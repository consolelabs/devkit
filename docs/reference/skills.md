# Skills (Claude-triggered)

Skills have no slash command. Claude loads one when your intent matches its description. The hook inventory lives in [`hooks.md`](hooks.md), every command in the [command reference](../MANUAL.md#command-reference-the-kit-invokes-these-from-your-intent-you-rarely-type-them), and every agent in the [agents table](../MANUAL.md#agents-dispatched-not-invoked). The generated one-row-per-feature view is [`FEATURES.md`](FEATURES.md).

| Skill | What it does |
|-------|-------------|
| backlog-audit | Audits a repo's `_meta/BACKLOG.md` Active queue (audit-loop instance, general-purpose): row `Status` verdicted against its `Target artifact` spec's own `Status:` header or a git-log match, fixes behind a PR gate |
| backlog-reconcile | Alias stub (`disable-model-invocation: true`) for `backlog-audit` |
| doc-audit | Whole-estate doc audit (audit-loop instance): enumerates every living doc, verdicts each claim against the live repo, fixes drift behind a PR gate |
| doc-drift | Alias stub (`disable-model-invocation: true`) for `doc-audit` |
| ci-drift | Whole-estate CI audit (audit-loop instance): enumerates every workflow + GitHub-side state (enabled, secrets/vars, runners, releases, environment policy), verdicts each against the live repo, fixes drift behind a PR gate |
| repo-audit | Whole-repo decay audit (audit-loop instance, general-purpose): detectors over one checkout (unreferenced doc, stale staging drop, record parked in a control surface, log past its documented budget, large cold gitignored dir), each finding carrying its evidence inline, `git mv` the only fix it ever applies, PR-gated. Repo-scoped: the machine surface belongs to ops-toolkit `tools/disk-reclaim` |
| repo-hygiene | Alias stub (`disable-model-invocation: true`) for `repo-audit` |
| get-api-docs | Fetches curated API docs via Context Hub before coding |
| loop-engineering | Designs a new bounded loop for the kit's orchestration: the gate (should this be a loop), then the anatomy (artifact / scanner / reviser / stop condition) on the generic bounded-revise engine |
| memory-tidy | Audits a repo's `.claude/memory` store: evidence-gated verdicts, PR-gated merges/deletions, index rebuild (judgment half of `stats memory-sweep`) |
| skill-review | Reviews + promotes skill drafts staged by skill-curator |
| stats | Queries/renders the ledger read plane (kept out of the stats library dir so it actually installs) |
| system-design | Owns a repo's `docs/SYSTEM-DESIGN.md` and renders it as a UML drawing set with the delta against a base ref marked new, changed or removed (engine: `lib/system-design/`) |

## Command adapters for other runtimes

`kit-wrap`, `kit-ship`, `kit-verify`, `kit-docs`, `kit-review`, `kit-retro`, `kit-grill`, `kit-think`, `kit-design`, `kit-debug`, `kit-execute`, `kit-spec`, `kit-spec-critique`, `kit-greenlight` and `kit-slop-stripper` are not in the table above. They are generated skills that let Antigravity, Codex and Devin run the matching `/kit:<name>` command (`kit-slop-stripper` runs the `kit:slop-stripper` agent file). Claude Code does not load them. Details: [`agent-runtimes.md`](agent-runtimes.md#lifecycle-command-adapters-integrationsagent-skills).

<!-- provenance: ADR-0034 -->
