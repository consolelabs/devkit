#!/usr/bin/env bash
# external.sh -- cross-check a code diff against EXTERNAL public docs (kit-docs, kit-ship).
#
# A repo can ship user-facing docs that live outside it: a sibling website's content/docs/,
# public/setup.md, public/llms.txt, or a public shell repo's README.md and skills/. This reads
# the targets a repo declares, checks that each is reachable, runs its sync command when asked,
# and checks that what the diff added for users (a CLI flag, an endpoint, an MCP tool, a config
# key) appears in the target's files. A repo that declares nothing gets no output and exit 0.
#
# Declaring a target (project kit.toml; `[[docs.external_targets]]` without `dev.` is read too,
# and so is `.kit.toml`). One table per target, either form:
#   [[dev.docs.external_targets]]            [dev.docs.external_targets.web]   (name = key)
#   name     = "web"                         paths = ["content/docs/*.md"]
#   repo     = "owner/web"                   paths = ["public/setup.md", "public/llms.txt"]
#   path     = "../web"                      sync_cmd = "bash scripts/sync-docs.sh --check"
#   required = false
#
#   name      short id used in every finding. Defaults to the table key, else the path or repo name.
#   path      the checkout: absolute, or relative to this repo's root.
#   repo      `owner/name`. With no `path` the checkout is the sibling directory `../name`. No
#             network call is ever made; the name is for the remediation message.
#   paths     globs relative to the checkout. `*` also crosses `/`, a directory name means its
#             whole tree, an absolute or `..` entry is a config error. No match is a finding.
#   sync_cmd  one simple command (no ; & | < > backtick $( ), split on spaces and run directly, no
#             shell), run with --run-sync from THIS repo's root with KIT_DOCS_TARGET_DIR and
#             KIT_DOCS_TARGET_NAME exported. Non-zero is drift. It has no timeout.
#             Trust: the command is code from the repo's own config, and a PR can edit that config.
#             So it runs only when the declaring kit.toml is committed and byte-identical to the
#             merge base of --base, which a PR cannot have changed. A config the PR added or edited
#             skips it (a DRIFT when required): review the command, then pass --trust-config.
#   required  true or false (default false). A missing checkout, missing paths, a failed
#             sync_cmd or a token the target lacks is DRIFT (exit 1) when true, WARN (exit 0) when
#             false, so an offline clone without the sibling still passes.
#
# What counts as "synced": the diff base..HEAD adds user-facing tokens, and every token must
# appear (fixed string) in some file the target's `paths` match. Deterministic, no timestamps.
# Tokens come from ADDED lines only:
#   flag      a quoted "--name" or a case pattern `--name)` in code (not tests, docs, markdown)
#   endpoint  a route literal such as get("/v1/jobs") or @Post('/v1/jobs') in code
#   mcp       the name in registerTool("name"), server.tool("name"), addTool("name") in code
#   config    a KEY= line in .env.example, *.example.*, defaults/*.toml
#   changelog a backticked --flag, UPPER_SNAKE env name or /endpoint in a CHANGELOG*.md entry
# Prose-only changes carry no token; kit-docs judges those against the target list.
#
# Usage:
#   external.sh check [--repo DIR] [--base REF] [--run-sync] [--trust-config] [--strict]
#     --base          default: origin/HEAD, else origin/main, origin/master, main, master
#     --run-sync      run each target's sync_cmd (only from a config the base already holds)
#     --trust-config  run sync_cmd from a config this branch added or changed; the operator
#                     has read the command. Never pass it for a branch you did not write.
#     --strict        count WARN as blocking too
#
# Output: TSV `<status>\t<target>\t<kind>\t<detail>` with status OK, WARN, DRIFT or CONFIG, then
#   SUMMARY\t<n> targets\t<n> blocking\t<n> warnings
# Exit: 0 clean or warn only, 1 any DRIFT or CONFIG (any WARN under --strict), 2 bad usage.

set -uo pipefail
export LC_ALL=C

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/config/kit-config.sh
source "$SELF_DIR/../config/kit-config.sh"

REPO="."; BASE=""; RUN_SYNC=0; TRUST_CONFIG=0; STRICT=0
MERGE_BASE=""
MAX_TOKEN_FINDINGS=20

