#!/bin/bash
# devkit installer
# Merges hooks into ~/.claude/settings.json, symlinks commands and skills.
# Idempotent: safe to re-run.
#
# v1.1: Fixed jq merge (concat arrays, don't deduplicate by matcher).
# Added --uninstall flag. Backs up settings.json before modifying.
#
# v1.2 (ID-277 SG-04): layered install. The spine (safety-gate, ship-gate,
# secrets-guard, commit-format, anti-rationalization) is always wired; everything else is an opt-in module via `--with <a,b,c>`, recorded in a
# `kit.toml [modules]` manifest. A re-run is additive (never un-wires a previously
# wired hook); `--prune --with <modules>` is the explicit trim path.
#
# v1.3: one module table (lib/config/modules.tsv) feeds this script. A FRESH
# install wires the spine plus the table's `core` modules; an existing install keeps its set.
# When the Claude Code plugin is installed the script refuses to also wire hooks (`--force-both`
# overrides), using lib/onboard-detect.sh.

set -euo pipefail

# Fail fast on missing prerequisites (gauntlet round-1 finding: an unguarded
# jq call at the settings-merge step crashed MID-install on a jq-less machine;
# the front door must refuse before any write happens).
for prereq in jq git; do
  if ! command -v "${prereq}" >/dev/null 2>&1; then
    echo "devkit install requires '${prereq}' (docs/reference/install.md: Requirements)." >&2
    echo "Install it first (brew/apt, or a static binary on PATH), then re-run." >&2
    exit 1
  fi
done

KIT_DIR="$(cd "$(dirname "$0")" && pwd)"
CLAUDE_DIR="${CLAUDE_DIR:-$HOME/.claude}"   # overridable for fixture installs (SPEC-066)
# The install root is ~/.claude/devkit. The old root ~/.claude/dwarves-kit stays a symlink to it, so
# every hook command, shim and doc path that still names the old root resolves to the same files.
KIT_HOME="$CLAUDE_DIR/devkit"
KIT_LEGACY_HOME="$CLAUDE_DIR/dwarves-kit"
# An --uninstall on a host never upgraded works on the old root, which is still a real directory.
if [ "${1:-}" = "--uninstall" ] && [ ! -e "$KIT_HOME" ] && [ ! -L "$KIT_HOME" ] && [ -d "$KIT_LEGACY_HOME" ]; then
  KIT_HOME="$KIT_LEGACY_HOME"
fi
SETTINGS_FILE="$CLAUDE_DIR/settings.json"
BACKUP_DIR="$CLAUDE_DIR/backups"

# Claude Code mods shipped in integrations/claude-code/<name>/. One list drives the install, the
# plugin-compat install and the uninstall; a mod's runtime parts are copied, its tests stay behind.
KIT_MOD_BASE="integrations/claude-code"
KIT_MODS="board-pane secrets-veil memory-lens loop-detective context-inspector"
KIT_MOD_PARTS=".claude-plugin hooks src types LICENSE VENDORED.md"

# Implementation playbooks referenced by agents/, commands/, hooks/, or lib/,
# plus sibling playbooks they point to (threat-modeling.md -> red-team-engagement.md).
# Out-of-place installs copy only these files instead of unreferenced playbooks.
KIT_IMPL_PLAYBOOKS="cloudflare.md coding-hygiene.md exploratory-testing.md financial-data-handling.md frontend-design-engineering.md red-team-engagement.md security.md test-case-design.md testing-strategy.md threat-modeling.md"

# Temp files: every mktemp joins KIT_TMPS, and one EXIT trap removes what is left. Under --json the
# same trap prints the envelope first.
KIT_TMPS=()
KIT_JSON=0
kit_cleanup_tmps() {
  local rc=$?
  [ "$KIT_JSON" != 1 ] || kit_json_emit "$rc"
  [ "${#KIT_TMPS[@]}" -eq 0 ] || rm -rf "${KIT_TMPS[@]}"
}
trap kit_cleanup_tmps EXIT

# --json: stdout carries one AX envelope instead of the prose, {schema:
# devkit.install.<install|uninstall>/1, ok, code, exit_code, state, warnings}. The prose and stderr
# go to temp files while the installer runs; the EXIT trap replays stderr and parses the tagged
# lines: state.ok/skipped/refused are the [ok]/[skip]/[refused] lines, warnings the [warn] lines
# plus every stderr line. A run that printed a [refused] line reads code REFUSED and ok false even
# when it exits 0 (the plugin-compat install). A missing jq or git still refuses in prose, before this point.
_kit_args=()
for _arg in "$@"; do if [ "$_arg" = --json ]; then KIT_JSON=1; else _kit_args+=("$_arg"); fi; done
set -- ${_kit_args[@]+"${_kit_args[@]}"}
unset _arg _kit_args
KIT_JSON_MODE=install
[ "${1:-}" != "--uninstall" ] || KIT_JSON_MODE=uninstall
if [ "$KIT_JSON" = 1 ]; then
  KIT_JSON_OUT="$(mktemp "${TMPDIR:-/tmp}/kit-install.XXXXXX")"
  KIT_JSON_ERR="$(mktemp "${TMPDIR:-/tmp}/kit-install.XXXXXX")"
  KIT_TMPS+=("$KIT_JSON_OUT" "$KIT_JSON_ERR")
  exec 3>&1 4>&2 1>"$KIT_JSON_OUT" 2>"$KIT_JSON_ERR"
fi
kit_json_emit() {
  exec 1>&3 2>&4
  cat "$KIT_JSON_ERR" >&2
  jq -n --argjson rc "$1" --arg mode "$KIT_JSON_MODE" --arg out "$(cat "$KIT_JSON_OUT")" --arg err "$(cat "$KIT_JSON_ERR")" \
    --arg claude "$CLAUDE_DIR" --arg kit "$KIT_DIR" --arg inst "${KIT_INSTALL_MODE:-}" --arg mods "${KIT_ENABLED_MODULES:-}" '
    def lines: split("\n") | map(select(length > 0));
    def tagged(t): ($out + "\n" + $err) | lines | map(select(startswith("[" + t + "] ")) | ltrimstr("[" + t + "] "));
    (if $rc != 0 then "ERROR" elif (tagged("refused") | length) > 0 then "REFUSED" else "OK" end) as $code |
    {schema: "devkit.install.\($mode)/1", ok: ($code == "OK"), code: $code, exit_code: $rc,
     state: {mode: $mode, claude_dir: $claude, kit_dir: $kit, install_mode: (if $inst == "" then null else $inst end),
             enabled_modules: ($mods | split(" ") | map(select(length > 0))),
             ok: tagged("ok"), skipped: tagged("skip"), refused: tagged("refused")},
     warnings: (tagged("warn") + ($err | lines))}'
}

# kit_settings_preflight -- refuse before any write when settings.json is not one JSON object. The
# file is left as is, with a copy in backups/. An absent or empty file is fine: nothing to lose.
kit_settings_preflight() {
  local bak
  [ -s "$SETTINGS_FILE" ] || return 0
  jq -se 'length == 1 and (.[0] | type == "object")' "$SETTINGS_FILE" >/dev/null 2>&1 && return 0
  bak="$BACKUP_DIR/settings-invalid-$(date +%Y%m%d-%H%M%S).json"
  mkdir -p "$BACKUP_DIR" && cp "$SETTINGS_FILE" "$bak" || bak="(none, the copy failed)"
  echo "[error] $SETTINGS_FILE is not a valid JSON object. It is left untouched; nothing was changed." >&2
  echo "        Fix it (check with: jq . $SETTINGS_FILE), then re-run. Backup copy: $bak" >&2
  exit 1
}

# kit_settings_update <jq args...> -- the ONE writer of settings.json. Runs jq over the current file
# ({} when absent or empty) into a temp file beside it, checks the result is one JSON object, then
# renames it into place, so a crash leaves the old file or the new one. A symlinked settings.json
# keeps its link, and the file keeps its mode. Any failure exits 1 with the file unchanged.
kit_settings_update() {
  local dst="$SETTINGS_FILE" link tmp mode="" hops=0
  while [ -L "$dst" ] && [ "$hops" -lt 40 ]; do
    link="$(readlink "$dst")"
    case "$link" in /*) dst="$link" ;; *) dst="$(dirname "$dst")/$link" ;; esac
    hops=$((hops + 1))
  done
  if mkdir -p "$(dirname "$dst")" && tmp="$(mktemp "$(dirname "$dst")/.settings.json.XXXXXX")"; then
    KIT_TMPS+=("$tmp")
    if [ -e "$dst" ]; then mode="$(stat -c '%a' "$dst" 2>/dev/null || stat -f '%Lp' "$dst" 2>/dev/null || true)"; fi
    [ -n "$mode" ] || mode="$(printf '%o' $((0666 & ~$(umask))))"
    if { if [ -s "$dst" ]; then cat "$dst"; else echo '{}'; fi; } | jq "$@" > "$tmp" \
      && jq -se 'length == 1 and (.[0] | type == "object")' "$tmp" >/dev/null 2>&1 \
      && chmod "$mode" "$tmp"; then
      if cmp -s "$tmp" "$dst" || mv -f "$tmp" "$dst"; then return 0; fi
    fi
  fi
  echo "[error] Could not update $SETTINGS_FILE; it is unchanged. Fix the cause above, then re-run." >&2
  exit 1
}

# The kit shipped a statusline.sh once; a settings.json that still names it points at no file.
KIT_JQ_STRIP_STATUSLINE='def strip_kit_statusline:
  if ((.statusLine.command? // "") | tostring | test("(dwarves-kit|\\.claude/devkit)/hooks/statusline\\.sh")) then del(.statusLine) else . end;'

# Hooks the kit no longer ships. An upgrade would leave their old copies in the installed hooks
# folder, where a stale manifest still runs them. Named one by one: never a glob, never the folder.
KIT_REMOVED_HOOKS="auto-format.sh citation-guard.sh codebase-index.sh output-offload.sh prose-rag.sh slop-cleaner.sh spec-drift-guard.sh statusline.sh tool-policy-guard.sh"
kit_drop_removed_hooks() { # kit_drop_removed_hooks <installed hooks folder>
  local name file
  [ -d "$1" ] && [ ! -L "$1" ] || return 0
  for name in $KIT_REMOVED_HOOKS; do
    file="$1/$name"
    if [ -f "$file" ] && [ ! -L "$file" ]; then
      rm -f "$file"
      echo "[ok] Removed retired hook: $file"
    fi
  done
}

# An agy or Devin config written by an earlier install still lists removed guards. Rewrite its kit
# rows where it already runs this install's guards; a runtime with none is never wired here.
kit_refresh_runtime_manifests() {
  local rt cfg path real home_real kit_real
  home_real="$(cd "$KIT_HOME" 2>/dev/null && pwd -P)" || return 0
  kit_real="$(cd "$KIT_DIR" && pwd -P)"
  for rt in agy devin; do
    case "$rt" in
      agy) cfg="${AGY_HOOKS_CONFIG:-$HOME/.gemini/config/hooks.json}" ;;
      devin) cfg="${DEVIN_CONFIG:-$HOME/.config/devin/config.json}" ;;
    esac
    [ -f "$cfg" ] || continue
    path="$(jq -r --arg rt "$rt" '[.. | .command? // empty | strings
      | capture("\"(?<root>[^\"]+)/hooks/anchor-root\\.sh\" --runtime " + $rt + " ")? | .root]
      | first // empty' "$cfg" 2>/dev/null || true)"
    [ -n "$path" ] || continue
    real="$(cd "$path" 2>/dev/null && pwd -P || true)"
    if [ "$real" != "$home_real" ] && [ "$real" != "$kit_real" ]; then
      echo "[keep] $cfg runs guards from $path, not this install; refresh it with: agent-hooks install --runtime $rt"
    elif bash "$KIT_DIR/bin/agent-hooks" install --runtime "$rt" --config "$cfg" --root "$real" >/dev/null; then
      echo "[ok] Refreshed the $rt guard rows in $cfg"
    else
      echo "[warn] Could not refresh $cfg; run: agent-hooks install --runtime $rt"
    fi
  done
}

# jq: drop the kit's own hooks, and any group or event that ends empty because of it. A hook group in
# a shape the kit does not know stays as is.
KIT_JQ_STRIP_HOOKS='def strip_kit_hooks:
  if (.hooks | type) != "object" then . else
    .hooks |= with_entries(
      (.value | length) as $before
      | .value |= (if type == "array" then map(
          if type == "object" and (.hooks | type) == "array" and (.hooks | length) > 0
          then .hooks |= map(select((.command? // "") | tostring | (contains("dwarves-kit") or contains("/.claude/devkit/")) | not)) | select(.hooks | length > 0)
          else . end) else . end)
      | select($before == 0 or (.value | length) > 0))
  end;'

# INSTALL-MANIFEST: what this installer added that cannot be told apart from a user's own by looking
# at it, one `key=value` line each. `deny=<rule>` is a permissions.deny rule that was not in
# settings.json before the kit merged it; `agent=<file> <git blob id>` is an agent file as copied.
# Written by every install mode that adds one, the in-place one included (gitignored there).
KIT_MANIFEST="$KIT_HOME/INSTALL-MANIFEST"
kit_manifest_get() { sed -n "s/^$1=//p" "$KIT_MANIFEST" 2>/dev/null || true; }
# kit_manifest_set <key> <values, one per line> -- replace every <key> line, keep the rest.
kit_manifest_set() {
  local tmp
  mkdir -p "$(dirname "$KIT_MANIFEST")"
  tmp="$(mktemp "$KIT_MANIFEST.XXXXXX")"; KIT_TMPS+=("$tmp")
  { sed "/^$1=/d" "$KIT_MANIFEST" 2>/dev/null || true; printf '%s\n' "$2" | sed -e '/^$/d' -e "s/^/$1=/"; } > "$tmp"
  mv -f "$tmp" "$KIT_MANIFEST"
}

# kit_owns_command_link <path> -- true for a symlink into this kit, into the install dir, or into
# another kit checkout (the clone moved, or a second clone installed it).
kit_owns_command_link() {
  local target root
  [ -L "$1" ] || return 1
  target="$(readlink "$1")"
  case "$target" in "$KIT_DIR"/*|"$KIT_HOME"/*|"$KIT_LEGACY_HOME"/*) return 0 ;; esac
  [ "$1" -ef "$KIT_DIR/commands/${1##*/}" ] && return 0   # the same file through another spelling of the path
  root="${target%/commands/*}"
  [ "$root" != "$target" ] && [ -f "$root/install.sh" ] \
    && [ "$(jq -r '.name // empty' "$root/.claude-plugin/plugin.json" 2>/dev/null)" = "kit" ]
}

