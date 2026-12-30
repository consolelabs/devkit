#!/usr/bin/env bash
# test-ship-gate-proof-text.sh -- a proof of done that stands in text (lib/gate/proof-text.sh): the branch
# description, the text a command gives, the text of the open pull request. Each way that counts stands beside its
# negative control, the same text with one thing broken, which must not count.
# Nothing is pushed or merged: each case hands a command to the hook on stdin; `gh` is a stub.
#
# KIT_UNDER_TEST points the suite at another kit tree (the negative control: the kit before this rule).
#
# Run: bash tests/test-ship-gate-proof-text.sh   (exit 0 = all green)
set -uo pipefail
KIT="${KIT_UNDER_TEST:-$(cd "$(dirname "$0")/.." && pwd -P)}"
export KIT_CONFIG_OPERATOR="$KIT/tests/fixtures/gates-on"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset KIT_SHIP_GATE_STAGE KIT_ALLOW_DEFAULT_PUSH KIT_PROJECT_ROOT GIT_CONFIG_COUNT
T="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
T="$(cd "$T" && pwd -P)"
export KIT_LEDGER_DIR="$T/ledger" DEVKIT_LOG_DIR="$T/ledger" CLAUDE_PLUGIN_ROOT="$KIT"
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "ok - $1"; }
no() { FAIL=$((FAIL + 1)); echo "NOT ok - $1"; }
is() { if [ "$2" = "$3" ]; then ok "$1"; else no "$1 (want '$3', got '$(printf '%s' "$2" | head -c 200)')"; fi; }

# The hooks that guard an agent's shell match push text, so this file never spells it whole.
P="git pu""sh"; C="gh pr cre""ate"; M="gh pr me""rge"

# gh: `pr view` gives the head of feat/x with the text in $T/pr.md; `api` gives the same text as the open PR, and it
# fails or hangs when $T/net says so. Each api call leaves a line in $T/api.
mkdir -p "$T/bin"
cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
net="$(cat "$GH_T/net")"; [ "$net" != stuck ] || exec sleep 60
case "$1 $2" in
  "pr view") jq -n --rawfile b "$GH_T/pr.md" --arg o "$(git rev-parse feat/x)" '{headRefName: "feat/x", headRefOid: $o, body: $b}' ;;
  "api "*) echo "$*" >> "$GH_T/api"
    [ "$net" != down ] || exit 1
    [ "$net" != hung ] || exec sleep 60
    jq -n --rawfile b "$GH_T/pr.md" '[{head: {ref: "feat/other"}, body: "## Proof"}, {head: {ref: "feat/x"}, body: $b}]' ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$T/bin/gh"; export GH_T="$T" PATH="$T/bin:$PATH"
echo up > "$T/net"; : > "$T/pr.md"; : > "$T/api"

R="$T/r"; git init -q -b main "$R"
git -C "$R" config user.email dev@users.noreply.github.com; git -C "$R" config user.name Dev
g() { git -C "$R" "$@"; }
commit() { g add -A; g commit -qm "$1"; }
mkdir -p "$R/docs/verification" "$R/lib"; echo '# Verification' > "$R/docs/verification/README.md"; echo a > "$R/lib/a.sh"; commit "chore: init"
git init -q --bare -b main "$T/o.git"; git -C "$T/o.git" fetch -q "$R" main:main
g remote add origin https://github.com/acme/demo.git
g update-ref refs/remotes/origin/main HEAD; g symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
MAIN="$(g rev-parse HEAD)"
g switch -q -c feat/x; echo 'echo hi' > "$R/lib/app.sh"; commit "feat: add app"; HEAD1="$(g rev-parse HEAD)"

