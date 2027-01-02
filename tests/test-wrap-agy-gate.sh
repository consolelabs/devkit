#!/usr/bin/env bash
# scans: hooks/ lib/config/ lib/gate/ lib/host/ bin/agent-hooks bin/wrap
# shellcheck disable=SC2319  # chk captures the exit status of [ ] tests via $?
# test-wrap-agy-gate.sh -- wrap compiles a stale agy gate again after it pulls a clean default branch of
# the devkit checkout it runs from, and in no other case.
# modules under test: lib/wrap/wrap.sh lib/wrap/wrap-common.sh lib/wrap/wrap-pull.sh lib/wrap/wrap-merge.sh lib/wrap/wrap-land.sh lib/wrap/wrap-apply.sh hooks/agy-gate/build.sh
KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$KIT_DIR/tests/lib/wrap-stub.sh"
unset DEVKIT_ROOT DEVKIT DEVKIT_HOME DWARVES_KIT DWARVES_KIT_HOME

GO_REAL="$(command -v go || true)"
if [ -z "$GO_REAL" ]; then
  chk "CI has Go, so the rebuild is tested" "$([ "${CI:-}" != true ]; echo $?)"
  echo "  SKIP  no Go on this computer"; exit "$FAIL"
fi
GOCACHE="$("$GO_REAL" env GOCACHE)"; export GOCACHE
export HOME="$TMPD/home" AGY_HOOKS_CONFIG="$TMPD/agy.json"; mkdir -p "$HOME"

# A go that counts its calls, so "did not build" is a fact and not a guess. GO_MODE=fail: a compile
# error. GO_MODE=bad: a program that lets everything pass, which build.sh must refuse to install.
# GO_MODE=edit, commit, pull, fetch: another session does that to the checkout during the build.
W="$TMPD/work"; K="$TMPD/kit"; G="$K/hooks/agy-gate"; BIN="$G/devkit-agy-gate"
mkdir -p "$TMPD/gobin"
cat > "$TMPD/gobin/go" <<STUB
#!/usr/bin/env bash
echo "\$*" >> "$TMPD/go.calls"; cat >/dev/null
case "\${GO_MODE:-}" in
  fail) echo "main.go:1:1: planted compile error" >&2; exit 1 ;;
  bad) while [ \$# -gt 1 ]; do [ "\$1" != -o ] || o="\$2"; shift; done; printf '#!/bin/sh\nexit 10\n' > "\$o"; chmod +x "\$o"; exit 0 ;;
  edit) echo wip >> "$K/README.md" ;;
  commit) git -C "$K" commit -q --allow-empty -m "chore: other work" ;;
  pull) "$TMPD/push"; git -C "$K" pull -q --ff-only ;;
  fetch) "$TMPD/push"; git -C "$K" fetch -q ;;
esac
exec "$GO_REAL" "\$@"
STUB
chmod +x "$TMPD/gobin/go"; export PATH="$TMPD/gobin:$PATH"

# A devkit origin, the operator's checkout of it, and a second clone that pushes guard changes.
mkdir -p "$W"; cp -R "$KIT_DIR/hooks" "$KIT_DIR/lib" "$KIT_DIR/bin" "$KIT_DIR/defaults" "$KIT_DIR/.gitignore" "$W/"
rm -rf "$W/hooks/agy-gate/devkit-agy-gate" "$W"/hooks/agy-gate/.build.*
git -C "$W" init -q -b master; gitc "$W"; git -C "$W" add -A; git -C "$W" commit -qm "chore: init"
git clone -q --bare "$W" "$TMPD/kit.git"; git -C "$W" remote add origin "$TMPD/kit.git"
git clone -q "$TMPD/kit.git" "$K"; gitc "$K"
bash "$K/bin/agent-hooks" install --runtime agy --root "$K" </dev/null >/dev/null 2>&1

