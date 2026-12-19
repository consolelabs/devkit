#!/usr/bin/env bash
# test-anchor-module-gate.sh -- hooks/anchor-root.sh skips a hook whose module is off.
# A plugin install registers every hook, so the module choice is enforced in the wrapper:
# lib/config/modules.tsv names each hook's module, [modules] in project .kit.toml, then the
# operator kit.toml, then the kit-root kit.toml says whether it is on, and the table's default
# column is the last word. The spine, an unlisted hook and a missing table always run.
set -uo pipefail
KIT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "ok - $1"; }
no() { FAIL=$((FAIL + 1)); echo "NOT ok - $1"; }

T="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
export HOOK_MODULE_CACHE_DIR="$T/cache"   # never write the real ~/.cache
mkdir -p "$T/kit/hooks" "$T/kit/lib/config" "$T/proj" "$T/op" "$T/root"
cp "$KIT/hooks/anchor-root.sh" "$T/kit/hooks/"
cp "$KIT/lib/config/modules.tsv" "$KIT/lib/config/hook-module.sh" "$KIT/lib/config/hook-module-cache.sh" "$T/kit/lib/config/"
# stub hooks print a marker and exit 7, so "ran" is distinguishable from "skipped" (exit 0)
for h in notification board-row-gate ship-gate safety-gate unlisted-hook money-gate; do
  printf '#!/bin/bash\necho RAN-%s\nexit 7\n' "$h" > "$T/kit/hooks/$h.sh"
done

run() { # $1=hook -> "<rc>:<stdout>"; layers come from the env the caller set
  local out rc
  out="$(cd "$T/proj" && KIT_PROJECT_ROOT="$T/proj" KIT_CONFIG_OPERATOR="$T/op" KIT_CONFIG_ROOT="$T/root" \
    bash "$T/kit/hooks/anchor-root.sh" "$T/kit/hooks/$1.sh" </dev/null)"; rc=$?
  echo "$rc:$out"
}
reset() { rm -f "$T/proj/kit.toml" "$T/proj/.kit.toml" "$T/op/kit.toml" "$T/root/kit.toml"; }
want() { # $1=label $2=hook $3=ran|skipped
  local got; got="$(run "$2")"
  case "$3:$got" in
    ran:7:RAN-*) ok "$1" ;;
    skipped:0:) ok "$1" ;;
    *) no "$1 (want $3; got [$got])" ;;
  esac
}

reset
want "opt-in module, no config: skipped (cosmetic default is off)" notification skipped
want "core module, no config: runs (board default is on)" board-row-gate ran
want "spine hook runs (ship-gate)" ship-gate ran
want "spine hook runs (safety-gate)" safety-gate ran
want "a hook the table does not list runs" unlisted-hook ran

printf '[modules]\ncosmetic = true   # on\n' > "$T/root/kit.toml"
want "kit-root kit.toml turns an opt-in module on" notification ran
printf '[modules]\nboard = false\n' > "$T/root/kit.toml"
want "kit-root kit.toml turns a core module off" board-row-gate skipped

reset
printf '[modules]\ncosmetic = true\n' > "$T/root/kit.toml"
printf '[modules]\ncosmetic = false\n' > "$T/op/kit.toml"
want "operator overrides kit-root" notification skipped
printf '[modules]\ncosmetic = true\n' > "$T/proj/.kit.toml"
want "project overrides operator" notification ran

reset
printf '[ledger]\ncosmetic = true\n[modules]\nboard = "false"\n' > "$T/proj/.kit.toml"
want "a key outside [modules] is ignored" notification skipped
want "a quoted false in [modules] counts" board-row-gate skipped

reset
printf '[modules]\nmoney_gate = true\n' > "$T/proj/.kit.toml"
want "an underscore module key matches (money_gate)" money-gate ran
printf '[modules]\nsafety = false\nspine = false\n' > "$T/proj/.kit.toml"
want "spine cannot be turned off" safety-gate ran

