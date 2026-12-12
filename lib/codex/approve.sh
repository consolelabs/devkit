#!/usr/bin/env bash
# approve.sh -- approve the kit@devkit hooks in Codex, only for code that is on devkit master.
#
# Codex ties a plugin hook approval to the content of the whole plugin folder, and it
# reinstalls a marketplace that follows a branch at every start. So each devkit commit
# voided every approval and the guards stopped running. `update` pins Codex to one
# commit, so the folder changes only when this command changes it.
#
# Usage:
#   approve.sh                       verify the installed plugin, then approve its hooks
#   approve.sh check                 verify only: exit 0 when the files match and every hook is approved
#   approve.sh update [tag|commit]   pin Codex to that commit (default: newest v* tag), reinstall,
#                                    then verify and approve
#
# It refuses, and approves nothing, when the commit is not on consolelabs/devkit master,
# when any installed file differs from git at that commit, or when the plugin folder holds
# an extra file. It reads git from GitHub, never from a local checkout, and it never
# touches another plugin. Exit: 0 done, 1 refused, 2 cannot run, 64 bad usage.
set -euo pipefail
export LC_ALL=C

URL=https://github.com/consolelabs/devkit.git
PLUGIN=kit@devkit
HOOK_COUNT=12 # a person raises this when the manifest gains a hook; the test suite compares the two
CODEX_DIR="${CODEX_HOME:-$HOME/.codex}"
CACHE="$CODEX_DIR/plugins/cache/devkit/kit"
BUNDLE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/bundle.py"

refuse() { echo "approve: REFUSED: $1" >&2; exit 1; }
cannot() { echo "approve: $1" >&2; exit 2; }

MODE=approve TARGET=""
case "${1:-}" in
  "") ;;
  check) MODE=check; shift ;;
  update) MODE=update; shift; TARGET="${1:-}"; [ $# -eq 0 ] || shift ;;
  -h|--help) sed -n '9,18p' "$0"; exit 0 ;;
