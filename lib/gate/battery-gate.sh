#!/usr/bin/env bash
# battery-gate.sh -- size gate for /kit:final-review. ADVISORY: prints one line and ALWAYS exits 0.
#
# Reads size thresholds from policy/review-policy.toml ([size] light_max_lines, split_over_lines).
# A small code change does not earn three fresh-context subagents; it gets one light review pass
# plus proof of done (captured output). A change over split_over_lines splits before review.
#
# Usage: battery-gate.sh <root> [<base>]
#   RUN                                   -> run the battery
#   SKIP: small change (<n> changed lines, <f> files); run one light review pass (policy/review-policy.toml [lanes.light]), not the battery
#   SPLIT: large change (<n> changed lines, <f> files; over split_over_lines=<m>); split before review (policy/review-policy.toml)
#
# Small = changed lines (base...HEAD plus the working tree, markdown and docs/verification/**
# excluded) at or under the floor AND no hard path hit (`lane-classify.sh floor`: a hard path always
# RUNs). Floor: BATTERY_SMALL_FLOOR env, else `[battery] size_floor` in .kit.toml, else
# policy/review-policy.toml [size] light_max_lines (200 fallback). REVIEW_POLICY_FILE overrides
# the policy file path.
set -uo pipefail
GATE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
LC="$GATE_DIR/../classify/lane-classify.sh"
# shellcheck source=lib/classify/lane-classify.sh
. "$LC"; set +e
# shellcheck source=lib/config/kit-config.sh
. "$GATE_DIR/../config/kit-config.sh"

_policy_int() { # <section> <key> <fallback>
  local sec="$1" key="$2" fallback="$3" file val
  file="${REVIEW_POLICY_FILE:-$GATE_DIR/../../policy/review-policy.toml}"
  if [ -r "$file" ]; then
    val="$(awk -v sec="[$sec]" -v key="$key" '
      { line = $0; sub(/#.*/, "", line); sub(/\r$/, "", line) }
      line ~ /^[[:space:]]*\[/ {
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", line)
        in_sec = (line == sec)
        next
      }
      in_sec {
        eq = index(line, "=")
        if (eq > 0) {
          k = substr(line, 1, eq - 1)
          gsub(/^[[:space:]]+|[[:space:]]+$/, "", k)
          if (k == key) {
            v = substr(line, eq + 1)
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
            print v
            exit
          }
        }
      }' "$file" 2>/dev/null)"
    if [[ "$val" =~ ^[0-9]+$ ]]; then
      echo "$val"
      return 0
    fi
  fi
  echo "$fallback"
}

root="${1:-}"
[ -n "$root" ] || { echo "usage: battery-gate.sh <root> [<base>]" >&2; exit 64; }
base="${2:-}"
if [ -n "$base" ]; then
  base="$(git -C "$root" merge-base HEAD "$base" 2>/dev/null || printf '%s' "$base")"
else
  base="$(_deesc_resolve_base "$root")"
fi
[ -n "$base" ] || { echo RUN; exit 0; }

policy_floor="$(_policy_int size light_max_lines 200)"
split_over="$(_policy_int size split_over_lines 2000)"
floor="${BATTERY_SMALL_FLOOR:-$(KIT_PROJECT_ROOT="$root" kit_config_get battery.size_floor "$policy_floor")}"
[[ "$floor" =~ ^[0-9]+$ ]] || floor="$policy_floor"

excl=(':(exclude)*.md' ':(exclude)docs/verification/**')
lines="$(_deesc_changed_lines "$root" "$base" "${excl[@]}")"
[[ "$lines" =~ ^[0-9]+$ ]] || { echo RUN; exit 0; }
files="$({ git -C "$root" diff --name-only "$base"..HEAD -- . "${excl[@]}"
           git -C "$root" diff --name-only HEAD -- . "${excl[@]}"; } 2>/dev/null | sort -u | grep -c .)"

if [ "$lines" -gt "$split_over" ]; then
  echo "SPLIT: large change ($lines changed lines, $files files; over split_over_lines=$split_over); split before review (policy/review-policy.toml)"
  exit 0
fi

[ -z "$(KIT_FLOOR_SQLI_CARVEOUT=0 bash "$LC" floor "$root" "$base" 2>/dev/null)" ] || { echo RUN; exit 0; }

if [ "$lines" -le "$floor" ]; then
  echo "SKIP: small change ($lines changed lines, $files files); run one light review pass (policy/review-policy.toml [lanes.light]), not the battery"
else
  echo RUN
fi
exit 0
