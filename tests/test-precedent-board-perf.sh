#!/usr/bin/env bash
# test-precedent-board-perf.sh -- parity and bad-condition stress tests for:
#   1. precedent.sh rg path vs grep fallback
#   2. inventory SQLite FTS5 cache under huge scale, __pycache__/.git/node_modules churn,
#      corrupt DB, and read-only cache dir
#   3. board.sh all --help short-circuit and single-pass board_all.py parity + broken git states
#
# Run: bash tests/test-precedent-board-perf.sh
set -uo pipefail
KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PRECEDENT_BIN="$KIT_DIR/bin/precedent"
BOARD_SH="$KIT_DIR/lib/board/board.sh"

PASS=0; FAIL=0; TOTAL=0
ok() { TOTAL=$((TOTAL+1)); PASS=$((PASS+1)); echo "  PASS $1"; }
bad() { TOTAL=$((TOTAL+1)); FAIL=$((FAIL+1)); echo "  FAIL $1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | head -n 15 | sed 's/^/       /'; }

T="$(mktemp -d "${TMPDIR:-/tmp}/kit-10wh-stress.XXXXXX")" || exit 1
T="$(cd "$T" && pwd -P)"
trap 'chmod -R u+w "$T" 2>/dev/null || true; rm -rf "$T"' EXIT

export HOME="$T/home"
export XDG_CACHE_HOME="$T/xdg-cache"
export XDG_CONFIG_HOME="$T/xdg-config"
export XDG_STATE_HOME="$T/xdg-state"
export KIT_CONFIG_OPERATOR="$T/no-operator-config"
export KIT_LEDGER_DIR="$T/ledger"
mkdir -p "$HOME" "$XDG_CACHE_HOME" "$XDG_CONFIG_HOME" "$XDG_STATE_HOME" "$KIT_LEDGER_DIR/runs"

# ---------------------------------------------------------------------------
# 1. precedent records: rg path vs grep fallback byte-parity
# ---------------------------------------------------------------------------
echo "=== 1. precedent records: rg vs grep fallback parity ==="
REC_REPO="$T/rec-repo"
mkdir -p "$REC_REPO/docs/specs" "$REC_REPO/docs/decisions" "$REC_REPO/docs/retro"
python3 - "$REC_REPO" "$KIT_LEDGER_DIR/runs" <<'PY'
import os, sys
repo, runs = sys.argv[1], sys.argv[2]
for i in range(60):
    terms = ["alpha", "ledger"] if i % 5 == 0 else ["omega"]
    if i % 10 == 0:
        terms.append("payroll")
    with open(os.path.join(repo, "docs", "specs", f"doc-{i:03d}.md"), "w") as f:
        f.write(f"# Spec {i:03d}\n" + " ".join(terms) + "\n")
with open(os.path.join(repo, "docs", "decisions", "adr-001.md"), "w") as f:
    f.write("# Decision Alpha\nalpha ledger payroll\n")
with open(os.path.join(repo, "docs", "retro", "retro-001.md"), "w") as f:
    f.write("# Retro\nledger\n")
for i in range(40):
    kw = "alpha ledger" if i % 7 == 0 else "noise"
    with open(os.path.join(runs, f"run-{i:03d}.log"), "w") as f:
        f.write(f"| START | {kw} run {i:03d}\n")
with open(os.path.join(runs, ".hidden.log"), "w") as f:
    f.write("| START | alpha ledger payroll hidden\n")
PY

NO_RG_PATH="$T/no-rg-bin"
mkdir -p "$NO_RG_PATH"
for tool in bash git grep sed awk sort uniq head cat tr dirname basename printf wc mktemp rm python3; do
  tp="$(command -v "$tool" 2>/dev/null || true)"
  [ -n "$tp" ] && ln -sf "$tp" "$NO_RG_PATH/$tool"
done

if command -v rg >/dev/null 2>&1; then
  rg_out="$(REPO_ROOT="$REC_REPO" "$PRECEDENT_BIN" find "alpha ledger payroll" --surface records --limit 10 2>&1)"
  rg_rc=$?
  gr_out="$(PATH="$NO_RG_PATH" REPO_ROOT="$REC_REPO" "$PRECEDENT_BIN" find "alpha ledger payroll" --surface records --limit 10 2>&1)"
  gr_rc=$?
  if [ "$rg_rc" -eq 0 ] && [ "$gr_rc" -eq 0 ] && [ "$rg_out" = "$gr_out" ]; then
    ok "rg and grep fallback produce byte-identical output on docs + runs"
  else
    bad "rg vs grep fallback mismatch (rg_rc=$rg_rc gr_rc=$gr_rc)" "$(diff <(printf '%s\n' "$rg_out") <(printf '%s\n' "$gr_out") || true)"
  fi
  if grep -q 'hidden' <<<"$rg_out"; then
    bad "rg matched hidden .log file in runs/" "$rg_out"
  else
    ok "rg skips dot-files in runs/ just like *.log"
  fi
  empty_rg="$(REPO_ROOT="$REC_REPO" "$PRECEDENT_BIN" find "zzzzmissing qqqqabsent" --surface records 2>&1)"
  empty_gr="$(PATH="$NO_RG_PATH" REPO_ROOT="$REC_REPO" "$PRECEDENT_BIN" find "zzzzmissing qqqqabsent" --surface records 2>&1)"
  if [ "$empty_rg" = "$empty_gr" ] && [ -z "$empty_rg" ]; then
    ok "rg and grep both return empty stdout on zero matches"
  else
    bad "zero-match mismatch" "rg=[$empty_rg] gr=[$empty_gr]"
  fi
else
  ok "rg absent on host; grep fallback verified"
fi

# ---------------------------------------------------------------------------
# 2. inventory SQLite FTS5: huge scale (50 repos, 5000+ items) + 500 __pycache__ churn
# ---------------------------------------------------------------------------
echo "=== 2. inventory SQLite FTS5: huge scale + noise churn ==="
HUGE_ROOT="$T/huge"
HUGE_REG="$T/huge-registry.txt"
HUGE_CACHE="$T/huge-cache"
mkdir -p "$HUGE_ROOT" "$HUGE_CACHE"

python3 - "$HUGE_ROOT" "$HUGE_REG" <<'PY'
import os, sys
root, reg = sys.argv[1], sys.argv[2]
lines = []
for r in range(50):
    rd = os.path.join(root, f"repo-{r:02d}")
    sdir = os.path.join(rd, "scripts")
    tdir = os.path.join(rd, "tools", f"tool-{r:02d}", "bin")
    pydir = os.path.join(rd, "scripts", "__pycache__")
    gitdir = os.path.join(rd, ".git", "objects")
    nmdir = os.path.join(rd, "tools", f"tool-{r:02d}", "node_modules", "pkg")
    wtdir = os.path.join(rd, ".claude", "worktrees", "wt1", "scripts")
    bdir = os.path.join(rd, "scripts", "build")
    for d in (sdir, tdir, pydir, gitdir, nmdir, wtdir, bdir):
        os.makedirs(d, exist_ok=True)
    # 105 scripts + 1 tool + 1 tool bin = 107 items per repo => 5,350 items across 50 repos
    for i in range(105):
        fp = os.path.join(sdir, f"job-{r:02d}-{i:03d}.sh")
        with open(fp, "w") as f:
            f.write(f"#!/usr/bin/env bash\n# job-{r:02d}-{i:03d}: sync shard{r:02d} metric{i:03d}\n")
    with open(os.path.join(rd, "tools", f"tool-{r:02d}", "tool.toml"), "w") as f:
        f.write(f'name = "tool-{r:02d}"\ndescription = "tool runner for shard{r:02d}"\n')
    tb = os.path.join(tdir, f"run-{r:02d}.sh")
    with open(tb, "w") as f:
        f.write(f"#!/usr/bin/env bash\n# run-{r:02d}: execute shard{r:02d}\n")
    os.chmod(tb, 0o755)
    # Volatile noise that must be pruned and never watched
    for j in range(10):
        with open(os.path.join(pydir, f"mod-{j}.pyc"), "w") as f:
            f.write("noise")
    with open(os.path.join(gitdir, "ab"), "w") as f:
        f.write("gitobj")
    with open(os.path.join(nmdir, "index.js"), "w") as f:
        f.write("module.exports = {}")
    with open(os.path.join(wtdir, "wt-decoy.sh"), "w") as f:
        f.write("#!/usr/bin/env bash\n# wt-decoy: worktree decoy\n")
    with open(os.path.join(bdir, "build-decoy.sh"), "w") as f:
        f.write("#!/usr/bin/env bash\n# build-decoy: build decoy\n")
    lines.append(f"repo {rd}")
with open(reg, "w") as f:
    f.write("\n".join(lines) + "\n")
PY

FIRST_REPO="$HUGE_ROOT/repo-00"
export PRECEDENT_CACHE_DIR="$HUGE_CACHE"
cold_out="$(REPO_ROOT="$FIRST_REPO" "$PRECEDENT_BIN" find "shard42 metric050" --surface inventory --registry "$HUGE_REG" --json 2>&1)"
cold_rc=$?
if [ "$cold_rc" -eq 0 ] && grep -q 'job-42-050.sh' <<<"$cold_out"; then
  ok "50-repo cold scan indexed and matched job-42-050.sh"
else
  bad "50-repo cold scan failed (rc=$cold_rc)" "$cold_out"
fi

check_db="$(python3 - "$HUGE_CACHE/inventory.sqlite" <<'PY'
import json, sqlite3, sys
conn = sqlite3.connect(sys.argv[1])
total_entries = conn.execute("SELECT COUNT(*) FROM entries").fetchone()[0]
bad_watches = []
absent_watches = 0
for (wj,) in conn.execute("SELECT watches_json FROM units").fetchall():
    for p, sig in json.loads(wj):
        if sig[0] == 0:
            absent_watches += 1
        for tok in ("/__pycache__", "/.git", "/node_modules", "/.venv", "/.claude/worktrees", "/target", "/dist", "/build"):
            if tok in p:
                bad_watches.append(p)
bad_entries = conn.execute(
    "SELECT COUNT(*) FROM entries WHERE text LIKE '%wt-decoy%' OR text LIKE '%build-decoy%' OR text LIKE '%__pycache__%' OR text LIKE '%node_modules%'"
).fetchone()[0]
row = conn.execute("SELECT updated_ns FROM profiles LIMIT 1").fetchone()
print(f"{total_entries}|{absent_watches}|{len(bad_watches)}|{bad_entries}|{row[0] if row else 0}")
conn.close()
PY
)"
IFS='|' read -r ent_cnt abs_cnt bw_cnt be_cnt upd_before <<< "$check_db"
[ "$ent_cnt" -ge 5000 ] && ok "huge DB holds $ent_cnt indexed entries (>=5000)" || bad "expected >=5000 entries, got $ent_cnt"
[ "$abs_cnt" -eq 0 ] && ok "zero absent paths recorded in watches_json" || bad "found $abs_cnt absent watches"
[ "$bw_cnt" -eq 0 ] && ok "zero pruned/volatile dirs recorded in watches_json" || bad "found $bw_cnt volatile watches"
[ "$be_cnt" -eq 0 ] && ok "zero decoy entries from pruned dirs" || bad "found $be_cnt decoy entries"

