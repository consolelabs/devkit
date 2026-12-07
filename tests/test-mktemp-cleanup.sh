#!/usr/bin/env bash
# always: every `VAR="$(mktemp ...)"` in hooks/, lib/gate/ and lib/wrap/ must reach
# cleanup -- an rm/mv on the var, a trap that names it, or the var handed to a
# cleaned alias. A temp path the caller is meant to keep needs an inline
# `# mktemp-keep: <reason>` marker on the mktemp line.
# test-mktemp-cleanup.sh -- deterministic lint plus a planted negative control.
set -uo pipefail
KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$KIT_DIR" || exit 1
export KIT_CONFIG_OPERATOR="${TMPDIR:-/tmp}/kit-no-operator.$$"

# _mc_vars_in_line -- reads one line on stdin, prints each variable assigned from
# `$(mktemp` on it (a line may carry two: `out=...; err=...`).
_mc_vars_in_line() { grep -oE '[A-Za-z_][A-Za-z0-9_]*="?\$\(mktemp' | sed 's/=.*//' ; }

# _mc_cleaned <file> <var> -- 0 when the file cleans the temp path the var holds:
# an rm/mv naming $var or ${var...}, a trap naming it, or (one or more hops away)
# a var assigned from it (`_pr_scratch="$scratch"`) that is itself cleaned.
_mc_cleaned() {
  local file="$1" seed="$2"
  local seen=":" frontier="$seed" v aliases
  local depth=0
  while [ -n "$frontier" ] && [ "$depth" -lt 8 ]; do
    depth=$(( depth + 1 ))
    aliases=""
    for v in $frontier; do
      case "$seen" in *":$v:"*) continue ;; esac
      seen="${seen}${v}:"
      grep -Eq '(rm|mv|trap)[^;&|]*\$\{?'"$v"'([^A-Za-z0-9_]|$)' "$file" && return 0
      aliases="$aliases $(grep -oE '[A-Za-z_][A-Za-z0-9_]*="?\$\{?'"$v"'([^A-Za-z0-9_]|$)' "$file" | sed 's/=.*//')"
    done
    frontier="$(printf '%s\n' "$aliases" | tr ' ' '\n' | awk 'NF' | sort -u)"
  done
  return 1
}

# _mc_check_file <file> -- prints "file:<line>: unguarded mktemp -> <var>" per
# offending site; returns 1 when any are found.
_mc_check_file() {
  local file="$1" bad=0
  local line lineno vars v
  while IFS= read -r line; do
    lineno="${line%%:*}"
    case "$line" in *mktemp-keep*) continue ;; esac
    vars="$(printf '%s\n' "${line#*:}" | _mc_vars_in_line)"
    for v in $vars; do
      if ! _mc_cleaned "$file" "$v"; then
        printf '%s:%s: unguarded mktemp -> %s\n' "$file" "$lineno" "$v"
        bad=1
      fi
    done
  done <<EOF_MC_LINES
$(grep -nE '=[("]*\$\(mktemp' "$file" 2>/dev/null)
EOF_MC_LINES
  return "$bad"
}

checked=0; sites=0; failed_items=""
_scan_tree() {
  local f
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    case "$f" in
      *.sh) ;;
      *)
        local first_line=""
        IFS= read -r first_line < "$f" 2>/dev/null || first_line=""
        case "$first_line" in
          '#!'*bash*|'#!'*/sh|'#!'*' sh'|'#!'*' sh '*) ;;
          *) continue ;;
        esac
        ;;
    esac
    checked=$(( checked + 1 ))
    sites=$(( sites + $(grep -cE '=[("]*\$\(mktemp' "$f") ))
    failed_items="${failed_items}$(_mc_check_file "$f")"
  done < <(git ls-files --cached -- hooks lib/gate lib/wrap | LC_ALL=C sort -u)
}

# ---------------------------------------------------------------- self-checks
tmp="$(mktemp -d "${TMPDIR:-/tmp}/test-mktemp.XXXXXX")" || exit 1
trap 'rm -rf "$tmp"' EXIT

# Negative control: an unguarded mktemp must be flagged.
cat > "$tmp/bad.sh" <<'EOF'
#!/usr/bin/env bash
x="$(mktemp "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
printf 'work in %s\n' "$x"
EOF
if _mc_check_file "$tmp/bad.sh" >/dev/null 2>&1; then
  echo "FAIL: negative control: unguarded mktemp was not flagged" >&2
  exit 1
fi

# Positive control: rm, mv, trap and alias cleanup must each pass, as must the
# mktemp-keep marker.
cat > "$tmp/good.sh" <<'EOF'
#!/usr/bin/env bash
a="$(mktemp "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1; rm -f "$a"
b="$(mktemp "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1; mv -f "$b" ./x
c="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1; trap 'rm -rf "$c"' EXIT
d="$(mktemp "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1; _alias="$d"; rm -f "$_alias"
e="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1  # mktemp-keep: the dir is the deliverable
printf '%s\n' "$e"
EOF
if ! _mc_check_file "$tmp/good.sh" >/dev/null 2>&1; then
  echo "FAIL: positive control: guarded mktemp sites were flagged" >&2
  _mc_check_file "$tmp/good.sh" | sed 's/^/  /'
  exit 1
fi

# ------------------------------------------------------------------ real scan
_scan_tree
[ "$checked" -gt 0 ] || { echo "FAIL: no shell files found under hooks/, lib/gate/, lib/wrap/" >&2; exit 1; }
[ "$sites" -ge 20 ] || { echo "FAIL: only $sites mktemp sites scanned; the lint cannot be blind" >&2; exit 1; }
if [ -n "$failed_items" ]; then
  printf '%s\n' "$failed_items"
  echo "FAIL: $checked shell files scanned, $sites mktemp sites, unguarded sites above" >&2
  exit 1
fi
echo "PASS: $checked shell files scanned, $sites mktemp sites, all guarded or marked keep"
