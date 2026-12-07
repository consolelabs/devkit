#!/usr/bin/env bash
# test-guard-hardening.sh -- negative controls for the proof ledger, the lane classifier, the merge
# guard, the secret scan and the hook fast path. The push-time cases live in test-ship-gate-hardening.sh. KIT_UNDER_TEST points the suite at another kit tree.
set -uo pipefail
KIT="${KIT_UNDER_TEST:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/guard-hardening.XXXXXX")" || exit 1
trap 'rm -rf "$WORK"' EXIT
export HOME="$WORK/home" GIT_CONFIG_GLOBAL="$WORK/home/.gitconfig" GIT_CONFIG_NOSYSTEM=1
export XDG_CONFIG_HOME="$WORK/home/.config" DWARVES_KIT_LOG_DIR="$WORK/logs" KIT_CONFIG_OPERATOR="$WORK/none"
unset KIT_LEDGER_DIR KIT_PROJECT_ROOT CLAUDE_PLUGIN_ROOT
mkdir -p "$XDG_CONFIG_HOME"
git config --global user.name Test; git config --global user.email dev@acme.dev
PASS=0; FAIL=0
eq() { # eq <label> <got> <want>
  if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); echo "ok - $1"
  else FAIL=$((FAIL + 1)); echo "NOT ok - $1 (got '$2', want '$3')"; fi
}
rc() { "$@" >"$WORK/out" 2>&1; echo $?; }
said() { grep -qF -- "$1" "$WORK/out" && echo yes || echo no; }

echo "== proof-ledger: only a committed proof counts =="
PL="$KIT/lib/gate/proof-ledger.sh"
P="$WORK/proof"; git init -q -b main "$P"
git -C "$P" commit -q --allow-empty -m init; BASE="$(git -C "$P" rev-parse HEAD)"
mkdir -p "$P/src" "$P/docs/verification"
echo 'print(1)' > "$P/src/app.py"; git -C "$P" add -A; git -C "$P" commit -qm "feat: app"
CODE="$(git -C "$P" rev-parse HEAD)"
proof() { printf 'Command: x\nExit: 0\nOutput: 3 passed\nVerdict: PASS\nNEGATIVE CONTROL: revert, RED, restore\n'; }
DOC="$P/docs/verification/foo.md"
proof > "$DOC"
eq "untracked proof blocks" "$(rc bash "$PL" check "$P" "$BASE" foo)" 1
eq "the block names the uncommitted proof" "$(said 'docs/verification/foo.md has changes that are not committed')" yes
eq "proof-files leaves out an untracked proof" "$(bash "$PL" proof-files "$P" "$BASE")" ""
git -C "$P" add -A
eq "staged proof blocks" "$(rc bash "$PL" check "$P" "$BASE" foo)" 1
echo stub > "$DOC"; git -C "$P" add -A; git -C "$P" commit -qm "docs: stub"; proof > "$DOC"
eq "committed stub with an unstaged real proof blocks" "$(rc bash "$PL" check "$P" "$BASE" foo)" 1
git -C "$P" add -A; git -C "$P" commit -qm "docs: proof"; GOOD="$(git -C "$P" rev-parse HEAD)"
eq "committed proof passes" "$(rc bash "$PL" check "$P" "$BASE" foo)" 0
eq "committed proof passes with a named head" "$(rc bash "$PL" check "$P" "$BASE" foo "$GOOD")" 0
eq "an older head cannot borrow the proof in HEAD" "$(rc bash "$PL" check "$P" "$BASE" foo "$CODE")" 1
eq "a head that is no commit blocks" "$(rc bash "$PL" check "$P" "$BASE" foo nosuchref)" 1
git -C "$P" rm -q src/app.py docs/verification/foo.md; git -C "$P" commit -qm "docs: drop"
eq "a later revert in HEAD does not make the older head inert" "$(rc bash "$PL" check "$P" "$BASE" foo "$CODE")" 1
git -C "$P" reset -q --keep "$CODE"; mkdir -p "$P/docs/verification" "$P/img"
printf 'NEGATIVE CONTROL: x\n![after](../../img/a.png)\n' > "$DOC"
git -C "$P" add -A; git -C "$P" commit -qm "docs: image proof"; echo png > "$P/img/a.png"
eq "an untracked image is no evidence" "$(rc bash "$PL" check "$P" "$BASE" foo)" 1
git -C "$P" add -A; git -C "$P" commit -qm "docs: image"
eq "a committed image behind ../ is evidence" "$(rc bash "$PL" check "$P" "$BASE" foo)" 0