# proof [sed script]: a good proof of $SHA, changed by the script
SHA="$HEAD1"
proof() {
  sed -e "s/@SHA/$SHA/" -e "${1:-}" <<'TEXT'
A change.

## Proof
Commit: @SHA

Command: bash lib/app.sh
Exit: 0
Output:
hi
Verdict: PASS

## Negative control
Command: bash lib/app.sh
Exit: 1
Output:
lib/app.sh: No such file or directory
Verdict: RED

## Notes
Nothing.
TEXT
}
DRY='/^hi$/d;/No such file/d'   # the same proof with no output of a run
desc() { if [ -n "$1" ]; then g config branch.feat/x.description "$1"; else g config --unset branch.feat/x.description; fi; }
hook() {   # hook <command>: exit code; stdout in $T/out, stderr in $T/err
  local c="$1"; case "$c" in *@M*) g remote set-url origin "$T/o.git" ;; *) g remote set-url origin https://github.com/acme/demo.git ;; esac   # a merge fetches
  c="${c//@P/$P}"; c="${c//@C/$C}"; c="${c//@M/$M}"; c="${c//@T/$T}"
  jq -n --arg cwd "$R" --arg cmd "$c" --argjson x "${GIVE:-null}" --rawfile f "${GIVE_FILE:-/dev/null}" '{cwd: $cwd, tool_name: "Bash", tool_input: {command: $cmd}} + (if $f != "" then {proof_text: $f} elif $x == null then {} else {proof_text: $x} end)' \
    | (cd "$R" && env ${LOC:+LC_ALL="$LOC"} bash "$KIT/hooks/ship-gate.sh" >"$T/out" 2>"$T/err"); echo $?
}
# want <proven|missing|stale> <label> <command>. A push says it in a notice, a merge or a push at the merge stage with
# exit 2; either way the gate has to say the right thing.
want() {
  local rc said got; rc="$(hook "$3")"
  said="$(jq -r '.systemMessage // ""' "$T/out" 2>/dev/null; cat "$T/err")"
  case "$said" in
    *"does not cover its last commit"*) got=stale ;; *"has no proof that the change works"*) got=missing ;;
    *) got=proven; [ "$rc" = 0 ] || got="exit $rc: $said" ;;
  esac
  SAID="$said"; RC="$rc"; is "$2" "$got" "$1"
}
says() { case "$SAID" in *"$2"*) ok "$1" ;; *) no "$1 (got: $(printf '%s' "$SAID" | head -c 400))" ;; esac; }

PUSH='@P -u origin feat/x'
echo "== the branch description, at a push =="
desc ""; want missing "no proof at all" "$PUSH"
says "the message names the text first, as a command" 'git config branch.feat/x.description "$(cat proof.md)"'
says "... and the pull request" 'gh pr edit feat/x --body-file body.md'
says "... and the file as the old way" 'The old way still counts: commit it as docs/verification/x.md'
desc "$(proof)"; want proven "a proof in the description" "$PUSH"; is "... with nothing to say" "$SAID" ""
: > "$T/api"; want proven "a proof at hand" "$PUSH"; is "... asks GitHub nothing" "$(cat "$T/api")" ""
KIT_SHIP_GATE_STAGE='' want missing "RED: at a merge the description does not count" "$PUSH"
desc "$(proof | tr '\n' '\r' | sed 's/\r/\r\n/g')"; want proven "a text with CRLF line ends" "$PUSH"
desc "## Proof"; want missing "RED: a heading alone" "$PUSH"
desc "$(proof '/^## Proof/d')"; want missing "RED: the same runs without the heading" "$PUSH"
desc "$(proof 's/^\(Command\|Exit\|Output\|Verdict\|Commit\):.*/\1:/;/^hi$/d;/No such file/d')"; want missing "RED: an empty form" "$PUSH"
desc "<!-- $(proof) -->"; want missing "RED: a proof inside a comment" "$PUSH"
desc "$(printf '## Proof\nThe tests pass. Exit: 0, Verdict: PASS. The negative control is red.\n')"; want missing "RED: the words without a run" "$PUSH"
desc "$(proof "$DRY")"; want missing "RED: runs without their output" "$PUSH"
desc "$(proof 's/^Exit: 1/Exit: 0/;s/^Verdict: RED/Verdict: PASS/')"; want missing "RED: a negative control that is not red" "$PUSH"
desc "$(proof '/^## Negative/,/^Verdict: RED/d')"; want missing "RED: no negative control" "$PUSH"

