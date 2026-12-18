#!/usr/bin/env bash
# test-precedent-cache.sh -- the inventory scan is cached, and the cache is exact.
# `precedent find --surface inventory` scans thousands of files (about 1.5 s). inventory.py records
# the scan once and replays it per query (lib/precedent/inventory_cache.py), valid while every path
# the scan touched keeps its stat signature. Proves: cold, warm and uncached output are byte-equal;
# the warm call is fast; a touched registry row, an added file and an edited file each miss;
# a cache that skips the signature check serves stale output (negative control).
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
mkdir -p "$T/home" "$T/repo/scripts" "$T/extra" "$T/cache"
export HOME="$T/home" PRECEDENT_CACHE_DIR="$T/cache" REPO_ROOT="$T/repo"
unset XDG_CACHE_HOME XDG_CONFIG_HOME PRECEDENT_NO_CACHE PRECEDENT_REGISTRY
KIT_CONFIG_OPERATOR="$T/no-operator-config"; export KIT_CONFIG_OPERATOR
printf '#!/usr/bin/env bash\n# widget-sync: pushes widget rows to the ledger\n' > "$T/repo/scripts/widget-sync.sh"
printf '#!/usr/bin/env bash\n# gadget-backup: nightly gadget archive\n' > "$T/extra/gadget-backup.sh"
printf 'scripts %s\n' "$T/extra" > "$T/registry.txt"

q() { bash "$KIT/bin/precedent" find --surface inventory --registry "$T/registry.txt" "$@" 2>&1; }
# GNU first: BSD stat rejects -c, but GNU stat -f means filesystem status and exits 0 with unrelated output
cache_stamp() { stat -c '%i:%Y' "$T/cache"/inventory-*.json 2>/dev/null || stat -f '%i:%m' "$T/cache"/inventory-*.json 2>/dev/null; }
now() { python3 -c 'import time; print(time.perf_counter())'; }

# golden: uncached == cold cache == warm cache, for a word query, --json and --clauses
for args in "widget ledger" "--json widget gadget" "--clauses --quiet widget sync; gadget backup"; do
  # shellcheck disable=SC2086 # $args is a word list on purpose
  want="$(PRECEDENT_NO_CACHE=1 q $args)"
  # shellcheck disable=SC2086 # $args is a word list on purpose
  cold="$(q $args)"; warm="$(q $args)"
  [ "$cold" = "$want" ] && [ "$warm" = "$want" ] && ok "golden: cold and warm equal the uncached output ($args)" || no "golden differs for '$args' (want ${#want} bytes, cold ${#cold}, warm ${#warm}; first line want: $(printf '%s' "$want" | head -1) | cold: $(printf '%s' "$cold" | head -1))"
done
case "$(q widget)" in *widget-sync*) ok "the fixture is scanned (widget-sync listed)" ;; *) no "the fixture is not scanned" ;; esac

# warm is a hit: the cache file is untouched by a second call, and the call is quick
q widget >/dev/null; before="$(cache_stamp)"; q gadget >/dev/null; after="$(cache_stamp)"
[ -n "$before" ] && [ "$before" = "$after" ] && ok "a warm call does not rewrite the cache" || no "warm call rewrote the cache ($before -> $after)"
t0="$(now)"; q widget >/dev/null; t1="$(now)"
WARM="$(python3 -c "print(round($t1 - $t0, 3))")"
PRECEDENT_NO_CACHE=1 q widget >/dev/null; t2="$(now)"
COLD="$(python3 -c "print(round($t2 - $t1, 3))")"
echo "# inventory scan: warm ${WARM}s, uncached ${COLD}s"
# the speed ratio depends on the machine (a small CI checkout scans in 0.16 s), so it is strict-only; the hit itself is proven above
[ -z "${PRECEDENT_STRICT_TIMING:-}" ] || { python3 -c "import sys; sys.exit(0 if $WARM < 0.5 * $COLD else 1)" && ok "warm call is under half the uncached time" || no "warm ${WARM}s vs uncached ${COLD}s"; python3 -c "import sys; sys.exit(0 if $WARM < 0.3 else 1)" && ok "warm call under 0.3 s" || no "warm call ${WARM}s is not under 0.3 s"; }

# a touched registry file misses (the cache file is rewritten)
before="$(cache_stamp)"; sleep 0.05; touch "$T/registry.txt"
q widget >/dev/null; after="$(cache_stamp)"
[ "$before" != "$after" ] && ok "touching the registry file misses the cache" || no "registry touch was served from the cache"

# an added file in a scanned dir shows up at once
printf '#!/usr/bin/env bash\n# sprocket-sweep: sweep sprockets\n' > "$T/extra/sprocket-sweep.sh"
case "$(q sprocket)" in *sprocket-sweep*) ok "a file added to a scanned dir is seen" ;; *) no "added file not seen (stale cache)" ;; esac
# an edited file's new summary shows up at once
q sprocket >/dev/null
printf '#!/usr/bin/env bash\n# sprocket-sweep: now polishes cogs\n' > "$T/extra/sprocket-sweep.sh"
case "$(q cogs)" in *"polishes cogs"*) ok "an edited file is re-read" ;; *) no "edited file not re-read (stale cache)" ;; esac
# a removed file disappears at once
mv "$T/extra/sprocket-sweep.sh" "$T/sprocket-sweep.gone"
case "$(q sprocket)" in *sprocket-sweep*) no "removed file still listed (stale cache)" ;; *) ok "a removed file is dropped" ;; esac

# negative control: the same scan with the signature check removed serves stale output
NK="$T/nokey"; mkdir -p "$NK"; cp "$KIT/lib/precedent/inventory.py" "$KIT/lib/precedent/inventory_cache.py" "$NK/"
sed 's|if signature(p) != sig:|if False:|' "$KIT/lib/precedent/inventory_cache.py" > "$NK/inventory_cache.py"
if grep -q 'if False:' "$NK/inventory_cache.py"; then ok "negative control compiles: the signature check is removed from the copy"; else no "negative control did not compile"; fi
nk() { python3 "$NK/inventory.py" --root "$T/repo" --kit "$KIT" --registry "$T/registry.txt" --quiet "$@" 2>&1; }
nk gizmo >/dev/null
printf '#!/usr/bin/env bash\n# gizmo-tune: tune gizmos\n' > "$T/extra/gizmo-tune.sh"
case "$(nk gizmo)" in *gizmo-tune*) no "negative control: the unchecked cache still saw the new file" ;; *) ok "negative control: a cache with no signature check misses the new file" ;; esac
case "$(PRECEDENT_NO_CACHE=1 q gizmo)" in *gizmo-tune*) ok "negative control: the real scan does see the new file" ;; *) no "negative control: the fixture file is invisible to the real scan" ;; esac

[ -z "$FAILED" ] || printf '%b\n' "$FAILED"
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
