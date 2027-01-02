#!/usr/bin/env bash
# shellcheck disable=SC2034  # shared variables are used by sourcing sub-suites
# lanes-data-stub.sh -- shared harness and fixtures for tests/test-lanes-data-*.sh.
# Sourced by each split sub-suite after setting KIT_DIR.

GL="$KIT_DIR/lib/gate/gate-ledger.sh"
LC="$KIT_DIR/lib/classify/lane-classify.sh"
GP="$KIT_DIR/lib/gate/gate-policy.sh"
HOOK="$KIT_DIR/hooks/ship-gate.sh"
BASELINE="$KIT_DIR/docs/verification/lanes-as-data/baseline.txt"
LANES="tiny small normal full bug backfill"

FAILS=0
TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1; TMPS=("$TMPROOT")
_mk() { local d; d="$(mktemp -d "$TMPROOT/kit.XXXXXX")" || return 1; printf '%s' "$d"; }
cleanup() { local d; for d in "${TMPS[@]:-}"; do [ -n "$d" ] && rm -rf "$d" 2>/dev/null; done; }
trap cleanup EXIT
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1: $2"; FAILS=$((FAILS+1)); }

# Every gate-ledger call in this file runs on a temp log dir with no operator overlay.
LOGD=""
new_log() { LOGD="$(_mk)/logs"; mkdir -p "$LOGD/runs"; }
gl() { env DWARVES_KIT_LOG_DIR="$LOGD" KIT_CONFIG_OPERATOR="${GL_OPERATOR:-/nonexistent}" bash "$GL" "$@"; }

