#!/usr/bin/env bash
# always: temp-env locale prefixes (`LC_ALL=C cmd`) crash Homebrew bash 5.3 in dispose_temporary_env
# scans: lib/ scripts/ bin/ hooks/ tests/
# test-locale-temp-env-lint.sh -- pure-bash/awk lint blocking temp-env locale prefixes across shell files.
#
# On macOS Homebrew bash 5.3, a temporary environment prefix like `LC_ALL=C sort` or
# `LANG=C awk` triggers SIGSEGV during `dispose_temporary_env -> sv_locale -> libintl_setlocale`.
# Use `env LC_ALL=C <cmd>` for external commands or `(export LC_ALL=C; <fn>)` for shell functions.
# Exempt: comments, bare assignments (`LC_ALL=C`), `export`/`local`/`readonly`/`declare`,
# `env ... LC_ALL=C <cmd>`, array initializers (`=(LC_ALL=C ...)`), and `# locale-temp-env-ok: <reason>`.
set -uo pipefail
export KIT_CONFIG_OPERATOR="${TMPDIR:-/tmp}/kit-no-operator.$$"
# shellcheck source=lib/gardener.sh
source "$(dirname "$0")/lib/gardener.sh"

lint() ( # <root>
  local root="$1"
  local files_list
  cd "$root" || exit 2
  files_list="$(mktemp "${TMPDIR:-/tmp}/gardener-locale.XXXXXX")" || exit 2
  trap 'rm -f "$files_list"' EXIT

  local f first_line
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    case "$f" in
      *.sh) printf '%s\n' "$f" ;;
      *)
        first_line=""
        IFS= read -r first_line < "$f" 2>/dev/null || first_line=""
        case "$first_line" in
          '#!'*bash*|'#!'*/sh|'#!'*' sh'|'#!'*' sh '*) printf '%s\n' "$f" ;;
        esac
        ;;
    esac
  done < <(git ls-files --cached -- lib scripts bin hooks tests | env LC_ALL=C sort -u) > "$files_list"

  awk -v flist="$files_list" '
    function trim(s) {
      sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return s
    }
    function is_safe_prefix(p,    t) {
      t = p
      # Strip trailing VAR=val tokens (e.g. `env -i PATH=x LC_ALL=C`, `export FOO=1 LC_ALL=C`)
      while (sub(/[A-Za-z_][A-Za-z0-9_]*=[^ \t;|&()`]*[ \t]+$/, "", t)) {}
      # Strip env flags like -i, -u VAR, -0, --
      while (sub(/(-[A-Za-z0-9-]+|--)[ \t]+$/, "", t)) {}
      # Array initializer like `local env=(LC_ALL=C ...`
      if (t ~ /=\([ \t]*$/) return 1
      # Preceded by env/export/local/readonly/declare at a word boundary
      if (t ~ /(^|[;|&(`{ \t])(env|export|local|readonly|declare)[ \t]+$/) return 1
      return 0
    }
    function is_cmd_position(p,    t) {
      t = p
      while (sub(/[A-Za-z_][A-Za-z0-9_]*=[^ \t;|&()`]*[ \t]+$/, "", t)) {}
      if (t ~ /^[ \t]*$/) return 1
      if (t ~ /[;|&(`{][ \t]*$/) return 1
      if (t ~ /(^|[;|&(`{ \t])(if|elif|then|do|else|while|until|!)[ \t]+$/) return 1
      return 0
    }
    function line_has_violation(raw,    rest, pos, prefix, after, varlen, m) {
      rest = raw
      prefix = ""
      while (match(rest, /(LC_ALL|LC_CTYPE|LANG|LC_COLLATE|LC_NUMERIC|LC_TIME|LC_MESSAGES)=[^ \t;|&)#]*[ \t]+[^ \t;|&)#}]/)) {
        pos = RSTART
        varlen = RLENGTH
        if (pos > 1) {
          prevch = substr(rest, pos - 1, 1)
          if (prevch ~ /[A-Za-z0-9_]/) {
            prefix = prefix substr(rest, 1, pos)
            rest = substr(rest, pos + 1)
            continue
          }
        }
        cand_prefix = prefix substr(rest, 1, pos - 1)
        if (!is_safe_prefix(cand_prefix) && is_cmd_position(cand_prefix)) {
          return 1
        }
        prefix = prefix substr(rest, 1, pos)
        rest = substr(rest, pos + 1)
      }
      return 0
    }
    BEGIN {
      files = 0; hits = 0; bad = 0
      while ((getline f < flist) > 0) {
        if (f == "") continue
        files++
        ln = 0
        while ((getline raw < f) > 0) {
          ln++
          if (raw ~ /^[ \t]*#/ || raw ~ /^[ \t]*$/) continue
          if (raw ~ /#[ \t]*locale-temp-env-ok:[ \t]*[^ \t]/) continue
          if (line_has_violation(raw)) {
            bad = 1
            hits++
            print f ":" ln ": temp-env locale prefix (use env LC_ALL=... or (export LC_ALL=...; fn)): " trim(raw)
          }
        }
        close(f)
      }
      close(flist)
      printf "locale-temp-env: %d files scanned, %d violations\n", files, hits
      if (files == 0) { print "no shell files scanned"; exit 1 }
      exit bad
    }
  '
)

gardener_start "$@"

mkdir -p "$T/tree/lib"
git -C "$T/tree" init -q --template=

# Positive controls: env prefix, env -i prefix, export, bare assignment, subshell export, and exemption.
L_ALL="LC_ALL"
L_LANG="LANG"
cat > "$T/tree/lib/clean.sh" <<EOF
#!/usr/bin/env bash
set -euo pipefail
export ${L_ALL}=C
${L_ALL}=C
env ${L_ALL}=C sort foo
env -i PATH="\$PATH" ${L_LANG}=en_US.UTF-8 ${L_ALL}=en_US.UTF-8 bash foo.sh
(export ${L_ALL}=C; my_func)
local env=(${L_ALL}=C FOO=bar)
${L_ALL}=C sort foo  # locale-temp-env-ok: planted exemption
EOF
git -C "$T/tree" add -A
expect_clean "control: env, env -i, export, bare assignment, array, and locale-temp-env-ok pass"

# Negative control 1: direct temp-env LC_ALL=C sort foo fails RED.
printf '%s\n' '#!/usr/bin/env bash' "${L_ALL}=C sort foo" > "$T/tree/lib/bad1.sh"
git -C "$T/tree" add -A
expect_red "negative control: LC_ALL=C sort foo fails" "lib/bad1.sh:2: temp-env locale prefix"
git -C "$T/tree" rm -qf lib/bad1.sh

# Negative control 2: direct temp-env LANG=C awk fails RED.
printf '%s\n' '#!/usr/bin/env bash' "${L_LANG}=C awk '{print}'" > "$T/tree/lib/bad2.sh"
git -C "$T/tree" add -A
expect_red "negative control: LANG=C awk fails" "lib/bad2.sh:2: temp-env locale prefix"
git -C "$T/tree" rm -qf lib/bad2.sh

# Negative control 3: command substitution $(LC_ALL=C tr -d x) fails RED.
printf '%s\n' '#!/usr/bin/env bash' "out=\"\$(${L_ALL}=C tr -d x)\"" > "$T/tree/lib/bad3.sh"
git -C "$T/tree" add -A
expect_red "negative control: \$(${L_ALL}=C tr -d x) fails" "lib/bad3.sh:2: temp-env locale prefix"
git -C "$T/tree" rm -qf lib/bad3.sh

gardener_finish