usage() { sed -n '2,/^# Exit/p' "$0" | sed 's/^# \{0,1\}//'; }
die() { echo "external: $*" >&2; exit 2; }

CMD="${1:-}"
case "$CMD" in
  check) shift ;;
  -h|--help|help|"") usage; [ -z "$CMD" ] && exit 2; exit 0 ;;
  *) die "unknown verb '$CMD' (try: check)" ;;
esac
while [ $# -gt 0 ]; do
  case "$1" in
    --repo) [ $# -ge 2 ] || die "--repo needs a directory"; REPO="$2"; shift 2 ;;
    --base) [ $# -ge 2 ] || die "--base needs a ref"; BASE="$2"; shift 2 ;;
    --run-sync) RUN_SYNC=1; shift ;;
    --trust-config) TRUST_CONFIG=1; shift ;;
    --strict) STRICT=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown flag '$1'" ;;
  esac
done

[ -d "$REPO" ] || die "not a directory: $REPO"
ROOT="$(git -C "$REPO" rev-parse --show-toplevel 2>/dev/null)" || die "not a git repo: $REPO"
ROOT="$(cd "$ROOT" && pwd -P)"

TMPROOT="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")" || die "no temp dir"
trap 'rm -rf "$TMPROOT"' EXIT

# --- parse: one record per declared target, fields split by US (\037), paths joined by RS (\036) ---
read -r -d '' AWK_PROG <<'AWK' || true
function stripc(l,   i, n, c, q, o) {
  n = length(l); q = ""; o = ""
  for (i = 1; i <= n; i++) {
    c = substr(l, i, 1)
    if (q != "") { if (c == q) q = ""; o = o c; continue }
    if (c == "\"" || c == "'") { q = c; o = o c; continue }
    if (c == "#") break
    o = o c
  }
  return o
}
function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
function scalar(v,   q, r, i) {
  v = trim(stripc(v)); q = substr(v, 1, 1)
  if (q == "\"" || q == "'") { r = substr(v, 2); i = index(r, q); return (i ? substr(r, 1, i - 1) : r) }
  return v
}
function strings(b,   i, n, c, q, cur, o) {
  n = length(b); q = ""; o = ""
  for (i = 1; i <= n; i++) {
    c = substr(b, i, 1)
    if (q != "") { if (c == q) { q = ""; o = o (o == "" ? "" : "\036") cur } else cur = cur c; continue }
    if (c == "\"" || c == "'") { q = c; cur = "" }
  }
  return o
}
function flush() {
  if (inent) printf "%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\n", src, hname, name, repo, path, paths, sync, req
  inent = 0
}
BEGIN { inent = 0; coll = 0 }
{
  line = $0; sub(/\r$/, "", line)
  if (coll) {
    buf = buf " " trim(stripc(line))
    if (index(buf, "]")) { paths = strings(buf); coll = 0 }
    next
  }
  if (line ~ /^[ \t]*#/ || line ~ /^[ \t]*$/) next
  if (line ~ /^[ \t]*\[/) {
    flush()
    h = stripc(line); gsub(/[][ \t]/, "", h)
    if (h == "docs.external_targets" || h == "dev.docs.external_targets" || h ~ /^(dev\.)?docs\.external_targets\./) {
      inent = 1; name = ""; repo = ""; path = ""; paths = ""; sync = ""; req = ""
      hname = h; sub(/^(dev\.)?docs\.external_targets\.?/, "", hname)
    }
    next
  }
  if (!inent) next
  k = line; sub(/=.*$/, "", k); k = trim(k)
  v = line; sub(/^[^=]*=/, "", v)
  if (k == "name") name = scalar(v)
  else if (k == "repo") repo = scalar(v)
  else if (k == "path") path = scalar(v)
  else if (k == "sync_cmd") sync = scalar(v)
  else if (k == "required") req = scalar(v)
  else if (k == "paths") {
    buf = trim(stripc(v))
    if (index(buf, "]")) paths = strings(buf); else coll = 1
  }
}
END { flush() }
AWK

load_targets() {
  local f
  for f in "$ROOT/kit.toml" "$ROOT/.kit.toml"; do
    [ -f "$f" ] || continue
    awk -v src="$f" "$AWK_PROG" "$f"
  done
}

# --- the diff's user-facing tokens, computed once ---
TOKFILE="$TMPROOT/tokens"; : > "$TOKFILE"
TOK_NOTE=""

resolve_base() {
  local b r
  if [ -n "$BASE" ]; then git -C "$ROOT" rev-parse --verify --quiet "$BASE^{commit}" >/dev/null && { printf '%s' "$BASE"; return 0; }; return 1; fi
  r="$(git -C "$ROOT" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null)" || r=""
  for b in "$r" origin/main origin/master main master; do
    [ -n "$b" ] || continue
    git -C "$ROOT" rev-parse --verify --quiet "$b^{commit}" >/dev/null && { printf '%s' "$b"; return 0; }
  done
  return 1
}

classify_added() {  # stdin: git diff -U0; stdout: <class>\t<added line>
  awk '
    /^\+\+\+ / { f = substr($0, 7); if ($0 == "+++ /dev/null") f = ""; cls = ""
      if (f == "") next
      if (f ~ /(^|\/)CHANGELOG[^\/]*\.md$/) cls = "log"
      else if (f ~ /(^|\/)(tests?|__tests__|spec|fixtures?|testdata|docs)\// || f ~ /[._-]tests?\.[A-Za-z]+$/ || f ~ /\.spec\.[A-Za-z]+$/ || f ~ /_test\.[A-Za-z]+$/ || f ~ /\.md$/) cls = ""
      else if (f ~ /(^|\/)\.env\.example$/ || f ~ /\.example\.[A-Za-z]+$/ || f ~ /^defaults\/[^\/]*\.toml$/) cls = "cfg"
      else if (f ~ /\.(sh|bash|zsh|py|go|rs|ts|tsx|js|jsx|mjs|cjs|rb|ex|exs|java|kt|swift|php)$/) cls = "code"
      next }
    /^\+/ && cls != "" { print cls "\t" substr($0, 2) }
  '
}

compute_tokens() {
  local base mb added
  if ! base="$(resolve_base)"; then
    TOK_NOTE="no base ref (pass --base): diff tokens not checked"; return 0
  fi
  mb="$(git -C "$ROOT" merge-base "$base" HEAD 2>/dev/null)" || { TOK_NOTE="no merge base with $base: diff tokens not checked"; return 0; }
  MERGE_BASE="$mb"
  added="$(git -C "$ROOT" diff --unified=0 --no-color --no-ext-diff "$mb" HEAD -- 2>/dev/null | classify_added)" || true
  [ -n "$added" ] || return 0
  body() { printf '%s\n' "$added" | awk -F'\t' -v c="$1" '$1 == c { sub(/^[a-z]+\t/, ""); print }'; }
  {
    body code | grep -E "[\"']--[a-z][a-z0-9-]+[\"']|^[[:space:]]*(-[-a-z0-9]+[[:space:]]*\\|[[:space:]]*)*--[a-z][a-z0-9-]+\\)" \
      | grep -oE -e '--[a-z][a-z0-9-]+' | grep -vxE -e '--(help|version)' | sed 's/^/flag\t/'
    body code | grep -oiE "(get|post|put|patch|delete|handle|handlefunc|route)\\([[:space:]]*[\"'\`]/[A-Za-z0-9_/:{}.*-]{2,}" \
      | sed -E "s/^[^\"'\`]*[\"'\`]//" | sed 's/^/endpoint\t/'
    body code | grep -oE "(registerTool|server\\.tool|mcp\\.tool|addTool|add_tool)\\([[:space:]]*[\"'][A-Za-z0-9_.-]+" \
      | sed -E "s/^[^\"']*[\"']//" | sed 's/^/mcp\t/'
    body cfg | grep -oE '^[[:space:]]*(export[[:space:]]+)?[A-Za-z_][A-Za-z0-9_.-]*[[:space:]]*=' \
      | sed -E 's/^[[:space:]]*(export[[:space:]]+)?//; s/[[:space:]]*=$//' | sed 's/^/config\t/'
    body log | grep -E '^[[:space:]]*[-*][[:space:]]' | grep -oE '`[^`]{3,60}`' | tr -d '`' \
      | grep -E '^(--[a-z][a-z0-9-]+|[A-Z][A-Z0-9_]{3,}|/[A-Za-z0-9_/:{}.-]{2,})$' | sed 's/^/changelog\t/'
  } 2>/dev/null | sort -u > "$TOKFILE" || true
}

# --- output ---
N_TARGETS=0; N_BLOCK=0; N_WARN=0
emit() {  # emit <status> <target> <kind> <detail>
  printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4"
  case "$1" in DRIFT|CONFIG) N_BLOCK=$((N_BLOCK + 1)) ;; WARN) N_WARN=$((N_WARN + 1)) ;; esac
}
finding() {  # finding <required 0|1> <target> <kind> <detail>: DRIFT when required, else WARN
  if [ "$1" = 1 ]; then emit DRIFT "$2" "$3" "$4"; else emit WARN "$2" "$3" "$4"; fi
}

# sync_trusted <config file>: 0 when a PR could not have set the command in it
sync_trusted() {
  [ "$TRUST_CONFIG" = 1 ] && return 0
  [ -n "$MERGE_BASE" ] || return 1
  kit_config_tracked_clean "$1" || return 1
  git -C "$ROOT" diff --quiet "$MERGE_BASE" HEAD -- "${1#"$ROOT"/}" 2>/dev/null
}

# glob_match <rel> <pattern>: `*` crosses `/`, as in a shell case pattern
# shellcheck disable=SC2254 # the pattern is meant to glob
glob_match() { case "$1" in $2) return 0 ;; esac; return 1; }

