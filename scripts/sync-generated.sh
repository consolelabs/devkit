#!/usr/bin/env bash
# sync-generated.sh -- check or regenerate all tracked generated files in one pass.
#
#   bash scripts/sync-generated.sh --check [repo-root]
#   bash scripts/sync-generated.sh --fix [repo-root]
#
# Targets (reuses each owning generator; skips any target absent from repo-root):
#   1. docs/reference/FEATURES.md       (lib/registry/feature-registry.sh)
#   2. hooks/codex-hooks.json           (lib/codex/repin.sh)
#   3. integrations/agent-skills/       (lib/registry/agent-skills.sh)
#   4. .cursor/rules/repokit.mdc        (mirror of AGENTS.md with 12-hex sha256 header)
#
# Exit 0 when all targets are in sync (or fixed), 1 when drift remains or a generator fails,
# 64 on usage error.
set -uo pipefail
export LC_ALL=C

usage() {
  echo "usage: sync-generated.sh --check|--fix [repo-root]" >&2
  exit 64
}

MODE=""
case "${1:-}" in
  --check) MODE="check"; shift ;;
  --fix)   MODE="fix";   shift ;;
  -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
  *) usage ;;
esac
[ "$#" -le 1 ] || usage

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT="${1:-$KIT_DIR}"
[ -d "$ROOT" ] || { echo "sync-generated: repo root not found: $ROOT" >&2; exit 2; }
ROOT="$(cd "$ROOT" && pwd)"

sha256_12() {
  local raw
  if command -v shasum >/dev/null 2>&1; then
    raw="$(shasum -a 256 "$1" 2>/dev/null)" || return 1
  elif command -v sha256sum >/dev/null 2>&1; then
    raw="$(sha256sum "$1" 2>/dev/null)" || return 1
  else
    echo "sync-generated: need shasum or sha256sum" >&2
    return 1
  fi
  printf '%s' "${raw%% *}" | cut -c1-12
}

render_cursor_mirror() { # <agents-file> <out-file>
  local agents="$1" out="$2" hash
  hash="$(sha256_12 "$agents")" || return 1
  {
    printf '%s\n' "---"
    printf '%s\n' "description: Team rules for this repo, rendered from AGENTS.md"
    printf '%s\n' "alwaysApply: true"
    printf '%s\n' "---"
    printf '\n'
    printf '<!-- Rendered by Repokit from AGENTS.md (sha256 %s). Edit AGENTS.md, then run repokit init: it renders this file again. -->\n' "$hash"
    printf '\n'
    cat "$agents"
  } > "$out"
}

DRIFTED=""
CHANGED=""
ERRORS=0

note_drift() { DRIFTED="${DRIFTED:+$DRIFTED
}$1"; }
note_changed() { CHANGED="${CHANGED:+$CHANGED
}$1"; }

# 1. docs/reference/FEATURES.md
if [ -f "$ROOT/docs/reference/FEATURES.md" ] && [ -f "$KIT_DIR/lib/registry/feature-registry.sh" ]; then
  if [ "$MODE" = "check" ]; then
    if ! FEATURE_REGISTRY_ROOT="$ROOT" bash "$KIT_DIR/lib/registry/feature-registry.sh" check "$ROOT/docs/reference/FEATURES.md" >/dev/null 2>&1; then
      note_drift "docs/reference/FEATURES.md"
    fi
  else
    out="$(FEATURE_REGISTRY_ROOT="$ROOT" bash "$KIT_DIR/lib/registry/feature-registry.sh" check --fix "$ROOT/docs/reference/FEATURES.md" 2>&1)"
    rc=$?
    if [ "$rc" -ne 0 ]; then
      echo "sync-generated: feature-registry failed:" >&2
      printf '%s\n' "$out" >&2
      ERRORS=$((ERRORS + 1))
    elif case "$out" in *regenerated*) true ;; *) false ;; esac; then
      note_changed "docs/reference/FEATURES.md"
    fi
  fi
