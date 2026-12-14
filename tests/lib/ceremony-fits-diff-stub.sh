#!/usr/bin/env bash
# shellcheck disable=SC2034  # shared variables are used by sourcing sub-suites
# ceremony-fits-diff-stub.sh -- shared harness and repo fixtures for tests/test-ceremony-fits-diff-*.sh.
# Sourced by each split sub-suite after setting KIT.

PL="${PROOF_LEDGER_LIB:-$KIT/lib/gate/proof-ledger.sh}"
LC="${LANE_CLASSIFY_LIB:-$KIT/lib/classify/lane-classify.sh}"
SR="${SHIP_RULES_LIB:-$KIT/lib/gate/ship-rules.sh}"

FAILS=0; TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1; TMPS=("$TMPROOT")
_mk() { local d; d="$(mktemp -d "$TMPROOT/kit.XXXXXX")" || return 1; printf '%s' "$d"; }
cleanup() { local d; for d in "${TMPS[@]:-}"; do [ -n "$d" ] && rm -rf "$d" 2>/dev/null; done; }
trap cleanup EXIT
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1: $2"; FAILS=$((FAILS+1)); }

ROOT=""
_git() { git -C "$ROOT" -c commit.gpgsign=false -c core.hooksPath=/dev/null -c core.autocrlf=false "$@"; }
_commit() { _git add -A -f >/dev/null 2>&1; _git commit -q -m "${1:-chore: change}" >/dev/null 2>&1; }
put() { mkdir -p "$(dirname "$ROOT/$1")"; printf '%s\n' "$2" > "$ROOT/$1"; }
# _cp_fast <src> <dst>: clonefile/reflink copy where the filesystem supports it, else cp -R.
_cp_fast() { cp -Rc "$1" "$2" 2>/dev/null || cp -R --reflink=auto "$1" "$2" 2>/dev/null || cp -R "$1" "$2"; }

# mkrepo: main with a committed .kit.toml (lane_gates on), then `base <path> <content>` files, then `branch`.
# Every mkrepo call produces the same shape, so the first call builds it once as a template and
# later calls clone it; the repo state a caller sees is identical either way.
_MK_TPL=
mkrepo() {
  local d; d="$(_mk)"; ROOT="$d/r"
  if [ -z "$_MK_TPL" ]; then
    _MK_TPL="$d/t"
    git init -q -b main "$_MK_TPL" >/dev/null 2>&1
    git -C "$_MK_TPL" config user.email t@users.noreply.github.com; git -C "$_MK_TPL" config user.name t
    printf '[gate]\nlane_gates = true\n' > "$_MK_TPL/.kit.toml"
    echo hi > "$_MK_TPL/README.md"
  fi
  _cp_fast "$_MK_TPL" "$ROOT"
}
base() { put "$1" "$2"; }
branch() { _commit "chore: base"; _git checkout -q -b feat/x >/dev/null 2>&1; }
# KIT_CONFIG_OPERATOR=/nonexistent: no operator overlay is read.
lcx() { env KIT_CONFIG_OPERATOR=/nonexistent bash "$LC" "$@"; }
floor_out() { lcx floor "$ROOT" main 2>/dev/null; }
cls() { env KIT_CONFIG_OPERATOR=/nonexistent bash "$PL" classify "$ROOT" "$(git -C "$ROOT" rev-parse main)"; }

HTML_JS='<!doctype html><script>document.title = "drawing"; fetch("/x")</script><svg><rect/></svg>'
PYBASE=$'import os\n\ndef login(user):\n    return check(user)\n# end'
SHBASE=$'#!/bin/bash\nset -e\nrun_migration\n# end'

expect() {  # expect <name> <hit|miss> [<path-that-must-be-named>]
  local name="$1" want="$2" path="${3:-}" out; out="$(floor_out)"
  if [ "$want" = hit ]; then
    case "$out" in "full "*"${path:+: $path}") pass "$name" ;; *) fail "$name" "wanted a hit${path:+ on $path}, got '$out'" ;; esac
  else
    [ -z "$out" ] && pass "$name" || fail "$name" "wanted no hit, got '$out'"
  fi
}

