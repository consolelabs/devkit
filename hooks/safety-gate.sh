#!/bin/bash
# safety-gate.sh -- PreToolUse hook that blocks destructive deletes, direct pushes to main or master, and force-pushes.
# safety-gate.sh, PreToolUse hook, matcher: Bash
# Blocks destructive deletes and direct pushes to main/master.
# Source: Trail of Bits claude-code-config (adapted for devkit)
# Exit 2 = block action, stderr = reason shown to Claude
#
# Parse-aware, not prose-aware. The original grepped the WHOLE command
# string, so heredoc bodies, quoted prose, and unrelated flags tripped it (five
# logged false positives on 2026-06-10 alone, including the gate firing on a
# BACKLOG row's prose that merely DESCRIBED the bug). Now the command is
# normalized first (heredoc bodies stripped, compound commands split into
# segments) and every rule keys on the segment's actual argv: an `rm` rule only
# fires on a segment whose command IS rm; a push rule only reads the ref tokens
# of a segment whose command IS git push. Known accepted holes, fail-open, with the
# remote branch protection as the backstop: a ref hidden in a variable
# (`B=main; git push origin $B`) or an escape (`$'\x6dain'`) is not resolved; a script
# run from a file or a pipe (`bash push.sh`, `printf ... | bash`) is not read; and a
# quoted separator inside a wrapped script (`bash -c "cd x; git push -o 'a;b' ..."`) or
# a `)` in a case pattern inside `"$(...)"` desyncs the walk; a misread << (in ${...})
# whose false delimiter line appears later skips the lines between; a false $(( or ((
# frame that spans lines only turns at its lone ), so a separator on an earlier line
# stays unread; a wrapper outside the segment-start list (ssh, flock) hides its command;
# a wrapper flag
# whose operand the segment-start table does not list (sudo -s, timeout -s SIG) turns
# the operand into the binary; zsh-only syntax beyond noglob, nocorrect, repeat, and
# always is read as bash.

set -euo pipefail
set -f  # no globbing while we word-split segments
# Hook logs live under the ledger root (lib/telemetry/hook-log-dir.sh); the fallback keeps a hook running without lib/.
[ -f "${BASH_SOURCE[0]%/*}/../lib/telemetry/hook-log-dir.sh" ] && . "${BASH_SOURCE[0]%/*}/../lib/telemetry/hook-log-dir.sh" 2>/dev/null || kit_hook_log_dir() { printf '%s' "${KIT_LEDGER_DIR:-${DEVKIT_LOG_DIR:-${DWARVES_KIT_LOG_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/devkit/logs}}}/hooks"; }
CMD=$(jq -r '.tool_input.command // empty')
[ -z "$CMD" ] && exit 0
# Debug logging
if [ "${DEVKIT_DEBUG:-${DWARVES_KIT_DEBUG:-0}}" = "1" ]; then
  echo "[devkit:safety] checking command (${#CMD} chars)" >&2
fi

# Fast path, no forks: a rule below fires only on a segment whose binary is one of these words. The
# walk can join a word across the characters it drops (quotes, backslashes, `$((`, `))`, a continued
# newline), so the test reads the command with all of them removed, which can only add matches. A
# long command skips it (bash 3.2 replaces slowly) and takes the full path. A new binary in the
# `case "$BIN"` below needs its word here.
if [ "${#CMD}" -le 4096 ]; then
  NL=$'\n'
  FLAT=${CMD//[\'\"\\\$\(\)\`$NL]/}
  case "$FLAT" in
    *rm*|*find*|*git*push*|*git*reset*|*kubectl*|*psql*|*mysql*|*sqlite3*) ;;
    *) exit 0 ;;
  esac
fi

log_block() {
  local LOG_DIR; LOG_DIR="$(kit_hook_log_dir)"
  mkdir -p "$LOG_DIR"
  echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) | BLOCKED | $1 | ${DEVKIT_INVOCATION_CWD:-${DWARVES_KIT_INVOCATION_CWD:-$(pwd)}}" >> "$LOG_DIR/safety-gate.log"
}

block() {  # <rule> <message>
  log_block "$1"
  echo "BLOCKED: $2" >&2
  exit 2
}

