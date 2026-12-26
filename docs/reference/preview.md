# preview: see the pages of a branch before a merge

`bin/preview <branch>` builds the pages of a pushed branch and prints a link to them, with the short commit. The owner of a repo opens the link and sees the screen before a review or a merge.

```text
$ preview feat/new-start --to /settings
http://127.0.0.1:18450/_p/feat-new-start?to=/settings  (3f2a91c, 9 s)
```

| Command | What it does |
|---|---|
| `preview <branch>` | Builds the newest commit of the branch on `origin` and prints the link |
| `--app <name>` | Picks the app when `kit.toml` has more than one |
| `--to /page` | The page the link opens |
| `--install` | Installs the packages of the branch in its own folder. Use it when the command says that the lockfile differs |
| `preview --list` | The previews: link, branch, commit, time of the build |
| `preview --stop` | Ends the server. The next preview starts it again, also after a restart of the computer |
| `preview --clean` | Ends the server and deletes the folders of this command, nothing else |

It needs `node`, `jq`, `curl` and `git`.

## Settings

One block per app in the `kit.toml` of the repo. The command reads the file of the main checkout, never the one of the branch. All folders start at the top of the repo. A value cannot hold `#` or `"`.

```toml
[dev.preview.web]
paths   = ["apps/web", "packages/ui"]          # what the build needs; empty: the whole repo
build   = "npx vite build --outDir dist"       # runs in the folder that holds node_modules
out     = "apps/web/dist"                      # must hold an index.html after the build
modules = "apps/web/node_modules"              # the installed packages; empty: none
install = "npm ci"                             # what --install runs
env     = ["VITE_API_URL"]                     # variables the build may see
base    = ""                                   # start of the link; empty: http://127.0.0.1:<port>
```

The port is `[preview] port` in your own `~/.config/devkit/kit.toml` (18450 when unset).

**A private address in front:** point your private network's HTTPS proxy at `http://127.0.0.1:18450` and put its address in `base`, in your own file under `[preview.web]`.
The command itself never changes network settings, never opens a tunnel and listens on 127.0.0.1 only. It answers to the names 127.0.0.1, localhost and the host of `base`, nothing else. Everyone who can reach that address sees all previews.

## What to know

- **A build runs code of the branch with your rights.** It can read your files. So the command builds only branches of `origin`, never a pull request of a fork. The build sees `PATH`, `HOME` and the names under `env`, no tokens from your shell.
- One browser shows one branch at a time: the link sets a cookie, and the last link you opened wins in every tab. Each answer names its commit in the header `x-preview-commit`.
- The installed packages come from the main checkout as a clone (APFS, Btrfs, XFS). On a disk without clones the command makes a full copy and says so. It never links them, because a build could then change them.
- When a build fails, the page before it stays. The server has no API behind it, so give the app sample data in the build.

## With the UI check

`kit:ui-acceptance-verifier` takes the link as its preview URL. In `scenario.json` use the local link, even when `base` is set:

- `target.url`: the link, `target.allow_hosts`: `["127.0.0.1"]`, `target.allow_loopback`: `true`
- `identity`: `{ "header": "x-preview-commit" }`, so a preview of another commit is refused
- the first step of each scenario: `goto` `/_p/<name>?to=/page`, because each one starts without the cookie. The `<name>` must be the one in `target.url`: the commit is checked for that link only
