#!/usr/bin/env bash
# kit-verb: preview | builds the pages of one pushed branch and prints a link served from this computer
#
# preview.sh -- git archive of the commit into a temp folder, a clone of the installed packages, one build,
# the output in a folder per branch, one small server (serve.mjs) for all of them. Entry: bin/preview.
# Settings: one [dev.preview.<app>] block per app in the kit.toml of the main checkout (docs/reference/preview.md).
set -euo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/config/kit-config.sh
source "$SELF_DIR/../config/kit-config.sh"
# shellcheck source=lib/config/data-path.sh
source "$SELF_DIR/../config/data-path.sh"
# shellcheck source=lib/host/atomic-mkdir.sh
source "$SELF_DIR/../host/atomic-mkdir.sh"

usage() {
  cat <<'TXT'
usage: preview <branch> [--app <name>] [--to /page] [--install]
       preview --list | --stop | --clean

Builds the pages of one pushed branch and prints a link and the commit.
  --app <name>  the [dev.preview.<name>] block in kit.toml (needed when there is more than one)
  --to /page    the page the link opens
  --install     install the packages of the branch, in its own folder
  --list        the previews: link, commit, time of the build
  --stop        end the server
  --clean       end the server and delete the folders of this command, nothing else

A build runs code of the branch with your rights; your sign-in files under HOME
can be read by it. So only a branch of the remote "origin" is built, never a
pull request from a fork.
TXT
}
die() { echo "preview: $*" >&2; exit 1; }
note() { echo "note: $*" >&2; }

ROOT="$(kit_data_path cache preview)"
PORT="$(kit_config_get_root preview.port 18450)"
LOCAL="http://127.0.0.1:$PORT"
MARK=".devkit-preview"
get() { curl -fsS --noproxy '*' --max-time 5 "$@" 2>/dev/null; }

# The folder of this command. The mark is what lets --clean delete in it.
open_root() {
  if [ ! -f "$ROOT/$MARK" ]; then
    [ -z "$(ls -A "$ROOT" 2>/dev/null)" ] || die "$ROOT holds files of something else"
    mkdir -p "$ROOT" && : > "$ROOT/$MARK"
  fi
  mkdir -p "$ROOT/sites" "$ROOT/builds" "$ROOT/logs" "$ROOT/locks"
}

# The pid of our own server on the port. Exit 1: nothing there, or it is not ours. Exit 3: ours, but another version.
server_pid() {
  local folder code pid want
  read -r folder code pid <<< "$(get "$LOCAL/_p/" || true)" || true
  [[ "${pid:-}" =~ ^[0-9]+$ ]] || return 1
  want="$(node "$SELF_DIR/serve.mjs" id "$ROOT")"
  [ "$folder" = "${want% *}" ] || return 1
  case "$(ps -ww -o args= -p "$pid" 2>/dev/null)" in *"serve.mjs run "*) ;; *) return 1 ;; esac
  echo "$pid"
  [ "$code" = "${want#* }" ] || return 3
}
stop_server() {
  local pid
  pid="$(server_pid)" || [ $? -eq 3 ] || return 1
  kill "$pid"
  for _ in $(seq 50); do kill -0 "$pid" 2>/dev/null || return 0; sleep 0.1; done
  die "the server (process $pid) does not stop"
}
start_server() {
  server_pid >/dev/null && return 0
  stop_server || true
  node "$SELF_DIR/serve.mjs" start "$ROOT" "$PORT"
  for _ in $(seq 50); do server_pid >/dev/null && return 0; sleep 0.1; done
  die "the server does not start on port $PORT; is it in use? Set another one under [preview] port in $(kit_config_operator)"
}