echo "== lane-classify: file facts first, no silent zero =="
LC="$KIT/lib/classify/lane-classify.sh"
eq "migration path beats a typo" "$(bash "$LC" classify --files "db/migrations/002.sql" "typo in comment" 2>/dev/null)" full
eq "migration path beats a backfill phrase" "$(bash "$LC" classify --files "db/migrations/002.sql" "backfill the docs" 2>/dev/null)" full
eq "a typo in a plain file stays tiny" "$(bash "$LC" classify --files "src/a.py" "typo in comment" 2>/dev/null)" tiny
echo "# spec" > "$WORK/spec.md"
eq "check: unknown lane exits 64" "$(rc bash "$LC" check bogus-lane "add feature")" 64
eq "escalate: unknown lane exits 64" "$(rc bash "$LC" escalate bogus-lane "$WORK/spec.md")" 64
eq "deescalate: unknown lane exits 64" "$(rc bash "$LC" deescalate bogus-lane --root "$P")" 64
eq "deescalate: tiny still exits 0" "$(rc bash "$LC" deescalate tiny --root "$P")" 0
eq "floor: a missing base exits 1" "$(rc bash "$LC" floor "$P" nonexistent-ref-sha)" 1
eq "floor: a missing base prints a full line" "$(said 'full diff-unreadable: nonexistent-ref-sha..HEAD')" yes
eq "floor: a readable plain diff exits 0" "$(rc bash "$LC" floor "$P" "$BASE")" 0
# The consumer: ship_rule_floor must block on the unread diff, not only floor itself.
floor_rule() ( # shellcheck source=/dev/null
  . "$KIT/lib/gate/ship-rules.sh"; ship_rules_switch_on() { return 0; }
  ship_rule_floor "$P" "$1" HEAD hardening "" "$KIT/lib/gate/gate-ledger.sh" )
eq "ship_rule_floor blocks on an unreadable diff" "$(rc floor_rule nonexistent-ref-sha)" 2
eq "ship_rule_floor passes a plain diff" "$(rc floor_rule "$BASE")" 0

echo "== secret-scan: a binary attribute hides nothing =="
R="$WORK/scan"; git init -q -b main "$R"; mkdir -p "$R/scripts"; cp "$KIT/scripts/secret-scan.sh" "$R/scripts/"
scan() ( cd "$R" && bash scripts/secret-scan.sh )
git -C "$R" add -A
eq "clean tree passes" "$(rc scan)" 0
printf 'conf.txt binary\n' > "$R/.gitattributes"
# Built from parts so this file holds no key-shaped text.
printf 'id = %s%s\n' AKIA ABCDEFGHIJKLMNOP > "$R/conf.txt"; git -C "$R" add -A
eq "a key in a file marked binary fails" "$(rc scan)" 1
eq "the finding names the file" "$(said 'conf.txt:1')" yes
git -C "$R" mv conf.txt conf.png
eq "a .png name does not hide the key" "$(rc scan)" 1

echo "== pr-merge: a yes names the head commit =="
G="$WORK/gh"; mkdir -p "$G/bin"
cat > "$G/bin/gh" <<'STUB'
#!/usr/bin/env bash
d="$(cd "$(dirname "$0")/.." && pwd)"
case "$1 ${2:-}" in
"pr view")
  case "$5" in
  isDraft) echo false ;; headRefOid) echo headsha ;; mergeable) echo MERGEABLE ;; baseRefName) echo main ;;
  changedFiles) echo 1 ;; author) cat "$d/author" ;; body) cat "$d/body" ;;
  statusCheckRollup) echo '{"statusCheckRollup":[{"name":"t","conclusion":"SUCCESS"}]}' | jq -r "$7" ;;
  reviews) jq -r '[.[] | select(.state == "APPROVED") | .user.login] | join(" ")' "$d/reviews" ;;
  esac ;;
