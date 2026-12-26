#!/usr/bin/env bash
# test-review-policy.sh -- validate policy/review-policy.toml schema, values, negative controls,
# docs/standards/review.md, skills/blast-radius/SKILL.md, command/doc wiring, and install deployment.
set -uo pipefail

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$KIT_DIR" || exit 1

TEST_TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/kit-suite.XXXXXX")" || exit 1
trap 'rm -rf "${TEST_TMP_ROOT:?}"' EXIT
export TMPDIR="$TEST_TMP_ROOT"
export KIT_CONFIG_OPERATOR="$TEST_TMP_ROOT/no-operator-config"
unset XDG_STATE_HOME XDG_CACHE_HOME XDG_CONFIG_HOME

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$1"; }
check() {
  local label="$1"
  shift
  if "$@"; then ok "$label"; else bad "$label"; fi
}

POLICY="${REVIEW_POLICY_FILE:-$KIT_DIR/policy/review-policy.toml}"
VALIDATOR="$TEST_TMP_ROOT/validate_policy.py"

cat >"$VALIDATOR" <<'PY'
import sys

try:
    import tomllib
except ModuleNotFoundError:
    try:
        import tomli as tomllib
    except ModuleNotFoundError:
        print("FAIL: python3 requires tomllib (Python 3.11+) or tomli to parse TOML", file=sys.stderr)
        sys.exit(2)


def require_table(obj, path):
    if not isinstance(obj, dict):
        raise ValueError(f"{path}: expected table, got {type(obj).__name__}")
    return obj


def require_key(tbl, key, path):
    if key not in tbl:
        raise ValueError(f"{path}.{key}: missing required key")
    return tbl[key]


def require_int(val, path, min_val=None):
    # type(val) is int rejects booleans because bool subclasses int in Python.
    if type(val) is not int:
        raise ValueError(f"{path}: expected int, got {type(val).__name__}")
    if min_val is not None and val < min_val:
        raise ValueError(f"{path}: expected >= {min_val}, got {val}")
    return val


def require_bool(val, path):
    if type(val) is not bool:
        raise ValueError(f"{path}: expected bool, got {type(val).__name__}")
    return val


def require_str_list(val, path):
    if type(val) is not list:
        raise ValueError(f"{path}: expected list of non-empty strings, got {type(val).__name__}")
    if len(val) == 0:
        raise ValueError(f"{path}: list must not be empty")
    for idx, item in enumerate(val):
        if type(item) is not str or not item.strip():
            raise ValueError(f"{path}[{idx}]: expected non-empty str, got {type(item).__name__}")
    return val