# kit_owns_agent <file name> -- true when $CLAUDE_DIR/agents/<name> is a copy the kit made and nobody
# edited: equal to this checkout's file, to the copy the manifest recorded, or (an install older
# than the manifest) to any version of that agent in the kit's git history.
kit_owns_agent() {
  local file="$CLAUDE_DIR/agents/$1" blob
  [ -f "$file" ] && [ ! -L "$file" ] || return 1
  cmp -s "$file" "$KIT_DIR/agents/$1" && return 0
  blob="$(git hash-object --no-filters "$file" 2>/dev/null)" || return 1
  case "
$(kit_manifest_get agent)
" in *"
$1 $blob
"*) return 0 ;; esac
  [ -n "$(git -C "$KIT_DIR" log --all --full-history --find-object="$blob" -1 --format=%h -- "agents/$1" 2>/dev/null)" ]
}

# kit_drop_mod_dirs <path>... -- remove each path from env.CLAUDE_CODE_PLUGIN_DIRS in settings.json
# (every other entry stays) and drop the key when it ends empty.
kit_drop_mod_dirs() {
  [ -s "$SETTINGS_FILE" ] || return 0
  local drop
  drop="$(printf '%s\n' "$@" | jq -R . | jq -s .)"
  kit_settings_update --argjson d "$drop" '
    if (.env.CLAUDE_CODE_PLUGIN_DIRS // null) == null then .
    else
      (.env.CLAUDE_CODE_PLUGIN_DIRS | split(":") | map(select(length > 0 and (. as $e | $d | index($e) | not)))) as $rest
      | if ($rest | length) == 0 then del(.env.CLAUDE_CODE_PLUGIN_DIRS) | if .env == {} then del(.env) else . end
        else .env.CLAUDE_CODE_PLUGIN_DIRS = ($rest | join(":")) end
    end
  '
}

# kit_mod_skip_dup <name> -- when another entry of env.CLAUDE_CODE_PLUGIN_DIRS already loads a plugin
# called <name> (its plugin.json name, else the folder name; a leading ~ is HOME), print one [skip]
# line, drop the kit's own entries for <name> so it never loads twice, and return 0. Else return 1.
kit_mod_skip_dup() {
  local name="$1" own_copy="$KIT_HOME/$KIT_MOD_BASE/$1" own_checkout="$KIT_DIR/$KIT_MOD_BASE/$1" entry resolved found
  local own_old="$KIT_LEGACY_HOME/$KIT_MOD_BASE/$1"   # the copy as an install under the old root name registered it
  [ -f "$SETTINGS_FILE" ] || return 1
  while IFS= read -r entry; do
    [ -n "$entry" ] || continue
    if [ "$entry" = "$own_copy" ] || [ "$entry" = "$own_checkout" ] || [ "$entry" = "$own_old" ]; then continue; fi
    case "$entry" in \~|\~/*) resolved="$HOME${entry#\~}" ;; *) resolved="$entry" ;; esac
    resolved="${resolved%/}"
    found=$(jq -r '.name // empty' "$resolved/.claude-plugin/plugin.json" 2>/dev/null || true)
    [ -n "$found" ] || found="${resolved##*/}"
    if [ "$found" = "$name" ]; then
      echo "[skip] $name already loaded from $entry"
      kit_drop_mod_dirs "$own_copy" "$own_checkout" "$own_old"
      return 0
    fi
  done < <(jq -r '(.env.CLAUDE_CODE_PLUGIN_DIRS // "") | split(":")[]' "$SETTINGS_FILE" 2>/dev/null)
  return 1
}

# Generated skill adapters (lib/registry/agent-skills.sh) that let agy, Codex and Devin run the core
# commands. Linked into ~/.agents/skills only: Claude Code already lists the commands themselves.
KIT_ADAPTERS="$KIT_DIR/integrations/agent-skills"

# kit_owns_adapter_link <path> -- true for a symlink that points, or resolves, into this kit's adapters.
kit_owns_adapter_link() {
  local adapters_real
  [ -L "$1" ] || return 1
  case "$(readlink "$1")" in "$KIT_ADAPTERS/"*) return 0 ;; esac
  adapters_real="$(cd -P "$KIT_ADAPTERS" 2>/dev/null && pwd)" || return 1
  case "$(cd -P "$1" 2>/dev/null && pwd)" in "$adapters_real/"*) return 0 ;; esac
  return 1
}

# kit_link_agent_skills -- link every adapter folder, prune the kit's own dangling links, and leave
# every folder or link the kit does not own.
kit_link_agent_skills() {
  local root="$HOME/.agents/skills" src dst
  mkdir -p "$root"
  if [ "$root" -ef "$CLAUDE_DIR/skills" ] || [ "$root" -ef "$KIT_DIR/.agents/skills" ]; then
    echo "[warn] $root is also a Claude Code skills folder; agent skill adapters not linked"
    return 0
  fi
  for dst in "$root/"kit-*; do
    if [ ! -e "$dst" ] && kit_owns_adapter_link "$dst"; then
      rm "$dst"; echo "[ok] Removed stale agent skill link: ${dst##*/}"
    fi
  done
  for src in "$KIT_ADAPTERS/"kit-*; do
    [ -f "$src/SKILL.md" ] || continue
    dst="$root/${src##*/}"
    [ "$dst" -ef "$src" ] && continue
    if { [ -e "$dst" ] || [ -L "$dst" ]; } && ! kit_owns_adapter_link "$dst"; then
      echo "[warn] $dst is not the kit's; left as is"; continue
    fi
    ln -sfn "$src" "$dst"
    echo "[ok] Linked agent skill: ${src##*/}"
  done
}

# What an old install root may hold: the files the installer wrote there, and the data hooks keep there.
KIT_LEGACY_OWNED="AGENTS.md WORKFLOW.md VERSION bin docs hooks lib integrations policy settings.json kit.toml INSTALL-MANIFEST INSTALL-STAMP .DS_Store"
KIT_LEGACY_DATA="logs state tool-policy.json"

# kit_merge_tree <src> <dst> <check|apply> -- move each entry of <src> into <dst>, never over one.
# A dir on both sides merges entry by entry; a stale link, or a file equal to the one in <dst>, is
# dropped from <src>; two different files are a conflict. check moves nothing and returns 1 on a conflict.
kit_merge_tree() {
  local src="$1" dst="$2" mode="$3" e name rc=0
  for e in "$src"/* "$src"/.[!.]* "$src"/..?*; do
    { [ -e "$e" ] || [ -L "$e" ]; } || continue
    name="${e##*/}"
    if [ ! -e "$dst/$name" ] && [ ! -L "$dst/$name" ]; then
      [ "$mode" = check ] || mv "$e" "$dst/$name"
    elif [ -d "$e" ] && [ ! -L "$e" ] && [ -d "$dst/$name" ]; then
      kit_merge_tree "$e" "$dst/$name" "$mode" || rc=1
      [ "$mode" = check ] || rmdir "$e" 2>/dev/null || true
    elif [ -L "$e" ] || { [ -f "$e" ] && [ -f "$dst/$name" ] && cmp -s "$e" "$dst/$name"; }; then
      [ "$mode" = check ] || rm "$e"
    else
      echo "[conflict] $e differs from $dst/$name" >&2
      rc=1
    fi
  done
  return "$rc"
}

# kit_migrate_legacy_root -- turn the old root ~/.claude/dwarves-kit into ~/.claude/devkit plus a
# symlink back. A symlinked checkout keeps its target under the new name; a checkout cloned into the
# old root stays put and the new name links to it. A real install dir moves entry by entry: logs/
# and state/ merge without overwriting, the installer's own files move (or go to $BACKUP_DIR when the
# new root has them already), stale links are dropped. Nothing moves while the old root holds a name
# this list does not know or a data file that differs from the new root's: the install stops instead.
kit_migrate_legacy_root() {
  local old="$KIT_LEGACY_HOME" new="$KIT_HOME" e name unknown="" stash=""
  if [ -L "$old" ]; then
    [ "$(readlink "$old")" = devkit ] && return 0
    if [ -e "$new" ] || [ -L "$new" ]; then
      if [ "$old" -ef "$new" ]; then
        rm "$old" && ln -s devkit "$old" && echo "[ok] $old now links to devkit"
        return 0
      fi
      echo "[error] $old links to $(readlink "$old") and $new also exists; keep one, then re-run." >&2
      return 1
    fi
    mv "$old" "$new" && ln -s devkit "$old"
    echo "[ok] Moved the install link to $new; $old now links to it"
    return 0
  fi
  [ -d "$old" ] || return 0
  if [ "$KIT_DIR" -ef "$old" ] || { [ -e "$old/.git" ] && [ -f "$old/install.sh" ]; }; then
    if [ ! -e "$new" ] && [ ! -L "$new" ]; then
      ln -s dwarves-kit "$new" && echo "[ok] $old is a checkout; $new now links to it"
      return 0
    fi
    [ "$new" -ef "$old" ] && return 0
    echo "[error] $old is a checkout and $new also exists; keep one, then re-run." >&2
    return 1
  fi
  for e in "$old"/* "$old"/.[!.]* "$old"/..?*; do
    { [ -e "$e" ] || [ -L "$e" ]; } || continue
    [ -L "$e" ] && continue
    name="${e##*/}"
    case " $KIT_LEGACY_OWNED $KIT_LEGACY_DATA " in *" $name "*) continue ;; esac
    case "$name" in *.pre-symlink.bak.*) continue ;; esac
    unknown="$unknown $name"
  done
  if [ -n "$unknown" ]; then
    echo "[error] $old holds files the kit does not know:$unknown" >&2
    echo "        Nothing was moved. Move them out of $old, then re-run install.sh." >&2
    return 1
  fi
  if { [ -e "$new" ] || [ -L "$new" ]; } && [ ! -d "$new" ]; then
    echo "[error] $new exists and is not a directory; nothing was moved." >&2
    return 1
  fi
  if [ -d "$new" ]; then
    for name in $KIT_LEGACY_DATA; do
      e="$old/$name"
      { [ -e "$e" ] && [ ! -L "$e" ]; } || continue
      { [ -e "$new/$name" ] || [ -L "$new/$name" ]; } || continue
      if [ -d "$e" ] && [ -d "$new/$name" ]; then
        kit_merge_tree "$e" "$new/$name" check || unknown="$unknown $name"
      elif ! { [ -f "$e" ] && [ -f "$new/$name" ] && cmp -s "$e" "$new/$name"; }; then
        echo "[conflict] $e differs from $new/$name" >&2
        unknown="$unknown $name"
      fi
    done
    if [ -n "$unknown" ]; then
      echo "[error] $old and $new both hold different data in:$unknown" >&2
      echo "        Nothing was moved. Merge them by hand, then re-run install.sh." >&2
      return 1
    fi
  fi
  mkdir -p "$new"
  for e in "$old"/* "$old"/.[!.]* "$old"/..?*; do
    { [ -e "$e" ] || [ -L "$e" ]; } || continue
    name="${e##*/}"
    if [ ! -e "$new/$name" ] && [ ! -L "$new/$name" ]; then
      mv "$e" "$new/$name"
    elif [ -L "$e" ]; then
      rm "$e"
    else
      case " $KIT_LEGACY_DATA " in
        *" $name "*)
          if [ -d "$e" ]; then kit_merge_tree "$e" "$new/$name" apply && rmdir "$e"; else rm "$e"; fi ;;
        *)
          [ -n "$stash" ] || { stash="$BACKUP_DIR/dwarves-kit-legacy-$(date +%Y%m%d-%H%M%S)"; mkdir -p "$stash"; }
          mv "$e" "$stash/$name" ;;
      esac
    fi
  done
  if ! rmdir "$old" 2>/dev/null; then
    echo "[error] $old is not empty after the move; left as a directory. Check it, then re-run." >&2
    return 1
  fi
  ln -s devkit "$old"
  echo "[ok] Moved $old to $new (logs and state kept); $old now links to it"
  [ -z "$stash" ] || echo "[ok] Older copies of kit files the new root already had: $stash"
}

# kit_ensure_root_link -- the old root name points at the new root, unless something already sits there.
kit_ensure_root_link() {
  { [ -e "$KIT_LEGACY_HOME" ] || [ -L "$KIT_LEGACY_HOME" ]; } && return 0
  ln -s devkit "$KIT_LEGACY_HOME"
  echo "[ok] compat link $KIT_LEGACY_HOME -> devkit"
}