"api repos/{owner}/{repo}/pulls/7/files") echo "F $(cat "$d/file")" ;;
"api repos/{owner}/{repo}/contents/kit.toml"*) [ -f "$d/kit" ] || { echo "HTTP 404: Not Found"; exit 1; }; cat "$d/kit" ;;
"api repos/{owner}/{repo}/contents/repokit.toml"*) grep -q . "$d/toml" || { echo "HTTP 404: Not Found"; exit 1; }; cat "$d/toml" ;;
"api repos/{owner}/{repo}/pulls/7/reviews") cat "$d/reviews" ;;
"api repos/{owner}/{repo}/issues/7/comments") cat "$d/comments" ;;
*) exit 1 ;;
esac
STUB
chmod +x "$G/bin/gh"
DOORS='door_paths = ["hooks/"]'; SOLO=$'\nmaintainers = ["Owner"]'
review() { printf '[{"user":{"login":"%s"},"state":"APPROVED","commit_id":"%s","submitted_at":"2026-01-01T00:00:00Z"}]' "$1" "$2"; }
comment() { printf '[{"user":{"login":"%s"},"created_at":"t1","updated_at":"%s","body":"read it\\nSecond yes: %s\\r\\n"}]' "$1" "${3:-t1}" "$2"; }
merge() { # merge <author> <file> <toml> <reviews> <comments> -> exit code of a dry run
  printf '%s\n' "$1" > "$G/author"; printf '%s' "$2" > "$G/file"; printf '%s\n' "$3" > "$G/toml"
  printf '%s' "$4" > "$G/reviews"; printf '%s' "$5" > "$G/comments"
  echo 'One-way door: hooks. Second yes: #bob' > "$G/body"
  PATH="$G/bin:$PATH" rc bash "$KIT/scripts/pr-merge.sh" --dry-run 7
}
eq "door: approval of the head passes" "$(merge alice hooks/a.sh "$DOORS" "$(review bob headsha)" '[]')" 0
eq "door: approval of an older commit refuses" "$(merge alice hooks/a.sh "$DOORS" "$(review bob oldsha)" '[]')" 1
eq "door: the refusal is MRG-04" "$(said 'MRG-04 #bob has not approved head commit headsha')" yes
for f in kit.toml defaults/kit.toml repokit.toml .repokit/x _meta/next-id .gitattributes; do
  eq "harness path $f needs a review" "$(merge alice "$f" "$DOORS" '[]' '[]')" 1
done
eq "plain path needs none" "$(merge alice README.md "$DOORS" '[]' '[]')" 0

echo "== pr-merge: repokit.toml is read in full or refused =="
Q="'"
eq "single-quoted door still guards" "$(merge alice hooks/a.sh "door_paths = [${Q}hooks/${Q}]" '[]' '[]')" 1
eq "multi-line list with comments still guards" "$(merge alice hooks/a.sh $'door_paths = [ # ]\n  "lib/", # x\n  "hooks/",\n]' '[]' '[]')" 1
while IFS= read -r t; do
  eq "refused: $t" "$(merge alice README.md "$(printf '%b' "$t")" '[]' '[]')" 1
