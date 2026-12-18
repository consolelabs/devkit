#!/usr/bin/env bash
# test-cache.sh -- shared content-hash PASS cache helpers for tests/run-all.sh and bin/test-affected.
#
# No `set` options here: sourced by callers that own theirs (bin/test-affected uses set -euo pipefail;
# tests/run-all.sh uses set -uo pipefail). Must parse cleanly under /bin/bash 3.2. Needs
# tests/lib/suites.sh sourced first (suite_tag, suite_scan_re).
#
# Key inputs (test_cache_suite_key, the one key both runners use, so a bin/test-affected PASS is a
# run-all hit on the same tree and the other way round):
#   - the suite script itself (sha256)
#   - repo VERSION (when present)
#   - every changed path that picked the suite (bin/test-affected's pickers file)
#   - every tracked/untracked source file under lib/*.sh, tests/lib/*.sh, hooks/*, bin/*,
#     commands/*.md, .agents/skills/*.md, agents/*.md whose path or >5-char basename appears in the suite
#   - the scope fingerprint: for a suite with a `# scans:` header, every tracked or untracked file
#     its globs match; for an `# always:` lint without one, every file in the tree. A tree-wide lint
#     fails on a file you ADDED, so the fingerprint covers files the diff never names.

test_cache_sha() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256
  else
    sha256sum
  fi | cut -c1-64
}

# test_cache_hash_files <file>...: prints "<path> <sha256>" per regular file, in one fork batch.
test_cache_hash_files() {
  [ "$#" -gt 0 ] || return 0
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 -- "$@"
  else
    sha256sum -- "$@"
  fi | awk '{ h=$1; p=$0; sub(/^[0-9a-fA-F]+[[:space:]][[:space:]*]/, "", p); printf "%s %s\n", p, h }'
}

# test_cache_dir <kit_root>: prints writable <logdir>/test-cache or returns 1 (fail closed).
test_cache_dir() {
  local root="$1" logdir=""
  [ -f "$root/lib/telemetry/kit-log-dir.sh" ] || return 1
  logdir="$(
    # shellcheck source=lib/telemetry/kit-log-dir.sh
    source "$root/lib/telemetry/kit-log-dir.sh" 2>/dev/null && kit_resolve_log_dir 2>/dev/null
  )" || return 1
  [ -n "$logdir" ] || return 1
  mkdir -p "$logdir/test-cache" 2>/dev/null || return 1
  [ -r "$logdir/test-cache" ] && [ -w "$logdir/test-cache" ] && [ -x "$logdir/test-cache" ] || return 1
  printf '%s\n' "$logdir/test-cache"
}

# test_cache_build_index <tmpdir>: builds sources, map (token -> path), and pats inside <tmpdir>.
test_cache_build_index() {
  local tmp="$1" s b
  git -c core.quotepath=off ls-files -co --exclude-standard -- \
    'lib/*.sh' 'tests/lib/*.sh' 'hooks/*' 'bin/*' 'commands/*.md' '.agents/skills/*.md' 'agents/*.md' 2>/dev/null \
    | { grep -v '/tests/' || true; } | env LC_ALL=C sort -u \
    | while IFS= read -r s; do [ -f "$s" ] && printf '%s\n' "$s"; done >"$tmp/sources" || true
  : >"$tmp/map"
  while IFS= read -r s; do
    [ -n "$s" ] || continue
    b="$(basename "$s")"
    printf '%s\t%s\n' "$s" "$s"
    [ "${#b}" -gt 5 ] && printf '%s\t%s\n' "$b" "$s"
  done <"$tmp/sources" >"$tmp/map" || true
  cut -f1 "$tmp/map" | env LC_ALL=C sort -u >"$tmp/pats"
  test_cache_file_ids >"$tmp/files"
}