def validate(data, check_exact=False):
    require_table(data, "<root>")
    version = require_int(require_key(data, "version", "<root>"), "version", 1)

    size = require_table(require_key(data, "size", "<root>"), "size")
    light_max = require_int(require_key(size, "light_max_lines", "size"), "size.light_max_lines", 1)
    split_over = require_int(require_key(size, "split_over_lines", "size"), "size.split_over_lines", 1)
    if split_over <= light_max:
        raise ValueError(f"size.split_over_lines ({split_over}) must be > size.light_max_lines ({light_max})")

    rounds = require_table(require_key(data, "rounds", "<root>"), "rounds")
    rounds_max = require_int(require_key(rounds, "max", "rounds"), "rounds.max", 1)

    lanes = require_table(require_key(data, "lanes", "<root>"), "lanes")
    mech = require_table(require_key(lanes, "mechanical", "lanes"), "lanes.mechanical")
    mech_kinds = require_str_list(require_key(mech, "kinds", "lanes.mechanical"), "lanes.mechanical.kinds")

    light = require_table(require_key(lanes, "light", "lanes"), "lanes.light")
    light_rev = require_int(require_key(light, "reviewers", "lanes.light"), "lanes.light.reviewers", 1)
    light_sub = require_bool(require_key(light, "subagents", "lanes.light"), "lanes.light.subagents")
    light_other = require_bool(require_key(light, "other_provider", "lanes.light"), "lanes.light.other_provider")

    full = require_table(require_key(lanes, "full", "lanes"), "lanes.full")
    full_rev = require_int(require_key(full, "reviewers", "lanes.full"), "lanes.full.reviewers", 1)
    full_other = require_bool(require_key(full, "other_provider", "lanes.full"), "lanes.full.other_provider")
    full_always = require_str_list(require_key(full, "always_full", "lanes.full"), "lanes.full.always_full")

    blockers = require_table(require_key(data, "blockers", "<root>"), "blockers")
    blocker_kinds = require_str_list(require_key(blockers, "kinds", "blockers"), "blockers.kinds")

    easy = require_table(require_key(data, "easy", "<root>"), "easy")
    easy_max = require_int(require_key(easy, "max_minutes", "easy"), "easy.max_minutes", 1)

    builder_target = require_int(require_key(size, "builder_target_lines", "size"), "size.builder_target_lines", 1)
    if not (light_max < builder_target <= split_over):
        raise ValueError(f"size.builder_target_lines ({builder_target}) must be > light_max_lines and <= split_over_lines")

    reviewers = require_table(require_key(data, "reviewers", "<root>"), "reviewers")
    for role in ("gemini", "claude_light", "claude_full"):
        entry = require_table(require_key(reviewers, role, "reviewers"), f"reviewers.{role}")
        for field in ("agent", "model"):
            val = require_key(entry, field, f"reviewers.{role}")
            if type(val) is not str or not val.strip():
                raise ValueError(f"reviewers.{role}.{field}: expected non-empty str")
    require_str_list(require_key(reviewers, "never", "reviewers"), "reviewers.never")
    pick_rule = require_key(reviewers, "pick_rule", "reviewers")
    if type(pick_rule) is not str or not pick_rule.strip():
        raise ValueError("reviewers.pick_rule: expected non-empty str")

    shape = require_table(require_key(data, "review_shape", "<root>"), "review_shape")
    for field in ("default", "agentic_when_verdict"):
        val = require_key(shape, field, "review_shape")
        if type(val) is not str or not val.strip():
            raise ValueError(f"review_shape.{field}: expected non-empty str")
    agentic_for = require_str_list(require_key(shape, "agentic_for", "review_shape"), "review_shape.agentic_for")

    independence = require_key(shape, "independence", "review_shape")
    if independence not in ("provider", "session"):
        raise ValueError(f"review_shape.independence: expected 'provider' or 'session', got {independence!r}")

    same = require_table(require_key(shape, "same_family", "review_shape"), "review_shape.same_family")
    require_int(require_key(same, "max_lines", "review_shape.same_family"), "review_shape.same_family.max_lines", 1)

    spec = require_table(require_key(data, "spec", "<root>"), "spec")
    require_bool(require_key(spec, "acceptance_commands_required", "spec"), "spec.acceptance_commands_required")

    if check_exact:
        expected = [
            ("version", version, 1),
            ("size.light_max_lines", light_max, 200),
            ("size.split_over_lines", split_over, 2000),
            ("rounds.max", rounds_max, 2),
            ("lanes.mechanical.kinds", mech_kinds, ["docs", "format", "lockfile", "generated", "merge-main-only"]),
            ("lanes.light.reviewers", light_rev, 1),
            ("lanes.light.subagents", light_sub, False),
            ("lanes.light.other_provider", light_other, True),
            ("lanes.full.reviewers", full_rev, 1),
            ("lanes.full.other_provider", full_other, True),
            ("lanes.full.always_full", full_always, ["security", "money", "deletion", "live-system"]),
            ("blockers.kinds", blocker_kinds, ["failing-test", "prod-break", "data-loss", "security-hole"]),
            ("easy.max_minutes", easy_max, 10),
            ("size.builder_target_lines", builder_target, 2000),
            ("spec.acceptance_commands_required", spec["acceptance_commands_required"], True),
            ("review_shape.default", shape["default"], "packed"),
            ("review_shape.same_family", (same["role"], same["max_lines"]), ("claude_same", 200)),
            ("reviewers.claude_same", reviewers["claude_same"], {"agent": "claude", "model": "sonnet", "effort": "high"}),
            ("reviewers.claude_full", reviewers["claude_full"], {"agent": "claude", "model": "opus", "effort": "high"}),
            ("review_shape.agentic_for", agentic_for, ["security", "money", "deletion", "live-system"]),
            ("review_shape.agentic_when_verdict", shape["agentic_when_verdict"], "NEEDS_CONTEXT"),
        ]
        for path, got, want in expected:
            if got != want:
                raise ValueError(f"{path}: expected {want!r}, got {got!r}")


def main():
    if len(sys.argv) < 2:
        print("usage: validate_policy.py <path> [--exact]", file=sys.stderr)
        sys.exit(2)
    path = sys.argv[1]
    exact = "--exact" in sys.argv[2:]
    try:
        with open(path, "rb") as fh:
            data = tomllib.load(fh)
        validate(data, check_exact=exact)
    except Exception as exc:
        print(f"INVALID: {exc}", file=sys.stderr)
        sys.exit(1)
    print(f"OK: {path}")


if __name__ == "__main__":
    main()
