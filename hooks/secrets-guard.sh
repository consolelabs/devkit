#!/usr/bin/env bash
# secrets-guard.sh -- PreToolUse hook that blocks the agent from reading secret files, with the path canonicalized first.
# secrets-guard.sh, PreToolUse hook, matcher: Read|Edit|Bash
# Blocks the agent from READING secret files. safety-gate covers write/exec
# destruction; this covers the read side. The path is canonicalized first
# (~, $HOME, and ../ spellings of the same file all normalize to one absolute
# path) so the denylist cannot be bypassed by an alternate spelling.
# Fail-closed on a confirmed secret match or when jq is missing or unusable on
# PATH; fail-open (exit 0) on unparseable input so a parse error never bricks the
# session. Logs the tool and block class, never the attempted path or file contents.
#
# Scope is honest: the Read/Edit deny below (plus the settings.json
# permissions.deny block) is the primary, reliable layer. The Bash-command
# check is best-effort defense-in-depth against accidental/naive reads; a
# determined bypass (obfuscated reader, python -c, base64) is out of scope.
#
# Source: Trail of Bits claude-code-config deny-list + claudekit file-guard.
# Exit 2 = block.

set -uo pipefail
# Hook logs live under the ledger root (lib/telemetry/hook-log-dir.sh); the fallback keeps a hook running without lib/.
[ -f "${BASH_SOURCE[0]%/*}/../lib/telemetry/hook-log-dir.sh" ] && . "${BASH_SOURCE[0]%/*}/../lib/telemetry/hook-log-dir.sh" 2>/dev/null || kit_hook_log_dir() { printf '%s' "${KIT_LEDGER_DIR:-${DEVKIT_LOG_DIR:-${DWARVES_KIT_LOG_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/devkit/logs}}}/hooks"; }

log_block() {  # $1=tool  $2=block class (never user-controlled text)
  local LOG_DIR ts="unknown"
  LOG_DIR="$(kit_hook_log_dir 2>/dev/null)" || return 0
  command -v mkdir >/dev/null 2>&1 || return 0
  mkdir -p "$LOG_DIR" 2>/dev/null || return 0
  if command -v date >/dev/null 2>&1; then
    ts="$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || printf 'unknown')"
  fi
  printf '%s | BLOCKED | %s | %s\n' \
    "$ts" "$1" "$2" \
    >> "$LOG_DIR/secrets-guard.log" 2>/dev/null || true
}

if ! jq -n true </dev/null >/dev/null 2>&1; then
  log_block "PreToolUse" "jq missing"
  printf '%s\n' '{"decision":"block","reason":"secrets-guard: jq is missing or unusable, so tool input cannot be inspected. Blocked (fail-closed). Install or fix jq outside the agent and ensure a working jq binary is on PATH."}'
  printf '%s\n' 'secrets-guard: jq is missing or unusable, so tool input cannot be inspected. Blocked (fail-closed). Install or fix jq outside the agent and ensure a working jq binary is on PATH.' >&2
  exit 2
fi

INPUT=$(cat 2>/dev/null) || exit 0

TOOL=$(printf '%s' "$INPUT" | jq -r '.tool_name // empty' 2>/dev/null) || exit 0
[ -z "$TOOL" ] && exit 0

# --- Secret path globs (edit here to extend). ALLOW wins over SECRET. ---
ALLOW_GLOBS=( '*/.env.example' '*/.env.sample' '*/.env.template' )
SECRET_GLOBS=(
  '*/.env' '*/.env.local' '*/.env.*.local' '*/.env.production' '*/.env.development'
  "$HOME/.ssh/"'*' '*/.ssh/id_'* '*/id_rsa' '*/id_ed25519' '*/id_ecdsa' '*/id_dsa'
  "$HOME/.aws/"'*' "$HOME/.gnupg/"'*' "$HOME/.config/gh/"'*'
  "$HOME/.git-credentials" "$HOME/.docker/config.json"
  "$HOME/.kube/config" "$HOME/.npmrc"
  "$HOME/.cloudflared/"'*' "$HOME/.config/cloudflared/"'*'
  "$HOME/.codex/auth.json" "$HOME/.codex/.codex-global-state.json" "$HOME/.codex/.codex-global-state.json.bak"
  '*.pem' '*.p12' '*.pfx'
  "$HOME/Library/Keychains/"'*'
)