WF_OK=$'name: lint\non:\n  pull_request:\n    paths:\n      - src/**\npermissions:\n  contents: read\njobs:\n  lint:\n    name: lint check\n    runs-on: self-hosted\n    steps:\n      - name: build\n        run: make lint'
WF_BASE=$'name: ci\non:\n  push:\n    branches:\n      - main\npermissions:\n  contents: read\njobs:\n  build:\n    name: test (${{ matrix.os }})\n    runs-on: self-hosted\n    steps:\n      - run: make test'
HOOKB=$'#!/bin/bash\n\n# guard one\n# guard two\nif [ "$1" = push ]; then exit 2; fi\nexit 0\n# end'
WFP=.github/workflows/new.yml
SHA40=0123456789abcdef0123456789abcdef01234567

# wfrepo [noorigin]: a repo with the fixture committed on main, origin/main at that commit, feat/x checked out.
# wfrepo clones a cached template keyed on the fixture knobs (same state as building it fresh;
# the cksum tag follows the land_cached convention in tests/lib/wrap-stub.sh). The copy's origin
# URL still names the template dir, so it is repointed at the copy itself.
_WFT=
wfrepo() {
  local tag tpl d
  tag="wf$(printf '%s\0' "${WFR_EXTRA:-}" "${WF_BASE_X:-}" "${WFR_FILES:-}" "${1:-}" | cksum | cut -d' ' -f1)"
  [ -n "$_WFT" ] || _WFT="$(_mk)"
  tpl="$_WFT/$tag"
  if [ ! -d "$tpl" ]; then _wf_build "$tpl.wip" "${1:-}" && mv "$tpl.wip" "$tpl"; fi
  d="$(_mk)"; ROOT="$d/r"; _cp_fast "$tpl" "$ROOT"
  [ "${1:-}" = noorigin ] || _git remote set-url origin "$ROOT" >/dev/null 2>&1
}
_wf_build() {  # _wf_build <dir> [noorigin]: the wfrepo fixture built at <dir>
  local t="$1" f
  git init -q -b main "$t" >/dev/null 2>&1
  git -C "$t" config user.email t@users.noreply.github.com; git -C "$t" config user.name t
  printf '[gate]\nlane_gates = true\n\n[lanes]\nextra_hard_paths = "%s"\n' "${WFR_EXTRA:-^hooks/|^lib/gate/}" > "$t/.kit.toml"
  echo hi > "$t/README.md"
  ROOT="$t"
  base .github/workflows/ci.yml "${WF_BASE_X:-$WF_BASE}"; base hooks/guard.sh "$HOOKB"
  for f in ${WFR_FILES:-}; do base "$f" "$SHBASE"; done
  branch
  if [ "${2:-}" != noorigin ]; then
    _git remote add origin "$t" >/dev/null 2>&1; _git fetch -q origin >/dev/null 2>&1; _git remote set-head origin main >/dev/null 2>&1
  fi
}
BAD=""
chk() {  # chk <sized|full> <label> <floor output>
  case "$1" in
    sized) [ -z "$3" ] || BAD="$BAD [$2 => '$3']" ;;
    full) case "$3" in "full "*) ;; *) BAD="$BAD [$2 => '$3']" ;; esac ;;
  esac
}
try() {  # try <sized|full> <label> <path> <content>: add one file on top of the fixture
  wfrepo; put "$3" "$4"; _commit "ci: add"; chk "$1" "$2" "$(floor_out)"
}
tryx() {  # tryx <sized|full> <label> <snippet>: any change, run with the repo root as cwd
  wfrepo; ( cd "$ROOT" && eval "$3" ); _commit "ci: change"; chk "$1" "$2" "$(floor_out)"
}
done_case() { [ -z "$BAD" ] && pass "$1" || fail "$1" "$BAD"; BAD=""; }
wf_sub() {  # wf_sub <from> <to>: WF_OK with the first occurrence of <from> replaced (quoted pattern, no & expansion)
  local s="$WF_OK" from="$1" to="$2"
  case "$s" in
    *"$from"*) printf '%s%s%s' "${s%%"$from"*}" "$to" "${s#*"$from"}" ;;
    *) printf '%s' "$s"; echo "wf_sub: pattern not found: $from" >&2 ;;
  esac
}
basetry() {  # basetry <sized|full> <label> <base ci.yml text> [<new workflow text>]
  WF_BASE_X="$3" try "$1" "$2" "$WFP" "${4:-$WF_OK}"
}
wf_base_sub() {  # wf_base_sub <from> <to>: WF_BASE with the first occurrence replaced
  local s="$WF_BASE" from="$1" to="$2"
  case "$s" in *"$from"*) printf '%s%s%s' "${s%%"$from"*}" "$to" "${s#*"$from"}" ;; *) printf '%s' "$s"; echo "wf_base_sub: not found: $from" >&2 ;; esac
}