reset
printf '[dev.modules]\ncosmetic = true\n' > "$T/proj/kit.toml"
printf '[modules]\ncosmetic = false\n' > "$T/proj/.kit.toml"
want "unified kit.toml [dev.modules] beats .kit.toml [modules]" notification ran
reset
printf '[modules]\ncosmetic = true\n' > "$T/proj/kit.toml"
want "unprefixed [modules] in project kit.toml is ignored (kit-root isolation)" notification skipped

reset
rm -f "$T/kit/lib/config/modules.tsv"
want "missing table: the hook runs" notification ran

# every spine hook runs even with every module off, and never pays for the lookup
printf '[modules]\nboard = false\nsession = false\n' > "$T/proj/.kit.toml"
for h in $(awk -F'\t' '$1 == "spine" { n = split($3, t, " "); for (i = 1; i <= n; i++) { sub(/^[A-Za-z]*:/, "", t[i]); print t[i] } }' "$KIT/lib/config/modules.tsv"); do
  if KIT_PROJECT_ROOT="$T/proj" KIT_CONFIG_OPERATOR="$T/op" KIT_CONFIG_ROOT="$T/root" bash "$KIT/lib/config/hook-module.sh" off "$h"; then
    no "spine hook $h is never off"
  else ok "spine hook $h is never off"; fi
done

# parity: hook-module.sh resolves a module exactly as kit_config_get does, layer by layer
. "$KIT/lib/config/kit-config.sh"
parity() { # $1=label $2=module $3=hook $4=project $5=operator $6=root (toml bodies, empty = no file)
  reset
  [ -z "$4" ] || printf '%s\n' "$4" > "$T/proj/.kit.toml"
  [ -z "$5" ] || printf '%s\n' "$5" > "$T/op/kit.toml"
  [ -z "$6" ] || printf '%s\n' "$6" > "$T/root/kit.toml"
  local want got def
  def="$(awk -F'\t' -v m="$2" '$1 == m { print ($2 == "core" ? "true" : "false") }' "$KIT/lib/config/modules.tsv")"
  want="$(KIT_PROJECT_ROOT="$T/proj" KIT_CONFIG_OPERATOR="$T/op" KIT_CONFIG_ROOT="$T/root" kit_config_get "modules.$2" "$def")"
  if KIT_PROJECT_ROOT="$T/proj" KIT_CONFIG_OPERATOR="$T/op" KIT_CONFIG_ROOT="$T/root" bash "$KIT/lib/config/hook-module.sh" off "$3"; then got=false; else got=true; fi
  [ "$got" = "$want" ] && ok "parity with kit_config_get: $1" || no "parity with kit_config_get: $1 (reader says $want, hook-module says $got)"
}
parity "no files, opt-in" cosmetic notification.sh "" "" ""
parity "no files, core" board board-row-gate.sh "" "" ""
parity "root only" cosmetic notification.sh "" "" $'[modules]\ncosmetic = true'
parity "operator beats root" cosmetic notification.sh "" $'[modules]\ncosmetic = false' $'[modules]\ncosmetic = true'
parity "project beats operator" board board-row-gate.sh $'[modules]\nboard = false' $'[modules]\nboard = true' ""
parity "inline comment and section comment" session context-readiness.sh "" "" $'[modules]   # x\nsession = true   # on'