fi

# 2. hooks/codex-hooks.json trust pins
if [ -f "$ROOT/hooks/codex-hooks.json" ] && [ -f "$KIT_DIR/lib/codex/repin.sh" ]; then
  if [ "$MODE" = "check" ]; then
    if ! bash "$KIT_DIR/lib/codex/repin.sh" check "$ROOT" >/dev/null 2>&1; then
      note_drift "hooks/codex-hooks.json"
    fi
  else
    out="$(bash "$KIT_DIR/lib/codex/repin.sh" "$ROOT" 2>&1)"
    rc=$?
    if [ "$rc" -ne 0 ]; then
      echo "sync-generated: codex repin failed:" >&2
      printf '%s\n' "$out" >&2
      ERRORS=$((ERRORS + 1))
    elif case "$out" in *repinned*) true ;; *) false ;; esac; then
      note_changed "hooks/codex-hooks.json"
    fi
  fi
fi

# 3. integrations/agent-skills/
if [ -f "$ROOT/integrations/agent-skills/manifest.tsv" ] && [ -f "$KIT_DIR/lib/registry/agent-skills.sh" ]; then
  if [ "$MODE" = "check" ]; then
    if ! bash "$KIT_DIR/lib/registry/agent-skills.sh" check "$ROOT" >/dev/null 2>&1; then
      note_drift "integrations/agent-skills"
    fi
  else
    if ! bash "$KIT_DIR/lib/registry/agent-skills.sh" check "$ROOT" >/dev/null 2>&1; then
      if out="$(bash "$KIT_DIR/lib/registry/agent-skills.sh" generate "$ROOT" 2>&1)"; then
        note_changed "integrations/agent-skills"
      else
        echo "sync-generated: agent-skills generate failed:" >&2
        printf '%s\n' "$out" >&2
        ERRORS=$((ERRORS + 1))
      fi
    fi
  fi
fi

# 4. .cursor/rules/repokit.mdc (Cursor mirror of AGENTS.md)
if [ -f "$ROOT/AGENTS.md" ] && { [ -f "$ROOT/.cursor/rules/repokit.mdc" ] || [ -d "$ROOT/.cursor/rules" ]; }; then
  mdc="$ROOT/.cursor/rules/repokit.mdc"
  tmp_mdc="$(mktemp "${TMPDIR:-/tmp}/kit-sync-mdc.XXXXXX")" || exit 1
  trap 'rm -f "$tmp_mdc"' EXIT
  if render_cursor_mirror "$ROOT/AGENTS.md" "$tmp_mdc"; then
    if [ ! -f "$mdc" ] || ! cmp -s "$tmp_mdc" "$mdc"; then
      if [ "$MODE" = "check" ]; then
        note_drift ".cursor/rules/repokit.mdc"
      else
        mkdir -p "$ROOT/.cursor/rules"
        cp "$tmp_mdc" "$mdc"
        note_changed ".cursor/rules/repokit.mdc"
      fi
    fi
  else
    ERRORS=$((ERRORS + 1))
  fi
fi

if [ "$ERRORS" -ne 0 ]; then
  exit 1
fi

if [ "$MODE" = "check" ]; then
  if [ -n "$DRIFTED" ]; then
    echo "sync-generated: stale generated files (run: bash scripts/sync-generated.sh --fix):" >&2
    while IFS= read -r f; do
      [ -n "$f" ] && echo "  $f" >&2
    done <<EOF
$DRIFTED
EOF
    exit 1
  fi
  echo "sync-generated: all generated files are in sync"
  exit 0
fi

if [ -n "$CHANGED" ]; then
  echo "sync-generated: updated:"
  while IFS= read -r f; do
    [ -n "$f" ] && echo "  $f"
  done <<EOF
$CHANGED
EOF
else
  echo "sync-generated: all generated files already in sync"
fi
exit 0
