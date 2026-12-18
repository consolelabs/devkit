#!/usr/bin/env bash
# always: any shell edit under pipefail can introduce a SIGPIPE (exit 141) flake via | grep -q
# scans: lib/ hooks/ scripts/ bin/ tests/
# test-pipefail-sigpipe-lint.sh -- pure-bash ratchet blocking new pipe-to-quiet-grep sites under pipefail.
#
# Under `set -o pipefail`, `producer | grep -q` exits 141 when `grep -q` closes stdin on its first
# match before `producer` finishes writing. Pre-existing sites are capped per file in
# `tests/baselines/pipefail-sigpipe.tsv`; any count above baseline (or any new file with a
# candidate site) fails RED. Scans lib/, hooks/, scripts/, bin/ and tests/ (suites and helpers).
# `printf`/`echo` producers can hit SIGPIPE too (a large payload, a closed reader). Under lib/ they
# count like any other site (cap 0). Elsewhere they are capped per file in
# `tests/baselines/pipefail-sigpipe-small.tsv`, which may only shrink.
# Exempt: comments, `|| grep`, lines that ignore
# SIGPIPE in the producer (`{ trap '' PIPE; ...; } | grep -q`), and lines carrying `# pipefail-ok: <reason>`.
set -uo pipefail
export KIT_CONFIG_OPERATOR="${TMPDIR:-/tmp}/kit-no-operator.$$"
# shellcheck source=lib/gardener.sh
source "$(dirname "$0")/lib/gardener.sh"

