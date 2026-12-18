#!/usr/bin/env bash
# always: deleting, renaming, or unwiring an enforcer can leave a hard-rules.tsv row dangling
# scans: docs/reference/hard-rules.tsv hooks/ bin/ lib/ tests/ settings.json scripts/check.sh
# test-hard-rules-enforcers.sh -- every row in docs/reference/hard-rules.tsv names a real,
# wired enforcer (hooks/*.sh, tests/test-*.sh, lib/*) or explicitly declares `judgment-only`.
set -uo pipefail
# shellcheck source=lib/gardener.sh
source "$(dirname "$0")/lib/gardener.sh"

lint() ( # <root>
  local root="$1"
  local reg="$root/docs/reference/hard-rules.tsv"
  local tab rows=0 wired_n=0 judgment_n=0 bad=0
  local header line id enforcer rest

  [ -f "$reg" ] || { echo "missing registry: docs/reference/hard-rules.tsv"; exit 1; }
  tab="$(printf '\t')"
  IFS= read -r header < "$reg"
  case "$header" in
    "id${tab}enforcer"|"id${tab}enforcer${tab}"*) ;;
    *) echo "docs/reference/hard-rules.tsv: header must start with id<TAB>enforcer"; exit 1 ;;
  esac

  while IFS= read -r line || [ -n "$line" ]; do
    [ -n "$line" ] || continue
    rows=$((rows + 1))
    id="${line%%"$tab"*}"
    if [ "$id" = "$line" ]; then
      enforcer=""
    else
      rest="${line#*"$tab"}"
      enforcer="${rest%%"$tab"*}"
    fi
    if [ -z "$id" ]; then
      echo "docs/reference/hard-rules.tsv: row $rows has empty id"
      bad=1
      continue
    fi
    if [ -z "$enforcer" ]; then
      echo "$id: empty enforcer column"
      bad=1
      continue
    fi
    if [ "$enforcer" = "judgment-only" ]; then
      judgment_n=$((judgment_n + 1))
      continue
    fi
    if [ ! -f "$root/$enforcer" ]; then
      echo "$id: enforcer not found on disk: $enforcer"
      bad=1
      continue
    fi
    case "$enforcer" in
      hooks/*.sh)
        if ! grep -qF "$enforcer" "$root/hooks/hooks.json" 2>/dev/null; then
          echo "$id: hook enforcer not wired in hooks/hooks.json: $enforcer"
          bad=1
          continue
        fi
        if ! grep -qF "$enforcer" "$root/settings.json" 2>/dev/null; then
          echo "$id: hook enforcer not wired in settings.json: $enforcer"
          bad=1
          continue
        fi
        ;;
      tests/test-*.sh)
        if ! grep -qF "$(basename "$enforcer" .sh | sed 's/^test-//')" "$root/scripts/check.sh" 2>/dev/null \
          && ! [ -f "$root/tests/run-all.sh" ]; then
          echo "$id: test enforcer not wired in scripts/check.sh or tests/run-all.sh: $enforcer"
          bad=1
          continue
        fi
        ;;
      lib/*)
        if ! grep -rqF "$enforcer" "$root/hooks" "$root/bin" "$root/scripts/check.sh" 2>/dev/null; then
          echo "$id: lib enforcer not wired in hooks/, bin/, or scripts/check.sh: $enforcer"
          bad=1
          continue
        fi
        ;;
      *)
        if ! grep -qF "$enforcer" "$root/scripts/check.sh" "$root/hooks/hooks.json" 2>/dev/null; then
          echo "$id: enforcer not wired in scripts/check.sh or hooks/hooks.json: $enforcer"
          bad=1
          continue
        fi
        ;;
    esac
    wired_n=$((wired_n + 1))
  done < <(tail -n +2 "$reg")

  echo "hard-rules: $rows rows ($wired_n wired enforcers, $judgment_n judgment-only)"
  if [ "$rows" -eq 0 ]; then
    echo "docs/reference/hard-rules.tsv: no rows found"
    exit 1
  fi
  exit "$bad"
)

gardener_start "$@"

TREE=(docs/reference/hard-rules.tsv hooks settings.json lib/gate lib/goal scripts/check.sh tests/run-all.sh)
fixture "${TREE[@]}"
printf 'policy.human-review\tjudgment-only\t-\t-\talways\t-\t-\tpolicy\n' >> "$T/tree/docs/reference/hard-rules.tsv"
expect_clean "control: untouched registry plus judgment-only row passes"

fixture "${TREE[@]}"
printf 'x.missing\thooks/does-not-exist.sh\trule\t-\talways\ttests/test-hooks.sh\tn\tx\n' >> "$T/tree/docs/reference/hard-rules.tsv"
expect_red "negative control: nonexistent enforcer path fails" \
  "x.missing: enforcer not found on disk: hooks/does-not-exist.sh"

fixture "${TREE[@]}"
printf '#!/usr/bin/env bash\nexit 0\n' > "$T/tree/hooks/unwired-hook.sh"
printf 'x.unwired\thooks/unwired-hook.sh\trule\t-\talways\ttests/test-hooks.sh\tn\tx\n' >> "$T/tree/docs/reference/hard-rules.tsv"
expect_red "negative control: hook file missing from hooks/hooks.json fails" \
  "x.unwired: hook enforcer not wired in hooks/hooks.json: hooks/unwired-hook.sh"

fixture "${TREE[@]}"
printf 'x.empty\t\trule\t-\talways\ttests/test-hooks.sh\tn\tx\n' >> "$T/tree/docs/reference/hard-rules.tsv"
expect_red "negative control: empty enforcer column fails" \
  "x.empty: empty enforcer column"

gardener_finish
