#!/usr/bin/env bash
# atomic-mkdir.sh -- the one create for a lock directory. Source it, then: atomic_mkdir <dir>
#
# Exit 0 means this process made <dir>, so it owns the lock. mkdir(1) does not promise that: the uutils (Rust)
# mkdir in Ubuntu 26.04 exits 0 for every process that races on one path. perl's mkdir is one mkdir(2) call.
# Same permissions as mkdir(1): 0777 less the umask. It ignores INT, TERM and HUP, so a signal sent to the
# whole process group cannot kill it after the create and hide from the caller that the lock is taken.
# No perl: plain mkdir, still a lock, and exact with GNU and BSD mkdir. Failing instead would look like a held
# lock, and callers that wait for one would wait forever.
# tests/lib/run-lock.sh keeps its own copy, because it must work without lib/. Change both.

atomic_mkdir() {
  if command -v perl >/dev/null 2>&1; then
    perl -e '$SIG{$_} = "IGNORE" for qw(INT TERM HUP); mkdir $ARGV[0] or exit 1' -- "$1"
  else
    mkdir "$1"
  fi
}