# layer-edge cases: prefix keys, CRLF, an empty file, a path with a space, a quoted value
parity "prefix key: money does not match money_gate" money_gate money-gate.sh $'[modules]\nmoney = true' "" ""
parity "prefix key: money_gate exact" money_gate money-gate.sh $'[modules]\nmoney_gate = true' "" ""
parity "wrong section is ignored" cosmetic notification.sh $'[other]\ncosmetic = true' "" ""
parity "quoted false" board board-row-gate.sh $'[modules]\nboard = "false"' "" ""
reset; printf '[modules]\r\ncosmetic = true\r\n' > "$T/proj/.kit.toml"
want "CRLF config file" notification ran
reset; : > "$T/proj/.kit.toml"; printf '[modules]\ncosmetic = true\n' > "$T/op/kit.toml"
want "an empty project file does not shift the layers" notification ran
mkdir -p "$T/with space"; reset; printf '[modules]\ncosmetic = true\n' > "$T/with space/.kit.toml"
got="$(cd "$T/proj" && KIT_PROJECT_ROOT="$T/with space" KIT_CONFIG_OPERATOR="$T/op" KIT_CONFIG_ROOT="$T/root" bash "$T/kit/hooks/anchor-root.sh" "$T/kit/hooks/notification.sh" </dev/null)"
[ "$got" = RAN-notification ] && ok "a project path with a space resolves" || no "a project path with a space resolves (got [$got])"
reset
# the hook still gets its stdin when it runs
cat > "$T/kit/hooks/echo-stdin.sh" <<'STUB'
#!/bin/bash
cat
STUB
got="$(printf 'payload-123' | (cd "$T/proj" && KIT_PROJECT_ROOT="$T/proj" KIT_CONFIG_OPERATOR="$T/op" KIT_CONFIG_ROOT="$T/root" bash "$T/kit/hooks/anchor-root.sh" "$T/kit/hooks/echo-stdin.sh"))"
[ "$got" = payload-123 ] && ok "an unlisted hook receives its stdin" || no "an unlisted hook receives its stdin (got [$got])"
# no hook basename is claimed by two modules (first match would win silently)
DUP="$(awk -F'\t' '!/^#/ && NF >= 4 { n = split($3, t, " "); delete seen; for (i = 1; i <= n; i++) { sub(/^[A-Za-z]*:/, "", t[i]); if (t[i] != "-" && !(t[i] in seen)) { seen[t[i]] = 1; c[t[i]]++ } } } END { for (k in c) if (c[k] > 1) print k }' "$KIT/lib/config/modules.tsv")"
[ -z "$DUP" ] && ok "no hook belongs to two modules" || no "hooks claimed by two modules: $DUP"
# the wrapper's spine fast path names exactly the table's spine hooks
FAST="$(sed -n 's/^  \(safety-gate.sh|[^)]*\)) ;;$/\1/p' "$KIT/hooks/anchor-root.sh" | tr '|' '\n' | sort)"
SPINE="$(awk -F'\t' '$1 == "spine" { n = split($3, t, " "); for (i = 1; i <= n; i++) { sub(/^[A-Za-z]*:/, "", t[i]); print t[i] } }' "$KIT/lib/config/modules.tsv" | sort -u)"
[ -n "$FAST" ] && [ "$FAST" = "$SPINE" ] && ok "the spine fast path matches the table's spine row" || no "spine fast path drifted from the table (fast: $(echo $FAST) / table: $(echo $SPINE))"
# spine = false in config changes nothing
printf '[modules]\nspine = false\n' > "$T/proj/.kit.toml"
if KIT_PROJECT_ROOT="$T/proj" KIT_CONFIG_OPERATOR="$T/op" KIT_CONFIG_ROOT="$T/root" bash "$KIT/lib/config/hook-module.sh" off safety-gate.sh; then no "spine = false is ignored"; else ok "spine = false is ignored"; fi
reset

# negative control: with the gate block removed the opt-in hook runs when it should be skipped
cp "$KIT/lib/config/modules.tsv" "$KIT/lib/config/hook-module.sh" "$KIT/lib/config/hook-module-cache.sh" "$T/kit/lib/config/"
awk '/^# Module gate/ { skip = 1 } /^# A \.sh hook runs under/ { skip = 0 } !skip' "$KIT/hooks/anchor-root.sh" > "$T/kit/hooks/anchor-root.sh"
got="$(run notification)"
case "$got" in 7:RAN-*) ok "negative control: without the gate an off module's hook runs" ;; *) no "negative control (got [$got])" ;; esac

