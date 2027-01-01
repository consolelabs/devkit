#!/usr/bin/env bash
# test-precedent-cache.sh -- the inventory scan is cached in SQLite FTS5, and the cache is exact.
# `precedent find --surface inventory` scans files into an incremental SQLite FTS5 index
# (lib/precedent/inventory_cache.py), valid while every watched directory/file keeps its stat
# signature. Proves: cold, warm and uncached output are byte-equal; the warm call leaves the DB
# untouched and is fast; a touched registry row, an added file, an edited file and a removed file
# each update accurately; editing one dir does not re-scan unrelated units; a cache that skips
# the signature check serves stale output (negative control).
#
# Run: bash tests/test-precedent-cache.sh
set -uo pipefail
KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "ok - $1"; }
FAILED=""
no() { FAIL=$((FAIL + 1)); echo "NOT ok - $1"; FAILED="$FAILED\nNOT ok - $1"; }

T="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/repo/scripts" "$T/extra" "$T/other" "$T/cache"
export HOME="$T/home" PRECEDENT_CACHE_DIR="$T/cache" REPO_ROOT="$T/repo"
unset XDG_CACHE_HOME XDG_CONFIG_HOME PRECEDENT_NO_CACHE PRECEDENT_REGISTRY
KIT_CONFIG_OPERATOR="$T/no-operator-config"; export KIT_CONFIG_OPERATOR
printf '#!/usr/bin/env bash\n# widget-sync: pushes widget rows to the ledger\n' > "$T/repo/scripts/widget-sync.sh"
printf '#!/usr/bin/env bash\n# gadget-backup: nightly gadget archive\n' > "$T/extra/gadget-backup.sh"
printf '#!/usr/bin/env bash\n# cobalt-report: weekly cobalt summary\n' > "$T/other/cobalt-report.sh"
printf 'scripts %s\nscripts %s\n' "$T/extra" "$T/other" > "$T/registry.txt"

DB="$T/cache/inventory.sqlite"
q() { bash "$KIT/bin/precedent" find --surface inventory --registry "$T/registry.txt" "$@" 2>&1; }
cache_stamp() {
  python3 - "$DB" <<'PY'
import os, sqlite3, sys
p = sys.argv[1]
if not os.path.isfile(p):
    sys.exit(0)
st = os.stat(p)
conn = sqlite3.connect(f"file:{p}?mode=ro", uri=True)
try:
    row = conn.execute("SELECT updated_ns FROM profiles ORDER BY updated_ns DESC LIMIT 1").fetchone()
    print(f"{st.st_ino}:{st.st_mtime_ns}:{row[0] if row else 0}")
finally:
    conn.close()
PY
}
now() { python3 -c 'import time; print(time.perf_counter())'; }

# golden: uncached == cold cache == warm cache, for a word query, --json, --clauses, and exact-name
for args in "widget ledger" "--json widget gadget" "--clauses --quiet widget sync; gadget backup" "widget-sync" "--json cobalt-report"; do
  # shellcheck disable=SC2086 # $args is a word list on purpose
  want="$(PRECEDENT_NO_CACHE=1 q $args)"
  # shellcheck disable=SC2086 # $args is a word list on purpose
  cold="$(q $args)"; warm="$(q $args)"
  [ "$cold" = "$want" ] && [ "$warm" = "$want" ] && ok "golden: cold and warm equal the uncached output ($args)" || no "golden differs for '$args' (want ${#want} bytes, cold ${#cold}, warm ${#warm}; first line want: $(printf '%s' "$want" | head -1) | cold: $(printf '%s' "$cold" | head -1))"
done
[ -f "$DB" ] && ok "SQLite cache file inventory.sqlite created" || no "inventory.sqlite missing"
legacy_json="$(find "$T/cache" -maxdepth 1 -name 'inventory-*.json' | wc -l | tr -d ' ')"
[ "$legacy_json" = "0" ] && ok "no legacy inventory-*.json cache file created" || no "found $legacy_json legacy json cache files"
case "$(q widget)" in *widget-sync*) ok "the fixture is scanned (widget-sync listed)" ;; *) no "the fixture is not scanned" ;; esac

# warm is a hit: the DB file and updated_ns are untouched by a second call
q widget >/dev/null; before="$(cache_stamp)"; q gadget >/dev/null; after="$(cache_stamp)"
[ -n "$before" ] && [ "$before" = "$after" ] && ok "a warm call does not rewrite the cache" || no "warm call rewrote the cache ($before -> $after)"
t0="$(now)"; q widget >/dev/null; t1="$(now)"
WARM="$(python3 -c "print(round($t1 - $t0, 3))")"
PRECEDENT_NO_CACHE=1 q widget >/dev/null; t2="$(now)"
COLD="$(python3 -c "print(round($t2 - $t1, 3))")"
echo "# inventory scan: warm ${WARM}s, uncached ${COLD}s"
[ -z "${PRECEDENT_STRICT_TIMING:-}" ] || { python3 -c "import sys; sys.exit(0 if $WARM < 0.5 * $COLD else 1)" && ok "warm call is under half the uncached time" || no "warm ${WARM}s vs uncached ${COLD}s"; python3 -c "import sys; sys.exit(0 if $WARM < 0.3 else 1)" && ok "warm call under 0.3 s" || no "warm call ${WARM}s is not under 0.3 s"; }

