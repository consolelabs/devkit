#!/usr/bin/env bash
# scans: hooks/ lib/config/ bin/agent-hooks tests/test-entry.sh
# test-agy-gate.sh -- the compiled agy gate (hooks/agy-gate) gives the answer of the six separate hooks it replaces.
# Each call runs three ways: one anchor-root.sh run per guard (how agy was wired before), run.sh with the
# binary, and run.sh without it. All three must print the same bytes.
set -uo pipefail
unset MONEY_GATE_REPOS MONEY_GATE_STRICT MONEY_GATE_LOG DEVKIT_ROOT CLAUDE_PLUGIN_ROOT KIT_PROJECT_ROOT DEVKIT DEVKIT_HOME DWARVES_KIT DWARVES_KIT_HOME
SRC="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); printf '  PASS  %s\n' "$1"; }
no() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$1"; }
T="$(mktemp -d "${TMPDIR:-/tmp}/dk-agy-gate.XXXXXX")" || exit 1
T="$(cd "$T" && pwd -P)"
trap 'rm -rf "$T"' EXIT
GOC="$(go env GOCACHE 2>/dev/null || true)"; [ -z "$GOC" ] || export GOCACHE="$GOC"
mkdir -p "$T/home/.aws" "$T/tmp" "$T/kit" "$T/repo/src" "$T/cfg"
cp -R "$SRC/hooks" "$SRC/lib" "$SRC/bin" "$T/kit/"; rm -f "$T/kit/hooks/agy-gate/devkit-agy-gate"
export HOME="$T/home" TMPDIR="$T/tmp" XDG_CACHE_HOME="$T/cache" KIT_LEDGER_DIR="$T/ledger" KIT_CONFIG_OPERATOR="$T/cfg" KIT_CONFIG_ROOT="$T/cfg"
H="$T/kit/hooks"; G="$H/agy-gate"; BIN="$G/devkit-agy-gate"; R="$T/repo"
echo k > "$HOME/.aws/credentials"; echo "K=1" > "$R/.env"; ln -s "$R/.env" "$R/src/link"; ln -s "$HOME/.aws" "$R/conf"; echo hi > "$R/README.md"
printf '| ID | T |\n|---|---|\n| AB-1 | a |\n' > "$R/BACKLOG.md"
git -C "$R" init -q -b master; git -C "$R" config user.email t@t; git -C "$R" config user.name t
git -C "$R" add README.md BACKLOG.md; git -C "$R" commit -qm "chore: init"
git -C "$R" update-ref refs/remotes/origin/master HEAD; git -C "$R" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/master
printf '| AB-2 | b |\n' >> "$R/BACKLOG.md"; git -C "$R" add BACKLOG.md

echo "=== 1. The early exits that the gate copies still stand in the guards ==="
# A red line here means: read the change in the guard, then change hooks/agy-gate/main.go and this line with it.
pin() { if grep -qF -- "$2" "$SRC/hooks/$1"; then ok "$1: ${2:0:60}"; else no "$1 no longer holds: $2"; fi; }
pin safety-gate.sh '*rm*|*find*|*git*push*|*git*reset*|*kubectl*|*psql*|*mysql*|*sqlite3*) ;;'
pin ship-gate.sh 'case "$_t" in *pr*merge*|*merge*pr*|*pulls*merge*|*merge*pulls*|*mergePullRequest*|*nablePullRequestAutoMerge*|*nqueuePullRequest*|*mergeBranch*|*gh*api*refs/heads*|*gh*api*/merges*) MERGE_TXT=1 ;; esac'
pin ship-gate.sh 'case "$_t" in *api*) case "$_t" in *gh*|*\$*) case "$_t" in *-X*|*--method*|*PUT*|*POST*|*PATCH*|*[[:space:]]-[fF]*|*--field*|*--raw-field*|*--input*) MERGE_TXT=1 ;; esac ;; esac ;; esac'
pin ship-gate.sh 'case "$CMD" in *erge*|*api*|*ueuePull*) MERGE_TXT=1 ;; esac'
# shellcheck disable=SC2016 # the text of the guard, not an expansion
pin ship-gate.sh '1*|*\\$'"'\\n'"'*|*git*push*|*gh*pr*create*|*gh*pr*new*) ;;'
pin commit-format.sh '*git*commit*) ;;'
pin board-row-gate.sh 'case "$CMD" in *git*commit*) ;; *) exit 0 ;; esac'
pin batch-debt-warn.sh "'^[[:space:]]*gh[[:space:]]+pr[[:space:]]+merge([[:space:]]|\$)'"
pin money-gate.sh '[ -n "${MONEY_GATE_REPOS:-}" ] || exit 0'
pin secrets-guard.sh '*".ssh"*|*id_*|*.pem*|*.key*) ;;'
pin secrets-guard.sh "OTHER_FILES='\\.ssh\\b|id_(rsa|ed25519|ecdsa|dsa)|\\.aws/|\\.config/(gh|cloudflared)/|\\.cloudflared/|\\.gnupg/|\\.git-credentials|\\.pem\\b|\\.p12\\b|\\.kube/config|\\.npmrc|\\.codex/auth\\.json'"
pin secrets-guard.sh 'case "$candidate" in */*|.*) ;; *) continue ;; esac'
pin secrets-guard.sh "sed -nE 's/(^|.*[;&|][[:space:]]*)cd[[:space:]]+([^;&|[:space:]]+).*/\\2/p'"
bins="$(sed -n '/^  case "\$BIN" in$/,/^  esac$/p' "$SRC/hooks/safety-gate.sh" | grep -E '^    [a-z0-9|]+\)$' | tr -d ' )\n' | tr '|' ' ')"
if [ "$bins" = "rmfindgitkubectlpsql mysql sqlite3" ]; then ok "safety-gate.sh judges the same commands"; else no "safety-gate.sh judges other commands now: $bins"; fi

