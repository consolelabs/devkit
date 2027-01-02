#!/usr/bin/env bash
# perf-world.sh -- shared fixtures for the perf suites and benchmarks: a fake `gh` and a fake `ssh`
# that answer from local files after a simulated network round trip, and a builder for a root of
# real git clones whose origin is a GitHub-shaped URL served by local bare repos. Sourced, never
# executed.
# modules under test (the test-affected cache key greps this line):
# lib/wrap/wrap-scan.sh lib/wrap/wrap-common.sh lib/gate/branch-merged.sh
#
# Knobs the shims read from the environment:
#   PERF_ROOT        the world root made by perf_build_world
#   PERF_RTT         seconds slept per simulated network call (fractions ok)
#   PERF_LOG         file that gets one line per gh call and per fetch
#   PERF_LOGIN       the login `gh api user` answers
#   PERF_FAIL_REPOS  space-separated repo names whose calls fail
#   PERF_GRAPHQL     off: every graphql call answers HTTP 500 (forces the per-branch path)
#   PERF_FAIL_MODE   hang (sleep PERF_HANG_SECS, default 15) or error (exit 1)

# perf_env <scratch dir> -- installs the shims into <scratch>/bin and pins the environment one suite
# or benchmark run needs: shims first on PATH, git over the fake ssh, a plain git config, no
# operator config, a private state root, the call log.
perf_env() {
  local d="$1"
  mkdir -p "$d/xdg"
  perf_install_shims "$d/bin"
  printf '[user]\n\temail = perf@example.invalid\n\tname = perf\n[init]\n\tdefaultBranch = main\n' > "$d/gitconfig"
  export PATH="$d/bin:$PATH" GIT_SSH_COMMAND="$d/bin/fake-ssh" GIT_SSH_VARIANT=ssh
  export GIT_CONFIG_GLOBAL="$d/gitconfig" GIT_CONFIG_NOSYSTEM=1 GIT_TEMPLATE_DIR=""
  export KIT_CONFIG_OPERATOR="$d/no-operator-config" XDG_STATE_HOME="$d/xdg"
  export PERF_LOG="$d/calls.log" PERF_LOGIN=me
  : > "$PERF_LOG"
}

# perf_now -- seconds since the epoch, to the millisecond.
perf_now() { perl -MTime::HiRes=time -e 'printf "%.3f\n", time'; }

# perf_count <pattern> -- lines of the call log holding <pattern>.
perf_count() { grep -c -- "$1" "$PERF_LOG" || true; }

