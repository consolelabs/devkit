#!/usr/bin/env bash
# suite-tmp.sh -- one private scratch dir per suite, removed when the suite ends.
# Sourced by tests/run-all.sh and bin/test-affected, so both runners keep the host temp dir clean.
#
#   source tests/lib/suite-tmp.sh
#   suite_tmp_begin <parent> <name>   make <parent>/t.XXXXXX, export TMPDIR to it, put the mktemp shim first on PATH
#   ... run the suite ...
#   suite_tmp_end <name>              note what the suite left behind, then remove the dir
#
# Why: a suite that makes a temp dir and forgets to remove it used to leave it in the per-user temp
# dir for good (31,000 dirs and 34 GB on one host, with fseventsd busy indexing them). With a private
# TMPDIR the leftovers die with the suite, and RUN_ALL_LEAK_LOG=<file> records which suite left what,
# so the leak can be fixed at its source (the suite or the script it runs).
#
# The shim: macOS `mktemp` with no template (or `-t prefix`) ignores $TMPDIR and uses the per-user
# temp dir. The shim, on Darwin only, adds the $TMPDIR template so those calls land in the scratch dir
# too. The parent dir is removed by the runner's own EXIT trap, which also covers an interrupted run.
# Bash 3.2 safe.

suite_tmp_begin() {
  local parent="$1" name="$2" shim
  SUITE_TMP="$(mktemp -d "$parent/t.XXXXXX")" || SUITE_TMP=""
  [ -n "$SUITE_TMP" ] || return 0   # no scratch dir: the suite runs on the host TMPDIR, as before
  # The physical path: a suite that compares a path it printed with one it resolved (/var is a link to
  # /private/var on macOS, and a TMPDIR that ends in a slash gives //) must see the same string.
  SUITE_TMP="$(cd "$SUITE_TMP" && pwd -P)" || SUITE_TMP=""
  [ -n "$SUITE_TMP" ] || return 0
  export TMPDIR="$SUITE_TMP"
  if [ "$(uname -s)" = "Darwin" ] && [ -x /usr/bin/mktemp ]; then
    shim="$parent/shim"
    if [ ! -x "$shim/mktemp" ]; then
      mkdir -p "$shim"
      cat >"$shim/mktemp.$$" <<'SHIM'
#!/bin/sh
# Suite shim: honour $TMPDIR for a bare mktemp and for `mktemp -t prefix` (BSD ignores it).
want_prefix=""; has_template=0; prev=""
for a in "$@"; do
  case "$prev" in -t) want_prefix="$a"; prev=""; continue ;; esac
  case "$a" in
    -t) prev="-t" ;;
    -p|--tmpdir*) has_template=1 ;;
    -*) ;;
    *) has_template=1 ;;
  esac
done
if [ -n "$want_prefix" ]; then
  keep=""
  skip=0
  for a in "$@"; do
    if [ "$skip" = 1 ]; then skip=0; continue; fi
    if [ "$a" = "-t" ]; then skip=1; continue; fi
    keep="$keep $a"
  done
  # shellcheck disable=SC2086 # reason: the kept options are split on purpose, one word per option
  exec /usr/bin/mktemp $keep "${TMPDIR:-/tmp}/$want_prefix.XXXXXXXXXX"
fi
if [ "$has_template" = 0 ]; then
  exec /usr/bin/mktemp "$@" "${TMPDIR:-/tmp}/tmp.XXXXXXXXXX"
fi
exec /usr/bin/mktemp "$@"
SHIM
      chmod +x "$shim/mktemp.$$"
      mv -f "$shim/mktemp.$$" "$shim/mktemp"
    fi
    PATH="$shim:$PATH"; export PATH
  fi
  : "$name"
}

suite_tmp_end() {
  local name="$1" left
  [ -n "${SUITE_TMP:-}" ] && [ -d "$SUITE_TMP" ] || return 0
  if [ -n "${RUN_ALL_LEAK_LOG:-}" ]; then
    left="$(ls -A "$SUITE_TMP" 2>/dev/null | wc -l | tr -d ' ')"
    [ "$left" -gt 0 ] && printf '%s\t%s\t%s\n' "$name" "$left" "$(ls -A "$SUITE_TMP" 2>/dev/null | sed 's/\.[A-Za-z0-9]\{6,\}$//' | sort | uniq -c | sort -rn | awk '{printf "%s%s*%s", (NR>1?",":""), $2, $1}')" >>"$RUN_ALL_LEAK_LOG"
  fi
  rm -rf "$SUITE_TMP"
  SUITE_TMP=""
}