lcx() { env KIT_CONFIG_OPERATOR=/nonexistent DWARVES_KIT_LOG_DIR="${LOGD:-/nonexistent}" bash "$LC" "$@"; }
ROOT=""
_git() { git -C "$ROOT" -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
# _commit <message>: commit everything staged, quietly.
_commit() { _git add -A -f >/dev/null 2>&1; _git commit -q -m "$1" >/dev/null 2>&1; }
# _cp_fast <src> <dst>: clonefile/reflink copy where the filesystem supports it, else cp -R.
_cp_fast() { cp -Rc "$1" "$2" 2>/dev/null || cp -R --reflink=auto "$1" "$2" 2>/dev/null || cp -R "$1" "$2"; }
# mkrepo builds each fixture once as a template keyed on the args (same convention as land_cached
# in tests/lib/wrap-stub.sh) and later calls clone it; the repo state a caller sees is identical.
_MK_T=
mkrepo() {   # mkrepo [true|false] [branch]: the lane_gates value committed on the default branch (default true), and its name (default main)
  [ -n "$_MK_T" ] || _MK_T="$(_mk)"
  local tpl
  tpl="$_MK_T/mk$(printf '%s\0' "${1:-true}" "${2:-main}" | cksum | cut -d' ' -f1)"
  if [ ! -d "$tpl" ]; then _mk_build "$tpl.wip" "${1:-true}" "${2:-main}" && mv "$tpl.wip" "$tpl"; fi
  ROOT="$(_mk)/r"; _cp_fast "$tpl" "$ROOT"
}
_mk_build() {  # _mk_build <dir> <lane_gates> <branch>
  git init -q -b "$3" "$1" >/dev/null 2>&1
  git -C "$1" config user.email t@users.noreply.github.com; git -C "$1" config user.name t
  mkdir -p "$1/docs/verification" "$1/docs/specs"
  echo m > "$1/docs/verification/README.md"
  printf '[gate]\nlane_gates = %s\n' "$2" > "$1/.kit.toml"
  echo hi > "$1/README.md"
  local save="${ROOT:-}"; ROOT="$1"; _commit "chore: init"; _git checkout -q -b feat/x >/dev/null 2>&1; ROOT="$save"
}
# addfile <path> <content>: add one file and commit it on the branch.
addfile() {
  mkdir -p "$(dirname "$ROOT/$1")"; printf '%s\n' "$2" > "$ROOT/$1"
  _commit "chore: add file"
}
floor_out() { lcx floor "$ROOT" main 2>/dev/null; }
# mkrepo_keep_config: reset feat/x to main (which carries the kit's own config) between probes.
mkrepo_keep_config() { _git checkout -q -f main >/dev/null 2>&1; _git branch -q -D feat/x >/dev/null 2>&1; _git checkout -q -b feat/x >/dev/null 2>&1; }
_now() { python3 -c 'import time;print(time.time())'; }

# commit_kit_toml <content>: write .kit.toml (always keeps the lane_gates switch on) and commit it.
commit_kit_toml() { printf '[gate]\nlane_gates = true\n%s\n' "$1" > "$ROOT/.kit.toml"; _commit "chore: kit config"; }
plan_phases() { KIT_PROJECT_ROOT="$ROOT" gl plan "$1" 2>/dev/null | awk '{print $2}' | tr '\n' ' '; }

# ship_fixture <migration|none|dataloss|doc|clean> <spec-lane|none>: repo on feat/x, slug x, ledger in $LOGD.
ship_fixture() {
  local what="$1" lane="$2"
  mkrepo; new_log
  [ "$lane" = none ] || { printf 'Lane: %s\n' "$lane" > "$ROOT/docs/specs/SPEC-001-x.md"; }
  case "$what" in
    migration) mkdir -p "$ROOT/db/migrations"; echo "create table users (id int);" > "$ROOT/db/migrations/0001_users.sql" ;;
    dataloss)  mkdir -p "$ROOT/app"; echo 'DROP TABLE users;' > "$ROOT/app/db.py" ;;
    doc)       echo 'DROP TABLE users;' > "$ROOT/docs/notes.md" ;;
    truncate)  mkdir -p "$ROOT/app"; printf '# truncate long names\nname.truncate(20)\n' > "$ROOT/app/fmt.py" ;;
    clean)     mkdir -p "$ROOT/src"; echo "x = 1" > "$ROOT/src/app.py" ;;
  esac
  _commit "chore: change"
}
# record_gates <phase>...: write `ran` lines for rid x. The first call for a phase list goes through the
# real writer (`gl record`) into a template ledger; later calls append that template's lines to the case's
# ledger. A case's gate-ledger forks (one per phase, ~130 across the suite) become one per distinct list.
_RG_TPL=""
record_gates() {
  local key="$*" tpl p keep="$LOGD"
  [ -n "$_RG_TPL" ] || _RG_TPL="$(_mk)"
  tpl="$_RG_TPL/${key// /_}"
  if [ ! -f "$tpl/runs/x.log" ]; then
    mkdir -p "$tpl/runs"; LOGD="$tpl"
    for p in "$@"; do gl record x "$p" ran "fixture $p" >/dev/null 2>&1; done
    LOGD="$keep"
  fi
  mkdir -p "$LOGD/runs"; cat "$tpl/runs/x.log" >> "$LOGD/runs/x.log"
}
# run_hook: pushes feat/x through the real hook in the fixture; sets HOOK_RC, HOOK_ERR (stderr) and HOOK_OUT (stdout).
# HOOK_CMD overrides the command, HOOK_CWD the directory the hook is invoked from.
run_hook() {
  HOOK_RC=0
  local cmd="${HOOK_CMD:-git push -u origin feat/x}" cwd="${HOOK_CWD:-$ROOT}" payload
  payload="$(jq -cn --arg c "$cmd" --arg d "$cwd" '{tool_input:{command:$c},cwd:$d}')"
  local of; of="$(_mk)/hook-out"
  HOOK_ERR="$( cd "$cwd" && printf '%s' "$payload" \
    | env CLAUDE_PLUGIN_ROOT="$KIT_DIR" DWARVES_KIT_LOG_DIR="$LOGD" KIT_CONFIG_OPERATOR="${HOOK_OPERATOR:-/nonexistent}" KIT_CONFIG_ROOT="$KIT_DIR" \
      bash "$HOOK" 2>&1 >"$of" )" || HOOK_RC=$?
  HOOK_OUT="$(cat "$of" 2>/dev/null)"
}
NORMAL_GATES="spec validate build review ship"

run_case() {
  local fn="case_${1//-/_}"
  if declare -F "$fn" >/dev/null; then "$fn"; else fail "$1" "no such case"; fi
}