# kit_drop_root_link <path> <target> -- remove <path> when it is the installer's link to <target> and
# <target> holds nothing. While logs/, state/ or a user's file stay behind, the old name keeps reaching them.
kit_drop_root_link() {
  [ -L "$1" ] && [ "$(readlink "$1")" = "$2" ] || return 0
  if [ -n "$(ls -A "$1/" 2>/dev/null)" ]; then
    echo "[keep] $1 links to $2, which still holds files (logs, state); the old path keeps reaching them"
    return 0
  fi
  rm "$1" && echo "[ok] Removed root link: $1"
}

# ============================================================
# USAGE (--help / -h before any write; an unknown flag reuses it, exit 64)
# ============================================================
kit_usage() {
  cat <<'USAGE'
usage: bash install.sh [--with <a,b,c>] [--prune] [--no-mods] [--force-both] [--json]
       bash install.sh --uninstall [--json]
       bash install.sh --help

  --with <a,b,c>   enable opt-in modules (also --with=a,b,c); additive on re-run
  --prune          with --with: trim the enabled set to exactly the named modules
  --no-mods        skip registering the Claude Code mods in settings.json
  --force-both     wire hooks even when the Claude Code plugin is installed
  --uninstall      remove what the installer added (must be the only argument besides --json)
  --json           print one JSON envelope (schema devkit.install.<install|uninstall>/1) instead of the prose
  -h, --help       print this usage and exit 0

Installs into $CLAUDE_DIR (default ~/.claude) and ~/.local/bin. Idempotent.
USAGE
}

for _arg in "$@"; do
  case "$_arg" in
    -h|--help) kit_usage; exit 0 ;;
  esac
done
unset _arg

# ============================================================
# UNINSTALL
# ============================================================
if [ "${1:-}" = "--uninstall" ]; then
  if [ "$#" -gt 1 ]; then
    echo "[error] --uninstall takes no other argument: '$2'" >&2
    kit_usage >&2
    exit 64
  fi
  kit_settings_preflight
  echo "=== devkit uninstaller ==="

  # Remove command symlinks that point into a kit; a user's file or foreign link stays.
  for CMD_FILE in "$KIT_DIR/commands/"*.md; do
    CMD_NAME=$(basename "$CMD_FILE")
    LINK="$CLAUDE_DIR/commands/$CMD_NAME"
    if kit_owns_command_link "$LINK"; then
      rm "$LINK"
      echo "[ok] Removed command: /${CMD_NAME%.md}"
    elif [ -e "$LINK" ] || [ -L "$LINK" ]; then
      echo "[keep] $LINK is not the kit's"
    fi
  done

  # Remove skill links pointing into the kit; never remove links or folders pointing elsewhere.
  for SKILL_FILE in "$KIT_DIR/.agents/skills/"*/SKILL.md; do
    [ -f "$SKILL_FILE" ] || continue
    SKILL_NAME="$(basename "$(dirname "$SKILL_FILE")")"
    SKILL_SRC="$(cd -P "$KIT_DIR/.agents/skills/$SKILL_NAME" && pwd)"
    OLD_COPY="$CLAUDE_DIR/skills/$SKILL_NAME"
    if [ -d "$OLD_COPY" ] && [ ! -L "$OLD_COPY" ] && [ "$(cd -P "$OLD_COPY" && pwd)" != "$SKILL_SRC" ] \
       && [ "$(ls -A "$OLD_COPY")" = "SKILL.md" ]; then
      rm -rf "$OLD_COPY"; echo "[ok] Removed old skill copy: $SKILL_NAME"
    fi
    for SKILL_LINK in "$CLAUDE_DIR/skills/$SKILL_NAME" "$HOME/.agents/skills/$SKILL_NAME"; do
      if [ -L "$SKILL_LINK" ] && [ "$(cd -P "$SKILL_LINK" 2>/dev/null && pwd)" = "$SKILL_SRC" ]; then
        rm "$SKILL_LINK"; echo "[ok] Removed skill: $SKILL_NAME"
      fi
    done
  done

  # Remove the agent skill adapter links; a folder or link the kit does not own stays.
  for ADAPTER_LINK in "$HOME/.agents/skills/"kit-*; do
    kit_owns_adapter_link "$ADAPTER_LINK" || continue
    rm "$ADAPTER_LINK"; echo "[ok] Removed agent skill: ${ADAPTER_LINK##*/}"
  done

  # Remove output-style symlinks (only links that point at the kit; a real file stays)
  for STYLE_FILE in "$KIT_DIR/output-styles/"*.md; do
    [ -f "$STYLE_FILE" ] || continue
    LINK="$CLAUDE_DIR/output-styles/$(basename "$STYLE_FILE")"
    if [ -L "$LINK" ] && [ "$(readlink "$LINK")" = "$STYLE_FILE" ]; then
      rm "$LINK"
      echo "[ok] Removed output style: $(basename "${STYLE_FILE%.md}")"
    fi
  done

  # Remove the agent copies the kit made, retired names included; an edited or user-authored file stays.
  while IFS= read -r AGENT_NAME; do
    [ -n "$AGENT_NAME" ] || continue
    if kit_owns_agent "$AGENT_NAME"; then
      rm "$CLAUDE_DIR/agents/$AGENT_NAME"
      echo "[ok] Removed agent: ${AGENT_NAME%.md}"
    elif [ -e "$CLAUDE_DIR/agents/$AGENT_NAME" ]; then
      echo "[keep] $CLAUDE_DIR/agents/$AGENT_NAME is not an unedited kit copy"
    fi
  done <<EOF
$({ for AGENT_FILE in "$KIT_DIR/agents/"*.md; do basename "$AGENT_FILE"; done; kit_manifest_get agent | sed 's/ [^ ]*$//'; } | sort -u)
EOF

  # Remove the ~/.local/bin CLI shims that exec into THIS install dir. A shim of another install
  # (a fixture run keeps the real HOME) or a user's own script stays. A shim is a few hundred bytes.
  if [ -d "$HOME/.local/bin" ]; then
    while IFS= read -r SHIM; do
      [ -n "$SHIM" ] && grep -qF -e "exec \"$KIT_HOME/bin/" -e "exec \"$KIT_LEGACY_HOME/bin/" "$SHIM" || continue
      rm "$SHIM"
      echo "[ok] Removed CLI shim: $SHIM"
    done <<EOF