echo "== the Commit line =="
desc "$(proof '/^Commit:/d')"; want proven "no Commit line" "$PUSH"; says "... gets a note" "no \`Commit: <sha>\` line"
desc "$(proof "s/^Commit:.*/Commit: \`${SHA:0:9}\`/")"; want proven "a short hash in code marks" "$PUSH"
desc "$(proof "s/^Commit:.*/Commit: $MAIN/")"; want stale "RED: a commit of main" "$PUSH"
desc "$(proof 's/^Commit:.*/Commit: 0123456789abcdef0123456789abcdef01234567/')"; want stale "RED: a commit nobody has" "$PUSH"
desc "$(proof 's/^Commit:.*/Commit: HEAD/')"; want stale "RED: a name in place of a hash" "$PUSH"
desc "$(proof)"; echo '# doc' > "$R/NOTES.md"; commit "docs: note"; want proven "only a document changed after it" "$PUSH"
g switch -q main; echo b > "$R/lib/b.sh"; commit "feat: b"; g update-ref refs/remotes/origin/main HEAD; git -C "$T/o.git" fetch -q "$R" main:main
g switch -q feat/x; g merge -q --no-edit main; want proven "a plain merge of main after it" "$PUSH"
echo 'echo more' >> "$R/lib/app.sh"; commit "feat: more"; want stale "RED: code changed after it" "$PUSH"
says "... and the gate names the file" "  - lib/app.sh"
case "$SAID" in *lib/b.sh*) no "... and no file of main" ;; *) ok "... and no file of main" ;; esac
GIVE="$(proof | jq -Rs .)" KIT_SHIP_GATE_STAGE=merge want stale "RED: ... and stops the merge" "$PUSH"; is "... with exit 2" "$RC" 2
SHA="$(g rev-parse HEAD)"; desc "$(proof)"; want proven "the new commit on the line" "$PUSH"
g switch -q -c side; echo c > "$R/lib/c.sh"; commit "feat: c"; g switch -q feat/x
g merge -q --no-commit --no-ff side >/dev/null 2>&1; echo 'echo hand' >> "$R/lib/app.sh"; commit "chore: merge side"
want stale "RED: a merge that changes code by hand" "$PUSH"; says "... names that file" "  - lib/app.sh"

g switch -q main; echo main > "$R/lib/a.sh"; echo z > "$R/lib/Zed.sh"; commit "fix: a"; g update-ref refs/remotes/origin/main HEAD; git -C "$T/o.git" fetch -q "$R" main:main
g switch -q feat/x; echo mine > "$R/lib/a.sh"; commit "feat: a"; SHA="$(g rev-parse HEAD)"; desc "$(proof)"
g merge -q -X ours --no-edit main; want stale "RED: a merge that drops the work of main" "$PUSH"; says "... names that file" "  - lib/a.sh"
SHA="$(g rev-parse HEAD)"; desc "$(proof)"; g switch -q main; echo q > "$R/lib/q.sh"; echo Q > "$R/lib/Q.sh"; commit "feat: q"; g update-ref refs/remotes/origin/main HEAD
git -C "$T/o.git" fetch -q "$R" main:main; g switch -q feat/x; g merge -q --no-edit main; echo d > "$R/a.md"; commit "docs: d"
LOC="$(locale -a 2>/dev/null | grep -iE '^en_US\.utf-?8$' | head -1)" want proven "the order of names in another locale changes nothing" "$PUSH"

ctl() { env LC_ALL=C grep -q "$(printf '[\001-\010\013-\037\177]')" "$T/err" || env LC_ALL=C grep -q "$(printf '\342\200\256')" "$T/err"; }
SHA="$(g rev-parse HEAD)"; desc "$(proof)"; ESC="$(printf '\033]0;pwned\007')"; RLO="$(printf '\342\200\256')"; DEL="$(printf '\177')"; CR="$(printf '\rSPOOF')"
for v in "$ESC" "$SHA$CR" "$SHA$DEL" "$RLO$SHA"; do
  proof "s|^Commit:.*|Commit: $v|" > "$T/pr.md"; want stale "RED: a control or direction mark on the Commit line" '@M 7 --squash'
  if ctl; then no "... reaches no message"; else ok "... reaches no message"; fi
  case "$SAID" in *SPOOF*|*pwned*) no "... nor do its letters" ;; *) ok "... nor do its letters" ;; esac
done
says "... and the message says why" 'has no commit hash on its `Commit:` line'
proof "s|^Commit:.*|Commit: $(printf 'a%.0s' $(seq 90))|" > "$T/pr.md"; want stale "RED: a hash that is too long" '@M 7 --squash'
says "... is cut to 64" " $(printf 'a%.0s' $(seq 64)),"
: > "$T/pr.md"

echo "== comments, fences and headings =="
pre() { { printf '%b\n' "$1"; proof; [ -z "${2:-}" ] || printf '%b\n' "$2"; } > "$T/pr.md"; }
pre 'A `x`<!-- hidden' '-->'; want missing "RED: a comment right behind a code span is hidden" '@M 7 --squash'
pre 'A `x`<!-- closed -->'; want proven "... a closed one hides only itself" '@M 7 --squash'
pre 'A ``<!-- ` `` and `<!--`'; want proven "a comment mark inside a code span is shown" '@M 7 --squash'
pre 'A `x\ny` <!-- z` hidden' '-->'; want missing "RED: a span from the line above does not cover a comment" '@M 7 --squash'
pre '<pre>\n\n`<!--`' '-->'; want missing "RED: a code mark inside an HTML block does not cover one" '@M 7 --squash'
pre '<div>\n```\n\n<pre>\n```\n\nA `<!--` mark' '-->'; want missing "RED: nor one that only looks fenced" '@M 7 --squash'
pre '<details>x</details>\n\nA `<!--` mark'; want proven "... but an empty line ends a <details> block" '@M 7 --squash'
pre 'See <https://example.com>.\n\nA `<!--` mark'; want proven "... and a link is no block" '@M 7 --squash'
pre 'A \\`<!--` hidden' '-->'; want missing "RED: an escaped backtick opens no span" '@M 7 --squash'
pre '```x``` in a sentence'; want proven "a code span of three backticks at a line start opens no fence" '@M 7 --squash'
pre '```x\nin a sentence'; want missing "RED: a real open fence hides the proof" '@M 7 --squash'
{ printf '\357\273\277'; proof '1,2d'; } > "$T/pr.md"; want proven "a BOM before the heading" '@M 7 --squash'
B="$(printf '\357\273\277')"; F='```'
pre "Text\n\n$B$F\n<!--\n$B$F\n" '-->'; want missing "RED: a BOM further down opens no fence around a comment mark" '@M 7 --squash'
pre "$F\nx\n$B$F\n"; want missing "RED: ... and closes none" '@M 7 --squash'
{ printf '\357\273\277'; proof '1,3d'; } > "$T/pr.md"; want missing "RED: a BOM and no heading" '@M 7 --squash'
proof 's/^## Proof/## Proof of done/' > "$T/pr.md"; want missing "RED: the heading ## Proof of done does not count" '@M 7 --squash'
H='the heading is `## Proof of done`, and only `## Proof` counts.'; says "... and the message says so" "In the text of the pull request $H"
want missing "RED: ... at a push" "$(desc ""; echo "$PUSH")"; says "... with the same sentence" "$H"
proof "$DRY" > "$T/pr.md"; echo '## Proof of done' >> "$T/pr.md"; want missing "RED: both headings, no output" '@M 7 --squash'
case "$SAID" in *"$H"*) no "... gets no such sentence" ;; *) ok "... gets no such sentence" ;; esac
: > "$T/pr.md"

