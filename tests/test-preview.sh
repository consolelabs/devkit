#!/usr/bin/env bash
# test-preview.sh -- bin/preview against a scratch repo with a local origin. No network, no browser: the
# "app" is a shell line that writes HTML, and curl plays the browser.
set -uo pipefail
KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
for tool in node jq curl; do command -v "$tool" >/dev/null || { echo "SKIP: $tool is missing"; exit 0; }; done
T="$(mktemp -d "${TMPDIR:-/tmp}/kit-preview.XXXXXX")" || exit 1
T="$(cd "$T" && pwd -P)"
trap 'preview --stop >/dev/null 2>&1; rm -rf "$T"' EXIT
PASS=0; FAIL=0
eq()  { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); else FAIL=$((FAIL+1)); echo "FAIL $1: want [$3], got [$2]"; fi; }
has() { case "$2" in *"$3"*) PASS=$((PASS+1)) ;; *) FAIL=$((FAIL+1)); echo "FAIL $1: no [$3] in [$2]" ;; esac; }

export PREVIEW_HOME="$T/home" KIT_CONFIG_OPERATOR="$T/op" TMPDIR="$T/tmp"
mkdir -p "$T/op" "$T/tmp" "$T/bin"
PORT="$(node -e 'const s=require("net").createServer().listen(0,"127.0.0.1",()=>{console.log(s.address().port);s.close()})')"
printf '[preview]\nport = %s\n' "$PORT" > "$T/op/kit.toml"
URL="http://127.0.0.1:$PORT"
preview() { (cd "$T/repo" && "$KIT_DIR/bin/preview" "$@"); }
g()    { git -C "$T/repo" -c user.name=t -c user.email=t@users.noreply.github.com -c commit.gpgsign=false -c push.negotiate=false "$@"; }
push() { g add -A && g commit -qm "$1" && g push -q origin "HEAD:refs/heads/$1"; }
ask()  { curl -sg --noproxy '*' --path-as-is "$@"; }
page() { ask -H "cookie: preview=$1" "$URL$2"; }
code() { ask -o /dev/null -w '%{http_code}' "$@"; }

git init -q --bare "$T/origin.git"; git init -q "$T/repo"; g remote add origin "$T/origin.git"
mkdir -p "$T/repo/web/node_modules"; echo main > "$T/repo/web/node_modules/pkg"; echo node_modules > "$T/repo/.gitignore"
echo secret > "$T/outside"
cat > "$T/repo/web/build.sh" <<'SH'
sleep "$(cat delay)"; mkdir -p dist/assets; cp page dist/index.html
[ ! -e broken ] || { echo "the build broke"; exit 1; }
env > dist/env.txt; cat node_modules/pkg > dist/pkg.txt
echo touched > node_modules/pkg; echo 'let a' > dist/assets/a.js; echo hidden > dist/.env; ln -s "$(cat outside)" dist/link.txt
SH
echo 0 > "$T/repo/web/delay"; echo one > "$T/repo/web/page"; echo "$T/outside" > "$T/repo/web/outside"; echo 1 > "$T/repo/web/package-lock.json"
cat > "$T/repo/kit.toml" <<'TOML'
[dev.preview.web]
paths   = ["web", "gone"]
build   = "bash build.sh"
out     = "web/dist"
modules = "web/node_modules"
install = "mkdir node_modules && echo own > node_modules/pkg"
env     = ["PREVIEW_TEST_FLAG"]
TOML
push feat/one; ONE="$(g rev-parse HEAD)"

echo "== a branch becomes a page"
out="$(GH_TOKEN=token PREVIEW_TEST_FLAG=on preview feat/one --to '/settings?tab=a&b=1' 2>"$T/err")"
has "the link and the short commit" "$out" "$URL/_p/feat-one?to=/settings%3Ftab%3Da%26b%3D1  (${ONE:0:7}, "
has "a path that the branch lacks is named" "$(cat "$T/err")" "not on this branch: gone"
head="$(ask -D - -o /dev/null "$URL/_p/feat-one?to=/settings%3Ftab%3Da")"
has "the link sets the cookie" "$head" "set-cookie: preview=feat-one;"
has "the link goes to the page" "$head" "location: /settings?tab=a"
eq "the page" "$(page feat-one /)" one
eq "a page of the router" "$(page feat-one /settings -H 'accept: text/html')$(ask -H 'cookie: preview=feat-one' -H 'accept: text/html' "$URL/settings")" "not foundone"
has "a file with its type and the commit" "$(ask -D - -H 'cookie: preview=feat-one' "$URL/assets/a.js" | tr -d '\r' | sort | tr '\n' ' ')" "text/javascript"
has "each answer names the commit" "$(ask -D - -H 'cookie: preview=feat-one' "$URL/")" "x-preview-commit: $ONE"
eq "the commit of a preview" "$(ask "$URL/_p/feat-one/commit")" "$ONE"
eq "no cookie, no page" "$(code "$URL/")" 404
eq "only 127.0.0.1 answers" "$(code --max-time 3 "http://127.0.0.2:$PORT/_p/")" 000
eq "no service worker" "$(code -H 'service-worker: script' -H 'cookie: preview=feat-one' "$URL/assets/a.js")" 404