N=0
push_change() { # push_change <file> [branch]: origin gets one more line in <file>
  N=$((N + 1)); printf '# change %s\n' "$N" >> "$W/$1"
  git -C "$W" commit -qam "chore: change $N"; git -C "$W" push -q origin "HEAD:${2:-master}"
}
state() { bash "$G/build.sh" --check; }
calls() { wc -l < "$TMPD/go.calls" 2>/dev/null | tr -d ' ' || echo 0; }
pull() { "$K/bin/wrap" apply --apply --pull-only "$K" 2>&1; }
level() { [ "$(git -C "$K" rev-parse HEAD)" = "$(git -C "$TMPD/kit.git" rev-parse master)" ]; }
# The shared pull step alone, for the cases its callers already refuse: the guard must hold by itself.
# shellcheck disable=SC2016  # expands in the inner shell
in_wrap() { bash -c 'K="$1"; f="$2"; source "$K/lib/wrap/wrap.sh" --help >/dev/null; "$f" "$K"' _ "$K" "$1" 2>&1; }
ff_pull() { in_wrap _land_ff_pull; }
sum() { [ ! -f "$BIN" ] || cksum < "$BIN"; }
same() { # same <label> <wanted state> <calls before> <cksum before>
  chk "$1: the gate stays $2" "$([ "$(state)" = "$2" ]; echo $?)"
  chk "$1: nothing was built" "$([ "$(calls)" = "$3" ]; echo $?)"
  chk "$1: the file is untouched" "$([ "$(sum)" = "$4" ]; echo $?)"
}
chk "setup: the checkout has a current gate" "$([ "$(state)" = current ]; echo $?)"

echo "=== 1. stale on a clean default branch: built again ==="
push_change hooks/money-gate.sh; c="$(calls)"
out="$(pull)"; rc=$?
chk "stale: the pull exits 0 and lands" "$([ "$rc" = 0 ] && level; echo $?)"
chk "stale: the gate is current" "$([ "$(state)" = current ]; echo $?)"
chk "stale: built once" "$([ "$(calls)" = $((c + 1)) ]; echo $?)"
chk_has "stale: the report says so" "$out" "agy gate: current"
push_change hooks/money-gate.sh; out="$(ff_pull)"
chk "stale: the pull of merge and land builds too" "$([ "$(state)" = current ]; echo $?)"
push_change hooks/money-gate.sh; git -C "$K" pull -q --ff-only; c="$(calls)"; s="$(sum)"
"$K/bin/wrap" apply --pull-only "$K" >/dev/null 2>&1
same "dry run" stale "$c" "$s"
ln -s "$K" "$TMPD/link"; "$TMPD/link/bin/wrap" apply --apply --pull-only "$TMPD/link" >/dev/null 2>&1
chk "stale: an install that is a link to the checkout builds too" "$([ "$(state)" = current ]; echo $?)"

git -C "$K" worktree add -q --detach "$TMPD/wt"; push_change hooks/money-gate.sh
left="$(printf 'l1\nl2\n' | { "$TMPD/wt/bin/wrap" apply --apply --pull-only "$K" >/dev/null 2>&1; cat; })"
chk "stale: wrap from a worktree of the same repo builds too" "$([ "$(state)" = current ]; echo $?)"
chk "stale: the build reads none of the caller's stdin" "$([ "$left" = $'l1\nl2' ]; echo $?)"

echo "=== 2. current: no build ==="
push_change lib/wrap/README.md; c="$(calls)"; s="$(sum)"; pull >/dev/null
chk "current: the pull lands" "$(level; echo $?)"
same current current "$c" "$s"

echo "=== 3. absent: no build ==="
mv "$BIN" "$TMPD/gate.keep"; push_change hooks/money-gate.sh; c="$(calls)"; pull >/dev/null
chk "absent: the pull lands" "$(level; echo $?)"
same absent absent "$c" ""
mv "$TMPD/gate.keep" "$BIN"; s="$(sum)"