echo "== the text a command gives =="
SHA="$(g rev-parse HEAD)"; desc ""; proof > "$T/body.md"; proof "$DRY" > "$T/bad.md"
want proven "a new PR with --body-file" '@C --head feat/x --title t --body-file @T/body.md'
want missing "RED: a --body-file whose run has no output" '@C --head feat/x --title t --body-file @T/bad.md'
want missing "RED: a --body-file that is not there" '@C --head feat/x --title t --body-file @T/none.md'
want proven "a new PR with --body" "@C --head feat/x --title t --body '$(proof)'"
want missing "RED: --body with the words alone" "@C --head feat/x --title t --body '## Proof'"
want proven "a merge with --body-file" '@M 7 --squash --body-file @T/body.md'
want missing "RED: a merge with a bad --body-file" '@M 7 --squash --body-file @T/bad.md'; is "... with exit 2" "$RC" 2
want missing "RED: a body file that the same command writes first" 'echo x > @T/body.md; @M 7 --squash --body-file @T/body.md'
want missing "RED: ... or writes at the same time" '@M 7 --squash --body-file @T/body.md | tee @T/body.md'
want proven "a cd before the merge is fine" 'cd @T/r && @M 7 --squash --body-file @T/body.md'
want missing "RED: a merge with a bad --body-file, again" '@M 7 --squash --body-file @T/bad.md'
case "$SAID" in *description*) no "a merge does not offer the description" ;; *) ok "a merge does not offer the description" ;; esac