echo "== the build sees no tokens and does not touch the packages of main"
env_seen="$(page feat-one /env.txt)"
eq "no token" "$(grep -c token <<< "$env_seen")" 0
has "a name from kit.toml passes" "$env_seen" "PREVIEW_TEST_FLAG=on"
eq "only PATH, HOME and that name" "$(sed 's/=.*//' <<< "$env_seen" | grep -vxE 'PWD|SHLVL|_|OLDPWD' | sort | tr '\n' ' ')" "HOME PATH PREVIEW_TEST_FLAG "
eq "main keeps its packages" "$(page feat-one /pkg.txt) $(cat "$T/repo/web/node_modules/pkg")" "main main"

echo "== nothing outside the folder"
eq "a hidden file" "$(code -H 'cookie: preview=feat-one' "$URL/.env")" 404
eq "a link to a file outside" "$(code -H 'cookie: preview=feat-one' "$URL/link.txt")" 404
for path in /../meta.json /%2e%2e/meta.json /..%2fmeta.json /assets/..%2f..%2fmeta.json; do
  eq "a way up: $path" "$(code -H 'cookie: preview=feat-one' "$URL$path")" 404
done
eq "a name with a way up" "$(code "$URL/_p/..%2fbuilds/commit") $(code -H 'cookie: preview=../builds' "$URL/")" "404 404"
for to in //host '/\host' '\\host' %2F%2Fhost /%09/host /%0d%0ax:y https://host host ''; do
  eq "a page on another site: $to" "$(code "$URL/_p/feat-one?to=$to")" 400
done
for to in //host '/\host' $'/\t/host' https://host; do has "--to $to" "$(preview feat/one --to "$to" 2>&1)" "--to must be a path"; done
for name in ../x a..b 'a b' 'a:b' /x; do has "branch $name" "$(preview "$name" 2>&1)" "not a branch name"; done

echo "== only branches of origin"
g push -q origin "HEAD:refs/pull/7/head"
for name in pull/7/head refs/pull/7/head "$ONE"; do has "$name is refused" "$(preview "$name" 2>&1)" "origin has no branch"; done

echo "== the page before stays whole"
echo two > "$T/repo/web/page"; touch "$T/repo/web/broken"; push feat/one
out="$(preview feat/one 2>&1)"; eq "a build that fails exits 1" "$?" 1
has "and shows the end of the log" "$out" "the build broke"
eq "and the old page stays" "$(page feat-one /) $(ask "$URL/_p/feat-one/commit")" "one $ONE"
rm "$T/repo/web/broken"; echo 3 > "$T/repo/web/delay"; push feat/one
preview feat/one > "$T/slow" 2>&1 & slow=$!
for _ in $(seq 100); do ls "$T"/tmp/preview.* >/dev/null 2>&1 && break; sleep 0.1; done # it has fetched and builds now
echo 0 > "$T/repo/web/delay"; echo three > "$T/repo/web/page"; push feat/one; THREE="$(g rev-parse HEAD)"
( while [ ! -e "$T/done" ]; do page feat-one /; done | sort -u > "$T/seen" ) & poll=$!
has "a second build waits" "$(preview feat/one 2>&1)" "waiting for it"
wait "$slow"; touch "$T/done"; wait "$poll"
eq "the newer commit wins" "$(ask "$URL/_p/feat-one/commit")" "$THREE"
eq "every answer in between was a whole page" "$(grep -cvxE 'one|two|three' "$T/seen")" 0
eq "one folder per preview is left" "$(find "$T/home/builds" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" 1
eq "no work folder is left" "$(find "$T/tmp" -name 'preview.*' | wc -l | tr -d ' ')" 0
mkdir "$T/home/locks/feat-one"; (exit 0) & dead=$!; wait "$dead"; echo "$dead" > "$T/home/locks/feat-one/pid"
has "the lock of a dead build is taken over" "$(preview feat/one 2>&1)" "(${THREE:0:7}, "