# perf_install_shims <bindir> -- writes bindir/gh and bindir/fake-ssh; the caller puts bindir on
# PATH and exports GIT_SSH_COMMAND="<bindir>/fake-ssh".
perf_install_shims() {
  local bin="$1" up
  mkdir -p "$bin"
  up="$(git --exec-path)/git-upload-pack"
  cat > "$bin/gh" <<'GH'
#!/usr/bin/env bash
# fake gh: reads $PERF_ROOT/prs/<repo>.json, a JSON array of PRs
# {number,title,state,headRefName,headRefOid,baseRefName,mergedAt,isCrossRepository,author:{login}}.
printf 'gh %s\n' "$*" >> "${PERF_LOG:-/dev/null}"
rtt() { sleep "${PERF_RTT:-0}"; }
fail_for() { # <repo name>
  case " ${PERF_FAIL_REPOS:-} " in
    *" $1 "*)
      case "${PERF_FAIL_MODE:-error}" in
        hang) sleep "${PERF_HANG_SECS:-15}"; exit 1 ;;
        *) rtt; echo "HTTP 500: server error" >&2; exit 1 ;;
      esac ;;
  esac
}
repo_of() { local u="${1%/}"; u="${u##*/}"; printf '%s\n' "${u%.git}"; }
case "${1:-}" in
  auth) rtt; exit 0 ;;
  api)
    shift
    case "${1:-}" in
      user) rtt; printf '%s\n' "${PERF_LOGIN:-me}"; exit 0 ;;
      graphql)
        in="$(cat)"
        if [ "${PERF_GRAPHQL:-on}" = off ]; then rtt; echo "HTTP 500: server error" >&2; exit 1; fi
        name="$(printf '%s' "$in" | jq -r '.variables.name')"
        fail_for "$name"
        rtt
        jq -cn --argjson in "$in" --slurpfile prs "$PERF_ROOT/prs/$name.json" '
          $prs[0] as $all | $in.variables as $v | $in.query as $q
          | {data: {repository:
              ((if ($q | contains("openPrs")) then
                 {openPrs: {pageInfo: {hasNextPage: false},
                   nodes: ([$all[] | select(.state == "OPEN")] | sort_by(-.number))}} else {} end)
              + ([$v | to_entries[] | select(.key | test("^b[0-9]+$"))
                  | .value as $b | ("m" + .key[1:]) as $k
                  | {($k): {pageInfo: {hasNextPage: false},
                       nodes: [$all[] | select(.state == "MERGED" and .headRefName == $b)]}}] | add // {}))}}'
        exit 0 ;;
    esac
    # pack-review reads, answered from the real git repo $PERF_PR_ORIGIN (see perf_build_pr)
    args="$*"
    case "$args" in
      *"/contents/"*)
        [ -z "${PERF_PACK_FAIL:-}" ] || case "$PERF_PACK_FAIL" in
          hang) sleep "${PERF_HANG_SECS:-15}"; exit 1 ;;
          *) rtt; echo "HTTP 500: server error" >&2; exit 1 ;;
        esac ;;
      *"/compare/"*)
        [ -z "${PERF_PACK_FAIL_COMPARE:-}" ] || { rtt; echo "HTTP 500: server error" >&2; exit 1; } ;;
    esac
    rtt
    case "$args" in
      *"/check-runs"*) printf 'success\tunit\n' ;;
      *"/status?"*) printf 'success\tcloud-verify\tgo test exit 0\n' ;;
      *"merge_base_commit"*) echo "$PERF_MB" ;;
      *"vnd.github.diff"*) git -C "$PERF_PR_ORIGIN" diff "$PERF_MB" "$PERF_HEAD" ;;
      *".files[]"*) git -C "$PERF_PR_ORIGIN" diff --name-status "$PERF_MB" "$PERF_HEAD" |
        awk -F'\t' '{ print (($1 == "A") ? "added" : ($1 == "D") ? "removed" : "modified") "\t" $2 }' ;;
      *"/contents/"*) p="${args##*/contents/}"; p="${p%\?ref=*}"
        printf 'contents-end\n' >> "${PERF_LOG:-/dev/null}"
        git -C "$PERF_PR_ORIGIN" show "$PERF_HEAD:$(printf '%b' "${p//%/\\x}")" ;;
      *"/commits/"*) echo "$PERF_HEAD" ;;
    esac
    exit 0 ;;
  pr)
    shift
    if [ "${1:-}" = view ]; then
      rtt
      printf '{"headRefOid":"%s","baseRefName":"main","baseRefOid":"%s","title":"perf demo","body":"MUST greet. See docs/specs/SPEC-1-demo.md\\nBuilder-Provider: claude"}\n' "$PERF_HEAD" "$PERF_MB"
      exit 0
    fi
    [ "${1:-}" = list ] || { rtt; exit 0; }
    shift
    repo="" head="" state="" jf=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --repo) repo="$2"; shift 2 ;;
        --head) head="$2"; shift 2 ;;
        --state) state="$2"; shift 2 ;;
        *) shift ;;
      esac
    done
    name="$(repo_of "$repo")"
    fail_for "$name"
    rtt
    jq -c --arg head "$head" --arg st "$(printf '%s' "$state" | tr a-z A-Z)" '
      [.[] | select(.state == $st) | select($head == "" or .headRefName == $head)]
      | sort_by(-.number)' "$PERF_ROOT/prs/$name.json"
    exit 0 ;;
esac
rtt; exit 0
GH
  cat > "$bin/fake-ssh" <<SSH
#!/usr/bin/env bash
# fake ssh for git (export GIT_SSH_VARIANT=ssh so git does not probe it with -G): \`ssh git@github.com "git-upload-pack 'bench/<repo>.git'"\` becomes the same
# service on the local bare repo, after the simulated round trip.
[ "\${1:-}" = -G ] && exit 1
cmd="\${@: -1}"
path="\${cmd#*\\'}"; path="\${path%\\'*}"
name="\${path##*/}"; name="\${name%.git}"
printf 'fetch %s\n' "\$name" >> "\${PERF_LOG:-/dev/null}"
case " \${PERF_FAIL_REPOS:-} " in
  *" \$name "*)
    case "\${PERF_FAIL_MODE:-error}" in
      hang) sleep "\${PERF_HANG_SECS:-15}"; exit 1 ;;
      *) echo "fatal: unable to access" >&2; exit 128 ;;
    esac ;;