# --- Normalize: strip heredoc bodies, then split compounds into one segment per line ---
# Heredoc bodies are DATA (test fixtures, generated file content, prose); rules must
# never read them. A quote-aware walk splits the way bash does: a stack of open
# contexts (' " $' $( ( `) decides what each character means, so ; | & ( ) or
# newline inside quotes stays data and quoted prose never leaks into other segments.
# An unquoted # at a word start ends the line. Only an unquoted << (not <<<) opens
# a heredoc; its body starts after the logical line ends, and the rest of the
# marker's own line is still walked. Quote-splitting happens later ONLY inside
# `bash -c`, `sh -c`, `zsh -c`, and `eval`.
# A heredoc whose delimiter never appears means the walk misread a << (arithmetic, a
# parameter expansion): the skipped lines are replayed, fail safe.
SQ="'"
SEGMENTS=$(printf '%s\n' "$CMD" | awk -v sq="$SQ" '
  function emit(   out) {
    if (d > 0 && (st[d] == "$" || st[d] == "`")) sn[d]++
    out = seg
    gsub(/[()`]/, " ", out)
    print out
    seg = ""
  }
  function top() { return d ? st[d] : "" }
  # $( and ` : the inner command walks as its own segments while the outer text waits in
  # sv[d]; on close it returns with "__SAFE_MKTEMP__" for a simple tmp mktemp call or ".."
  # (any other substitution can print a path that climbs out of tmp, so a target holding it never reads as safe)
  function sub_open(kind) { st[++d] = kind; sv[d] = seg; sn[d] = 0; seg = ""; ws = 1 }
  function tmp_subpath_ok(s,   r) {
    if (index(s, "..") > 0) return 0
    r = ""
    if (index(s, "/private/var/folders/") == 1) r = substr(s, 22)
    else if (index(s, "/private/tmp/") == 1) r = substr(s, 14)
    else if (index(s, "/var/folders/") == 1) r = substr(s, 14)
    else if (index(s, "/tmp/") == 1) r = substr(s, 6)
    else if (index(s, "$TMPDIR/") == 1) r = substr(s, 9)
    else if (index(s, "${TMPDIR}/") == 1) r = substr(s, 11)
    else if (index(s, "${TMPDIR%/}/") == 1) r = substr(s, 13)
    else if (index(s, "${TMPDIR:-/tmp}/") == 1) r = substr(s, 17)
    else if (index(s, "${TMPDIR-/tmp}/") == 1) r = substr(s, 16)
    else if (index(s, "${TMPDIR:-/private/tmp}/") == 1) r = substr(s, 25)
    else if (index(s, "${TMPDIR-/private/tmp}/") == 1) r = substr(s, 24)
    else return 0
    sub(/\/+$/, "", r)
    if (r == "" || r == "." || r ~ /^\*/ || r ~ /^(\/|\.\/|\$)/) return 0
    return 1
  }
  function tmp_dir_ok(s) {
    if (s == "/tmp" || s == "/tmp/" || s == "/private/tmp" || s == "/private/tmp/" ||
        s == "$TMPDIR" || s == "${TMPDIR}" || s == "${TMPDIR%/}" ||
        s == "${TMPDIR:-/tmp}" || s == "${TMPDIR-/tmp}" ||
        s == "${TMPDIR:-/private/tmp}" || s == "${TMPDIR-/private/tmp}") return 1
    return tmp_subpath_ok(s)
  }
  function mktemp_safe(s,   n, a, i, tok, has_dir, tmpl, val, suf) {
    if (index(s, "..") > 0 || index(s, "\\") > 0) return 0
    gsub("[\047\"]", "", s)
    n = split(s, a, /[ \t]+/)
    if (n < 1) return 0
    i = 1
    while (i <= n && a[i] == "") i++
    if (i > n) return 0
    if (a[i] !~ /^(\/(usr\/bin|bin|usr\/local\/bin|opt\/homebrew\/bin)\/)?mktemp$/) return 0
    i++
    has_dir = 0; tmpl = 0
    for (; i <= n; i++) {
      tok = a[i]
      if (tok == "" || tok == "2>/dev/null" || tok == "2>&1") continue
      if (tok == "-d" || tok == "-q" || tok == "-u" || tok == "-V") continue
      if (tok == "-t") { has_dir = 1; continue }
      if (tok == "-p" || tok == "--tmpdir") {
        i++; if (i > n) return 0
        if (!tmp_dir_ok(a[i])) return 0
        has_dir = 1; continue
      }
      if (index(tok, "--tmpdir=") == 1) {
        val = substr(tok, 10)
        if (!tmp_dir_ok(val)) return 0
        has_dir = 1; continue
      }
      if (index(tok, "--suffix=") == 1) {
        suf = substr(tok, 10)
        if (suf == "" || index(suf, "/") > 0 || index(suf, "..") > 0) return 0
        continue
      }
      if (tok ~ /^-/) return 0
      if (tmpl) return 0
      tmpl = 1
      if (has_dir) {
        if (tok !~ /^[^\/$]+$/ && !tmp_subpath_ok(tok)) return 0
      } else {
        if (!tmp_subpath_ok(tok)) return 0
      }
    }
    return 1
  }
  function sub_close(   inner, rep) {
    inner = seg
    emit()
    rep = ".."
    if (sn[d] == 1 && mktemp_safe(inner)) rep = "__SAFE_MKTEMP__"
    seg = sv[d] rep
    d--
    ws = 0
  }
  # open an arithmetic frame: kind ($ for $((, ( for (( at a command start), where it
  # opened, the index of its second (, and the segment length, line, and heredoc count at
  # the open, for the lone-) rewind. A position rewound once never reopens a frame, so
  # nested false frames cost one re-walk each, not one per enclosing rewind.
  function arith(kind, at, second) {
    if ((ln, at) in rw) return 0
    st[++d] = "A"; ak[d] = kind; ap[d] = 0; aw[d] = at; ao[d] = second; as[d] = length(seg); al[d] = ln; an[d] = nh
    return 1
  }
  # The heredoc delimiter word at the start of s, after quote and backslash removal
  # (bash reads <<"E"OF as EOF). Sets wl to the characters consumed.
  function hdword(s,   k, ch, w, q) {
    k = 1; while (substr(s, k, 1) == " " || substr(s, k, 1) == "\t") k++
    w = ""; q = ""
    for (; k <= length(s); k++) {
      ch = substr(s, k, 1)
      if (q != "") { if (ch == q) q = ""; else w = w ch; continue }
      if (ch == sq || ch == "\"") { q = ch; continue }
      if (ch == "\\") { k++; w = w substr(s, k, 1); continue }
      if (index(" \t;&|<>()", ch)) break
      w = w ch
    }
    wl = k - 1; return w
  }
  # ws: the next character starts a word (a # there is a comment). Set by blanks and
  # operators; cleared by any other character, an escape, a closing quote, and the ) or `
  # that closes a substitution, because bash reads $(x)#y and a\ #y as one word.
  function proc(line,   i, n, c, nx, t, k, w, pc) {
    ln++
    n = length(line); pc = cont; cont = 0
    if (!pc) ws = 1
    for (i = 1; i <= n; i++) {
      c = substr(line, i, 1); nx = substr(line, i + 1, 1); t = top()
      if (t == sq) { if (c == sq) { d--; ws = 0 } seg = seg c; continue }
      if (t == "A") {
        if (c == "$" && nx == "(") { sub_open("$"); i++; continue }
        if (c == "`") { sub_open("`"); continue }
        if (c == "(") ap[d]++
        else if (c == ")") {
          if (ap[d]) ap[d]--
          else if (nx == ")") { ws = (ak[d] == "("); d--; i++ }
          else if (al[d] == ln) {
            # a lone ) means it was never arithmetic, but $( ( or ( (: drop what the frame
            # read without boundaries and walk it again as code from the second (
            rw[ln, aw[d]] = 1; nh = an[d]
            seg = substr(seg, 1, as[d]); st[d] = ak[d]
            if (ak[d] == "$") { sv[d] = seg; seg = "" } else emit()
            ws = 1; i = ao[d] - 1; continue
          } else { st[d] = ak[d]; emit(); ws = 1; continue }
        }
        seg = seg c; continue
      }
      if (c == "\\") { if (i == n) { cont = 1; continue } seg = seg c nx; ws = 0; i++; continue }
      if (t == "E") { if (c == sq) { d--; ws = 0 } seg = seg c; continue }
      if (t == "\"") {
        if (c == "\"") { d--; seg = seg c; ws = 0; continue }
        if (c == "$" && substr(line, i, 3) == "$((" && arith("$", i, i + 2)) { i += 2; continue }
        if (c == "$" && nx == "(") { sub_open("$"); i++; continue }
        if (c == "`") { sub_open("`"); continue }
        seg = seg c; continue
      }
      # code context: top level, $( ... ), ( ... ) or ` ... `
      if (c == "#" && ws) break
      if (c == " " || c == "\t" || c == "<" || c == ">") {
        if (c == "<" && nx == "<" && substr(line, i + 2, 1) != "<" && (i == 1 || substr(line, i - 1, 1) != "<")) {
          k = (substr(line, i + 2, 1) == "-") ? 3 : 2
          w = hdword(substr(line, i + k))
          if (w != "" && !replay) hm[++nh] = w
          i += k + wl - 1; ws = 0; continue
        }
        seg = seg c; ws = 1; continue
      }
      if (c == sq || c == "\"") { st[++d] = c; seg = seg c; ws = 0; continue }
      if (c == "$" && nx == sq) { st[++d] = "E"; seg = seg nx; i++; ws = 0; continue }
      if (c == "$" && substr(line, i, 3) == "$((" && arith("$", i, i + 2)) { i += 2; ws = 0; continue }
      if (c == "(" && nx == "(" && seg ~ /^[ \t]*(((if|then|elif|else|while|until|do|time|-p|for|!|\{|coproc([ \t]+[A-Za-z_][A-Za-z0-9_]*)?)[ \t]*)*)$/ && arith("(", i, i + 1)) {
        i++; continue
      }
      if (c == "$" && nx == "(") { sub_open("$"); i++; continue }
      if (c == "`") { if (t == "`") sub_close(); else sub_open("`"); continue }
      if (c == ")") { if (t == "$") sub_close(); else { if (t == "(") d--; ws = 1; emit() } continue }
      if (c == "(") { st[++d] = "("; emit(); ws = 1; continue }
      if (c == ";" || c == "|" || c == "&") { emit(); ws = 1; continue }
      seg = seg c; ws = 0
    }
    if (cont) return
    t = top()
    if (t == sq || t == "\"" || t == "E") seg = seg " "
    else { emit(); if (nh) { inhd = 1; hi = 1; nb = 0 } }
  }
  {
    if (inhd) {
      buf[++nb] = $0
      t = $0; gsub(/^[ \t]+|[ \t]+$/, "", t)
      if (t == hm[hi] && ++hi > nh) { inhd = 0; nh = 0 }
      next
    }
    proc($0)
  }
  END {
    if (inhd) { replay = 1; nh = 0; for (k = 1; k <= nb; k++) proc(buf[k]) }
    emit()
  }')

SAFE_TMP_VARS=" "
TMPDIR_TAINTED=0

is_trackable_var() {
  case "$1" in
    ""|HOME|PATH|IFS|PWD|OLDPWD|TMPDIR|USER|SHELL|_) return 1 ;;
    [A-Za-z_]*)
      case "$1" in *[!A-Za-z0-9_]*) return 1 ;; *) return 0 ;; esac ;;
    *) return 1 ;;
  esac
}

