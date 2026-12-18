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

# test_cache_file_ids: "<path>\t<id>" for every tracked and untracked file. The id is the index mode
# and blob sha, or the exec bit and content sha for a file that differs from the index or is untracked;
# `gone` for a tracked file deleted from the working tree. A mode-only change (chmod -x) counts.
# One git call for the clean files, one hash batch for the rest.
test_cache_file_ids() {
  local dirty f
  local files=()
  dirty="$({
    git -c core.quotepath=off diff --name-only 2>/dev/null || true
    git -c core.quotepath=off ls-files --others --exclude-standard 2>/dev/null || true
  } | awk 'NF' | env LC_ALL=C sort -u)"
  {
    git -c core.quotepath=off ls-files -s 2>/dev/null | awk -F'\t' '{ split($1, m, " "); print $2 "\t" m[1] ":" m[2] }'
    if [ -n "$dirty" ]; then
      while IFS= read -r f; do
        if [ -L "$f" ]; then printf '%s\tlink:%s\n' "$f" "$(readlink "$f" 2>/dev/null || true)"
        elif [ -f "$f" ]; then
          files+=("$f")
          if [ -x "$f" ]; then printf '%s\t+x\n' "$f"; fi
        else printf '%s\tgone\n' "$f"
        fi
      done <<EOF_DIRTY
$dirty
EOF_DIRTY
      if [ "${#files[@]}" -gt 0 ]; then
        test_cache_hash_files "${files[@]}" | awk '{ h = $NF; sub(/ [^ ]*$/, ""); print $0 "\t" h }'
      fi
    fi
  } | awk -F'\t' '$2 == "+x" { x[$1] = 1; next } { id[$1] = $2 }
      END { for (p in id) print p "\t" id[p] ((p in x) ? ":x" : "") }' | env LC_ALL=C sort
}

# test_cache_suite_key <suite> <index_dir> <pickers_file>: the cache key, the same in both runners.
# <index_dir> is where test_cache_build_index wrote; <pickers_file> holds "<suite>\t<changed path>".
test_cache_suite_key() {
  local picks
  picks="$(awk -F'\t' -v t="$1" '$1 == t { print $2 }' "$3" 2>/dev/null | env LC_ALL=C sort -u)"
  test_cache_key "$1" "$2/pats" "$2/map" "$picks" "$(suite_scope_re "$1")" "$2/files"
}

# test_cache_key <suite> <pats_file> <map_file> [<picked_paths_nl>] [<scope_re> <scope_rows>]
# <scope_re> selects the <scope_rows> rows (test_cache_file_ids) the suite's scope covers; they are hashed
# into the key with everything else, so a scoped lint costs one awk, not a second hash.
test_cache_key() {
  local suite="$1" pats="$2" map="$3" picked="${4:-}" scope_re="${5:-}" scope_rows="${6:-}"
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
    if [ -n "$scope_re" ] && [ -n "$scope_rows" ]; then
      SCOPE_RE="$scope_re" awk -F'\t' 'BEGIN { re = ENVIRON["SCOPE_RE"] } $1 ~ re { print "scope " $0 }' "$scope_rows"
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
