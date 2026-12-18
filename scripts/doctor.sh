#!/usr/bin/env bash
# doctor.sh - is this machine ready to work in this repo? (BLD-07)
#
#   bash scripts/doctor.sh          check, print one fix line per failure
#   bash scripts/doctor.sh --fix    enable repo hooks (preserves any global core.hooksPath)
#   bash scripts/doctor.sh --test-host [--lock PATH] [--require-network] [--net-url URL]
#   bash scripts/doctor.sh --help
#
# Checks: git, bash, gh installed; gh signed in; repo hooks wired; every file in
# .githooks is executable. When core.hooksPath is unset, --fix sets the repo-local
# value to .githooks. When core.hooksPath is already set to another path (for
# example a global secret-scan dispatcher), --fix leaves it untouched and writes
# chaining shims into .git/hooks/ instead.
# Exit 0 all clear, 1 at least one failure, 2 bad usage.
#
# --test-host is a read-only preflight before a verification run. It reports a
# blocked host as an "environment" problem, never as a product test failure, so a
# loop stops at once instead of spending fix rounds. It checks: the tools the repo
# declares (.tool-versions, plus git, bash and the stack binaries found in the
# checkout; presence only, no version match); the shared test lock through
# scripts/test-lock.sh --status (never taken, never broken; --lock PATH picks
# the lock folder); a writable temp folder; the network, only with
# --require-network or --net-url URL (default https://github.com); a macOS auth
# dialog that is open (a SecurityAgent process; "skipped" off macOS or without
# pgrep). Exit 0 ready, 1 environment blocked, 2 bad usage. Test seams:
# REPOKIT_DOCTOR_OS and REPOKIT_DOCTOR_DIALOG_PROCS.
set -uo pipefail

fix=0
test_host=0
require_net=0
net_url=""
lock_path=""
while [ "$#" -gt 0 ]; do
    case "$1" in
    -h | --help)
        awk 'NR > 1 { if ($0 !~ /^#/) exit; sub(/^# ?/, ""); print }' "$0"
        exit 0
        ;;
    --fix) fix=1 ;;
    --test-host) test_host=1 ;;
    --require-network) require_net=1 ;;
    --net-url | --lock)
        if [ "$#" -lt 2 ] || [ -z "$2" ]; then
            echo "doctor: $1 needs a value" >&2
            exit 2
        fi
        case "$2" in
        -h | --*)
            echo "doctor: $1 needs a value" >&2
            exit 2
            ;;
        esac
        if [ "$1" = "--lock" ]; then lock_path="$2"; else net_url="$2"; fi
        shift
        ;;
    --net-url=* | --lock=*)
        if [ -z "${1#*=}" ]; then
            echo "doctor: ${1%%=*} needs a value" >&2
            exit 2
        fi
        if [ "${1%%=*}" = "--lock" ]; then lock_path="${1#*=}"; else net_url="${1#*=}"; fi
        ;;
    *)
        echo "doctor: unknown option $1" >&2
        exit 2
        ;;
    esac
    shift
done
if [ "$test_host" -eq 0 ] && { [ "$require_net" -eq 1 ] || [ -n "$net_url" ] || [ -n "$lock_path" ]; }; then
    echo "doctor: --lock, --net-url and --require-network go with --test-host" >&2
    exit 2
fi
if [ "$test_host" -eq 1 ] && [ "$fix" -eq 1 ]; then
    echo "doctor: --fix repairs hooks; it does not go with --test-host" >&2
    exit 2
fi
# The whole value is checked: a scheme, a host, no space or control character
# (a newline would forge a line of the report).
case "$net_url" in
"") ;;
*[[:space:]]* | *[[:cntrl:]]*)
    echo "doctor: --net-url must not hold a space or control character" >&2
    exit 2
    ;;
http://* | https://*)
    net_rest="${net_url#*://}"
    net_host="${net_rest%%[/?#]*}"
    net_host="${net_host##*@}"
    if [ -z "$net_host" ]; then
        echo "doctor: --net-url needs a host after the scheme" >&2
        exit 2
    fi
    ;;
*)
    echo "doctor: --net-url must start with http:// or https://" >&2
    exit 2
    ;;
esac