PY

echo "=== Policy schema and exact contract ==="
check "policy/review-policy.toml exists" test -f "$POLICY"
check "policy/review-policy.toml passes strict schema and exact contract values" \
  python3 "$VALIDATOR" "$POLICY" --exact

echo "=== Policy negative controls ==="
nc_expect_fail() { # <label> <expected-substring> <python-mutator>
  local label="$1" want="$2" mut="$3" tmp="$TEST_TMP_ROOT/mut.toml" out rc
  python3 - "$POLICY" "$tmp" "$mut" <<'PY' || { bad "$label (could not build fixture)"; return; }
import sys
src, dst, expr = sys.argv[1], sys.argv[2], sys.argv[3]
text = open(src, "r", encoding="utf-8").read()
ns = {"text": text}
exec(expr, ns)
open(dst, "w", encoding="utf-8").write(ns["text"])
PY
  out="$(python3 "$VALIDATOR" "$tmp" 2>&1)"
  rc=$?
  if [ "$rc" -ne 0 ] && grep -qF -- "$want" <<<"$out"; then
    ok "$label ($out)"
  else
    bad "$label (rc=$rc, want '$want', got '$out')"
  fi
}

nc_expect_fail "missing top-level version fails" "version: missing required key" \
  'text = text.replace("version = 1\n", "", 1)'
nc_expect_fail "missing rounds.max fails" "rounds.max: missing required key" \
  'text = text.replace("max = 2", "", 1)'
nc_expect_fail "missing lanes.light.subagents fails" "lanes.light.subagents: missing required key" \
  'text = text.replace("subagents = false", "", 1)'
nc_expect_fail "missing blockers.kinds fails" "blockers.kinds: missing required key" \
  'text = "\n".join(l for l in text.splitlines() if not l.startswith("kinds = [\"failing-test\"")) + "\n"'
nc_expect_fail "string for int (light_max_lines) fails" "size.light_max_lines: expected int, got str" \
  'text = text.replace("light_max_lines = 200", "light_max_lines = \"200\"", 1)'
nc_expect_fail "bool for int (rounds.max) fails" "rounds.max: expected int, got bool" \
  'text = text.replace("max = 2", "max = true", 1)'
nc_expect_fail "int for bool (lanes.light.subagents) fails" "lanes.light.subagents: expected bool, got int" \
  'text = text.replace("subagents = false", "subagents = 1", 1)'
nc_expect_fail "string for list (lanes.mechanical.kinds) fails" "lanes.mechanical.kinds: expected list" \
  'text = text.replace("[\"docs\", \"format\", \"lockfile\", \"generated\", \"merge-main-only\"]", "\"docs\"", 1)'
nc_expect_fail "int inside string list fails" "lanes.mechanical.kinds[1]: expected non-empty str, got int" \
  'text = text.replace("\"format\"", "42", 1)'
nc_expect_fail "split_over_lines <= light_max_lines fails" "must be > size.light_max_lines" \
  'text = text.replace("split_over_lines = 2000", "split_over_lines = 100", 1)'
nc_expect_fail "empty blockers.kinds list fails" "blockers.kinds: list must not be empty" \
  'text = text.replace("[\"failing-test\", \"prod-break\", \"data-loss\", \"security-hole\"]", "[]", 1)'
nc_expect_fail "missing reviewers.pick_rule fails" "reviewers.pick_rule: missing required key" \
  'text = "\n".join(l for l in text.splitlines() if not l.startswith("pick_rule")) + "\n"'
nc_expect_fail "missing spec.acceptance_commands_required fails" "spec.acceptance_commands_required: missing required key" \
  'text = "\n".join(l for l in text.splitlines() if not l.startswith("acceptance_commands_required")) + "\n"'
nc_expect_fail "builder_target_lines over split_over_lines fails" "size.builder_target_lines" \
  'text = text.replace("builder_target_lines = 2000", "builder_target_lines = 3000", 1)'
nc_expect_fail "missing review_shape.default fails" "review_shape.default: missing required key" \
  'text = text.replace("default = \"packed\"", "", 1)'
nc_expect_fail "missing review_shape.independence fails" "review_shape.independence: missing required key" \
  'text = "\n".join(l for l in text.splitlines() if not l.startswith("independence")) + "\n"'
nc_expect_fail "unknown review_shape.independence fails" "review_shape.independence: expected" \
  'import re; text = re.sub(r"(?m)^independence = \"\w+\"", "independence = \"nobody\"", text)'