$(find "$HOME/.local/bin" -maxdepth 1 -type f -size -8 -exec grep -lE '# (devkit|dwarves-kit) CLI shim' {} + 2>/dev/null || true)
EOF
  fi

  # Detect an in-place install (checkout IS $KIT_HOME, directly, via symlink,
  # or through a case-variant path on case-insensitive filesystems). Compare by inode (-ef).
  # Uninstall only removes what install created outside the checkout; checkout files stay intact.
  UNINSTALL_IN_PLACE=0
  if [ -e "$KIT_HOME" ] && [ "$KIT_DIR" -ef "$KIT_HOME" ]; then
    UNINSTALL_IN_PLACE=1
  fi

  if [ "$UNINSTALL_IN_PLACE" -eq 1 ]; then
    echo "[skip] In-place checkout ($KIT_DIR); keeping checkout hooks, lib, bin, docs, settings.json, and kit.toml"
  else
    # Remove the hook links/copies we created (and the dir if it is now empty).
    HOOKS_DEST="$KIT_HOME/hooks"
    if [ -L "$HOOKS_DEST" ]; then
      rm "$HOOKS_DEST"
      echo "[ok] Removed hooks symlink: $HOOKS_DEST"
    elif [ -d "$HOOKS_DEST" ]; then
      for HOOK_FILE in "$KIT_DIR/hooks/"*.sh; do
        [ -f "$HOOK_FILE" ] || continue
        LINK="$HOOKS_DEST/$(basename "$HOOK_FILE")"
        # symlinks (pre-SPEC-066) and copied files (SPEC-066) both belong to the kit
        { [ -L "$LINK" ] || [ -f "$LINK" ]; } && rm "$LINK"
      done
      # Companion *.py/*.json/*.jq files installed alongside a hooks/*.sh shim (see install,
      # step 1b); hooks.json (the plugin manifest) is excluded, matching install.
      for AUX_FILE in "$KIT_DIR/hooks/"*.py "$KIT_DIR/hooks/"*.json "$KIT_DIR/hooks/"*.jq; do
        [ -f "$AUX_FILE" ] || continue
        [ "$(basename "$AUX_FILE")" = "hooks.json" ] && continue
        LINK="$HOOKS_DEST/$(basename "$AUX_FILE")"
        { [ -L "$LINK" ] || [ -f "$LINK" ]; } && rm "$LINK"
      done
      if [ -d "$HOOKS_DEST/agy-gate" ] && [ ! -L "$HOOKS_DEST/agy-gate" ]; then
        for AUX_FILE in run.sh build.sh main.go go.mod devkit-agy-gate; do rm -f "$HOOKS_DEST/agy-gate/$AUX_FILE"; done
        rm -rf "$HOOKS_DEST/agy-gate/.build."* # left by a killed build
        rmdir "$HOOKS_DEST/agy-gate" 2>/dev/null || true
      fi
      kit_drop_removed_hooks "$HOOKS_DEST"
      rmdir "$HOOKS_DEST" 2>/dev/null && echo "[ok] Removed hooks directory: $HOOKS_DEST" || true
    fi

    # Remove the bin/ stable-entrypoint dir we deployed (SPEC-184).
    BIN_DEST="$KIT_HOME/bin"
    if [ -L "$BIN_DEST" ]; then
      rm "$BIN_DEST" && echo "[ok] Removed bin symlink: $BIN_DEST"
    elif [ -d "$BIN_DEST" ] && [ -f "$KIT_HOME/INSTALL-STAMP" ]; then
      rm -rf "$BIN_DEST" && echo "[ok] Removed copied bin dir: $BIN_DEST"
    fi

    # Remove the lib we deployed (SPEC-045; symlink pre-066, real dir post-066).
    LIB_DEST="$KIT_HOME/lib"
    if [ -L "$LIB_DEST" ]; then
      rm "$LIB_DEST" && echo "[ok] Removed lib symlink: $LIB_DEST"
    elif [ -d "$LIB_DEST" ] && [ -f "$KIT_HOME/INSTALL-STAMP" ]; then
      rm -rf "$LIB_DEST" && echo "[ok] Removed copied lib dir: $LIB_DEST"
    fi

    # Remove the docs/impl-playbook/ dir we deployed (review-team agent reference rules).
    PLAYBOOK_DEST="$KIT_HOME/docs/impl-playbook"
    if [ -L "$PLAYBOOK_DEST" ]; then
      rm "$PLAYBOOK_DEST" && echo "[ok] Removed docs/impl-playbook symlink: $PLAYBOOK_DEST"
    elif [ -d "$PLAYBOOK_DEST" ] && [ -f "$KIT_HOME/INSTALL-STAMP" ]; then
      rm -rf "$PLAYBOOK_DEST" && echo "[ok] Removed copied docs/impl-playbook dir: $PLAYBOOK_DEST"
    fi

    # Remove policy/ and docs/standards/ deployed from the kit.
    for _sub in policy docs/standards; do
      _dest="$KIT_HOME/$_sub"
      if [ -L "$_dest" ]; then
        rm "$_dest" && echo "[ok] Removed $_sub symlink: $_dest"
      elif [ -d "$_dest" ] && [ -f "$KIT_HOME/INSTALL-STAMP" ]; then
        rm -rf "$_dest" && echo "[ok] Removed copied $_sub dir: $_dest"
      fi
    done
    unset _sub _dest

    # Remove the settings.json template we deployed (compat symlink or out-of-place copy).
    SETTINGS_TEMPLATE_DEST="$KIT_HOME/settings.json"
    if [ -L "$SETTINGS_TEMPLATE_DEST" ]; then
      rm "$SETTINGS_TEMPLATE_DEST" && echo "[ok] Removed settings.json symlink: $SETTINGS_TEMPLATE_DEST"
    elif [ -f "$SETTINGS_TEMPLATE_DEST" ] && [ -f "$KIT_HOME/INSTALL-STAMP" ]; then
      rm "$SETTINGS_TEMPLATE_DEST" && echo "[ok] Removed copied settings.json template: $SETTINGS_TEMPLATE_DEST"
    fi

    # The VERSION link a compat install makes; a full install never writes one.
    if [ -L "$KIT_HOME/VERSION" ]; then
      rm "$KIT_HOME/VERSION" && echo "[ok] Removed VERSION symlink: $KIT_HOME/VERSION"
    fi

    # Remove the operate-contract files (SPEC-049 symlinks, or SPEC-066 copies recorded in
    # the stamp's managed= list; a user's own file is never in the list and never removed).
    UNMANAGED="$(grep '^managed=' "$KIT_HOME/INSTALL-STAMP" 2>/dev/null | cut -d= -f2- || true)"
    for CONTRACT in AGENTS.md WORKFLOW.md docs/WORKFLOW.md; do
      LINK="$KIT_HOME/$CONTRACT"
      if [ -L "$LINK" ]; then rm "$LINK" && echo "[ok] Removed $CONTRACT symlink: $LINK"
      elif [ -f "$LINK" ] && printf '%s' " $UNMANAGED " | grep -q " $CONTRACT "; then
        rm "$LINK" && echo "[ok] Removed kit-managed $CONTRACT: $LINK"
      fi
    done
    [ -f "$KIT_HOME/INSTALL-STAMP" ] && rm "$KIT_HOME/INSTALL-STAMP" && echo "[ok] Removed install stamp"
  fi

  # Clean settings.json: the kit's hooks, its statusLine, and the permissions.deny rules the manifest
  # says the kit added. A rule with no record may be the user's own, so it stays and is named.
  if [ -s "$SETTINGS_FILE" ]; then
    mkdir -p "$BACKUP_DIR"
    cp "$SETTINGS_FILE" "$BACKUP_DIR/settings-pre-uninstall-$(date +%Y%m%d-%H%M%S).json"
    KIT_DENY_ADDED="$(kit_manifest_get deny | jq -R . | jq -s .)"
    kit_settings_update --argjson deny "$KIT_DENY_ADDED" "$KIT_JQ_STRIP_HOOKS$KIT_JQ_STRIP_STATUSLINE"'
      strip_kit_hooks
      | if .hooks == {} then del(.hooks) else . end
      | strip_kit_statusline
      | if ($deny | length) > 0 and (.permissions.deny? | type) == "array" then
          .permissions.deny -= $deny
          | if .permissions.deny == [] then del(.permissions.deny) else . end
          | if .permissions == {} then del(.permissions) else . end
        else . end
    '
    echo "[ok] Removed the kit's hooks, statusLine and recorded permissions.deny rules from settings.json"
    KIT_DENY_KEPT="$(jq -r --slurpfile kit "$KIT_DIR/settings.json" '
      (.permissions.deny? // []) as $d | ($kit[0].permissions.deny // [])[] | select(. as $r | $d | index([$r]))' "$SETTINGS_FILE" 2>/dev/null | tr '\n' ' ' || true)"
    [ -z "$KIT_DENY_KEPT" ] || echo "[keep] permissions.deny rules with no record that the kit added them: $KIT_DENY_KEPT"
  fi

  # Claude Code mods: drop only OUR paths (copy and checkout forms) from env.CLAUDE_CODE_PLUGIN_DIRS
  # (any other entry stays), drop the key when it ends empty, and remove the copied mod files.
  # An in-place install (the clone IS ~/.claude/devkit) keeps its files: they are the repo's own.
  _mod_paths=()
  for _m in $KIT_MODS; do
    _mod_paths+=("$KIT_HOME/$KIT_MOD_BASE/$_m" "$KIT_LEGACY_HOME/$KIT_MOD_BASE/$_m" "$KIT_DIR/$KIT_MOD_BASE/$_m")
  done
  if [ -f "$SETTINGS_FILE" ]; then
    kit_drop_mod_dirs "${_mod_paths[@]}"
    echo "[ok] Removed the Claude Code mod paths from settings.json env.CLAUDE_CODE_PLUGIN_DIRS"
  fi
  if [ "$UNINSTALL_IN_PLACE" -eq 0 ]; then
    for _m in $KIT_MODS; do
      if [ -d "$KIT_HOME/$KIT_MOD_BASE/$_m" ]; then
        rm -rf "${KIT_HOME:?}/$KIT_MOD_BASE/$_m"
        echo "[ok] Removed copied mod files: $KIT_HOME/$KIT_MOD_BASE/$_m"
      fi
    done
    rmdir "$KIT_HOME/$KIT_MOD_BASE" "$KIT_HOME/integrations" 2>/dev/null || true

    # Remove the module manifest (ID-277 SG-04); only for out-of-place installs.
    if [ -L "$KIT_HOME/kit.toml" ] || [ -f "$KIT_HOME/kit.toml" ]; then
      rm "$KIT_HOME/kit.toml"
      echo "[ok] Removed module manifest: kit.toml"
    fi
  fi
  unset _m _mod_paths
  rm -f "$KIT_MANIFEST"

  # The link between the two root names is the installer's own; it goes once nothing is left behind it.
  kit_drop_root_link "$KIT_LEGACY_HOME" devkit
  kit_drop_root_link "$CLAUDE_DIR/devkit" dwarves-kit

  echo ""
  echo "=== Uninstall complete ==="
  echo "Kit directory ($KIT_DIR) was NOT removed. Delete it manually if desired:"
  echo "  rm -rf $KIT_DIR"
  exit 0
fi

# ============================================================
# INSTALL
# ============================================================
echo "=== devkit installer ==="
echo "Kit location: $KIT_DIR"
echo ""

# --- Layered install: spine + core modules + opt-in modules (ID-277 SG-04) --
# The spine (safety-gate, ship-gate, secrets-guard, commit-format,
# anti-rationalization) is ALWAYS wired. A FRESH install (no kit.toml record yet) also wires
# the table's `core` modules. Every other module is wired only when named via `--with <a,b,c>`.
# A `kit.toml [modules]` manifest RECORDS the enabled set (for `--with`-less re-installs
# and future discovery) -- it is a shell-install RECORD, never a runtime feature-registry: no
# hook reads it (see tests/test-no-runtime-manifest-read.sh).
# The module table (names, hooks with their events, CLIs, core or opt-in) is ONE data file,
# lib/config/modules.tsv, read through lib/config/modules.sh.
if [ ! -f "$KIT_DIR/lib/config/modules.sh" ] || [ ! -f "$KIT_DIR/lib/config/modules.tsv" ]; then
  echo "[error] module table missing: $KIT_DIR/lib/config/modules.{sh,tsv}" >&2
  exit 1
fi
# shellcheck source=lib/config/modules.sh
source "$KIT_DIR/lib/config/modules.sh"
KIT_KNOWN_MODULES="$(kit_modules_known)"
KIT_CORE_MODULES="$(kit_modules_core)"
KIT_SPINE_HOOKS="$(kit_module_hooks spine)"

# kit_write_cli_shim <name> <target> -- write ~/.local/bin/<name> as an exec-shim to
# <target>. A wrapper FILE, not a symlink: bin/ entrypoints resolve ../lib relative
# to BASH_SOURCE without realpath, so a symlink at ~/.local/bin would break them.
# Never clobbers a user-owned file: writes only when the path is absent, a symlink
# (e.g. a stale cc-elevation link, the exact thing this replaces), or a prior shim.
kit_write_cli_shim() {
  local name="$1" target="$2" dst="$HOME/.local/bin/$1"
  # A target outside $HOME means a fixture install (CLAUDE_DIR=<tmp>, HOME left
  # real): the shim would point into a dir the fixture deletes, leaving a dangling
  # CLI on the operator's PATH.
  case "$target" in
    "$HOME"/*) ;;
    *) echo "[skip] $name shim: target $target is outside \$HOME (fixture install)"; return 0 ;;
  esac
  if [ -e "$dst" ] && [ ! -L "$dst" ] && ! grep -qE "(devkit|dwarves-kit) CLI shim" "$dst" 2>/dev/null; then
    echo "[warn] $dst exists and is not kit-managed; left untouched"
    return 0
  fi
  mkdir -p "$HOME/.local/bin"
  printf '#!/usr/bin/env bash\n# devkit CLI shim (installed by install.sh; re-run install.sh to refresh)\nexec "%s" "$@"\n' "$target" > "$dst.tmp.$$"
  chmod +x "$dst.tmp.$$"
  mv -f "$dst.tmp.$$" "$dst"
}

# kit_toml_modules_section_true <file> -- print the bare keys set `= true` WITHIN
# the [modules] section only (SPEC-183). Scoped on purpose: the full-schema kit.toml
# (defaults/kit.toml + its install-rendered copy) legitimately ships `= true`
# defaults in OTHER sections too ([ledger] telemetry, [mega] tier4_close, [gate]
# understanding_gate, [features] learning_ledger); a file-wide grep would
# misidentify those as "modules". INVARIANT: only ever call this on an
# INSTALL-RENDERED kit.toml (i.e. $KIT_TOML below), never defaults/kit.toml --
# the match requires the line to end right after `true` with no trailing comment,
# which `kit_render_install_toml` guarantees for [modules] lines (it always emits
# a bare `key = true|false`), but the default's [modules] section has
# inline `#` comments on several keys and would silently under-match.
# `tests/test-install-modules.sh` keeps an identical `modules_section_true()`
# (can't source this file directly -- it's a full script, not a library); keep
# both in sync if this awk changes.
kit_toml_modules_section_true() {
  awk '
    /^\[modules\]/ { insec = 1; next }
    /^\[/          { insec = 0 }
    insec && /^[a-z_]+[[:space:]]*=[[:space:]]*true[[:space:]]*$/ {
      key = $0; sub(/[[:space:]]*=.*/, "", key); print key
    }
  ' "$1" 2>/dev/null
}

# kit_render_install_toml <src-default> <dst-install> -- render the install kit.toml
# (SPEC-183): copy defaults/kit.toml VERBATIM (full schema, every section), then
# recompute ONLY the [modules] section's booleans from this run's actual enabled set
# (uses the caller's $KIT_ENABLED_MODULES). Every other section (`[ledger]`, `[mega]`,
# `[gate]`, `[features]`, `[team]`) rides through unchanged, so the install copy is
# the full schema, not just the old minimal manifest.
kit_render_install_toml() {
  local src="$1" dst="$2" tmp mode=""
  if [ -f "$dst" ] && [ ! -L "$dst" ]; then
    mode="$(stat -c '%a' "$dst" 2>/dev/null || stat -f '%Lp' "$dst" 2>/dev/null || true)"
  elif [ -f "$src" ]; then
    mode="$(stat -c '%a' "$src" 2>/dev/null || stat -f '%Lp' "$src" 2>/dev/null || true)"
  fi
  case "$mode" in
    [0-7][0-7][0-7]|[0-7][0-7][0-7][0-7]) ;;
    *) mode="0644" ;;
  esac
  tmp="$(mktemp "$(dirname "$dst")/.kit.toml.XXXXXX")"; KIT_TMPS+=("$tmp")
  {
    echo "# --- Rendered by install.sh from the kit defaults/kit.toml + --with (SPEC-183). ---"
    echo "# Do not hand-edit the [modules] section; re-run \`install.sh --with <modules>\`"
    echo "# (or \`--prune --with <modules>\` to trim) to change it. Every other section is"
    echo "# copied verbatim from defaults/kit.toml; edit that file upstream to change a"
    echo "# default, or a project's kit.toml [dev.*] to override just that project."
    echo ""
    awk -v mods=" $KIT_ENABLED_MODULES " '
      /^\[/ { insec = ($0 ~ /^\[modules\]/); print; next }
      insec && /^[a-z_]+[[:space:]]*=/ {
        key = $0; sub(/[[:space:]]*=.*/, "", key)
        if (key == "team_mode") { print "team_mode = false"; next }
        val = (index(mods, " " key " ") > 0) ? "true" : "false"
        print key " = " val
        next
      }
      { print }
    ' "$src"
  } > "$tmp" && chmod "$mode" "$tmp" && mv -f "$tmp" "$dst" || { rm -f "$tmp"; return 1; }
}

KIT_WITH_ARG=""
KIT_PRUNE=0
KIT_NO_MODS=0
KIT_FORCE_BOTH=0
# KIT_FORCE_FULL=1 is the older spelling of --force-both; scripts and docs still use it.
[ -n "${KIT_FORCE_FULL:-}" ] && KIT_FORCE_BOTH=1
KIT_ARGS=("$@")
_i=0
while [ $_i -lt ${#KIT_ARGS[@]} ]; do
  case "${KIT_ARGS[$_i]}" in
    --with)
      _i=$((_i + 1))
      KIT_WITH_ARG="${KIT_ARGS[$_i]:-}"
      ;;
    --with=*)
      KIT_WITH_ARG="${KIT_ARGS[$_i]#--with=}"
      ;;
    --prune)
      KIT_PRUNE=1
      ;;
    --no-mods)
      KIT_NO_MODS=1
      ;;
    --force-both)
      KIT_FORCE_BOTH=1
      ;;
    *)
      echo "[error] unknown argument: '${KIT_ARGS[$_i]}' (--uninstall is only valid as the first argument)" >&2
      kit_usage >&2
      exit 64
      ;;
  esac
  _i=$((_i + 1))
done
unset _i

# Validate + normalize the requested module list (clean error on unknown/reserved).
KIT_REQUESTED_MODULES=""
if [ -n "$KIT_WITH_ARG" ]; then
  IFS=',' read -ra _KIT_REQ <<< "$KIT_WITH_ARG"
  for _m in "${_KIT_REQ[@]}"; do
    _m="$(echo "$_m" | xargs)"
    [ -z "$_m" ] && continue
    if [ "$_m" = "team_mode" ]; then
      echo "[error] 'team_mode' is a reserved, not-yet-installable module (parked; see DECISIONS.md Decision C)." >&2
      exit 1
    fi
    case " $KIT_KNOWN_MODULES " in
      *" $_m "*) KIT_REQUESTED_MODULES="$KIT_REQUESTED_MODULES $_m" ;;
      *)
        echo "[error] unknown module: '$_m'. Known modules: $KIT_KNOWN_MODULES" >&2
        exit 1
        ;;
    esac
  done
  unset _m
fi
KIT_REQUESTED_MODULES="$(echo "$KIT_REQUESTED_MODULES" | xargs)"

kit_settings_preflight