fails=0
ok() { printf 'ok    %s\n' "$1"; }
note() { printf 'note  %s\n' "$1"; }
bad() { # bad <what is wrong> <fix command>
    printf 'FAIL  %s\n      Fix: %s\n' "$1" "$2"
    fails=$((fails + 1))
}
ensure_shim() { # ensure_shim <common_dir> <hook_name>
    local common_dir="$1" name="$2"
    local target="$common_dir/hooks/$name"
    local is_shim=0
    if [ -f "$target" ] && grep -q '# repokit-shim:' "$target" 2>/dev/null; then
        is_shim=1
    fi
    if [ "$fix" -eq 1 ] && { [ ! -e "$target" ] || [ "$is_shim" -eq 1 ]; }; then
        mkdir -p "$common_dir/hooks"
        cat >"$target" <<EOF
#!/usr/bin/env bash
# repokit-shim: chain to this worktree's .githooks/$name
top="\$(git rev-parse --show-toplevel 2>/dev/null)" || exit 0
[ -x "\$top/.githooks/$name" ] || exit 0
exec "\$top/.githooks/$name" "\$@"
EOF
        chmod +x "$target"
        is_shim=1
    fi
    if [ "$is_shim" -eq 1 ] && [ -x "$target" ]; then
        ok "hook shim $name installed in $common_dir/hooks"
    elif [ -e "$target" ] && [ "$is_shim" -eq 0 ]; then
        bad "$target exists and is not a repokit shim (BLD-07)" \
            "chain $target to .githooks/$name"
    else
        bad "hook shim $name is missing in $common_dir/hooks (BLD-07)" \
            "bash scripts/doctor.sh --fix"
    fi
}

# --- --test-host: environment preflight (read-only) ---------------------------
th_fails=0
th_line() { printf '%-8s %s: %s\n' "$1" "$2" "$3"; }
th_block() { # th_block <id> <what is blocked> <fix>
    th_line blocked "$1" "$2"
    printf '         Fix: %s\n' "$3"
    th_fails=$((th_fails + 1))
}
# th_binary <declared tool name> - the binary that tool puts on PATH.
th_binary() {
    case "$1" in
    golang) echo go ;;
    nodejs) echo node ;;
    python) echo python3 ;;
    rust) echo cargo ;;
    *) echo "$1" ;;
    esac
}

th_tools() {
    local root="$1" want=" git bash " line name bin pat missing="" have=""
    if [ -f "$root/.tool-versions" ]; then
        while IFS= read -r line || [ -n "$line" ]; do
            line="${line//$'\r'/}"
            line="${line%%#*}"
            read -r name _ <<<"$line"
            [ -n "$name" ] || continue
            bin="$(th_binary "$name")"
            pat=" $bin "
            case "$want" in *"$pat"*) ;; *) want="$want$bin " ;; esac
        done <"$root/.tool-versions"
    fi
    [ -f "$root/go.mod" ] && case "$want" in *" go "*) ;; *) want="${want}go " ;; esac
    [ -f "$root/package.json" ] && case "$want" in *" node "*) ;; *) want="${want}node " ;; esac
    [ -f "$root/Cargo.toml" ] && case "$want" in *" cargo "*) ;; *) want="${want}cargo " ;; esac
    if [ -f "$root/pyproject.toml" ] || [ -f "$root/requirements.txt" ]; then
        case "$want" in *" python3 "*) ;; *) want="${want}python3 " ;; esac
    fi
    set -f # a name from .tool-versions is never a pathname pattern
    for bin in $want; do
        if command -v "$bin" >/dev/null 2>&1; then have="$have $bin"; else missing="$missing $bin"; fi
    done
    set +f
    if [ -n "$missing" ]; then
        th_block tools "missing:$missing" "install${missing} (the repo declares or builds with them), then run this again"
    else
        th_line ok tools "${have# }"
    fi
}

th_lock() {
    local root="$1" self_dir script out rc detail
    self_dir="$(cd "$(dirname "$0")" 2>/dev/null && pwd -P)"
    script=""
    if [ -f "$root/scripts/test-lock.sh" ]; then
        script="$root/scripts/test-lock.sh"
    elif [ -f "$self_dir/test-lock.sh" ]; then
        script="$self_dir/test-lock.sh"
    fi
    if [ -z "$script" ]; then
        th_line skipped lock "no scripts/test-lock.sh in this checkout"
        return
    fi
    if [ -n "$lock_path" ]; then
        out="$("${BASH:-bash}" "$script" --lock "$lock_path" --status 2>&1)"
    else
        out="$("${BASH:-bash}" "$script" --status 2>&1)"
    fi
    rc=$?
    detail="$(printf '%s\n' "$out" | tr '\n' ';' | sed 's/;$//; s/;/; /g')"
    case "$rc" in
    0) th_line ok lock "$(printf '%s\n' "$out" | head -n 1)" ;;
    75) th_block lock "$detail" "wait for the holder to finish, or queue with: bash scripts/test-lock.sh --wait 600 -- <command>. Never kill the holder or delete the lock folder" ;;
    *) th_block lock "test-lock.sh --status exited $rc: $detail" "run: bash scripts/test-lock.sh --status" ;;
    esac
}

th_tmpdir() {
    local tmp="${TMPDIR:-/tmp}" probe
    tmp="${tmp%/}"
    [ -n "$tmp" ] || tmp="/"
    if [ ! -d "$tmp" ]; then
        th_block tmpdir "$tmp is not a folder" "set TMPDIR to a writable folder"
    elif probe="$(mktemp -d "$tmp/repokit-doctor.XXXXXX" 2>/dev/null)"; then
        rmdir "$probe" 2>/dev/null
        th_line ok tmpdir "$tmp is writable"
    else
        th_block tmpdir "$tmp is not writable" "set TMPDIR to a writable folder, or fix the permissions of $tmp"
    fi
}

