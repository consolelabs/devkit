#!/usr/bin/env bash
# always: cheap cross-file parity; a hook added to one table is easy to forget in the other
# scans: settings.json hooks/hooks.json
# test-settings-parity.sh -- settings.json (bash install) and hooks/hooks.json (plugin install)
# hold the same hook table: event, matcher, command with its arguments, timeout and async.
#
# Only the spelling of the kit root is normalized: the root variable, the quotes around it, and
# the `bash` launcher (the plugin runs secrets-guard.sh directly, the bash install does not).
set -uo pipefail
# shellcheck source=lib/gardener.sh
source "$(dirname "$0")/lib/gardener.sh"

table() { # <json file> -> one sorted line per wired hook
  jq -r '.hooks | to_entries[] | .key as $event | .value[] | (.matcher // "-") as $matcher | .hooks[]
    | [$event, $matcher, .type,
       (.command | gsub("\""; "") | gsub("\\$\\{CLAUDE_PLUGIN_ROOT\\}|(\\$HOME|~)/\\.claude/devkit"; "KIT") | sub("^bash "; "")),
       "timeout=\(.timeout)", "async=\(.async // false)"] | join(" ")' "$1" | env LC_ALL=C sort
}

lint() { # <root>
  local plugin settings
  plugin="$(table "$1/hooks/hooks.json")"; settings="$(table "$1/settings.json")"
  echo "hooks/hooks.json: $(grep -c . <<<"$plugin") hooks, settings.json: $(grep -c . <<<"$settings") hooks"
  [ -n "$plugin" ] && [ "$plugin" = "$settings" ] && return 0
  env LC_ALL=C comm -23 <(echo "$plugin") <(echo "$settings") | sed 's|^|only in hooks/hooks.json: |'
  env LC_ALL=C comm -13 <(echo "$plugin") <(echo "$settings") | sed 's|^|only in settings.json: |'
  return 1
}

gardener_start "$@"

fixture settings.json hooks/hooks.json
expect_clean "control: the untouched copy passes"
jq '.hooks.Stop[].hooks |= map(select(.command | contains("anti-rationalization") | not))' \
  "$KIT_DIR/settings.json" > "$T/tree/settings.json"
expect_red "negative control: a hook removed from settings.json fails" "only in hooks/hooks.json: Stop"
fixture settings.json hooks/hooks.json
jq '(.hooks.SessionEnd[].hooks[].command) |= sub(" --lab-log"; "")' \
  "$KIT_DIR/settings.json" > "$T/tree/settings.json"
expect_red "negative control: a dropped hook argument fails" "harvest.sh --lab-log"

gardener_finish