if ! command -v go >/dev/null 2>&1; then
  [ "${CI:-}" = true ] && no "CI has no Go, so the compiled gate was not tested"
  echo "  SKIP  the compiled gate (no Go on this computer)"
else
echo "=== 2. Go tests, and the build that agent-hooks starts ==="
race=-race; CGO_ENABLED=1 go test -race -run NoSuchTest "$SRC/hooks/agy-gate/main.go" "$SRC/hooks/agy-gate/main_test.go" >/dev/null 2>&1 || race=""
if out="$(cd "$SRC/hooks/agy-gate" && go vet . && go test $race -count=1 . 2>&1)"; then ok "go vet, go test ${race:-(no race detector here)}"; else no "go test: $out"; fi
AGY_HOOKS_CONFIG="$T/agy.json" bash "$T/kit/bin/agent-hooks" install --runtime agy --root "$T/kit" >/dev/null 2>"$T/err"
if [ "$(bash "$G/build.sh" --check)" = current ]; then ok "agent-hooks install builds the gate"; else no "agent-hooks install left no gate: $(cat "$T/err")"; fi
if grep -q '^agy gate: current' <<<"$(AGY_HOOKS_CONFIG="$T/agy.json" bash "$T/kit/bin/agent-hooks" check --runtime agy)"; then ok "agent-hooks check names the gate"; else no "agent-hooks check names no gate"; fi
fi

pay() { jq -cn --arg t "$1" --arg k "$2" --arg v "$3" --arg r "$R" '{conversationId:"s1",cwd:$r,workspacePaths:[$r],toolCall:{name:$t,args:{($k):$v}}}'; }
guards_for() { jq -r --arg t "$1" '.devkit.PreToolUse[] | select(.matcher | split("|") | index($t)) | .hooks[].command | scan("hooks/([a-z-]+\\.sh)")[0]' "$H/agy-hooks.json"; }
gate() { local g a=(); for g in $(guards_for "$1"); do a+=("$H/$g"); done; printf '%s' "$2" | bash "$G/run.sh" --runtime agy --event PreToolUse "${a[@]}"; }
before() { # the first deny, else the first ask, of one run per guard
  local g out ask=""
  for g in $(guards_for "$1"); do
    out="$(printf '%s' "$2" | bash "$H/anchor-root.sh" --runtime agy --event PreToolUse "$H/$g")"
    case "$out" in '{"decision":"deny"'*) printf '%s\n' "$out"; return ;; ?*) ask="${ask:-$out}" ;; esac
  done
  [ -z "$ask" ] || printf '%s\n' "$ask"
}
word() { case "$1" in "") echo allow ;; '{"decision":"deny","reason":"'?*) echo deny ;; '{"decision":"ask","reason":"'?*) echo ask ;; *) echo "bad: $1" ;; esac; }
same() { # <want> <tool> <arg> <value>, or <want> raw <tool> <payload>
  local want="$1" tool="$2" p a b c
  if [ "$2" = raw ]; then tool="$3"; p="$4"; else p="$(pay "$2" "$3" "$4")"; fi
  a="$(before "$tool" "$p")"; b="$(gate "$tool" "$p")"
  c=$([ ! -x "$BIN" ] || mv "$BIN" "$BIN.off"; gate "$tool" "$p"; [ ! -f "$BIN.off" ] || mv "$BIN.off" "$BIN")
  if [ "$(word "$a")" = "$want" ] && [ "$a" = "$b" ] && [ "$a" = "$c" ]; then ok "$want: $tool ${4:0:50}"
  else no "$tool ${4:0:50}: want $want; before=$a gate=$b without binary=$c"; fi
}