# Portable path canonicalizer (realpath -m is not macOS-portable): expand a
# leading ~ / $HOME, make absolute, and resolve . and .. segments in bash.
normpath() {
  local p="$1" seg; local -a out=()
  # shellcheck disable=SC2088
  case "$p" in
    '~')   p="$HOME" ;;
    '~/'*) p="$HOME/${p#\~/}" ;;
  esac
  p="${p//\$HOME/$HOME}"
  p="${p//\$\{HOME\}/$HOME}"
  case "$p" in /*) ;; *) p="$PWD/$p" ;; esac
  local IFS=/
  for seg in $p; do
    case "$seg" in
      ''|.) ;;
      ..) [ "${#out[@]}" -gt 0 ] && unset 'out[$(( ${#out[@]} - 1 ))]' ;;
      *) out+=("$seg") ;;
    esac
  done
  printf '/%s' "${out[@]}"
}

is_secret() {  # $1 = raw path; returns 0 if secret
  local p r g
  p=$(normpath "$1")
  # Resolve symlinks + .. when the path exists, and match BOTH the lexical and
  # resolved forms, so a symlink with an innocuous name pointing at a secret is
  # still caught (H-1). Dangling/nonexistent paths fall back to the lexical form.
  if [ -e "$p" ] && command -v realpath >/dev/null 2>&1; then
    r=$(realpath "$p" 2>/dev/null || printf '%s' "$p")
  else
    r="$p"
  fi
  # ALLOW applies to the resolved path only: a lexical .env.example name must
  # not exempt a symlink whose target is a secret.
  # shellcheck disable=SC2053
  for g in "${ALLOW_GLOBS[@]}";  do [[ "$r" == $g ]] && return 1; done
  # shellcheck disable=SC2053
  for g in "${SECRET_GLOBS[@]}"; do [[ "$p" == $g || "$r" == $g ]] && return 0; done
  return 1
}

# True when the file or a directory on its path is a symlink. The home and
# working directories and their parents are trusted, as macOS links /var.
linked() {
  local p="" seg IFS=/
  for seg in ${1#/}; do
    p="$p/$seg"
    case "$HOME/" in "$p/"*) continue ;; esac
    case "$PWD/" in "$p/"*) continue ;; esac
    [ -L "$p" ] && return 0
  done
  return 1
}

# Adapt the key operand scanner to return the text both Devkit checks need.
# Never evaluate words. Every occurrence has its own role, including in a
# nested command. Unrecognized syntax stays visible to the existing checks.
ssh_guard_view() {
  case "$1" in
    *".ssh"*|*id_*|*.pem*|*.key*) ;;
    *) printf '%s' "$1"; return ;;
  esac
  local rows line candidate multi=0
  case "$1" in *$'\n'*) multi=1 ;; esac
  rows=$(printf '%s\n' "$1" | awk -v multi="$multi" '
    function literal(s) {
      return s ~ /^(~\/|\$HOME\/|\$\{HOME\}\/)?[[:alnum:]_.+\/ -]+$/ &&
        s !~ /(^|\/)\.\.(\/|$)|(^|\/)\.(aws|gnupg|cloudflared|codex|config\/(cloudflared|gh))\/|Library\/Keychains\//
    }
    function identity(s) {
      if (!literal(s) || s ~ /(^|\/)\.ssh\/($|\.($|\/)|.*\/)/) return 0
      return s ~ /(^|\/)(\.ssh\/[^\/]+|id_(rsa|ed25519|ecdsa|dsa)(_sk)?)$|\.(pem|key)$/
    }
    function public_path(s) {
      return literal(s) && s ~ /(^|\/)(\.ssh\/(config|[^\/]+\.pub)|id_(rsa|ed25519|ecdsa|dsa)(_sk)?\.pub)$/
    }
    # Track quotes from the state q; "$" is an ANSI-C quote, where a
    # backslash escapes a quote. Return the quote still open. Set STOP to
    # a comment, with stop set to the first unquoted ; | & < > ) or
    # backtick, or past the end.
    function walk(s,q,stop,    i,c) {
      for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1)
        if (q == "\047") { if (c == q) q = ""; continue }
        if (q == "$") { if (c == "\\") i++; else if (c == "\047") q = ""; continue }
        if (c == "\\") { i++; continue }
        if (q) { if (c == q) q = ""; continue }
        if (c == "$" && substr(s, i + 1, 1) == "\047") { q = "$"; i++ }
        else if (c == "\047" || c == "\"") q = c
        else if (c == "#" && (i == 1 || substr(s, i - 1, 1) ~ /[[:space:];|&()]/)) break
        else if (stop && c ~ /[;|&<>)\140]/) break
      }
      STOP = i
      return q
    }
    # True for a one-line simple command: its unquoted text holds no
    # separator, subshell, substitution, expansion, pipe, redirection,
    # comment, escape or open quote.
    function simple(s) {
      if (multi) return 0
      gsub(/\047[^\047]*\047|"([^"\\]|\\.)*"/, "", s)
      return s !~ /[()<>|;&$\140#\\\047"]/
    }
    # SSH joins its remaining arguments into a remote command. Inside double
    # quotes, a backslash only escapes a quote, backslash, dollar or backtick.
    function remote(s,    i,c,q,out) {
      for (i = 1; i <= length(s); i++) {
        c = substr(s, i, 1)
        if (c == "\\" && i < length(s) && (!q || (q == "\"" && substr(s, i + 1, 1) ~ /["\\$\140]/))) c = substr(s, ++i, 1)
        else if (q && c == q) { q = ""; continue }
        else if (!q && (c == "\047" || c == "\"")) { q = c; continue }
        out = out c
      }
      return out
    }
    # Literal text is dropped only where inert is set: never in a remote
    # command, whose quotes this scanner has already removed once.
    function scan(text,depth,inert,    raw,w,ww,verb,out,arg,flags,val,q,path,recursive,port,pre,pattern,none) {
      if (depth > 8) return text
      while (match(text, /([^[:space:]\047"<>;|&()\140]|"([^"\\]|\\.)*"|\047[^\047]*\047)+|<+|>+|[;|&]+|[()\140]/)) {
        pre = substr(text,1,RSTART-1)
        raw = substr(text,RSTART,RLENGTH)
        text = substr(text,RSTART+RLENGTH)
        out = out pre
        w = raw
        gsub(/[\047"]/, "", w)
        # A relative path after any directory change can name another file.
        ww = w
        gsub(/\\/, "", ww)
        gsub(/\$/, "", ww)
        if (ww ~ /^(cd|pushd|popd)$/) moved = 1
        if (raw ~ /^[;|&()<>\140]/) {
          verb = arg = ""
          out = out raw
          continue
        }
        if (!verb) {
          out = out raw
          if (w ~ /^[A-Za-z_][A-Za-z0-9_]*=/) continue
          verb = w
          sub(/^\/usr\/bin\//, "", verb)
          flags = verb == "ssh" ? "46qvTn" : "46qvrp"
          port = verb == "ssh" ? "p" : "P"
          recursive = pattern = 0
          continue
        }
        # Only literal data in a simple print command can be ignored. Keep
        # active substitutions visible.
        q = substr(raw,1,1)
        if (inert && PLAIN && verb ~ /^(echo|printf)$/ && (q == "\047" || q == "\"") && substr(raw,length(raw)) == q) {
          if (q == "\047" && raw ~ /^\047[^\047]*\047$/) continue
          if (raw ~ /^"[^"$\140]*"$/) continue
          if (raw ~ /^"[^"$\140]*\$\([^()]*\)[^"$\140]*"$/) {
            sub(/^[^$]*\$\(/, "", raw)
            sub(/\)[^)]*$/, "", raw)
            out = out " $(" scan(raw,depth+1,0) ") "
            continue
          }
        }
        # The first operand of a search or JSON tool is a pattern, which is
        # data, when only flags that take no value in that tool come before
        # it. Later operands are inputs. Only a jq path filter is dropped:
        # other jq expressions can print their own text.
        if (verb ~ /^(jq|grep|egrep|fgrep|rg)$/) {
          none = verb == "jq" ? "acCejMnrRsS" : (verb == "rg" ? "cFHiLlNnoqSsuvwx" : "cEFHhiLlnoqRrsvwx")
          if (w ~ /^-/ && w !~ ("^-[" none "]+$")) pattern = 1
          else if (w !~ /^-/ && !pattern) {
            pattern = 1
            if (inert && verb == "jq" && raw ~ /^(\047\.[][A-Za-z0-9_.]*\047|"\.[][A-Za-z0-9_.]*")$/) continue
            if (inert && verb != "jq" && raw ~ /^(\047[^\047\/"]*\047|"[^"$\140\/\\]*")$/) continue
          }
        }
        if (verb == "ssh" || verb == "scp") {
          if (verb == "scp" && !arg && w ~ /^-[46qvp]*[rR]/) recursive = 1
          if (arg || w ~ ("^-[" flags "]*[io]")) {
            val = w
            if (!arg) {
              sub("^-[" flags "]*", "", val)
              arg = substr(val,1,1)
              val = substr(val,2)
              if (!length(val)) { out = out raw; continue }
            }
            if (arg == "o" && val ~ /^ControlPath[= ]/) {
              sub(/^ControlPath[= ]/, "", val)
              if (val ~ /(^|\/)\.ssh\/[^\/]+$/ && val !~ /[;$\140<>|&]|\.\./) raw = "SOCKET"
            } else if (arg == "i" || val ~ /^IdentityFile[= ]/) {
              if (arg == "o") sub(/^IdentityFile[= ]/, "", val)
              if (arg != "port" && identity(val) && text !~ /^[<>()\140]/) raw = "IDENTITY"
            }
            arg = ""
            out = out raw
            continue
          }
          if (w ~ ("^-[" flags "]+$") || w ~ ("^-" port "[0-9]+$")) { out = out raw; continue }
          if (w == "-" port) { arg = "port"; out = out raw; continue }
          # The ssh arguments end at the first unquoted ; | & < > ) or
          # backtick. The rest is local and keeps its quotes. Neither part
          # drops literals.
          if (verb == "ssh" && w !~ /^-/) {
            walk(text, "", 1)
            return out raw " " scan(remote(substr(text,1,STOP-1)),depth+1,0) scan(substr(text,STOP),depth,0)
          }
          verb = verb == "scp" ? "payload" : "unknown"
        }
        # A recursive or target directory option, or one not known to be
        # safe, can make the last operand a source.
        if (verb == "cp" && w ~ /^-/ && w !~ /^-[fHilLnpPsuvx]+$/) recursive = 1
        path = w
        if (verb == "payload") sub(/^[[:alnum:]_.@-]+:/,"",path)
        if (public_path(path) && (!moved || path ~ /^(\/|~|\$HOME|\$\{HOME\})/) && (path ~ /\.pub$/ || (verb == "cp" && path ~ /\/config$/))) {
          print "P:" path
          raw = "PUBLIC"
        }
        if ((verb == "payload" || verb == "cp") && !recursive && path ~ /(^|\/)\.ssh\/?$/ && text ~ /^[[:space:]]*($|[;|&])/) raw = "DIRECTORY"
        out = out raw
      }
      return out text
    }
    # A quoted document is literal data only when cat writes it to a file,
    # or when it is a commit message in the exact -m "$(cat <<EOF" shape,
    # and the command holds nothing else: every other line is blank, a
    # comment or the closing )" of the commit form. Any other line could run
    # the document, and so could a commit after a file document, through a
    # hook it wrote. That is known only at the end, so bodies are held.
    delimiter {
      t = $0
      if (dstrip) sub(/^\t+/, "", t)
      if (t == delimiter) { delimiter = ""; dstrip = 0 }
      body = body "C:" $0 "\n"
      next
    }
    {
      $0 = pending $0
      pending = ""
      # An odd trailing backslash outside single and ANSI-C quotes and
      # comments joins the next line.
      if ($0 ~ /(^|[^\\])(\\\\)*\\$/ && (wq = walk($0, open, 0)) != "\047" && wq != "$" && STOP > length($0)) {
        pending = substr($0, 1, length($0) - 1)
        next
      }
      start = open
      # A document marker inside an open quote is quoted text.
      if (start == "" && ($0 ~ /^[[:blank:]]*cat[[:blank:]]*<<-?[[:blank:]]*(\047[A-Za-z_][A-Za-z0-9_]*\047|"[A-Za-z_][A-Za-z0-9_]*")[[:blank:]]*>>?[[:blank:]]*[a-zA-Z0-9_.\/-]+[[:blank:]]*$/ ||
          $0 ~ /^[[:blank:]]*cat[[:blank:]]*>>?[[:blank:]]*[a-zA-Z0-9_.\/-]+[[:blank:]]*<<-?[[:blank:]]*(\047[A-Za-z_][A-Za-z0-9_]*\047|"[A-Za-z_][A-Za-z0-9_]*")[[:blank:]]*$/ ||
          $0 ~ /^[[:blank:]]*git[[:blank:]]+commit([[:blank:]]+-[A-Za-z-]+)*[[:blank:]]+-m[[:blank:]]+"\$\(cat[[:blank:]]*<<-?[[:blank:]]*(\047[A-Za-z_][A-Za-z0-9_]*\047|"[A-Za-z_][A-Za-z0-9_]*")[[:blank:]]*$/)) {
        if ($0 ~ /^[[:blank:]]*git/) commits = 1; else files = 1
        dstrip = ($0 ~ /<<-/) ? 1 : 0
        delimiter = $0
        sub(/^.*<<-?[[:blank:]]*["\047]/,"",delimiter)
        sub(/["\047].*$/,"",delimiter)
      } else if ($0 !~ /^[[:blank:]]*\)"[[:blank:]]*$/ && (start != "" || $0 !~ /^[[:blank:]]*(#.*)?$/)) other = 1
      open = walk($0, open, 0)
      PLAIN = simple($0)
      # A line that starts inside a quote continues a word: keep it whole.
      print "C:" (start == "" ? scan($0,0,1) : $0)
    }
    END {
      PLAIN = simple(pending)
      if (pending != "") print "C:" (open == "" ? scan(pending,0,1) : pending)
      if (other || pending != "" || (files && commits)) printf "%s", body
      if (delimiter) exit 2
    }
  ') || return 1
  # A public-looking path must never pass through a link to a private file.
  while IFS= read -r line; do
    case "$line" in
      P:*) candidate=$(normpath "${line#P:}") || return 1
           ! linked "$candidate" || return 1 ;;
      C:*) printf '%s\n' "${line#C:}" ;;
      *) return 1 ;;
    esac
  done <<<"$rows"
}

case "$TOOL" in
  Read|Edit)
    FP=$(printf '%s' "$INPUT" | jq -r '.tool_input.file_path // .tool_input.path // empty' 2>/dev/null) || exit 0
    [ -z "$FP" ] && exit 0
    if is_secret "$FP"; then
      log_block "$TOOL" "secret-file path"
      jq -cn --arg t "$TOOL" \
        '{decision:"block",reason:("secrets-guard: "+$t+" targets a secret file. Reading credentials or keys is blocked. If this file is not a secret, rename it or add it to ALLOW_GLOBS in hooks/secrets-guard.sh.")}'
      exit 2
    fi
    ;;
  Bash)
    CMD=$(printf '%s' "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null) || exit 0
    [ -z "$CMD" ] && exit 0
    if ! CMD=$(ssh_guard_view "$CMD"); then
      log_block "Bash" "identity check failed"
      jq -cn '{decision:"block",reason:"secrets-guard: could not inspect the command."}'
      exit 2
    fi
    # Fast path (no forks) when the command contains no secret token substring.
    _check_bash=1
    case "$CMD" in
      *.ssh*|*id_*|*.aws/*|*.config/gh/*|*.config/cloudflared/*|*.cloudflared/*|*.gnupg/*|*.git-credentials*|*.pem*|*.key*|*.p12*|*.kube/config*|*.npmrc*|*.codex/auth.json*|*.env*) ;;
      *) _check_bash=0 ;;
    esac
    # Check per pipeline segment: reader + secret path in the same segment, or
    # input redirect < (not <<, <<<, <&, <() targeting a secret path or .env.
    # .key/.pem/.p12 count only as filename tokens (preceded by [[:alnum:]_/-]).
    if [ "$_check_bash" = 1 ] && printf '%s\n' "$CMD" | awk '
      function has_reader(seg) {
        if (seg ~ /(^|[^[:alnum:]_])(cat|less|more|head|tail|xxd|strings|od|tac|nl|base64|bat|hexdump|rtk[ \t]+read|cp|scp|ssh-keygen)([^[:alnum:]_]|$)/) return 1
        if (seg ~ /(^|[^[:alnum:]_.\/-])(\/usr\/bin\/)?ssh[ \t]/) return 1
        return 0
      }
      function is_secret_token(s) {
        return (s ~ /(\.ssh([^[:alnum:]_]|$)|id_(rsa|ed25519|ecdsa|dsa)|\.aws\/|\.config\/(gh|cloudflared)\/|\.cloudflared\/|\.gnupg\/|\.git-credentials|[[:alnum:]_\/-]\.(pem|key|p12)([^[:alnum:]_]|$)|\.kube\/config|\.npmrc|\.codex\/auth\.json)/)
      }
      function is_secret_redir_target(s) {
        if (s == "") return 0
        if (is_secret_token(s)) return 1
        if (s ~ /(^|\/)\.env(\.(local|production|development)|\.[^\/]+\.local)?$/ && s !~ /(^|\/)\.env\.(example|sample|template)$/) return 1
        return 0
      }
      function has_secret_redir(seg,   i, n, c, nx, prev, q, sd, k, ch, w, wq) {
        n = length(seg); q = ""; sd = 0
        for (i = 1; i <= n; i++) {
          c = substr(seg, i, 1); nx = (i < n) ? substr(seg, i + 1, 1) : ""
          prev = (i > 1) ? substr(seg, i - 1, 1) : ""
          if (q == "\047") { if (c == q) q = ""; continue }
          if (q == "E") { if (c == "\\") i++; else if (c == "\047") q = ""; continue }
          if (c == "\\") { i++; continue }
          if (q == "\"") {
            if (c == "\"") { q = ""; continue }
            if (c == "$" && nx == "(") { sd++; i++; continue }
            if (c == ")" && sd > 0) { sd--; continue }
            if (sd == 0) continue
          }
          if (c == "\047") { q = "\047"; continue }
          if (c == "\"") { q = "\""; continue }
          if (c == "$" && nx == "\047") { q = "E"; i++; continue }
          if (c == "<" && prev != "<" && nx != "<" && nx != "&" && nx != "(") {
            k = i + 1
            while (k <= n && (substr(seg, k, 1) == " " || substr(seg, k, 1) == "\t")) k++
            w = ""; wq = ""
            for (; k <= n; k++) {
              ch = substr(seg, k, 1)
              if (wq != "") {
                if (wq == "E" && ch == "\\") { k++; w = w substr(seg, k, 1); continue }
                if (ch == "\\" && wq == "\"" && k < n && index("\"\\$`", substr(seg, k + 1, 1)) > 0) { k++; w = w substr(seg, k, 1); continue }
                if (ch == wq || (wq == "E" && ch == "\047")) { wq = ""; continue }
                w = w ch; continue
              }
              if (ch == "\047" || ch == "\"") { wq = ch; continue }
              if (ch == "$" && substr(seg, k + 1, 1) == "\047") { wq = "E"; k++; continue }
              if (ch == "\\") { k++; w = w substr(seg, k, 1); continue }
              if (index(" \t;|&<>()", ch)) break
              w = w ch
            }
            if (is_secret_redir_target(w)) return 1
          }
        }
        return 0
      }
      # A word like K=<secret path> puts a secret path in a variable. A reader in ANOTHER segment can then
      # open it as "$K", so the pair is invisible to the one-segment rule. The command is tainted once any
      # segment assigns a secret path; any reader that expands a $ word, or a < redirect from one, then blocks
      # whatever the order of the segments.
      function assigns_secret(seg,   n, w, i) {
        n = split(seg, w, /[ \t]+/)
        for (i = 1; i <= n; i++)
          if (w[i] ~ /^[A-Za-z_][A-Za-z0-9_]*(\+|\[[^]]*\])?=/ && is_secret_token(w[i])) return 1
        return 0
      }
      function expands_var(seg) {
        if (has_reader(seg) && index(seg, "$") > 0) return 1
        return (seg ~ /(^|[^<])<[ \t]*["\047]?\$/)
      }
      function check_seg(seg) {
        if (seg == "") return
        if (has_secret_redir(seg)) { hit = 1; exit 0 }
        if (has_reader(seg) && is_secret_token(seg)) { hit = 1; exit 0 }
        if (assigns_secret(seg)) taint = 1
        if (expands_var(seg)) varread = 1
      }
      BEGIN { q = ""; seg = ""; hit = 0; taint = 0; varread = 0 }
      {
        n = length($0); ws = 1
        for (i = 1; i <= n; i++) {
          c = substr($0, i, 1); nx = (i < n) ? substr($0, i + 1, 1) : ""
          prev = (i > 1) ? substr($0, i - 1, 1) : ""
          if (q == "\047") { if (c == q) { q = ""; ws = 0 } seg = seg c; continue }
          if (q == "E") { if (c == "\\") { seg = seg c nx; i++; continue } if (c == "\047") { q = ""; ws = 0 } seg = seg c; continue }
          if (c == "\\") { seg = seg c nx; ws = 0; i++; continue }
          if (q == "\"") { if (c == "\"") { q = ""; ws = 0 } seg = seg c; continue }
          if (c == "#" && ws) break
          if (c == "\047" || c == "\"") { q = c; seg = seg c; ws = 0; continue }
          if (c == "$" && nx == "\047") { q = "E"; seg = seg c nx; i++; ws = 0; continue }
          if (c == ";") { check_seg(seg); seg = ""; ws = 1; continue }
          if (c == "&" && nx == "&") { check_seg(seg); seg = ""; i++; ws = 1; continue }
          if (c == "|" && nx == "|") { check_seg(seg); seg = ""; i++; ws = 1; continue }
          if (c == "&" && prev != ">" && prev != "<" && prev != "|" && nx != ">") { check_seg(seg); seg = ""; ws = 1; continue }
          seg = seg c
          ws = (c ~ /[ \t|&<>()]/) ? 1 : 0
        }
        if (q != "") { seg = seg "\n" }
        else { check_seg(seg); seg = "" }
      }
      END {
        if (!hit && seg != "") check_seg(seg)
        if (taint && varread) hit = 1
        exit (hit ? 0 : 1)
      }
    '; then
      log_block "Bash" "secret-read command"
      jq -cn '{decision:"block",reason:"secrets-guard: this command appears to read a secret file (ssh key / aws creds / .pem). Blocked. Read the value from an env var or a secrets manager instead."}'
      exit 2
    fi
    # Runtime adapters also check individual file operands as Read requests.
    # Reuse the exact view above so option parsing never differs by runtime.
    if [ "${1:-}" = --check-paths ]; then
      CD_BASE=$(printf '%s\n' "$CMD" | sed -nE 's/(^|.*[;&|][[:space:]]*)cd[[:space:]]+([^;&|[:space:]]+).*/\2/p' | head -1)
      while IFS= read -r candidate; do
        [ -n "$candidate" ] || continue
        case "$candidate" in cd|cat|less|more|head|tail|xxd|strings|od|tac|nl|base64|cp|\&\&|\|\||\||';'|-*) continue ;; esac
        if [ -n "$CD_BASE" ]; then
          case "$candidate" in /*|\~/*|"\$HOME/"*|"\${HOME}/"*) ;; *) candidate="$CD_BASE/$candidate" ;; esac
        else
          case "$candidate" in */*|.*) ;; *) continue ;; esac
        fi
        if is_secret "$candidate"; then
          log_block "Read" "secret-file path"
          jq -cn '{decision:"block",reason:"secrets-guard: this command targets a secret file."}'
          exit 2
        fi
      done < <(printf '%s\n' "$CMD" | tr '[:space:]' '\n' | tr -d '"'"'"'`' | sed -E 's/^[()<>{},;]+//; s/[()<>{},;]+$//')
    fi
    ;;
esac

exit 0
