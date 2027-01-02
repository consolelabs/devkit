#!/usr/bin/env bash
# load2.sh: how many writes does `printf list | grep -q` make here, and how often does the old and the new form miss a match under load?
set -uo pipefail
bash --version | head -1; nproc
sudo apt-get install -y -q strace >/dev/null 2>&1
L="$(printf 'think\nspec-critique\ndocs\n')"; export L
echo "--- writes of printf"; strace -f -e trace=write,execve -o /tmp/tr bash -c 'printf "%s\n" "$L" | grep -qxF -- think'; grep -E 'write\(1' /tmp/tr | head
cat > /tmp/one.sh <<'X'
set -uo pipefail
a=0; b=0; n=0; st=""; end=$((SECONDS+150))
while [ "$SECONDS" -lt "$end" ]; do for _ in 1 2 3 4 5 6 7 8 9 10; do n=$((n+1))
  printf '%s\n' "$L" | grep -qxF -- think || { st="$st ${PIPESTATUS[*]}"; a=$((a+1)); }
  grep -qxF -- think <<< "$L" || b=$((b+1))
done; done; echo "$n $a $b $st"
X
for _ in $(seq 16); do bash /tmp/one.sh & done > /tmp/res; wait
awk '{n+=$1;a+=$2;b+=$3; for(i=4;i<=NF;i+=2) s[$i" "$(i+1)]++} END {print "MICRO tries " n " old-form misses " a " new-form misses " b; for (k in s) print "  exit codes (printf grep): " k " x" s[k]}' /tmp/res