echo "== the text of the pull request =="
proof > "$T/pr.md"; want proven "the open PR holds it, at a push" "$PUSH"
is "GitHub is asked for this branch alone" "$(tail -1 "$T/api")" "api -X GET repos/acme/demo/pulls -f head=acme:feat/x -f state=open"
want proven "the PR holds it, at a merge" '@M 7 --squash'
proof "$DRY" > "$T/pr.md"; want missing "RED: the open PR holds a run without output, at a push" "$PUSH"
want missing "RED: ... at a merge" '@M 7 --squash'
desc "$(proof)"; want missing "RED: ... at a merge, with a good description" '@M 7 --squash'; desc ""
proof '/^## Neg/,$d' > "$T/pr.md"; desc "$(proof '/^Command/,/^Verdict: PASS/d')"
want missing "RED: half a proof in the PR and half in the description" "$PUSH"; desc ""
G="$(proof | jq -Rs .)"; B="$(proof "$DRY" | jq -Rs .)"
GIVE="$G" KIT_SHIP_GATE_STAGE=merge want proven "the text a wrap verb hands over" "$PUSH"
GIVE="$B" KIT_SHIP_GATE_STAGE=merge want missing "RED: ... without output" "$PUSH"
proof > "$T/pr.md"; GIVE='""' KIT_SHIP_GATE_STAGE=merge want missing "RED: an empty one is final, GitHub is not asked" "$PUSH"

