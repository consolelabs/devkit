#!/usr/bin/env bash
# fragments-rollup.sh -- fold changelog.d/*.md fragments into CHANGELOG.md [Unreleased].
#
#   bash scripts/fragments-rollup.sh [--root DIR] [--keep]
#
# A PR adds changelog.d/<slug>.md instead of editing CHANGELOG.md, so parallel PRs never
# collide on it. bin/release runs this before it reads CHANGELOG.md, then rolls [Unreleased]
# into the version section; run it by hand with --keep to preview the fold.
#
# A fragment holds tagged bullets, one per line, indented lines continue the bullet above:
#   - added: what a user gains
#   - fixed: what stopped breaking
# Tags: added changed fixed removed security compat dev. A bullet lands at the end of the
# matching `### Heading` under [Unreleased] (created when missing); `dev:` bullets stay out
# of the changelog. Any other tag (the repokit template names `app:` and `cli:`) lands under
# `### Changed` with its tag kept (`- app: text`), so a PR that passed pr-shape never breaks
# the release. Fragments run in file-name order (LC_ALL=C), bullets in file order, so the
# output is deterministic. A bullet already present in [Unreleased] is skipped, so a rerun
# changes nothing. Folded fragments are deleted unless --keep. README.md is never a fragment.
# Exit 0 done or nothing to do, 1 bad fragment or missing CHANGELOG.md/[Unreleased], 64 usage.
# FEATURES.md is not rolled up: it is a generated file (lib/registry/feature-registry.sh).
set -euo pipefail
export LC_ALL=C

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
keep=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --root) [ "$#" -ge 2 ] || { echo "fragments-rollup: --root needs a directory" >&2; exit 64; }
            root="$2"; shift 2 ;;
    --keep) keep=1; shift ;;
    -h | --help) sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "usage: fragments-rollup.sh [--root DIR] [--keep]" >&2; exit 64 ;;
  esac
done

changelog="$root/CHANGELOG.md"
[ -f "$changelog" ] || { echo "fragments-rollup: $changelog not found" >&2; exit 1; }
grep -q '^## \[Unreleased\]' "$changelog" \
  || { echo "fragments-rollup: no '## [Unreleased]' heading in $changelog" >&2; exit 1; }

files=()
for f in "$root"/changelog.d/*.md; do
  [ -f "$f" ] || continue
  [ "$(basename "$f")" = README.md ] && continue
  files+=("$f")
done
if [ "${#files[@]}" -eq 0 ]; then
  echo "fragments-rollup: no fragments in changelog.d, nothing to do"
  exit 0
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# Pass 1: validate every fragment and emit "<tag> TAB <text>" records. A continuation line is
# joined into its bullet with \001.
awk '
  FNR == 1 { if (prev) printf "\n"; prev = 0; name = FILENAME; sub(/.*\//, "", name) }
  { sub(/\r$/, "") }
  /^[ \t]*$/ { next }
  /^- [a-z][a-z0-9-]*:[ \t]+[^ \t]/ {
    tag = $0; sub(/^- /, "", tag); sub(/:.*/, "", tag)
    text = $0; sub(/^- [a-z][a-z0-9-]*:[ \t]+/, "", text)
    if (prev) printf "\n"
    printf "%s\t%s", tag, text; prev = 1; next
  }
  /^[ \t]+[^ \t]/ && prev { line = $0; sub(/^[ \t]+/, "", line); printf "\001%s", line; next }
  { printf "fragments-rollup: %s:%d: not a tagged bullet (- <tag>: text)\n", name, FNR > "/dev/stderr"; bad = 1 }
  END { if (prev) printf "\n"; exit bad }
' "${files[@]}" > "$work/records" || exit 1

# Pass 2: place each record at the end of its subsection under [Unreleased].
awk -v recs="$work/records" '
  function known(tag) { return tag ~ /^(added|changed|fixed|removed|security|compat)$/ }
  function head(tag) {
    if (!known(tag)) return "### Changed"
    if (tag == "added") return "### Added"
    if (tag == "changed") return "### Changed"
    if (tag == "fixed") return "### Fixed"
    if (tag == "removed") return "### Removed"
    if (tag == "security") return "### Security"
    return "### COMPAT (contract surfaces, per forge kit-versioning.md)"
  }
  function key(h) { return h ~ /^### COMPAT/ ? "### COMPAT" : h }
  function show(i,   t) {
    t = txt[i]; gsub(/\001/, "\n  ", t)
    return "- " (known(rtag[i]) ? "" : rtag[i] ": ") t
  }
  BEGIN {
    n = split("added changed fixed removed security compat", order, " ")
    while ((getline line < recs) > 0) {
      tab = index(line, "\t"); tag = substr(line, 1, tab - 1)
      if (tag == "dev") { dev++; continue }
      nrec++; rtag[nrec] = tag; txt[nrec] = substr(line, tab + 1)
    }
  }
  NR == FNR {
    if (/^## \[Unreleased\]/) { on = 1; last_nb = FNR; next }
    if (on && (/^## / || /^\[[^]]+\]: /)) on = 0
    if (!on) next
    if (/^### /) { cur = key($0); dup = (cur in sub_first); if (!dup) sub_first[cur] = FNR }
    if ($0 !~ /^[ \t]*$/) { last_nb = FNR; if (cur != "" && !dup) sub_last[cur] = FNR }
    present[$0] = 1
    next
  }
  FNR == 1 { # pass 2 starts: decide what is new
    for (i = 1; i <= nrec; i++) {
      first = show(i); sub(/\n.*/, "", first)
      if (first in present) { skipped++; continue }
      present[first] = 1; fresh[i] = 1; added++
    }
  }
  { print }
  {
    for (k in sub_last) if (sub_last[k] == FNR) {
      for (i = 1; i <= nrec; i++) if (fresh[i] && key(head(rtag[i])) == k) print show(i)
    }
    if (FNR == last_nb) {
      for (o = 1; o <= n; o++) {
        h = head(order[o]); if (key(h) in sub_first) continue
        c = 0
        for (i = 1; i <= nrec; i++) if (fresh[i] && head(rtag[i]) == h) c++
        if (c == 0) continue
        print ""; print h
        for (i = 1; i <= nrec; i++) if (fresh[i] && head(rtag[i]) == h) print show(i)
      }
    }
  }
  END { printf "%d %d %d\n", added, skipped, dev > "/dev/stderr" }
' "$changelog" "$changelog" > "$work/out" 2> "$work/counts"

read -r added skipped dev < "$work/counts"
if ! cmp -s "$work/out" "$changelog"; then cp "$work/out" "$changelog"; fi
if [ "$keep" -eq 0 ]; then rm -f "${files[@]}"; fi
echo "fragments-rollup: ${#files[@]} fragment(s): $added added, $skipped already present, $dev dev skipped"
