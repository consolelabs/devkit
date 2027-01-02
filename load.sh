#!/usr/bin/env bash
# load.sh <master|head>: eight loops of tests/test-lane-effective.sh at once for 6 minutes, evidence on every FAIL.
set -uo pipefail
A=/tmp/arm; mkdir -p "$A"
if [ "$1" = master ]; then git archive origin/master | tar x -C "$A"; else git archive HEAD | tar x -C "$A"; fi
cp tests/test-lane-effective.sh "$A/tests/"
# the default lane differs by design (master normal, head small); the new lane name exists only on head
if [ "$1" = master ]; then git show origin/master:tests/test-lane-effective.sh > "$A/tests/test-lane-effective.sh"; fi
python3 - "$A/tests/test-lane-effective.sh" <<'P'
import sys
p=sys.argv[1]; s=open(p).read()
a='else echo "  FAIL $1"; FAIL=$((FAIL+1)); fi'
assert s.count(a)==1
s=s.replace(a,'else echo "  FAIL $1"; FAIL=$((FAIL+1)); echo "--- gate"; cat "${GTERR:-/dev/null}"; echo "--- ledger writes"; cat "${RECERR:-/dev/null}"; echo "--- ledgers"; tail -n 30 "$RUNS"/sg*.log; echo "--- end"; fi')
if 'RECERR=' not in s:
    s=s.replace('GTERR="$(mktemp','RECERR="$(mktemp "${TMPDIR:-/tmp}/kit.XXXXXX")"\nGTERR="$(mktemp',1)
    i=s.index('sg_case() {'); j=s.index('sg_lower_case() {')
    s=s[:i]+s[i:j].replace('ran test >/dev/null 2>&1','ran test >/dev/null 2>>"$RECERR"')+s[j:]
open(p,'w').write(s)
P
git config --global user.email t@t; git config --global user.name t
nproc; bash --version | head -1; cd "$A" || exit 1; end=$((SECONDS+360)); mkdir -p /tmp/o
for l in 1 2 3 4 5 6 7 8; do
  ( i=0; while [ "$SECONDS" -lt "$end" ]; do i=$((i+1)); bash tests/test-lane-effective.sh > "/tmp/o/$l.$i" 2>&1 || echo "$l.$i" >> /tmp/bad; done; echo "$i" > "/tmp/n.$l" ) &
done
wait
L="$(printf 'think\nspec\nvalidate\nbuild\nreview\nship\n')"; f=0
for _ in $(seq 3000); do printf '%s\n' "$L" | grep -qxF -- think || f=$((f+1)); done
echo "PIPE $1 $f of 3000"
echo "RUNS $1 $(cat /tmp/n.* | awk '{s+=$1} END {print s}') FAILED $(wc -l < /tmp/bad 2>/dev/null || echo 0)"
if [ -f /tmp/bad ]; then while read -r b; do echo "=== $b"; grep -A400 -m1 '  FAIL' "/tmp/o/$b" | head -90; done < <(head -4 /tmp/bad); fi
