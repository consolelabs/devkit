#!/usr/bin/env bash
# scans: hooks/hooks.json settings.json
# test-secrets-guard-env.sh -- in Claude Code a shell command must not print a .env file.
# Every case runs through the exact command lines that hooks/hooks.json (plugin) and
# settings.json (bash installer) wire. The commands are inert strings; nothing runs them.
#
# Run: bash tests/test-secrets-guard-env.sh   Pass: "secrets-guard-env: N passed, 0 failed".
set -uo pipefail
KIT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
trap 'rm -rf "${TMP:?}"' EXIT
export HOME="$TMP/home" KIT_LEDGER_DIR="$TMP/ledger" CLAUDE_PLUGIN_ROOT="$KIT_DIR"
mkdir -p "$HOME/.claude" "$TMP/proj/app" || exit 1
ln -s "$KIT_DIR" "$HOME/.claude/devkit"
: > "$TMP/proj/.env"; : > "$TMP/proj/.env.example"; ln -s .env "$TMP/proj/notes.txt"
cd "$TMP/proj" || exit 1
wired() { jq -r '.hooks.PreToolUse[].hooks[].command | select(contains("secrets-guard.sh"))' "$KIT_DIR/$1"; }
pass=0; fail=0
check() { # <want exit> <command>
  local name line rc payload
  payload="$(jq -cn --arg c "$2" '{tool_name:"Bash",tool_input:{command:$c}}')"
  for name in hooks/hooks.json settings.json; do
    line="$(wired "$name")"; rc=0
    bash -c "$line" <<<"$payload" >/dev/null 2>&1 || rc=$?
    if [ -n "$line" ] && [ "$rc" = "$1" ]; then pass=$((pass+1)); else
      fail=$((fail+1)); printf 'FAIL %s: want %s, got %s: %s\n' "$name" "$1" "$rc" "${2//$'\n'/\\n}"; fi
  done
}
blocked() { check 2 "$1"; }
allowed() { check 0 "$1"; }

# Prints a secret file.
while IFS= read -r c; do blocked "$c"; done <<'CASES'
cat .env
cat .env.local
cat .env.production
cat ./.env
cat app/.env.production
cat /srv/app/.env
cat "$PWD/.env"
cat '.env'
cat -- .env
cat -n README.md .env
cat .env*
cat notes.txt
cd app && cat .env
cd /srv/app; head -n 5 .env.local
ls && tail -5 .env
if true; then cat .env; fi
FOO=1 cat .env
sudo cat .env
sudo -u app cat .env
sudo -E cat .env
timeout 5 cat .env
time /bin/cat .env
rtk read .env
cat < .env
echo "$(cat .env)"
echo "$(<.env)"
echo `cat .env`
export $(grep -v '^#' .env | xargs)
grep -A 2 KEY .env
grep -e KEY .env
sed -n 1,5p .env
awk -F= '{print $2}' .env
bash -c 'cat .env'
bash -lc "cd app && cat .env"
cat 2>/dev/null .env
cat .env.example .env
diff .env.example .env
grep 'id_token' .env
grep 'aws.key' .env.production
grep -n "my.pem" .env
CASES
blocked "rg 'user_id_' app/.env"
blocked $'echo ok # don\'t stop here\ncat .env'
blocked $'cat \\\n  .env'
blocked $'cat > out <<EOF\nit\'s text\nEOF\ncat .env'
blocked $'bash <<\'EOF\'\ncat .env\nEOF'

# Does not print one.
while IFS= read -r c; do allowed "$c"; done <<'CASES'
cat .env.example
cat .env.sample app/.env.template
cat .env.example > .env
cat README.md >> .env
ls -la
ls -la .env
git add .env.example
git add .env
git add -A
cp .env.example .env
grep -rn TODO src/main.py
grep -n '.env' .gitignore
grep -n .env .gitignore
grep -A 3 .env README.md
grep -rn --include '*.sh' '.env' .
command rg -g '*.ts' .env src
sed 's/.env/x/' README.md
sed -i 's/A=1/A=2/' .env
awk '/.env/' README.md
source .env
. ./.env
set -a; . ./.env; set +a; npm start
docker compose --env-file .env up
node --env-file=.env server.js
python manage.py runserver
test -f .env && echo present
git commit -m "docs: say that cat .env is blocked"
git commit -m 'fix: block cat .env; head .env'
echo "never cat .env"
echo cat .env
cat README.md # not cat .env
cat <<< .env
cat README.md | grep KEY; ls .env
grep 'id_token' README.md
grep 'id_.env' README.md
grep 'aws.key' .env.example
CASES
allowed $'git commit -m "$(cat <<\'EOF\'\nfix: block cat .env\n\nIt\'s now blocked: cat .env\nEOF\n)"'
allowed $'cat > notes.md <<EOF\nDon\'t run cat .env\ncat .env\nEOF'
allowed $'cat <<-EOF >> notes.md\n\tcat .env\n\tEOF\nls'
allowed $'git commit -m "docs: secrets\n\ncat .env is blocked"'

# A shell follows a linked folder before it goes up with "..", so the file is beside the
# folder that the link points to. These folders hold no .env that could match by accident.
mkdir -p "$TMP/linked/real/sub" "$TMP/linked/proj" || exit 1
: > "$TMP/linked/real/.env"
ln -s ../real/sub "$TMP/linked/proj/link"
ln -s "$TMP/linked/real/sub" "$HOME/link"
cd "$TMP/linked/proj" || exit 1
blocked 'cat link/../.env*'
blocked 'cd link && cat ../.env*'
blocked 'cat link/../.env'
blocked 'cat ~/link/../.en*'
blocked 'cat $HOME/link/../.en*'
cd link || exit 1
blocked 'cat ../.env*'
cd "$TMP/proj" || exit 1

# Large input. The hook has 5 seconds, so a slow check is a missed check. The old hook
# started realpath once for each of the 400 matches and needed over 8 seconds for a line.
mkdir -p "$TMP/bin" "$TMP/proj/many" || exit 1
printf '#!/bin/sh\necho run >> "%s/runs"\nexec "%s" "$@"\n' "$TMP" "$(command -v realpath)" > "$TMP/bin/realpath"
chmod +x "$TMP/bin/realpath"
for i in $(seq 400); do mkdir "many/p$i"; : > "many/p$i/package.json"; done
ln -s ../../.env many/p77/link.json
ln -s ../.env many/z.json
OLD_PATH="$PATH"; PATH="$TMP/bin:$PATH"; : > "$TMP/runs"
allowed 'grep -h version many/*/package.json'
allowed 'grep -h version ../proj/many/*/package.json'
RUNS="$(grep -c run "$TMP/runs")"
if [ "$RUNS" -le 8 ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL 400 matches: realpath started $RUNS times in 4 runs"; fi
PATH="$OLD_PATH"
blocked 'cat many/*/*.json'
blocked 'cat many/*.json'
words="$(seq -f 'w%g' 15000 | tr '\n' ' ')"
quick() { # <name> <want exit> <command>
  local start=$SECONDS
  check "$2" "$3"
  if [ $((SECONDS - start)) -le 5 ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL $1: two runs took $((SECONDS - start)) s"; fi
}
quick "100 KB line" 0 "cat $words"
quick "100 KB line, .env last" 2 "cat $words .env"
quick "100 KB quoted text" 0 "cat README.md; echo '$words'"
quick "100 KB line that names a key" 2 "cat $words a.key"

printf 'secrets-guard-env: %d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
