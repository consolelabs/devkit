#!/usr/bin/env bash
# kit-config.sh -- the single resolver for kit.toml config (config-layer).
#
# WHY: every runtime knob in the kit is an ad-hoc env var resolved in a different
# place. This is the ONE resolver (mirrors lib/telemetry/kit-log-dir.sh, "one place
# the default lives") that reads the layered config: the kit-root default kit.toml,
# overridden by an operator-owned kit.toml under the operator's XDG config dir, in turn
# overridden by a per-project .kit.toml (project WINS). Commands and feature libs
# call kit_config_get AT INVOCATION. Hot spine hooks NEVER source this -- that keeps
# the no-runtime-manifest-read lint green (it forbids HOOK reads, not command reads).
#
# Contract (safe under set -euo pipefail, no output on load):
#   kit_config_get <section.key> [default]   -> resolved value (project > operator > kit-root > default)
#   kit_config_root                           -> the kit-root kit.toml path in use
#   kit_config_operator                       -> the operator kit.toml path in use
#   kit_config_project                        -> the project .kit.toml path in use
#
# Precedence sources (each overridable for tests, a missing file is skipped silently):
#   project : $KIT_PROJECT_ROOT/.kit.toml   (default: $PWD/.kit.toml)
#   operator: $KIT_CONFIG_OPERATOR/kit.toml (default: ${XDG_CONFIG_HOME:-$HOME/.config}/devkit/kit.toml,
#             or the old .../dwarves-kit/kit.toml while only that one exists)
#   kit-root: $KIT_CONFIG_ROOT/kit.toml     (default: ${DEVKIT:-${DWARVES_KIT:-$HOME/.claude/devkit}}/kit.toml,
#             or the old ~/.claude/dwarves-kit root until install.sh re-runs)
#             A kit checkout keeps its shipped defaults in defaults/kit.toml, which wins there
#             (its root kit.toml is that repo's own project config).
#
# WHY the operator file exists: keys such as wrap.activity_log and precedent.registry name
# per-operator paths. The kit checkout is a shared, upgradable install, so it is the wrong
# home for one operator's paths. The operator file carries them across kit upgrades.
#
# Idempotent-source guard.
[ -n "${_KIT_CONFIG_SOURCED:-}" ] && return 0 2>/dev/null || true
_KIT_CONFIG_SOURCED=1

# kit_config_defaults_file <root> -- the shipped-default kit.toml of a kit root: defaults/kit.toml in
# a checkout, kit.toml in an install. A compat install made before defaults/ existed still links
# kit.toml to the checkout's root file, which now holds project config; its lib/ link leads to the
# checkout, so lib/../defaults/kit.toml finds the real defaults until install.sh runs again.
# No fork: hook-module.sh repeats this pick inline because it sources nothing.
kit_config_defaults_file() {
  if [ -f "$1/defaults/kit.toml" ]; then printf '%s/defaults/kit.toml' "$1"
  elif [ -L "$1/kit.toml" ] && [ -f "$1/lib/../defaults/kit.toml" ]; then printf '%s/lib/../defaults/kit.toml' "$1"
  else printf '%s/kit.toml' "$1"; fi
}
kit_config_root() {
  local r="$HOME/.claude/devkit"
  [ -d "$r/lib" ] || [ ! -d "$HOME/.claude/dwarves-kit" ] || r="$HOME/.claude/dwarves-kit"
  kit_config_defaults_file "${KIT_CONFIG_ROOT:-${DEVKIT:-${DEVKIT_HOME:-${DWARVES_KIT:-${DWARVES_KIT_HOME:-$r}}}}}"
}
# The operator file is ~/.config/devkit/kit.toml. A host whose file still sits in the old
# ~/.config/dwarves-kit keeps reading it there until a devkit one exists.
kit_config_operator() {
  if [ -n "${KIT_CONFIG_OPERATOR:-}" ]; then printf '%s/kit.toml' "$KIT_CONFIG_OPERATOR"; return 0; fi
  local b="${XDG_CONFIG_HOME:-$HOME/.config}"
  if [ ! -f "$b/devkit/kit.toml" ] && [ -f "$b/dwarves-kit/kit.toml" ]; then printf '%s/dwarves-kit/kit.toml' "$b"
  else printf '%s/devkit/kit.toml' "$b"; fi
}
kit_config_project_dir()    { printf '%s' "${KIT_PROJECT_ROOT:-$PWD}"; }
kit_config_project_kit()    { printf '%s/kit.toml' "$(kit_config_project_dir)"; }
kit_config_project_legacy() { printf '%s/.kit.toml' "$(kit_config_project_dir)"; }
kit_config_project() {
  local d; d="$(kit_config_project_dir)"
  if [ -f "$d/kit.toml" ] && grep -qE '^[[:space:]]*\[+[[:space:]]*dev(\.|])' "$d/kit.toml" 2>/dev/null; then
    printf '%s/kit.toml' "$d"
  elif [ -f "$d/.kit.toml" ]; then
    printf '%s/.kit.toml' "$d"
  else
    printf '%s/kit.toml' "$d"
  fi
}