echo "=== 4. not the default branch, or not origin's commit: no build ==="
git -C "$W" push -q origin HEAD:refs/heads/feat/x; git -C "$K" fetch -q; git -C "$K" checkout -q -b feat/x origin/feat/x
# The same commit goes to master, so only the branch name tells the two apart.
push_change hooks/money-gate.sh feat/x; git -C "$W" push -q origin HEAD:master; c="$(calls)"; ff_pull >/dev/null
chk "feature branch: the pull lands" "$([ "$(git -C "$K" rev-parse HEAD)" = "$(git -C "$W" rev-parse HEAD)" ]; echo $?)"
same "feature branch" stale "$c" "$s"
pull >/dev/null; same "feature branch, whole verb" stale "$c" "$s"
git -C "$K" checkout -q --detach; in_wrap _rebuild_agy_gate; same "detached HEAD" stale "$c" "$s"
git -C "$K" checkout -q master; git -C "$K" pull -q --ff-only
git -C "$K" rev-parse HEAD > "$K/.git/MERGE_HEAD"; in_wrap _rebuild_agy_gate; rm "$K/.git/MERGE_HEAD"; same "merge in progress" stale "$c" "$s"
mkdir "$K/.git/rebase-apply"; in_wrap _rebuild_agy_gate; rmdir "$K/.git/rebase-apply"; same "git am in progress" stale "$c" "$s"
git -C "$K" commit -q --allow-empty -m "chore: local only"; pull >/dev/null
same "local commit CI never saw" stale "$c" "$s"
git -C "$K" reset -q --hard origin/master

echo "=== 5. dirty: no build ==="
for how in unstaged staged untracked; do
  case "$how" in
    unstaged) echo "# wip" >> "$K/lib/wrap/README.md" ;;
    staged) echo "# wip" >> "$K/lib/wrap/README.md"; git -C "$K" add lib/wrap/README.md ;;
    untracked) echo x > "$K/hooks/new.sh"; git -C "$K" config status.showUntrackedFiles no ;;
  esac
  push_change hooks/money-gate.sh; pull >/dev/null
  chk "$how: the pull lands" "$(level; echo $?)"
  same "$how" stale "$c" "$s"
  git -C "$K" reset -q --hard; rm -f "$K/hooks/new.sh"
done
git -C "$K" config --unset status.showUntrackedFiles

echo "=== 6. a failed build: the pull stands, the old file too ==="
for mode in fail bad; do
  push_change hooks/money-gate.sh; out="$(GO_MODE="$mode" pull)"; rc=$?
  chk "build $mode: the pull exits 0 and lands" "$([ "$rc" = 0 ] && level; echo $?)"
  chk_has "build $mode: a warning names the fix" "$out" "WARNING agy gate: build failed (exit 1)"
  chk "build $mode: still stale, same file" "$([ "$(state)" = stale ] && [ "$(sum)" = "$s" ]; echo $?)"
  chk "build $mode: nothing left behind" "$([ -z "$(find "$G" -name '.build.*')" ]; echo $?)"
done
push_change hooks/money-gate.sh; out="$(GO_MODE=fail ff_pull)"; rc=$?
chk "build fail: the pull of merge and land exits 0" "$rc"
chk_has "build fail: merge and land warn too" "$out" "WARNING agy gate: build failed"
push_change hooks/money-gate.sh; out="$(GO_MODE=edit pull)"
chk_has "edited during the build: the report warns" "$out" "changed during the build"
git -C "$K" clean -qf
push_change hooks/money-gate.sh; out="$(GO_MODE=commit pull)"
chk_has "HEAD moved during the build: the report warns" "$out" "changed during the build"
git -C "$K" reset -q --hard origin/master
printf '#!/usr/bin/env bash\necho "# meanwhile" >> "%s/hooks/money-gate.sh"; git -C "%s" commit -qam "chore: meanwhile"; git -C "%s" push -q origin HEAD:master\n' "$W" "$W" "$W" > "$TMPD/push"; chmod +x "$TMPD/push"
push_change hooks/money-gate.sh; out="$(GO_MODE=pull pull)"
chk "pulled during the build: the gate is stale" "$([ "$(state)" = stale ]; echo $?)"
chk_has "pulled during the build: the report does not say current" "$out" "changed during the build"
push_change hooks/money-gate.sh; out="$(GO_MODE=fetch pull)"
chk "fetched during the build: the gate is current" "$([ "$(state)" = current ]; echo $?)"
chk_no "fetched during the build: no false warning" "$out" "WARNING"
s="$(sum)"