# A variable counts as a safe tmp path only when its assignment always runs in the current shell and
# nothing can rebind it. Any command shape that breaks that (an assignment after && or || that a later
# command does not depend on, a subshell or group, a pipeline, a background job, a loop or branch, a
# substitution that assigns) turns tracking off for the whole command: every $VAR target then blocks.
# When in doubt, block.
TRACK_OK=""
scan_track() {
  local t w re NL=$'\n'
  TRACK_OK=0
  case "$CMD" in *"||"*|*"|"*) return 0 ;; esac
  t="${CMD//&&/}"; t="${t//>&/}"; t="${t//&>/}"; t="${t//<&/}"
  case "$t" in *"&"*) return 0 ;; esac
  t="${CMD//\$((/}"; t="${t//\$(/}"
  case "$t" in *"("*) return 0 ;; esac
  t=" ${CMD//[;$NL$'\t']/ } "
  case "$t" in *" { "*|*" if "*|*" then "*|*" else "*|*" elif "*|*" fi "*|*" while "*|*" until "*|*" do "*|*" done "*|*" for "*|*" select "*|*" case "*|*" esac "*|*" function "*|*" coproc "*) return 0 ;; esac
  re='&&[^;]*[A-Za-z_][A-Za-z0-9_]*(\+|\[[^]]*\])?=.*[;'"$NL"']'
  [[ "$CMD" =~ $re ]] && return 0
  re='\$\([^)]*[;&|'"$NL"']'
  [[ "$CMD" =~ $re ]] && return 0
  re='\$\([[:space:]]*[A-Za-z_][A-Za-z0-9_]*(\+|\[[^]]*\])?='
  [[ "$CMD" =~ $re ]] && return 0
  # backtick bodies: the text between each pair; an odd count is unreadable
  t="$CMD"
  while [[ "$t" == *'`'* ]]; do
    t="${t#*\`}"
    [[ "$t" == *'`'* ]] || return 0
    w="${t%%\`*}"
    case "$w" in *";"*|*"&"*|*"|"*|*"$NL"*) return 0 ;; esac
    re='^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*(\+|\[[^]]*\])?='
    [[ "$w" =~ $re ]] && return 0
    t="${t#*\`}"
  done
  TRACK_OK=1
}
track_allowed() { [ -n "$TRACK_OK" ] || scan_track; [ "$TRACK_OK" = 1 ]; }

