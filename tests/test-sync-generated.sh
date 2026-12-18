#!/usr/bin/env bash
# test-sync-generated.sh -- verifies:
#   1. tests/test-meta.sh runs without blocking when the global run-lock is held by a live PID
#      (with negative control proving run_lock_exec blocks on that same lock).
#   2. scripts/sync-generated.sh --check passes on a clean tree, fails naming every drifted
#      generated file on a drifted copy (negative control), and --fix idempotently repairs all four.
#   3. tests/run-all.sh --changed HEAD --list includes the promoted # always: guards; the registry
#      freshness guard is diff-scoped by its # scans: header.
set -uo pipefail
export LC_ALL=C

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SYNC="$KIT_DIR/scripts/sync-generated.sh"

PASS=0
FAIL=0
ok() { echo "  PASS $1"; PASS=$((PASS + 1)); }
no() { echo "  FAIL $1" >&2; FAIL=$((FAIL + 1)); }

TMPD="$(mktemp -d "${TMPDIR:-/tmp}/kit-sync-test.XXXXXX")" || exit 1
HOLDER_PID=""
cleanup() {
  if [ -n "$HOLDER_PID" ]; then
    kill "$HOLDER_PID" 2>/dev/null || true
    wait "$HOLDER_PID" 2>/dev/null || true
  fi
  rm -rf "$TMPD"
}
trap cleanup EXIT

echo "=== 1. test-meta.sh is decoupled from global run-lock ==="
LOCK_DIR="$TMPD/lock"
mkdir -p "$LOCK_DIR"
sleep 120 &
HOLDER_PID=$!
printf '%s\n%s\n%s\n' "$HOLDER_PID" "fake-long-run" "2026-01-01 00:00:00" > "$LOCK_DIR/info"

# Negative control: run_lock_exec itself MUST see the held lock and wait.
PROBE="$TMPD/lock-probe.sh"
cat > "$PROBE" <<EOF
#!/usr/bin/env bash
source "$KIT_DIR/tests/lib/run-lock.sh"
run_lock_exec "\$0" "\$@"
echo "ran"
EOF
chmod +x "$PROBE"
nc_out="$(env -u CI -u KIT_TEST_LOCK_HELD KIT_TEST_LOCK=1 KIT_TEST_LOCK_DIR="$LOCK_DIR" KIT_TEST_LOCK_WAIT=1 KIT_TEST_LOCK_POLL=1 bash "$PROBE" 2>&1)"
case "$nc_out" in
  *"waiting for test lock held by pid $HOLDER_PID"*)
    ok "negative control: run_lock_exec waits on held lock" ;;
  *)
    no "negative control: expected run_lock_exec to wait on pid $HOLDER_PID (got: $nc_out)" ;;
esac

# Positive check: test-meta.sh must complete without waiting on the held lock.
meta_out="$(env -u CI -u KIT_TEST_LOCK_HELD KIT_TEST_LOCK=1 KIT_TEST_LOCK_DIR="$LOCK_DIR" KIT_TEST_LOCK_WAIT=300 KIT_TEST_LOCK_POLL=1 bash "$KIT_DIR/tests/test-meta.sh" 2>&1)"
meta_rc=$?
if [ "$meta_rc" -eq 0 ]; then
  ok "test-meta.sh exits 0 while run-lock is held"
else
  no "test-meta.sh failed while run-lock was held (rc=$meta_rc)"
fi
case "$meta_out" in
  *"waiting for test lock"*)
    no "test-meta.sh waited on the global run-lock" ;;
  *)
    ok "test-meta.sh never waited on the global run-lock" ;;
esac
if [ -f "$LOCK_DIR/info" ] && [ "$(sed -n '1p' "$LOCK_DIR/info")" = "$HOLDER_PID" ]; then
  ok "held run-lock left untouched by test-meta.sh"
else
  no "test-meta.sh disturbed the held run-lock"
fi

echo "=== 2. scripts/sync-generated.sh --check and --fix (with negative controls) ==="
FX="$TMPD/fixture"
mkdir -p "$FX/commands" "$FX/agents" "$FX/skills/demo" "$FX/hooks" "$FX/docs/specs" \
  "$FX/docs/reference" "$FX/tests" "$FX/integrations/agent-skills" "$FX/.cursor/rules"
printf -- '---\ndescription: a stub command\n---\nbody\n' > "$FX/commands/demo.md"
printf -- '---\ndescription: a stub agent\n---\nbody\n' > "$FX/agents/demo-agent.md"
printf -- '---\ndescription: a stub skill\n---\nbody\n' > "$FX/skills/demo/SKILL.md"
printf '#!/bin/bash\n# demo-hook.sh -- a stub hook\n' > "$FX/hooks/demo-hook.sh"
printf '{"hooks":{}}\n' > "$FX/hooks/hooks.json"
printf '{}\n' > "$FX/settings.json"
printf 'demo\tNone\n' > "$FX/integrations/agent-skills/manifest.tsv"
printf '# AGENTS\n\nRule one.\n' > "$FX/AGENTS.md"