done <<'SHAPES'
"door_paths" = ["hooks/"]
repo.door_paths = ["hooks/"]
[repo]\ndoor_paths = ["hooks/"]
repo = { door_paths = ["hooks/"] }
door_paths = "hooks/"
door_paths = ["""hooks/"""]
door_paths = ["\\u0068ooks/"]
door_paths = ["hooks/"
door_paths = []\ndoor_paths = ["hooks/"]
[[door_paths]]
SHAPES

echo "== pr-merge: sole maintainer and agent author =="
AGENT=$'\nagent_author = "bot"'; TWO=$'\nmaintainers = ["owner", "bob"]'
eq "sole maintainer's own door PR passes" "$(merge owner hooks/a.sh "$DOORS$SOLO" '[]' '[]')" 0
eq "outsider's door PR refuses" "$(merge alice hooks/a.sh "$DOORS$SOLO" '[]' '[]')" 1
eq "outsider's own comment does not help" "$(merge alice hooks/a.sh "$DOORS$SOLO" '[]' "$(comment alice headsha)")" 1
eq "outsider's harness PR: an unlisted approval refuses" "$(merge alice scripts/a.sh "$DOORS$SOLO" "$(review mallory headsha)" '[]')" 1
eq "outsider's harness PR: the maintainer's approval passes" "$(merge alice scripts/a.sh "$DOORS$SOLO" "$(review owner headsha)" '[]')" 0
eq "sole maintainer's harness PR with no yes refuses" "$(merge owner scripts/a.sh "$DOORS$SOLO" '[]' '[]')" 1
eq "sole maintainer's harness PR with a head comment passes" "$(merge owner scripts/a.sh "$DOORS$SOLO" '[]' "$(comment owner headsha)")" 0
eq "a comment for an old head refuses" "$(merge owner scripts/a.sh "$DOORS$SOLO" '[]' "$(comment owner oldsha)")" 1
eq "an edited comment refuses" "$(merge owner scripts/a.sh "$DOORS$SOLO" '[]' "$(comment owner headsha t2)")" 1
eq "a comment by someone else refuses" "$(merge owner scripts/a.sh "$DOORS$SOLO" '[]' "$(comment mallory headsha)")" 1
eq "agent door PR with the owner's head comment passes" "$(merge bot hooks/a.sh "$DOORS$SOLO$AGENT" '[]' "$(comment owner headsha)")" 0
eq "agent door PR with the agent's own comment refuses" "$(merge bot hooks/a.sh "$DOORS$SOLO$AGENT" '[]' "$(comment bot headsha)")" 1
eq "two maintainers: the author's own door PR refuses" "$(merge owner hooks/a.sh "$DOORS$TWO" '[]' '[]')" 1
eq "two maintainers: the author's own comment refuses" "$(merge owner scripts/a.sh "$DOORS$TWO"$'\nagent_author = "owner"' '[]' "$(comment owner headsha)")" 1
eq "no maintainers list: a comment changes nothing" "$(merge owner scripts/a.sh "$DOORS" '[]' "$(comment owner headsha)")" 1

echo "== pr-merge: kit.toml [repo] first, repokit.toml second =="
kmerge() { # kmerge <kit.toml text> <merge args...> -> merge with a kit.toml on the base branch
  printf '%b\n' "$1" > "$G/kit"; shift; merge "$@"; rm -f "$G/kit"
}
KREPO='[repo]\ndoor_paths = ["hooks/"]\nmaintainers = ["Owner"]'
eq "[repo] door guards" "$(kmerge "$KREPO" alice hooks/a.sh '' '[]' '[]')" 1
eq "...and the refusal is MRG-04" "$(said 'MRG-04')" yes
eq "[repo] sole maintainer's own door PR passes" "$(kmerge "$KREPO" owner hooks/a.sh '' '[]' '[]')" 0
eq "[repo] wins over repokit.toml" "$(kmerge "$KREPO" alice hooks/a.sh 'door_paths = []' '[]' '[]')" 1
eq "a [dev] door_paths is another tool's" "$(kmerge "$KREPO\n[dev]\ndoor_paths = [\"docs/\"]" alice docs/a.md '' '[]' '[]')" 0
eq "no [repo]: repokit.toml still guards" "$(kmerge '[modules]\nboard = true' alice hooks/a.sh "$DOORS" '[]' '[]')" 1
eq "no [repo]: a plain path passes" "$(kmerge '[modules]\nboard = true' alice README.md "$DOORS" '[]' '[]')" 0
cp "$KIT/defaults/kit.toml" "$G/kit"
eq "a base branch with the old root kit.toml falls back too" "$(merge alice README.md "$DOORS" '[]' '[]')" 0
eq "...and its doors still guard" "$(merge alice hooks/a.sh "$DOORS" '[]' '[]')" 1
cp "$KIT/kit.toml" "$G/kit"
eq "the committed kit.toml reads clean" "$(merge alice README.md '' '[]' '[]')" 0
eq "...and guards install.sh" "$(merge alice install.sh '' '[]' '[]')" 1
rm -f "$G/kit"
while IFS= read -r t; do
  eq "refused: $t" "$(kmerge "$t" alice README.md '' '[]' '[]')" 1
done <<'SHAPES'
[modules]\nboard = true
[repos]\ndoor_paths = ["hooks/"]
door_paths = ["hooks/"]
door_paths = ["hooks/"]\n[repo]\nprofile = "x"
[[repo]]\ndoor_paths = ["hooks/"]
[repo]\nprofile = "x"\n[repo]\ndoor_paths = ["hooks/"]
[repo.door_paths]\nx = 1
["repo"]\ndoor_paths = ["hooks/"]
[repo]\n"door_paths" = ["hooks/"]
[repo]\ndoor_paths = ["hooks/"
SHAPES

echo "== pr-merge: --allow-harness-change pins the head and clears nothing =="
pin() { # pin <sha> <reviews> -> exit code of a dry run on a harness PR
  merge alice scripts/a.sh "$DOORS" "$2" '[]' >/dev/null
  PATH="$G/bin:$PATH" rc bash "$KIT/scripts/pr-merge.sh" --dry-run "--allow-harness-change=$1" 7
}
eq "the head sha without a review refuses" "$(pin headsha '[]')" 1
eq "the head sha with a review passes" "$(pin headsha "$(review bob headsha)")" 0
eq "an old sha with a review refuses" "$(pin oldsha "$(review bob headsha)")" 1
eq "an empty sha with a review refuses" "$(pin '' "$(review bob headsha)")" 1

echo "== hook fast path: a benign command never reaches awk =="
hook() { # hook <script> <command> -> exit code; the hook reads the text, nothing runs it
  jq -n --arg m "$2" '{tool_input: {command: $m}}' | (cd "$P" && "${TEST_BASH:-bash}" "$KIT/$1" >/dev/null 2>&1); echo $?
}
mkdir -p "$WORK/trap"
printf '#!/bin/sh\necho hit >> "%s/awk-ran"\nexec %s "$@"\n' "$WORK" "$(command -v awk)" > "$WORK/trap/awk"
chmod +x "$WORK/trap/awk"
for h in ship-gate safety-gate; do
  for c in 'ls -la' 'git status' 'cat README.md | head'; do
    rm -f "$WORK/awk-ran"; PATH="$WORK/trap:$PATH" hook "hooks/$h.sh" "$c" >/dev/null
    eq "$h: '$c' takes the fast path" "$([ -e "$WORK/awk-ran" ] && echo slow || echo fast)" fast
  done
done

echo "== safety-gate fast path: a disguised guarded command still blocks =="
# One command per line, read through printf %b: \\ is a backslash, \n a newline.
LONG="$(printf '%5000s' '' | tr ' ' x)"
for b in bash /bin/bash; do
  TEST_BASH="$b"
  while IFS= read -r c; do
    eq "$b blocks: $c" "$(hook hooks/safety-gate.sh "$(printf '%b' "$c")")" 2
  done <<'CMDS'
rm -rf data
r\\m -rf data
r''m -rf data
"rm" -rf data
r\\\nm -rf data
/bin/rm -rf data
eval "rm -rf data"
bash -c 'rm -rf data'
env X=1 xargs rm -rf data
echo $(rm -rf data)
git -C x reset --hard
g"it" re\\set --hard
fi''nd data -delete
kube"ctl" delete pod x
psql -c "DROP TABLE x"
CMDS
  eq "$b blocks after a 5000-character argument" "$(hook hooks/safety-gate.sh "echo $LONG; r''m -rf data")" 2
  eq "$b allows a build artifact delete" "$(hook hooks/safety-gate.sh "rm -rf node_modules")" 0
done
unset TEST_BASH

echo "---"; echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