lint() ( # <root>
  local root="$1" baseline="$1/tests/baselines/pipefail-sigpipe.tsv"
  local sbaseline="$1/tests/baselines/pipefail-sigpipe-small.tsv"
  local files_list
  cd "$root" || exit 2
  files_list="$(mktemp "${TMPDIR:-/tmp}/gardener-pf.XXXXXX")" || exit 2
  trap 'rm -f "$files_list"' EXIT

  git ls-files '*.sh' \
    | awk '/^(lib|hooks|scripts|bin|tests)\// { print }' \
    | env LC_ALL=C sort -u > "$files_list"

  awk -v basefile="$baseline" -v sbasefile="$sbaseline" -v flist="$files_list" '
    function trim(s) {
      sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s
    }
    function quiet_args(rest) { # <text after "grep">: 1 when the grep is quiet (-q, --quiet, --silent)
      sub(/[;&|].*$/, "", rest)
      return (rest ~ /[ \t]+(-[A-Za-z]*q[A-Za-z]*|--quiet|--silent)([ \t]|$)/)
    }
    function producer_is_small(seg,    t) {
      t = seg
      sub(/[ \t\\]+$/, "", t)
      while (sub(/^.*[;|&()`][ \t]*/, "", t)) {}
      sub(/^[ \t]+/, "", t)
      while (sub(/^(\{|if|elif|then|do|else|while|until|!)[ \t]+/, "", t)) {}
      return (t ~ /^(printf|echo)([ \t]|$)/)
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
      if (system("test -f \047" sbasefile "\047") == 0) {
        while ((getline line < sbasefile) > 0) {
          if (line == "" || line ~ /^#/) continue
          split(line, kv, "\t")
          if (kv[1] != "") sbase[kv[1]] = kv[2] + 0
        }
        close(sbasefile)
      }
      files = 0; pf_files = 0; base_hits = 0; small_hits = 0; new_hits = 0; bad = 0
      while ((getline f < flist) > 0) {
        if (f == "") continue
        files++
        has_pf = 0; n = 0
        delete lines
        while ((getline raw < f) > 0) {
          n++
          lines[n] = raw
          if (raw !~ /^[ \t]*#/ && raw ~ /(^|[;&| \t])set[ \t]+([^#]*[ \t])?-[A-Za-z]*o[ \t]+pipefail([ \t;&|#]|$)/) {
            has_pf = 1
          }
        }
        close(f)
        if (!has_pf) continue
        pf_files++
        prev = ""; c = 0
        delete hit_ln; delete hit_text
        cs = 0; delete shit_ln; delete shit_text
        for (i = 1; i <= n; i++) {
          raw = lines[i]
          if (raw ~ /^[ \t]*#/ || raw ~ /^[ \t]*$/) continue
          if (raw ~ /#[ \t]*pipefail-ok:[ \t]*[^ \t]/ || raw ~ /trap[ \t]+(\047\047|"")[ \t]+PIPE/) {
            prev = raw
            continue
          }
          scan = raw
          off = 0
          if (raw ~ /^[ \t]*grep([ \t]|$)/ && prev ~ /[^|][ \t]*\|[ \t]*$/) {
            # trailing-pipe continuation: the producer ended the previous line
            rest = raw
            sub(/^[ \t]*grep/, "", rest)
            if (quiet_args(rest)) {
              seg = prev
              sub(/\|[ \t]*$/, "", seg)
              if (!producer_is_small(seg)) {
                c++; hit_ln[c] = i; hit_text[c] = trim(raw)
              } else {
                cs++; shit_ln[cs] = i; shit_text[cs] = trim(raw)
              }
            }
          }
          while (match(scan, /[^|]\|[ \t]*grep([ \t]|$)/)) {
            pipe_at = RSTART + 1
            before = substr(scan, 1, pipe_at - 1)
            rest = substr(scan, RSTART + RLENGTH - 1)
            if (quiet_args(rest)) {
              seg = (before ~ /^[ \t]*$/) ? prev : substr(raw, 1, off + pipe_at - 1)
              if (!producer_is_small(seg)) {
                c++; hit_ln[c] = i; hit_text[c] = trim(raw)
              } else {
                cs++; shit_ln[cs] = i; shit_text[cs] = trim(raw)
              }
            }
            off += RSTART + RLENGTH - 2
            scan = substr(scan, RSTART + RLENGTH - 1)
          }
          prev = raw
        }
        cap = (f in base) ? base[f] : 0
        if (c > cap) {
          bad = 1
          new_hits += (c - cap)
          base_hits += cap
          for (j = 1; j <= c; j++) {
            print f ":" hit_ln[j] ": pipefail SIGPIPE risk (| grep -q; use <<<, capture+case, or # pipefail-ok: <reason>): " hit_text[j]
          }
        } else {
          base_hits += c
        }
        scap = (f in sbase) ? sbase[f] : 0
        if (cs > scap) {
          bad = 1
          small_hits += scap
          new_hits += (cs - scap)
          for (j = 1; j <= cs; j++) {
            print f ":" shit_ln[j] ": pipefail SIGPIPE risk (printf/echo | grep -q; use <<<, capture+case, or # pipefail-ok: <reason>): " shit_text[j]
          }
        } else {
          small_hits += cs
        }
      }
      close(flist)
      printf "pipefail-sigpipe: %d files scanned (%d with pipefail), %d baseline, %d printf/echo baseline, %d new\n", \
        files, pf_files, base_hits, small_hits, new_hits
      if (files == 0) { print "no shell files scanned"; exit 1 }
      exit bad
    }
  '
)

gardener_start "$@"

mkdir -p "$T/tree/lib" "$T/tree/tests/baselines"
git -C "$T/tree" init -q --template=

# Positive controls: case on captured output, here-string, || grep (not a pipe),
# # pipefail-ok suppression, and a script without pipefail.
cat > "$T/tree/lib/clean.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
v="hello"
out="$(git ls-files)"
case "$out" in *x*) : ;; esac
grep -q x <<< "$out" || true
false || grep -q x /dev/null || true
git ls-files | grep -q x || true  # pipefail-ok: bounded
{ trap '' PIPE; git ls-files; } | grep -q x || true
EOF
cat > "$T/tree/lib/no-pipefail.sh" <<'EOF'
#!/usr/bin/env bash
set -eu
git ls-files | grep -q x || true
EOF
git -C "$T/tree" add -A
expect_clean "control: case, here-string, || grep, trap PIPE, pipefail-ok, and non-pipefail pass"

# The fixture sites are built with $P so this file carries no literal `| grep -q` site itself.
P='|'
fixture_small() { # <file> <shebang-set-line>: a script with one printf/echo quiet-grep site
  printf '#!/usr/bin/env bash\n%s\nv=hello\nprintf %%s "$v" %s grep -q x || true\n' "$2" "$P" > "$1"
}

# Negative control 0: a printf/echo producer under lib/ fails RED (no small-producer exemption).
fixture_small "$T/tree/lib/small.sh" 'set -euo pipefail'
git -C "$T/tree" add -A
expect_red "negative control: printf piped to quiet grep under lib/ fails" \
  "lib/small.sh:4: pipefail SIGPIPE risk (printf/echo"
git -C "$T/tree" rm -qf --cached lib/small.sh; rm -f "$T/tree/lib/small.sh"

# Small-producer ratchet: outside lib/ a printf site passes only up to its small baseline.
fixture_small "$T/tree/tests/test-small.sh" 'set -uo pipefail'
git -C "$T/tree" add -A
expect_red "negative control: printf piped to quiet grep outside lib/ with no small baseline fails" \
  "tests/test-small.sh:4: pipefail SIGPIPE risk (printf/echo"
printf 'tests/test-small.sh\t1\n' > "$T/tree/tests/baselines/pipefail-sigpipe-small.tsv"
git -C "$T/tree" add -A
expect_clean "ratchet control: printf site at its small baseline (1 <= 1) passes"
printf 'printf %%s "$v" %s grep -q y || true\n' "$P" >> "$T/tree/tests/test-small.sh"
git -C "$T/tree" add -A
expect_red "ratchet control: printf sites above the small baseline (2 > 1) fail" \
  "tests/test-small.sh:5: pipefail SIGPIPE risk (printf/echo"
git -C "$T/tree" rm -qf --cached tests/test-small.sh tests/baselines/pipefail-sigpipe-small.tsv
rm -f "$T/tree/tests/test-small.sh" "$T/tree/tests/baselines/pipefail-sigpipe-small.tsv"

# Negative control 0b: a here-string on the same line does not hide a second, real pipe site.
printf '#!/usr/bin/env bash\nset -euo pipefail\nv=hello\nif grep -q a <<< "$v" && git ls-files %s grep -q b; then :; fi\n' "$P" > "$T/tree/lib/mixed.sh"
git -C "$T/tree" add -A
expect_red "negative control: here-string plus a real pipe on one line still fails" \
  "lib/mixed.sh:4: pipefail SIGPIPE risk"
git -C "$T/tree" rm -qf --cached lib/mixed.sh; rm -f "$T/tree/lib/mixed.sh"

# Negative control 0c: a second `| grep -q` on one line is judged on its own producer, not hidden by the first.
printf '#!/usr/bin/env bash\nset -euo pipefail\nv=hello\nif git ls-files %s grep -q a && git log %s grep -q b; then :; fi\n' "$P" "$P" > "$T/tree/lib/two.sh"
printf 'lib/two.sh\t1\n' > "$T/tree/tests/baselines/pipefail-sigpipe.tsv"
git -C "$T/tree" add -A
expect_red "negative control: two unbounded pipes on one line against a baseline of 1 fails" \
  "lib/two.sh:4: pipefail SIGPIPE risk"
git -C "$T/tree" rm -qf --cached lib/two.sh tests/baselines/pipefail-sigpipe.tsv
rm -f "$T/tree/lib/two.sh" "$T/tree/tests/baselines/pipefail-sigpipe.tsv"

# Negative control 0d: a pipe that ends the line and continues into grep on the next line is found.
printf '#!/usr/bin/env bash\nset -euo pipefail\nv=hello\nprintf %%s "$v" %s\n  grep -q x || true\n' "$P" > "$T/tree/lib/cont.sh"
git -C "$T/tree" add -A
expect_red "negative control: printf piped across a line break into quiet grep fails" \
  "lib/cont.sh:5: pipefail SIGPIPE risk (printf/echo"
git -C "$T/tree" rm -qf --cached lib/cont.sh; rm -f "$T/tree/lib/cont.sh"

# Negative control 1: unguarded pipe into quiet grep under pipefail fails RED.
cat > "$T/tree/lib/bad.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
git ls-files | grep -q x
EOF
git -C "$T/tree" add -A
expect_red "negative control: git ls-files | grep -q x under pipefail fails" \
  "lib/bad.sh:3: pipefail SIGPIPE risk"

# Negative control 2: the same site planted under tests/ (suites and helpers) fails RED too.
cat > "$T/tree/tests/test-planted.sh" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
git ls-files | grep -q x
EOF
git -C "$T/tree" add -A
expect_red "negative control: git ls-files | grep -q x planted under tests/ fails" \
  "tests/test-planted.sh:3: pipefail SIGPIPE risk"
git -C "$T/tree" rm -qf --cached tests/test-planted.sh; rm -f "$T/tree/tests/test-planted.sh"

# Ratchet controls: baseline=2 with 1 site (lowered count) passes; rising to 3 fails RED.
printf 'lib/bad.sh\t2\n' > "$T/tree/tests/baselines/pipefail-sigpipe.tsv"
git -C "$T/tree" add -A
expect_clean "ratchet control: count below baseline (1 <= 2) passes"

cat > "$T/tree/lib/bad.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
git ls-files | grep -q x
git ls-files | grep -Eq y
git ls-files | grep -Fxq z
EOF
git -C "$T/tree" add -A
expect_red "ratchet control: count above baseline (3 > 2) fails" \
  "lib/bad.sh:5: pipefail SIGPIPE risk"

gardener_finish