echo "=== 3. The same bytes as the separate hooks ==="
for c in 'ls -la' 'git status' 'cat README.md' 'echo format' '' 'git commit -m "fix: ok" README.md'; do same allow run_command CommandLine "$c"; done
for c in 'rm -rf /' "bash -c 'r\\m -rf ~/x'" 'find . -delete' 'git push --force origin x' 'git push origin master' 'git reset --hard' 'kubectl delete pod x' \
  $'psql <<E\nDROP TABLE x;\nE' 'git commit -m "bad subject"' 'git commit -m "feat: add row"' 'cat .env' 'cat src/link' 'cd conf && cat credentials' \
  'cat ~/.aws/credentials' 'cp .env /tmp/x' 'ls; cat server.pem' 'git commit -m "bad" && rm -rf /'; do same deny run_command CommandLine "$c"; done
same deny view_file AbsolutePath "$R/.env"; same deny edit_file TargetFile "$R/src/link"; same allow view_file AbsolutePath "$R/README.md"; same allow write_file Path "$R/a"
for p in 'not json' '[1]' '' '{}{}'; do same deny raw run_command "$p"; done
same deny raw run_command '{"toolCall":{"name":"run_command","args":{"CommandLine":"r\u0000m -rf /"}}}'
head -c 300000 /dev/zero | tr '\0' 'x' > "$T/long"
big() { jq -cn --rawfile l "$T/long" --arg c "$1" --arg r "$R" '{cwd:$r,toolCall:{name:"run_command",args:{CommandLine:("echo " + $l + $c)}}}'; }
same allow raw run_command "$(big '')"; same deny raw run_command "$(big '; cat ./.env')"

echo "=== 4. Modules, ask, redaction ==="
printf '[modules]\nboard = false\nmoney_gate = true\n' > "$R/.kit.toml"
same allow run_command CommandLine 'git commit -m "feat: add row"'
export MONEY_GATE_REPOS=repo MONEY_GATE_STRICT=1
same ask edit_file TargetFile "$R/payment.go"; same ask write_file Path "$R/payment.go"; same deny edit_file TargetFile "$R/src/link"
unset MONEY_GATE_REPOS MONEY_GATE_STRICT; rm "$R/.kit.toml"
if out="$(unset HOME; AGY_GATE="$G/run.sh" HOME="$T/home" bash "$SRC/tests/test-entry.sh" 2>&1)"; then ok "test-entry.sh through the gate: $(tail -1 <<<"$out")"
else no "test-entry.sh through the gate: $(grep FAIL <<<"$out")"; fi