for mode in session provider; do # the maintainer switches with this one line
  sed -E "s/^independence = \"[a-z]+\"/independence = \"$mode\"/" "$POLICY" >"$TEST_TMP_ROOT/switch.toml"
  check "review_shape.independence may be $mode" python3 "$VALIDATOR" "$TEST_TMP_ROOT/switch.toml" --exact
done
nc_expect_fail "malformed TOML fails" "INVALID:" \
  'text = text + "\n[broken\n"'

echo "=== Standard doc and blast-radius skill ==="
has_dash() { grep -qF -e $'\xe2\x80\x94' -e $'\xe2\x80\x93' "$1"; }
STD="$KIT_DIR/docs/standards/review.md"
SKILL="$KIT_DIR/.agents/skills/blast-radius/SKILL.md"

check "docs/standards/review.md exists" test -f "$STD"
check "docs/standards/review.md has no em or en dashes" bash -c '! grep -qF -e "$1" -e "$2" "$3"' _ $'\xe2\x80\x94' $'\xe2\x80\x93' "$STD"
for term in "policy/review-policy.toml" "14 to 20 Dec" "under 1%" "2 to 3" "4 of 7" \
  "mechanical" "light" "full" "failing-test" "prod-break" "data-loss" "security-hole" \
  "round 2" "easy path" "wide-rename" "gstack" "pstack" "superpowers" "compound-engineering" \
  "Software Engineering at Google" "Parallel Change" "ast-grep" "Comby" "OpenRewrite"; do
  grep -qiF -- "$term" "$STD" && ok "review.md mentions '$term'" || bad "review.md missing '$term'"
done

check ".agents/skills/blast-radius/SKILL.md exists" test -f "$SKILL"
SKILL_LINES="$(wc -l <"$SKILL" | tr -d ' ')"
check "blast-radius SKILL.md is under 120 lines (got $SKILL_LINES)" test "$SKILL_LINES" -lt 120
if has_dash "$SKILL"; then bad "blast-radius SKILL.md contains em or en dash"; else ok "blast-radius SKILL.md has no em or en dashes"; fi
for term in "said-so" "pointed-at-line" "walked-the-case" "ran-it" "reproduced-live" \
  "Stopped at:" "expand and contract" "ast-grep" "Comby" "split_over_lines" \
  "pstack" "Software Engineering at Google"; do
  grep -qiF -- "$term" "$SKILL" && ok "blast-radius SKILL.md mentions '$term'" || bad "blast-radius SKILL.md missing '$term'"
done

echo "=== Wiring into commands and docs ==="
for f in commands/review.md commands/review-team.md commands/final-review.md \
  commands/execute.md commands/verify.md docs/patterns/review-fix-loop.md \
  docs/reference/worker-spec-template.md docs/MANUAL.md docs/guides/review.md docs/WORKFLOW.md; do
  grep -qF "policy/review-policy.toml" "$KIT_DIR/$f" \
    && ok "$f references policy/review-policy.toml" \
    || bad "$f missing policy/review-policy.toml reference"
done
! grep -qF "Floor: 150" "$KIT_DIR/commands/final-review.md" \
  && ok "commands/final-review.md has no hardcoded Floor: 150" \
  || bad "commands/final-review.md still has Floor: 150"
! grep -qF "default 3" "$KIT_DIR/commands/verify.md" \
  && ok "commands/verify.md quality-loop has no hardcoded default 3" \
  || bad "commands/verify.md still has default 3"

echo "=== install.sh full copy and uninstall ==="
H="$TEST_TMP_ROOT/install-home"
mkdir -p "$H/.claude"
if HOME="$H" CLAUDE_DIR="$H/.claude" bash "$KIT_DIR/install.sh" >"$TEST_TMP_ROOT/install.log" 2>&1; then
  ok "install.sh full mode exits 0"
else
  bad "install.sh full mode failed (see log)"
  tail -n 20 "$TEST_TMP_ROOT/install.log"
fi
check "full install copies policy/review-policy.toml" test -f "$H/.claude/devkit/policy/review-policy.toml"
check "full install copies docs/standards/review.md" test -f "$H/.claude/devkit/docs/standards/review.md"
if HOME="$H" CLAUDE_DIR="$H/.claude" bash "$KIT_DIR/install.sh" --uninstall >"$TEST_TMP_ROOT/uninstall.log" 2>&1; then
  ok "install.sh --uninstall exits 0"
else
  bad "install.sh --uninstall failed"
fi
check "uninstall removes policy/" test ! -e "$H/.claude/devkit/policy"
check "uninstall removes docs/standards/" test ! -e "$H/.claude/devkit/docs/standards"

printf '\ntest-review-policy.sh: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