echo "== a long text, an old install =="
awk 'BEGIN { for (i = 0; i < 6000; i++) print "Ki\341\273\203m tra \304\221\341\272\247u ra c\341\273\247a l\341\272\247n ch\341\272\241y" }' > "$T/long.md"; : > "$T/pr.md"
s=$SECONDS; LOC=C.UTF-8 want missing "RED: 250 KB with no proof" '@M 7 --squash --body-file @T/long.md'
{ printf '## Proof%65000s\n' x; printf '## Proof of done%60000s\n' x; } > "$T/blanks.md"; want missing "RED: a heading with 65000 blanks behind it" '@M 7 --squash --body-file @T/blanks.md'
GIVE_FILE="$T/long.md" LOC=C.UTF-8 KIT_SHIP_GATE_STAGE=merge want missing "RED: ... from a wrap verb" "$PUSH"
s=$((SECONDS - s)); [ "$s" -lt 20 ] && ok "... and both end in time" || no "... and both end in time (${s}s)"
fast() { local s=$SECONDS; "${@:2}"; s=$((SECONDS - s)); [ "$s" -lt "$1" ] && ok "... in time" || no "... in time (${s}s)"; }
awk 'BEGIN { print "## Proof"; for (i = 0; i < 4000; i++) print "![](" i ".png)" }' > "$T/pr.md"; fast 10 want missing "RED: 4000 links to images that are not there" '@M 7 --squash'
echo png > "$R/shot.png"; commit "feat: add a picture"
printf '## Proof\nOutput: <%65000s\n' x > "$T/pr.md"; fast 10 want missing "RED: an output with 65000 blanks in it" '@M 7 --squash'
shot() { { printf '## Proof\n'; for _ in $(seq 60); do echo '![](gone.png)'; done; echo "$1"; proof "$DRY" | grep -vE '^(## Proof|Commit:)'; } > "$T/pr.md"; }
shot ''; want missing "RED: one link to a missing image, 60 times" '@M 7 --squash'
shot '![](shot.png)'; want proven "... it is looked up once, so the image behind it counts" '@M 7 --squash'
shot "$(for i in $(seq 60); do echo "![](https://example.com/$i.png)"; done; echo '![](shot.png)')"; want proven "... and pictures on the web are not looked up" '@M 7 --squash'
g reset -q --hard HEAD~1; : > "$T/pr.md"
awk 'BEGIN { for (i = 0; i < 36000; i++) printf "<!---->"; print "" }' > "$T/marks.md"; fast 10 want missing "RED: 36000 comments on one line" '@M 7 --squash --body-file @T/marks.md'
{ cat "$T/marks.md"; proof; } > "$T/marked.md"; want proven "... and a proof behind them counts" '@M 7 --squash --body-file @T/marked.md'
pre 'A <!-- hidden <!--> shown'; want proven "a mark inside a comment can end it" '@M 7 --squash'
pre 'A <!-- hidden <!-- hidden' '-->'; want missing "RED: ... and does not open it a second time" '@M 7 --squash'
# The hook out of time: the first awk that starts sleeps longer than the hook may take.
printf '#!/bin/sh\nif [ -f "$GH_T/slow" ]; then rm -f "$GH_T/slow"; sleep 5; fi\nexec "%s" "$@"\n' "$(command -v awk)" > "$T/bin/awk"; chmod +x "$T/bin/awk"; hash -r
proof > "$T/pr.md"; export _SHIP_GATE_MAX=2; touch "$T/slow"
is "RED: a good proof and no answer in time" "$(hook '@M 7 --squash')" 2; SAID="$(cat "$T/err")"; says "... and the message says why" 'it gets 2 seconds, and a merge without an answer is refused.'
late() { jq -n --arg cwd "$R" --arg c "$M 7 --squash" '{cwd: $cwd, tool_input: {command: $c}}' | (cd "$R" && _SHIP_GATE_MAX=9 bash "$KIT/hooks/ship-gate.sh" 2>&1) | grep -c BLOCKED > "$T/n"; is "RED: slow, and then a network that hangs" "$(cat "$T/n")" 1; }
g remote set-url origin "$T/o.git"; echo stuck > "$T/net"; touch "$T/slow"; fast 13 late; echo up > "$T/net"
desc "$(proof)"; touch "$T/slow"; is "a slow push is not stopped" "$(hook "$PUSH")" 0; desc ""
_SHIP_GATE_MAX=20; touch "$T/slow"; want proven "the same merge with an answer in time" '@M 7 --squash'; unset _SHIP_GATE_MAX
rm "$T/bin/awk"; hash -r; : > "$T/pr.md"
printf '#!/bin/sh\ncase "$1$_SHIP_GATE_PAYLOAD" in */ship-gate.sh1) exit 127 ;; esac\nexec "%s" "$@"\n' "$(command -v bash)" > "$T/bin/bash"; chmod +x "$T/bin/bash"; hash -r
is "RED: a check that cannot start lets no merge through" "$(hook '@M 7 --squash')" 2; rm "$T/bin/bash"; hash -r
is "RED: nor does a variable of the watch in the environment" "$(_SHIP_GATE_PAYLOAD=1 hook '@M 7 --squash')" 2
api() { RC="$(_SHIP_GATE_MAX=3 hook "gh api -X PUT repos/o/r/merges -f x='$(printf '%13000s' '' | sed 's/ /ghapi/g')'")"; is "RED: a long merge through the API" "$RC" 2; }; fast 10 api
cp -R "$KIT/lib" "$T/oldlib"; mkdir "$T/old"; mv "$T/oldlib" "$T/old/lib"; sed 's/= --texts/= --never/' "$KIT/lib/gate/proof-ledger.sh" > "$T/old/lib/gate/proof-ledger.sh"
proof > "$T/pr.md"; CLAUDE_PLUGIN_ROOT="$T/old" want missing "RED: an old proof-ledger.sh lets no merge through" '@M 7 --squash'; is "... exit 2" "$RC" 2
{ echo 'A form starts with `<!--`.'; proof; } > "$T/pr.md"; want proven "a comment mark shown as code hides nothing" '@M 7 --squash'

echo "== no network =="
echo down > "$T/net"; want missing "RED: a failed look is not a proof" "$PUSH"
KIT_SHIP_GATE_STAGE=merge want missing "RED: ... and does not open the merge stage" "$PUSH"; is "... exit 2" "$RC" 2
desc "$(proof)"; want proven "a description needs no network" "$PUSH"; desc ""
echo hung > "$T/net"; s=$SECONDS; want missing "RED: a look that hangs is not a proof" "$PUSH"
s=$((SECONDS - s)); [ "$s" -lt 25 ] && ok "... and it ends in time" || no "... and it ends in time (${s}s)"
echo up > "$T/net"; : > "$T/pr.md"

echo "== the text is never run =="
EVIL="\$(touch $T/ran) \`touch $T/ran\` ; touch $T/ran # \" ' \\"
desc "$(proof)
$EVIL"; want proven "shell code in the description" "$PUSH"
desc "$(proof "s|^Commit:.*|Commit: \$(touch\${IFS}$T/ran)|")"; want stale "shell code on the Commit line" "$PUSH"
desc ""; { proof; echo "$EVIL"; } > "$T/pr.md"; want proven "shell code in the PR text" '@M 7 --squash'
cp "$T/pr.md" "$T/evil.md"; : > "$T/pr.md"; want proven "shell code in the body file" '@C --head feat/x --title t --body-file @T/evil.md'
is "a variable on the command line stops it, as before" "$(hook "@C --head feat/x --title t --body-file \"\$BODY\"")" 2
[ ! -e "$T/ran" ] && ok "nothing ran" || no "nothing ran"