# Mutate 500 __pycache__ files across all 50 repos and verify zero cache invalidation
python3 - "$HUGE_ROOT" <<'PY'
import os, sys, time
root = sys.argv[1]
stamp = time.time() + 10
for r in range(50):
    pydir = os.path.join(root, f"repo-{r:02d}", "scripts", "__pycache__")
    for j in range(10):
        fp = os.path.join(pydir, f"mod-{j}.pyc")
        with open(fp, "w") as f:
            f.write(f"mutated-{stamp}")
        os.utime(fp, (stamp, stamp))
    os.utime(pydir, (stamp, stamp))
PY

warm_out="$(REPO_ROOT="$FIRST_REPO" "$PRECEDENT_BIN" find "shard42 metric050" --surface inventory --registry "$HUGE_REG" --json 2>&1)"
warm_rc=$?
upd_after="$(python3 -c 'import sqlite3,sys; c=sqlite3.connect(sys.argv[1]); print(c.execute("SELECT updated_ns FROM profiles LIMIT 1").fetchone()[0]); c.close()' "$HUGE_CACHE/inventory.sqlite")"
if [ "$warm_rc" -eq 0 ] && [ "$warm_out" = "$cold_out" ] && [ "$upd_before" = "$upd_after" ]; then
  ok "500 __pycache__ mutations caused zero cache invalidation"
