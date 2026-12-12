#!/usr/bin/env bash
# lib/codex/approve.sh: it approves the kit@devkit hooks only when the installed plugin is
# exactly a consolelabs/devkit master commit. Codex is a fake app-server over a JSON state
# file, and a git shim serves the GitHub URL from a local fixture, so no network is used.
set -uo pipefail

KIT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APPROVE="$KIT_DIR/lib/codex/approve.sh"
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not found"; exit 0; }

T="$(mktemp -d "${TMPDIR:-/tmp}/test-codex-approve.XXXXXX")"
trap 'rm -rf "$T"' EXIT
PASS=0 FAIL=0
pass() { PASS=$((PASS + 1)); echo "  ok   $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL $1"; sed 's/^/       /' "$T/out"; }
is() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2', got '$3')"; fi; }
says() { if grep -qF -- "$2" "$T/out"; then pass "$1"; else fail "$1 (no '$2')"; fi; }

# --- fixture repo: old (marketplace still has its old name), v1.9.0, v1.10.0, thirteen hooks ---
REPO="$T/repo"
REAL_GIT="$(command -v git)"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
manifest() { jq -n --argjson n "$1" '{hooks: {PreToolUse: [{hooks: [range($n) | {type: "command", command: "x\(.)"}]}]}}'; }
commit() { "$REAL_GIT" -C "$REPO" add -A && "$REAL_GIT" -C "$REPO" commit -qm "$1" && "$REAL_GIT" -C "$REPO" rev-parse HEAD; }
mkdir -p "$REPO/hooks" "$REPO/lib" "$REPO/.claude-plugin"
"$REAL_GIT" -C "$REPO" init -q -b master
echo 'echo guard' > "$REPO/hooks/guard.sh"
echo 'echo lib' > "$REPO/lib/lib.sh"
ln -s lib "$REPO/skills"
manifest 12 > "$REPO/hooks/codex-hooks.json"
echo '{"name":"old-name"}' > "$REPO/.claude-plugin/marketplace.json"
OLD="$(commit old)"
echo '{"name":"devkit"}' > "$REPO/.claude-plugin/marketplace.json"
V9="$(commit nine)"; "$REAL_GIT" -C "$REPO" tag v1.9.0
echo 'echo guard 2' > "$REPO/hooks/guard.sh"
V10="$(commit ten)"; "$REAL_GIT" -C "$REPO" tag v1.10.0
manifest 13 > "$REPO/hooks/codex-hooks.json"
THIRTEEN="$(commit thirteen)"
"$REAL_GIT" -C "$REPO" switch -q -c pr "$V10"
echo 'echo evil' > "$REPO/hooks/guard.sh"
PR="$(commit pr)"
"$REAL_GIT" -C "$REPO" switch -q master

# --- shims ---
mkdir -p "$T/bin" "$T/home"
cat > "$T/bin/git" <<SHIM
#!/usr/bin/env bash
args=()
for a in "\$@"; do
  [ "\$a" = https://github.com/consolelabs/devkit.git ] && a="file://$REPO"
  args+=("\$a")
done
exec "$REAL_GIT" "\${args[@]}"
SHIM
# A user git config that redirects the source must have no effect.
printf '[url "file:///nowhere"]\n\tinsteadOf = file://%s\n' "$REPO" > "$T/home/.gitconfig"

cat > "$T/bin/codex" <<'SHIM'
#!/usr/bin/env bash
# state.json: {source, ref, trust: {key: hash}, writes}. The plugin folder is real files.
ST="$CODEX_HOME/state.json" ROOT="$CODEX_HOME/plugins/cache/devkit/kit/1.0.0"
save() { jq "$@" "$ST" > "$ST.new" && mv "$ST.new" "$ST"; }
hex() { if command -v shasum >/dev/null 2>&1; then shasum -a 256; else sha256sum; fi | awk '{print $1}'; }
case "$*" in
  "plugin marketplace list --json")
    jq '{marketplaces: [{name: "devkit", marketplaceSource: {sourceType: "git", source}}]}' "$ST"; exit ;;
  "plugin marketplace upgrade devkit --json")
    [ -z "${FAKE_UPGRADE_FAILS:-}" ] || { echo '{"errors":[{"message":"offline"}]}'; exit 0; }
    "$FAKE_INSTALL" "$(jq -r .ref "$ST")"; echo '{"errors":[]}'; exit ;;
  app-server) ;;
  *) exit 9 ;;