safe_var_add() {
  track_allowed || return 0
  case "$SAFE_TMP_VARS" in *" $1 "*) ;; *) SAFE_TMP_VARS="${SAFE_TMP_VARS}$1 " ;; esac
}

safe_var_drop() {
  local v="$1"
  is_trackable_var "$v" || return 0
  while :; do
    case "$SAFE_TMP_VARS" in
      *" $v "*) SAFE_TMP_VARS="${SAFE_TMP_VARS/ $v / }" ;;
      *) break ;;
    esac
  done
}

is_safe_tmp_subpath() {
  local r="$1"
  while :; do
    case "$r" in
      */) r="${r%/}" ;;
      *) break ;;
    esac
  done
  case "$r" in
    ""|.|"*"*|/*|./*|\$*) return 1 ;;
    *) return 0 ;;
  esac
}

is_safe_tmp_target() {
  local t="$1" rest var suf
  case "$t" in *..*) return 1 ;; esac
  case "$t" in
    /private/var/folders/*) is_safe_tmp_subpath "${t#/private/var/folders/}"; return $? ;;
    /private/tmp/*) is_safe_tmp_subpath "${t#/private/tmp/}"; return $? ;;
    /var/folders/*) is_safe_tmp_subpath "${t#/var/folders/}"; return $? ;;
    /tmp/*) is_safe_tmp_subpath "${t#/tmp/}"; return $? ;;
    "\$TMPDIR/"*)
      [ "$TMPDIR_TAINTED" = 0 ] || return 1
      is_safe_tmp_subpath "${t#\$TMPDIR/}"; return $? ;;
    "\${TMPDIR}/"*)
      [ "$TMPDIR_TAINTED" = 0 ] || return 1
      is_safe_tmp_subpath "${t#\$\{TMPDIR\}/}"; return $? ;;
    "\${TMPDIR%/}/"*)
      [ "$TMPDIR_TAINTED" = 0 ] || return 1
      is_safe_tmp_subpath "${t#\$\{TMPDIR%/\}/}"; return $? ;;
    "\${TMPDIR:-/tmp}/"*)
      [ "$TMPDIR_TAINTED" = 0 ] || return 1
      is_safe_tmp_subpath "${t#\$\{TMPDIR:-/tmp\}/}"; return $? ;;
    "\${TMPDIR-/tmp}/"*)
      [ "$TMPDIR_TAINTED" = 0 ] || return 1
      is_safe_tmp_subpath "${t#\$\{TMPDIR-/tmp\}/}"; return $? ;;
    "\${TMPDIR:-/private/tmp}/"*)
      [ "$TMPDIR_TAINTED" = 0 ] || return 1
      is_safe_tmp_subpath "${t#\$\{TMPDIR:-/private/tmp\}/}"; return $? ;;
    "\${TMPDIR-/private/tmp}/"*)
      [ "$TMPDIR_TAINTED" = 0 ] || return 1
      is_safe_tmp_subpath "${t#\$\{TMPDIR-/private/tmp\}/}"; return $? ;;
  esac
  case "$t" in
    \$*)
      rest="${t#\$}"
      case "$rest" in
        \{*\}*)
          var="${rest#\{}"
          suf="${var#*\}}"
          var="${var%%\}*}"
          ;;
        *)
          var="${rest%%/*}"
          case "$rest" in */*) suf="/${rest#*/}" ;; *) suf="" ;; esac
          ;;
      esac
      case "$var" in
        *:\?*) var="${var%%:\?*}" ;;
        *\?*) var="${var%%\?*}" ;;
      esac
      is_trackable_var "$var" || return 1
      case "$SAFE_TMP_VARS" in *" $var "*) ;; *) return 1 ;; esac
      case "$suf" in
        ""|/) return 0 ;;
        /*) is_safe_tmp_subpath "${suf#/}"; return $? ;;
        *) return 1 ;;
      esac
      ;;
  esac
  return 1
}

# Build-artifact and tmp-root allowlist: regenerable dirs, literal subpaths under
# tmp roots, and variables assigned from mktemp/tmp in the same command. Shared by
# every delete verb (rm, find). Fail-closed: no path operand at all is not safe.
targets_all_safe() {
  local t have=0
  for t in "$@"; do
    case "$t" in
      -*) ;;
      *..*) return 1 ;;   # parent traversal is never safe (C-1)
      node_modules|node_modules/|node_modules/*|./node_modules|./node_modules/|./node_modules/*|\
      dist|dist/|dist/*|./dist|./dist/|./dist/*|\
      build|build/|build/*|./build|./build/|./build/*|\
      .next|.next/|.next/*|./.next|./.next/|./.next/*|\
      .nuxt|.nuxt/|.nuxt/*|.turbo|.turbo/|.turbo/*|.cache|.cache/|.cache/*|\
      target|target/|target/*|./target|./target/|./target/*|\
      coverage|coverage/|coverage/*|out|out/|out/*)
        have=1 ;;
      *)
        is_safe_tmp_target "$t" && have=1 || return 1 ;;
    esac
  done
  [ "$have" = 1 ]
}

check_wrapped() {
  local s="$1" depth="$2" sub NL=$'\n'
  s="${s//&&/$NL}"
  s="${s//\|\|/$NL}"
  s="${s//;/$NL}"
  s="${s//|/$NL}"
  s="${s// & /$NL}"
  s="${s//\$(/$NL}"
  s="${s//\`/$NL}"
  s="${s//)/$NL}"
  while IFS= read -r sub; do
    check_segment "$sub" "$depth"
  done <<< "$s"
}

check_segment() {
  local SEG="$1" DEPTH="${2:-0}"
  [ -n "${SEG// /}" ] || return 0
  # DELETE quote marks and backslashes (keep content) so a quoted or escaped ref ("main",
  # ma\in) still reaches the token scan while rule scoping (per-segment binary) keeps prose
  # harmless: a commit -m sentence never reaches the push rule because its segment's
  # subcommand is commit, not push. Marks go, never spans (review F1/F2: deleting spans
  # opened a quoted-ref bypass AND broke the quoted-allowlist-target case).
  # Parameter expansion, no subshell: this runs once per segment.
  local WORDS=${SEG//[\'\"\\]/}
  # shellcheck disable=SC2086
  set -- $WORDS
  [ $# -eq 0 ] && return 0

  # A tracked name that shows up as a bare word (for D in, read D, printf -v D, mapfile D, getopts x D)
  # or as NAME+= / NAME[i]= can be rebound: it stops counting as a safe tmp path.
  local _a_only=1 _a_lead=1 _a_var _a_val _t _shell_c
  if [ "$SAFE_TMP_VARS" != " " ]; then
    for _t in "$@"; do
      case "$_t" in
        *+=*|*\[*\]=*) safe_var_drop "${_t%%[+[]*}" ;;
        *=*|\$*) ;;
        *) safe_var_drop "$_t" ;;
      esac
    done
  fi
  # Track variables safely assigned in standalone assignment segments within this command.
  for _t in "$@"; do
    case "$_t" in
      *=*)
        _a_var="${_t%%=*}"
        _a_val="${_t#*=}"
        if [ "$_a_var" = "TMPDIR" ]; then
          case "$_a_val" in
            /tmp|/tmp/|/private/tmp|/private/tmp/|/var/folders/*|/private/var/folders/*) ;;
            *) TMPDIR_TAINTED=1 ;;
          esac
        fi
        case "$_a_var" in
          [A-Za-z_]*)
            case "$_a_var" in *[!A-Za-z0-9_]*) _a_only=0 ;; esac ;;
          *) _a_only=0 ;;
        esac
        _a_lead=0
        ;;
      export|local|readonly|declare|typeset)
        [ "$_a_lead" = 1 ] || _a_only=0
        _a_lead=0
        ;;
      -*)
        [ "$_a_lead" = 0 ] || _a_only=0
        ;;
      *)
        _a_only=0
        break
        ;;
    esac
  done
  if [ "$_a_only" = 1 ]; then
    for _t in "$@"; do
      case "$_t" in
        *=*)
          _a_var="${_t%%=*}"
          _a_val="${_t#*=}"
          if is_trackable_var "$_a_var" && { [ "$_a_val" = "__SAFE_MKTEMP__" ] && [ "$TMPDIR_TAINTED" = 0 ] || is_safe_tmp_target "$_a_val"; }; then
            safe_var_add "$_a_var"
          else
            safe_var_drop "$_a_var"
          fi
          ;;
      esac
    done
    return 0
  fi
  case "${1##*/}" in
    unset|read)
      shift
      for _t in "$@"; do
        case "$_t" in -*) continue ;; esac
        safe_var_drop "$_t"
      done
      return 0
      ;;
  esac

  # skip wrappers, env assignments, shell grammar, and redirections to find the real binary
  local W=""  # the last wrapper whose flags can take an operand
  while [ $# -gt 0 ]; do
    # assignments and redirections read the raw word; the rest read its basename (/usr/bin/git)
    case "$1" in
      *=*) safe_var_drop "${1%%=*}"; shift; continue ;;
      # N>&M duplicates carry no operand; a bare operator takes the next word
      *\>\&[0-9-]|*\<\&[0-9-]) shift; continue ;;
      \>*|\<*|\&\>*|[0-9]\>*|[0-9]\<*)
        case "$1" in *[!0-9\<\>\&\|]*) shift ;; *) shift; [ $# -gt 0 ] && shift ;; esac
        continue ;;
    esac
    case "${1##*/}" in
      sudo|doas|env|xargs|exec) W="${1##*/}"; shift ;;
      eval)
        W=""; shift
        if [ "$DEPTH" -lt 4 ] && [ $# -gt 0 ]; then
          check_wrapped "$*" $((DEPTH + 1))
        fi
        break
        ;;
      bash|sh|zsh)
        W=""; shift
        _shell_c=0
        while [ $# -gt 0 ]; do
          case "$1" in
            --) shift; break ;;
            -o|+o) shift; [ $# -gt 0 ] && shift ;;
            --*) shift ;;
            -*c*) _shell_c=1; shift ;;
            -*) shift ;;
            *) break ;;
          esac
        done
        if [ "$_shell_c" = 1 ] && [ "$DEPTH" -lt 4 ] && [ $# -gt 0 ]; then
          check_wrapped "$*" $((DEPTH + 1))
        fi
        break
        ;;
      command|nohup|time|builtin|noglob|nocorrect|repeat) W=""; shift ;;
      timeout|nice|stdbuf|ionice|caffeinate|chronic|unbuffer|watch) W=""; shift ;;
      # op run -- cmd, direnv exec DIR cmd, mise exec [tool@ver] -- cmd
      op) shift; case "${1:-}" in run) shift ;; esac ;;
      direnv) shift; case "${1:-}" in exec) shift; [ $# -gt 0 ] && shift ;; esac ;;
      mise) shift; case "${1:-}" in exec|x) shift; while [ $# -gt 0 ]; do case "$1" in *@*) shift ;; *) break ;; esac; done ;; esac ;;
      if|then|else|elif|while|until|do|'{'|'}'|'!'|always) shift ;;
      # coproc NAME { ... } and function NAME { ... }: the name is not the command
      coproc) shift; case "${2:-}" in '{'|if|while|until|for|select|'!') shift ;; esac ;;
      function) shift; [ $# -gt 0 ] && shift ;;
      # an operand flag of sudo, doas, env, xargs, or exec (sudo -u root, env -C dir,
      # xargs -I {}, xargs -d x); for any other wrapper (caffeinate -u, bash -u) it is a plain flag
      -u|-g|-U|-C|-D|-T|-I|-a|-d) shift; case "$W" in ?*) [ $# -gt 0 ] && shift ;; esac ;;
      # any other flag, and a duration or niceness operand (timeout 5m, nice -n 10);
      # bash -c / -lc lands here too
      -*|[0-9]|[0-9]*[0-9smhd.]) shift ;;
      *) break ;;
    esac
  done
  [ $# -eq 0 ] && return 0
  local BIN="${1##*/}"; shift

  case "$BIN" in
    rm)
      local HAS_R=0 HAS_F=0 t
      for t in "$@"; do
        case "$t" in
          --recursive) HAS_R=1 ;;
          --force) HAS_F=1 ;;
          --*) ;;
          -*[rR]*f*|-*f*[rR]*) HAS_R=1; HAS_F=1 ;;
          -*[rR]*) HAS_R=1 ;;
          -*f*) HAS_F=1 ;;
        esac
      done
      if [ "$HAS_R" = 1 ] && [ "$HAS_F" = 1 ]; then
        targets_all_safe "$@" || \
          block "rm-rf" "Destructive delete detected. Use 'trash' or 'mv' to a temp directory instead of rm -rf (build artifacts like node_modules/dist are allowlisted)."
      fi
      ;;
    find)
      # find carries its own delete verbs. The rm rule never sees them: this
      # segment's binary is find, not rm. 2026-07-08: an unguarded
      # `find ~/.cache/.bun -mindepth 1 -delete` wiped a bun global install.
      local HAS_DEL=0 HAS_EXEC=0 t
      for t in "$@"; do
        case "$t" in
          -delete) HAS_DEL=1 ;;
          -exec|-execdir|-ok|-okdir) HAS_EXEC=1 ;;
          rm|/bin/rm|/usr/bin/rm) if [ "$HAS_EXEC" = 1 ]; then HAS_DEL=1; fi ;;
        esac
      done
      if [ "$HAS_DEL" = 1 ]; then
        # find's path operands are the leading tokens, before the first primary.
        local PATHS=""
        for t in "$@"; do
          case "$t" in -*) break ;; *) PATHS="$PATHS $t" ;; esac
        done
        # shellcheck disable=SC2086
        targets_all_safe $PATHS || \
          block "find-delete" "Destructive delete detected (find -delete / -exec rm). Use 'trash' or 'mv' to a temp directory instead (build artifacts like node_modules/dist are allowlisted)."
      fi
      ;;
    git)
      # find the git subcommand (first non-flag arg, skipping -C <path>)
      local SUB="" SKIP_NEXT=0 t _t_nobrace _p
      for t in "$@"; do
        if [ "$SKIP_NEXT" = 1 ]; then SKIP_NEXT=0; continue; fi
        case "$t" in
          -C|-c|--git-dir|--work-tree|--namespace|--config-env|--super-prefix) SKIP_NEXT=1 ;;
          -*) ;;
          *) SUB="$t"; break ;;
        esac
      done
      case "$SUB" in
        push)
          for t in "$@"; do
            _t_nobrace="$t"
            for _p in '^{commit}' '^{tree}' '^{tag}' '^{blob}' '^{}'; do
              _t_nobrace="${_t_nobrace//"$_p"/}"
            done
            case "$t" in
              --force|-f*|-[!-]*f*) block "force-push" "Force push is dangerous. Use --force-with-lease if you must overwrite remote history." ;;
              --force-with-lease*|--force-if-includes) ;;
              +*) block "force-push" "Refspec force push (+ref) is --force without the lease. Use --force-with-lease." ;;
              refs/tags/*|*:refs/tags/*) ;;
              main|master|*:main|*:master|refs/heads/main|refs/heads/master|*:refs/heads/main|*:refs/heads/master)
                block "push-to-main" "Do not push directly to main/master. Create a feature branch and open a PR." ;;
              *)
                case "$_t_nobrace" in
                  --mirror|--all|*\**|*\{*) block "push-all" "--mirror, --all, or a glob or brace refspec can push main/master. Push one feature branch." ;;
                esac
                ;;
            esac
          done
          ;;
        reset)
          for t in "$@"; do
            [ "$t" = "--hard" ] && block "git-reset-hard" "'git reset --hard' discards uncommitted work. Use 'git stash' first, or 'git reset --keep'."
          done
          ;;
      esac
      ;;
    kubectl)
      local SUB="" SKIP_NEXT=0 t
      for t in "$@"; do
        if [ "$SKIP_NEXT" = 1 ]; then SKIP_NEXT=0; continue; fi
        case "$t" in
          -n|--namespace|--context|--cluster|--user|--kubeconfig|-s|--server|-l|--selector) SKIP_NEXT=1 ;;
          -*) ;;
          *) SUB="$t"; break ;;
        esac
      done
      [ "$SUB" = "delete" ] && block "kubectl-delete" "'kubectl delete' mutates a live cluster. Confirm the context and run it manually."
      ;;
    psql|mysql|sqlite3)
      # the SQL often arrives as a heredoc body, so read the whole command
      printf '%s' "$CMD" | grep -qiE '\bDROP[ \t]+TABLE\b' && block "drop-table" "DROP TABLE is destructive. Run it manually after a backup, or use a reversible migration."
      ;;
  esac
}

while IFS= read -r SEG; do
  check_segment "$SEG" 0
done <<< "$SEGMENTS"

exit 0