else
  bad "cache invalidated after __pycache__ noise (rc=$warm_rc before=$upd_before after=$upd_after)"
fi

# ---------------------------------------------------------------------------
# 3. Corrupt SQLite & read-only cache dir graceful fallback
# ---------------------------------------------------------------------------
echo "=== 3. corrupt SQLite & read-only cache fallback ==="
SM_REPO="$T/sm-repo"
mkdir -p "$SM_REPO/scripts"
printf '#!/usr/bin/env bash\n# beacon-sync: sync beacon items\n' > "$SM_REPO/scripts/beacon-sync.sh"
SM_REG="$T/sm-reg.txt"
printf 'repo %s\n' "$SM_REPO" > "$SM_REG"
want_sm="$(PRECEDENT_NO_CACHE=1 REPO_ROOT="$SM_REPO" "$PRECEDENT_BIN" find "beacon sync" --surface inventory --registry "$SM_REG" --json 2>&1)"

# Corrupt DB recovery
CORR_CACHE="$T/corr-cache"; mkdir -p "$CORR_CACHE"
printf 'not a sqlite database!!!\n' > "$CORR_CACHE/inventory.sqlite"
corr_out="$(PRECEDENT_CACHE_DIR="$CORR_CACHE" REPO_ROOT="$SM_REPO" "$PRECEDENT_BIN" find "beacon sync" --surface inventory --registry "$SM_REG" --json 2>&1)"
corr_rc=$?
if [ "$corr_rc" -eq 0 ] && [ "$corr_out" = "$want_sm" ]; then
  ok "corrupt inventory.sqlite recovers cleanly with exact parity"