# Seed all 4 generated files cleanly.
FEATURE_REGISTRY_ROOT="$FX" bash "$KIT_DIR/lib/registry/feature-registry.sh" generate "$FX/docs/reference/FEATURES.md" >/dev/null
if command -v shasum >/dev/null 2>&1; then
  H_DEMO="$(shasum -a 256 "$FX/hooks/demo-hook.sh" | awk '{print $1}')"
else
  H_DEMO="$(sha256sum "$FX/hooks/demo-hook.sh" | awk '{print $1}')"
fi
printf '{"hooks":{"PreToolUse":[{"hooks":[{"command":"hash_file \\"${PLUGIN_ROOT}/hooks/demo-hook.sh\\" | /usr/bin/grep -q '"'"'^%s '"'"' || exit 2"}]}]}}\n' "$H_DEMO" > "$FX/hooks/codex-hooks.json"
bash "$KIT_DIR/lib/registry/agent-skills.sh" generate "$FX" >/dev/null
bash "$SYNC" --fix "$FX" >/dev/null

if bash "$SYNC" --check "$FX" >/dev/null 2>&1; then
  ok "--check passes on clean fixture"
else
  no "--check should pass on clean fixture"
fi

idem_out="$(bash "$SYNC" --fix "$FX" 2>&1)"
idem_rc=$?
if [ "$idem_rc" -eq 0 ] && case "$idem_out" in *"already in sync"*) true ;; *) false ;; esac; then
  ok "--fix is idempotent on clean fixture"
else
  no "--fix should report already in sync (rc=$idem_rc, out=$idem_out)"
fi

# Negative control: deliberately drift all 4 generated targets.
printf '\n| `stale` | `[X]` | hand-edited row |\n' >> "$FX/docs/reference/FEATURES.md"
printf '# edited\n' >> "$FX/hooks/demo-hook.sh"
printf '# corrupted\n' >> "$FX/integrations/agent-skills/kit-demo/SKILL.md"
printf '\nRule two.\n' >> "$FX/AGENTS.md"

drift_out="$(bash "$SYNC" --check "$FX" 2>&1)"
drift_rc=$?
if [ "$drift_rc" -ne 0 ]; then
  ok "negative control: --check fails on drifted fixture (rc=$drift_rc)"
else
  no "negative control: --check should fail on drifted fixture"
fi
for want in "docs/reference/FEATURES.md" "hooks/codex-hooks.json" "integrations/agent-skills" ".cursor/rules/repokit.mdc"; do
  case "$drift_out" in
    *"$want"*) ok "negative control: --check names $want" ;;
    *) no "negative control: --check missed $want (out: $drift_out)" ;;
  esac
done

fix_out="$(bash "$SYNC" --fix "$FX" 2>&1)"
fix_rc=$?
if [ "$fix_rc" -eq 0 ]; then
  ok "--fix repairs drifted fixture (rc=0)"
else
  no "--fix failed on drifted fixture (rc=$fix_rc, out=$fix_out)"
fi
for want in "docs/reference/FEATURES.md" "hooks/codex-hooks.json" "integrations/agent-skills" ".cursor/rules/repokit.mdc"; do
  case "$fix_out" in
    *"$want"*) ok "--fix reports updated $want" ;;
    *) no "--fix did not report $want (out: $fix_out)" ;;
  esac
done

if bash "$SYNC" --check "$FX" >/dev/null 2>&1; then
  ok "--check passes after --fix"
else
  no "--check still failing after --fix"
fi

if bash "$SYNC" --check "$KIT_DIR" >/dev/null 2>&1; then
  ok "--check passes on live repo"
else
  no "--check failed on live repo"
fi

echo "=== 3. run-all.sh --changed HEAD --list includes promoted always-on guards ==="
# CI and KIT_RUN_ALL unset: with either set, an empty diff falls back to every suite and the check passes vacuously.
list_out="$(env -u CI -u KIT_RUN_ALL KIT_TEST_LOCK=0 bash "$KIT_DIR/tests/run-all.sh" --changed HEAD --list 2>&1)"
for suite in test-mktemp-template-guard test-reserved-config-guard; do
  case "$list_out" in
    *"$suite"*) ok "run-all --changed HEAD --list includes $suite" ;;
    *) no "run-all --changed HEAD --list missing $suite" ;;
  esac
done
# The registry guard is diff-scoped: its # scans: header picks it for a registry input or hooks/ edit.
reg_head="$(sed -n '2,3p' "$KIT_DIR/tests/test-registry-freshness-guard.sh")"
case "$reg_head" in
  "# scans: "*hooks/*) ok "test-registry-freshness-guard is diff-scoped by its # scans: header" ;;
  *) no "test-registry-freshness-guard header lost its # scans: line: $reg_head" ;;
esac

echo ""
echo "=== $PASS passed, $FAIL failed ==="
[ "$FAIL" -eq 0 ]