esac
sleep "\${PERF_RTT:-0}"
exec "$up" "\$PERF_ROOT/origins/\$name.git"
SSH
  chmod +x "$bin/gh" "$bin/fake-ssh"
}

# perf_build_world <root> <repos> <branches per repo> -- <root>/work/r<N> are clones of
# <root>/origins/r<N>.git whose origin URL is git@github.com:bench/r<N>.git; <root>/prs/r<N>.json
# is what the fake gh knows. Branch kinds cycle: merged ancestor, squash-merged PR, open PR, plain
# unmerged. Every clone has its default branch and the branches as local refs.
perf_build_world() (
  export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_TEMPLATE_DIR=""
  root="$1"; nrepos="$2"; nbr="$3"
  gopt=(-c user.email=perf@example.invalid -c user.name=perf -c commit.gpgsign=false)
  mkdir -p "$root/origins" "$root/work" "$root/prs"
  r=1
  while [ "$r" -le "$nrepos" ]; do
    name="r$r"; w="$root/work/$name"
    git init -q --bare -b main "$root/origins/$name.git"
    git clone -q "$root/origins/$name.git" "$w" 2>/dev/null
    git -C "$w" checkout -q -b main 2>/dev/null
    printf 'base\n' > "$w/base.txt"
    git -C "$w" "${gopt[@]}" add -A
    git -C "$w" "${gopt[@]}" commit -qm base
    git -C "$w" push -q origin main 2>/dev/null
    git -C "$w" remote set-head origin main >/dev/null 2>&1
    printf '[]' > "$root/prs/$name.json"
    i=1
    while [ "$i" -le "$nbr" ]; do
      k=$(( i % 4 )); n=$(( r * 1000 + i ))
      case "$k" in 0) kind=anc ;; 1) kind=sq ;; 2) kind=open ;; *) kind=wip ;; esac
      git -C "$w" checkout -q -b "$kind-$i" main
      printf '%s\n' "$kind $i" > "$w/f-$i.txt"
      git -C "$w" "${gopt[@]}" add -A
      git -C "$w" "${gopt[@]}" commit -qm "$kind $i"
      git -C "$w" checkout -q main
      case "$kind" in
        anc) git -C "$w" "${gopt[@]}" merge -q --ff-only "$kind-$i" ;;
        sq) jq -c --argjson n "$n" --arg b "$kind-$i" --arg oid "$(git -C "$w" rev-parse "$kind-$i")" \
              '. + [{number: $n, title: ("squash " + $b), state: "MERGED", headRefName: $b, headRefOid: $oid,
                     baseRefName: "main", mergedAt: "2026-01-01T00:00:00Z", isCrossRepository: false,
                     author: {login: "me"}}]' "$root/prs/$name.json" > "$root/prs/$name.tmp" && mv "$root/prs/$name.tmp" "$root/prs/$name.json" ;;
        open) jq -c --argjson n "$n" --arg b "$kind-$i" --arg oid "$(git -C "$w" rev-parse "$kind-$i")" \
              '. + [{number: $n, title: ("open " + $b), state: "OPEN", headRefName: $b, headRefOid: $oid,
                     baseRefName: "main", isCrossRepository: false, author: {login: "me"}}]' "$root/prs/$name.json" > "$root/prs/$name.tmp" && mv "$root/prs/$name.tmp" "$root/prs/$name.json" ;;
      esac
      i=$(( i + 1 ))
    done
    git -C "$w" push -q origin main 2>/dev/null
    git -C "$w" remote set-url origin "git@github.com:bench/$name.git"
    r=$(( r + 1 ))
  done
)