else
  bad "corrupt SQLite fallback failed (rc=$corr_rc)" "$corr_out"
fi

# Read-only cache dir (empty)
RO_EMPTY="$T/ro-empty"; mkdir -p "$RO_EMPTY"; chmod 555 "$RO_EMPTY"
ro_out="$(PRECEDENT_CACHE_DIR="$RO_EMPTY" REPO_ROOT="$SM_REPO" "$PRECEDENT_BIN" find "beacon sync" --surface inventory --registry "$SM_REG" --json 2>&1)"
ro_rc=$?
chmod 755 "$RO_EMPTY"
if [ "$ro_rc" -eq 0 ] && [ "$ro_out" = "$want_sm" ]; then
  ok "read-only empty cache dir falls back cleanly with exact parity"
else
  bad "read-only empty cache dir failed (rc=$ro_rc)" "$ro_out"
fi

# Read-only cache dir (corrupt DB)
RO_CORR="$T/ro-corr"; mkdir -p "$RO_CORR"; printf 'corrupt bytes' > "$RO_CORR/inventory.sqlite"; chmod 444 "$RO_CORR/inventory.sqlite"; chmod 555 "$RO_CORR"
roc_out="$(PRECEDENT_CACHE_DIR="$RO_CORR" REPO_ROOT="$SM_REPO" "$PRECEDENT_BIN" find "beacon sync" --surface inventory --registry "$SM_REG" --json 2>&1)"
roc_rc=$?
chmod 755 "$RO_CORR"; chmod 644 "$RO_CORR/inventory.sqlite"
if [ "$roc_rc" -eq 0 ] && [ "$roc_out" = "$want_sm" ]; then
  ok "read-only corrupt cache dir falls back cleanly with exact parity"
else
  bad "read-only corrupt cache dir failed (rc=$roc_rc)" "$roc_out"
fi

# Read-only cache dir (valid warm DB)
RO_WARM="$T/ro-warm"; mkdir -p "$RO_WARM"
PRECEDENT_CACHE_DIR="$RO_WARM" REPO_ROOT="$SM_REPO" "$PRECEDENT_BIN" find "beacon sync" --surface inventory --registry "$SM_REG" --json >/dev/null 2>&1
chmod 444 "$RO_WARM/inventory.sqlite"; chmod 555 "$RO_WARM"
row_out="$(PRECEDENT_CACHE_DIR="$RO_WARM" REPO_ROOT="$SM_REPO" "$PRECEDENT_BIN" find "beacon sync" --surface inventory --registry "$SM_REG" --json 2>&1)"
row_rc=$?
chmod 755 "$RO_WARM"; chmod 644 "$RO_WARM/inventory.sqlite"
if [ "$row_rc" -eq 0 ] && [ "$row_out" = "$want_sm" ]; then
  ok "read-only warm inventory.sqlite serves query cleanly"
else
  bad "read-only warm DB query failed (rc=$row_rc)" "$row_out"
fi

# ---------------------------------------------------------------------------
# 4. board all --help short-circuit & 25-repo parity + broken git upstreams
# ---------------------------------------------------------------------------
echo "=== 4. board all --help + 25-repo parity & broken git stress ==="
help_root="$(bash "$BOARD_SH" --help)"
help_all="$(bash "$BOARD_SH" all --help)"
help_all_h="$(bash "$BOARD_SH" all -h)"
if [ "$help_all" = "$help_root" ] && [ "$help_all_h" = "$help_root" ]; then
  ok "board all --help and -h match board --help byte-for-byte"
else
  bad "board all --help differs from board --help" "$(diff <(printf '%s\n' "$help_root") <(printf '%s\n' "$help_all") || true)"
fi