esac
[ $# -eq 0 ] || { echo "approve: unknown argument: $1 (see --help)" >&2; exit 64; }
for tool in codex git jq python3; do
  command -v "$tool" >/dev/null 2>&1 || cannot "need $tool on PATH"
done

WORK="$(mktemp -d "${TMPDIR:-/tmp}/codex-approve.XXXXXX")"
SERVER=""
stop_server() {
  [ -n "$SERVER" ] || return 0
  exec 3>&- 4<&-
  kill "$SERVER" 2>/dev/null || true
  wait "$SERVER" 2>/dev/null || true
  SERVER=""
}
trap 'stop_server; rm -rf "$WORK"' EXIT
trap '' PIPE

# A clean environment, so no user or system git config can point the URL somewhere else.
clean_git() {
  env -i PATH="$PATH" HOME="$WORK" LC_ALL=C GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0 git "$@"
}
repo_git() { clean_git --git-dir="$WORK/devkit.git" "$@"; }

# GitHub also serves commits from forks and open PRs, so being fetchable proves nothing.
require_on_master() {
  local name count
  [[ "$1" =~ ^[0-9a-f]{40}$ ]] || refuse "not a full commit: $1"
  repo_git merge-base --is-ancestor "$1" refs/heads/master 2>/dev/null \
    || refuse "commit ${1:0:8} is not on consolelabs/devkit master"
  name=$(repo_git show "$1:.claude-plugin/marketplace.json" | jq -r .name)
  [ "$name" = devkit ] || refuse "commit ${1:0:8} names its marketplace '$name', not devkit; pick a later one"
  count=$(repo_git show "$1:hooks/codex-hooks.json" | jq '[.hooks[][].hooks[]] | length')
  [ "$count" = "$HOOK_COUNT" ] || refuse "commit ${1:0:8} ships $count Codex hooks, expected $HOOK_COUNT"
}

# codex app-server speaks one JSON message per line.
start_server() {
  rm -f "$WORK/in" "$WORK/out"
  mkfifo "$WORK/in" "$WORK/out"
  (cd "$WORK" && exec codex app-server <in >out 2>/dev/null) &
  SERVER=$!
  exec 3>"$WORK/in" 4<"$WORK/out"
  RPC_ID=0
  rpc initialize '{"clientInfo":{"name":"devkit-approve","title":"devkit approve","version":"1"}}'
  echo '{"method":"initialized"}' >&3 || cannot "codex app-server stopped"
}

rpc() { # rpc <method> <params json>; the result lands in $RESULT
  local line
  RPC_ID=$((RPC_ID + 1))
  jq -cn --argjson id "$RPC_ID" --arg m "$1" --argjson p "$2" '{id: $id, method: $m, params: $p}' >&3 \
    || cannot "codex app-server stopped"
  while IFS= read -r -t 60 line <&4; do
    RESULT=$(jq -c --argjson id "$RPC_ID" 'select(.id == $id and (has("method") | not))' <<<"$line")
    [ -n "$RESULT" ] || continue
    jq -e 'has("result")' >/dev/null <<<"$RESULT" \
      || cannot "codex $1 failed: $(jq -r '.error.message // "no result"' <<<"$RESULT")"
    RESULT=$(jq -c .result <<<"$RESULT")
    return 0
  done
  cannot "codex app-server gave no answer to $1"
}

# The hooks git says Codex should list: key, matcher, and the command with the folder put in.
expected_hooks() {
  repo_git show "$REVISION:hooks/codex-hooks.json" | jq -c --arg p "$PLUGIN" --arg root "$ROOT" '
    [.hooks | to_entries[] | .key as $ev | ({PreToolUse: "pre_tool_use", Stop: "stop"}[$ev] // "unknown") as $snake
      | .value | to_entries[] | .key as $g | (.value.matcher // null) as $m | .value.hooks | to_entries[]
      | {key: "\($p):hooks/codex-hooks.json:\($snake):\($g):\(.key)", matcher: $m,
         command: (.value.command | gsub("\\$\\{PLUGIN_ROOT\\}"; $root))}] | sort_by(.key)' > "$WORK/expect"
}

list_hooks() { # $HOOKS becomes [{key, hash, trust}]: exactly the hooks git ships, word for word
  rpc hooks/list "$(jq -cn --arg d "$WORK" '{cwds: [$d]}')"
  HOOKS=$(jq -c --arg p "$PLUGIN" '[.data[].hooks[] | select(.pluginId == $p)] | sort_by(.key)' <<<"$RESULT")
  jq -e --argjson n "$HOOK_COUNT" --arg f "$ROOT/hooks/codex-hooks.json" --slurpfile want "$WORK/expect" '
    length == $n and map({key, matcher, command}) == $want[0]
    and all(.[]; .sourcePath == $f and (.currentHash | test("^sha256:[0-9a-f]{64}/sha256:[0-9a-f]{64}$")))
    and (map(.currentHash | split("/")[1]) | unique | length) == 1' >/dev/null <<<"$HOOKS" \
    || refuse "Codex does not list exactly the $HOOK_COUNT $PLUGIN hooks git ships at ${REVISION:0:8}"
  HOOKS=$(jq -c 'map({key, hash: .currentHash, trust: .trustStatus})' <<<"$HOOKS")
}
all_trusted() { jq -e 'all(.[]; .trust == "trusted")' >/dev/null <<<"$HOOKS"; }
trust_counts() { jq -r 'group_by(.trust) | map("\(length) \(.[0].trust)") | join(", ")' <<<"$HOOKS"; }

find_install() { # $ROOT is the one installed version, $REVISION the commit Codex recorded for it
  local roots=("$CACHE"/*/) record
  [ -d "${roots[0]}" ] || cannot "$PLUGIN is not installed in Codex; see docs/reference/install.md"
  [ "${#roots[@]}" -eq 1 ] || refuse "more than one installed version under $CACHE"
  ROOT="${roots[0]%/}"
  [ ! -L "$ROOT" ] || refuse "the plugin folder is a symlink"
  record="$ROOT/.codex-marketplace-install.json"
  [ -f "$record" ] || refuse "Codex has not finished installing the plugin; run: approve.sh update <commit>"
  [ "$(jq -r .source "$record")" = "$URL" ] || refuse "the plugin was not installed from $URL"
  REVISION=$(jq -r .revision "$record")
  PINNED=$(jq -r '.ref_name // ""' "$record")
}

# Every installed file must be the git blob at $REVISION, with nothing added or missing.
# bundle.py reads each file once and also returns the folder hash Codex approves, computed
# from those same bytes, so the approval covers exactly what was checked.
verify_bundle() {
  start_server
  list_hooks
  repo_git ls-tree -r -z "$REVISION" > "$WORK/tree"
  if ! CONTENT=$(python3 -I "$BUNDLE" "$ROOT" "$WORK/tree" "$@" 2> "$WORK/problems"); then
    sed -n '1,10s/^/approve:   /p' "$WORK/problems" >&2
    echo "approve: look at those files first; codex plugin add $PLUGIN installs a clean copy" >&2
    refuse "installed files do not match consolelabs/devkit at ${REVISION:0:8}"
  fi
  [ "$(jq -r '.[0].hash | split("/")[1]' <<<"$HOOKS")" = "$CONTENT" ] \
    || refuse "the plugin changed while it was being checked; run this again"
}

set_ref() { # set_ref <json string, or null for no pin>
  rpc config/batchWrite "$(jq -cn --argjson v "$1" \
    '{edits: [{keyPath: "marketplaces.devkit.ref", value: $v, mergeStrategy: "replace"}]}')"
}

pin_to_target() {
  local source commit old
  source=$(codex plugin marketplace list --json | jq -r '.marketplaces[] | select(.name == "devkit")
    | .marketplaceSource | select(.sourceType == "git") | .source')
  [ "$source" = "$URL" ] || cannot "Codex has no devkit marketplace from $URL; see docs/reference/install.md"
  [ -n "$TARGET" ] \
    || TARGET=$(repo_git for-each-ref --count=1 --sort=-v:refname --format='%(refname:short)' 'refs/tags/v*')
  commit=$(repo_git rev-parse --verify -q "$TARGET^{commit}") || refuse "no such commit on devkit master: $TARGET"
  require_on_master "$commit"
  start_server
  rpc config/read '{}'
  old=$(jq -c '.config.marketplaces.devkit.ref // null' <<<"$RESULT")
  set_ref "\"$commit\""
  if ! codex plugin marketplace upgrade devkit --json > "$WORK/upgrade" 2>/dev/null \
    || ! jq -e '.errors == []' "$WORK/upgrade" >/dev/null; then
    set_ref "$old"
    cannot "Codex could not install ${commit:0:8}; the old pin is back"
  fi
  stop_server
  find_install
  [ "$REVISION" = "$commit" ] || refuse "Codex installed ${REVISION:0:8}, not ${commit:0:8}"
  echo "approve: Codex is pinned to devkit ${commit:0:8}"
}

clean_git clone -q --bare --filter=blob:none --single-branch --branch master "$URL" "$WORK/devkit.git" \
  || cannot "could not read $URL"
[ "$MODE" != update ] || pin_to_target
find_install
require_on_master "$REVISION"

# Codex's folder hash must equal the one computed from the checked bytes, or the folder
# changed in between. Only that hash is written, so a later change voids the approval.
expected_hooks
if [ "$MODE" != check ] && { [ -e "$ROOT/.git" ] || [ -L "$ROOT/.git" ]; }; then
  # Codex copies the marketplace checkout on every reinstall. Validate it before
  # moving anything, then have a fresh server hash only the stable bundle.
  verify_bundle --before-move
  stop_server
  backup=$(mktemp -d "$CODEX_DIR/.devkit-git-$REVISION.XXXXXX")
  mv "$ROOT/.git" "$backup/.git"
  echo "approve: saved Git metadata in $backup/.git"
fi
verify_bundle
echo "approve: $(tr -cd '\0' < "$WORK/tree" | wc -c | tr -d ' ') files match consolelabs/devkit at ${REVISION:0:8}; hooks: $(trust_counts)"
[ "$PINNED" = "$REVISION" ] \
  || echo "approve: warning: Codex is not pinned, so the next devkit commit voids this; run: approve.sh update $REVISION" >&2

if [ "$MODE" = check ]; then
  all_trusted || refuse "some hooks are not approved; run approve.sh"
  exit 0
fi
if all_trusted; then
  echo "approve: nothing to do"
  exit 0
fi
rpc config/batchWrite "$(jq -c '{reloadUserConfig: true, edits: map({keyPath: "hooks.state.\(.key | tojson).trusted_hash",
  value: .hash, mergeStrategy: "replace"})}' <<<"$HOOKS")"
stop_server

# The approval only counts if a fresh Codex agrees.
start_server
list_hooks
all_trusted || refuse "Codex still reports: $(trust_counts)"
echo "approve: $HOOK_COUNT $PLUGIN hooks approved; restart any open Codex session"
