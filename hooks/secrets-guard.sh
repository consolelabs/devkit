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
# Very long input must not run into the 5 s limit of the hook: past 1,000,000
# characters the shell check lets a command run, as it does for unparseable input.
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

# Put the home directory in place of ~ and $HOME. The result lands in $NORM.
expand_home() {
  NORM="$1"
  # shellcheck disable=SC2088
  case "$NORM" in
    '~')   NORM="$HOME" ;;
    '~/'*) NORM="$HOME/${NORM#\~/}" ;;
  esac
  NORM="${NORM//\$HOME/$HOME}"
  NORM="${NORM//\$\{HOME\}/$HOME}"
}

# Portable path canonicalizer (realpath -m is not macOS-portable): expand a
# leading ~ / $HOME, make absolute, and resolve . and .. segments in bash. The
# result lands in $NORM: a subshell for each of 3,000 names takes seconds.
normpath() {
  local p seg
  expand_home "$1"; p="$NORM"
  case "$p" in /*) ;; *) p="$PWD/$p" ;; esac
  local IFS=/
  NORM=""
  for seg in $p; do
    case "$seg" in
      ''|.) ;;
      ..) NORM="${NORM%/*}" ;;
      *) NORM="$NORM/$seg" ;;
    esac
  done
  NORM="${NORM:-/}"
}

is_secret() {  # $1 = raw path; returns 0 if secret
  local p r g
  normpath "$1"; p="$NORM"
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

# True when one of the paths in $PATHS is secret. A long list goes through one grep and
# one realpath first, and is_secret sees only the paths that match a secret glob there.
any_secret() {
  local p globs IFS=$'\n'; local -a names=() files=()
  if [ "${#PATHS[@]}" -gt 8 ]; then
    for p in "${PATHS[@]}"; do
      case "$p" in # normpath costs time, so a plain name skips it
        *[~\$*?[\\]*|*//*|*/.*|*/) normpath "$p" ;;
        /*) NORM="$p" ;;
        *) NORM="$PWD/${p#./}" ;;
      esac
      names+=("$NORM")
      [[ -e "$NORM" ]] && files+=("$NORM")
    done
    globs=$(printf '%s\n' "${SECRET_GLOBS[@]}" | sed -e 's/[][\.^$+?(){}|]/\\&/g' -e 's/\*/.*/g' -e 's/^/^/' -e 's/$/$/')
    set -f
    # shellcheck disable=SC2207 # reason: split at newlines only, with globbing off
    names=($({
      printf '%s\n' "${names[@]}"
      [ "${#files[@]}" -eq 0 ] || printf '%s\0' "${files[@]}" | xargs -0 realpath 2>/dev/null
    } | env LC_ALL=C grep -aE "$globs"))
    set +f
    [ "${#names[@]}" -gt 0 ] || return 1
    PATHS=("${names[@]}")
  fi
  for p in "${PATHS[@]}"; do is_secret "$p" && return 0; done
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

# True when no file that the pattern in $NORM matches now is a link or has the name of a key.
safe_parts() {
  local part
  case "${NORM##*/}" in id_*|*key*|*.pem|*.p12|*.pfx) return 1 ;; esac
  while IFS= read -r part; do
    case "${part##*/}" in id_*|*key*|*.pem|*.p12|*.pfx) return 1 ;; esac
    [ ! -L "$part" ] || return 1
  done <<<"$(compgen -G "$NORM")"
}