holder() { cat "$ROOT/locks/$1/pid" 2>/dev/null || true; }
alive()  { [ -n "$1" ] && kill -0 "$1" 2>/dev/null; }
# One build per name at a time, the fetch included: the later call always ends with the newer commit.
take_lock() {
  local lock="$ROOT/locks/$1" pid tries=0
  until atomic_mkdir "$lock" 2>/dev/null; do
    pid="$(holder "$1")"
    # The process that held it is gone. Only one waiter removes the lock, and it looks again first.
    if [ -n "$pid" ] && ! alive "$pid" && atomic_mkdir "$lock.old" 2>/dev/null; then
      pid="$(holder "$1")"; if [ -n "$pid" ] && ! alive "$pid"; then rm -rf "$lock"; fi
      rmdir "$lock.old"; continue
    fi
    [ "$tries" -ne 0 ] || note "another build of this branch runs, waiting for it"
    tries=$((tries+1)); [ "$tries" -le 600 ] || die "still locked after 5 minutes; if no build runs: preview --clean"
    sleep 0.5
  done
  LOCK="$lock"; echo "$$" > "$lock/pid"
}

meta() { jq -r "$2" "$ROOT/sites/$1/meta.json" 2>/dev/null; }

list() {
  local dir name
  { printf 'LINK\tBRANCH\tCOMMIT\tBUILT\tREPO\n'
    for dir in "$ROOT"/sites/*; do
      [ -e "$dir/meta.json" ] || continue
      name="${dir##*/}"
      printf '%s/_p/%s\t%s\n' "$(meta "$name" .base)" "$name" "$(meta "$name" '[.branch, .commit[:7], .built, .repo] | join("\t")')"
    done
  } | awk -F '\t' '{ printf "%-48s %-30s %-8s %-21s %s\n", $1, $2, $3, $4, $5 }'
  server_pid >/dev/null || [ $? -eq 3 ] || echo "the server is down; the next preview starts it"
}
clean() {
  local lock
  [ -e "$ROOT" ] || { echo "nothing to clean"; return 0; }
  [ -f "$ROOT/$MARK" ] || die "$ROOT is not a folder of this command"
  for lock in "$ROOT"/locks/*; do
    if alive "$(holder "${lock##*/}")"; then die "a build runs (process $(holder "${lock##*/}")); try again after it"; fi
  done
  stop_server || true
  rm -rf "${ROOT:?}/sites" "${ROOT:?}/builds" "${ROOT:?}/logs" "${ROOT:?}/locks" "${ROOT:?}/$MARK"
  rmdir "$ROOT" 2>/dev/null || true
  echo "previews deleted"
}

BRANCH="" APP="" TO="/" INSTALL=0
while [ $# -gt 0 ]; do
  case "$1" in
    --app|--to) [ $# -ge 2 ] || { usage >&2; exit 64; }
      if [ "$1" = --app ]; then APP="$2"; else TO="$2"; fi; shift ;;
    --install) INSTALL=1 ;;
    -h|--help) usage; exit 0 ;;
    --list|--stop|--clean) [ $# -eq 1 ] && [ -z "$BRANCH" ] || { usage >&2; exit 64; }
      case "$1" in
        --list) list ;;
        --stop) if stop_server; then echo "server stopped"; else echo "no server is running"; fi ;;
        --clean) clean ;;
      esac
      exit 0 ;;
    -*) usage >&2; exit 64 ;;
    *) [ -z "$BRANCH" ] || { usage >&2; exit 64; }; BRANCH="$1" ;;
  esac; shift
done
[ -n "$BRANCH" ] || { usage >&2; exit 64; }
for tool in node jq curl git; do command -v "$tool" >/dev/null || die "$tool is missing"; done
node "$SELF_DIR/serve.mjs" page "$TO" || die "--to must be a path on the site, like /settings"
git check-ref-format "refs/heads/$BRANCH" || die "not a branch name: $BRANCH"