check_target() {  # fields of one record
  local src="$1" hname="$2" name="$3" repo="$4" path="$5" paths="$6" sync="$7" req="$8"
  local required=0 dir shown pat pats list content nmatch patlist files_n kind token shown_n more rc out f
  N_TARGETS=$((N_TARGETS + 1))
  [ -n "$name" ] || name="$hname"
  [ -n "$name" ] || { [ -n "$path" ] && name="$(basename "$path")"; }
  [ -n "$name" ] || { [ -n "$repo" ] && name="${repo##*/}"; }
  [ -n "$name" ] || name="target-$N_TARGETS"

  case "$req" in ""|false) required=0 ;; true) required=1 ;;
    *) emit CONFIG "$name" config "required must be true or false, got '$req'"; return ;; esac
  if [ -z "$path" ] && [ -z "$repo" ]; then emit CONFIG "$name" config "set path or repo (owner/name)"; return; fi
  if [ -n "$repo" ] && ! printf '%s' "$repo" | grep -qE '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$'; then
    emit CONFIG "$name" config "repo must look like owner/name, got '$repo'"; return
  fi
  if [ -z "$paths" ]; then emit CONFIG "$name" config "paths is empty: list the files to cross-check"; return; fi
  if [ -n "$sync" ] && printf '%s' "$sync" | grep -qE '[;&|<>`]|\$\('; then
    emit CONFIG "$name" config "sync_cmd must be one simple command (no ; & | < > backtick or \$( )"; return
  fi
  pats="$(printf '%s' "$paths" | tr '\036' '\n')"
  while IFS= read -r pat; do
    case "$pat" in
      /*|..|../*|*/..|*/../*) emit CONFIG "$name" config "paths entry '$pat' must be relative and stay inside the target"; return ;;
    esac
  done <<EOF
$pats
EOF

  if [ -n "$path" ]; then
    case "$path" in /*) dir="$path"; shown="$path" ;; *) dir="$ROOT/$path"; shown="$path" ;; esac
  else
    shown="../${repo##*/}"; dir="$ROOT/$shown"
  fi
  if [ ! -d "$dir" ]; then
    if [ -n "$repo" ]; then
      finding "$required" "$name" missing "no checkout at $shown. Clone it there: gh repo clone $repo $shown, or set path in the target's kit.toml entry. Files to cross-check: $(printf '%s' "$pats" | paste -sd, - | sed 's/,/, /g')"
    else
      finding "$required" "$name" missing "no checkout at $shown. Check out the sibling repo there or fix path in the target's kit.toml entry. Files to cross-check: $(printf '%s' "$pats" | paste -sd, - | sed 's/,/, /g')"
    fi
    return
  fi
  dir="$(cd "$dir" && pwd -P)"

  # files the paths match
  list="$TMPROOT/files.$N_TARGETS"; : > "$list"
  find "$dir" -type f -not -path '*/.git/*' -not -path '*/node_modules/*' 2>/dev/null | sort > "$TMPROOT/all.$N_TARGETS"
  patlist=""
  while IFS= read -r pat; do
    patlist="${patlist:+$patlist, }$pat"
    [ -d "$dir/$pat" ] && pat="${pat%/}/*"
    case "$pat" in */) pat="$pat*" ;; esac
    nmatch=0
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      if glob_match "${f#"$dir"/}" "$pat"; then printf '%s\n' "$f" >> "$list"; nmatch=$((nmatch + 1)); fi
    done < "$TMPROOT/all.$N_TARGETS"
    [ "$nmatch" -gt 0 ] || finding "$required" "$name" paths "paths entry '$pat' matches no file in $shown: fix the glob or add the file"
  done <<EOF