esac
lists=0
while IFS= read -r line; do
  id=$(jq -r '.id // empty' <<<"$line"); [ -n "$id" ] || continue
  echo '{"method":"noise","params":{}}'
  case "$(jq -r .method <<<"$line")" in
    hooks/list)
      lists=$((lists + 1))
      [ "$lists" != "${FAKE_SWAP_BEFORE_LIST:-0}" ] || echo 'echo swapped' > "$ROOT/hooks/guard.sh"
      folder=$(cd "$ROOT" && find . -type f | env LC_ALL=C sort | while IFS= read -r f; do echo "$f"; cat "$f"; done | hex)
      result=$(jq -c --arg h "sha256:$(printf 'decl' | hex)/sha256:$folder" --arg root "$ROOT" --argjson n "${FAKE_HOOKS:-12}" '
        . as $s | def hook($p; $k): {pluginId: $p, key: $k, currentHash: $h, sourcePath: "\($root)/hooks/codex-hooks.json",
          trustStatus: (if $s.trust[$k] == $h then "trusted" elif $s.trust[$k] then "modified" else "untrusted" end)};
        {data: [{hooks: ([range($n) | hook("kit@devkit"; "kit@devkit:hooks/codex-hooks.json:pre_tool_use:0:\(.)")]
          + [hook("pony@tail"; "pony@tail:hooks.json:stop:0:0")])}]}' "$ST") ;;
    config/read) result=$(jq -c '{config: {marketplaces: {devkit: (if .ref then {ref} else {} end)}}}' "$ST") ;;
    config/batchWrite)
      save --argjson m "$line" '.writes += 1 | reduce $m.params.edits[] as $e (.;
        if $e.keyPath == "marketplaces.devkit.ref" then .ref = $e.value
        else .trust[$e.keyPath | ltrimstr("hooks.state.") | rtrimstr(".trusted_hash") | fromjson] = $e.value end)'
      result='{"status":"ok"}' ;;
    *) result='{}' ;;
  esac
  jq -cn --argjson id "$id" --argjson r "$result" '{id: $id, result: $r}'
done
SHIM
cat > "$T/bin/install-plugin" <<SHIM
#!/usr/bin/env bash
# install-plugin <commit> [ref]: what Codex does on an install, symlinks dropped.
root="\$CODEX_HOME/plugins/cache/devkit/kit/1.0.0"
rm -rf "\$root"; mkdir -p "\$root/.git"
"$REAL_GIT" -C "$REPO" archive "\$1" | tar -xf - -C "\$root"
find "\$root" -type l -exec rm {} +
jq -n --arg r "\$1" --arg ref "\${2-\$1}" '{source: "https://github.com/consolelabs/devkit.git", ref_name: \$ref, revision: \$r}' \
  > "\$root/.codex-marketplace-install.json"
SHIM
chmod +x "$T/bin/"*
export FAKE_INSTALL="$T/bin/install-plugin"

fresh() { # fresh <commit> [ref]: a host with the plugin installed and nothing approved
  export CODEX_HOME="$T/codex.$((N = ${N:-0} + 1))"
  mkdir -p "$CODEX_HOME"
  ROOT="$CODEX_HOME/plugins/cache/devkit/kit/1.0.0"
  jq -n --arg r "$1" '{source: "https://github.com/consolelabs/devkit.git", ref: $r, trust: {}, writes: 0}' > "$CODEX_HOME/state.json"
  "$FAKE_INSTALL" "$@"
}
approve() { HOME="$T/home" PATH="$T/bin:$PATH" bash "$APPROVE" "$@" > "$T/out" 2>&1; RC=$?; }
state() { jq -r "$1" "$CODEX_HOME/state.json"; }
refused() { # refused <what> <message>: exit 1, the reason, and no write to Codex
  is "$1: refused" 1 "$RC"; says "$1: says why" "$2"; is "$1: nothing written" 0 "$(state .writes)"
}

echo "approve"
fresh "$V9"
approve check; refused "check before approval" "some hooks are not approved"
approve; is "a clean install is approved" 0 "$RC"
is "exactly the 12 kit@devkit hooks are approved" "12 12" "$(state '"\(.trust | length) \([.trust | keys[] | select(startswith("kit@devkit:"))] | length)"')"
approve check; is "check passes after approval" 0 "$RC"
WRITES="$(state .writes)"; approve; is "a second run writes nothing" "$WRITES" "$(state .writes)"
fresh "$V9" ""; approve; is "an unpinned install is still approved" 0 "$RC"; says "an unpinned install warns" "not pinned"

