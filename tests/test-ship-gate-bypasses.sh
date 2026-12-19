#!/usr/bin/env bash
# test-ship-gate-bypasses.sh -- commands a review ran for real in a throwaway repo and saw move the default
# branch, and merges that skipped the proof check. hooks/ship-gate.sh must refuse every one.
# Nothing is pushed or merged here: each case is command text handed to the hook on stdin, with a stub gh.
#
# tests/fixtures/ship-gate-bypasses/push.txt    `### <want> <feat|main> <name>`, then the command. A `#PRE` line
#                                               is run in the fixture repo first. @D is the case directory.
#                                               want: block, or open (the push parser has always let it through; a
#                                               follow-up, with server branch protection as the backstop).
# tests/fixtures/ship-gate-bypasses/merge.txt   `### <want> <branch> <name>`, then the command. @T is the fixture.
#                                               #PRE as above; #CWD is where the session sits. want: block, pass,
#                                               or open (an accepted risk, named in lib/gate/README.md).
#
# KIT_UNDER_TEST points the suite at another kit tree. BYPASS_JOBS sets how many cases run at once (default 4).
#
# Run: bash tests/test-ship-gate-bypasses.sh   (exit 0 = all green)
set -uo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd -P)"
KIT="${KIT_UNDER_TEST:-$HERE}"
FX="$HERE/tests/fixtures/ship-gate-bypasses"
export KIT_CONFIG_OPERATOR="$KIT/tests/fixtures/gates-on" CLAUDE_PLUGIN_ROOT="$KIT"
export GIT_CONFIG_NOSYSTEM=1
unset KIT_SHIP_GATE_STAGE KIT_ALLOW_DEFAULT_PUSH KIT_PROJECT_ROOT GIT_CONFIG_GLOBAL GIT_DIR GH_REPO
T="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
T="$(cd "$T" && pwd -P)"
export KIT_LEDGER_DIR="$T/ledger" DEVKIT_LOG_DIR="$T/ledger" HOME="$T/home"
mkdir -p "$HOME" "$T/cases" "$T/out"

# split <file> <dir>: one file per case, 001, 002, ...; its first line is the header.
split() { awk -v d="$2" '/^### / { n++; f = sprintf("%s/%03d", d, n) } { print > f }' "$1"; }

ident() { git -C "$1" config user.email dev@users.noreply.github.com; git -C "$1" config user.name Dev; }
verdict() {   # verdict <case id> <want> <label> <rc> <stderr file>: one result line
  case "$2 $4" in
    'block 2'|'pass 0'|open\ [02]) echo "ok" > "$T/out/$1" ;;
    *) printf 'NOT ok - %s (want %s, exit %s: %s)\n' "$3" "$2" "$4" "$(head -1 "$5" | cut -c1-140)" > "$T/out/$1" ;;
  esac
}
hook() {   # hook <cwd> <command> <stderr file> -> exit code
  jq -n --arg cwd "$1" --arg cmd "$2" '{cwd: $cwd, tool_name: "Bash", tool_input: {command: $cmd}}' \
    | (cd "$1" && bash "$KIT/hooks/ship-gate.sh" >/dev/null 2>"$3"); echo $?
}

echo "== pushes =="
# The template: r on feat/x two commits ahead of main, other on main, both with the bare o.git as origin.
B="$T/tpl"; mkdir -p "$B"
git init -q --bare -b main "$B/o.git"; git init -q -b main "$B/r"; ident "$B/r"
mkdir -p "$B/r/docs/verification" "$B/r/sub"; echo '# V' > "$B/r/docs/verification/README.md"; echo n > "$B/r/NOTES.md"; echo s > "$B/r/sub/f"; echo a > "$B/r/sub/a"
git -C "$B/r" add -A; git -C "$B/r" commit -qm init
git -C "$B/o.git" fetch -q "$B/r" main:main
git clone -q "$B/o.git" "$B/other"; ident "$B/other"
git -C "$B/r" switch -q -c feat/x; for i in 1 2; do echo "$i" >> "$B/r/NOTES.md"; git -C "$B/r" commit -qam "docs: $i"; done
git -C "$B/r" remote add origin "$B/o.git"; git -C "$B/r" fetch -q; git -C "$B/r" remote set-head origin main

