# Proof: the mirror expiry suite no longer loses a match to SIGPIPE

## Run

```
Command: bash tests/test-board-mirror-expire.sh
Exit: 0
Output:
  TOTAL: 31   PASS: 31   FAIL: 0
Verdict: PASS
```

## Negative control

The old and new forms on a long text whose match is on the first line, under `set -uo pipefail`, 50 runs each:

```bash
OUT="$(echo 'expired 1 cards'; seq 1 200000)"
printf '%s\n' "$OUT" | grep -qx 'expired 1 cards'   # old form
grep -qx 'expired 1 cards' <<<"$OUT"                # new form
```

```
bytes=1288910 runs=50 old_form_failures=50 new_form_failures=0
```

The old form on its own, where the line is present and the check must pass:

```
Command: bash -c 'set -uo pipefail; OUT="$(echo "expired 1 cards"; seq 1 200000)"; printf "%s\n" "$OUT" | grep -qx "expired 1 cards"'
Exit: 141
Output:
(none: grep -q prints nothing; the non-zero exit is the false failure)
Verdict: RED
```
