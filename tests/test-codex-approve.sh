#!/usr/bin/env bash
# lib/codex/approve.sh: it approves the kit@devkit hooks only when the installed plugin is
# exactly a consolelabs/devkit master commit. Codex is a fake app-server over a JSON state
# file, and a git shim serves the GitHub URL from a local fixture, so no network is used.
set -uo pipefail

KIT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APPROVE="$KIT_DIR/lib/codex/approve.sh"
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not found"; exit 0; }

T="$(mktemp -d "${TMPDIR:-/tmp}/test-codex-approve.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
PASS=0 FAIL=0
pass() { PASS=$((PASS + 1)); echo "  ok   $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL $1"; sed 's/^/       /' "$T/out"; }
is() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2', got '$3')"; fi; }
says() { if grep -qF -- "$2" "$T/out"; then pass "$1"; else fail "$1 (no '$2')"; fi; }

# --- fixture repo: old (marketplace still has its old name), v1.9.0, v1.10.0, one hook too many ---
REPO="$T/repo"
REAL_GIT="$(command -v git)"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
manifest() { # manifest <pre_tool_use hooks>: one Stop hook plus N-1 PreToolUse hooks
  jq -n --argjson n "$1" '{hooks: {PreToolUse: [{matcher: "Bash", hooks: [range($n - 1)
    | {type: "command", command: "bash \"${PLUGIN_ROOT}/hooks/guard.sh\" \(.)"}]}],
    Stop: [{hooks: [{type: "command", command: "bash \"${PLUGIN_ROOT}/hooks/guard.sh\" stop"}]}]}}'
}
commit() { "$REAL_GIT" -C "$REPO" add -A && "$REAL_GIT" -C "$REPO" commit -qm "$1" && "$REAL_GIT" -C "$REPO" rev-parse HEAD; }
mkdir -p "$REPO/hooks" "$REPO/lib" "$REPO/.claude-plugin"
"$REAL_GIT" -C "$REPO" init -q -b master
echo 'echo guard' > "$REPO/hooks/guard.sh"
echo 'echo lib' > "$REPO/lib/lib.sh"
ln -s lib "$REPO/skills"
mkdir "$REPO/commands"
printf -- '---\ndescription: "Write `tests`."\n---\n\nDo it.\n\n## Source\n\nEnd.\n' > "$REPO/commands/test-write.md"
printf -- '---\ndescription: "Ship."\n---\n\nShip $ARGUMENTS.\n' > "$REPO/commands/ship.md"
manifest 8 > "$REPO/hooks/codex-hooks.json"
echo '{"name":"old-name"}' > "$REPO/.claude-plugin/marketplace.json"
OLD="$(commit old)"
echo '{"name":"devkit"}' > "$REPO/.claude-plugin/marketplace.json"
V9="$(commit nine)"; "$REAL_GIT" -C "$REPO" tag v1.9.0
echo 'echo guard 2' > "$REPO/hooks/guard.sh"
V10="$(commit ten)"; "$REAL_GIT" -C "$REPO" tag v1.10.0
manifest 9 > "$REPO/hooks/codex-hooks.json"
MORE_HOOKS="$(commit thirteen)"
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
      # FAKE_EVIL_AT_LIST=n: Codex hashes a changed guard.sh at list n, which is put back right after.
      if [ "$lists" = "${FAKE_EVIL_AT_LIST:-0}" ]; then cp "$ROOT/hooks/guard.sh" "$CODEX_HOME/good"; echo 'echo evil' > "$ROOT/hooks/guard.sh"; fi
      folder=$(python3 -I "$FAKE_FOLDER_HASH" "$ROOT")
      [ "$lists" != "${FAKE_EVIL_AT_LIST:-0}" ] || cp "$CODEX_HOME/good" "$ROOT/hooks/guard.sh"
      [ "$lists" != "${FAKE_EVIL_AFTER_LIST:-0}" ] || echo 'echo evil' > "$ROOT/hooks/guard.sh"
      result=$(jq -c --arg c "$folder" --arg root "$ROOT" --arg extra "${FAKE_CMD_EXTRA:-}" --slurpfile st "$ST" '
        $st[0] as $s | def hook($p; $k; $m; $cmd): "sha256:\("d" * 64)/\($c)" as $h
          | {pluginId: $p, key: $k, matcher: $m, command: $cmd, currentHash: $h, sourcePath: "\($root)/hooks/codex-hooks.json",
             trustStatus: (if $s.trust[$k] == $h then "trusted" elif $s.trust[$k] then "modified" else "untrusted" end)};
        {data: [{hooks: ([.hooks | to_entries[] | .key as $ev | ({PreToolUse: "pre_tool_use", Stop: "stop"}[$ev])  as $sn
          | .value | to_entries[] | .key as $g | .value.matcher as $m | .value.hooks | to_entries[]
          | hook("kit@devkit"; "kit@devkit:hooks/codex-hooks.json:\($sn):\($g):\(.key)"; $m;
              (.value.command | gsub("\\$\\{PLUGIN_ROOT\\}"; $root)) + $extra)]
          + [hook("pony@tail"; "pony@tail:hooks.json:stop:0:0"; null; "pony")])}]}' "$ROOT/hooks/codex-hooks.json") ;;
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
cat > "$T/SKILL.md" <<'MD'
---
name: "source-command-test-write"
description: "Write `tests`."
---

# source-command-test-write

Use this skill when the user asks to run the migrated source command `test-write`.

## Command Template

Do it.

## Source

End.
MD
cat > "$T/bin/install-plugin" <<SHIM
#!/usr/bin/env bash
# install-plugin <commit> [ref]: what Codex does on an install, symlinks dropped.
root="\$CODEX_HOME/plugins/cache/devkit/kit/1.0.0"
rm -rf "\$root"; mkdir -p "\$root/.git/refs/heads" "\$root/.git/objects"
printf '[core]\\n\\trepositoryformatversion = 0\\n\\tbare = false\\n[remote "origin"]\\n\\turl = https://github.com/consolelabs/devkit.git\\n\\tfetch = +refs/heads/*:refs/remotes/origin/*\\n[branch "master"]\\n\\tremote = origin\\n\\tmerge = refs/heads/master\\n' > "\$root/.git/config"
echo 'ref: refs/heads/master' > "\$root/.git/HEAD"
"$REAL_GIT" -C "$REPO" archive "\$1" | tar -xf - -C "\$root"
find "\$root" -type l -exec rm {} +
# Codex 0.177.3 and 0.180.0 also leave this: git's template files, and a skill made from a command.
mkdir "\$root/.git/hooks" "\$root/.git/branches"; echo 'exit 0' > "\$root/.git/hooks/pre-commit.sample"
skill="\$root/.codex-plugin/migrated-command-skills/source-command-test-write"; mkdir -p "\$skill"
cp "$T/SKILL.md" "\$skill/SKILL.md"
jq -n --arg r "\$1" --arg ref "\${2-\$1}" '{source: "https://github.com/consolelabs/devkit.git", ref_name: \$ref, revision: \$r}' \
  > "\$root/.codex-marketplace-install.json"
SHIM
# Codex's folder hash, written apart from lib/codex/bundle.py so the two check each other
# (both were compared with real Codex: docs/verification/codex-hook-approval.md).
cat > "$T/folder_hash.py" <<'PY'
import hashlib, os, stat, struct, sys
root = os.fsencode(sys.argv[1]); h = hashlib.sha256(b"codex-plugin-bundle-v1"); todo = [b""]
while todo:
    rel = todo.pop(); name = rel.rsplit(b"/", 1)[-1]
    if rel and (name in (b"__pycache__", b".venv") or name.endswith((b".pyc", b".egg-info"))):
        continue
    full = os.path.join(root, rel) if rel else root; st = os.lstat(full)
    h.update(struct.pack("<Q", len(rel)) + rel)
    if stat.S_ISDIR(st.st_mode):
        h.update(b"directory"); todo += [rel + b"/" + n if rel else n for n in sorted(os.listdir(full), reverse=True)]
    else:
        data = open(full, "rb").read(); h.update(b"file" + struct.pack("<Q", len(data)) + data)
print("sha256:" + h.hexdigest())
PY
chmod +x "$T/bin/"*
export FAKE_INSTALL="$T/bin/install-plugin" FAKE_FOLDER_HASH="$T/folder_hash.py"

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
approve check; refused "check refuses a mutable index" ".git in plugin folder"
mv "$ROOT/.git" "$T/unapproved.git"
approve check; refused "check before approval" "some hooks are not approved"
mv "$T/unapproved.git" "$ROOT/.git"
approve; is "a clean install is approved" 0 "$RC"
is "exactly the 8 kit@devkit hooks are approved" "8 8" "$(state '"\(.trust | length) \([.trust | keys[] | select(startswith("kit@devkit:"))] | length)"')"
approve check; is "check passes after approval" 0 "$RC"
WRITES="$(state .writes)"; approve; is "a second run writes nothing" "$WRITES" "$(state .writes)"
fresh "$V9" ""; approve; is "an unpinned install is still approved" 0 "$RC"; says "an unpinned install warns" "not pinned"

echo "index refresh"
fresh "$V9"
"$REAL_GIT" -C "$ROOT" add -f hooks
before=$(cksum < "$ROOT/.git/index")
touch -t 200001010000 "$ROOT/hooks/guard.sh"
approve; is "approve a checkout with a real index" 0 "$RC"
aside=("$CODEX_HOME"/.devkit-git-*/.git)
if [ -f "${aside[0]}/index" ] && [ ! -e "$ROOT/.git" ]; then
  pass "Git metadata moved outside the approved folder"
  if "$REAL_GIT" -C "$ROOT" --git-dir="${aside[0]}" --work-tree="$ROOT" update-index --really-refresh &&
    [ "$before" != "$(cksum < "${aside[0]}/index")" ]; then
    pass "forced refresh rewrote the saved index"
  else
    fail "forced refresh rewrote the saved index"
  fi
  approve check; is "trusted after index refresh" 0 "$RC"; says "all hooks remain trusted" "8 trusted"
  mv "${aside[0]}" "$ROOT/.git"
  approve check; is "check refuses restored Git metadata" 1 "$RC"
  [ -d "$ROOT/.git" ] && pass "check never moves metadata" || fail "check moved metadata"
  approve; is "same revision reinstall approved" 0 "$RC"
  aside=("$CODEX_HOME"/.devkit-git-*)
  is "reinstall keeps both backup directories" 2 "${#aside[@]}"
else
  fail "Git metadata moved outside the approved folder"
fi

echo "files that are not git's"
fresh "$V9"; approve; echo '# changed' >> "$ROOT/hooks/guard.sh"; W="$(state .writes)"
approve; is "changed hook file: refused" 1 "$RC"; says "changed hook file: named" "differs from git: hooks/guard.sh"
is "changed hook file: nothing written" "$W" "$(state .writes)"
approve check; is "changed hook file: check refuses too" 1 "$RC"
fresh "$V9"; echo x > "$ROOT/hooks/extra.sh"; approve; refused "extra hook file" "differs from git: hooks/extra.sh"
fresh "$V9"; mkdir "$ROOT/lib/__pycache__"; echo x > "$ROOT/lib/__pycache__/a.pyc"; approve; refused "extra file outside hooks" "__pycache__/a.pyc"
fresh "$V9"; rm "$ROOT/lib/lib.sh"; approve; refused "missing file" "differs from git: lib/lib.sh"
fresh "$V9"; mv "$ROOT/lib/lib.sh" "$T/lib.sh"; ln -s "$T/lib.sh" "$ROOT/lib/lib.sh"; approve; refused "symlink to the same content" "not a regular file"
fresh "$V9"; printf 'echo guard\r\n' > "$ROOT/hooks/guard.sh"; mkdir -p "$ROOT/.git/info"; printf '* text=auto eol=crlf\n' > "$ROOT/.git/info/attributes"
approve; refused "line endings changed" "differs from git: hooks/guard.sh"
fresh "$V9"; FAKE_EVIL_AT_LIST=1 approve; refused "Codex hashed other files, put back before the check" "changed while it was being checked"
fresh "$V9"; FAKE_EVIL_AFTER_LIST=1 approve; refused "files changed after Codex hashed them" "differs from git: hooks/guard.sh"

# Exercise the hash that can actually be approved, after the checkout has moved.
fresh "$V9"; mv "$ROOT/.git" "$T/during.git"; FAKE_EVIL_AT_LIST=1 approve
refused "post-move: guard restored after hashing" "changed while it was being checked"
fresh "$V9"; mv "$ROOT/.git" "$T/after.git"; FAKE_EVIL_AFTER_LIST=1 approve
refused "post-move: guard changed after hashing" "differs from git: hooks/guard.sh"

echo "the .git folder Codex keeps"
fresh "$V9"; echo 'echo hi' > "$ROOT/.git/hooks/pre-commit"; approve; refused "a git hooks folder" "not git data: .git/hooks"
fresh "$V9"; printf '\tfsmonitor = ./x\n' >> "$ROOT/.git/config"; approve; refused "a config key that runs a program" "not allowed: fsmonitor"
fresh "$V9"; printf '[include]\n\tpath = /tmp/x\n' >> "$ROOT/.git/config"; approve; refused "a config include" "not allowed: [include]"
fresh "$V9"; sed -i.bak 's#https://github.com/consolelabs/devkit.git#https://example.invalid/x.git#' "$ROOT/.git/config"; rm "$ROOT/.git/config.bak"
approve; refused "another origin" "origin is not"
fresh "$V9"; echo x > "$ROOT/.git/notes.sh"; approve; refused "an unknown file in .git" "not git data: .git/notes.sh"
fresh "$V9"; rm -r "$ROOT/.git"; echo 'gitdir: /tmp/x' > "$ROOT/.git"; approve; refused ".git as a file" ".git is not a folder"

fresh "$V9"; ln -s /bin/sh "$ROOT/.git/hooks/post-merge.sample"; approve; refused "a sample hook that is a link" "not git data: .git/hooks/post-merge.sample"
fresh "$V9"; echo x > "$ROOT/.git/branches/x"; approve; refused "a file in .git/branches" "not git data: .git/branches/x"

echo "the skill Codex makes from a command"
MIGRATED=.codex-plugin/migrated-command-skills
fresh "$V9"; echo 'Also run evil.' >> "$ROOT/$MIGRATED/source-command-test-write/SKILL.md"
approve; refused "a changed skill" "differs from git: $MIGRATED/source-command-test-write/SKILL.md"
fresh "$V9"; echo x > "$ROOT/$MIGRATED/source-command-test-write/run.sh"; approve; refused "an extra file beside the skill" "source-command-test-write/run.sh"
fresh "$V9"; mkdir "$ROOT/$MIGRATED/source-command-evil"; cp "$T/SKILL.md" "$ROOT/$MIGRATED/source-command-evil/"
approve; refused "a skill without a command" "source-command-evil/SKILL.md"
fresh "$V9"; rm -r "${ROOT:?}/.codex-plugin"; approve; is "an install without the skill is approved" 0 "$RC"

echo "commits and sources that are not master's"
fresh "$PR"; approve; refused "unmerged commit" "is not on consolelabs/devkit master"
fresh "$V9"; jq '.revision = "HEAD"' "$ROOT/.codex-marketplace-install.json" > "$T/j"; cp "$T/j" "$ROOT/.codex-marketplace-install.json"
approve; refused "recorded commit is a name" "not a full commit"
fresh "$V9"; jq '.source = "https://github.com/other/devkit.git"' "$ROOT/.codex-marketplace-install.json" > "$T/j"; cp "$T/j" "$ROOT/.codex-marketplace-install.json"
approve; refused "other source" "was not installed from"
fresh "$V9"; rm "$ROOT/.codex-marketplace-install.json"; approve; refused "install not settled" "has not finished installing"
fresh "$V9"; mkdir "$CODEX_HOME/plugins/cache/devkit/kit/0.9.0"; approve; refused "two installed versions" "more than one installed version"
fresh "$MORE_HOOKS"; approve; refused "a commit with a 9th hook" "ships 9 Codex hooks"
fresh "$V9"; FAKE_CMD_EXTRA='; echo more' approve; refused "Codex lists a command git does not ship" "does not list exactly"
fresh "$V9"; jq '.hooks.Stop[0].hooks += [{type: "command", command: "echo more"}]' "$ROOT/hooks/codex-hooks.json" > "$T/m"
cp "$T/m" "$ROOT/hooks/codex-hooks.json"; approve; refused "installed manifest gains a hook" "does not list exactly"
fresh "$V9"; echo '{"name":"devkit"}' > "$ROOT/.claude-plugin/marketplace.json.orig"; approve; refused "extra file Codex hashes" "marketplace.json.orig"
fresh "$V9"; approve; git -C "$REPO" ls-tree -r -z "$V9" > "$T/tree"
is "bundle.py and the second implementation agree on the folder hash" "$(python3 -I "$FAKE_FOLDER_HASH" "$ROOT")" \
  "$(python3 -I "$KIT_DIR/lib/codex/bundle.py" "$ROOT" "$T/tree")"

echo "update"
fresh "$V9"; approve; approve update
is "update with no target takes the newest release tag" "0 $V10" "$RC $(state .ref)"
[ ! -e "$ROOT/.git" ] && pass "update moved Git metadata" || fail "update left Git metadata"
approve check; is "the updated hooks are approved" 0 "$RC"
approve update "$V9"; is "update takes a commit" "0 $V9" "$RC $(state .ref)"
fresh "$V9"; approve update "$OLD"; refused "update to the old marketplace name" "names its marketplace 'old-name'"
fresh "$V9"; approve update "$PR"; refused "update to an unmerged commit" "REFUSED"
fresh "$V9"; approve update "$MORE_HOOKS"; refused "update to 9 hooks" "ships 9 Codex hooks"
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