echo "== no link when the server shows another commit"
printf '#!/bin/sh\ncase "$*" in */commit*) echo %s ;; *) exec %s "$@" ;; esac\n' "$ONE" "$(command -v curl)" > "$T/bin/curl"; chmod +x "$T/bin/curl"
out="$(PATH="$T/bin:$PATH" preview feat/one 2>/dev/null)"; eq "exit 1 and nothing printed" "$? [$out]" "1 []"

echo "== two branches with one name in the link"
echo four > "$T/repo/web/page"; push feat-one; out="$(preview feat-one 2>/dev/null)"
[[ "$out" =~ /_p/(feat-one-[0-9a-f]{8})\  ]]; eq "each has its own page" "$(page feat-one /) $(page "${BASH_REMATCH[1]:-none}" /)" "three four"
has "--list names both" "$(preview --list | awk '{ print $2, $3 }' | sort | tr '\n' ' ')" "feat-one $(g rev-parse --short=7 HEAD) feat/one ${THREE:0:7}"

echo "== packages"
printf '#!/bin/sh\ncase "$*" in -Rc*|*--reflink*) exit 1 ;; esac\nexec %s "$@"\n' "$(command -v cp)" > "$T/bin/cp"; chmod +x "$T/bin/cp"; rm "$T/bin/curl"
has "a disk without clones" "$(PATH="$T/bin:$PATH" preview feat/one 2>&1)" "the packages are a full copy"
ln -s "$T/repo/web" "$T/repo/web/node_modules/ui"
has "an absolute link in the packages is refused" "$(preview feat/one 2>&1)" "hold an absolute link, and a build could write through it: web/node_modules/ui"
rm "$T/repo/web/node_modules/ui"
echo 2 > "$T/repo/web/package-lock.json"; push lock; echo 1 > "$T/repo/web/package-lock.json"
has "another lockfile" "$(preview lock 2>&1)" "package-lock.json differs from the installed packages"
preview lock --install >/dev/null 2>&1
eq "--install uses its own folder" "$(page lock /pkg.txt) $(cat "$T/repo/web/node_modules/pkg")" "own main"

echo "== settings"
sed -i.bak 's|^out .*|out = "../outside-site"\nbase = "https://pages.example.com/"|' "$T/repo/kit.toml"
sed -i.bak 's|dist/index.html|dist/index.html; mkdir -p ../../outside-site|' "$T/repo/web/build.sh"; push away
has "an output folder outside the build" "$(preview away 2>&1)" "leaves the folder of the build"
sed -i.bak 's|^out .*|out = "web/dist"|' "$T/repo/kit.toml"
out="$(preview lock)"; has "the base of the link" "$out" "https://pages.example.com/_p/lock  ("; has "and the local link" "$out" "on this computer: $URL/_p/lock"
for host in 127.0.0.1 "localhost:$PORT" pages.example.com evil.example; do
  want="200 200"; [ "$host" != evil.example ] || want="403 403"
  eq "the host $host" "$(code -H "host: $host" "$URL/_p/lock/commit") $(code -H "host: $host" -H 'cookie: preview=lock' "$URL/")" "$want"
done
eq "the server id is for local names only" "$(code -H 'host: pages.example.com' "$URL/_p/")" 404
printf '[dev.preview.docs]\nbuild = "bash build.sh"\nout = "dist"\n' >> "$T/repo/kit.toml"
has "two apps need --app" "$(preview lock 2>&1)" "which app? --app docs|web"
has "--app picks one" "$(preview lock --app web)" "/_p/lock-web  ("

echo "== the server and the folders"
eq "--stop" "$(COLUMNS=20 preview --stop) $(code "$URL/_p/") $(preview --stop)" "server stopped 000 no server is running"
has "the next call starts it" "$(preview lock --app web)$(page lock-web /)" four
touch "$T/home/mine"; eq "--clean" "$(preview --clean) $(ls -A "$T/home") $(code "$URL/_p/")" "previews deleted mine 000"
has "a folder of something else is not cleaned" "$(preview --clean 2>&1)" "is not a folder of this command"
has "and not used" "$(preview lock --app web 2>&1)" "holds files of something else"

echo; echo "test-preview: $PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]
