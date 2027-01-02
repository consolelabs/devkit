#!/bin/bash
# anchor-root.sh -- cd to the repo (or worktree) root, then run the given hook command, unless the hook's module is off.
# Claude Code: anchor-root.sh <hook-path> [args...]
# Other runtimes: anchor-root.sh --runtime <codex|agy|devin> --event <PreToolUse|Stop> <hook-path>

# The module answer is cached (lib/config/hook-module-cache.sh), keyed on the mtimes of every config
# file the lookup reads, so an edit flips it at once. A valid hit costs no fork.
_spine() {
  case "${1##*/}" in
  safety-gate.sh|secrets-guard.sh|ship-gate.sh|commit-format.sh|anti-rationalization.sh) ;;
  *) return 1 ;;
  esac
}

# A hook manifest installed before a hook was removed still names it. Skip it instead of failing
# closed, which would deny every tool call until the manifest is installed again.
_retired() {
  case "${1##*/}" in
  auto-format.sh|citation-guard.sh|codebase-index.sh|output-offload.sh|prose-rag.sh|slop-cleaner.sh|spec-drift-guard.sh|tool-policy-guard.sh) [ ! -e "$1" ] ;;
  *) return 1 ;;
  esac
}

_module_hit() { # sets _hm_res (on|off) on a valid cache hit; no fork
  local hm="${2:-${0%/*}/../lib/config/hook-module.sh}"
  _spine "$1" && return 1
  [ -f "${hm%/*}/hook-module-cache.sh" ] || return 1
  # shellcheck source=../lib/config/hook-module-cache.sh
  . "${hm%/*}/hook-module-cache.sh"
  _hm_cache_init "${1##*/}" "$hm" "${_inv:-$PWD}"
  _hm_cache_hit
}

_module_off() {
  _spine "$1" && return 1
  # shellcheck disable=SC2154 # _hm_res is set by _hm_cache_hit
  if _module_hit "$@"; then [ "$_hm_res" = off ]; return; fi
  bash "${2:-${0%/*}/../lib/config/hook-module.sh}" off "${1##*/}" "${_inv:-$PWD}" 2>/dev/null
}

