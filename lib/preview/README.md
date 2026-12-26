# preview

`bin/preview <branch>` builds the pages of one pushed branch and prints a link. Settings, limits and use: [`docs/reference/preview.md`](../../docs/reference/preview.md).

- `preview.sh`: fetch, `git archive`, clone of the packages, build, swap, link.
- `serve.mjs`: the server on 127.0.0.1. It holds the rules for names, pages, hidden files and links.

**Tests**: `bash tests/test-preview.sh` (no network, no browser).
