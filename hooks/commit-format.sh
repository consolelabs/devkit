#!/usr/bin/env bash
# commit-format.sh -- PreToolUse hook that blocks git commit subjects lacking a Conventional Commits type, over 72 chars, or carrying spec markers.
# commit-format.sh, PreToolUse hook, matcher: Bash
# Lints the git commit SUBJECT (first -m line only): Conventional Commits type,
# <=72 chars, and no spec/ticket/phase markers in the subject. Subsequent -m
# body args and -F bodies are ignored, so a long body never trips the length
# check. Editor commits, --no-edit, and merge/fixup/squash/revert subjects pass
# through (no subject to lint, or tool-generated).
# Source: GSD gsd-validate-commit.sh (adapted to bash+jq). Exit 2 = block.

set -uo pipefail
# Hook logs live under the ledger root (lib/telemetry/hook-log-dir.sh); the fallback keeps a hook running without lib/.
[ -f "${BASH_SOURCE[0]%/*}/../lib/telemetry/hook-log-dir.sh" ] && . "${BASH_SOURCE[0]%/*}/../lib/telemetry/hook-log-dir.sh" 2>/dev/null || kit_hook_log_dir() { printf '%s' "${KIT_LEDGER_DIR:-${DEVKIT_LOG_DIR:-${DWARVES_KIT_LOG_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/devkit/logs}}}/hooks"; }
INPUT=$(cat 2>/dev/null) || exit 0
command -v jq >/dev/null 2>&1 || exit 0
CMD=$(printf '%s' "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null) || exit 0
[ -z "$CMD" ] && exit 0

# Only git commits (fast zero-fork check before spawning awk/policy).
case "$CMD" in
  *git*commit*) ;;
  *) exit 0 ;;
esac

