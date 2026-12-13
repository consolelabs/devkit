#!/usr/bin/env bash
# secrets-guard.sh -- PreToolUse hook that blocks the agent from reading secret files, with the path canonicalized first.
# secrets-guard.sh, PreToolUse hook, matcher: Read|Edit|Bash
# Blocks the agent from READING secret files. safety-gate covers write/exec
# destruction; this covers the read side. The path is canonicalized first
# (~, $HOME, and ../ spellings of the same file all normalize to one absolute
# path) so the denylist cannot be bypassed by an alternate spelling.
# Fail-closed on a confirmed secret match; fail-open (exit 0) on unparseable
# input so a parse error never bricks the session. Logs the tool and block class,
# never the attempted path or file contents.
#
# Scope is honest: the Read/Edit deny below (plus the settings.json
# permissions.deny block) is the primary, reliable layer. The Bash-command
# check is best-effort defense-in-depth against accidental/naive reads; a
# determined bypass (obfuscated reader, python -c, base64) is out of scope.
#
# Source: Trail of Bits claude-code-config deny-list + claudekit file-guard.
# Exit 2 = block.

set -uo pipefail
# Hook logs live under the ledger root (lib/telemetry/hook-log-dir.sh); the fallback keeps a hook running without lib/.
[ -f "${BASH_SOURCE[0]%/*}/../lib/telemetry/hook-log-dir.sh" ] && . "${BASH_SOURCE[0]%/*}/../lib/telemetry/hook-log-dir.sh" 2>/dev/null || kit_hook_log_dir() { printf '%s' "${KIT_LEDGER_DIR:-${DWARVES_KIT_LOG_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/dwarves-kit/logs}}/hooks"; }

INPUT=$(cat 2>/dev/null) || exit 0
command -v jq >/dev/null 2>&1 || exit 0   # no jq -> fail-open

TOOL=$(printf '%s' "$INPUT" | jq -r '.tool_name // empty' 2>/dev/null) || exit 0
[ -z "$TOOL" ] && exit 0

log_block() {  # $1=tool  $2=block class (never user-controlled text)
  local LOG_DIR; LOG_DIR="$(kit_hook_log_dir)"
  mkdir -p "$LOG_DIR" 2>/dev/null || return 0
  printf '%s | BLOCKED | %s | %s\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$2" \
    >> "$LOG_DIR/secrets-guard.log" 2>/dev/null || true
}

# --- Secret path globs (edit here to extend). ALLOW wins over SECRET. ---
ALLOW_GLOBS=( '*/.env.example' '*/.env.sample' '*/.env.template' )
SECRET_GLOBS=(
  '*/.env' '*/.env.local' '*/.env.*.local' '*/.env.production' '*/.env.development'
  "$HOME/.ssh/"'*' '*/.ssh/id_'* '*/id_rsa' '*/id_ed25519'
  "$HOME/.aws/"'*' "$HOME/.gnupg/"'*' "$HOME/.config/gh/"'*'
  "$HOME/.git-credentials" "$HOME/.docker/config.json"
  "$HOME/.kube/config" "$HOME/.npmrc"
  "$HOME/.cloudflared/"'*' "$HOME/.config/cloudflared/"'*'
  "$HOME/.codex/auth.json" "$HOME/.codex/.codex-global-state.json" "$HOME/.codex/.codex-global-state.json.bak"
  '*.pem' '*.p12' '*.pfx'
  "$HOME/Library/Keychains/"'*'
)