if [ "${1:-}" = --runtime ]; then
  RT="${2:-}"; EV_FLAG="${3:-}"; EV="${4:-}"; GUARD="${5:-}"; ARGC=$#
  GBASE="${GUARD##*/}"; GNAME="${GBASE%.sh}"; LOG_FILE="${TMPDIR:-/tmp}/devkit-entry.log"
  case "$GNAME" in batch-debt-warn) IS_NOTE=1 ;; *) IS_NOTE=0 ;; esac

  _redact() { printf '%s' "$1" | sed -E 's/(ghp_|sk-|xox[a-z]-)[A-Za-z0-9_-]{8,}/\1[redacted]/g; s/AKIA[A-Z0-9]{16}/AKIA[redacted]/g; s/[A-Fa-f0-9]{32,}/[redacted]/g'; }
  _emit_deny() {
    local r; r="$(_redact "$1")"
    case "$RT:$EV" in
      agy:Stop)   jq -cn --arg r "$r" '{decision:"continue",reason:$r}'; exit 0 ;;
      agy:*)      jq -cn --arg r "$r" '{decision:"deny",reason:$r}'; exit 0 ;;
      devin:Stop) jq -cn --arg r "$r" '{decision:"block",reason:$r}'; exit 0 ;;
      *)          printf '%s\n' "$r" >&2; exit 2 ;;
    esac
  }
  _emit_ask() {
    local r; r="$(_redact "$1")"
    [ "$RT" = agy ] && { jq -cn --arg r "$r" '{decision:"ask",reason:$r}'; exit 0; }
    _emit_deny "confirm by hand: $r"
  }
  _fail_closed() {
    local rc="${1:-1}"
    if [ "$IS_NOTE" = 1 ]; then
      printf '%s\t%s\tfailed-open (exit %s)\n' "$RT" "${GNAME:-entry}" "$rc" >> "$LOG_FILE" 2>/dev/null || true
      exit 0
    fi
    if ! command -v jq >/dev/null 2>&1; then
      case "$RT:$EV" in
        agy:Stop)   printf '{"decision":"continue","reason":"devkit: jq missing"}\n'; exit 0 ;;
        agy:*)      printf '{"decision":"deny","reason":"devkit: jq missing"}\n'; exit 0 ;;
        devin:Stop) printf '{"decision":"block","reason":"devkit: jq missing"}\n'; exit 0 ;;
        *)          printf 'devkit: jq missing\n' >&2; exit 2 ;;
      esac
    fi
    _emit_deny "devkit: ${GNAME:-entry} failed closed (exit $rc)"
  }

  case "$RT" in codex|agy|devin) ;; *) _fail_closed 2 ;; esac
  [ "$EV_FLAG" = --event ] && [ "$ARGC" -eq 5 ] && [ -n "$GUARD" ] || { IS_NOTE=0; _fail_closed 2; }
  case "$EV" in PreToolUse|Stop) ;; *) _fail_closed 2 ;; esac
  command -v jq >/dev/null 2>&1 || _fail_closed 127

  case "$0" in */*) _sd="${0%/*}" ;; *) _sd="." ;; esac
  SCRIPT_DIR="$(cd "$_sd" && pwd)"; KIT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
  case "$GUARD" in /*) ;; *) GUARD="$PWD/$GUARD" ;; esac
  _retired "$GUARD" && exit 0
  [ -f "$GUARD" ] && [ -r "$GUARD" ] || _fail_closed 127

  INPUT="$(cat 2>/dev/null)" || _fail_closed 1
  NORM="$(printf '%s' "$INPUT" | jq -c -f "$SCRIPT_DIR/entry-normalize.jq" --arg runtime "$RT" --arg event "$EV" --arg pwd "$PWD" --arg devin_dir "${DEVIN_PROJECT_DIR:-}" 2>/dev/null)" || _fail_closed 1
  [ -n "$NORM" ] && [ "$(printf '%s\n' "$NORM" | wc -l | tr -d ' ')" -eq 1 ] || _fail_closed 1

  CWD="$(printf '%s' "$NORM" | jq -r '.cwd // empty' 2>/dev/null)"; [ -n "$CWD" ] || CWD="$PWD"
  export DEVKIT_INVOCATION_CWD="$CWD" DWARVES_KIT_INVOCATION_CWD="$CWD" CLAUDE_PLUGIN_ROOT="$KIT_ROOT"
  PROJ_ROOT="$(git -C "$CWD" rev-parse --show-toplevel 2>/dev/null || printf '%s' "$CWD")"
  export CLAUDE_PROJECT_DIR="$PROJ_ROOT"
  cd "$CWD" 2>/dev/null || true
  [ "$GBASE" != "secrets-guard.sh" ] && case "$(pwd -P)/" in "$PROJ_ROOT"/*) cd "$PROJ_ROOT" 2>/dev/null || true ;; esac
  _module_off "$GUARD" "$KIT_ROOT/lib/config/hook-module.sh" && exit 0

  WD="$(mktemp -d "${TMPDIR:-/tmp}/dk-entry.XXXXXX" 2>/dev/null)" || { [ "$EV" = Stop ] && exit 0; _fail_closed 1; } # full disk: as in _run_guard
  trap 'rm -rf "$WD"' EXIT

  _run_guard() {
    local payload="$1" rc=0 gpid wpid reason dec note
    # In a subshell: after a failed write, old bash prints what is left of the input into the answer.
    (printf '%s' "$payload") > "$WD/in" 2>/dev/null || { # a full disk: the guard would judge an empty call
      [ "$EV" = Stop ] && exit 0 # a refused Stop would loop until a person clears the disk
      _fail_closed 1
    }
    bash "$GUARD" "${@:2}" <"$WD/in" >"$WD/out" 2>"$WD/err" &
    gpid=$!
    trap - EXIT # a watchdog killed before it resets its traps would run this one and delete $WD
    (
      t="${DEVKIT_ENTRY_TIMEOUT:-28}"; spid=""
      trap '[ -n "$spid" ] && kill "$spid" 2>/dev/null; exit 0' TERM
      while [ "$t" -gt 0 ]; do
        sleep 1 & spid=$!; wait "$spid" 2>/dev/null || exit 0; spid=""
        kill -0 "$gpid" 2>/dev/null || exit 0
        t=$((t - 1))
      done
      pkill -KILL -P "$gpid" 2>/dev/null || true; kill -KILL "$gpid" 2>/dev/null || true
    ) </dev/null >/dev/null 2>&1 &
    wpid=$!
    trap 'rm -rf "$WD"' EXIT
    wait "$gpid" 2>/dev/null || rc=$?
    kill "$wpid" 2>/dev/null || true; wait "$wpid" 2>/dev/null || true
    if [ "$rc" -eq 2 ]; then
      reason="$(jq -r 'if type == "object" then (.reason // empty) else empty end' "$WD/out" 2>/dev/null || true)"
      [ -n "$reason" ] || reason="$(cat "$WD/err" 2>/dev/null || true)"
      _emit_deny "${reason:-${GNAME} blocked this operation}"
    elif [ "$rc" -ne 0 ]; then
      _fail_closed "$rc"
    fi
    [ -e "$WD/out" ] || _fail_closed 1 # the answer is gone: that is not an allow
    if [ -s "$WD/out" ]; then
      dec="$(jq -r 'if type == "object" then (.hookSpecificOutput.permissionDecision // empty) else empty end' "$WD/out" 2>/dev/null || true)"
      if [ "$dec" = "ask" ]; then
        reason="$(jq -r '.hookSpecificOutput.permissionDecisionReason // .permissionDecisionReason // empty' "$WD/out" 2>/dev/null || true)"
        _emit_ask "${reason:-$GNAME requires confirmation}"
      fi
      note="$(jq -r 'if type == "object" then (.hookSpecificOutput.additionalContext // .additionalContext // .systemMessage // empty) else empty end' "$WD/out" 2>/dev/null || true)"
      [ -n "$note" ] && printf '%s\t%s\t%s\n' "$RT" "$GNAME" "$note" >> "$LOG_FILE" 2>/dev/null || true
    fi
    return 0
  }

  if [ "$EV" = "PreToolUse" ] && [ "$GBASE" = "secrets-guard.sh" ]; then
    TOOL_NAME=$(printf '%s' "$NORM" | jq -r '.tool_name // empty')
    if [ "$TOOL_NAME" = "Bash" ]; then
      _run_guard "$NORM" --check-paths
      exit 0
    fi
    if [ "$TOOL_NAME" = "apply_patch" ]; then
      PATCH=$(printf '%s' "$NORM" | jq -r '.tool_input.command // empty')
      while IFS= read -r candidate; do
        [ -n "$candidate" ] || continue
        PATH_PAYLOAD=$(jq -cn --arg path "$candidate" '{tool_name:"Edit",tool_input:{file_path:$path}}')
        _run_guard "$PATH_PAYLOAD"
      done < <(printf '%s\n' "$PATCH" | tr -d '\r' | sed -nE 's/^\*\*\* ((Add|Update|Delete) File|Move (to|from)): (.*)$/\4/p')
      exit 0
    fi
  fi
  _run_guard "$NORM"
  exit 0
fi

_retired "${1:-}" && exit 0
export DEVKIT_INVOCATION_CWD="$PWD" DWARVES_KIT_INVOCATION_CWD="$PWD"
_inv="$PWD"
# A cached "off" answers before the git fork: the module state is keyed on the invocation dir.
_module_hit "$1" && [ "$_hm_res" = off ] && exit 0
ROOT="$(git rev-parse --show-toplevel 2>/dev/null || printf '%s' "$PWD")"
case "$(pwd -P)/" in "$ROOT"/*) cd "$ROOT" 2>/dev/null || true ;; esac
# Module gate. A plugin install registers every hook (hooks/hooks.json), so the module choice
# is enforced here: lib/config/hook-module.sh looks the hook up in lib/config/modules.tsv and
# exits 0 when its module is off, and this wrapper then skips the hook (exit 0). The spine hooks
# (safety-gate, secrets-guard, ship-gate and the other always-on ones) never pay for the lookup
# and are never skipped; neither is a hook the table does not list. The lookup stays out of
# hooks/ on purpose: no hook names the config files (tests/test-gate-opt-out.sh lints it).
_module_off "$1" && exit 0
# A .sh hook runs under an explicit `bash`, never by its exec bit: a hook that lost the bit
# must still block (exit 2), not exit 126, which Claude Code treats as non-blocking. Every
# wired target is a .sh file (the .py hooks sit behind .sh shims that call python3). exec
# keeps stdin, stdout, stderr, and the exit code untouched.
case "$1" in
  *.sh) exec bash "$@" ;;
  *) exec "$@" ;;
esac