$pats
EOF
  sort -u "$list" -o "$list"
  files_n="$(grep -c . "$list" 2>/dev/null)" || files_n=0

  local before="$((N_BLOCK + N_WARN))"
  # the diff's tokens must appear in those files
  if [ "$files_n" -gt 0 ] && [ -s "$TOKFILE" ]; then
    content="$TMPROOT/content.$N_TARGETS"
    while IFS= read -r f; do cat "$f"; echo; done < "$list" > "$content" 2>/dev/null
    shown_n=0; more=0
    while IFS="$(printf '\t')" read -r kind token; do
      [ -n "$token" ] || continue
      grep -qF -e "$token" "$content" 2>/dev/null && continue
      if [ "$shown_n" -ge "$MAX_TOKEN_FINDINGS" ]; then more=$((more + 1)); continue; fi
      shown_n=$((shown_n + 1))
      finding "$required" "$name" "$kind" "'$token' was added in this diff but is not in $patlist ($files_n files in $shown). Update the matching doc${sync:+, or run its sync_cmd}"
    done < "$TOKFILE"
    [ "$more" -eq 0 ] || finding "$required" "$name" more "$more more tokens missing; fix the above and re-run"
  fi

  # the sync command
  if [ -n "$sync" ]; then
    if [ "$RUN_SYNC" != 1 ]; then
      emit WARN "$name" sync "sync_cmd not run (pass --run-sync): $sync"
    elif ! sync_trusted "$src"; then
      finding "$required" "$name" sync "sync_cmd skipped: ${src#"$ROOT"/} is uncommitted or differs from the base, so this branch could have set the command. Read it ($sync), then re-run with --trust-config, or run it by hand"
    else
      out="$TMPROOT/sync.$N_TARGETS"
      read -r -a argv <<< "$sync"
      ( cd "$ROOT" && KIT_DOCS_TARGET_DIR="$dir" KIT_DOCS_TARGET_NAME="$name" "${argv[@]}" ) > "$out" 2>&1; rc=$?
      if [ "$rc" -ne 0 ]; then
        finding "$required" "$name" sync "sync_cmd exited $rc ($sync): $(grep -v '^[[:space:]]*$' "$out" 2>/dev/null | head -3 | paste -sd' ' - | cut -c1-240). The target's docs are out of sync: run it without --check, review the target diff, commit it there"
      fi
    fi
  fi

  [ "$((N_BLOCK + N_WARN))" -eq "$before" ] && emit OK "$name" synced "$files_n files in $shown match $patlist"
  return 0
}

RECORDS="$(load_targets)"
[ -n "$RECORDS" ] || exit 0

compute_tokens
[ -z "$TOK_NOTE" ] || emit WARN - diff "$TOK_NOTE"

US="$(printf '\037')"
while IFS="$US" read -r src hname name repo path paths sync req; do
  check_target "$src" "$hname" "$name" "$repo" "$path" "$paths" "$sync" "$req"
done <<EOF
$RECORDS
EOF

printf 'SUMMARY\t%s targets\t%s blocking\t%s warnings\n' "$N_TARGETS" "$N_BLOCK" "$N_WARN"
if [ "$N_BLOCK" -gt 0 ] || { [ "$STRICT" = 1 ] && [ "$N_WARN" -gt 0 ]; }; then exit 1; fi
exit 0