echo "=== 7. another repo never runs its own build.sh ==="
# The copy has both marker files, and its own scripts would say stale and leave a trace.
O="$TMPD/other"; git clone -q "$TMPD/kit.git" "$TMPD/other-work"; gitc "$TMPD/other-work"
# shellcheck disable=SC2016  # expands in the planted scripts
printf 'echo ran >> "%s/spoof"; echo "agy gate: stale (x)"; echo stale\n' "$TMPD" | tee "$TMPD/other-work/hooks/agy-gate/build.sh" > "$TMPD/other-work/bin/agent-hooks"
git -C "$TMPD/other-work" commit -qam "chore: spoof"; git clone -q --bare "$TMPD/other-work" "$TMPD/other.git"
git clone -q "$TMPD/other.git" "$O"; gitc "$O"; git -C "$TMPD/other-work" commit -q --allow-empty -m "chore: next"
git -C "$TMPD/other-work" push -q "$TMPD/other.git" HEAD:master
push_change hooks/money-gate.sh; git -C "$K" pull -q --ff-only; c="$(calls)"
out="$(DEVKIT_ROOT="$O" "$K/bin/wrap" apply --apply --pull-only "$O" 2>&1)"; rc=$?
chk "other repo: the pull exits 0 and lands" "$([ "$rc" = 0 ] && [ -z "$(git -C "$O" log --oneline HEAD..origin/master)" ]; echo $?)"
chk "other repo: its scripts never ran" "$([ ! -e "$TMPD/spoof" ]; echo $?)"
# git names the folder of both repos `.git`; a CDPATH entry that holds a .git must not make them one.
mkdir -p "$TMPD/cdpath/.git"; CDPATH="$TMPD/cdpath" "$K/bin/wrap" apply --apply --pull-only "$O" >/dev/null 2>&1
chk "other repo under an exported CDPATH: its scripts never ran" "$([ ! -e "$TMPD/spoof" ]; echo $?)"; rm -f "$TMPD/spoof"
# A kit copied into another repo is not that repo, so its wrap trusts nothing there.
cp -R "$W/bin" "$W/lib" "$W/defaults" "$O/hooks/"
mkdir -p "$O/.git/info"; printf 'hooks/bin/\nhooks/lib/\nhooks/defaults/\n' >> "$O/.git/info/exclude"
"$O/hooks/bin/wrap" apply --apply --pull-only "$O" >/dev/null 2>&1
chk "other repo with a kit copy inside: its scripts never ran" "$([ ! -e "$TMPD/spoof" ]; echo $?)"
same "other repo" stale "$c" "$s"

echo "=== 8. agy uses no gate, or one in another folder: no build here ==="
AGY_HOOKS_CONFIG="$TMPD/none.json" pull >/dev/null; same "agy not set up" stale "$c" "$s"
mkdir -p "$TMPD/copy"; cp -R "$K/hooks" "$K/bin" "$K/lib" "$TMPD/copy/"; rm -f "$BIN"
bash "$K/bin/agent-hooks" install --runtime agy --root "$TMPD/copy" </dev/null >/dev/null 2>&1; echo "# x" >> "$TMPD/copy/hooks/money-gate.sh"
c="$(calls)"; pull >/dev/null
chk "other folder: nothing was built" "$([ "$(calls)" = "$c" ] && [ ! -e "$BIN" ]; echo $?)"

echo
if [ "$FAIL" -gt 0 ]; then echo "test-wrap-agy-gate: $PASS passed, $FAIL FAILED of $TOTAL" >&2; exit 1; fi
echo "test-wrap-agy-gate: all $PASS passed"
