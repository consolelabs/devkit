<!-- kit:agents-pointer v1 -->
# AGENTS.md

This repo uses devkit. Full contract, advisory (nothing forces you to read it, read it before your first task): ~/.claude/devkit/AGENTS.md or https://github.com/consolelabs/devkit/blob/master/AGENTS.md

## Kit defaults (apply only where this repo states no rule of its own)

A rule this repo states, below or in its docs, wins over the matching default here, including when it allows what a default would stop.
1. Size the work. Small is the default: up to 200 changed lines, none of the risks below. Build it in the session with a test that fails without it, get one fresh review, open the PR; no spec. Normal (a spec first): larger, or an open design question. Full: auth, authz, hooks, data model, data loss, audit or security, an external provider, an API contract, or a migration.
2. A change to behavior or state needs a recorded proof of done before it merges: a `## Proof` section in the pull request text, or a file under docs/verification/.
3. Work on a branch and open a PR. Never push to main.
4. Stop and ask a human before: an architecture or interface change, which file is canonical, weakening a test or guardrail, a lighter lane, secrets or access.

No kit on this machine: the defaults still apply, nothing enforces them. Ask a human to install it: clone https://github.com/consolelabs/devkit, review install.sh, then run it (never pipe it to a shell)