# --- the answer is cached, keyed on the mtimes of every config file the lookup reads ---
# hit_run <hook>: like run, but hook-module.sh is a tripwire that records a fork. The cache must
# answer without it. Config files are backdated so the cache file is strictly newer than them.
HM_REAL="$T/hook-module.real"; cp "$T/kit/lib/config/hook-module.sh" "$HM_REAL"
backdate() { for f in "$T/proj/.kit.toml" "$T/proj/kit.toml" "$T/op/kit.toml" "$T/root/kit.toml" "$T/kit/lib/config/modules.tsv"; do [ ! -e "$f" ] || touch -t 202001010000 "$f"; done; }
tripwire_on() { printf '#!/bin/bash\necho forked >> "%s/forks"\nexit 1\n' "$T" > "$T/kit/lib/config/hook-module.sh"; : > "$T/forks"; }
tripwire_off() { cp "$HM_REAL" "$T/kit/lib/config/hook-module.sh"; }
cp "$KIT/lib/config/modules.tsv" "$T/kit/lib/config/"
cp "$KIT/hooks/anchor-root.sh" "$T/kit/hooks/anchor-root.sh"

reset; rm -rf "$T/cache"
printf '[modules]\ncosmetic = false\n' > "$T/proj/.kit.toml"; backdate
want "cache: first call (miss) skips an off module" notification skipped
tripwire_on
want "cache: second call (hit) answers off without forking hook-module.sh" notification skipped
[ ! -s "$T/forks" ] && ok "cache: the hit path forked nothing" || no "cache: the hit path forked hook-module.sh"
tripwire_off
# flip the module between two calls: the second call sees it
printf '[modules]\ncosmetic = true\n' > "$T/proj/.kit.toml"
want "cache: flip off -> on is seen by the very next call" notification ran
backdate; want "cache: (re-prime) on after the flip" notification ran
tripwire_on
want "cache: on answer is a hit too" notification ran
[ ! -s "$T/forks" ] && ok "cache: the on answer forked nothing" || no "cache: on answer forked hook-module.sh"
tripwire_off
printf '[modules]\ncosmetic = false\n' > "$T/proj/.kit.toml"
want "cache: flip on -> off is seen by the very next call" notification skipped
# a config file that did not exist when cached must invalidate once it appears
reset; rm -rf "$T/cache"; backdate
want "cache: no config, opt-in module skipped" notification skipped
printf '[modules]\ncosmetic = true\n' > "$T/op/kit.toml"
want "cache: a config file created after caching is seen" notification ran
# removing a config file must invalidate too
backdate; want "cache: (re-prime with operator file)" notification ran
rm -f "$T/op/kit.toml"
want "cache: a removed config file is seen" notification skipped
# a different project dir gets its own answer
reset; rm -rf "$T/cache"; mkdir -p "$T/proj2"
printf '[modules]\ncosmetic = true\n' > "$T/proj/.kit.toml"; backdate
want "cache: project A has the module on" notification ran
got="$(cd "$T/proj2" && KIT_PROJECT_ROOT="$T/proj2" KIT_CONFIG_OPERATOR="$T/op" KIT_CONFIG_ROOT="$T/root" bash "$T/kit/hooks/anchor-root.sh" "$T/kit/hooks/notification.sh" </dev/null)"
[ -z "$got" ] && ok "cache: project B (no config) is not served project A's answer" || no "cache: project B served A's answer (got [$got])"

