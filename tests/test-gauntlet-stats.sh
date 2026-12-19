#!/usr/bin/env bash
# test-gauntlet-stats.sh -- pins the gauntlet corpus manifest and lib/gauntlet/stats.sh's
# unpacked-corpus report. Run: bash tests/test-gauntlet-stats.sh
set -uo pipefail
KIT_DIR="$(cd "$(dirname "$0")/.." && pwd)"

PASS=0; FAIL=0; TOTAL=0
RED='\033[0;31m'; GREEN='\033[0;32m'; NC='\033[0m'
assert() { TOTAL=$((TOTAL+1)); if [ "$2" -eq 0 ]; then echo -e "  ${GREEN}PASS${NC} $1"; PASS=$((PASS+1)); else echo -e "  ${RED}FAIL${NC} $1 ${3:-}"; FAIL=$((FAIL+1)); fi; }
TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1; TMPS=("$TMPROOT")
_mk() { local d; d="$(mktemp -d "$TMPROOT/kit.XXXXXX")" || return 1; printf '%s' "$d"; }
cleanup() { local d; for d in "${TMPS[@]:-}"; do [ -n "$d" ] && rm -rf "$d" 2>/dev/null; done; }
trap cleanup EXIT

echo "=== gauntlet corpus + stats.sh pins ==="

# Corpus-out: bulk transcripts live in a release asset described by CORPUS.md. stats.sh
#    must say so when none are unpacked, and stay quiet when one is.
CORPUS="$KIT_DIR/docs/verification/gauntlet/CORPUS.md"
[ -f "$CORPUS" ] && rc=0 || rc=1; assert "CORPUS.md exists" "$rc"
grep -qE 'Asset sha256 \| `[0-9a-f]{64}`' "$CORPUS"; assert "CORPUS.md carries the asset sha256" $?
grep -q 'gh release download' "$CORPUS" && grep -q 'tar -xzf' "$CORPUS"; assert "CORPUS.md carries fetch and unpack steps" $?
TRACKED_MOVED=0
while IFS= read -r p; do
  git -C "$KIT_DIR" ls-files --error-unmatch "docs/verification/gauntlet/$p" >/dev/null 2>&1 && TRACKED_MOVED=$((TRACKED_MOVED+1))
done < <(sed -nE 's/^\| `([^`]+)` \| `[0-9a-f]{64}` \| [0-9]+ \|$/\1/p' "$CORPUS")
[ "$TRACKED_MOVED" -eq 0 ] && rc=0 || rc=1; assert "no file listed in CORPUS.md is tracked in git ($TRACKED_MOVED)" "$rc"
SR="$(_mk)"; mkdir -p "$SR/docs/verification/gauntlet/2026-09-01-corpus-x/round-1"
printf '| Probe | claude |\n[[QL-VERDICT round=1 clean=true findings=0]]\n' > "$SR/docs/verification/gauntlet/2026-09-01-corpus-x/ROUNDS.md"
SOUT="$(cd "$SR" && bash "$KIT_DIR/lib/gauntlet/stats.sh" 2>&1)"; SRC=$?
[ "$SRC" -eq 0 ] && grep -q 'corpus not unpacked' <<<"$SOUT"; assert "stats.sh reports an unpacked-corpus gap and still renders" $?
printf '{"type":"result"}\n' > "$SR/docs/verification/gauntlet/2026-09-01-corpus-x/round-1/transcript.jsonl"
SOUT="$(cd "$SR" && bash "$KIT_DIR/lib/gauntlet/stats.sh" 2>&1)"
! grep -q 'corpus not unpacked' <<<"$SOUT"; assert "stats.sh is quiet when a transcript is present" $?

echo ""
echo "=== $PASS/$TOTAL passed ==="
[ "$FAIL" -eq 0 ]