# Parse the command with full quote/heredoc awareness, split into segments, and extract
# the first -m / --message line ONLY from real `git commit` segments (never git
# commit-tree, heredoc bodies, or unrelated commands' -m flags).
SQ="'"
SUBJECTS=$(printf '%s\n' "$CMD" | awk -v sq="$SQ" '
  function top() { return d ? st[d] : "" }
  function emit_seg() {
    if (seg != "") { nseg++; segs[nseg] = seg }
    seg = ""
  }
  function sub_open(kind) { st[++d] = kind; sv[d] = seg; seg = ""; ws = 1 }
  # A substitution is opaque ("\003"), except the standard agent commit: -m "$(cat <<'EOF' ... EOF)". Its
  # first non-blank body line (the heredoc is opened by a bare cat) is the subject git will use, so it rides
  # along after the marker and is linted.
  function sub_close(   rep) {
    emit_seg(); rep = "\003"
    if (hf_ok) rep = "\003" hfirst
    hf_ok = 0
    seg = sv[d] rep; d--; ws = 0
  }
  function arith(kind, at, second) {
    if ((ln, at) in rw) return 0
    st[++d] = "A"; ak[d] = kind; ap[d] = 0; aw[d] = at; ao[d] = second; as[d] = length(seg); al[d] = ln; an[d] = nh
    return 1
  }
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
  function proc(line,   i, n, c, nx, t, k, w, pc, strip) {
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
            rw[ln, aw[d]] = 1; nh = an[d]
            seg = substr(seg, 1, as[d]); st[d] = ak[d]
            if (ak[d] == "$") { sv[d] = seg; seg = "" } else emit_seg()
            ws = 1; i = ao[d] - 1; continue
          } else { st[d] = ak[d]; emit_seg(); ws = 1; continue }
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
      if (c == "#" && ws) break
      if (c == " " || c == "\t" || c == "<" || c == ">") {
        if (c == "<" && nx == "<" && substr(line, i + 2, 1) != "<" && (i == 1 || substr(line, i - 1, 1) != "<")) {
          strip = (substr(line, i + 2, 1) == "-") ? 1 : 0
          k = strip ? 3 : 2
          w = hdword(substr(line, i + k))
          if (w != "" && !replay) { hm[++nh] = w; hst[nh] = strip; hdsub[nh] = (t == "$" && seg ~ /^[ \t]*cat[ \t]*$/) ? 1 : 0 }
          i += k + wl - 1; ws = 0; continue
        }
        seg = seg c; ws = 1; continue
      }
      if (c == sq || c == "\"") { st[++d] = c; seg = seg c; ws = 0; continue }
      if (c == "$" && nx == sq) { st[++d] = "E"; seg = seg c nx; i++; ws = 0; continue }
      if (c == "$" && substr(line, i, 3) == "$((" && arith("$", i, i + 2)) { i += 2; ws = 0; continue }
      if (c == "(" && nx == "(" && seg ~ /^[ \t]*(((if|then|elif|else|while|until|do|time|-p|for|!|\{|coproc([ \t]+[A-Za-z_][A-Za-z0-9_]*)?)[ \t]*)*)$/ && arith("(", i, i + 1)) {
        i++; continue
      }
      if (c == "$" && nx == "(") { sub_open("$"); i++; continue }
      if (c == "`") { if (t == "`") sub_close(); else sub_open("`"); continue }
      if (c == ")") { if (t == "$") sub_close(); else { if (t == "(") d--; ws = 1; emit_seg() } continue }
      if (c == "(") { st[++d] = "("; emit_seg(); ws = 1; continue }
      if (c == ";" || c == "|" || c == "&") { emit_seg(); ws = 1; continue }
      seg = seg c; ws = 0
    }
    if (cont) return
    t = top()
    if (t == sq || t == "\"" || t == "E") seg = seg "\001"
    else { emit_seg(); if (nh) { inhd = 1; hi = 1; nb = 0 } }
  }
  function tokenize(s, toks, tsub,   i, n, c, nx, q, cur, in_tok, has_sub, nt) {
    nt = 0; cur = ""; q = ""; in_tok = 0; has_sub = 0; n = length(s)
    for (i = 1; i <= n; i++) {
      c = substr(s, i, 1); nx = (i < n) ? substr(s, i + 1, 1) : ""
      if (q == sq) {
        if (c == sq) { q = ""; continue }
        cur = cur c; continue
      }
      if (q == "E") {
        if (c == "\\") { if (i < n) { cur = cur nx; i++ } continue }
        if (c == sq) { q = ""; continue }
        cur = cur c; continue
      }
      if (q == "\"") {
        if (c == "\"") { q = ""; continue }
        if (c == "\\" && i < n && index("\"\\$`", nx) > 0) { cur = cur nx; i++; continue }
        if (c == "\003") { has_sub = 1; cur = cur c; continue }
        cur = cur c; continue
      }
      if (c == " " || c == "\t") {
        if (in_tok) { nt++; toks[nt] = cur; tsub[nt] = has_sub; cur = ""; in_tok = 0; has_sub = 0 }
        continue
      }
      in_tok = 1
      if (c == sq) { q = sq; continue }
      if (c == "\"") { q = "\""; continue }
      if (c == "$" && nx == sq) { q = "E"; i++; continue }
      if (c == "\\") { if (i < n) { cur = cur nx; i++ } continue }
      if (c == "\003") { has_sub = 1; cur = cur c; continue }
      cur = cur c
    }
    if (in_tok) { nt++; toks[nt] = cur; tsub[nt] = has_sub }
    return nt
  }
  function base(p) { sub(/^.*\//, "", p); return p }
  function handle_seg(s,   nt, toks, tsub, i, w, b, bin, subcmd, subj, val, has_sub, mpos, after) {
    delete toks; delete tsub
    nt = tokenize(s, toks, tsub)
    if (nt == 0) return
    w = ""
    i = 1
    while (i <= nt) {
      b = base(toks[i])
      if (toks[i] ~ /^[A-Za-z_][A-Za-z0-9_]*=/) { i++; continue }
      if (toks[i] ~ /^[0-9]*([><]&[0-9-]+)$/) { i++; continue }
      if (toks[i] ~ /^([0-9]*[><]|&>)/) {
        if (toks[i] ~ /^[0-9]*[><]+$/ || toks[i] == "&>") { i += 2; continue }
        i++; continue
      }
      if (b ~ /^(sudo|doas|env|xargs|exec)$/) { w = b; i++; continue }
      if (b ~ /^(command|nohup|time|builtin|noglob|nocorrect|repeat|timeout|nice|stdbuf|ionice|caffeinate)$/) { w = ""; i++; continue }
      if (b ~ /^(if|then|else|elif|while|until|do|\{|\}|!|always)$/) { i++; continue }
      if (b ~ /^(-u|-g|-U|-C|-D|-T|-I|-a|-d|-n)$/) {
        i++
        if (w != "" || b == "-n") i++
        continue
      }
      if (toks[i] ~ /^(-|[0-9]+$|[0-9]+[smhd.]$)/) { i++; continue }
      break
    }
    if (i > nt) return
    bin = base(toks[i]); i++
    if (bin != "git") return
    subcmd = ""
    while (i <= nt) {
      if (toks[i] ~ /^(-C|-c|--git-dir|--work-tree|--namespace|--config-env|--super-prefix)$/) { i += 2; continue }
      if (toks[i] ~ /^-/) { i++; continue }
      subcmd = toks[i]; i++; break
    }
    if (subcmd != "commit") return
    while (i <= nt) {
      if (toks[i] == "--") break
      if (toks[i] ~ /^--message=/) {
        val = substr(toks[i], 11); has_sub = tsub[i]
        if (!has_sub || val !~ /^\003+$/) {
          gsub(/\003/, "", val); gsub(/\r/, "", val); sub(/\001.*/, "", val)
          if (val != "") print val
        }
        return
      }
      if (toks[i] == "--message") {
        if (i + 1 <= nt) {
          val = toks[i + 1]; has_sub = tsub[i + 1]
          if (!has_sub || val !~ /^\003+$/) {
            gsub(/\003/, "", val); gsub(/\r/, "", val); sub(/\001.*/, "", val)
            if (val != "") print val
          }
        }
        return
      }
      if (toks[i] ~ /^(-F|--file|-C|--reuse-message|-c|--reedit-message|-t|--template|--author|--date|--cleanup|--fixup|--squash|-o|--only|--pathspec-from-file)$/) {
        i += 2; continue
      }
      if (substr(toks[i], 1, 2) != "--" && toks[i] ~ /^-[A-Za-z]*m/) {
        mpos = index(toks[i], "m")
        after = substr(toks[i], mpos + 1)
        if (after != "") {
          val = after; has_sub = tsub[i]
        } else if (i + 1 <= nt) {
          val = toks[i + 1]; has_sub = tsub[i + 1]
        } else {
          return
        }
        if (!has_sub || val !~ /^\003+$/) {
          gsub(/\003/, "", val); gsub(/\r/, "", val); sub(/\001.*/, "", val)
          if (val != "") print val
        }
        return
      }
      i++
    }
  }
  {
    if (inhd) {
      buf[++nb] = $0
      t = $0
      if (hst[hi]) sub(/^[ \t]+/, "", t)
      if (t == hm[hi]) {
        if (hi == 1 && hdsub[1]) {
          hfirst = ""
          for (hk = 1; hk < nb; hk++) { hx = buf[hk]; sub(/^[ \t]+/, "", hx); if (hx != "") { hfirst = hx; break } }
          gsub(/"/, "\047", hfirst); gsub(/\\/, "/", hfirst); gsub(/[\001-\003]/, "", hfirst)
          hf_ok = 1
        }
        if (++hi > nh) { inhd = 0; nh = 0 }
      }
      next
    }
    proc($0)
  }
  END {
    if (inhd) { replay = 1; nh = 0; for (k = 1; k <= nb; k++) proc(buf[k]) }
    emit_seg()
    for (k = 1; k <= nseg; k++) handle_seg(segs[k])
  }')
[ -z "$SUBJECTS" ] && exit 0

# Off by config? `[gate] commit_format = false` in the project's gate config (or the operator
# overlay), resolved by lib/gate/gate-policy.sh; this hook reads no config itself.
# Only exit 1 from the reader means off; a broken reader means on.
kit_home="$HOME/.claude/devkit"; [ -d "$kit_home/lib" ] || kit_home="$HOME/.claude/dwarves-kit"   # the old root until install.sh fills devkit
POLICY="${CLAUDE_PLUGIN_ROOT:-$kit_home}/lib/gate/gate-policy.sh"
if [ -f "$POLICY" ]; then
  PRC=0; bash "$POLICY" enabled commit_format "$(git rev-parse --show-toplevel 2>/dev/null || pwd)" || PRC=$?
  if [ "$PRC" -eq 1 ]; then
    LOG_DIR="$(kit_hook_log_dir)"
    mkdir -p "$LOG_DIR" 2>/dev/null || true
    printf '%s | OFF-BY-CONFIG | commit_format | %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(pwd)" >> "$LOG_DIR/commit-format.log" 2>/dev/null || true
    exit 0
  fi
fi

block() {  # $1 = why
  local LOG_DIR; LOG_DIR="$(kit_hook_log_dir)"
  mkdir -p "$LOG_DIR" 2>/dev/null && printf '%s | BLOCKED | %s | %s\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "subject omitted" \
    >> "$LOG_DIR/commit-format.log" 2>/dev/null || true
  jq -cn --arg r "Commit blocked: $1 Write the first line as 'type: short summary' (for example 'fix: handle empty input'), under 72 characters, with no ticket or step numbers; put those in the body (Conventional Commits, SPEC-/TASK- markers)." \
    '{decision:"block",reason:$r}'
  exit 2
}

while IFS= read -r SUBJ; do
  [ -z "$SUBJ" ] && continue

  # Tool-generated subjects pass through.
  case "$SUBJ" in
    "Merge "*|"fixup! "*|"squash! "*|"Revert "*) continue ;;
  esac

  # 1. Length
  [ "${#SUBJ}" -le 72 ] || block "subject is ${#SUBJ} chars (max 72)."

  # 2. No spec / ticket / phase markers
  grep -qiE '(SPEC-[0-9]|TASK-[0-9]|TICKET-[0-9]|\bp[0-9]\b|phase-[0-9])' <<< "$SUBJ" && block "subject carries a spec/ticket/phase marker."

  # 3. Conventional Commits type
  grep -qE '^(feat|fix|docs|refactor|test|chore|build|ci|perf|style|revert)(\([^)]+\))?!?: .+' <<< "$SUBJ" || block "subject is not a Conventional Commit (type(scope): summary)."
done <<< "$SUBJECTS"

exit 0