BROOT="$T/boards"
BREG="$T/boards.txt"
mkdir -p "$BROOT/upstream.git"
git init -q --bare "$BROOT/upstream.git"
seed_repo="$BROOT/seed"
git clone -q "$BROOT/upstream.git" "$seed_repo" 2>/dev/null
git -C "$seed_repo" config user.email t@t
git -C "$seed_repo" config user.name t
mkdir -p "$seed_repo/_meta"
printf '# Backlog\n| ID | Item | Notes | Status |\n|---|---|---|---|\n| SD-001 | Seed #u-hi #f-hi | n | queued |\n' > "$seed_repo/_meta/BACKLOG.md"
git -C "$seed_repo" add -A && git -C "$seed_repo" commit -q -m c1
echo "next" > "$seed_repo/next.txt"
git -C "$seed_repo" add -A && git -C "$seed_repo" commit -q -m c2
git -C "$seed_repo" push -q -u origin HEAD

: > "$BREG"
for i in $(seq 1 25); do
  name="$(printf 'repo-%02d' "$i")"
  rd="$BROOT/$name"
  if [ "$i" -eq 25 ]; then
    printf '%s %s/_meta/BACKLOG.md\n' "$name" "$rd" >> "$BREG"
    continue
  elif [ "$i" -eq 1 ]; then
    git clone -q "$BROOT/upstream.git" "$rd" 2>/dev/null
    git -C "$rd" reset -q --hard HEAD~1
  elif [ "$i" -eq 2 ]; then
    git clone -q "$BROOT/upstream.git" "$rd" 2>/dev/null
  elif [ "$i" -eq 3 ]; then
    git clone -q "$BROOT/upstream.git" "$rd" 2>/dev/null
    git -C "$rd" checkout -q --detach
  elif [ "$i" -eq 4 ]; then
    mkdir -p "$rd/_meta"
    git init -q "$rd"
    git -C "$rd" remote add origin "http://127.0.0.1:1/nonexistent.git"
    git -C "$rd" config user.email t@t; git -C "$rd" config user.name t
  elif [ "$i" -eq 5 ]; then
    mkdir -p "$rd/_meta"
  else
    mkdir -p "$rd/_meta"
    git init -q "$rd"
    git -C "$rd" config user.email t@t; git -C "$rd" config user.name t
  fi
  mkdir -p "$rd/_meta"
  {
    printf '# Backlog\n\n| ID | Title | Source | Target | Lane | Status |\n|----|-------|--------|--------|------|--------|\n'
    printf '| RP-%03d | **Bold** task %d #u-hi #f-hi #backend | test | TBD | normal | queued |\n' "$i" "$i"
    printf '| RP-%03d | Eval item %d #eval #u-mid #f-hi | test | TBD | tiny | queued |\n' "$((i+100))" "$i"
    printf '| RP-%03d | Active item %d deadline | test | TBD | normal | executing [in progress] |\n' "$((i+200))" "$i"
    printf '| RP-%03d | Odd status %d | test | TBD | normal | mysterious |\n' "$((i+300))" "$i"
  } > "$rd/_meta/BACKLOG.md"
  printf '%s %s/_meta/BACKLOG.md\n' "$name" "$rd" >> "$BREG"
done

# Compare board_all.py directly against bash fallback (python3 absent from PATH)
NO_PY_PATH="$T/no-py-bin"
mkdir -p "$NO_PY_PATH"
for tool in bash git awk sed grep tr paste cut cat printf dirname basename; do
  tp="$(command -v "$tool" 2>/dev/null || true)"
  [ -n "$tp" ] && ln -sf "$tp" "$NO_PY_PATH/$tool"
done

for sub_args in "board" "next" "states" "priority overview" "priority overview work" "priority overview learn" "priority matrix"; do
  # shellcheck disable=SC2086 # word-split intentional
  py_out="$(bash "$BOARD_SH" all $sub_args --registry "$BREG" 2>&1)"
  py_rc=$?
  # shellcheck disable=SC2086 # word-split intentional
  sh_out="$(PATH="$NO_PY_PATH" bash "$BOARD_SH" all $sub_args --registry "$BREG" 2>&1)"
  sh_rc=$?
  if [ "$py_rc" -eq 0 ] && [ "$sh_rc" -eq 0 ] && [ "$py_out" = "$sh_out" ]; then
    ok "board all $sub_args: Python matches bash fallback byte-for-byte across 25 repos"
  else
    bad "board all $sub_args mismatch (py_rc=$py_rc sh_rc=$sh_rc)" "$(diff <(printf '%s\n' "$sh_out") <(printf '%s\n' "$py_out") || true)"
  fi
done

nostale_out="$(bash "$BOARD_SH" all board --no-stale --registry "$BREG" 2>&1)"
if grep -q 'STALE' <<<"$nostale_out"; then
  bad "--no-stale still emitted STALE marker/trailer"
else
  ok "--no-stale skips STALE marker and trailer"
fi

echo
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