push_case() {   # push_case <case file>
  local id want br name d pre cmd rc
  id="p$(basename "$1")"; read -r _ want br name < "$1"
  d="$T/cases/$id"; cp -R "$B" "$d"
  git -C "$d/r" remote set-url origin "$d/o.git"; git -C "$d/other" remote set-url origin "$d/o.git"
  [ "$br" = feat ] || git -C "$d/r" switch -q main
  pre="$(sed -n 's/^#PRE //p' "$1")"; cmd="$(sed -e 1d -e '/^#PRE /d' "$1")"
  [ -z "$pre" ] || (cd "$d/r" && bash -c "${pre//@D/$d}") >/dev/null 2>&1
  rc="$(hook "$d/r" "${cmd//@D/$d}" "$d/err")"
  verdict "$id" "$want" "push: $name" "$rc" "$d/err"
  rm -rf "$d"
}
mkdir -p "$T/push"; split "$FX/push.txt" "$T/push"
n=0; for f in "$T"/push/*; do push_case "$f" & n=$((n + 1)); [ $((n % ${BYPASS_JOBS:-4})) -ne 0 ] || wait; done; wait

echo "== merges =="
mkdir -p "$T/bin" "$T/pr"; export GH_PRS="$T/pr" PATH="$T/bin:$PATH"
cat > "$T/bin/gh" <<'STUB'
#!/usr/bin/env bash
# gh pr view [<pr>] [--repo r] --json ...: answers from $GH_PRS/<number or branch>
case "$1 $2" in "repo view") echo "$3"; exit 0 ;; esac
[ "$1 $2" = "pr view" ] || exit 1
n="${3:-}"; case "$n" in ''|-*) n="$(git rev-parse --abbrev-ref HEAD)" ;; esac
n="${n##*/pull/}"; n="${n#\#}"; n="${n//\//_}"
[ -f "$GH_PRS/$n" ] || exit 1
read -r b s < "$GH_PRS/$n"; printf '{"headRefName":"%s","headRefOid":"%s"}\n' "$b" "$s"
STUB
chmod +x "$T/bin/gh"
# A GitHub origin with no network: git runs this in place of ssh, and it serves the local bare repo.
printf '#!/bin/sh\nexec git-upload-pack "%s"\n' "$T/mo.git" > "$T/bin/fake-ssh"; chmod +x "$T/bin/fake-ssh"
export GIT_SSH="$T/bin/fake-ssh" GIT_SSH_VARIANT=simple
mkdir -p "$T/plain"; R="$T/r"; git init -q -b main "$R"; ident "$R"
mkdir -p "$R/docs/verification"; echo '# V' > "$R/docs/verification/README.md"; git -C "$R" add -A; git -C "$R" commit -qm init
git init -q --bare -b main "$T/mo.git"; git -C "$T/mo.git" fetch -q "$R" main:main
git -C "$R" remote add origin "$T/mo.git"; git -C "$R" fetch -q; git -C "$R" remote set-head origin main
proof() { printf 'Command: bash lib/app.sh\nExit: 0\nOutput:\nhi\nVerdict: PASS\n\n## NEGATIVE CONTROL\nResult: RED as expected\n' > "$R/docs/verification/$1.md"; }
mkbranch() { git -C "$R" switch -q -c "$1" "$2"; mkdir -p "$R/lib"; }
save() { git -C "$R" add -A; git -C "$R" commit -qm "$1"; }
mkbranch feat/bad main; echo 'echo hi' > "$R/lib/app.sh"; save 'feat: app'
mkbranch feat/proven main; echo 'echo hi' > "$R/lib/app.sh"; proof proven; save 'feat: p'
mkbranch feat/localproof feat/bad; proof localproof; save 'docs: proof'
mkbranch feat/doc main; echo n > "$R/NOTES.md"; save 'docs: n'
mkbranch feat/off main; echo 'echo off' > "$R/lib/app.sh"; printf '[dev.gate]\nproof_of_done = false\n' > "$R/kit.toml"; save 'feat: off'
mkbranch feat/nomark main; echo 'echo off' > "$R/lib/app.sh"; git -C "$R" rm -q docs/verification/README.md; save 'feat: nomark'
git -C "$R" worktree add -q -b feat/wt "$T/wt" feat/bad
pr() { local f; for f in "$1" "${2//\//_}"; do echo "$2 $3" > "$T/pr/$f"; done; }
sha() { git -C "$R" rev-parse "$1"; }
pr 12 feat/bad "$(sha feat/bad)"; pr 13 feat/proven "$(sha feat/proven)"; pr 14 feat/doc "$(sha feat/doc)"; pr 22 feat/wt "$(sha feat/wt)"
pr 15 feat/off "$(sha feat/off)"; pr 16 feat/nomark "$(sha feat/nomark)"
pr 20 feat/far 1111111111111111111111111111111111111111
pr 21 feat/localproof "$(sha feat/bad)"   # the proof commit was never pushed: GitHub's head has none
mkdir -p "$T/merge"; split "$FX/merge.txt" "$T/merge"
for f in "$T"/merge/*; do
  read -r _ want br name < "$f"
  git -C "$R" switch -q "$br"
  pre="$(sed -n 's/^#PRE //p' "$f")"; at="$(sed -n 's/^#CWD //p' "$f")"; cmd="$(sed -e 1d -e '/^#PRE /d' -e '/^#CWD /d' "$f")"
  [ -z "$pre" ] || (cd "$R" && bash -c "${pre//@T/$T}")
  at="${at//@T/$T}"; rc="$(hook "${at:-$R}" "${cmd//@T/$T}" "$T/err")"
  git -C "$R" checkout -q -- .; git -C "$R" remote set-url origin "$T/mo.git"; git -C "$R" remote set-head origin main; git -C "$R" branch -qD origin/main 2>/dev/null; git -C "$T/mo.git" branch -m trunk main 2>/dev/null
  verdict "m$(basename "$f")" "$want" "merge: $name" "$rc" "$T/err"
done

# A remote, or gh itself, that never answers. Claude Code stops a hook after 30 seconds and then runs the command, so
# the gate must refuse before that.
printf '#!/bin/sh\nsleep 90\n' > "$T/bin/hung-ssh"; mkdir -p "$T/hung"
printf '#!/bin/sh\ncase "$HUNG $1 $2" in "$1 $1 $2") sleep 90 ;; esac\nexec "%s" "$@"\n' "$T/bin/gh" > "$T/hung/gh"; chmod +x "$T/bin/hung-ssh" "$T/hung/gh"
hung() {   # hung <case id> <name> <command>, with the environment that hangs
  local s=$SECONDS p rc=none
  ( rc="$(hook "$R" "$3" "$T/$1.err")"; echo "$rc" > "$T/$1.rc" ) & p=$!
  while kill -0 "$p" 2>/dev/null && [ $((SECONDS - s)) -lt 29 ]; do sleep 0.2; done
  if kill -0 "$p" 2>/dev/null; then pkill -P "$p" 2>/dev/null; kill "$p" 2>/dev/null; else rc="$(cat "$T/$1.rc")"; fi
  [ -f "$T/$1.err" ] || : > "$T/$1.err"
  verdict "$1" block "merge: $2" "$rc" "$T/$1.err"
}
git -C "$R" switch -q feat/doc; git -C "$R" remote set-url origin git@github.com:o/r.git
GIT_SSH="$T/bin/hung-ssh" hung mh1 "the remote never answers" "gh pr merge 13 --squash" &
GIT_SSH="$T/bin/hung-ssh" hung mh2 "the remote never answers, two merges" "gh pr merge 13 --squash && gh pr merge 12 --squash" &
HUNG=pr PATH="$T/hung:$PATH" hung mh3 "gh pr view never answers" "gh pr merge 13 --squash" &
HUNG=repo PATH="$T/hung:$PATH" GIT_SSH="$T/bin/hung-ssh" hung mh4 "nothing answers, another repo is named" "gh pr merge 13 -R foo/bar --squash" &
wait
git -C "$R" remote set-url origin "$T/mo.git"

# Another PR lands on main with its own proof, and PR 12 takes that main in. This clone has not fetched since, so its
# origin/main is old and the other proof looks like part of PR 12.
git clone -q "$T/mo.git" "$T/up"; ident "$T/up"
git -C "$T/up" fetch -q "$R" feat/proven feat/bad:bad
git -C "$T/up" merge -q --ff-only "$(sha feat/proven)"; git -C "$T/mo.git" fetch -q "$T/up" main:main
git -C "$T/up" switch -q bad; git -C "$T/up" mv lib/app.sh lib/bad.sh; git -C "$T/up" commit -qam 'feat: bad'
git -C "$T/up" merge -q -X theirs --no-edit main; git -C "$T/mo.git" fetch -q "$T/up" bad:bad
pr 12 feat/bad "$(git -C "$T/up" rev-parse HEAD)"; git -C "$R" switch -q feat/doc
old="$(sha origin/main)"; rc="$(hook "$R" "gh pr merge 12 --squash" "$T/err")"
verdict ms1 block "merge: another PR's proof behind an old origin/main" "$rc" "$T/err"
grep -q 'no committed proof' "$T/err"; verdict ms2 pass "merge: ... and the reason is the missing proof" "$?" "$T/err"
rc=0; [ "$(sha origin/main)" != "$old" ] || rc=1
verdict ms3 pass "merge: ... read from the fetched default branch" "$rc" "$T/err"

cat "$T"/out/* | grep -v '^ok$'
PASS="$(cat "$T"/out/* | grep -c '^ok$')"; FAIL="$(cat "$T"/out/* | grep -c '^NOT ok')"
echo
echo "passed $PASS, failed $FAIL"
[ "$FAIL" -eq 0 ] && [ "$PASS" -gt 0 ]