# Each finding's checks carry a `# chk:<id>` tag. A copy of the libs with one id switched off (bad( becomes a
# no-op, `return 1` becomes `true`) must turn that finding's rows RED; the real libs keep them green.
mut_libs() {  # mut_libs <id> <extra-sed-expr-lane-classify|-> <extra-sed-expr-ship-rules|->; prints the copy dir
  local d id="$1" re
  d="$(_mk)"; _cp_fast "$KIT/lib" "$d/lib"; cp "$KIT/defaults/kit.toml" "$d/kit.toml" 2>/dev/null
  re="# chk:([A-Za-z0-9]+ )*$id( [A-Za-z0-9]+)*\$"
  sed -E -e "/$re/s/(bad|unsafe)\\(/ign(/g" -e "/$re/s/return 1/true/g" "$KIT/lib/classify/lane-classify.sh" > "$d/lib/classify/lane-classify.sh"
  [ "${2:--}" = - ] || { sed -E -e "$2" "$d/lib/classify/lane-classify.sh" > "$d/lc.tmp" && mv "$d/lc.tmp" "$d/lib/classify/lane-classify.sh"; }
  [ "${3:--}" = - ] || { sed -E -e "$3" "$KIT/lib/gate/ship-rules.sh" > "$d/lib/gate/ship-rules.sh"; }
  printf '%s' "$d"
}
mut_red() {  # mut_red <id> <label> <lc-sed|-> <sr-sed|-> <case>...: the cases must report FAIL on the mutated libs
  local id="$1" label="$2" lcs="$3" srs="$4" d out; shift 4
  d="$(mut_libs "$id" "$lcs" "$srs")"
  if cmp -s "$d/lib/classify/lane-classify.sh" "$KIT/lib/classify/lane-classify.sh" && cmp -s "$d/lib/gate/ship-rules.sh" "$KIT/lib/gate/ship-rules.sh"; then
    BAD="$BAD [$label: the mutation changed nothing]"; return
  fi
  out="$(LANE_CLASSIFY_LIB="$d/lib/classify/lane-classify.sh" SHIP_RULES_LIB="$d/lib/gate/ship-rules.sh" bash "$KIT/tests/test-ceremony-fits-diff.sh" "$@" 2>&1)"
  [ -z "${MUT_SHOW:-}" ] || printf 'MUT %s: %s\n' "$id" "$(printf '%s\n' "$out" | grep '^FAIL ' | cut -c1-260)"
  printf '%s\n' "$out" | grep '^FAIL ' | grep -q -- "${WANT:-}" || BAD="$BAD [$label: rows stayed green with the checks off]"
}

run_case() {
  local fn="case_${1//-/_}"
  if declare -F "$fn" >/dev/null; then "$fn"; else fail "$1" "no such case"; fi
}
