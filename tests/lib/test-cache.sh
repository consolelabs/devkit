#!/usr/bin/env bash
# test-cache.sh -- shared content-hash PASS cache helpers for tests/run-all.sh and bin/test-affected.
#
# No `set` options here: sourced by callers that own theirs (bin/test-affected uses set -euo pipefail;
# tests/run-all.sh uses set -uo pipefail). Must parse cleanly under /bin/bash 3.2.
#
# Key inputs:
#   - the suite script itself (sha256)
#   - repo VERSION (when present)
#   - every changed path that picked the suite (from bin/test-affected --list / pickers)
#   - every tracked/untracked source file under lib/*.sh, tests/lib/*.sh, hooks/*, bin/*,
#     commands/*.md, .agents/skills/*.md, agents/*.md whose path or >5-char basename appears in the suite
#   - for `# always:` suites in run-all.sh --changed, an always-tree fingerprint of HEAD^{tree} plus
#     dirty/untracked working-tree files so any repo change invalidates tree-wide lints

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
}

# test_cache_changed_files <base>: prints unique sorted repo-relative paths changed vs <base>.
test_cache_changed_files() {
  local base="$1"
  {
    git -c core.quotepath=off diff --name-only "$base...HEAD" 2>/dev/null || true
    git -c core.quotepath=off diff --name-only HEAD 2>/dev/null || true
    git -c core.quotepath=off ls-files --others --exclude-standard 2>/dev/null || true
  } | awk 'NF' | env LC_ALL=C sort -u
}

# test_cache_tree_fp: prints one 64-hex hash covering HEAD^{tree} plus dirty and untracked files.
test_cache_tree_fp() {
  local head_tree dirty f
  local files=()
  if head_tree="$(git rev-parse 'HEAD^{tree}' 2>/dev/null)"; then
    dirty="$({
      git -c core.quotepath=off diff --name-only HEAD 2>/dev/null || true
      git -c core.quotepath=off ls-files --others --exclude-standard 2>/dev/null || true
    } | awk 'NF' | env LC_ALL=C sort -u)"
  else
    head_tree="no-head"
    dirty="$(git -c core.quotepath=off ls-files --cached --others --exclude-standard 2>/dev/null | awk 'NF' | env LC_ALL=C sort -u || true)"
  fi
  {
    printf 'tree %s\n' "$head_tree"
    if [ -n "$dirty" ]; then
      while IFS= read -r f; do
        [ -n "$f" ] || continue
        if [ -L "$f" ]; then
          printf 'dirty-link %s %s\n' "$f" "$(readlink "$f" 2>/dev/null || true)"
        elif [ -f "$f" ]; then
          files+=("$f")
        else
          printf 'dirty-gone %s\n' "$f"
        fi
      done <<EOF_DIRTY
$dirty
EOF_DIRTY
      if [ "${#files[@]}" -gt 0 ]; then
        test_cache_hash_files "${files[@]}" | awk '{ print "dirty " $0 }'
      fi
    fi
  } | test_cache_sha
}

# test_cache_picked_for_suite <suite> <listing_file> <changed_file> [<always_fp>]
# Maps `bin/test-affected --list` reasons for <suite> back to repo-relative changed paths.
test_cache_picked_for_suite() {
  local suite="$1" listing="$2" changed="$3" always_fp="${4:-}"
  awk -v s="$suite" -v cf="$changed" -v afp="$always_fp" '
    BEGIN {
      prefix = "  " s "  ("
      matched = 0
      unknown = 0
    }
    index($0, prefix) == 1 && substr($0, length($0), 1) == ")" {
      matched = 1
      r = substr($0, length(prefix) + 1, length($0) - length(prefix) - 1)
      if (index(r, "runner ") == 1) {
        c = index(r, ": ")
        if (c > 0) r = substr(r, c + 2)
      }
      if (r == "self") {
        print s
      } else if (index(r, "references ") == 1) {
        print substr(r, 12)
      } else if (index(r, "reads ") == 1) {
        p = substr(r, 7)
        sub(/ \(no area attributed\)$/, "", p)
        print p
      } else if (index(r, "mktemp lint scope ") == 1) {
        print substr(r, 19)
      } else if (index(r, "module ") == 1) {
        m = substr(r, 8)
        sub(/ shared$/, "", m)
        if (index(m, "lib/") != 1) m = "lib/" m
        mods[m] = 1
      } else {
        unknown = 1
      }
    }
    END {
      if (!matched) {
        if (afp == "") {
          while ((getline line < cf) > 0) if (line != "") print line
          close(cf)
        }
        exit 0
      }
      if (unknown) {
        while ((getline line < cf) > 0) if (line != "") print line
        close(cf)
        exit 0
      }
      need_cf = 0
      for (m in mods) {
        if (m ~ /^lib\/[^\/]+$/) need_cf = 1
        else print m
      }
      if (need_cf) {
        while ((getline line < cf) > 0) {
          if (line == "") continue
          for (m in mods) {
            if (m ~ /^lib\/[^\/]+$/ && index(line, m "/") == 1) {
              print line
              break
            }
          }
        }
        close(cf)
      }
    }' "$listing" 2>/dev/null | awk 'NF' | env LC_ALL=C sort -u
}

# test_cache_key <suite> <pats_file> <map_file> [<picked_paths_nl>] [<always_fp>]
test_cache_key() {
  local suite="$1" pats="$2" map="$3" picked="${4:-}" always_fp="${5:-}"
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
    if [ -n "$always_fp" ]; then
      printf 'always-tree %s\n' "$always_fp"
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