# legacy operator config: with only ~/.config/dwarves-kit/kit.toml present, a devkit/kit.toml created
# later must invalidate the cached answer (both candidate paths are in the cache key, present or not)
runx() { (cd "$T/proj" && unset KIT_CONFIG_OPERATOR && XDG_CONFIG_HOME="$T/xdg" KIT_PROJECT_ROOT="$T/proj" KIT_CONFIG_ROOT="$T/root" bash "$1/hooks/anchor-root.sh" "$1/hooks/notification.sh" </dev/null; echo "rc=$?"); }
legacy_seq() { # $1=kit copy to run -> prints the answer after devkit/kit.toml appears
  reset; rm -rf "$T/cache" "$T/xdg"; mkdir -p "$T/xdg/dwarves-kit" "$T/xdg/devkit"
  printf '[modules]\ncosmetic = false\n' > "$T/xdg/dwarves-kit/kit.toml"; touch -t 202001010000 "$T/xdg/dwarves-kit/kit.toml"; backdate
  runx "$1" >/dev/null; runx "$1" >/dev/null
  printf '[modules]\ncosmetic = true\n' > "$T/xdg/devkit/kit.toml"
  runx "$1"
}
got="$(legacy_seq "$T/kit")"
case "$got" in *RAN-*) ok "cache: a devkit/kit.toml created after a legacy dwarves-kit one is seen" ;; *) no "cache: stale after devkit/kit.toml appeared next to a legacy config (got [$got])" ;; esac
# negative control: the old probe list (built from the already-switched legacy path) never watches devkit/kit.toml
mkdir -p "$T/oldprobe/hooks" "$T/oldprobe/lib/config"
cp "$T/kit/hooks/"*.sh "$T/oldprobe/hooks/"; cp "$T/kit/lib/config/modules.tsv" "$T/kit/lib/config/hook-module-cache.sh" "$T/oldprobe/lib/config/"
sed 's|"\$_ob/devkit/kit.toml" "\$_ob/dwarves-kit/kit.toml")|"$_o/kit.toml" "${_o%/devkit}/dwarves-kit/kit.toml")|' "$KIT/lib/config/hook-module.sh" > "$T/oldprobe/lib/config/hook-module.sh"
grep -q '_o%/devkit}/dwarves-kit/kit.toml")' "$T/oldprobe/lib/config/hook-module.sh" && ok "negative control compiles: the old probe list is back in the copy" || no "negative control did not compile: the old probe list is not in the copy"
got="$(legacy_seq "$T/oldprobe")"
case "$got" in *RAN-*) no "negative control: the old probe list still saw devkit/kit.toml appear" ;; *) ok "negative control: the old probe list serves the stale answer, so the regression test would fail it" ;; esac
reset; rm -rf "$T/cache" "$T/xdg"

# negative control: a cache with no mtime key serves the stale answer, so the flip is missed
mkdir -p "$T/nokey/hooks" "$T/nokey/lib/config"
cp "$T/kit/hooks/"*.sh "$T/nokey/hooks/"; cp "$T/kit/lib/config/modules.tsv" "$T/kit/lib/config/hook-module.sh" "$T/nokey/lib/config/"
sed 's|\[ -e "\$f" \] && \[ "\$_hm_cache_file" -nt "\$f" \] \|\| return 1|:|' "$KIT/lib/config/hook-module-cache.sh" > "$T/nokey/lib/config/hook-module-cache.sh"
grep -q -- ' -nt ' "$T/nokey/lib/config/hook-module-cache.sh" && no "negative control did not compile: the mtime check is still there" || ok "negative control compiles: mtime check removed from the cache copy"
nk() { (cd "$T/proj" && KIT_PROJECT_ROOT="$T/proj" KIT_CONFIG_OPERATOR="$T/op" KIT_CONFIG_ROOT="$T/root" bash "$T/nokey/hooks/anchor-root.sh" "$T/nokey/hooks/notification.sh" </dev/null; echo "rc=$?"); }
reset; rm -rf "$T/cache"; printf '[modules]\ncosmetic = false\n' > "$T/proj/.kit.toml"; backdate
nk >/dev/null; nk >/dev/null
printf '[modules]\ncosmetic = true\n' > "$T/proj/.kit.toml"
got="$(nk)"
case "$got" in *RAN-*) no "negative control: a no-mtime cache still saw the flip" ;; *) ok "negative control: a cache with no mtime key misses the flip (stays off), so the flip test would fail it" ;; esac

