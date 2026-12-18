#!/usr/bin/env bash
# always: any source edit can sneak in an unjustified lint or type suppression
# scans: *.sh *.py *.js *.ts *.tsx *.go bin/ hooks/ lib/ scripts/ tests/ install.sh
# test-suppression-creep.sh -- pure-bash ratchet blocking new unjustified suppressions.
#
# Catches `# shellcheck disable=`, `eslint-disable`, `@ts-ignore`, `@ts-expect-error`,
# `// nolint` and `# noqa`. A line carrying an inline justification (`reason: <why>` or
# trailing comment) passes. Pre-existing unjustified sites are capped per file in
# `tests/baselines/suppression-creep.tsv`; any count above baseline (or any new file
# with an unjustified suppression) fails RED.
set -uo pipefail
# shellcheck source=lib/gardener.sh
source "$(dirname "$0")/lib/gardener.sh"

lint() ( # <root>
  local root="$1" baseline="$1/tests/baselines/suppression-creep.tsv"
  local files_list
  cd "$root" || exit 2
  files_list="$(mktemp "${TMPDIR:-/tmp}/gardener-sup.XXXXXX")" || exit 2
  trap 'rm -f "$files_list"' EXIT

  git ls-files \
    | awk '
        /^(docs|examples|tests\/baselines)\// { next }
        /\.(md|txt|json|jsonl|html|svg|tsv|yml|yaml|toml|lock)$/ { next }
        /^tests\/test-suppression-creep\.sh$/ { next }
        /\.(sh|py|js|ts|tsx|go)$/ || /^(bin|hooks|lib|scripts|tests)\// || /^install\.sh$/ { print }
      ' > "$files_list"

  awk -v basefile="$baseline" -v flist="$files_list" '
    function trim(s) {
      sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s
    }
    function is_justified(line,    s) {
      if (line ~ /#[ \t]*shellcheck disable=/) {
        s = line; sub(/.*#[ \t]*shellcheck disable=[A-Za-z0-9_,]+/, "", s)
        return (s ~ /#[ \t]*[^ \t]/ || s ~ /reason:[ \t]*[^ \t]/)
      }
      if (line ~ /eslint-disable/) {
        s = line; sub(/.*eslint-disable[^ \t*\/]*/, "", s)
        return (s ~ /--[ \t]*[^ \t]/ || s ~ /reason:[ \t]*[^ \t]/)
      }
      if (line ~ /@ts-ignore|@ts-expect-error/) {
        s = line; sub(/.*@ts-(ignore|expect-error)/, "", s)
        sub(/\*\/.*$/, "", s)
        return (s ~ /reason:[ \t]*[^ \t]/ || s ~ /--[ \t]*[^ \t]/ || s ~ /:[ \t]*[^ \t]/)
      }
      if (line ~ /\/\/[ \t]*nolint/) {
        s = line; sub(/.*\/\/[ \t]*nolint(:[A-Za-z0-9_,]+)?/, "", s)
        return (s ~ /\/\/[ \t]*[^ \t]/ || s ~ /reason:[ \t]*[^ \t]/)
      }
      if (line ~ /#[ \t]*noqa/) {
        s = line; sub(/.*#[ \t]*noqa(:[ \t]*[A-Za-z0-9_,]+)?/, "", s)
        return (s ~ /#[ \t]*[^ \t]/ || s ~ /reason:[ \t]*[^ \t]/ || s ~ /\([^)]+\)/ || s ~ /[ \t][ \t]+[^ \t]/)
      }
      return 0
    }
    BEGIN {
      if (system("test -f \047" basefile "\047") == 0) {
        while ((getline line < basefile) > 0) {
          if (line == "" || line ~ /^#/) continue
          split(line, kv, "\t")
          if (kv[1] != "") base[kv[1]] = kv[2] + 0
        }
        close(basefile)
      }
      total = 0; justified = 0; base_unj = 0; new_unj = 0; bad = 0; files = 0
      while ((getline f < flist) > 0) {
        if (f == "") continue
        files++
        ln = 0; u = 0
        delete u_lines; delete u_text
        while ((getline raw < f) > 0) {
          ln++
          if (raw !~ /(#[ \t]*shellcheck disable=|eslint-disable|@ts-ignore|@ts-expect-error|\/\/[ \t]*nolint|#[ \t]*noqa)/) continue
          total++
          if (is_justified(raw)) {
            justified++
          } else {
            u++
            u_lines[u] = ln
            u_text[u] = trim(raw)
          }
        }
        close(f)
        cap = (f in base) ? base[f] : 0
        if (u > cap) {
          bad = 1
          new_unj += (u - cap)
          base_unj += cap
          for (i = 1; i <= u; i++) {
            print f ":" u_lines[i] ": unjustified suppression (add inline reason: <why>): " u_text[i]
          }
        } else {
          base_unj += u
        }
      }
      close(flist)
      printf "suppressions: %d files scanned, %d total, %d justified, %d baseline, %d new-unjustified\n", \
        files, total, justified, base_unj, new_unj
      if (files == 0) { print "no source files scanned"; exit 1 }
      exit bad
    }
  '
)

gardener_start "$@"

mkdir -p "$T/tree/scripts"
git -C "$T/tree" init -q --template=
cat > "$T/tree/scripts/clean.sh" <<'EOF'
#!/usr/bin/env bash
# shellcheck disable=SC2086  # reason: intentional word splitting
echo $1
EOF
cat > "$T/tree/scripts/clean.ts" <<'EOF'
// @ts-ignore reason: legacy third-party type mismatch
// eslint-disable-next-line no-eval -- reason: fixture
const x = 1;
EOF
cat > "$T/tree/scripts/clean.py" <<'EOF'
import sys  # noqa: E402  # reason: sys.path adjusted above
EOF
git -C "$T/tree" add -A
expect_clean "control: justified suppressions pass"

cat > "$T/tree/scripts/bad-sh.sh" <<'EOF'
#!/usr/bin/env bash
# shellcheck disable=SC2086
echo $1
EOF
git -C "$T/tree" add -A
expect_red "negative control: bare shellcheck disable fails" \
  "scripts/bad-sh.sh:2: unjustified suppression"
rm -f "$T/tree/scripts/bad-sh.sh"
git -C "$T/tree" add -A

cat > "$T/tree/scripts/bad-ts.ts" <<'EOF'
// @ts-ignore
const y = 2;
EOF
git -C "$T/tree" add -A
expect_red "negative control: bare @ts-ignore fails" \
  "scripts/bad-ts.ts:1: unjustified suppression"
rm -f "$T/tree/scripts/bad-ts.ts"
git -C "$T/tree" add -A

cat > "$T/tree/scripts/bad-py.py" <<'EOF'
import os  # noqa: F401
EOF
git -C "$T/tree" add -A
expect_red "negative control: bare # noqa fails" \
  "scripts/bad-py.py:1: unjustified suppression"

gardener_finish