# Portable path canonicalizer (realpath -m is not macOS-portable): expand a
# leading ~ / $HOME, make absolute, and resolve . and .. segments in bash.
normpath() {
  local p="$1" seg; local -a out=()
  # shellcheck disable=SC2088
  case "$p" in
    '~')   p="$HOME" ;;
    '~/'*) p="$HOME/${p#\~/}" ;;
  esac
  p="${p//\$HOME/$HOME}"
  p="${p//\$\{HOME\}/$HOME}"
  case "$p" in /*) ;; *) p="$PWD/$p" ;; esac
  local IFS=/
  for seg in $p; do
    case "$seg" in
      ''|.) ;;
      ..) [ "${#out[@]}" -gt 0 ] && unset 'out[$(( ${#out[@]} - 1 ))]' ;;
      *) out+=("$seg") ;;
    esac
  done
  printf '/%s' "${out[@]}"
}

is_secret() {  # $1 = raw path; returns 0 if secret
  local p r g
  p=$(normpath "$1")
  # Resolve symlinks + .. when the path exists, and match BOTH the lexical and
  # resolved forms, so a symlink with an innocuous name pointing at a secret is
  # still caught (H-1). Dangling/nonexistent paths fall back to the lexical form.
  if [ -e "$p" ] && command -v realpath >/dev/null 2>&1; then
    r=$(realpath "$p" 2>/dev/null || printf '%s' "$p")
  else
    r="$p"
  fi
  # ALLOW applies to the resolved path only: a lexical .env.example name must
  # not exempt a symlink whose target is a secret.
  # shellcheck disable=SC2053
  for g in "${ALLOW_GLOBS[@]}";  do [[ "$r" == $g ]] && return 1; done
  # shellcheck disable=SC2053
  for g in "${SECRET_GLOBS[@]}"; do [[ "$p" == $g || "$r" == $g ]] && return 0; done
  return 1
}

# Both the command check and the runtime's path replay see this same view.
# Mask only literal SSH identity operands. Never evaluate command text or
# replace a path globally: the same key may also be a transfer operand.
ssh_guard_view() {
  local rest="$1" prefix word value
  local start='^[[:blank:]]*(/usr/bin/)?(ssh|scp)[[:blank:]]+'
  local space='[[:blank:]]+' end='([[:blank:]]+|$)'
  # Match HOME literally. Never expand it on the operator's machine.
  local path='(~/|[$]HOME/|[$][{]HOME[}]/)?[[:alnum:]_./+-]+'
  local arg opt safe flags port quoted
  quoted="$path( +[[:alnum:]_./+-]+)*"
  arg="($path|\"$quoted\"|'$quoted')"
  opt="(IdentityFile=$arg|\"IdentityFile[= ]$quoted\"|'IdentityFile[= ]$quoted')"
  if ! [[ "$rest" =~ $start ]]; then printf '%s' "$rest"; return; fi
  prefix=${BASH_REMATCH[0]}
  case "${BASH_REMATCH[2]}" in
    ssh) flags='46qvTn'; port=p ;;
    scp) flags='46qvrp'; port=P ;;
  esac
  safe="^(-[$flags]+|-${port}[[:blank:]]*[0-9]+|-o[[:blank:]]*[[:alnum:]]+=[[:alnum:]._-]+)$space"
  rest=${rest#"$prefix"}
  # Stop at the first positional operand or unknown option. In particular,
  # neither a remote command nor an SCP source may supply a local -i.
  local identity="^(-[$flags]*i[[:blank:]]*$arg|-o[[:blank:]]*$opt)$end"
  local operand="^(-[$flags]*i|-o[[:blank:]]*IdentityFile[= ])[[:blank:]]*(.+)$"
  while [ -n "$rest" ]; do
    if [[ "$rest" =~ $identity ]]; then
      word=${BASH_REMATCH[0]}
      value=${BASH_REMATCH[1]}
      value=${value//\"/}
      value=${value//\'/}
      [[ "$value" =~ $operand ]] || break
      value=${BASH_REMATCH[2]}
      case "/$value" in
        */../*|*/..|*/.ssh/*/*|*/.ssh/.|*/.ssh/) break ;;
        */.aws/*|*/.gnupg/*|*/.cloudflared/*|*/.config/cloudflared/*|*/.config/gh/*|*/.codex/*|*/Library/Keychains/*) break ;;
        */.ssh/*|*.pem|*.key|*/id_rsa|*/id_ed25519) ;;
        *) break ;;
      esac
      prefix="${prefix}IDENTITY "
    elif [[ "$rest" =~ $safe ]]; then
      word=${BASH_REMATCH[0]}
      prefix="$prefix$word"
    else
      break
    fi
    rest=${rest#"$word"}
  done
  printf '%s%s' "$prefix" "$rest"
}

case "$TOOL" in
  Read|Edit)
    FP=$(printf '%s' "$INPUT" | jq -r '.tool_input.file_path // .tool_input.path // empty' 2>/dev/null) || exit 0
    [ -z "$FP" ] && exit 0
    if is_secret "$FP"; then
      log_block "$TOOL" "secret-file path"
      jq -cn --arg t "$TOOL" \
        '{decision:"block",reason:("secrets-guard: "+$t+" targets a secret file. Reading credentials or keys is blocked. If this file is not a secret, rename it or add it to ALLOW_GLOBS in hooks/secrets-guard.sh.")}'
      exit 2
    fi
    ;;
  Bash)
    CMD=$(printf '%s' "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null) || exit 0
    [ -z "$CMD" ] && exit 0
    if ! CMD=$(ssh_guard_view "$CMD"); then
      log_block "Bash" "identity check failed"
      jq -cn '{decision:"block",reason:"secrets-guard: could not inspect the command."}'
      exit 2
    fi
    # Check the remaining operands, including copies, key extraction and stdin.
    if grep -qE '\b(cat|less|more|head|tail|xxd|strings|od|tac|nl|base64|bat|hexdump|rtk[[:blank:]]+read|cp|scp|ssh-keygen)\b|^[[:blank:]]*(/usr/bin/)?ssh[[:blank:]]|<' <<<"$CMD" \
       && grep -qE '(\.ssh\b|id_rsa|id_ed25519|\.aws/credentials|\.gnupg/|\.git-credentials|\.pem\b|\.key\b|\.p12\b|\.kube/config|\.npmrc|\.codex/auth\.json)' <<<"$CMD"; then
      log_block "Bash" "secret-read command"
      jq -cn '{decision:"block",reason:"secrets-guard: this command appears to read a secret file (ssh key / aws creds / .pem). Blocked. Read the value from an env var or a secrets manager instead."}'
      exit 2
    fi
    # Runtime adapters also check individual file operands as Read requests.
    # Reuse the exact view above so option parsing never differs by runtime.
    if [ "${1:-}" = --check-paths ]; then
      CD_BASE=$(printf '%s\n' "$CMD" | sed -nE 's/(^|.*[;&|][[:space:]]*)cd[[:space:]]+([^;&|[:space:]]+).*/\2/p' | head -1)
      while IFS= read -r candidate; do
        [ -n "$candidate" ] || continue
        case "$candidate" in cd|cat|less|more|head|tail|xxd|strings|od|tac|nl|base64|cp|\&\&|\|\||\||';'|-*) continue ;; esac
        if [ -n "$CD_BASE" ]; then
          case "$candidate" in /*|\~/*|"\$HOME/"*|"\${HOME}/"*) ;; *) candidate="$CD_BASE/$candidate" ;; esac
        else
          case "$candidate" in */*|.*) ;; *) continue ;; esac
        fi
        if is_secret "$candidate"; then
          log_block "Read" "secret-file path"
          jq -cn '{decision:"block",reason:"secrets-guard: this command targets a secret file."}'
          exit 2
        fi
      done < <(printf '%s\n' "$CMD" | tr '[:space:]' '\n' | tr -d '"'"'"'`' | sed -E 's/^[()<>{},;]+//; s/[()<>{},;]+$//')
    fi
    ;;
esac

exit 0