# test_cache_file_ids: "<path>\t<id>" for every tracked and untracked file. The id is the index blob
# sha, or the content sha for a file that differs from the index or is untracked; `gone` for a tracked
# file deleted from the working tree. One git call for the clean files, one hash batch for the rest.
test_cache_file_ids() {
  local dirty f
  local files=()
  dirty="$({
    git -c core.quotepath=off diff --name-only 2>/dev/null || true
    git -c core.quotepath=off ls-files --others --exclude-standard 2>/dev/null || true
  } | awk 'NF' | env LC_ALL=C sort -u)"
  {
    git -c core.quotepath=off ls-files -s 2>/dev/null | awk -F'\t' '{ split($1, m, " "); print $2 "\t" m[2] }'
    if [ -n "$dirty" ]; then
      while IFS= read -r f; do
        if [ -L "$f" ]; then printf '%s\tlink:%s\n' "$f" "$(readlink "$f" 2>/dev/null || true)"
        elif [ -f "$f" ]; then files+=("$f")
        else printf '%s\tgone\n' "$f"
        fi
      done <<EOF_DIRTY
$dirty
EOF_DIRTY
      if [ "${#files[@]}" -gt 0 ]; then
        test_cache_hash_files "${files[@]}" | awk '{ h = $NF; sub(/ [^ ]*$/, ""); print $0 "\t" h }'
      fi
    fi
  } | awk -F'\t' '{ id[$1] = $2 } END { for (p in id) print p "\t" id[p] }' | env LC_ALL=C sort
}

# test_cache_scope_fp <suite> <files>: one hash over the <files> rows the suite's scope covers (its
# `# scans:` globs, else the whole tree for an `# always:` lint); prints nothing for any other suite.
test_cache_scope_fp() {
  local re
  if ! re="$(suite_scan_re "$1")"; then
    suite_tag always "$1" >/dev/null || return 0
    re='.'
  fi
  awk -F'\t' -v re="$re" '$1 ~ re' "$2" | test_cache_sha
}

# test_cache_suite_key <suite> <index_dir> <pickers_file>: the cache key, the same in both runners.
# <index_dir> is where test_cache_build_index wrote; <pickers_file> holds "<suite>\t<changed path>".
test_cache_suite_key() {
  local picks
  picks="$(awk -F'\t' -v t="$1" '$1 == t { print $2 }' "$3" 2>/dev/null | env LC_ALL=C sort -u)"
  test_cache_key "$1" "$2/pats" "$2/map" "$picks" "$(test_cache_scope_fp "$1" "$2/files")"
}

# test_cache_key <suite> <pats_file> <map_file> [<picked_paths_nl>] [<scope_fp>]
test_cache_key() {
  local suite="$1" pats="$2" map="$3" picked="${4:-}" scope_fp="${5:-}"
  local pk s srcs
  local pk_files=() src_files=()
  {
    printf 'test %s\n' "$(test_cache_sha <"$suite")"
    printf 'version %s\n' "$(cat VERSION 2>/dev/null || true)"
    if [ -n "$picked" ]; then
      while IFS= read -r pk; do
        [ -n "$pk" ] || continue
        if [ -L "$pk" ]; then
          printf 'picked %s link:%s\n' "$pk" "$(readlink "$pk" 2>/dev/null || true)"
        elif [ -f "$pk" ]; then
          pk_files+=("$pk")
        else
          printf 'picked %s gone\n' "$pk"
        fi
      done <<EOF_PICKED
$picked
EOF_PICKED
      if [ "${#pk_files[@]}" -gt 0 ]; then
        test_cache_hash_files "${pk_files[@]}" | awk '{ print "picked " $0 }'
      fi
    fi
    if [ -n "$scope_fp" ]; then
      printf 'scope %s\n' "$scope_fp"
    fi
    if [ -s "$pats" ] && [ -s "$map" ]; then
      srcs="$({ grep -oFf "$pats" "$suite" 2>/dev/null || true; } \
        | awk '{print; n=split($0,a,"/"); print a[n]}' | env LC_ALL=C sort -u \
        | awk -F'\t' 'NR==FNR{m[$1]=m[$1] $2 "\n"; next} ($0 in m){printf "%s", m[$0]}' "$map" - \
        | env LC_ALL=C sort -u || true)"
      if [ -n "$srcs" ]; then
        while IFS= read -r s; do
          [ -n "$s" ] && [ -f "$s" ] && src_files+=("$s")
        done <<EOF_SRCS
$srcs
EOF_SRCS
        if [ "${#src_files[@]}" -gt 0 ]; then
          test_cache_hash_files "${src_files[@]}"
        fi
      fi
    fi
  } | test_cache_sha
}

test_cache_hit() {
  local cdir="$1" key="$2"
  [ -n "$cdir" ] && [ -n "$key" ] && [ -f "$cdir/$key" ] && grep -q '^PASS ' "$cdir/$key" 2>/dev/null
}

test_cache_write() {
  local cdir="$1" key="$2" suite="$3"
  [ -n "$cdir" ] && [ -n "$key" ] || return 0
  printf 'PASS %s\n' "$suite" >"$cdir/$key" 2>/dev/null || true
}
