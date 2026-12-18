# docdrift

Tier 1 path check of the `kit:doc-audit` (formerly `kit:doc-drift`) audit loop. `refcheck.sh` reads living docs and prints one row per path reference that does not resolve. It is mechanical and costs no model tokens. `external.sh` checks a diff against public docs that live outside the repo (below).

The skill that drives it is `skills/doc-audit/SKILL.md` (process step 3); the pattern is `docs/patterns/audit-loop.md`.

## Use

```
bash lib/docdrift/refcheck.sh scan --repo /path/to/repo
bash lib/docdrift/refcheck.sh scan --repo . --docs README.md --docs ':(glob)tools/*/README.md'
```

Output is TSV: `doc`, `line`, `kind` (`tick` or `link`), `ref`, then a `SUMMARY` line with the doc, ref and dead counts. Only dead refs are printed, so an empty body is a clean scan. Exit is 0 whenever the scan ran.

`--docs` takes a git pathspec and repeats. The default item set is the living-doc pathspec in the skill (a `:(glob)` pathspec is required: a bare `docs/*.md` matches recursively and pulls in dated records).

## What counts as a reference

| Form | Judged when | Resolved against |
|---|---|---|
| backticked token (`tick`) | it holds a `/` and its first segment is a top-level entry of this repo | repo root, then each ancestor directory of the doc |
| markdown link target (`link`) | it is relative (not a URL, `mailto:` or `#anchor`) | the doc's own directory |

A ref exists when it is a tracked file or directory, or is present on disk. A trailing `:LINE` or `:LINE-LINE` and any `#anchor` are stripped first.

## What it skips

Fenced code blocks, URLs, absolute paths, and any token with a placeholder character (`<` `>` `*` `$` `~` `{` `}` `|` `=` `,` `;` quotes, parens) or an `...` ellipsis. The first-segment rule drops paths into sibling repos, vendor trees and gitignored local files. That is the point: a hand-rolled version of this check returned about 900 hits on one repo, nearly all of them these.

## What it will not do

It never writes. It never leaves the repo it is pointed at. It does not check inventory tables, counts, or flags; those are the other Tier 1 bullets of the skill.

## External public docs: `external.sh`

`/kit:docs` and `/kit:ship` run `bash lib/docdrift/external.sh check --repo . [--run-sync]` for a repo that keeps user-facing docs outside itself: a sibling website's `content/docs/`, `public/setup.md`, `public/llms.txt`, or a public shell repo's `README.md` and `skills/`. A repo that declares no target gets no output and exit 0, so existing adopters see no change.

Declare one table per target in the repo's `kit.toml` (`[[docs.external_targets]]` without `dev.` and the legacy `.kit.toml` are read too; a `[dev.docs.external_targets.<name>]` table takes its name from the key):

```toml
[[dev.docs.external_targets]]
name     = "runnerpool-web"
repo     = "acme/runnerpool-web"   # owner/name; with no path the checkout is the sibling ../runnerpool-web
# path   = "../runnerpool-web"     # or an explicit checkout, absolute or relative to this repo's root
paths    = ["content/docs/*.md", "public/setup.md", "public/llms.txt"]
sync_cmd = "bash scripts/sync-docs.sh --check"   # optional
required = false                                 # default false
```

| Key | Meaning |
|---|---|
| `name` | short id in every finding; defaults to the table key, then the path or repo name |
| `path` / `repo` | the checkout. `repo` makes no network call; it names the sibling directory and the `gh repo clone` fix |
| `paths` | globs inside the checkout. `*` also crosses `/`, a directory name means its whole tree, an absolute or `..` entry is a `CONFIG` error, a glob that matches nothing is a finding |
| `sync_cmd` | one simple command (no `;` `&` `|` `<` `>` backtick `$(`), split on spaces and run directly with no shell, only under `--run-sync`, from this repo's root, with `KIT_DOCS_TARGET_DIR` and `KIT_DOCS_TARGET_NAME` exported. Non-zero is drift. No timeout. **Trust:** `--run-sync` runs code from this checkout (the command and the script it names), with the same trust as the test suite `/kit:ship` already runs, so use it only on a branch you wrote or reviewed. It runs only from a tracked, unmodified, non-symlink `kit.toml`, so what runs is what the PR shows. |
| `required` | `true`: a missing checkout, missing paths, a failed `sync_cmd` or a missing token is `DRIFT` and exit 1. `false`: the same is a `WARN` and exit 0, so an offline clone still passes. `--strict` makes warnings fail too |

Synced means: every user-facing token the diff `base..HEAD` adds appears (fixed string) in some file the target's `paths` match. Tokens come from added lines only, which keeps the check quiet and deterministic.

| Kind | Read from |
|---|---|
| `flag` | a quoted `"--name"` or a case pattern `--name)` in code (not tests, `docs/`, markdown; `--help` and `--version` skipped) |
| `endpoint` | a route literal such as `get("/v1/jobs")` or `@Post('/v1/jobs')` in code |
| `mcp` | the name in `registerTool("x")`, `server.tool("x")`, `addTool("x")` in code |
| `config` | a `KEY=` line in `.env.example`, `*.example.*`, `defaults/*.toml` |
| `changelog` | a backticked `--flag`, `UPPER_SNAKE` env name or `/endpoint` in a `CHANGELOG*.md` entry |

A prose-only change carries no token, so `/kit:docs` reads each target's files for what the checker cannot see. `--base` defaults to `origin/HEAD`, then `origin/main`, `origin/master`, `main`, `master`; with no base ref the token check is skipped with a `WARN`.

Output is TSV `<status>\t<target>\t<kind>\t<detail>` (`OK`, `WARN`, `DRIFT`, `CONFIG`) and a `SUMMARY` line. Exit 0 clean or warn only, 1 any `DRIFT` or `CONFIG`, 2 bad usage. A `CONFIG` row (bad `required`, no `path` or `repo`, empty or escaping `paths`, a compound `sync_cmd`) always blocks. Tests: `tests/test-docdrift-external.sh`.