# perf_build_pr <root> <files> -- a real git repo <root>/pr with a base commit and a head commit
# that modifies, adds and deletes <files> text files (2 KB each), adds one binary file and the cited
# spec doc. Sets PERF_PR_ORIGIN, PERF_MB and PERF_HEAD for the fake gh; the PR is o/r#1.
perf_build_pr() {
  local root="$1" n="$2" d i line
  d="$root/pr"
  (
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_TEMPLATE_DIR=""
    git init -q -b main "$d"
    mkdir -p "$d/src" "$d/docs/specs"
    i=1
    while [ "$i" -le "$n" ]; do
      for line in $(seq 1 40); do printf 'line %s of file %s, the base text of forty-ish chars\n' "$line" "$i"; done > "$d/src/f$i.txt"
      i=$(( i + 1 ))
    done
    printf 'doomed\n' > "$d/src/gone.txt"
    git -C "$d" add -A
    git -C "$d" -c user.email=p@example.invalid -c user.name=p -c commit.gpgsign=false commit -qm base
  )
  PERF_MB="$(git -C "$d" rev-parse HEAD)"
  (
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
    i=1
    while [ "$i" -le "$n" ]; do
      if [ $(( i % 2 )) -eq 0 ]; then printf 'changed by the PR\n' >> "$d/src/f$i.txt"
      else for line in $(seq 1 40); do printf 'line %s of new file %s, added by the PR for review\n' "$line" "$i"; done > "$d/src/n$i.txt"; fi
      i=$(( i + 1 ))
    done
    printf 'x\000y' > "$d/src/blob.bin"
    printf 'SPEC-DOC-CONTENT\n' > "$d/docs/specs/SPEC-1-demo.md"
    git -C "$d" rm -q src/gone.txt
    git -C "$d" add -A
    git -C "$d" -c user.email=p@example.invalid -c user.name=p -c commit.gpgsign=false commit -qm head
  )
  PERF_HEAD="$(git -C "$d" rev-parse HEAD)"
  export PERF_PR_ORIGIN="$d" PERF_MB PERF_HEAD
}

# perf_install_agents <bindir> -- a fake agy and claude for pack-review: each records the prompt it
# got in $FX/prompt.<pass> and answers APPROVE. The fake claude files a project dir under
# $CLAUDE_CONFIG_DIR/projects the way the real one does, unless given --no-session-persistence;
# its --help names that flag only when FAKE_CLAUDE_FLAG=1. Each pass has its own session id (..0a and
# ..0b) and files it as <id>.jsonl; FAKE_VERDICT sets the verdict, FAKE_CLAUDE_RC=1 fails pass B, FAKE_NO_FILE=1 saves no file.
perf_install_agents() {
  local bin="$1"
  cat > "$bin/agy" <<'AGY'
#!/usr/bin/env bash
jq -r .message.content > "$FX/in.$$"
pass=a; grep -q 'Your focus: check the diff against every MUST' "$FX/in.$$" && pass=b
mv "$FX/in.$$" "$FX/prompt.$pass"
jq -cn '{event:"result",result:{status:"SUCCESS",structured_output:{verdict:"APPROVE",blockers:[],missing_tests:[],notes:[]},usage:{total_tokens:1}}}'
AGY
  cat > "$bin/claude" <<'CL'
#!/usr/bin/env bash
case " $* " in
  *" --help "*) [ "${FAKE_CLAUDE_FLAG:-1}" = 1 ] && echo "  --no-session-persistence   Do not save sessions to disk"; exit 0 ;;
esac
persist=1; case " $* " in *" --no-session-persistence "*) persist=0 ;; esac
p="$(basename "$(dirname "$PWD")")" id="0b0e1c5e-7a9b-4c1d-8e2f-00000000000$(basename "$(dirname "$PWD")")"
if [ "$persist" = 1 ]; then
  dir="${CLAUDE_CONFIG_DIR:?}/projects/$(pwd -P | sed 's/[^A-Za-z0-9]/-/g')"
  mkdir -p "$dir"; [ "${FAKE_NO_FILE:-0}" = 1 ] || echo '{}' > "$dir/$id.jsonl"
fi
cat > "$FX/in.$$"; mv "$FX/in.$$" "$FX/prompt.$$"
[ "$p" = b ] && [ "${FAKE_CLAUDE_RC:-0}" != 0 ] && { sleep 1; exit "$FAKE_CLAUDE_RC"; }
echo '{"type":"stream_event","event":{"type":"message_start"}}'
echo '{"type":"result","is_error":false,"session_id":"'"$id"'","modelUsage":{"m":{}},"structured_output":{"verdict":"'"${FAKE_VERDICT:-APPROVE}"'","blockers":[],"missing_tests":[],"notes":[]},"usage":{"input_tokens":1,"output_tokens":2}}'
CL
  chmod +x "$bin/agy" "$bin/claude"
}