# a touched registry file misses (updated_ns advances)
before="$(cache_stamp)"; sleep 0.05; touch "$T/registry.txt"
q widget >/dev/null; after="$(cache_stamp)"
[ "$before" != "$after" ] && ok "touching the registry file misses the cache" || no "registry touch was served from the cache"

# an added file in a scanned dir shows up at once, without re-scanning unrelated units
other_id_before="$(python3 - "$DB" "$T/other" <<'PY'
import sqlite3, sys
conn = sqlite3.connect(sys.argv[1])
row = conn.execute("SELECT id FROM entries WHERE unit_key LIKE ?", (f"%{sys.argv[2]}%",)).fetchone()
print(row[0] if row else "")
conn.close()
PY
)"
printf '#!/usr/bin/env bash\n# sprocket-sweep: sweep sprockets\n' > "$T/extra/sprocket-sweep.sh"
case "$(q sprocket)" in *sprocket-sweep*) ok "a file added to a scanned dir is seen" ;; *) no "added file not seen (stale cache)" ;; esac
other_id_after="$(python3 - "$DB" "$T/other" <<'PY'
import sqlite3, sys
conn = sqlite3.connect(sys.argv[1])
row = conn.execute("SELECT id FROM entries WHERE unit_key LIKE ?", (f"%{sys.argv[2]}%",)).fetchone()
print(row[0] if row else "")
conn.close()
PY
)"
[ -n "$other_id_before" ] && [ "$other_id_before" = "$other_id_after" ] && ok "dirtying one dir keeps unrelated unit entries untouched" || no "unrelated unit was rewritten ($other_id_before -> $other_id_after)"

# an edited file's new summary shows up at once
q sprocket >/dev/null
sleep 0.05
printf '#!/usr/bin/env bash\n# sprocket-sweep: now polishes cogs\n' > "$T/extra/sprocket-sweep.sh"
case "$(q cogs)" in *"polishes cogs"*) ok "an edited file is re-read" ;; *) no "edited file not re-read (stale cache)" ;; esac
# a removed file disappears at once
mv "$T/extra/sprocket-sweep.sh" "$T/sprocket-sweep.gone"
case "$(q sprocket)" in *sprocket-sweep*) no "removed file still listed (stale cache)" ;; *) ok "a removed file is dropped" ;; esac

# a repo root below a volatile dir name still misses on an edit; items named build/dist are listed
for sub in app/.claude/worktrees/wt1 build/app; do
  R="$T/$sub"; mkdir -p "$R/scripts"; REPO_ROOT="$R" q quokka >/dev/null; sleep 0.05
  printf '#!/usr/bin/env bash\n# quokka job\n' > "$R/scripts/quokka-job.sh"
  case "$(REPO_ROOT="$R" q quokka)" in *quokka-job*) ok "an added file is seen in $sub" ;; *) no "stale cache in $sub" ;; esac
done
R="$T/named"; mkdir -p "$R/scripts" "$R/tools/dist" "$R/.claude/skills/build"
printf '#!/usr/bin/env bash\n# numbat script\n' > "$R/scripts/build"
printf 'description = "numbat tool"\n' > "$R/tools/dist/tool.toml"
printf -- '---\nname: build\ndescription: numbat skill\n---\n' > "$R/.claude/skills/build/SKILL.md"
got="$(REPO_ROOT="$R" q numbat | grep -cE 'scripts/build|tools/dist/|skill build')"
[ "$got" = 3 ] && ok "a script, tool and skill named build or dist are listed" || no "items named build/dist: $got of 3 listed"

# negative control: the same scan with the signature check removed serves stale output
NK="$T/nokey"; mkdir -p "$NK"; cp "$KIT/lib/precedent/inventory.py" "$KIT/lib/precedent/inventory_cache.py" "$NK/"
sed 's|if signature(p) != sig:|if False:|' "$KIT/lib/precedent/inventory_cache.py" > "$NK/inventory_cache.py"
if grep -q 'if False:' "$NK/inventory_cache.py"; then ok "negative control compiles: the signature check is removed from the copy"; else no "negative control did not compile"; fi
nk() { PRECEDENT_CACHE_DIR="$T/nk-cache" python3 "$NK/inventory.py" --root "$T/repo" --kit "$KIT" --registry "$T/registry.txt" --quiet "$@" 2>&1; }
nk gizmo >/dev/null
sleep 0.05
printf '#!/usr/bin/env bash\n# gizmo-tune: tune gizmos\n' > "$T/extra/gizmo-tune.sh"
case "$(nk gizmo)" in *gizmo-tune*) no "negative control: the unchecked cache still saw the new file" ;; *) ok "negative control: a cache with no signature check misses the new file" ;; esac
case "$(PRECEDENT_NO_CACHE=1 q gizmo)" in *gizmo-tune*) ok "negative control: the real scan does see the new file" ;; *) no "negative control: the fixture file is invisible to the real scan" ;; esac

[ -z "$FAILED" ] || printf '%b\n' "$FAILED"
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