echo "=== 5. What goes wrong is a refusal ==="
LS="$(pay run_command CommandLine 'ls')"; RM="$(pay run_command CommandLine 'rm -rf /')"
expect() { local w; w="$(word "$3")"; if [ "$w" = "$2" ]; then ok "$1 -> $2"; else no "$1: want $2, got $w"; fi; }
expect "wrong event" deny "$(bash "$G/run.sh" --runtime agy --event Stop "$H/safety-gate.sh" <<<"$LS")"
expect "no guard named" deny "$(bash "$G/run.sh" --runtime agy --event PreToolUse <<<"$LS")"
full() { printf '%s' "$1" | (trap '' XFSZ; ulimit -f 0; bash "$G/run.sh" --runtime agy --event PreToolUse "$H/safety-gate.sh" "$H/secrets-guard.sh" 2>/dev/null); } # as in test-entry.sh
expect "a full temp disk under rm -rf /" deny "$(full "$RM")"
# The row itself, as agy starts it: a run.sh that is gone or cut short is refused, never silence.
row() { jq -r '.devkit.PreToolUse[0].hooks[0].command' "$H/agy-hooks.json" > "$T/row"; printf '%s' "$1" | DEVKIT_ROOT="$T/kit" bash "$T/row" 2>/dev/null; }
expect "the row: ls" allow "$(row "$LS")"; expect "the row: rm -rf /" deny "$(row "$RM")"
cp "$G/run.sh" "$T/run.sh"; rm "$G/run.sh"; expect "no run.sh (an older kit)" deny "$(row "$RM")"
cut_bad=""; for n in 0 90 400 700 1100 1500 2000 2600; do head -c "$n" "$T/run.sh" > "$G/run.sh"; [ "$(word "$(row "$RM")")" = deny ] || cut_bad="$cut_bad $n"; done
if [ -z "$cut_bad" ]; then ok "a cut run.sh refuses"; else no "run.sh cut at$cut_bad bytes is silent"; fi
cp "$T/run.sh" "$G/run.sh"
broken() { # <jq body> <payload>: both ways, with a jq on PATH that does not do its work
  mkdir -p "$T/badjq"; printf '#!/bin/sh\n%s\n' "$1" > "$T/badjq/jq"; chmod +x "$T/badjq/jq"
  printf '%s' "$2" | PATH="$T/badjq:$PATH" bash "$G/run.sh" --runtime agy --event PreToolUse "$H/safety-gate.sh"
}
both() { # <label> <jq body>
  expect "$1" deny "$(broken "$2" "$RM")"; [ -x "$BIN" ] || return 0
  mv "$BIN" "$BIN.off"; expect "$1, no binary" deny "$(DEVKIT_AGY_GATE_LIMIT=3 broken "$2" "$RM")"; mv "$BIN.off" "$BIN"
}
both "a broken jq" 'exit 127'
if [ -x "$BIN" ]; then
  mv "$BIN" "$BIN.off"; expect "a hanging jq, no binary" deny "$(DEVKIT_AGY_GATE_LIMIT=2 broken 'exec sleep 20' "$RM")"; mv "$BIN.off" "$BIN"
  expect "a full temp disk under ls: judged without the disk" allow "$(full "$LS")"
  mv "$BIN" "$BIN.off"; expect "a full temp disk, no binary" deny "$(full "$RM")"; mv "$BIN.off" "$BIN"
  # The gate alone starts no process for a routine call: the bash on PATH only leaves a mark here.
  mkdir "$T/path"; printf '#!/bin/sh\n: > "%s/bash-ran"\nexit 1\n' "$T" > "$T/path/bash"; chmod +x "$T/path/bash"
  alone() { rm -f "$T/bash-ran"; printf '%s' "$1" | PATH="$T/path:$PATH" "$BIN" "$H" "$H/safety-gate.sh" "$H/secrets-guard.sh"; }
  out="$(alone "$LS")"; if [ -z "$out" ] && [ ! -e "$T/bash-ran" ]; then ok "ls starts no process"; else no "ls started a guard: $out"; fi
  out="$(alone "$RM")"; expect "control: a broken bash under rm -rf /" deny "$out"; if [ -e "$T/bash-ran" ]; then ok "control: rm -rf / starts the guard"; else no "rm -rf / started no guard"; fi
  cp "$H/safety-gate.sh" "$T/keep"; printf '#!/bin/bash\necho new rule >&2\nexit 2\n' > "$H/safety-gate.sh"
  expect "a guard changed after the build judges ls" deny "$(gate run_command "$LS")"
  if [ "$(bash "$G/build.sh" --check)" = stale ]; then ok "build.sh --check says stale"; else no "build.sh --check does not say stale"; fi
  rm "$H/safety-gate.sh"; expect "a guard file that is gone" deny "$(gate run_command "$LS")"; cp "$T/keep" "$H/safety-gate.sh"
  cp "$BIN" "$T/bin"; put() { rm -f "$BIN"; cat > "$BIN"; chmod +x "$BIN"; }
  put </dev/null; expect "an empty binary" deny "$(gate run_command "$LS")"
  put <<<$'#!/bin/bash\nkill -9 $$'; expect "a killed binary" deny "$(gate run_command "$LS")"
  put <<<$'#!/bin/bash\nexit 0'; expect "a binary that says nothing" deny "$(gate run_command "$LS")"
  printf '\177ELF\0\0\0' | put; expect "a binary for another machine: ls" allow "$(gate run_command "$LS")"; expect "a binary for another machine: rm -rf /" deny "$(gate run_command "$RM")"
  cp "$T/bin" "$BIN"
fi

echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