# timing: the hit path is well under the old lookup (the miss path = old cost plus a write)
cp "$T/kit/hooks/anchor-root.sh" "$T/kit/hooks/anchor-root.sh.bak"
time1() { # $1=anchor dir -> T1 = microseconds for one run of an off-module hook (no capture fork)
  local s e
  s=$EPOCHREALTIME
  (cd "$T/proj" && KIT_PROJECT_ROOT="$T/proj" KIT_CONFIG_OPERATOR="$T/op" KIT_CONFIG_ROOT="$T/root" bash "$1/hooks/anchor-root.sh" "$1/hooks/notification.sh" </dev/null >/dev/null 2>&1)
  e=$EPOCHREALTIME; T1=$(( ${e/./} - ${s/./} ))
}
p50() { printf '%s\n' "$@" | sort -n | sed -n 13p; }
timeit_pair() { # $1 $2=anchor dirs -> "p50a p50b" microseconds over 25 runs each
  # The two dirs alternate run by run, so a load spike on a shared host lands on both samples
  # instead of on one whole batch (25 cached runs, then 25 uncached ones, flipped the ratio).
  local a=() b=()
  for _ in $(seq 25); do time1 "$1"; a+=("$T1"); time1 "$2"; b+=("$T1"); done
  echo "$(p50 "${a[@]}") $(p50 "${b[@]}")"
}
reset; rm -rf "$T/cache"; printf '[modules]\ncosmetic = false\n' > "$T/proj/.kit.toml"; backdate
if [ -n "${EPOCHREALTIME:-}" ]; then
  mkdir -p "$T/old/hooks" "$T/old/lib/config"; cp "$T/kit/hooks/"*.sh "$T/old/hooks/"; cp "$T/kit/lib/config/modules.tsv" "$T/kit/lib/config/hook-module.sh" "$T/old/lib/config/"   # no cache lib: always the full lookup
  tripwire_off; read -r HIT MISS <<<"$(timeit_pair "$T/kit" "$T/old")"
  echo "# off-hook p50: cached $((HIT / 1000)).$(( (HIT % 1000) / 100 )) ms, uncached $((MISS / 1000)).$(( (MISS % 1000) / 100 )) ms"
  [ "$HIT" -lt $((MISS * 7 / 10)) ] && ok "timing: cached off-hook p50 is under 70% of the uncached lookup" || no "timing: cached $HIT us vs uncached $MISS us"
else ok "timing: skipped (no EPOCHREALTIME in this bash)"; fi
rm -f "$T/kit/hooks/anchor-root.sh.bak"
reset

# every hooks.json target is either in the table or a known unlisted hook
LISTED="$(awk -F'\t' '!/^#/ && NF >= 4 { n = split($3, t, " "); for (i = 1; i <= n; i++) { sub(/^[A-Za-z]*:/, "", t[i]); print t[i] } }' "$KIT/lib/config/modules.tsv" | sort -u)"
MISSING=""
for h in $(grep -o 'hooks/[a-z-]*\.sh' "$KIT/hooks/hooks.json" | sed 's|hooks/||' | sort -u); do
  [ "$h" = anchor-root.sh ] && continue
  # A here-string, not printf into grep: grep -q exits on the first match and, under pipefail,
  # the line-buffered printf's next write dies of SIGPIPE and reads as "missing".
  grep -qxF -- "$h" <<<"$LISTED" || MISSING="$MISSING $h"
done
[ -z "$MISSING" ] && ok "every hooks.json hook is in the module table" || no "hooks.json hooks missing from the module table:$MISSING"

echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