# The main checkout has the installed packages, and its kit.toml decides, never the one of the branch.
REPO="$(git worktree list --porcelain 2>/dev/null | sed -n '1s/^worktree //p')"
[ -n "$REPO" ] || die "run this in a git repo"
export KIT_PROJECT_ROOT="$REPO"
APPS="$( { sed -nE 's/^[[:space:]]*\[dev\.preview\.([A-Za-z0-9_-]+)\].*/\1/p' "$REPO/kit.toml" 2>/dev/null || true
  sed -nE 's/^[[:space:]]*\[preview\.([A-Za-z0-9_-]+)\].*/\1/p' "$REPO/.kit.toml" 2>/dev/null || true; } | sort -u)"
[ -n "$APPS" ] || die "no [dev.preview.<app>] block in $REPO/kit.toml"
MANY=0; [ "$(wc -l <<< "$APPS")" -eq 1 ] || MANY=1
if [ -z "$APP" ]; then
  [ "$MANY" = 0 ] || die "which app? --app $(paste -sd'|' - <<< "$APPS")"
  APP="$APPS"
fi
grep -qxF -- "$APP" <<< "$APPS" || die "no [dev.preview.$APP] block in $REPO/kit.toml"
set_of() { kit_config_get "preview.$APP.$1" "${2:-}"; }
array_of() { _kit_toml_get_array "$REPO/kit.toml" "dev.preview.$APP" "$1" || _kit_toml_get_array "$REPO/.kit.toml" "preview.$APP" "$1" || true; }
BUILD="$(set_of build)" OUT="$(set_of out)" MODULES="$(set_of modules)" BASE="$(set_of base "$LOCAL")"; BASE="${BASE%/}"
[ -n "$BUILD" ] && [ -n "$OUT" ] || die "[dev.preview.$APP] needs build and out"
DIR="."; [ -z "$MODULES" ] || DIR="$(dirname "$MODULES")"

open_root
WORK="" LOCK="" NEW=""
trap 'rm -rf ${WORK:+"$WORK"} ${NEW:+"$NEW"} ${LOCK:+"$LOCK"}' EXIT

# The name in the link: the branch, plus the app when there are several. A name that another repo or
# branch already has gets a short hash, so one link never shows the pages of the other.
NAME="$BRANCH"; [ "$MANY" = 0 ] || NAME="$NAME-$APP"
NAME="$(tr '[:upper:]' '[:lower:]' <<< "$NAME" | env LC_ALL=C sed 's/[^a-z0-9-]/-/g' | cut -c1-80)"
ID="$REPO $BRANCH $APP"
take_lock "$NAME"
HASHED="$NAME-$(git hash-object --stdin <<< "$ID" | cut -c1-8)"
if [ -e "$ROOT/sites/$HASHED" ] || { [ -e "$ROOT/sites/$NAME" ] && [ "$(meta "$NAME" '"\(.repo) \(.branch) \(.app)"')" != "$ID" ]; }; then
  NAME="$HASHED"
fi

# refs/heads of origin and nothing else: a pull request of a fork lives under refs/pull.
git -C "$REPO" fetch -q --no-tags origin "+refs/heads/$BRANCH:refs/remotes/origin/$BRANCH" \
  || die "origin has no branch $BRANCH (push it first; a pull request of a fork is never built)"
SHA="$(git -C "$REPO" rev-parse --verify "refs/remotes/origin/$BRANCH^{commit}")"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/preview.XXXXXX")" || die "no temp folder"
WORK="$(cd "$WORK" && pwd -P)"
TAKE=()
while IFS= read -r path; do
  [ -n "$path" ] || continue
  if git -C "$REPO" cat-file -e "$SHA:$path" 2>/dev/null; then TAKE+=("$path"); else note "not on this branch: $path"; fi