th_network() {
    local url="${net_url:-https://github.com}"
    if [ "$require_net" -eq 0 ] && [ -z "$net_url" ]; then
        th_line skipped network "not requested (pass --require-network or --net-url URL)"
    elif ! command -v curl >/dev/null 2>&1; then
        th_block network "curl is not installed, so $url cannot be probed" "install curl, or drop the network request"
    elif curl -sS -I -g -o /dev/null -m 5 -- "$url" 2>/dev/null; then
        th_line ok network "$url answered"
    else
        th_block network "$url did not answer (5 second limit)" "check the network, proxy or VPN of this host, then run this again"
    fi
}

th_dialogs() {
    local os="${REPOKIT_DOCTOR_OS:-$(uname -s 2>/dev/null)}" procs found="" p
    if [ "$os" != "Darwin" ]; then
        th_line skipped dialogs "not macOS"
    elif ! command -v pgrep >/dev/null 2>&1; then
        th_line skipped dialogs "pgrep is not installed"
    else
        procs="${REPOKIT_DOCTOR_DIALOG_PROCS:-SecurityAgent}"
        set -f
        for p in $procs; do
            if pgrep -x -- "$p" >/dev/null 2>&1; then found="$found $p"; fi
        done
        set +f
        if [ -n "$found" ]; then
            th_block dialogs "a system dialog is open (process:$found)" "answer or dismiss the dialog on this host's screen, then run this again"
        else
            th_line ok dialogs "no auth dialog process"
        fi
    fi
}

if [ "$test_host" -eq 1 ]; then
    th_root="$(git rev-parse --show-toplevel 2>/dev/null || pwd -P)"
    th_tools "$th_root"
    th_lock "$th_root"
    th_tmpdir
    th_network
    th_dialogs
    if [ "$th_fails" -ne 0 ]; then
        echo "doctor: environment blocked ($th_fails): a host problem, not a product test failure; fix it before running tests"
        exit 1
    fi
    echo "doctor: test host ready"
    exit 0
fi

if command -v git >/dev/null 2>&1; then
    ok "git $(git --version | awk '{print $3}')"
else
    bad "git is not installed" "install git (macOS: xcode-select --install; Debian: sudo apt install git)"
fi

ok "bash ${BASH_VERSION%%(*}"

if command -v gh >/dev/null 2>&1; then
    ok "gh $(gh --version | awk 'NR==1 {print $3}')"
    if gh auth status >/dev/null 2>&1; then
        ok "gh is signed in"
    else
        bad "gh is not signed in" "gh auth login"
    fi
else
    bad "gh is not installed" "install the GitHub CLI (macOS: brew install gh; other systems: https://cli.github.com)"
fi

if ! command -v git >/dev/null 2>&1 || ! root="$(git rev-parse --show-toplevel 2>/dev/null)"; then
    bad "this folder is not inside a git repo, so the hooks cannot be checked" "cd into the repo, then run this again"
elif [ ! -d "$root/.githooks" ]; then
    bad "$root/.githooks does not exist, so there are no git hooks (BLD-07)" "repokit init, or copy .githooks/ from the Repokit harness"
else
    path="$(git -C "$root" config --get core.hooksPath 2>/dev/null || true)"
    if [ -z "$path" ]; then
        if [ "$fix" -eq 1 ]; then
            git -C "$root" config --local core.hooksPath .githooks && path=".githooks"
        fi
        if [ "$path" = ".githooks" ]; then
            ok "core.hooksPath is .githooks"
        else
            bad "core.hooksPath is 'unset', not .githooks, so git runs no hooks here (BLD-07)" "bash scripts/doctor.sh --fix"
        fi
    elif [ "$path" = ".githooks" ]; then
        ok "core.hooksPath is .githooks"
    else
        common_dir="$(git -C "$root" rev-parse --git-common-dir 2>/dev/null)"
        case "$common_dir" in
        /*) ;;
        *) common_dir="$root/$common_dir" ;;
        esac
        ensure_shim "$common_dir" "pre-commit"
        ensure_shim "$common_dir" "pre-push"
        note "core.hooksPath is $path; repo hooks are linked into .git/hooks and run only if that path chains to repo hooks"
    fi
    for hook in "$root"/.githooks/*; do
        [ -f "$hook" ] || continue
        if [ ! -x "$hook" ] && [ "$fix" -eq 1 ]; then chmod +x "$hook"; fi
        if [ -x "$hook" ]; then
            ok "hook $(basename "$hook") is executable"
        else
            bad "hook $(basename "$hook") is not executable, so git skips it (BLD-07)" "bash scripts/doctor.sh --fix   (or: chmod +x .githooks/$(basename "$hook"))"
        fi
    done
fi

if [ "$fails" -ne 0 ]; then
    echo "doctor: $fails failed"
    exit 1
fi
echo "doctor: all clear"
