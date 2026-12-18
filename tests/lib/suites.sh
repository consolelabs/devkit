#!/usr/bin/env bash
# suites.sh -- the one definition of "a suite". Sourced by tests/run-all.sh and bin/test-affected,
# so the two collect the same files. Run from the repo root.
#
#   source tests/lib/suites.sh
#   suite_list          every suite path, repo-relative, one per line: tests/test-*.sh first, then
#                       the module suites (test-*.sh and smoke.sh directly under lib/<m>/tests/ or
#                       lib/<m>/<sub>/tests/). Fixtures and tests/lib helpers are not suites.
#   is_suite <path>     0 when the path has a suite's shape (the file need not exist)
#   suite_id <path>     the name a suite goes by in reports, bin/test-affected.timeouts and the
#                       timing history: tests/test-x.sh -> test-x, lib/stats/tests/test-x.sh ->
#                       lib-stats-test-x (a bare basename would collide: two suites are named
#                       test-docs-wiring)
#   suite_path <id>     the inverse; prints the path, exit 1 when no suite has that id
#   suite_owner <path>  the module a module suite belongs to (lib/stats, lib/session for
#                       lib/session/audit/tests/smoke.sh); empty for tests/ suites
#   suite_tag <tag> <path>  the value of the suite's `# <tag>:` header line; exit 1 when it has none
#   suites_tagged <tag>     the suite paths read on stdin whose header carries `# <tag>:`
#   suite_scan_re <path>    one ERE for the paths the suite's `# scans:` line names; exit 1 without one
#   suite_scope_re <path>   the same, or `.` (every path) for an `# always:` suite without `# scans:`
#
# Header tags count only in the header: the comment block under the shebang, up to the first line
# that is not a comment. A `# always:` line inside a heredoc fixture further down is the suite's
# test data, not its own tag.
#
# `# scans: <glob>...` names the files a suite reads by glob or scan, which no reference scan sees.
# A glob is repo-relative; `*` matches across `/`, `?` matches one character but `/`, and a trailing
# `/` means everything under that directory. Over-listing only costs reruns; a file the suite reads
# and the line misses can serve a stale cache hit (CI never uses the cache).

suite_list() {
  local f
  for f in tests/test-*.sh lib/*/tests/test-*.sh lib/*/tests/smoke.sh \
           lib/*/*/tests/test-*.sh lib/*/*/tests/smoke.sh; do
    [ -f "$f" ] && printf '%s\n' "$f"
  done
  return 0
}

is_suite() {
  local d="${1%/*}" b="${1##*/}" n
  case "$b" in test-*.sh|smoke.sh) ;; *) return 1 ;; esac
  case "$d" in
    tests) [ "$b" != smoke.sh ]; return ;;
    lib/*/tests)
      n="${d#lib/}"; n="${n%/tests}"
      case "$n" in */*/*) return 1 ;; esac
      return 0 ;;
  esac
  return 1
}

suite_id() {
  local p="${1%.sh}"
  case "$p" in
    tests/*) printf '%s\n' "${p#tests/}" ;;
    *) p="${p/\/tests\///}"; printf '%s\n' "${p//\//-}" ;;
  esac
}

suite_path() {
  local s
  for s in $(suite_list); do
    if [ "$(suite_id "$s")" = "$1" ]; then printf '%s\n' "$s"; return 0; fi
  done
  return 1
}

suite_owner() {
  local m
  case "$1" in lib/*/tests/*) m="${1#lib/}"; printf 'lib/%s\n' "${m%%/*}" ;; esac
  return 0
}

suite_tag() {
  awk -v t="# $1:" '
    FNR == 1 && /^#!/ { next }
    !/^#/ { exit }
    index($0, t) == 1 { v = substr($0, length(t) + 1); sub(/^[ \t]+/, "", v); print v; found = 1; exit }
    END { exit !found }' "$2" 2>/dev/null
}

suites_tagged() {
  xargs awk -v t="# $1:" '
    FNR == 1 { done = 0; if (/^#!/) next }
    done { next }
    !/^#/ { done = 1; next }
    index($0, t) == 1 { print FILENAME; done = 1 }' 2>/dev/null
}

suite_scan_re() { _suite_header_re "$1" 0; }

suite_scope_re() { _suite_header_re "$1" 1; }

# _suite_header_re <path> <always>: one awk over the header. Prints the `# scans:` ERE; with <always>
# 1 and no `# scans:` line, prints `.` (every path) for an `# always:` suite. Exit 1 when it prints
# nothing.
_suite_header_re() {
  awk -v always="$2" '
    FNR == 1 && /^#!/ { next }
    !/^#/ { exit }
    index($0, "# scans:") == 1 { globs = substr($0, 9); if (globs ~ /[^ \t]/) exit }
    index($0, "# always:") == 1 { a = 1 }
    END {
      n = split(globs, g, /[ \t]+/); re = ""
      for (i = 1; i <= n; i++) {
        if (g[i] == "") continue
        r = ""
        for (j = 1; j <= length(g[i]); j++) {
          c = substr(g[i], j, 1)
          if (c == "*") r = r ".*"
          else if (c == "?") r = r "[^/]"
          else if (index(".+()^$|{}[]\\", c)) r = r "\\" c
          else r = r c
        }
        if (substr(g[i], length(g[i]), 1) == "/") r = r ".*"
        re = re (re == "" ? "" : "|") "^" r "$"
      }
      if (re != "") { print re; exit 0 }
      if (always && a) { print "."; exit 0 }
      exit 1
    }' "$1" 2>/dev/null
}