# Adapt the key operand scanner to return the text both Devkit checks need.
# Never evaluate words. Every occurrence has its own role, including in a
# nested command. Unrecognized syntax stays visible to the existing checks, and
# so does the whole command when a line is too long to scan in time.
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
      return literal(s) && s ~ /(^|\/)(\.ssh\/(config|known_hosts|[^\/]+\.pub)|id_(rsa|ed25519|ecdsa|dsa)(_sk)?\.pub)$/
    }
    # A piece of the client configuration, or all of them. Their names are checked later.
    function config_part(s) {
      return s ~ /^(~|\$HOME|\$\{HOME\}|\/[[:alnum:]_.+\/ -]+)\/\.ssh\/config\.d\/[[:alnum:]_.*-]+$/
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
            # An empty word stays, so that the file after it is not taken for the pattern.
            if (inert && verb != "jq" && raw ~ /^(\047[^\047\/"]*\047|"[^"$\140\/\\]*")$/) { out = out "\047\047"; continue }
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
        if (config_part(path) && verb !~ /^(scp|payload)$/) {
          print "P:" path
          raw = "PUBLIC"
        } else if (public_path(path) && (!moved || path ~ /^(\/|~|\$HOME|\$\{HOME\})/) && (path ~ /\.pub$/ || verb !~ /^(scp|payload)$/)) {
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
      if ($0 == delimiter) delimiter = ""
      body = body "C:" $0 "\n"
      next
    }
    {
      $0 = pending $0
      pending = ""
      if (length($0) > 4096) { long = 1; exit 3 }
      # An odd trailing backslash outside single and ANSI-C quotes and
      # comments joins the next line.
      if ($0 ~ /(^|[^\\])(\\\\)*\\$/ && (wq = walk($0, open, 0)) != "\047" && wq != "$" && STOP > length($0)) {
        pending = substr($0, 1, length($0) - 1)
        next
      }
      start = open
      # A document marker inside an open quote is quoted text.
      if (start == "" && ($0 ~ /^[[:blank:]]*cat[[:blank:]]*<<[[:blank:]]*(\047[A-Za-z_][A-Za-z0-9_]*\047|"[A-Za-z_][A-Za-z0-9_]*")[[:blank:]]*>>?[[:blank:]]*[a-zA-Z0-9_.\/-]+[[:blank:]]*$/ ||
          $0 ~ /^[[:blank:]]*git[[:blank:]]+commit([[:blank:]]+-[A-Za-z-]+)*[[:blank:]]+-m[[:blank:]]+"\$\(cat[[:blank:]]*<<[[:blank:]]*(\047[A-Za-z_][A-Za-z0-9_]*\047|"[A-Za-z_][A-Za-z0-9_]*")[[:blank:]]*$/)) {
        if ($0 ~ /^[[:blank:]]*git/) commits = 1; else files = 1
        delimiter = $0
        sub(/^.*<<[[:blank:]]*["\047]/,"",delimiter)
        sub(/["\047].*$/,"",delimiter)
      } else if ($0 !~ /^[[:blank:]]*\)"[[:blank:]]*$/ && (start != "" || $0 !~ /^[[:blank:]]*(#.*)?$/)) other = 1
      open = walk($0, open, 0)
      PLAIN = simple($0)
      # A line that starts inside a quote continues a word: keep it whole.
      print "C:" (start == "" ? scan($0,0,1) : $0)
    }
    END {
      if (long) exit 3
      PLAIN = simple(pending)
      if (pending != "") print "C:" (open == "" ? scan(pending,0,1) : pending)
      if (other || pending != "" || (files && commits)) printf "%s", body
      if (delimiter) exit 2
    }
  ')
  case $? in 0) ;; 3) printf '%s' "$1"; return ;; *) return 1 ;; esac
  # A public-looking path must never pass through a link to a private file.
  while IFS= read -r line; do
    case "$line" in
      P:*) normpath "${line#P:}"
           ! linked "$NORM" || return 1
           case "$NORM" in */config.d/*) safe_parts || return 1 ;; esac ;;
      C:*) printf '%s\n' "${line#C:}" ;;
      *) return 1 ;;
    esac
  done <<<"$rows"
}

# Print, one per line, each file that a command which shows file content reads:
# an operand of a READERS command, or any "<" input. Words are never evaluated.
# Quoted text, comments, heredoc bodies and ">" targets are not operands, so a
# commit message or "cat a > .env" stays silent. $( ), backticks and sh -c are
# commands of their own. The first operand of grep, sed and awk is a pattern.
# Each line is cut into tokens once and words grow in small pieces, as some awks
# need seconds to take a 100 KB line character by character.
READERS='cat|less|more|head|tail|xxd|strings|od|tac|nl|base64|bat|hexdump|grep|egrep|fgrep|rg|sed|awk|gawk|cut|sort|uniq|diff|paste|rev'
printed_files() {
  printf '%s\n' "$1" | env LC_ALL=C awk -v readers="$READERS" '
    function reset() { verb = wrap = sh = val = skip = ""; prog = 0 }
    function add(x) { have = 1; buf = buf x; if (length(buf) > 500) flush() }
    function flush() { word = word buf; buf = "" }
    function push(k) {
      flush(); d++; kind[d] = k; Q[d] = q; W[d] = word; H[d] = have; V[d] = verb; P[d] = prog
      R[d] = wrap; S[d] = sh; L[d] = val; K[d] = skip
      q = word = ""; have = 0; reset()
    }
    function pop() {
      finish()
      q = Q[d]; word = W[d]; have = H[d]; verb = V[d]; prog = P[d]
      wrap = R[d]; sh = S[d]; val = L[d]; skip = K[d]
      if (kind[d] != "(") have = 1
      else if (skip == "") reset()
      else skip = ""
      d--
    }
    function show(w) { gsub(/\n/, " ", w); if (!seen[w]++) print (w ~ /^[~$\/]/ ? w : "./" w) }
    # One word ended: use it as a redirection target, the command name or an operand.
    function finish(    w, name) {
      if (!have) return
      flush(); w = word; word = ""; have = 0
      if (verb == "-" && val && skip == "") { script[++scripts] = w; val = ""; return }
      w = substr(w, 1, 4096) # no path is longer
      if (skip != "") {
        if (skip == "<") show(w)
        else if (skip == "<<" && !sh && w !~ /^[0-9]/) doc[++docs] = w
        skip = ""
        return
      }
      name = w; sub(/^.*\//, "", name)
      if (verb == "") {
        if (w ~ /^[A-Za-z_][A-Za-z0-9_]*=/ || w ~ /^(if|then|elif|else|while|until|do|time|!|[{}])$/) return
        if (name ~ /^(sudo|env|command|exec|nohup|nice|timeout|xargs|rtk)$/) { wrap = name; return }
        if (name ~ ("^(" readers ")$") || (wrap == "rtk" && name == "read")) {
          verb = name; val = ""; prog = name ~ /^([ef]?grep|rg|sed|g?awk)$/; return
        }
        # Options of a wrapper, and the word after one, come before the command.
        if (wrap && (w ~ /^-/ || w ~ /^[0-9.]+[smhd]?$/)) { val = 1; return }
        if (wrap && val && name !~ /^(ba|z|da|k)?sh$/) { val = ""; return }
        verb = "-"; val = ""
      }
      if (verb == "-") {
        if (name ~ /^(ba|z|da|k)?sh$/) sh = 1
        else if (sh && w ~ /^-[a-z]*c$/) val = 1
        return
      }
      if (val) { val = ""; return }
      if (w ~ /^-/) {
        if (verb == "sed" && w ~ /^(-[Enrsuz]*i|--in-place)/) verb = "-"
        if (verb !~ /^([ef]?grep|rg|sed|g?awk)$/) return
        if (w ~ /^(-[A-Za-z]*[ef]|--(regexp|file|expression)(=.*)?)$/) prog = 0
        val = w ~ (verb == "rg" ? "^-[A-Za-z]*[ABCmefgtTjMrE]$" : verb ~ /grep/ ? "^-[A-Za-z]*[ABCDdmef]$" : verb == "sed" ? "^-[A-Za-z]*[ef]$" : "^-[Fvf]$") ||
          w ~ /^--(regexp|file|expression|include|exclude|exclude-dir|glob|type|type-not|max-count|context|after-context|before-context)$/ ? 1 : ""
        return
      }
      if (prog) { prog = 0; return }
      show(w)
    }
    function line(s,    i, c, m, n, t, tok) {
      if (docs) {
        t = s; sub(/^\t+/, "", t)
        if (s == doc[1] || t == doc[1]) { for (i = 1; i < docs; i++) doc[i] = doc[i + 1]; docs-- }
        return
      }
      gsub(/[\047"\\$\140 \t\r#<>();|&]/, "\n&\n", s)
      n = split(s, tok, "\n")
      for (i = m = 1; i <= n; i++) if (tok[i] != "") tok[m++] = tok[i]
      for (n = m; n <= m + 2; n++) tok[n] = ""
      n = m - 1
      for (i = 1; i <= n; i++) {
        c = tok[i]; t = tok[i + 1]
        if (q == "\047") { if (c == q) q = ""; else add(c); continue }
        if (c == "\\") { if (i == n) return; add(t); i++; continue }
        if (q == "$") { if (c == "\047") q = ""; else add(c); continue }
        if (c == "$" && t == "(") { push(c); i++; continue }
        if (c == "\140") { if (d && kind[d] == c) pop(); else push(c); continue }
        if (q) { if (c == q) q = ""; else add(c); continue }
        if (c == "\047" || c == "\"") { q = c; have = 1 }
        else if (c == "$" && t == "\047") { q = c; have = 1; i++ }
        else if (c ~ /^[ \t\r]$/) finish()
        else if (c == "#" && !have) break
        else if (c == "<" || c == ">") {
          flush()
          if (word ~ /^[0-9]+$/) { word = ""; have = 0 }
          finish(); skip = c
          if (c t tok[i + 2] == "<<<") { skip = ">"; i += 2 }
          else if (c t == "<<") {
            skip = "<<"; i++
            if (tok[i + 1] ~ /^-/) { tok[i + 1] = substr(tok[i + 1], 2); if (tok[i + 1] == "") i++ }
          }
          else if (t == "&") { skip = ">"; i++ }
          else if (t ~ /^[>|]$/) i++
        }
        else if (c == "(") { finish(); push(c) }
        else if (c == ")") { if (d) pop(); else { finish(); reset() } }
        else if (c ~ /^[;|&]$/) { finish(); reset() }
        else add(c)
      }
      if (q) add("\n")
      else { finish(); reset() }
    }
    { line($0) }
    END {
      finish()
      for (j = 1; j <= scripts; j++) {
        q = word = buf = ""; have = d = docs = 0; reset()
        m = split(script[j], part, "\n")
        for (k = 1; k <= m; k++) line(part[k])
        finish()
      }
    }
  '
}

# Print the command on stdin with each secret-looking name blanked that is only text: a
# property in code, a commit message, a search pattern, a document that nothing here runs.
# The program is the last part of this file, after "exit 0", so that a call which does not
# need it never pays for it. It reads the shell text and never runs it. It fails on text it
# cannot follow, and without python3; the caller then keeps the whole command.
without_text() {
  python3 -I -S -B -c "$(sed -e '1,/^: <<.PYTHON.$/d' -e '/^PYTHON$/d' "${BASH_SOURCE[0]}")" 2>/dev/null
}

# True when the command names a secret file once its text is dropped.
# A folder name alone counts here, as in "cd ~/.aws && awk 1 credentials".
names_secret() { # $1 = the whole command, $2 = the secret names
  local rest secret="$2|\.(aws|gnupg|cloudflared|kube|codex)\b|\.config/(gh|cloudflared)\b"
  rest=$(without_text <<<"$1") && [ -n "$rest" ] || return 0
  rest=$(ssh_guard_view "$rest") || return 0 # it also joins a name that a line break splits
  grep -qE "$secret" <<<"$rest"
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
    WHOLE="$CMD"
    if ! CMD=$(ssh_guard_view "$CMD"); then
      log_block "Bash" "identity check failed"
      jq -cn '{decision:"block",reason:"secrets-guard: could not inspect the command."}'
      exit 2
    fi
    # ".key" is on its own because it is also a property in code.
    OTHER_FILES='\.ssh\b|id_(rsa|ed25519|ecdsa|dsa)|\.aws/|\.config/(gh|cloudflared)/|\.cloudflared/|\.gnupg/|\.git-credentials|\.pem\b|\.p12\b|\.kube/config|\.npmrc|\.codex/auth\.json'
    # Check the remaining operands, including copies, key extraction and stdin.
    if grep -qE '\b(cat|less|more|head|tail|xxd|strings|od|tac|nl|base64|bat|hexdump|rtk[[:blank:]]+read|cp|scp|ssh-keygen)\b|(^|[^[:alnum:]_./-])(/usr/bin/)?ssh[[:blank:]]|<' <<<"$CMD" \
       && grep -qE "$OTHER_FILES|\.key\b" <<<"$CMD" \
       && names_secret "$WHOLE" "$OTHER_FILES|\.key\b"; then
      log_block "Bash" "secret-read command"
      HINT=""
      # The view above hides some words, so look at the whole command too. A long text gets no hint.
      if [ "${#INPUT}" -le 100000 ] && [ "$({ printf '%s\n' "$CMD"; jq -r '.tool_input.command' <<<"$INPUT"; } \
           | grep -cE "$OTHER_FILES|(^|[^[:alnum:]_])\.env\b|\.pfx\b|\.docker/config|\.codex/|Library/Keychains/")" = 0 ]; then
        HINT=' When .key is a property in code and not a file, write that text with the Write tool, or use .["key"] in a jq filter.'
      fi
      jq -cn --arg hint "$HINT" '{decision:"block",reason:("secrets-guard: this command appears to read a secret file (ssh key / aws creds / .pem). Blocked. Read the value from an env var or a secrets manager instead." + $hint)}'
      exit 2
    fi
    # Check single files with the test that Read uses. The runtime adapters pass
    # --check-paths and check every word. Claude Code checks only the files that
    # a command prints, so "git add", "cp" and "source" on .env still work.
    # Reuse the exact view above so option parsing never differs by runtime.
    if [ "${1:-}" = --check-paths ]; then
      CANDIDATES=$(printf '%s\n' "$CMD" | tr '[:space:]' '\n' | tr -d '"'"'"'`' | sed -E 's/^[()<>{},;]+//; s/[()<>{},;]+$//')
    elif [[ "$CMD" =~ $READERS|rtk|'<' ]]; then
      CANDIDATES=$(printed_files "${CMD:0:1000000}")
    else
      exit 0
    fi
    CD_BASE=$(printf '%s\n' "$CMD" | sed -nE 's/(^|.*[;&|][[:space:]]*)cd[[:space:]]+([^;&|[:space:]]+).*/\2/p' | head -1)
    PATHS=()
    [ -n "$CANDIDATES" ] || exit 0
    # Split at newlines only. Reading line by line from a pipe is too slow for long lists.
    IFS=$'\n'; set -f
    # Files that printed_files gave need no more work without a cd or a pattern.
    if [[ -z "${1:-}$CD_BASE" && "$CANDIDATES" != *[*?[]* ]]; then
      # shellcheck disable=SC2206 # reason: split at newlines only, with globbing off
      PATHS=($CANDIDATES); CANDIDATES=""
    fi
    for candidate in $CANDIDATES; do
      case "$candidate" in cd|cat|less|more|head|tail|xxd|strings|od|tac|nl|base64|cp|\&\&|\|\||\||';'|-*) continue ;; esac
      if [ -n "$CD_BASE" ]; then
        case "$candidate" in /*|\~/*|"\$HOME/"*|"\${HOME}/"*) ;; *) candidate="$CD_BASE/$candidate" ;; esac
      else
        case "$candidate" in */*|.*) ;; *) continue ;; esac
      fi
      PATHS+=("$candidate")
      # A pattern such as .env* stands for each file it matches now.
      if [[ "$candidate" == *[*?[]* && -z "${1:-}" ]]; then
        # Leave ".." in it: the shell follows a linked folder before it goes up.
        expand_home "$candidate"; candidate="$NORM"
        # shellcheck disable=SC2207 # reason: split at newlines only, with globbing off
        matches=($(set +f; compgen -G "$candidate"))
        [ "${#matches[@]}" -gt 0 ] || continue
        # Only now resolve ".." in the folder all matches share, once and not for each.
        base="${candidate%%[*?[]*}"; base="${base%/*}"
        case "$base" in
          *..*) normpath "$base"
                for match in "${matches[@]}"; do PATHS+=("${NORM%/}${match#"$base"}"); done ;;
          *) PATHS+=("${matches[@]}") ;;
        esac
      fi
    done
    set +f; unset IFS
    [ "${#PATHS[@]}" -gt 0 ] || exit 0
    if any_secret; then
      log_block "Read" "secret-file path"
      jq -cn '{decision:"block",reason:"secrets-guard: this command targets a secret file. To use its values without printing them, load it: set -a; . ./.env; set +a"}'
      exit 2
    fi
    ;;
esac

exit 0
: <<'PYTHON'
import re, sys
from fnmatch import fnmatchcase

SECRET = re.compile(r"\.ssh\b|id_(rsa|ed25519|ecdsa|dsa)|\.aws/|\.config/(gh|cloudflared)/|\.cloudflared/|\.gnupg/"
                    r"|\.git-credentials|\.pem\b|\.p12\b|\.kube/config|\.npmrc|\.codex/auth\.json|\.key\b")
SHELLS = {"sh", "bash", "zsh", "dash", "ksh"}
OPEN = {"if": "fi", "while": "done", "until": "done", "for": "done", "{": "}"}
# These print text, and open no file that their input or their pattern names.
FILTERS = {"cat", "head", "tail", "wc", "sort", "uniq", "cut", "tr", "nl", "rev", "grep", "egrep", "fgrep", "jq"}
SEARCH = {"grep", "egrep", "fgrep", "rg"}
SAYS = {"echo", "printf"}
LISTS = {"ls", "stat", "test", "[", "[[", "chmod", "mkdir", "rm", "touch"}
# With these beside it, a file that the command writes is only a document: none runs it or opens what it names.
QUIET = SAYS | LISTS | FILTERS | {"cd", "true", "sleep", "date", "pwd", "diff", "fi", "done", "}", ")", "", "for", "export", "set", "unset",
                                  "umask", "wait", "uptime", "seq", "basename", "dirname", "mktemp", "which", "kill", "ps"}
# A tool can run a file of these kinds, or read names from it, though the command does not name the file.
LOOSE = set("sh bash zsh fish command mk json toml yml yaml txt lst list in conf cfg ini plist gradle env".split()) | {""}
RUNS = {"python": "py", "python3": "py", "node": "js"}
RUNS_TOO = {"js": {"node", "bun", "deno", "tsx", "npx", "bunx"}, "py": {"python", "python3", "pytest"}}
CODE = {"py": "py", "js": "js", "mjs": "js", "cjs": "js", "ts": "js"}

# Private files that the rule above this reader does not name. Code that holds one keeps every name it has.
OTHERS = re.compile(r"(^|[\s'\"`/=<(])\.env\b|\.pfx\b|\.docker/config|Library/Keychains", re.M)
# A Python program that opens a path like this is never harmless.
PRIVATE = re.compile(SECRET.pattern + r"|\.(aws|gnupg|cloudflared|kube|codex|docker|ssh)\b|\.config/(gh|cloudflared)\b|\.env\b|\.pfx\b|Keychains")
IDENTITY = re.compile(r"(?!.*(^|/)\.\.(/|$)|.*(^|/)\.(aws|gnupg|cloudflared|codex|config/(cloudflared|gh))/|.*Library/Keychains/|.*(^|/)\.ssh/.*/)"
                      r"(~/)?[\w.+/ \0-]*?((^|/)\.ssh/[\w+-][\w.+ -]*|(^|/|\0)id_(rsa|ed25519|ecdsa|dsa)\w*|\.(pem|key))")


class Unsure(Exception):
    """The text holds something this reader does not know, so nothing in it is dropped."""


class Word:
    def __init__(self, start):
        self.start, self.parts, self.dyn, self.quoted = start, [], False, False

    def add(self, text, at):
        self.parts.append((text, at))

    @property
    def text(self):
        return "".join(t for t, _ in self.parts)

    def source(self, at):
        for text, start in self.parts:
            if at < len(text):
                return start + at
            at -= len(text)


class Command:
    def __init__(self, inside):
        self.words, self.ins, self.outs, self.docs = [], [], [], []
        self.inside, self.groups, self.next = inside, [], None


class Shell:
    """Split shell text into simple commands. Anything unusual raises Unsure."""

    def __init__(self, text):
        self.s, self.i, self.commands, self.comments, self.docs, self.functions = text, 0, [], [], [], set()

    def parse(self, end, inside):
        s, n = self.s, len(self.s)
        cmd, piped, groups = Command(inside), None, []

        def finish(pipe=False):
            nonlocal cmd, piped
            if cmd.words or cmd.ins or cmd.outs or cmd.docs:
                self.commands.append(cmd)
                if piped:
                    piped.next = cmd
                piped = cmd if pipe else None
            elif pipe or piped and not self.blank:
                raise Unsure
            cmd = Command(inside)

        while True:
            self.blank = False
            if self.i >= n:
                if end:
                    raise Unsure
                break
            c = s[self.i]
            if c == end:
                break
            if c in " \t":
                self.i += 1
            elif s.startswith("\\\n", self.i):
                self.i += 2
            elif c == "\n":
                self.blank = True
                finish()
                self.i += 1
                self.bodies()
            elif c == "#":
                stop = s.find("\n", self.i)
                stop = n if stop < 0 else stop
                self.comments.append((self.i, stop))
                self.i = stop
            elif c in ";&|" and not s.startswith("&>", self.i):
                op = re.compile(r"&&|\|\||\|&|[;&|]").match(s, self.i).group()
                finish(op in ("|", "|&"))
                self.i += len(op)
            elif c == ")":
                raise Unsure
            elif c == "(" and len(cmd.words) == 1 and (m := re.compile(r"\([ \t]*\)\s*(?=\{\s)").match(s, self.i)) and re.fullmatch(r"[\w-]+", s[cmd.words[0].start:self.i].strip()):
                self.functions.add(cmd.words[0].text)
                cmd = Command(inside)
                self.i = m.end() + 1
                groups.append(("}", len(self.commands), True))
            elif c == "(":
                if cmd.words or cmd.ins or cmd.outs or s.startswith("((", self.i):
                    raise Unsure
                first = len(self.commands)
                self.i += 1
                self.parse(")", inside)
                self.i += 1
                cmd.words.append(self.label(")"))
                for member in self.commands[first:]:
                    member.groups.append(cmd)
            elif m := re.compile(r"(\d*|&)(<<<|<<-?|<>|<&|>>|>&|>\||<(?!\()|>(?!\())").match(s, self.i):
                self.redirect(cmd, m)
            else:
                word = self.word()
                text = word.text
                if not cmd.words and not word.quoted:
                    if text in ("then", "elif", "else", "do", "!", "time"):
                        continue
                    if text in ("case", "function", "coproc", "select"):
                        raise Unsure
                    if text in OPEN:
                        groups.append((OPEN[text], len(self.commands), False))
                        if text != "for":
                            continue
                    elif text in OPEN.values():
                        if not groups or groups[-1][0] != text:
                            raise Unsure
                        first, called = groups.pop()[1:]
                        for member in self.commands[first:]:
                            member.groups.append(cmd)
                        cmd.inside = cmd.inside or called
                cmd.words.append(word)
                if text == "[[" and len(cmd.words) == 1:
                    self.test(cmd)
        finish()
        if groups or self.docs:
            raise Unsure

    def label(self, text):
        word = Word(self.i)
        word.add(text, self.i - 1)
        return word

    def test(self, cmd):
        while True:
            m = re.compile(r"[ \t]*(&&|\|\||[<>!](?=[ \t]))?[ \t]*").match(self.s, self.i)
            self.i = m.end()
            if self.i >= len(self.s) or self.s[self.i] in "\n;&|()<>":
                raise Unsure
            cmd.words.append(self.word())
            if cmd.words[-1].text == "]]":
                return

    def redirect(self, cmd, m):
        op = m.group(2)
        self.i = m.end()
        while self.s[self.i:self.i + 1] in (" ", "\t"):
            self.i += 1
        word = self.word()
        if op in ("<<", "<<-"):
            if word.dyn or not word.parts:
                raise Unsure
            self.docs.append((cmd, word, op == "<<-"))
        elif op.startswith("<"):
            cmd.ins.append(word)
        else:
            cmd.outs.append(word)

    def bodies(self):
        docs, self.docs = self.docs, []
        for cmd, mark, tabs in docs:
            start = self.i
            while True:
                if self.i >= len(self.s):
                    raise Unsure
                stop = self.s.find("\n", self.i)
                stop = len(self.s) if stop < 0 else stop
                line, at = self.s[self.i:stop], self.i
                self.i = min(stop + 1, len(self.s))
                if (line.lstrip("\t") if tabs else line) == mark.text:
                    break
            body = Word(start)
            if mark.quoted:
                body.add(self.s[start:at], start)
            else:
                self.expand(body, start, at)
            cmd.docs.append(body)

    def expand(self, body, start, stop):
        """The text of an unquoted document. A substitution in it runs."""
        after, self.i = self.i, start
        while self.i < stop:
            m = re.compile(r"[^\\$`]+").match(self.s, self.i, stop)
            if m:
                body.add(m.group(), self.i)
                self.i = m.end()
            elif self.s[self.i] == "\\":
                body.add(self.s[self.i:self.i + 2], self.i)
                self.i += 2
            else:
                self.dollar(body)
        if self.i != stop:
            raise Unsure
        self.i = after

    def dollar(self, word):
        """A "$" or a backtick outside single quotes."""
        s = self.s
        if s[self.i] == "`":
            stop = s.find("`", self.i + 1)
            if stop < 0 or "\\" in s[self.i:stop]:
                raise Unsure
            self.s = s[:stop]
            self.nested("", 1)
            self.s = s
        elif re.compile(r"\$\(\(").match(s, self.i):
            m = re.compile(r"\$\(\([\w\s+*/%$-]*\)\)").match(s, self.i)
            if not m:
                raise Unsure
            self.i = m.end()
        elif s.startswith("$(", self.i):
            self.nested(")", 2)
        elif s.startswith("${", self.i):
            m = re.compile(r"\$\{(?!_\})[^{}$`'\"\\\n]*\}").match(s, self.i)
            if not m or SECRET.search(m.group()):
                raise Unsure
            self.i = m.end()
        elif m := re.compile(r"\$(\w+|[@*#?$!-])").match(s, self.i):
            if m.group() == "$_":
                raise Unsure
            self.i = m.end()
        else:
            word.add("$", self.i)
            self.i += 1
            return
        word.dyn = True
        word.add("\0", self.i - 1)

    def nested(self, end, skip):
        docs, self.docs = self.docs, []
        self.i += skip
        self.parse(end, True)
        self.i += 1
        self.docs = docs

    def word(self):
        s, word = self.s, Word(self.i)
        while self.i < len(s):
            c = s[self.i]
            if m := re.compile(r"[^\s\\'\"$`;&|<>()]+").match(s, self.i):
                word.add(m.group(), self.i)
                self.i = m.end()
            elif c == "\\":
                if self.i + 1 >= len(s):
                    raise Unsure
                if s[self.i + 1] != "\n":
                    word.add(s[self.i + 1], self.i + 1)
                    word.quoted = True
                self.i += 2
            elif c == "'":
                stop = s.find("'", self.i + 1)
                if stop < 0 or self.docs and "\n" in s[self.i:stop]:
                    raise Unsure
                word.add(s[self.i + 1:stop], self.i + 1)
                word.quoted = True
                self.i = stop + 1
            elif m := re.compile(r"\$'((?:[^'\\]|\\[tn])*)'").match(s, self.i):
                word.add(m.group(1), self.i + 2)
                word.quoted = True
                self.i = m.end()
            elif s.startswith(("$'", '$"'), self.i):
                raise Unsure
            elif c == '"':
                self.double(word)
            elif c in "$`":
                self.dollar(word)
            elif c in "<>" and s.startswith("(", self.i + 1):
                self.nested(")", 2)
                word.dyn = True
                word.add("\0", self.i - 1)
            elif c == "(" and re.fullmatch(r"\w+\+?=", word.text):
                self.i += 1
                while True:
                    self.i = re.compile(r"\s*").match(s, self.i).end()
                    if s[self.i:self.i + 1] == ")":
                        break
                    self.word()
                self.i += 1
            elif c == "(" and not (word.parts and re.match(r"\([ \t]*\)", s[self.i:self.i + 9])):
                raise Unsure
            else:
                break
        if self.i == word.start:
            raise Unsure
        return word

    def double(self, word):
        s = self.s
        word.quoted = True
        word.add("", self.i)
        self.i += 1
        while True:
            m = re.compile(r'[^"\\$`]+').match(s, self.i)
            if m:
                if self.docs and "\n" in m.group():
                    raise Unsure
                word.add(m.group(), self.i)
                self.i = m.end()
            elif self.i >= len(s):
                raise Unsure
            elif s[self.i] == '"':
                self.i += 1
                return
            elif s[self.i] == "\\":
                two = s[self.i:self.i + 2]
                if two != "\\\n":
                    word.add(two[1:] if two[1:] in ('"', "\\", "$", "`") else two, self.i + (two[1:] in ('"', "\\", "$", "`")))
                self.i += 2
            else:
                self.dollar(word)


def code_spans(code, lang):
    """The parts of Python or JavaScript code that are no string: names and comments."""
    spans, i, n, last, depth = [], 0, len(code), "", []
    quote = re.compile(r"([rbfuRBFU]{0,2})('''|\"\"\"|'|\")" if lang == "py" else r"()(['\"`])")
    while i < n:
        c = code[i]
        if lang == "js" and c == "}" and depth and depth[-1] == 0:
            depth.pop()
            i = template(code, i + 1, depth)
            last = "`"
            continue
        m = quote.match(code, i) if not (c.isalpha() and last[-1:].isalnum() and code[i - 1].isalnum()) else None
        if m and m.group(2) == "`":
            i, last = template(code, i + 1, depth), "`"
        elif m:
            i, last = string(code, m, spans), "'"
        elif c == "#" and lang == "py" or lang == "js" and code.startswith("//", i):
            stop = code.find("\n", i)
            stop = n if stop < 0 else stop
            spans.append((i, stop))
            i = stop
        elif lang == "js" and code.startswith("/*", i):
            stop = code.find("*/", i)
            if stop < 0:
                raise Unsure
            spans.append((i, stop))
            i = stop + 2
        elif lang == "js" and c == "/":
            line = code[i + 1:].split("\n", 1)[0]
            if last in (")", "}", "]") and "/" in line:
                raise Unsure
            if re.fullmatch(r"[\w$)\]}'`]+", last) and last not in ("return", "typeof", "case", "in", "of", "else", "do", "void", "delete", "throw", "await", "yield"):
                i, last = i + 1, "/"
                continue
            m = re.compile(r"/(?:[^/\\\[\n]|\\.|\[(?:[^\]\\\n]|\\.)*\])+/\w*").match(code, i)
            if not m:
                raise Unsure
            i, last = m.end(), "'"
        else:
            if depth:
                depth[-1] += (c == "{") - (c == "}")
            m = re.compile(r"[\w$]+|\s+|\.key\b|.", re.S).match(code, i)
            if m.group() == ".key":
                spans.append(m.span())
            if not m.group().isspace():
                last = m.group()
            i = m.end()
    if depth:
        raise Unsure
    return spans


def text_spans(text, kind):
    """The ".key" names in source text, outside quotes. Text that this file cannot split gets a check by line."""
    if kind in CODE:
        try:
            return code_spans(text, CODE[kind])
        except Unsure:
            pass
    if '"""' in text or "'''" in text:
        raise Unsure
    spans, start = [], 0
    for line in text.split("\n"):
        plain = re.sub(r"(?<=\w)'(?=\w)|\\.", lambda m: "." * len(m.group()), line)
        if plain.count("`") % 2:
            raise Unsure
        if not any(plain.count(q) % 2 for q in "\"'"):
            for m in re.finditer(r"(?<=[\w)\]?])\.key\b", line):
                if not any(plain[:m.start()].count(q) % 2 for q in "\"'`"):
                    spans.append((start + m.start(), start + m.end()))
        start += len(line) + 1
    return spans


def string(code, m, spans):
    """Skip one string. In a Python f-string, ".key" inside braces is a name."""
    i, mark, braces = m.end(), m.group(2), 0
    formatted = "f" in m.group(1).lower()
    while True:
        if i >= len(code) or len(mark) == 1 and code[i] == "\n":
            raise Unsure
        if code.startswith(mark, i):
            if braces:
                raise Unsure
            return i + len(mark)
        if code[i] == "\\":
            i += 2
            continue
        if formatted:
            if code[i:i + 2] in ("{{", "}}") and not braces:
                i += 2
                continue
            braces += (code[i] == "{") - (code[i] == "}")
            if braces and re.compile(r"(?<=[\w\])])\.key\b(?=[\s})\].,:!\[(])").match(code, i) and not re.search(r"['\"]", code[code.rfind("{", 0, i):i]):
                spans.append((i, i + 4))
        i += 1


def template(code, i, depth):
    """Skip template text up to its end or to "${", where code starts again."""
    while i < len(code):
        if code[i] == "`":
            return i + 1
        if code.startswith("${", i):
            depth.append(0)
            return i + 2
        i += 2 if code[i] == "\\" else 1
    raise Unsure


class Python:
    """Answers one question on a Python program: is every file that it opens known, and not private?"""

    MODULES = {"json", "re", "sys", "os", "pathlib", "collections", "textwrap", "difflib", "itertools", "string", "html", "datetime", "time", "math"}
    PARTS = {"os": {"path", "environ", "getcwd", "makedirs"}, "sys": {"argv", "stdin", "stdout", "stderr", "exit"}, "pathlib": {"Path"}}
    CALLS = set("print len range enumerate zip sorted list dict set tuple str int float bool min max sum any all isinstance repr reversed next iter abs "
                "round SystemExit Exception ValueError AssertionError RuntimeError KeyError Counter defaultdict".split())
    METHODS = set("load loads dump dumps read readline readlines write writelines close flush exit append extend insert pop remove add update get items "
                  "keys values setdefault split rsplit splitlines strip lstrip rstrip join format startswith endswith find rfind index rindex count "
                  "encode decode lower upper title capitalize sub subn search match fullmatch findall finditer compile escape group groups groupdict "
                  "start end span sort reverse copy dedent indent most_common isdigit isalpha isalnum isspace isupper islower ljust rjust center zfill "
                  "partition rpartition exists is_file is_dir isfile isdir as_posix Counter defaultdict unified_diff ndiff sleep time strftime now "
                  "today home cwd getcwd makedirs mkdir expanduser resolve absolute abspath dirname basename relpath normpath removeprefix removesuffix "
                  "chain groupby product union difference intersection unescape".split())

    def __init__(self, code, argv):
        global ast
        import ast  # slow to load, and few commands need it
        try:
            self.tree = ast.parse(code)
        except (SyntaxError, ValueError, RecursionError):
            raise Unsure
        self.argv, self.names, self.writes = argv, {}, []
        nodes = list(ast.walk(self.tree))
        self.functions = {n.name: n for n in nodes if isinstance(n, ast.FunctionDef)}
        self.strings = [n.value for n in nodes if isinstance(n, ast.Constant) and isinstance(n.value, str)]
        for node in nodes:
            self.bind_node(node)
        if (set(self.names) | set(self.functions)) & (self.CALLS | self.MODULES | {"open", "Path"}):
            raise Unsure
        called = {id(n.func) for n in nodes if isinstance(n, ast.Call)} | {id(n.value) for n in nodes if isinstance(n, ast.Attribute)}
        for node in nodes:
            self.check(node, called)

    def bind(self, target, value):
        if isinstance(target, ast.Name):
            self.names.setdefault(target.id, []).append(value)
        elif isinstance(target, (ast.Tuple, ast.List)):
            same = isinstance(value, (ast.Tuple, ast.List)) and len(value.elts) == len(target.elts)
            for i, part in enumerate(target.elts):
                self.bind(part, value.elts[i] if same else None)
        elif isinstance(target, ast.Starred):
            self.bind(target.value, None)

    def bind_node(self, node):
        if isinstance(node, ast.Assign):
            for target in node.targets:
                self.bind(target, node.value)
        elif isinstance(node, (ast.AnnAssign, ast.NamedExpr)):
            self.bind(node.target, node.value)
        elif isinstance(node, ast.AugAssign):
            self.bind(node.target, None)
        elif isinstance(node, (ast.For, ast.comprehension)):
            items = self.items(node.iter)
            for item in items if items is not None else [None]:
                self.bind(node.target, item)
        elif isinstance(node, ast.withitem) and node.optional_vars:
            self.bind(node.optional_vars, None)
        elif isinstance(node, ast.ExceptHandler) and node.name:
            self.names.setdefault(node.name, []).append(None)
        elif isinstance(node, ast.Lambda):
            for arg in node.args.args:
                self.names.setdefault(arg.arg, []).append(None)
        elif isinstance(node, ast.FunctionDef):
            a = node.args
            if node.decorator_list or a.vararg or a.kwarg or a.kwonlyargs or a.posonlyargs:
                raise Unsure
            for arg in a.args:
                self.names.setdefault(arg.arg, [])
            for arg, value in zip(reversed(a.args), reversed(a.defaults)):
                self.names[arg.arg].append(value)
        elif isinstance(node, ast.Call) and isinstance(node.func, ast.Name) and node.func.id in self.functions:
            params = [a.arg for a in self.functions[node.func.id].args.args]
            star = any(isinstance(a, ast.Starred) for a in node.args) or any(k.arg is None for k in node.keywords)
            given = dict.fromkeys(params) if star else dict(zip(params, node.args), **{k.arg: k.value for k in node.keywords})
            for param, value in given.items():
                self.names.setdefault(param, []).append(value)

    def items(self, node):
        if isinstance(node, (ast.Tuple, ast.List, ast.Set)):
            return node.elts
        if isinstance(node, ast.Subscript) and self.dotted(node.value) == "sys.argv":
            return [ast.Constant(text) for text in self.argv]
        return None

    def dotted(self, node):
        if isinstance(node, ast.Attribute):
            return self.dotted(node.value) + "." + node.attr
        return node.id if isinstance(node, ast.Name) else "?"

    def paths(self, node, depth=0):
        """Each path that an expression can be. Raises Unsure when one is not known."""
        if depth > 12 or node is None:
            raise Unsure
        depth += 1
        if isinstance(node, ast.Constant) and isinstance(node.value, (str, int)):
            return {str(node.value)}
        if isinstance(node, ast.Name) and self.names.get(node.id):
            return set().union(*(self.paths(v, depth) for v in self.names[node.id]))
        if isinstance(node, ast.JoinedStr):
            return self.joined("", [v.value if isinstance(v, ast.FormattedValue) else v for v in node.values], depth)
        if isinstance(node, ast.BinOp) and isinstance(node.op, (ast.Add, ast.Div)):
            return self.joined("" if isinstance(node.op, ast.Add) else "/", [node.left, node.right], depth)
        if isinstance(node, ast.Attribute) and node.attr == "parent":
            return self.paths(node.value, depth)
        if isinstance(node, ast.Subscript):
            index = node.slice.value if type(node.slice).__name__ == "Index" else node.slice
            if isinstance(index, ast.Constant):
                if self.dotted(node.value) == "sys.argv" and isinstance(index.value, int) and 0 <= index.value < len(self.argv):
                    return {self.argv[index.value]}
                if self.dotted(node.value) == "os.environ":
                    return {"\0"}
        if isinstance(node, ast.Call) and not node.keywords:
            name = self.dotted(node.func)
            if name in ("Path", "pathlib.Path", "os.path.join") and node.args:
                return self.joined("/", node.args, depth)
            if name in ("Path.home", "pathlib.Path.home", "Path.cwd", "os.getcwd") and not node.args:
                return {"~"}
            if name in ("str", "os.path.expanduser", "os.path.abspath", "os.path.dirname") and len(node.args) == 1:
                return self.paths(node.args[0], depth)
            if isinstance(node.func, ast.Attribute) and node.func.attr in ("resolve", "expanduser", "absolute") and not node.args:
                return self.paths(node.func.value, depth)
        raise Unsure

    def joined(self, mark, nodes, depth):
        found = {""}
        for i, node in enumerate(nodes):
            found = {a + (mark if i else "") + b for a in found for b in self.paths(node, depth)}
            if len(found) > 200:
                raise Unsure
        return found

    def opens(self, node, mode):
        found = self.paths(node)
        if any(PRIVATE.search(path) for path in found):
            raise Unsure
        if re.search(r"[wax+]", mode):
            self.writes.extend(found)

    def check(self, node, called):
        bad = False
        if isinstance(node, ast.Import):
            bad = any(a.asname or a.name not in self.MODULES for a in node.names)
        elif isinstance(node, ast.ImportFrom):
            bad = node.module not in self.MODULES - {"os", "sys"} or any(a.asname or a.name == "*" for a in node.names)
        elif isinstance(node, ast.Name):
            known = node.id in self.names or node.id in self.CALLS or node.id == "__name__"
            bad = not known and not (id(node) in called and (node.id in self.functions or node.id in self.MODULES | {"open", "Path"}))
        elif isinstance(node, ast.Attribute):
            root = node.value.id if isinstance(node.value, ast.Name) else ""
            bad = node.attr.startswith("__") or root in self.PARTS and node.attr not in self.PARTS[root]
        elif isinstance(node, ast.Call):
            bad = not self.call(node)
        elif isinstance(node, (ast.ClassDef, ast.AsyncFunctionDef, ast.Await)):
            bad = True
        if bad:
            raise Unsure

    def call(self, node):
        if isinstance(node.func, ast.Name):
            if node.func.id == "open":
                mode = node.args[1] if len(node.args) > 1 else next((k.value for k in node.keywords if k.arg == "mode"), ast.Constant("r"))
                if not node.args or len(node.args) > 2 or not isinstance(mode, ast.Constant) or any(k.arg not in ("mode", "encoding", "errors", "newline") for k in node.keywords):
                    return False
                self.opens(node.args[0], str(mode.value))
                return True
            return node.func.id in self.CALLS or node.func.id in self.functions or node.func.id == "Path"
        if not isinstance(node.func, ast.Attribute):
            return False
        attr = node.func.attr
        if attr in ("read_text", "read_bytes", "write_text", "write_bytes"):
            self.opens(node.func.value, attr[0])
            return True
        return attr in self.METHODS or attr == "Path" or attr == "replace" and len(node.args) >= 2


def jq_spans(code):
    """".key" in a jq filter, outside its strings. "\\(" in a string starts code again."""
    spans, i, depth = [], 0, []
    if re.search(r"\b(path|paths|getpath|import|include)\b", code):
        return []
    text = False
    while i < len(code):
        c = code[i]
        if text:
            if code.startswith("\\(", i):
                depth.append(0)
                text, i = False, i + 2
                continue
            i += 2 if c == "\\" else 1
            text = c != '"'
            continue
        if c == "#":
            return []
        if c == '"':
            text = True
        elif depth and c == "(":
            depth[-1] += 1
        elif depth and c == ")":
            if depth[-1] == 0:
                depth.pop()
                text = True
            else:
                depth[-1] -= 1
        elif m := re.compile(r"\.key\b").match(code, i):
            spans.append(m.span())
        i += 1
    return [] if text or depth else spans


def name_of(cmd):
    """The program that a command runs and its operands; None when it is not plain."""
    words = [w for w in cmd.words]
    while words and re.match(r"\w+\+?=", words[0].text):
        words.pop(0)
    while words and words[0].text in ("sudo", "command", "env", "nohup", "time", "rtk", "timeout", "nice"):
        wrap = words.pop(0).text
        if wrap == "timeout" and words and re.fullmatch(r"\d+[smh]?", words[0].text):
            words.pop(0)
        elif wrap == "nice" and words and re.match(r"-n?\d*$", words[0].text):
            del words[:1 + (words[0].text == "-n")]
    if not words:
        return "", []
    if words[0].dyn:
        return None, words[1:]
    return re.sub(r"^(/usr)?/bin/", "", words[0].text), words[1:]


def harmless_out(cmd):
    return all(re.fullmatch(r"/dev/null|[012]|-", w.text) for w in cmd.outs)


def shown(cmd):
    """The output of the command goes to the screen only, through text filters at most."""
    if cmd.inside:
        return False
    step = cmd
    while True:
        if not harmless_out(step):
            return False
        if not step.next:
            break
        step = step.next
        name, args = name_of(step)
        if name not in FILTERS or any(re.match(r"--(f|pre|comp)", w.text) for w in args):
            return False
    return all(shown(group) for group in cmd.groups)


def jq_filter(args):
    """The filter word of jq, when each option before it is known."""
    if any(re.match(r"-[a-zA-Z]*[fL]|--(from-file|args|jsonargs|library-path)", w.text) for w in args):
        return None
    i = 0
    while i < len(args) and args[i].text.startswith("-"):
        text = args[i].text
        if text in ("--arg", "--argjson", "--slurpfile", "--rawfile"):
            i += 3
        elif text == "--indent":
            i += 2
        elif re.fullmatch(r"-[acCejMnrRsS]+|--(raw-output|compact-output|null-input|slurp|sort-keys|exit-status|raw-input|join-output|tab)", text):
            i += 1
        else:
            return None
    return args[i] if i < len(args) else None


def pattern(args, name):
    """The pattern word of a search, when each option before it is known."""
    flags = "cFHiLlNnoqSsuvwx" if name == "rg" else "cEFHhiLlnoqRrsvwx"
    i, found = 0, None
    while i < len(args):
        text = args[i].text
        if re.fullmatch(r"-[ABCm]|--(include|exclude|exclude-dir)" if name != "rg" else r"-[ABCmgt]", text):
            i += 2
        elif re.fullmatch(f"-[{flags}]+|-[{flags}]*[ABCm][0-9]+|--(include|exclude|exclude-dir|color)=.*", text):
            i += 1
        elif text == "-e" or re.fullmatch(f"-[{flags}]+e", text):
            return args[i + 1:i + 2]
        elif text.startswith("-"):
            return []
        else:
            return args[i:i + 1]
    return []


def identities(args, name):
    """The key files that ssh or scp log in with."""
    bare, valued = ("46AaCfGgKkMNnqsTtVvXxYy", "BbcDEeFIiJLlmOopQRSWw") if name == "ssh" else ("346ABCOpqRrsTv", "cDFiJloPSX")
    found, i = [], 0
    while i < len(args):
        m = re.fullmatch(f"-[{bare}]*([{valued}])(.*)", args[i].text, re.S)
        if m:
            word, value = args[i], m.group(2)
            if not value:
                i += 1
                if i >= len(args):
                    break
                word, value = args[i], args[i].text
            if m.group(1) == "o":
                option = re.match(r"IdentityFile[= ]", value)
                value = value[option.end():] if option else ""
            elif m.group(1) != "i":
                value = ""
            if IDENTITY.fullmatch(value):
                found.append(word)
        elif not re.fullmatch(f"-[{bare}]+", args[i].text):
            break
        i += 1
    return found


def texts(cmd, args):
    """Everything that a command gets: operands, inputs and documents."""
    return [w.text for w in args + cmd.ins + cmd.docs]


def reads_only(name, text):
    """The command shows or sends a file that it names, and runs nothing from it."""
    if any(re.match(r"--(f|pre|comp)", t) for t in text):
        return False
    first = text[0] if text else ""
    return (name in QUIET or name == "git" and first in ("add", "status", "diff", "log", "rev-parse", "branch")
            or name == "gh" and first in ("pr", "issue", "api", "repo", "run", "release")
            or name == "sed" and first == "-n" and len(text) > 1 and bool(re.fullmatch(r"[\d,$; p]+", text[1]))
            or name == "rg" and not any(t.startswith("--") for t in text)
            or name in SHELLS and first == "-n" or name == "node" and first == "--check")


def inert(shell, nested=False):
    """The spans of the source that are text and not a file that the command opens."""
    spans = list(shell.comments)
    commands = [(c, *name_of(c)) for c in shell.commands]
    names = {name for _, name, _ in commands}
    known = QUIET | SEARCH | SHELLS | set(RUNS) | {"git", "gh", "ssh", "scp", "sed"}
    # A new meaning for a known name, or an output that goes elsewhere, makes every rule below wrong.
    if names & {"alias", "hash", "enable"} or shell.functions & known or any(name == "exec" and (c.ins or c.outs) for c, name, _ in commands):
        raise Unsure
    if any(re.match(r"PATH=", w.text) for c in shell.commands for w in c.words) and any(
            ("/" in w.text or w in c.outs) and w.text.rsplit("/", 1)[-1] in known - {""} for c, _, args in commands for w in args + c.outs):
        raise Unsure
    # Something here runs text that it gets, so no text is only text.
    feeds = names & {"eval", "source", ".", "xargs", "parallel"} or any(n in SHELLS and (not a or a[0].dyn or re.match(r"-[^nlc]", a[0].text)) for _, n, a in commands)
    talks = not nested and not shell.functions and not feeds
    globs = [w.text.rsplit("/", 1)[-1] for c, n, a in commands if n not in LISTS for w in a + c.ins if re.search(r"[*?\[]", w.text) and "/config.d/" not in w.text]

    def drop(word, parts=None):
        text = word.text
        for a, b in parts if parts is not None else [(0, len(text))]:
            for m in SECRET.finditer(text, a, b):
                spans.append((word.source(m.start()), word.source(m.end() - 1) + 1))

    def drop_text(word, listed=False):
        """A word that is printed, searched for or listed, unless a pattern elsewhere can open the file it names."""
        for name in re.findall(r"[\w.-]*(?:%s)[\w.-]*" % SECRET.pattern.replace("(", "(?:"), word.text):
            if any(fnmatchcase(name, g) for g in globs if listed or g != "*"):
                return
        drop(word)

    def names_it(base, text):
        return any(base in t or re.search(r"[*?\[]", t) and fnmatchcase(base, t.rsplit("/", 1)[-1]) for t in text)

    def users(cmd, target):
        """The other commands that can run or read the written file. None when that is not known."""
        base = target.rsplit("/", 1)[-1]
        if not re.fullmatch(r"[\w.+-]+", base) or "/dev/" in target or ".git" in target:
            return None
        if any(re.match(r"\w+\+?=", w.text) and base in w.text for c in shell.commands for w in c.words):
            return None
        found = []
        for other, name, args in commands:
            if other is cmd:
                continue
            text = texts(other, args)
            fixed = not any(re.search(r"[\0*?\[{]", t) for t in text)
            if not fixed and name is None or name in (".", "source", "eval", "xargs", "parallel", "find", "tar", "trap", "exec") or name == "cd" and any("/dev" in t for t in text):
                return None
            if name in SHELLS and text[:1] != ["-n"] and not re.fullmatch(r"[\w./~\0-]*[\w.-]", text[0] if args else "") or name in SHELLS and text[:1] and re.match(r"-[^n]", text[0]):
                return None
            name = name or "?"
            if name.rsplit("/", 1)[-1] == base or names_it(base, text) and not (reads_only(name, text) and shown(other)):
                found.append((name, text))
        return found

    def written(cmd, program, target):
        """What the program writes to the file stays text: nothing here runs it, or it is code that opens no secret file."""
        base = target.rsplit("/", 1)[-1]
        kind, found = base.rsplit(".", 1)[-1] if "." in base else "", users(cmd, target)
        if kind in LOOSE or found is None or any(n in SHELLS or n.rsplit("/", 1)[-1] == base for n, _ in found):
            return False
        if not found and quiet(cmd):
            return True
        return all(n in RUNS_TOO.get(CODE.get(kind), ()) for n, _ in found) and all(
            any(a <= m.start() and m.end() <= b for a, b in text_spans(text, kind)) for text in program.strings if SECRET.search(text) for m in SECRET.finditer(text))

    def quiet(cmd):
        """Every other command only shows or lists things."""
        return all(reads_only(n or "?", texts(c, a)) and not c.ins and not (c.inside and n in FILTERS) for c, n, a in commands if c is not cmd)

    def drop_code(word, lang, runs, cmd):
        """Program text. All of it is inert when each run opens known files only and nothing runs what it writes."""
        if word.dyn or OTHERS.search(word.text):
            return
        try:
            if lang == "py" and not nested and runs:
                if all(written(cmd, program, path) for program in [Python(word.text, argv) for argv in runs] for path in program.writes):
                    return drop(word)
        except Unsure:
            pass
        try:
            drop(word, code_spans(word.text, lang))
        except Unsure:
            pass

    def drop_script(word):
        if not word.dyn and not OTHERS.search(word.text):
            script = Shell(word.text)
            try:
                script.parse("", True)
                drop_nested(word, inert(script, True))
            except Unsure:
                pass

    def drop_nested(word, parts):
        spans.extend((word.source(a), word.source(b - 1) + 1) for a, b in parts if b > a)

    def drop_document(cmd, body, target):
        """A document that cat writes to a file."""
        base = target.rsplit("/", 1)[-1]
        kind = base.rsplit(".", 1)[-1] if "." in base else ""
        found = users(cmd, target)
        if found is None:
            return
        if not found and quiet(cmd):
            drop(body)
        elif not found and kind not in LOOSE | set(CODE):
            try:
                drop(body, text_spans(body.text, kind))
            except Unsure:
                pass
        elif kind in CODE and all(RUNS.get(n) == CODE[kind] and t and t[0].rsplit("/", 1)[-1] == base for n, t in found):
            drop_code(body, CODE[kind], [t for _, t in found], cmd)
        elif kind == "sh" and all(n in SHELLS and t[0].rsplit("/", 1)[-1] == base or n.rsplit("/", 1)[-1] == base for n, t in found):
            drop_script(body)

    for cmd, name, args in commands:
        text = [w.text for w in args]
        body = cmd.docs[0] if len(cmd.docs) == 1 and not cmd.ins else None
        if name == "jq":
            word = jq_filter(args)
            if word and not word.dyn:
                drop(word, jq_spans(word.text))
        elif name in RUNS:
            lang, i = RUNS[name], 0
            while i < len(text) and re.fullmatch(r"-[uBIsSE]+|--input-type=\w+", text[i]):
                i += 1
            if text[i:i + 1] in ((["-c"],) if lang == "py" else (["-e"], ["-p"])) and len(text) > i + 1:
                drop_code(args[i + 1], lang, [text[i:i + 1] + text[i + 2:]], cmd)
            elif body and (i == len(text) or text[i] == "-"):
                drop_code(body, lang, [text[i:] or ["-"]], cmd)
        elif name in SHELLS:
            if body and not args:
                drop_script(body)
            elif len(args) > 1 and re.fullmatch(r"-l?c", text[0]):
                drop_script(args[1])
        elif name in ("ssh", "scp"):
            for word in identities(args, name):
                drop(word)
        elif name in SAYS and talks and shown(cmd) and not text[:1] == ["-v"]:
            for word in args:
                drop_text(word)
        elif name in SEARCH and talks and shown(cmd):
            for word in pattern(args, name):
                drop_text(word)
        elif name in LISTS and talks and shown(cmd):
            for word in args:
                drop_text(word, True)
        elif name == "git" and text[:1] == ["commit"] and not nested and not feeds:
            for flag, word in zip(text, args[1:]):
                if re.fullmatch(r"-[a-z]*m|--message", flag):
                    drop(word)
        elif name == "gh":
            for flag, word in zip(text, args[1:]):
                if re.fullmatch(r"-[bt]|--(body|title|notes)", flag) and not nested and not feeds:
                    drop(word)
                elif flag in ("-q", "--jq") and not word.dyn:
                    drop(word, jq_spans(word.text))
        if name == "cat" and not args and body and len(cmd.outs) == 1 and not cmd.next and not cmd.inside and not nested and all(shown(g) for g in cmd.groups):
            drop_document(cmd, body, cmd.outs[0].text)
    return spans


def main():
    source = sys.stdin.buffer.read().decode("utf-8", "surrogateescape")
    if "\r" in source:
        sys.exit(3)
    shell = Shell(source)
    try:
        shell.parse("", False)
        spans = inert(shell)
    except (Unsure, RecursionError):
        sys.exit(3)
    out = list(source)
    for a, b in spans:
        out[a:b] = ["\n" if c == "\n" else "x" for c in out[a:b]]
    sys.stdout.buffer.write("".join(out).encode("utf-8", "surrogateescape"))


main()
PYTHON