done <<< "$(array_of paths)"
git -C "$REPO" --literal-pathspecs archive "$SHA" ${TAKE[@]+"${TAKE[@]}"} | tar -x -C "$WORK"
# A folder from kit.toml, with its links followed. It must stay in the folder of this build.
inside() {
  local real; real="$(cd "$WORK/$1" 2>/dev/null && pwd -P)" || die "no folder $1 on this branch or after the build"
  case "$real/" in "$WORK"/*) echo "$real" ;; *) die "$1 leaves the folder of the build" ;; esac
}
AT="$(inside "$DIR")"

# No tokens: the build sees PATH, HOME and the names that kit.toml lists under env.
CLEAN=("PATH=$PATH" "HOME=$HOME")
while IFS= read -r name; do
  if [ -n "$name" ] && printenv "$name" >/dev/null; then CLEAN+=("$name=$(printenv "$name")"); fi
done <<< "$(array_of env)"
LOG="$ROOT/logs/$NAME.log"; : > "$LOG"
run() {
  (cd "$AT" && exec nice -n 10 env -i "${CLEAN[@]}" bash -c "$1") >> "$LOG" 2>&1 </dev/null \
    || { tail -n 20 "$LOG" >&2; die "failed: $1 (the page before it stays; full log: $LOG)"; }
}

if [ "$INSTALL" = 1 ]; then
  run "$(set_of install "npm ci")"
elif [ -n "$MODULES" ]; then
  for lock in package-lock.json npm-shrinkwrap.json pnpm-lock.yaml yarn.lock bun.lock bun.lockb; do
    [ -e "$AT/$lock" ] || [ -e "$REPO/$DIR/$lock" ] || continue
    cmp -s "$AT/$lock" "$REPO/$DIR/$lock" || note "$lock differs from the installed packages; --install takes those of the branch"
  done
  FROM="$(cd "$REPO/$MODULES" 2>/dev/null && pwd -P)" || die "no packages in $REPO/$MODULES; install them there or use --install"
  TO_DIR="$AT/$(basename "$MODULES")"; rm -rf "$TO_DIR"
  # A clone costs no time and no space: cp -c on macOS, --reflink on Linux. Never a link, because the
  # build could then write into the packages of the main checkout.
  if ! cp -Rc "$FROM" "$TO_DIR" 2>/dev/null; then
    rm -rf "$TO_DIR"
    if ! cp -R --reflink=always "$FROM" "$TO_DIR" 2>/dev/null; then
      rm -rf "$TO_DIR"; note "this disk has no clones, so the packages are a full copy"
      cp -R "$FROM" "$TO_DIR"
    fi
  fi
  AWAY="$(find "$TO_DIR" -type l -lname '/*' | sed -n 1p)"
  [ -z "$AWAY" ] || die "the packages hold an absolute link, and a build could write through it: $MODULES${AWAY#"$TO_DIR"}"
fi

run "$BUILD"
SITE="$(inside "$OUT")"
[ -f "$SITE/index.html" ] || die "no index.html in $OUT after the build; the page before it stays"
NEW="$(mktemp -d "$ROOT/builds/$NAME.XXXXXX")"
mv "$SITE" "$NEW/site"
jq -n --arg repo "$REPO" --arg branch "$BRANCH" --arg app "$APP" --arg commit "$SHA" --arg base "$BASE" \
  --arg built "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '$ARGS.named' > "$NEW/meta.json"
# One rename moves the name from the old folder to the new one, so a page is always whole.
OLD="$(readlink "$ROOT/sites/$NAME" || true)"
ln -s "../builds/${NEW##*/}" "$NEW/link"
node -e 'require("fs").renameSync(process.argv[1], process.argv[2])' "$NEW/link" "$ROOT/sites/$NAME"
NEW=""
[ -z "$OLD" ] || rm -rf "${ROOT:?}/builds/${OLD##*/}"

start_server
[ "$(get "$LOCAL/_p/$NAME/commit")" = "$SHA" ] || die "the server does not show commit ${SHA:0:7}; try: preview --stop"
LINK="/_p/$NAME"; [ "$TO" = / ] || LINK="$LINK?to=$(jq -rn --arg to "$TO" '$to | @uri | gsub("%2F"; "/")')"
echo "$BASE$LINK  (${SHA:0:7}, $SECONDS s)"
[ "$BASE" = "$LOCAL" ] || echo "on this computer: $LOCAL$LINK"