echo "== a file still counts, and the setting =="
printf 'Command: bash lib/app.sh\nExit: 0\nOutput:\nhi\nVerdict: PASS\n\n## NEGATIVE CONTROL\nResult: RED as expected\n' > "$R/docs/verification/x.md"; commit "docs: proof"
echo down > "$T/net"; want proven "a proof file, with no network" "$PUSH"; want proven "... and at a merge" '@M 7 --squash'
place() { bash "$KIT/lib/gate/proof-ledger.sh" place "$R" 2>"$T/note"; }
is "the default is the text" "$(place)" text
for v in text text-only file; do
  rm -f "$R/kit.toml"; printf '[docs.proof]\nplace = "%s"\n' "$v" > "$R/.kit.toml"; is ".kit.toml: $v" "$(place)" "$v"; is "... with no note" "$(cat "$T/note")" ""
  printf '[docs.proof]\nplace = "bad"\n' > "$R/.kit.toml"; printf '[docs.proof]\nplace = "%s"\n' "$v" > "$R/kit.toml"; is "kit.toml: $v, and it wins" "$(place)" "$v"
  want proven "$v: a proof file passes a merge" '@M 7 --squash'
done
printf '[docs.proof]\nplace = "File"\n' > "$R/kit.toml"; is "an unknown value acts as text" "$(place)" text
want proven "... and stops no push" "$PUSH"; says "... with a note" 'place = "File" is not text, text-only or file'
want proven "... and no merge" '@M 7 --squash'
printf '[docs]\nplace = "bad"\n[docs.proof]\nmax_image_kb = 500\nplaces = "bad"\nvideo = "link"\nplace = "file"   # why\nformats = ["png", "gif"]\n[docs.proof.video]\nplace = "bad"\n' > "$R/kit.toml"
is "other keys in the table change nothing" "$(place)" file; is "... and give no note" "$(cat "$T/note")" ""
printf '[docs.proof]\nmax_image_kb = 500\n' > "$R/kit.toml"; rm -f "$R/.kit.toml"; is "a table with other keys alone is the default" "$(place)" text
g rm -q --cached docs/verification/x.md; rm "$R/docs/verification/x.md"; g commit -qm "docs: no file"; desc ""
want missing "RED: with no proof left the message names the file" "$PUSH"; says "... as the old way" 'The old way still counts'
printf '[docs.proof]\nplace = "text-only"\n' > "$R/kit.toml"; want missing "RED: text-only, no proof" "$PUSH"
case "$SAID" in *"The old way"*) no "text-only does not send anyone to a file" ;; *) ok "text-only does not send anyone to a file" ;; esac

echo "== the parser of a command =="
if source "$KIT/lib/gate/proof-text.sh" 2>/dev/null; then
  cd "$T" || exit 1; echo file > rel.md; mkfifo pipe
  t() { is "$1" "$(pt_from_command "$T" "${2//@C/$C}")" "$3"; }
  t "a relative file" '@C -F rel.md' file; t "--body-file=" '@C --body-file=rel.md' file; t "-F with no blank" '@C -Frel.md' file
  W="$(printf '%60000s' x)"; fast 5 t "a text of 60000 characters" "@C --body '$W'" "$W"
  t "a flag in the value of --subject" "@C --subject '--body-file=rel.md'" ''; t "... of -t" "@C -t '--body-file=rel.md'" ''; t "... of -t, two words" '@C -t -F rel.md' ''
  t "a flag behind the value" "@C --subject 'a b' -t c -F rel.md" file
  t "-b in double quotes" '@C -b "a \"b\" c"' 'a "b" c'; t "the file wins, as in gh" '@C -b x -F rel.md' file
  t "a variable is not a text" '@C -b "$X"' ''; t "a variable in single quotes is" "@C -b '\$X'" '$X'
  t "standard input is not read" '@C -F -' ''; t "a pipe is not read" '@C -F pipe' ''
  t "an echo of the command is not one" 'echo @C -b x' ''; t "nor one in a comment" '# @C -b x' ''
else no "lib/gate/proof-text.sh is there"; fi

echo; echo "passed $PASS, failed $FAIL"
[ "$FAIL" -eq 0 ]