# _kit_toml_get <file> <section> <key> -- print the raw value of [section].key, empty if absent.
# Line-oriented, no TOML lib (matches install.sh's grep/sed style). Handles: [section]
# headers, `#` full-line and inline comments, surrounding whitespace, and one layer of
# double-quotes. Values themselves must not contain a literal `#` (our schema never does).
_kit_toml_get() {
  local file="$1" section="$2" key="$3"
  [ -f "$file" ] || return 0
  awk -v sec="$section" -v k="$key" '
    { line = $0; sub(/\r$/, "", line) }
    line ~ /^[[:space:]]*#/ { next }                      # full-line comment
    line ~ /^[[:space:]]*\[/ {                            # section header
      h = line; sub(/#.*/, "", h); gsub(/[][[:space:]]/, "", h)
      insec = (h == sec); next
    }
    insec {
      sub(/#.*/, "", line)                                # strip inline comment
      if (line ~ ("^[[:space:]]*" k "[[:space:]]*=")) {
        sub(/^[^=]*=[[:space:]]*/, "", line)              # drop `key =`
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", line)     # trim
        gsub(/^"|"$/, "", line)                           # unquote
        print line; exit
      }
    }
  ' "$file"
}

# _kit_toml_shape <file> <section> <key> <str|bool> <table|key> -- exit 0 when the file writes
# <section>.<key> only in the one shape _kit_toml_get reads (or not at all), 1 otherwise. It looks
# at the raw lines, because the reader returns empty for the forms it cannot parse, and empty
# would read as "unset" or as the next layer's value. <str> is a double-quoted value without a
# backslash or a `#`; <bool> is a bare true or false. Scope <table> guards the whole section (any
# sub-table or array of tables under it refuses); scope <key> guards only <section>.<key>, so a
# sibling such as `[[gate.hard_path_exempt]]` stays fine.
# The reader treats every line that opens with `[` as a header. So the check accepts such a line
# as a plain header (bare-key segments, blanks, an optional comment) or as a quoted header whose
# path cannot reach the guarded table, and refuses one inside a multi-line array, inline table or
# string where the reader would leave or enter the section by mistake; strings, arrays and inline
# tables are found by one left-to-right scan per line, as TOML reads them. It also refuses a
# multi-line string in the section, a blank other than space or tab, and an escaped key or header
# where its path could reach the guarded table. A sixth argument (any word) prints the line number
# of the first refusal. A key outside the section is judged by its full path (current table plus key), so `[dev]`
# + `merge.command` refuses like `dev.merge.command`, and so does any value on a parent (`dev =
# {`). Run the reader under LC_ALL=C too, as this check is, so a locale cannot change what counts
# as a blank.
_kit_toml_shape() {
  local f="$1" sec="$2" kname="$3" kind="$4" scope="$5" where="${6:-}"
  [ -s "$f" ] || return 0
  env LC_ALL=C awk -v q="'" -v sec="$sec" -v kname="$kname" -v kind="$kind" -v scope="$scope" -v where="$where" '
    function bad() { if (where != "") print NR; exit 1 }
    # key text with leading blanks and one layer of quotes around the first word removed
    function firstword(k,   w) { w = k; sub(/[ \t]*[.=].*$/, "", w); gsub(/"/, "", w); gsub(q, "", w); return w }
    function lhs_norm(k,   w) { w = k; sub(/[ \t]*=.*$/, "", w); gsub(/[ \t]/, "", w); gsub(/"/, "", w); gsub(q, "", w); return w }
    # p is the guarded path or inside it; p is a parent of it (`dev` holds `dev.merge`)
    function names(p) { return p == tgt || index(p, tgt ".") == 1 }
    function holds(p) { return index(tgt, p ".") == 1 }
    # the table name the reader gives a line that opens with `[`
    function rname(l,   h) { h = l; sub(/#.*/, "", h); gsub(/[][ \t]/, "", h); return h }
    # a line opening with `[` that is not a header: the reader still takes it for one
    function stray(l,   h) {
      h = rname(l); gsub(/"/, "", h); gsub(q, "", h)
      if (insec || names(h) || holds(h)) bad()
    }
    # scan(l): walk the line once, left to right, the way TOML does: a basic string (escapes
    # apply), a literal string (they do not), a multi-line string of either kind (ml, carried to
    # the next line), a comment. Returns the change in array and inline-table depth outside
    # strings (TOML 1.1 lets an inline table span lines).
    function scan(l,   i, n, c, c3, st, d) {
      n = length(l); i = 1; st = 0; d = 0
      while (i <= n) {
        c = substr(l, i, 1); c3 = substr(l, i, 3)
        if (ml == 1) {
          if (c == "\\") { i += 2; continue }
          if (c3 == "\"\"\"") { ml = 0; i += 3; while (substr(l, i, 1) == "\"") i++; continue }
          i++; continue
        }
        if (ml == 2) {
          if (c3 == q q q) { ml = 0; i += 3; while (substr(l, i, 1) == q) i++; continue }
          i++; continue
        }
        if (st == 1) { if (c == "\\") { i += 2; continue } if (c == "\"") st = 0; i++; continue }
        if (st == 2) { if (c == q) st = 0; i++; continue }
        if (c == "#") break
        if (c3 == "\"\"\"") { ml = 1; i += 3; continue }
        if (c3 == q q q) { ml = 2; i += 3; continue }
        if (c == "\"") st = 1
        else if (c == q) st = 2
        else if (c == "[" || c == "{") d++
        else if (c == "]" || c == "}") d--
        i++
      }
      return d
    }
    BEGIN {
      tgt = (scope == "key") ? sec "." kname : sec
      key = "[ \t]*[A-Za-z0-9_-]+([ \t]*[.][ \t]*[A-Za-z0-9_-]+)*[ \t]*"
      header = "^[ \t]*([[]" key "[]]|[[][[]" key "[]][]])[ \t]*(#.*)?$"
    }
    {
      line = $0; sub(/\r$/, "", line)
      t = line; gsub(/[ \t]/, "", t)
      if (t ~ /[[:space:]]/) bad()
      if (insec && (ml || index(line, "\"\"\"") || index(line, q q q))) bad()
      opens = (line ~ /^[ \t]*\[/)
      if (ml) {
        # the line starts inside a multi-line string; the reader still reads it
        if (opens) stray(line)
        depth += scan(line); if (depth < 0) depth = 0
        next
      }
    }
    line ~ /^[ \t]*#/ { next }
    {
      cont = (depth > 0)
      d = scan(line)
      if (depth > 0) {
        if (opens) stray(line)
        depth += d; if (depth < 0) depth = 0
        if (opens) next
      } else if (!opens) {
        depth += d; if (depth < 0) depth = 0
      }
    }
    line ~ /^[ \t]*\[/ {
      arr = (line ~ /^[ \t]*\[[ \t]*\[/)
      if (line !~ header) {
        # a quoted header: the reader keeps the quotes in the name, so it never matches the
        # guarded table. Refuse it only where its TOML path could reach that table, or where an
        # escape hides the path.
        if (!index(line, "\"") && !index(line, q)) bad()
        hn = rname(line); gsub(/"/, "", hn); gsub(q, "", hn)
        if (index(line, "\\") || names(hn) || holds(hn)) bad()
        insec = 0; cur = hn; next
      }
      hr = rname(line)
      if (hr == sec && !arr) { if (seen++) bad(); insec = 1; ncmd = 0; next }
      # an array of tables or a sub-table on the guarded path: the reader cannot read it; an array
      # of tables on a parent (`[[dev]]`) moves the table out from under the path the reader reads
      if (names(hr) || (arr && holds(hr))) bad()
      insec = 0; cur = hr; next
    }
    {
      # an array element line holds no key, but the reader still matches `<key> =` in the table
      if (cont) { if (insec && line ~ ("^[ \t]*" kname "[ \t]*=")) bad(); next }
      k = line; sub(/^[ \t]+/, "", k)
      # an escaped key hides its path: refuse it where that path could reach the guarded table
      if (index(k, "=")) { lk = k; sub(/=.*$/, "", lk); if (index(lk, "\\") && (insec || cur == "" || names(cur) || holds(cur))) bad() }
    }
    insec {
      if (firstword(k) == kname && k ~ /[.=]/) {
        if (++ncmd > 1) bad()
        v = line
        if (!sub("^[ \t]*" kname "[ \t]*=[ \t]*", "", v)) bad()
        if (kind == "bool") { if (v !~ /^(true|false)[ \t]*(#.*)?$/) bad() }
        else if (v !~ /^"[^"\\#]*"[ \t]*(#.*)?$/) bad()
      }
      next
    }
    {
      if (scope == "table" && !index(sec, ".") && firstword(k) == sec && k ~ /[.=]/) bad()
      if (!index(k, "=")) next
      lh = lhs_norm(k); full = (cur == "") ? lh : cur "." lh
      if (names(full) || holds(full)) bad()
    }
  ' "$f"
}

# _kit_toml_get_array <file> <section> <key> -- print each string element of a single-line or
# multi-line TOML string array `key = ["a", "b"]` under [section], one element per line.
# Returns 0 when <key> was declared in <section> (even if the array is empty `[]`), 1 when absent
# or file missing. When <section> is empty (""), matches top-level (before any header) or [repo].
_kit_toml_get_array() {
  local file="$1" section="$2" key="$3"
  [ -f "$file" ] || return 1
  awk -v sec="$section" -v k="$key" '
    function sec_ok(c) { return (sec == "") ? (c == "" || c == "repo") : (c == sec) }
    BEGIN { cur = ""; found = 0; collect = 0; in_arr = 0 }
    {
      line = $0; sub(/\r$/, "", line)
      if (!collect) {
        if (line ~ /^[[:space:]]*#/ || line ~ /^[[:space:]]*$/) next
        if (line ~ /^[[:space:]]*\[/) {
          h = line; sub(/#.*/, "", h); gsub(/[][[:space:]]/, "", h)
          cur = h; next
        }
        if (sec_ok(cur) && line ~ ("^[[:space:]]*" k "[[:space:]]*=")) {
          found = 1; collect = 1
          sub(/^[^=]*=/, "", line)
        } else {
          next
        }
      }
      n = length(line); i = 1
      while (i <= n) {
        c = substr(line, i, 1)
        if (c == " " || c == "\t" || c == ",") { i++; continue }
        if (c == "#") break
        if (!in_arr) {
          if (c == "[") { in_arr = 1; i++; continue }
          # Not an array literal: stop without emitting elements.
          collect = 0; exit 0
        }
        if (c == "]") { collect = 0; exit 0 }
        if (c == "\"") {
          s = ""; i++
          while (i <= n) {
            d = substr(line, i, 1)
            if (d == "\\" && i < n) {
              nx = substr(line, i + 1, 1)
              s = s nx; i += 2; continue
            }
            if (d == "\"") { i++; break }
            s = s d; i++
          }
          print s; continue
        }
        if (c == "\047") {
          s = ""; i++
          while (i <= n) {
            d = substr(line, i, 1)
            if (d == "\047") { i++; break }
            s = s d; i++
          }
          print s; continue
        }
        i++
      }
    }
    END { exit (found ? 0 : 1) }
  ' "$file"
}

# _kit_project_get_with_file <dir> <section> <key> -- prints "<file><TAB><value>" for the winning
# project config file: <dir>/kit.toml [dev.<section>] wins over <dir>/.kit.toml [<section>].
# Unprefixed [<section>] in <dir>/kit.toml is deliberately NOT read as a project override, because
# an installed kit-root kit.toml uses unprefixed sections (and [repo] belongs to repokit).
_kit_project_get_with_file() {
  local dir="$1" section="$2" key="$3" v
  v="$(_kit_toml_get "$dir/kit.toml" "dev.$section" "$key")"
  if [ -n "$v" ]; then printf '%s\t%s' "$dir/kit.toml" "$v"; return 0; fi
  v="$(_kit_toml_get "$dir/.kit.toml" "$section" "$key")"
  if [ -n "$v" ]; then printf '%s\t%s' "$dir/.kit.toml" "$v"; return 0; fi
}

# _kit_project_get <dir> <section> <key> -- winning project-layer value only.
_kit_project_get() {
  local dir="$1" section="$2" key="$3" v
  v="$(_kit_toml_get "$dir/kit.toml" "dev.$section" "$key")"
  [ -n "$v" ] && { printf '%s' "$v"; return 0; }
  _kit_toml_get "$dir/.kit.toml" "$section" "$key"
}

# kit_config_get <section.key> [default] -- project override (kit.toml [dev.*] > .kit.toml [*]),
# else operator, else kit-root, else default. The dotted key splits at the LAST dot:
# `lane.normal.phases` reads section `lane.normal` (`dev.lane.normal` in project kit.toml),
# key `phases`. A missing file at any layer is skipped silently.
kit_config_get() {
  local dotkey="$1" def="${2:-}" section key v
  section="${dotkey%.*}"; key="${dotkey##*.}"
  v="$(_kit_project_get "$(kit_config_project_dir)" "$section" "$key")"
  [ -n "$v" ] && { printf '%s' "$v"; return 0; }
  v="$(_kit_toml_get "$(kit_config_operator)" "$section" "$key")"
  [ -n "$v" ] && { printf '%s' "$v"; return 0; }
  v="$(_kit_toml_get "$(kit_config_root)" "$section" "$key")"
  [ -n "$v" ] && { printf '%s' "$v"; return 0; }
  printf '%s' "$def"
}

# kit_config_get_root <section.key> [default] -- operator, else kit-root, else default. The
# project overlay is SKIPPED. For security-bearing keys a committed project config must
# NOT be able to set: a project toml rides inside an untrusted PR, so a key that selects a
# runner host, a secret ref, or a dispatch target must resolve from an operator-owned file
# alone. Same read-model the kit already applies to enabled_agent_clis. The operator file
# carries the same trust as the kit root: it sits on the operator's own machine and never
# rides inside a pull request.
kit_config_get_root() {
  local dotkey="$1" def="${2:-}" section key v
  section="${dotkey%.*}"; key="${dotkey##*.}"
  v="$(_kit_toml_get "$(kit_config_operator)" "$section" "$key")"
  [ -n "$v" ] && { printf '%s' "$v"; return 0; }
  v="$(_kit_toml_get "$(kit_config_root)" "$section" "$key")"
  [ -n "$v" ] && { printf '%s' "$v"; return 0; }
  printf '%s' "$def"
}

# kit_config_tracked_clean <file> -- exit 0 when <file> is tracked in its git repo and unmodified
# against HEAD. The rule for a project file that may weaken a gate: an uncommitted edit leaves no
# trace in the PR, so it does not count. gate-policy.sh and lane-data.sh both use it.
kit_config_tracked_clean() {
  local f="$1" d b; d="$(dirname "$f")"; b="$(basename "$f")"
  git -C "$d" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
    && git -C "$d" ls-files --error-unmatch "$b" >/dev/null 2>&1 \
    && git -C "$d" diff --quiet HEAD -- "$b" 2>/dev/null
}

# kit_config_show_kit_at <repo-root> <rev>    -- committed kit.toml at <rev>, else empty.
# kit_config_show_legacy_at <repo-root> <rev> -- committed .kit.toml at <rev>, else empty.
# kit_config_show_at <repo-root> <rev>        -- committed kit.toml if it holds any [dev*] section,
#                                                else committed .kit.toml.
kit_config_show_kit_at()    { git -C "$1" show "$2:kit.toml" 2>/dev/null; }
kit_config_show_legacy_at() { git -C "$1" show "$2:.kit.toml" 2>/dev/null; }
kit_config_show_at() {
  local out
  if out="$(git -C "$1" show "$2:kit.toml" 2>/dev/null)" \
     && printf '%s\n' "$out" | grep -qE '^[[:space:]]*\[+[[:space:]]*dev(\.|])'; then
    printf '%s\n' "$out"
    return 0
  fi
  git -C "$1" show "$2:.kit.toml" 2>/dev/null
}

# _kit_project_get_at <repo-root> <rev> <section> <key> -- committed project lookup at <rev>:
# kit.toml [dev.<section>] wins over .kit.toml [<section>].
_kit_project_get_at() {
  local repo="$1" rev="$2" section="$3" key="$4" tmp v=""
  tmp="$(mktemp "${TMPDIR:-/tmp}/kit-cfg-at.XXXXXX")" || return 0
  if kit_config_show_kit_at "$repo" "$rev" >| "$tmp" 2>/dev/null && [ -s "$tmp" ]; then
    v="$(_kit_toml_get "$tmp" "dev.$section" "$key")"
  fi
  if [ -z "$v" ]; then
    if kit_config_show_legacy_at "$repo" "$rev" >| "$tmp" 2>/dev/null && [ -s "$tmp" ]; then
      v="$(_kit_toml_get "$tmp" "$section" "$key")"
    fi
  fi
  rm -f "$tmp"
  [ -n "$v" ] && printf '%s' "$v"
  return 0
}

# kit_config_get_at <repo-root> <rev> <section.key> [default] -- the value committed in
# kit.toml [dev.*] or .kit.toml [*] at <rev>, else operator, else kit-root, else default.
# The working tree and the project overlay are never read, so a node branch cannot change
# what a gate reads from the base.
kit_config_get_at() {
  local repo="$1" rev="$2" dotkey="$3" def="${4:-}" v
  v="$(_kit_project_get_at "$repo" "$rev" "${dotkey%.*}" "${dotkey##*.}")"
  [ -n "$v" ] && { printf '%s' "$v"; return 0; }
  kit_config_get_root "$dotkey" "$def"
}

# --- self-test: `bash lib/config/kit-config.sh selftest` (ponytail: one runnable check) ---
# EXECUTED-directly guard: a sourced file inherits the CALLER's "$@". Without this, any
# verb-taking CLI that sources this lib and is invoked with `selftest` (e.g. `queue.sh
# selftest`) silently ran this suite AND inherited its `set -euo pipefail` + EXIT trap, into
# a launcher that deliberately runs without -e. Reproduced and fixed (review finding).
if [ "${BASH_SOURCE[0]}" = "$0" ] && [ "${1:-}" = "selftest" ]; then
  set -euo pipefail
  d="$(mktemp -d "${TMPDIR:-/tmp}/kit.XXXXXX")"; trap 'rm -rf "$d"' EXIT
  mkdir -p "$d/root" "$d/proj" "$d/op"
  cat > "$d/root/kit.toml" <<'TOML'
[ledger]
location = "shared"   # inline comment must be stripped
[mega]
wave_cap = 2
# over_test = false   # full-comment line must be ignored
TOML
  cat > "$d/proj/.kit.toml" <<'TOML'
[ledger]
location = "isolated"
[gauntlet]
runner_host = "evil-host"
[knowledge]
root = "/tmp/proj"
TOML
  cat > "$d/op/kit.toml" <<'TOML'
[ledger]
location = "operator"
[mega]
wave_cap = 9
[gauntlet]
runner_host = "operator-host"
[knowledge]
root = "/tmp/op"
TOML
  # The base cases pin the operator layer at a path that does not exist, so the operator's
  # REAL ~/.config/devkit (or dwarves-kit) kit.toml can never leak into this suite on a live machine.
  export KIT_CONFIG_ROOT="$d/root" KIT_PROJECT_ROOT="$d/proj" KIT_CONFIG_OPERATOR="$d/none"
  fail=0
  chk() { [ "$2" = "$3" ] && echo "ok   $1" || { echo "FAIL $1: got [$2] want [$3]"; fail=1; }; }
  chk "project overrides kit-root"      "$(kit_config_get ledger.location)"    "isolated"
  chk "kit-root default when no proj"   "$(kit_config_get mega.wave_cap)"      "2"
  chk "inline comment stripped"         "$(KIT_PROJECT_ROOT=/nonexistent kit_config_get ledger.location)" "shared"
  chk "commented key -> caller default" "$(kit_config_get mega.over_test off)" "off"
  chk "missing key -> caller default"   "$(kit_config_get nope.nope fallback)" "fallback"
  chk "missing section -> empty"        "$(kit_config_get ghost.key)"          ""
  # root-only read: a malicious project .kit.toml MUST NOT win a security-bearing key.
  chk "root-only ignores project override" "$(kit_config_get_root gauntlet.runner_host local)" "local"
  chk "root-only reads kit-root value"     "$(kit_config_get_root mega.wave_cap)"               "2"
  chk "root-only falls to caller default"  "$(kit_config_get_root gauntlet.nope fallback)"      "fallback"
  # negative control: the LEGACY accessor still lets the project override through (proves
  # the two accessors differ, and that the project toml IS being read).
  chk "legacy accessor still overridable"  "$(kit_config_get gauntlet.runner_host local)"       "evil-host"
  # operator overlay: as trusted as the kit root (it sits on the operator's machine, never in
  # a PR), so it wins the root-only read; the project toml still wins the plain read.
  chk "operator wins kit-root on _root" \
    "$(KIT_CONFIG_OPERATOR="$d/op" kit_config_get_root mega.wave_cap)"                          "9"
  chk "operator wins kit-root on get" \
    "$(KIT_CONFIG_OPERATOR="$d/op" KIT_PROJECT_ROOT=/nonexistent kit_config_get ledger.location)" "operator"
  chk "project still wins operator on get" \
    "$(KIT_CONFIG_OPERATOR="$d/op" kit_config_get ledger.location)"                             "isolated"
  chk "project never reaches _root past operator" \
    "$(KIT_CONFIG_OPERATOR="$d/op" kit_config_get_root ledger.location)"                        "operator"
  printf '[lane.normal]\nphases = ["spec", "build"]\n' >> "$d/root/kit.toml"
  chk "last-dot split: lane.normal.phases" \
    "$(KIT_PROJECT_ROOT=/nonexistent kit_config_get lane.normal.phases)"                        '["spec", "build"]'
  chk "last-dot split on _root" \
    "$(kit_config_get_root lane.normal.phases)"                                                 '["spec", "build"]'
  chk "missing operator file falls through" \
    "$(KIT_CONFIG_OPERATOR="$d/none" kit_config_get_root mega.wave_cap)"                        "2"
  chk "KIT_CONFIG_OPERATOR redirects the file" \
    "$(KIT_CONFIG_OPERATOR="$d/none" kit_config_get_root gauntlet.runner_host local)"           "local"
  # [knowledge] root is a root-only key like gauntlet.runner_host --
  # a project .kit.toml MUST NOT be able to redirect where knowledge notes land.
  chk "root-only knowledge.root: operator wins over kit-root, project ignored" \
    "$(KIT_CONFIG_OPERATOR="$d/op" kit_config_get_root knowledge.root)"                         "/tmp/op"
  chk "root-only knowledge.root: empty with no operator/kit-root value, even though project sets it" \
    "$(kit_config_get_root knowledge.root)"                                                     ""

  # Unified kit.toml ([dev.*]) precedence over legacy .kit.toml ([*]), plus [repo] isolation.
  mkdir -p "$d/unified" "$d/both" "$d/unprefixed"
  cat > "$d/unified/kit.toml" <<'TOML'
[repo]
profile = "public-app"
door_paths = [
  "deploy/macos/firewall.sh", # inline comment
  "internal/ghauth/",
  # full-line comment
  'SECURITY.md',
]

[dev.ledger]
location = "from-kit-toml"

[dev.lane.normal]
phases = ["spec", "build"]
TOML
  cat > "$d/both/kit.toml" <<'TOML'
[repo]
door_paths = ["a/"]

[dev.ledger]
location = "kit-toml-wins"
TOML
  cat > "$d/both/.kit.toml" <<'TOML'
[ledger]
location = "legacy-loses"
[mega]
wave_cap = 7
TOML
  cat > "$d/unprefixed/kit.toml" <<'TOML'
[mega]
wave_cap = 99
TOML
  chk "unified kit.toml [dev.*] reads value" \
    "$(KIT_PROJECT_ROOT="$d/unified" kit_config_get ledger.location)"                           "from-kit-toml"
  chk "unified kit.toml [dev.lane.normal] nested section" \
    "$(KIT_PROJECT_ROOT="$d/unified" kit_config_get lane.normal.phases)"                        '["spec", "build"]'
  chk "kit.toml [dev.*] wins over .kit.toml [*]" \
    "$(KIT_PROJECT_ROOT="$d/both" kit_config_get ledger.location)"                              "kit-toml-wins"
  chk ".kit.toml fallback when kit.toml omits that [dev.*] key" \
    "$(KIT_PROJECT_ROOT="$d/both" kit_config_get mega.wave_cap)"                                "7"
  chk "unprefixed [mega] in project kit.toml does not shadow operator" \
    "$(KIT_PROJECT_ROOT="$d/unprefixed" KIT_CONFIG_OPERATOR="$d/op" kit_config_get mega.wave_cap)" "9"
  chk "kit_config_project returns kit.toml when [dev.*] present" \
    "$(KIT_PROJECT_ROOT="$d/both" kit_config_project)"                                          "$d/both/kit.toml"
  chk "kit_config_project returns .kit.toml when only legacy present" \
    "$(KIT_PROJECT_ROOT="$d/proj" kit_config_project)"                                          "$d/proj/.kit.toml"

  # _kit_toml_get_array: multi-line, single-line, empty, and missing.
  arr_out="$(_kit_toml_get_array "$d/unified/kit.toml" repo door_paths | paste -sd',' -)"
  chk "_kit_toml_get_array multi-line + comments + single quotes" \
    "$arr_out"                                                                                  "deploy/macos/firewall.sh,internal/ghauth/,SECURITY.md"
  printf 'door_paths = ["hooks/", "install.sh"] # trailing\n' > "$d/repokit.toml"
  chk "_kit_toml_get_array top-level single-line" \
    "$(_kit_toml_get_array "$d/repokit.toml" "" door_paths | paste -sd',' -)"                   "hooks/,install.sh"
  printf '[repo]\ndoor_paths = []\n' > "$d/empty-arr.toml"
  rc_empty=0; _kit_toml_get_array "$d/empty-arr.toml" repo door_paths >/dev/null || rc_empty=$?
  rc_miss=0; _kit_toml_get_array "$d/both/kit.toml" dev.ledger nonexistent >/dev/null || rc_miss=$?
  chk "_kit_toml_get_array empty array returns exit 0" "$rc_empty" "0"
  chk "_kit_toml_get_array missing key returns exit 1" "$rc_miss"  "1"

  # kit_config_get_at: committed kit.toml [dev.*] wins over committed .kit.toml.
  mkdir -p "$d/gitrepo"
  git -C "$d/gitrepo" init -q
  printf '[ledger]\nlocation = "legacy-commit"\n[mega]\nwave_cap = 6\n' > "$d/gitrepo/.kit.toml"
  printf '[dev.ledger]\nlocation = "unified-commit"\n' > "$d/gitrepo/kit.toml"
  git -C "$d/gitrepo" add -A
  git -C "$d/gitrepo" -c user.email=t@users.noreply.github.com -c user.name=t commit -qm init
  chk "kit_config_get_at: kit.toml [dev.*] wins over .kit.toml" \
    "$(kit_config_get_at "$d/gitrepo" HEAD ledger.location)"                                    "unified-commit"
  chk "kit_config_get_at: falls back to .kit.toml when key absent in kit.toml" \
    "$(kit_config_get_at "$d/gitrepo" HEAD mega.wave_cap)"                                      "6"

  [ "$fail" = 0 ] && echo "PASS kit-config selftest" || { echo "SELFTEST FAILED"; exit 1; }
fi