# --- Plugin-aware compat mode --------------------------------------------
# If the kit is already installed as a Claude Code plugin, the plugin provides
# the hooks, commands, agents, and lib/ at runtime via ${CLAUDE_PLUGIN_ROOT}.
# Wiring hooks here too would DOUBLE-register them (settings.json AND the plugin) and
# could pin a different lib/ version, which is exactly the "don't run both paths" hazard
# the README warns about. So on a plugin machine this script REFUSES to wire hooks.
#
# It does a COMPAT-ONLY install instead: symlink the legacy
# ~/.claude/devkit paths (lib, hooks, WORKFLOW.md, AGENTS.md) that docs still
# call as plain bash (`bash ~/.claude/devkit/lib/<x>.sh`, where
# CLAUDE_PLUGIN_ROOT is not set). No settings.json hooks, no flat commands. The
# symlinks track this checkout (KIT_DIR), which is also the marketplace source,
# so a `git pull` updates them. `--force-both` wires the hooks anyway (they then fire twice).
#
# "Plugin installed" is lib/onboard-detect.sh's answer:
# mode `plugin` (cache or roster, no bash hooks) or `both` (a plugin AND bash hooks).
if ! KIT_INSTALL_MODE="$(CLAUDE_DIR="$CLAUDE_DIR" bash "$KIT_DIR/lib/onboard-detect.sh" mode 2>/dev/null)"; then
  echo "[warn] plugin detector ($KIT_DIR/lib/onboard-detect.sh) failed; assuming no kit plugin is installed"
  KIT_INSTALL_MODE=none
fi
case "$KIT_INSTALL_MODE" in plugin|both) KIT_PLUGIN_PRESENT=1 ;; *) KIT_PLUGIN_PRESENT=0 ;; esac

# Modules select hooks, and here the plugin owns the hooks: refuse the request before any write.
if [ "$KIT_PLUGIN_PRESENT" -eq 1 ] && [ "$KIT_FORCE_BOTH" -eq 0 ] && [ -n "$KIT_WITH_ARG" ]; then
  echo "[refused] --with $KIT_WITH_ARG: the kit plugin is installed and owns the hooks. Nothing was changed." >&2
  echo "          Run install.sh without --with, or add --force-both to wire the bash hooks too (they then fire twice)." >&2
  exit 64
fi

# --- Install root: ~/.claude/devkit, with ~/.claude/dwarves-kit linked to it -----
# Before any other write, so a refusal leaves the old root exactly as it was.
kit_migrate_legacy_root || exit 1
mkdir -p "$KIT_HOME"
kit_ensure_root_link

# --- One-time log migration -----------------------------------------------
# Old run and hook logs move into the durable ledger root here, once, and never from a hook or a
# resolver (lib/telemetry/kit-migrate.sh). Runs before the compat branch below so both modes get it.
bash "$KIT_DIR/lib/telemetry/kit-migrate.sh" || true

# kit_symlink_hardened <target> <linkname> -- `ln -sfn` silently no-ops on macOS
# when LINKNAME already exists as a REAL (non-symlink) directory: -n only guards
# against LINKNAME being a symlink-to-dir, so ln instead treats LINKNAME as a
# directory and links TARGET's basename INSIDE it, leaving LINKNAME itself
# unchanged (observed: a stale real ~/.claude/devkit/hooks/ dir that never
# auto-updated). Move a real non-empty dir aside first, loudly, before linking.
kit_symlink_hardened() {
  local target="$1" linkname="$2"
  # Self-link guard: on a dev machine ~/.claude/devkit is itself a symlink
  # to this checkout, so $KIT_HOME/hooks and $KIT_DIR/hooks name
  # the SAME path. Linking one to the other moves the real dir aside and leaves
  # a symlink pointing at itself: every hook and bin then dies with ELOOP.
  # Compare the resolved paths and skip.
  local t_dir l_dir
  t_dir="$(cd "$(dirname "$target")" 2>/dev/null && pwd -P)" || t_dir=""
  l_dir="$(cd "$(dirname "$linkname")" 2>/dev/null && pwd -P)" || l_dir=""
  if [ -n "$t_dir" ] && [ "$t_dir/$(basename "$target")" = "$l_dir/$(basename "$linkname")" ]; then
    echo "[skip] $linkname already resolves to $target (symlinked checkout); not linking it to itself"
    return 0
  fi
  if [ -e "$linkname" ] && [ ! -L "$linkname" ] && [ -d "$linkname" ] && [ -n "$(ls -A "$linkname" 2>/dev/null)" ]; then
    local bak
    bak="${linkname}.pre-symlink.bak.$(date +%Y%m%d-%H%M%S)"
    echo "[warn] $linkname is a real non-empty directory (ln -sfn would silently no-op); moving it to $bak"
    mv "$linkname" "$bak"
  fi
  mkdir -p "$(dirname "$linkname")"
  ln -sfn "$target" "$linkname"
}
# Claude Code mods (integrations/claude-code/, list in KIT_MODS above): each loads in every
# session through env.CLAUDE_CODE_PLUGIN_DIRS in settings.json. `--no-mods` skips them all.