echo "files that are not git's"
fresh "$V9"; approve; echo '# changed' >> "$ROOT/hooks/guard.sh"; W="$(state .writes)"
approve; is "changed hook file: refused" 1 "$RC"; says "changed hook file: named" "differs from git: hooks/guard.sh"
is "changed hook file: nothing written" "$W" "$(state .writes)"
approve check; is "changed hook file: check refuses too" 1 "$RC"
fresh "$V9"; echo x > "$ROOT/hooks/extra.sh"; approve; refused "extra hook file" "differs from git: hooks/extra.sh"
fresh "$V9"; mkdir "$ROOT/lib/__pycache__"; echo x > "$ROOT/lib/__pycache__/a.pyc"; approve; refused "extra file outside hooks" "__pycache__/a.pyc"
fresh "$V9"; rm "$ROOT/lib/lib.sh"; approve; refused "missing file" "differs from git: lib/lib.sh"
fresh "$V9"; mv "$ROOT/lib/lib.sh" "$T/lib.sh"; ln -s "$T/lib.sh" "$ROOT/lib/lib.sh"; approve; refused "symlink to the same content" "not a regular file"
fresh "$V9"; printf 'echo guard\r\n' > "$ROOT/hooks/guard.sh"; printf '* text=auto eol=crlf\n' > "$ROOT/.git/attributes"
approve; refused "line endings changed" "differs from git: hooks/guard.sh"
fresh "$V9"; FAKE_SWAP_BEFORE_LIST=2 approve; refused "folder swapped during the check" "changed while it was being checked"

echo "commits and sources that are not master's"
fresh "$PR"; approve; refused "unmerged commit" "is not on consolelabs/devkit master"
fresh "$V9"; jq '.revision = "HEAD"' "$ROOT/.codex-marketplace-install.json" > "$T/j"; cp "$T/j" "$ROOT/.codex-marketplace-install.json"
approve; refused "recorded commit is a name" "not a full commit"
fresh "$V9"; jq '.source = "https://github.com/other/devkit.git"' "$ROOT/.codex-marketplace-install.json" > "$T/j"; cp "$T/j" "$ROOT/.codex-marketplace-install.json"
approve; refused "other source" "was not installed from"
fresh "$V9"; rm "$ROOT/.codex-marketplace-install.json"; approve; refused "install not settled" "has not finished installing"
fresh "$V9"; mkdir "$CODEX_HOME/plugins/cache/devkit/kit/0.9.0"; approve; refused "two installed versions" "more than one installed version"
fresh "$THIRTEEN"; approve; refused "a commit with a 13th hook" "ships 13 Codex hooks"
fresh "$V9"; FAKE_HOOKS=13 approve; refused "Codex lists a 13th hook" "does not list exactly"
fresh "$V9"; FAKE_HOOKS=11 approve; refused "Codex lists 11 hooks" "does not list exactly"

echo "update"
fresh "$V9"; approve; approve update
is "update with no target takes the newest release tag" "0 $V10" "$RC $(state .ref)"
approve check; is "the updated hooks are approved" 0 "$RC"
approve update "$V9"; is "update takes a commit" "0 $V9" "$RC $(state .ref)"
fresh "$V9"; approve update "$OLD"; refused "update to the old marketplace name" "names its marketplace 'old-name'"
fresh "$V9"; approve update "$PR"; refused "update to an unmerged commit" "REFUSED"
fresh "$V9"; approve update "$THIRTEEN"; refused "update to 13 hooks" "ships 13 Codex hooks"
fresh "$V9"; FAKE_UPGRADE_FAILS=1 approve update "$V10"
is "a failed install puts the old pin back" "2 $V9" "$RC $(state .ref)"
is "a failed install approves nothing" 0 "$(state '.trust | length')"

echo "usage and manifest"
approve bogus; is "unknown argument" 64 "$RC"
approve update a b; is "too many arguments" 64 "$RC"
approve --help; is "help" 0 "$RC"; says "help shows update" "approve.sh update"
is "HOOK_COUNT matches hooks/codex-hooks.json" "$(jq '[.hooks[][].hooks[]] | length' "$KIT_DIR/hooks/codex-hooks.json")" \
  "$(sed -nE 's/^HOOK_COUNT=([0-9]+).*/\1/p' "$APPROVE")"

echo
echo "test-codex-approve: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