# kit_register_mod_dir <path> [<drop-path>] -- append <path> to env.CLAUDE_CODE_PLUGIN_DIRS
# (':' joined, never duplicated, every other entry kept). <drop-path>, the same mod's other
# location, leaves the list so one plugin dir never loads the mod twice; so does the copy's path
# under the old root name, which an install before the devkit rename registered. Both the full install
# (a pinned copy) and the plugin-compat install (the live checkout) call this one function.
kit_register_mod_dir() {
  local path="$1" drop="${2:-}" old="$KIT_LEGACY_HOME/$KIT_MOD_BASE/${1##*/}"
  [ "$drop" = "$path" ] && drop=""
  [ "$old" = "$path" ] && old=""
  kit_settings_update --arg p "$path" --arg d "$drop" --arg o "$old" '
    ((.env.CLAUDE_CODE_PLUGIN_DIRS // "") | split(":") | map(select(length > 0 and . != $d and . != $o))) as $dirs
    | .env = ((.env // {}) + {CLAUDE_CODE_PLUGIN_DIRS: ((if ($dirs | index($p)) then $dirs else $dirs + [$p] end) | join(":"))})
  '
  echo "[ok] Mod ${path##*/} registered in settings.json env.CLAUDE_CODE_PLUGIN_DIRS: $path (opt out: --no-mods)"
}

# The plugin's cache dir, when there is one (a roster-only plugin has none): the source of the
# agents the plugin serves.
# The marketplace is `devkit`; a host not yet re-added still caches it under `dwarves-marketplace`.
PLUGIN_LIB="$(ls -d "$CLAUDE_DIR"/plugins/cache/devkit/kit/*/lib 2>/dev/null | sort -V | tail -1 || true)"
[ -n "$PLUGIN_LIB" ] || PLUGIN_LIB="$(ls -d "$CLAUDE_DIR"/plugins/cache/dwarves-marketplace/kit/*/lib 2>/dev/null | sort -V | tail -1 || true)"

# kit_retire_bare_command_links -- the plugin serves every command under the kit: prefix, so a
# bare-name symlink a previous shell install left behind duplicates the slash menu and shadows
# same-named Anthropic built-ins (/design was the first real collision). Remove only our own links.
kit_retire_bare_command_links() {
  local cmd_file cmd_name link
  for cmd_file in "$KIT_DIR/commands/"*.md; do
    cmd_name=$(basename "$cmd_file")
    link="$CLAUDE_DIR/commands/$cmd_name"
    if [ -L "$link" ] && [ "$(readlink "$link")" = "$cmd_file" ]; then
      rm "$link"
      echo "[ok] Removed bare command symlink (plugin serves kit:${cmd_name%.md}): /${cmd_name%.md}"
    fi
  done
  echo "[ok] Plugin install detected: commands served as kit:*, no bare symlinks"
}

if [ "$KIT_PLUGIN_PRESENT" -eq 1 ] && [ "$KIT_FORCE_BOTH" -eq 0 ]; then
  echo "[plugin detected] the kit plugin is installed (mode: $KIT_INSTALL_MODE); runtime comes from the plugin."
  echo "[refused] Not wiring kit hooks into settings.json: the plugin already registers every kit hook,"
  echo "          so a second set would fire each hook twice. Doing a COMPAT-ONLY install instead"
  echo "          (legacy path shims). To wire the bash hooks anyway: bash install.sh --force-both"
  if [ "$KIT_INSTALL_MODE" = "both" ]; then
    echo "[warn] settings.json ALREADY carries kit hooks next to the plugin's, so every hook fires twice right now."
    echo "       Keep one path: bash install.sh --uninstall, then bash install.sh (compat-only, the plugin's hooks stay)."
  fi
  kit_retire_bare_command_links
  # Self-heal stale bare agent copies from a full install that predates this
  # compat-mode branch (or ran with --force-both): the plugin already
  # serves these under the kit: namespace, so a leftover bare copy is a
  # duplicate, not a second install path. Same removal a full --uninstall
  # does, run here so a plain re-install cleans it up too.
  # The bare copy is unowned user data (it may have been edited), so it is
  # moved aside, never rm'd, and only when the cached plugin really ships
  # that agent; a checkout ahead of the plugin release leaves the copy alone.
  PLUGIN_AGENTS=""
  [ -n "${PLUGIN_LIB:-}" ] && PLUGIN_AGENTS="$(dirname "$PLUGIN_LIB")/agents"
  RETIRED_AGENTS="$CLAUDE_DIR/agents.retired-$(date +%Y%m%d)"
  if [ -n "$PLUGIN_AGENTS" ] && [ -d "$KIT_DIR/agents" ] && [ -d "$CLAUDE_DIR/agents" ] && [ ! -L "$CLAUDE_DIR/agents" ]; then
    for AGENT_FILE in "$KIT_DIR/agents/"*.md; do
      AGENT_NAME=$(basename "$AGENT_FILE")
      [ -f "$CLAUDE_DIR/agents/$AGENT_NAME" ] || continue
      [ -f "$PLUGIN_AGENTS/$AGENT_NAME" ] || continue
      mkdir -p "$RETIRED_AGENTS"
      if mv "$CLAUDE_DIR/agents/$AGENT_NAME" "$RETIRED_AGENTS/$AGENT_NAME"; then
        echo "[ok] Retired stale bare agent copy to $RETIRED_AGENTS (plugin provides kit:${AGENT_NAME%.md}): $AGENT_NAME"
      else
        echo "[warn] Could not retire $CLAUDE_DIR/agents/$AGENT_NAME; left in place"
      fi
    done
  fi
  mkdir -p "$KIT_HOME/docs"
  for f in bin lib hooks WORKFLOW.md AGENTS.md VERSION settings.json docs/WORKFLOW.md docs/impl-playbook; do
    kit_symlink_hardened "$KIT_DIR/$f" "$KIT_HOME/$f"
    echo "[ok] compat symlink ~/.claude/devkit/$f -> $KIT_DIR/$f"
  done
  for f in policy docs/standards; do
    [ -e "$KIT_DIR/$f" ] || continue
    kit_symlink_hardened "$KIT_DIR/$f" "$KIT_HOME/$f"
    echo "[ok] compat symlink ~/.claude/devkit/$f -> $KIT_DIR/$f"
  done
  kit_refresh_runtime_manifests
  # kit.toml links to the shipped defaults. When the install dir IS this checkout, kit.toml there is
  # the repo's own project config, and the resolver already finds defaults/kit.toml beside it.
  if [ "$KIT_DIR" -ef "$KIT_HOME" ]; then
    echo "[skip] $KIT_HOME is this checkout; its defaults/kit.toml is read in place"
  else
    kit_symlink_hardened "$KIT_DIR/defaults/kit.toml" "$KIT_HOME/kit.toml"
    echo "[ok] compat symlink ~/.claude/devkit/kit.toml -> $KIT_DIR/defaults/kit.toml"
  fi
  # CLI shims too: a plugin/compat machine is a dev machine, so expose every
  # module's CLIs (module gating only applies to the full bash install, which is
  # the only path that resolves an enabled set).
  for _mod in $KIT_KNOWN_MODULES; do
    for _cli in $(kit_module_clis "$_mod"); do
      kit_write_cli_shim "$_cli" "$KIT_HOME/bin/$_cli"
    done
  done
  unset _mod _cli
  echo "[ok] CLI shims written to ~/.local/bin"
  echo ""
  # The mods run live from this checkout, like the bin/lib symlinks above: no copy.
  if [ "$KIT_NO_MODS" -eq 1 ]; then
    echo "[skip] Claude Code mods not installed (--no-mods)"
  elif [ -d "$KIT_DIR/$KIT_MOD_BASE" ]; then
    [ -f "$SETTINGS_FILE" ] && { mkdir -p "$BACKUP_DIR"; cp "$SETTINGS_FILE" "$BACKUP_DIR/settings-pre-compat-$(date +%Y%m%d-%H%M%S).json"; }
    for _m in $KIT_MODS; do
      [ -d "$KIT_DIR/$KIT_MOD_BASE/$_m" ] || continue
      kit_mod_skip_dup "$_m" && continue
      kit_register_mod_dir "$KIT_DIR/$KIT_MOD_BASE/$_m" "$KIT_HOME/$KIT_MOD_BASE/$_m"
    done
    unset _m
  fi
  # Link skills into ~/.agents/skills only (the plugin serves Claude's kit: skills,
  # so linking ~/.claude/skills would double them). Never overwrite a folder or link the kit does not own.
  mkdir -p "$HOME/.agents/skills"
  for SKILL_FILE in "$KIT_DIR/.agents/skills/"*/SKILL.md; do
    [ -f "$SKILL_FILE" ] || continue
    SKILL_NAME="$(basename "$(dirname "$SKILL_FILE")")"
    SKILL_SRC="$(cd -P "$KIT_DIR/.agents/skills/$SKILL_NAME" && pwd)"
    SKILL_DST="$HOME/.agents/skills/$SKILL_NAME"
    [ "$(cd -P "$SKILL_DST" 2>/dev/null && pwd)" = "$SKILL_SRC" ] && continue
    if [ -L "$SKILL_DST" ]; then
      case "$(readlink "$SKILL_DST")" in "$KIT_DIR"/*) ;; *) echo "[warn] $SKILL_DST links elsewhere; left as is"; continue ;; esac
    elif [ -e "$SKILL_DST" ]; then
      echo "[warn] $SKILL_DST is not the kit's; left as is"; continue
    fi
    ln -sfn "$KIT_DIR/.agents/skills/$SKILL_NAME" "$SKILL_DST"
    echo "[ok] Linked skill: $SKILL_NAME"
  done
  kit_link_agent_skills
  echo ""
  echo "Legacy doc paths (bash ~/.claude/devkit/lib/*.sh) now resolve."
  echo "Full bash install anyway (hooks then fire twice): bash install.sh --force-both"
  exit 0
fi
# --- end plugin-aware compat mode ----------------------------------------

# Ensure ~/.claude exists
mkdir -p "$CLAUDE_DIR/commands" "$CLAUDE_DIR/skills"

# 1. Make hook scripts executable
chmod +x "$KIT_DIR/hooks/"*.sh
echo "[ok] Hook scripts are executable"

# 1b. Ensure the hook scripts exist at the path settings.json references.
# settings.json hard-codes $HOME/.claude/dwarves-kit/hooks/<script>.sh, the old root name, which
# the compat link resolves to ~/.claude/devkit. So the scripts must live there. Two layouts:
#   in-place : the kit was cloned to ~/.claude/devkit (docs/reference/install.md, Option 3), so
#              KIT_DIR already IS ~/.claude/devkit and the scripts are in
#              place. Linking would point each script at itself, so skip it.
#   elsewhere: a dev checkout, CI, or template dir. Link each hooks/*.sh into
#              ~/.claude/devkit/hooks/ (per-file, like commands, so repo
#              edits stay live). Without this every hook fails at runtime with
#              "No such file or directory".
# Detection compares resolved paths, so the empty root made by the migration step above never
# false-matches: only a root that IS this checkout (or links to it) counts as in place.
KIT_REAL="$(cd "$KIT_DIR" && pwd -P)"
DEST_REAL="$(cd "$KIT_HOME" 2>/dev/null && pwd -P || true)"
if [ -n "$DEST_REAL" ] && [ "$KIT_REAL" = "$DEST_REAL" ]; then
  echo "[ok] Kit is installed in place; hooks already at \$HOME/.claude/devkit/hooks/"
else
  HOOKS_DEST="$KIT_HOME/hooks"
  # A previous run may have left a directory symlink here; drop it so we own a real dir.
  [ -L "$HOOKS_DEST" ] && rm "$HOOKS_DEST"
  mkdir -p "$HOOKS_DEST"
  # SPEC-066: COPY, never symlink. A symlinked hook follows the CHECKED-OUT BRANCH of
  # the clone, so switching branches silently swaps the live enforcement code (observed
  # 2026-06-08: a fixed safety-gate regressed to the old build mid-session). Copies pin
  # the installed version; upgrades are an explicit re-run of install.sh.
  for HOOK_FILE in "$KIT_DIR/hooks/"*.sh; do
    LINK="$HOOKS_DEST/$(basename "$HOOK_FILE")"
    if [ -L "$LINK" ] || [ -f "$LINK" ]; then
      rm "$LINK"
    fi
    cp "$HOOK_FILE" "$LINK" && chmod +x "$LINK"
  done
  # Companion files a hooks/*.sh shim `exec`s or reads by co-located path (e.g. the
  # kit-foldin *.py ports, their JSON data files and the runtime entry's *.jq) must land alongside it in
  # $HOOKS_DEST too, or the shim's realpath-relative lookup 404s post-install.
  # hooks.json (the plugin manifest) is excluded: it is not consulted at this path.
  for AUX_FILE in "$KIT_DIR/hooks/"*.py "$KIT_DIR/hooks/"*.json "$KIT_DIR/hooks/"*.jq; do
    [ -f "$AUX_FILE" ] || continue
    [ "$(basename "$AUX_FILE")" = "hooks.json" ] && continue
    LINK="$HOOKS_DEST/$(basename "$AUX_FILE")"
    [ -L "$LINK" ] || [ -f "$LINK" ] && rm -f "$LINK"
    cp "$AUX_FILE" "$LINK"
  done
  # The agy gate: wrapper and source only. agent-hooks compiles it there, for exactly these guard copies.
  mkdir -p "$HOOKS_DEST/agy-gate"
  for AUX_FILE in run.sh build.sh main.go go.mod; do
    [ -f "$KIT_DIR/hooks/agy-gate/$AUX_FILE" ] || continue
    # By rename: a call can come in the middle, and half a file would be half a check.
    cp "$KIT_DIR/hooks/agy-gate/$AUX_FILE" "$HOOKS_DEST/agy-gate/$AUX_FILE.new"
    mv -f "$HOOKS_DEST/agy-gate/$AUX_FILE.new" "$HOOKS_DEST/agy-gate/$AUX_FILE"
  done
  echo "[ok] Copied hook scripts into $HOOKS_DEST/ (pinned; re-run install.sh to upgrade)"
  kit_drop_removed_hooks "$HOOKS_DEST"
fi
kit_refresh_runtime_manifests

# 1c. Deploy lib/ so the gates (proof-ledger, gate-ledger) resolve from the stable
# install path even when pushing a CONSUMER repo (SPEC-045). A consumer repo has no
# lib/, and bash-install mode has no CLAUDE_PLUGIN_ROOT, so without this the ship-gate
# fails open in every repo but the kit itself. Copied, not symlinked (SPEC-066).
if [ -n "$DEST_REAL" ] && [ "$KIT_REAL" = "$DEST_REAL" ]; then
  echo "[ok] Kit is installed in place; lib already at \$HOME/.claude/devkit/lib/"
else
  LIB_DEST="$KIT_HOME/lib"
  mkdir -p "$KIT_HOME"
  [ -L "$LIB_DEST" ] && rm "$LIB_DEST"
  [ -d "$LIB_DEST" ] && [ ! -L "$LIB_DEST" ] && rm -rf "$LIB_DEST"
  # Skip gitignored build output: a venv is not relocatable and `bin/stats` (`uv run --project`)
  # rebuilds it on first use; the retired prose-rag Rust crate left target/ and bin/*-rs behind
  # (419M + 5M) and nothing under bin/ or lib/ resolves them (bin/prose-rag never looks under lib/).
  # Patterns mirror the .gitignore build-output rules.
  (cd "$KIT_DIR" && tar -cf - \
    --exclude='.venv' --exclude='__pycache__' --exclude='*.pyc' \
    --exclude='lib/*/rust/target' --exclude='lib/*/bin/*-rs' \
    --exclude='lib/*/tests' --exclude='lib/*/*/tests' lib) \
    | tar -xpf - -C "$KIT_HOME"
  echo "[ok] Copied lib into $LIB_DEST (pinned, SPEC-066; build output and module tests skipped)"
fi

# 1c-bis. Deploy bin/ -- the STABLE consumer entrypoint dir (SPEC-184). Consumers (a
# repo's board shims and its CLAUDE.md contract block) reference
# $DWARVES_KIT/bin/<name>, never a deep lib path, so an internal lib reorg never breaks
# them. Copied next to lib/ so each wrapper's `../lib/...` resolution holds in the install.
if [ -n "$DEST_REAL" ] && [ "$KIT_REAL" = "$DEST_REAL" ]; then
  echo "[ok] Kit is installed in place; bin already at \$HOME/.claude/devkit/bin/"
else
  BIN_DEST="$KIT_HOME/bin"
  mkdir -p "$KIT_HOME"
  [ -L "$BIN_DEST" ] && rm "$BIN_DEST"
  [ -d "$BIN_DEST" ] && [ ! -L "$BIN_DEST" ] && rm -rf "$BIN_DEST"
  cp -R "$KIT_DIR/bin" "$BIN_DEST"
  echo "[ok] Copied bin into $BIN_DEST (stable entrypoint, SPEC-184)"
fi

# 1d. Deploy the operate-contract files so they resolve from the stable install path.
# Consumers read AGENTS.md at $KIT_ROOT; gate-ledger reads the lane x phase matrix from
# $KIT_ROOT/docs/WORKFLOW.md (the bulk moved out of the root stub, SPEC-185). Without these,
# the lane gate is broken from the install (SPEC-049). Copied and version-pinned,
# mirroring hooks + lib (SPEC-066). docs/WORKFLOW.md is the CRITICAL one here: root WORKFLOW.md
# is now just a thin pointer stub, so skipping the docs/ copy would leave every installed
# consumer's gate machinery reading an empty/pointer-only file (404 in effect).
if [ -n "$DEST_REAL" ] && [ "$KIT_REAL" = "$DEST_REAL" ]; then
  echo "[ok] Kit is installed in place; AGENTS.md + WORKFLOW.md + docs/WORKFLOW.md already at \$HOME/.claude/devkit/"
else
  mkdir -p "$KIT_HOME/docs"
  # A real file is kit-managed ONLY if a prior run recorded it in the stamp's managed=
  # list; presence of the stamp alone is not enough (review HIGH: the stamp is written by
  # the same run that first sees the user's file, so stamp-presence destroys it on run 2).
  PRIOR_MANAGED=""
  [ -f "$KIT_HOME/INSTALL-STAMP" ] \
    && PRIOR_MANAGED="$(grep '^managed=' "$KIT_HOME/INSTALL-STAMP" 2>/dev/null | cut -d= -f2- || true)"
  MANAGED_CONTRACTS=""
  COPIED_CONTRACTS=""
  for CONTRACT in AGENTS.md WORKFLOW.md docs/WORKFLOW.md; do
    LINK="$KIT_HOME/$CONTRACT"
    if [ -L "$LINK" ]; then
      rm "$LINK"                              # refresh a stale symlink
    elif [ -e "$LINK" ] && ! printf '%s' " $PRIOR_MANAGED " | grep -q " $CONTRACT "; then
      # A real file never recorded as kit-managed = the user's own file; leave it intact
      # (clobbering would be silent data loss, the SPEC-049 review rule, made durable).
      echo "[skip] $CONTRACT at $LINK is a user file (not in the stamp's managed list); leaving it untouched"
      continue
    fi
    cp "$KIT_DIR/$CONTRACT" "$LINK"
    MANAGED_CONTRACTS="$MANAGED_CONTRACTS $CONTRACT"
    COPIED_CONTRACTS="$COPIED_CONTRACTS $CONTRACT"
  done
  if [ -n "$COPIED_CONTRACTS" ]; then
    echo "[ok] Copied$COPIED_CONTRACTS into $KIT_HOME/ (pinned, SPEC-066)"
  else
    echo "[ok] Contract files left as user files (none kit-managed)"
  fi
fi

# 1d-bis. Deploy docs/impl-playbook/ -- the STABLE reference path the review-team agents
# (security-reviewer, code-reviewer, infra-reviewer, frontend-reviewer, test-writer) cite by
# absolute path (~/.claude/devkit/docs/impl-playbook/<file>.md). A bare repo-relative
# citation only resolves when the agent's cwd happens to be the kit's own checkout, never true
# when reviewing a CONSUMER repo, the actual real-world dispatch. Copied like lib/bin (SPEC-066:
# copy, never symlink, so a branch switch mid-session can't silently swap the rule content).
if [ -n "$DEST_REAL" ] && [ "$KIT_REAL" = "$DEST_REAL" ]; then
  echo "[ok] Kit is installed in place; docs/impl-playbook already at \$HOME/.claude/devkit/docs/impl-playbook/"
else
  PLAYBOOK_DEST="$KIT_HOME/docs/impl-playbook"
  mkdir -p "$KIT_HOME/docs"
  [ -L "$PLAYBOOK_DEST" ] && rm "$PLAYBOOK_DEST"
  [ -d "$PLAYBOOK_DEST" ] && [ ! -L "$PLAYBOOK_DEST" ] && rm -rf "$PLAYBOOK_DEST"
  mkdir -p "$PLAYBOOK_DEST"
  for _pb in $KIT_IMPL_PLAYBOOKS; do
    [ -f "$KIT_DIR/docs/impl-playbook/$_pb" ] || continue
    cp "$KIT_DIR/docs/impl-playbook/$_pb" "$PLAYBOOK_DEST/$_pb"
  done
  unset _pb
  echo "[ok] Copied referenced docs/impl-playbook files into $PLAYBOOK_DEST (pinned, SPEC-066)"
fi

# 1d-ter. Deploy policy/ and docs/standards/ so agents and installed consumers resolve
# policy/review-policy.toml and docs/standards/review.md from ~/.claude/devkit/.
if [ -n "$DEST_REAL" ] && [ "$KIT_REAL" = "$DEST_REAL" ]; then
  echo "[ok] Kit is installed in place; policy and docs/standards already at \$HOME/.claude/devkit/"
else
  for _sub in policy docs/standards; do
    [ -d "$KIT_DIR/$_sub" ] || continue
    _dest="$KIT_HOME/$_sub"
    mkdir -p "$(dirname "$_dest")"
    [ -L "$_dest" ] && rm "$_dest"
    [ -d "$_dest" ] && [ ! -L "$_dest" ] && rm -rf "$_dest"
    cp -R "$KIT_DIR/$_sub" "$_dest"
    echo "[ok] Copied $_sub into $_dest (pinned)"
  done
  unset _sub _dest
fi

# 1e. Version stamp (SPEC-066): records WHAT is installed, so a stale
# install can be spotted (the upgrade path is: pull the repo, re-run install.sh). Skipped for in-place
# installs (the clone IS the install).
if [ -z "$DEST_REAL" ] || [ "$KIT_REAL" != "$DEST_REAL" ]; then
  {
    echo "version=$(cat "$KIT_DIR/VERSION" 2>/dev/null || echo unknown)"
    echo "sha=$(git -C "$KIT_DIR" rev-parse --short HEAD 2>/dev/null || echo unknown)"
    echo "date=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "managed=${MANAGED_CONTRACTS# }"
  } > "$KIT_HOME/INSTALL-STAMP"
  echo "[ok] Stamped install: $(tr '\n' ' ' < "$KIT_HOME/INSTALL-STAMP")"
fi

# 1f. Resolve the enabled module set (spine always; optionals additive across
# re-installs unless --prune). Four inputs feed the union so a re-run NEVER
# retroactively un-wires a hook a prior run (or a hand-edited settings.json) wired:
#   (a) kit.toml's prior [modules] (this consumer's own record)
#   (b) hooks ALREADY present in settings.json that map to a known module (covers
#       a consumer who ran the OLD all-hooks installer, e.g.
#       example-org/finance-ops, before this manifest existed)
#   (c) this run's --with request
#   (d) the table's `core` modules, on a FRESH install only. Fresh = no install record and no
#       module hook in settings.json. An existing install keeps what it has: a change to the
#       core set reaches new installs, never a re-run on a machine that already chose.
# --prune drops (a)+(b)+(d) and trims to exactly --with (spine-only if --with is empty).
KIT_TOML="$KIT_HOME/kit.toml"
# In place, the checkout's root kit.toml is the repo's own project config; the defaults sit apart.
if [ -n "$DEST_REAL" ] && [ "$KIT_REAL" = "$DEST_REAL" ]; then KIT_TOML="$KIT_HOME/defaults/kit.toml"; fi

KIT_PRIOR_MODULES=""
# A kit.toml that is a symlink is a compat install's link into the checkout, not an install record.
if [ -f "$KIT_TOML" ] && [ ! -L "$KIT_TOML" ]; then
  KIT_PRIOR_MODULES="$( (kit_toml_modules_section_true "$KIT_TOML" | grep -v '^team_mode$' | tr '\n' ' ') || true)"
fi

KIT_EXISTING_WIRED_MODULES=""
if [ -f "$SETTINGS_FILE" ] && command -v jq >/dev/null 2>&1; then
  KIT_EXISTING_CMDS="$(jq -r '(.hooks // {}) | to_entries[]? | .value[]? | .hooks[]? | .command // empty' "$SETTINGS_FILE" 2>/dev/null || true)"
  for _mod in $KIT_KNOWN_MODULES; do
    for _h in $(kit_module_hooks "$_mod"); do
      if grep -qE "(dwarves-kit|\.claude/devkit)/hooks/${_h}" <<<"$KIT_EXISTING_CMDS"; then
        KIT_EXISTING_WIRED_MODULES="$KIT_EXISTING_WIRED_MODULES $_mod"
        break
      fi
    done
  done
  unset _mod _h
fi

KIT_DEFAULT_MODULES=""
if [ -z "$KIT_PRIOR_MODULES" ] && [ -z "$KIT_EXISTING_WIRED_MODULES" ] \
  && { [ ! -f "$KIT_TOML" ] || [ -L "$KIT_TOML" ] \
    || { [ -n "$DEST_REAL" ] && [ "$KIT_REAL" = "$DEST_REAL" ] && { [ ! -f "$SETTINGS_FILE" ] || ! grep -qE '(dwarves-kit|\.claude/devkit)/hooks/' "$SETTINGS_FILE" 2>/dev/null; }; }; }; then
  KIT_DEFAULT_MODULES="$KIT_CORE_MODULES"
fi

if [ "$KIT_PRUNE" -eq 1 ]; then
  KIT_ENABLED_MODULES="$KIT_REQUESTED_MODULES"
  echo "[ok] --prune: trimming enabled modules to exactly: ${KIT_ENABLED_MODULES:-<spine-only>}"
else
  KIT_ENABLED_MODULES="$(printf '%s %s %s %s\n' "$KIT_PRIOR_MODULES" "$KIT_EXISTING_WIRED_MODULES" "$KIT_REQUESTED_MODULES" "$KIT_DEFAULT_MODULES" \
    | tr ' ' '\n' | sed '/^$/d' | sort -u | tr '\n' ' ' | xargs)"
  if [ -n "$KIT_DEFAULT_MODULES" ]; then
    echo "[ok] Fresh install: core modules on by default: $KIT_DEFAULT_MODULES (the rest are opt-in: --with <a,b,c>)"
  fi
fi

KIT_ENABLED_HOOK_NAMES="$KIT_SPINE_HOOKS"
for _mod in $KIT_ENABLED_MODULES; do
  KIT_ENABLED_HOOK_NAMES="$KIT_ENABLED_HOOK_NAMES $(kit_module_hooks "$_mod")"
done
unset _mod

KIT_HOOK_RE=""
for _h in $KIT_ENABLED_HOOK_NAMES; do
  _esc="$(printf '%s' "$_h" | sed 's/\./\\./g')"
  if [ -z "$KIT_HOOK_RE" ]; then KIT_HOOK_RE="$_esc"; else KIT_HOOK_RE="$KIT_HOOK_RE|$_esc"; fi
done
unset _h _esc

# The filtered kit settings.json: spine hooks + only the opted-in modules' hooks.
# An un-installed module's hook is never present here, so it can never reach the
# consumer's settings.json below.
KIT_SETTINGS_FILTERED="$(mktemp "${TMPDIR:-/tmp}/kit.XXXXXX")"; KIT_TMPS+=("$KIT_SETTINGS_FILTERED")
jq --arg re "$KIT_HOOK_RE" '
  .hooks |= (
    to_entries | map(
      .value |= (
        map(
          .hooks |= map(select(.command | test($re)))
        ) | map(select(.hooks | length > 0))
      )
    ) | from_entries
  )
' "$KIT_DIR/settings.json" > "$KIT_SETTINGS_FILTERED"

# 2. Merge settings.json. The manifest first records which deny rules are new here, on top of what an
# earlier run recorded, so --uninstall can take back the kit's rules and leave the user's.
KIT_DENY_BASE="$SETTINGS_FILE"; [ -s "$SETTINGS_FILE" ] || KIT_DENY_BASE=/dev/null
kit_manifest_set deny "$({ kit_manifest_get deny
  jq -nr --slurpfile kit "$KIT_SETTINGS_FILTERED" --slurpfile cur "$KIT_DENY_BASE" \
    '(($kit[0].permissions.deny // []) - ($cur[0].permissions.deny // []))[]' || true; } | sort -u)"
if [ ! -s "$SETTINGS_FILE" ]; then
  # No existing settings: the filtered (spine + opted-in) set is the whole file
  kit_settings_update --slurpfile kit "$KIT_SETTINGS_FILTERED" '$kit[0]'
  echo "[ok] Created $SETTINGS_FILE"
else
  mkdir -p "$BACKUP_DIR"
  cp "$SETTINGS_FILE" "$BACKUP_DIR/settings-pre-install-$(date +%Y%m%d-%H%M%S).json"
  echo "[ok] Backed up existing settings.json"

  # First drop any existing kit hooks (idempotent reinstall), then merge: CONCAT arrays
  # (don't deduplicate by matcher), which preserves the user's existing hooks alongside ours.
  kit_settings_update --slurpfile kit "$KIT_SETTINGS_FILTERED" "$KIT_JQ_STRIP_HOOKS$KIT_JQ_STRIP_STATUSLINE"'
    strip_kit_hooks
    | strip_kit_statusline
    | $kit[0] as $new
    | .hooks = (
        ((.hooks // {}) | to_entries) + (($new.hooks // {}) | to_entries)
        | group_by(.key)
        | map({
            key: .[0].key,
            value: [.[].value[]] | unique_by(.hooks[0].command // "")
          })
        | from_entries
      )
    | .permissions = ((.permissions // {}) + {deny: (((.permissions.deny // []) + ($new.permissions.deny // [])) | unique)})
  '
  echo "[ok] Merged hooks into $SETTINGS_FILE (existing hooks preserved)"
fi

# 2b. Render the install kit.toml (SPEC-183): defaults/kit.toml (full,
# status-tagged schema) rendered into the live install, recomputing ONLY the
# [modules] section from this run's enabled set -- still a shell-install RECORD
# driving the wiring above, never a runtime registry (no hook reads this file;
# see the standing lint in tests/test-install-modules.sh). Every other section
# ([ledger]/[mega]/[gate]/[features]/[team]) rides through verbatim, so the kit-root
# default -> install render -> resolver read chain stays coherent (the resolver,
# lib/config/kit-config.sh, reads this same file in a prod install).
if [ -n "$DEST_REAL" ] && [ "$KIT_REAL" = "$DEST_REAL" ]; then
  echo "[ok] Kit is installed in place; kit.toml already at $KIT_TOML"
else
  mkdir -p "$(dirname "$KIT_TOML")"
  # A compat install leaves kit.toml as a symlink into the checkout. Writing through it
  # would rewrite the checkout's defaults, so the full install drops that link first.
  if [ -L "$KIT_TOML" ]; then
    rm -f "$KIT_TOML"
  fi
  if [ -f "$KIT_DIR/defaults/kit.toml" ]; then
    kit_render_install_toml "$KIT_DIR/defaults/kit.toml" "$KIT_TOML"
  else
    # Defensive fallback (should not happen in a real checkout: it ships in
    # defaults/). Falls back to the pre-SPEC-183 minimal [modules]-only manifest so
    # install still succeeds.
    echo "[warn] shipped defaults not found at $KIT_DIR/defaults/kit.toml; writing a minimal [modules]-only manifest"
    {
      echo "# devkit module manifest. Generated by install.sh -- do not hand-edit;"
      echo "# use \`install.sh --with <modules>\` (or \`--prune --with <modules>\` to trim) to change it."
      echo "# This is a shell-install RECORD, not a runtime feature-registry: no hook reads it."
      echo ""
      echo "[modules]"
      echo "team_mode = false"
      for _mod in $KIT_KNOWN_MODULES; do
        case " $KIT_ENABLED_MODULES " in
          *" $_mod "*) echo "$_mod = true" ;;
          *) echo "$_mod = false" ;;
        esac
      done
      unset _mod
    } > "$KIT_TOML"
  fi
  echo "[ok] Wrote kit.toml: $KIT_TOML"
fi
echo "[ok] Enabled modules: ${KIT_ENABLED_MODULES:-<spine-only>}"

# 2c. Claude Code mods (integrations/claude-code/, list in KIT_MODS): each loads in every
# session. A mod runs from the install dir, and its absolute path joins env.CLAUDE_CODE_PLUGIN_DIRS
# in settings.json: appended with ':' to any existing value, never duplicated, never clobbering
# another entry. A mod whose plugin name is already loaded from another entry is skipped, so
# one plugin never loads twice. `--no-mods` skips the whole step.
# A pure marketplace install has no checkout to run this from, so it cannot register a second
# plugin dir; the plugin-compat branch registers the checkout paths instead.
if [ "$KIT_NO_MODS" -eq 1 ]; then
  echo "[skip] Claude Code mods not installed (--no-mods)"
elif [ ! -d "$KIT_DIR/$KIT_MOD_BASE" ]; then
  echo "[skip] Claude Code mods not installed (no $KIT_MOD_BASE in this checkout)"
else
  for _m in $KIT_MODS; do
    _mod_rel="$KIT_MOD_BASE/$_m"
    KIT_MOD_PATH="$KIT_HOME/$_mod_rel"
    if [ ! -d "$KIT_DIR/$_mod_rel" ]; then
      echo "[skip] mod $_m not in this checkout"
      continue
    fi
    kit_mod_skip_dup "$_m" && continue
    if [ -n "$DEST_REAL" ] && [ "$KIT_REAL" = "$DEST_REAL" ]; then
      echo "[ok] Kit is installed in place; mod $_m already at $KIT_MOD_PATH"
    else
      # Copy, never symlink (SPEC-066). Only what the mod loads: tests and generated types stay behind.
      rm -rf "$KIT_MOD_PATH"
      mkdir -p "$KIT_MOD_PATH"
      for _part in $KIT_MOD_PARTS; do
        [ -e "$KIT_DIR/$_mod_rel/$_part" ] && cp -R "$KIT_DIR/$_mod_rel/$_part" "$KIT_MOD_PATH/$_part"
      done
      rm -rf "$KIT_MOD_PATH/.claude-plugin/types"
      echo "[ok] Copied mod $_m into $KIT_MOD_PATH (pinned, SPEC-066)"
    fi
    # A checkout path left by an earlier plugin-compat run leaves the list: one plugin dir, one load.
    kit_register_mod_dir "$KIT_MOD_PATH" "$KIT_DIR/$_mod_rel"
  done
  unset _m _mod_rel _part
fi

# 3. Symlink commands. Skipped when the kit is also installed as a Claude Code
# plugin: the plugin already serves every command live under the kit: prefix, and
# bare-name symlinks would duplicate the slash menu and shadow same-named Anthropic
# built-ins (/design was the first real collision). On a plugin install this step
# instead removes any kit-owned bare symlinks a previous shell install left behind.
if [ "$KIT_PLUGIN_PRESENT" -eq 1 ]; then
  kit_retire_bare_command_links
else
  for CMD_FILE in "$KIT_DIR/commands/"*.md; do
    CMD_NAME=$(basename "$CMD_FILE")
    LINK="$CLAUDE_DIR/commands/$CMD_NAME"
    # Replace our own link, a dead link, or an old plain copy; a user's file or live link stays.
    if kit_owns_command_link "$LINK" || { [ -L "$LINK" ] && [ ! -e "$LINK" ]; } \
      || { [ ! "$LINK" -ef "$CMD_FILE" ] && [ ! -L "$LINK" ] && cmp -s "$LINK" "$CMD_FILE"; }; then
      rm "$LINK"
    elif [ -e "$LINK" ]; then
      echo "[warn] $LINK is not the kit's; left as is, so /${CMD_NAME%.md} runs your version"
      continue
    fi
    ln -s "$CMD_FILE" "$LINK"
    echo "[ok] Linked command: /${CMD_NAME%.md}"
  done
fi

# 4. Link skills from .agents/skills into Claude and user .agents roots.
mkdir -p "$CLAUDE_DIR/skills" "$HOME/.agents/skills"
for SKILL_FILE in "$KIT_DIR/.agents/skills/"*/SKILL.md; do
  [ -f "$SKILL_FILE" ] || continue
  SKILL_NAME="$(basename "$(dirname "$SKILL_FILE")")"
  SKILL_SRC="$(cd -P "$KIT_DIR/.agents/skills/$SKILL_NAME" && pwd)"
  for SKILL_DST in "$CLAUDE_DIR/skills/$SKILL_NAME" "$HOME/.agents/skills/$SKILL_NAME"; do
    # Already the kit's folder (a link, or a skills root aliased to the kit): nothing to do.
    [ "$(cd -P "$SKILL_DST" 2>/dev/null && pwd)" = "$SKILL_SRC" ] && continue
    # An old install left a real folder holding only the copied SKILL.md under ~/.claude/skills.
    if [ "$SKILL_DST" = "$CLAUDE_DIR/skills/$SKILL_NAME" ] && [ -d "$SKILL_DST" ] && [ ! -L "$SKILL_DST" ] \
       && [ "$(ls -A "$SKILL_DST")" = "SKILL.md" ]; then
      rm -rf "$SKILL_DST"
    fi
    if [ -L "$SKILL_DST" ]; then
      case "$(readlink "$SKILL_DST")" in "$KIT_DIR"/*) ;; *) echo "[warn] $SKILL_DST links elsewhere; left as is"; continue ;; esac
    elif [ -e "$SKILL_DST" ]; then
      echo "[warn] $SKILL_DST is not the kit's; left as is"; continue
    fi
    ln -sfn "$KIT_DIR/.agents/skills/$SKILL_NAME" "$SKILL_DST"
  done
  echo "[ok] Linked skill: $SKILL_NAME"
done
kit_link_agent_skills

# 4a. Output styles (SPEC-252): symlink every output-styles/<name>.md into
# ~/.claude/output-styles/ so `/output-style <name>` works user-wide. A real file
# already there (an operator's own copy) is never replaced; only our own stale
# symlinks are refreshed. Which style a project USES is that project's own setting.
if [ -d "$KIT_DIR/output-styles" ]; then
  mkdir -p "$CLAUDE_DIR/output-styles"
  for STYLE_FILE in "$KIT_DIR/output-styles/"*.md; do
    [ -f "$STYLE_FILE" ] || continue
    STYLE_NAME="$(basename "$STYLE_FILE")"
    [ "$STYLE_NAME" = "README.md" ] && continue
    LINK="$CLAUDE_DIR/output-styles/$STYLE_NAME"
    if [ -e "$LINK" ] && [ ! -L "$LINK" ]; then
      echo "[ok] Output style ${STYLE_NAME%.md} already present as a real file (not overwriting)"
      continue
    fi
    ln -sfn "$STYLE_FILE" "$LINK"
    echo "[ok] Linked output style: ${STYLE_NAME%.md}"
  done
fi

# 4b. Install subagent definitions. Skipped when the plugin is cached: the plugin
# already serves every agent under the kit: namespace, so a bare copy here is the
# duplicate the compat branch retires. --force-both bypasses compat for hooks
# and commands, not for agents, or the escape hatch reopens the duplicate.
if [ "$KIT_PLUGIN_PRESENT" -eq 1 ]; then
  echo "[ok] Agents served by the cached plugin; bare copies not installed"
elif [ -d "$KIT_DIR/agents" ]; then
  # Note (ID-905): kit-internal dispatch references are plugin-qualified
  # (`kit:<agent>`), matching the `/kit:<command>` namespace the source docs
  # already assume. These bare copies keep NON-kit dispatchers working
  # (Codex/Gemini agents, external tools, a human's Task call); kit-internal
  # cross-dispatch in this mode needs the plugin, same as /kit: command refs.
  mkdir -p "$CLAUDE_DIR/agents"
  # The manifest keeps the record of a retired agent name, so --uninstall still finds its copy.
  KIT_AGENT_RECORD="$(kit_manifest_get agent | while IFS= read -r _rec; do [ -f "$KIT_DIR/agents/${_rec% *}" ] || printf '%s\n' "$_rec"; done)"
  for AGENT_FILE in "$KIT_DIR/agents/"*.md; do
    AGENT_NAME=$(basename "$AGENT_FILE")
    LINK="$CLAUDE_DIR/agents/$AGENT_NAME"
    if { [ -e "$LINK" ] || [ -L "$LINK" ]; } && ! kit_owns_agent "$AGENT_NAME"; then
      echo "[warn] $LINK is not an unedited kit copy; left as is (move it away and re-run to get the kit's)"
      continue
    fi
    cp "$AGENT_FILE" "$LINK"
    KIT_AGENT_RECORD="$KIT_AGENT_RECORD
$AGENT_NAME $(git hash-object --no-filters "$AGENT_FILE")"
    echo "[ok] Installed agent: ${AGENT_NAME%.md}"
  done
  kit_manifest_set agent "$KIT_AGENT_RECORD"
fi

# 5. Create log directory
mkdir -p "$KIT_HOME/logs"
echo "[ok] Log directory ready"

# 5b. Expose the enabled modules' CLIs on PATH (~/.local/bin), each an exec-shim to
# the stable bin/ entrypoint (SPEC-184). This is the kit-owned replacement for the
# consumer-side snapshot symlinking (ops-toolkit cc-elevation redeploy.sh) that used
# to wire the session CLI and friends.
KIT_CLI_NAMES=""
for _mod in $KIT_ENABLED_MODULES; do
  KIT_CLI_NAMES="$KIT_CLI_NAMES $(kit_module_clis "$_mod")"
done
KIT_CLI_NAMES="$(echo "$KIT_CLI_NAMES" | xargs)"
if [ -n "$KIT_CLI_NAMES" ]; then
  for _cli in $KIT_CLI_NAMES; do
    kit_write_cli_shim "$_cli" "$KIT_HOME/bin/$_cli"
  done
  unset _cli
  echo "[ok] CLI shims on ~/.local/bin: $KIT_CLI_NAMES"
fi

# No step here writes into the caller's working directory: path-scoped rules are project files, so
# a project copies templates/rules/*.md itself (docs/MANUAL.md, "Path-scoped rules").

# 6b. Output style, operator-level (the SPEC-252 gap: nothing wrote an OPERATOR's own
# default). `[output] style`
# resolves operator > kit-root here -- KIT_PROJECT_ROOT points at an empty scratch dir so a
# nearby repo's .kit.toml can never leak into a person's own global setting (install has no
# "project"). A set value becomes this operator's default
# outputStyle in $CLAUDE_DIR/settings.json; empty never touches the file. Not run on
# --uninstall (handled above, before this point): we do not strip a person's chosen style
# back out on uninstall, it is their own setting, not ours to revoke.
if [ -f "$KIT_DIR/defaults/kit.toml" ] && [ -f "$SETTINGS_FILE" ] && command -v jq >/dev/null 2>&1; then
  _kit_load_config_resolver_for_style() {
    # shellcheck source=lib/config/kit-config.sh
    source "$KIT_DIR/lib/config/kit-config.sh"
  }
  if _kit_load_config_resolver_for_style 2>/dev/null; then
    KIT_STYLE_SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")"; KIT_TMPS+=("$KIT_STYLE_SCRATCH")
    OUTPUT_STYLE_NAME="$(KIT_CONFIG_ROOT="$KIT_DIR" KIT_PROJECT_ROOT="$KIT_STYLE_SCRATCH" \
      kit_config_get "output.style" "")"
    rmdir "$KIT_STYLE_SCRATCH" 2>/dev/null || true
    case "$OUTPUT_STYLE_NAME" in
      */*|*..*)
        echo "[warn] output.style '$OUTPUT_STYLE_NAME' is not a bare name; skipped" >&2
        OUTPUT_STYLE_NAME=""
        ;;
    esac
    if [ -n "$OUTPUT_STYLE_NAME" ]; then
      EXISTING_OUTPUT_STYLE="$(jq -r '.outputStyle // ""' "$SETTINGS_FILE" 2>/dev/null)"
      if [ "$EXISTING_OUTPUT_STYLE" != "$OUTPUT_STYLE_NAME" ]; then
        kit_settings_update --arg s "$OUTPUT_STYLE_NAME" '.outputStyle = $s'
        echo "[ok] Set outputStyle=$OUTPUT_STYLE_NAME (operator kit.toml [output] style)"
      else
        echo "[ok] outputStyle already $OUTPUT_STYLE_NAME"
      fi
    else
      echo "[skip] outputStyle not set (no [output] style in operator/kit-root kit.toml)"
    fi
  fi
fi

# 6. Verify
echo ""
echo "=== Verification ==="
echo "Modules: spine (always on) + ${KIT_ENABLED_MODULES:-<none opted in>}  (core by default: ${KIT_CORE_MODULES:-none})"
KIT_NOT_ENABLED=""
for _mod in $KIT_KNOWN_MODULES; do
  case " $KIT_ENABLED_MODULES " in
    *" $_mod "*) : ;;
    *) KIT_NOT_ENABLED="$KIT_NOT_ENABLED $_mod" ;;
  esac
done
unset _mod
echo "  Not enabled:${KIT_NOT_ENABLED} team_mode(reserved)"
echo "  --with <modules> to opt in, --prune --with <modules> to trim, kit.toml: $KIT_TOML"
echo "  --no-mods to skip the Claude Code mods"
echo "Hooks wired into settings.json:"
printf '%s\n' $KIT_ENABLED_HOOK_NAMES | sort -u | while read -r h; do [ -n "$h" ] && echo "  [hook] $h"; done
echo "Hooks directory (all shipped, not all wired): $KIT_DIR/hooks/"
for f in "$KIT_DIR/hooks/"*.sh; do
  [ -e "$f" ] || continue
  echo "  [hook] $(basename "$f")"
done

echo "Commands:"
for f in "$CLAUDE_DIR/commands/"*.md; do
  [ -e "$f" ] || continue
  NAME=$(basename "$f" .md)
  echo "  /$NAME"
done

echo "Skills:"
if [ -d "$CLAUDE_DIR/skills" ]; then
  while IFS= read -r f; do
    DIR=$(dirname "$f")
    echo "  $(basename "$DIR")"
  done < <(find -L "$CLAUDE_DIR/skills" -name "SKILL.md" 2>/dev/null || true)
fi

echo "Agents:"
for f in "$CLAUDE_DIR/agents/"*.md; do
  [ -e "$f" ] || continue
  NAME=$(basename "$f" .md)
  echo "  $NAME"
done

echo ""
echo "=== Done ==="
echo "Start a new Claude Code session to activate hooks."
echo "Run /start to detect project state and get a suggestion."
echo ""
echo "Tip: Copy CLAUDE.md template to your project root:"
echo "  cp $KIT_DIR/CLAUDE.md ./CLAUDE.md"
echo ""
echo "Tip: the quality gates (proof_of_done, lane_gates, understanding_gate, commit_format) are"
echo "OFF by default. Turn one on per repo in <repo>/.kit.toml [gate]"
# The operator file in use: ~/.config/devkit/kit.toml, or the old dwarves-kit one while only it exists.
KIT_OPERATOR_TOML="$(bash -c '. "$1/lib/config/kit-config.sh" && kit_config_operator' _ "$KIT_DIR" 2>/dev/null || true)"
echo "or machine-wide in ${KIT_OPERATOR_TOML:-~/.config/devkit/kit.toml}. Safety gates are"
echo "always on. Detail: $KIT_DIR/lib/gate/README.md 'Turning a gate on'."
echo ""
echo "Tip: opt into a module ($(echo "$KIT_KNOWN_MODULES" | sed 's/ /, /g')):"
echo "  bash $KIT_DIR/install.sh --with session,stats"
echo "Tip: trim to exactly a set (drops anything previously wired, incl. an old all-hooks"
echo "install): bash $KIT_DIR/install.sh --prune --with board"
echo ""
echo "To uninstall: bash $KIT_DIR/install.sh --uninstall"
