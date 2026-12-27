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
        if (public_path(path) && (!moved || path ~ /^(\/|~|\$HOME|\$\{HOME\})/) && (path ~ /\.pub$/ || (verb == "cp" && path ~ /\/config$/))) {
          held[++lines] = "P:" path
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
    # hook it wrote. That is known only at the end, so all lines are held, in
    # their order: a body put after the next command would hide that command.
    delimiter {
      if ($0 == delimiter) delimiter = ""
      held[++lines] = "C:" $0; body[lines] = 1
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
      text = start == "" ? scan($0,0,1) : $0
      held[++lines] = "C:" text
    }
    END {
      if (long) exit 3
      PLAIN = simple(pending)
      if (pending != "") { text = open == "" ? scan(pending,0,1) : pending; held[++lines] = "C:" text }
      keep = other || pending != "" || (files && commits)
      for (i = 1; i <= lines; i++) if (keep || !(i in body)) print held[i]
      if (delimiter) exit 2
    }
  ')
  case $? in 0) ;; 3) printf '%s' "$1"; return ;; *) return 1 ;; esac
  # A public-looking path must never pass through a link to a private file.
  while IFS= read -r line; do
    case "$line" in
      P:*) normpath "${line#P:}"
           ! linked "$NORM" || return 1 ;;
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
#
# With "keys" as $2 it answers one question instead: can this command take in a
# *.key file? It prints "clear" only when each ".key" in the text is known data, and
# "key" when one is not, or when the text does not parse. Known data is a jq, grep, sed
# or awk program, a commit or gh message, echo text, a comment and a heredoc body.
# Data is not trusted when it can become a file name or a command: in $( ), or beside
# xargs, read or a shell. A body that may run is read as commands of its own. Only a body
# known to be code or prose gets the lighter test of names_file.
READERS='cat|less|more|head|tail|xxd|strings|od|tac|nl|base64|bat|hexdump|grep|egrep|fgrep|rg|sed|awk|gawk|cut|sort|uniq|diff|paste|rev'
printed_files() {
  printf '%s\n' "$1" | env LC_ALL=C awk -v readers="$READERS" -v keys="${2:-}" '
    BEGIN {
      KEY = "[.]key([^[:alnum:]_]|$)"
      harmless = "^(" readers "|tee|echo|printf|ls|cd|mkdir|wc|git|gh|jq|true|false|test|\\[|\\[\\[|pwd|touch|rm|cp|mv|tr|date|sleep|exit)$"
      call = "(^|[[:space:];&|(])(python[0-9.]*|node|bun|deno|ruby|perl|php)([[:space:]][^|<]*)?<<"
      into = "(>|tee)[^|;&>]*[.]"
      code = into "(jsx?|tsx?|[mc]js|vue|svelte|py|rb|go|rs|java|kt|swift|[ch]|cpp|cs|php|s?css|html|json)[\"\047]?([[:space:];&|]|$)"
      prose = into "(mdx?|txt)[\"\047]?([[:space:];&|]|$)"
      # A sed program of plain s, p, d and q commands. Others, such as r and e, read files.
      A = "([0-9]+|[$]|/([^/\\\\]|\\\\.)*/)"; A = "(" A "(," A ")?[[:space:]]*!?[[:space:]]*)?"
      n = split("/ [|] # ,", D, " ")
      for (i = 1; i <= n; i++) {
        c = D[i]; m = c == "[|]" ? "|" : c; t = "([^" m "\\\\]|\\\\.)*"
        C = C "s" c t c t c "[gpIi0-9]*|"
      }
      C = A "(" C "[pdq=])"
      sedsafe = "^[[:space:]]*" C "([[:space:]]*[;\n][[:space:]]*" C ")*[[:space:];]*$"
    }
    function reset() { verb = wrap = sh = val = skip = ""; prog = 0 }
    function add(x) { have = 1; buf = buf x; if (length(buf) > 500) flush() }
    function flush() { word = word buf; buf = "" }
    function push(k,    s) {
      flush()
      # Output of $( ) can become a file name, except inside a message.
      s = k == "(" && skip == "" ? strict[d] : (strict[d] || !message())
      strict[d + 1] = s
      d++; kind[d] = k; Q[d] = q; W[d] = word; H[d] = have; V[d] = verb; P[d] = prog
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
    # The word being built is echo text, a message or a pattern.
    function message() {
      return skip == "" && (verb ~ /^(echo|printf)$/ || val ~ /^[mt]/ || (verb ~ /^(git|gh)$/ && word ~ /^--(message|body|title)=$/))
    }
    # A ".key" in data: a hit now, or at the end when the command also runs such text.
    function data(w) { if (w ~ KEY) { if (strict[d]) hit = 1; else piped = mine = 1 } }
    # A jq program cannot open a file. Only its own strings can name one. Cut at the quotes,
    # each second part is a string, and with \( ) a short part between two can be one too.
    function jqdata(w,    i, n, part) {
      if (w !~ KEY) return
      gsub(/\\[(]/, "(", w); gsub(/\\./, "_", w)
      n = split(w, part, "\"")
      for (i = 2; i <= n; i++)
        if (part[i] ~ (i % 2 ? "^[[:alnum:]_.*/-]+[.]key$" : "(^|[^[:space:]|,(])" KEY)) data(part[i])
    }
    # A program that opens files or runs commands may do so with any name it is given.
    function program(w) {
      if (verb == "sed" ? w !~ sedsafe : w ~ /getline|system|ARGV|@|(^|[^|])[|]([^|]|$)/) { shell = 1; if (w ~ KEY) hit = 1 }
      else data(w)
    }
    # Read one word in its role: m message, t text, p program, j jq program, f anything else.
    function role(c, w) {
      if (c == "m") return
      if (c == "t") data(w)
      else if (c == "j") jqdata(w)
      else if (c == "p") program(w)
      else if (w ~ KEY) hit = 1
    }
    # A line of code or prose: does it use ".key" as the name of a file?
    function names_file(s,    l) {
      if (s !~ KEY) return 0
      l = tolower(s)
      return s ~ /[.]key["\047]/ || s ~ ("/[[:alnum:]_.@*?$-]*" KEY) ||
        s ~ ("<[[:space:]]*[\"\047]?[[:alnum:]_.$*?{}~/-]*" KEY) ||
        s ~ ("(^|[^[:alnum:]_.])(" readers "|cp|scp|ssh-keygen|openssl|source)[[:space:]].*" KEY) ||
        s ~ /^[[:space:]]*[^[:space:]]+[.]key[[:space:]]*$/ ||
        s ~ /(^|[[:space:];])[A-Za-z_][A-Za-z0-9_]*=[^[:space:]=]*[.]key([[:space:];]|$)/ ||
        s ~ ("(^|[[:space:];])for [A-Za-z0-9_]+ in .*" KEY) ||
        s ~ ("(^|[[:space:]])--?[A-Za-z][A-Za-z-]*[= ][^[:space:]]*" KEY) ||
        s ~ ("%[wWiI][^[:alnum:]].*" KEY) ||
        l ~ /system|spawn|popen|subprocess|exec/ || (s ~ /[.]key\140/ && l ~ /open|read|file|load/)
    }
    # Hold a heredoc line until the whole command is known. A document without quotes on
    # its delimiter runs its $( ) and backticks: one that is not closed on its line, or
    # that holds ".key", is a hit.
    function hold(s, id,    t) {
      body[id, ++size[id]] = s
      if (s ~ KEY) named[id] = 1
      if (literal[id]) return
      t = s; gsub(/\\./, "", t)
      while (length(t) <= 4096 && match(t, /[$][(][^()\140]*[)]|\140[^\140]*\140/)) {
        if (substr(t, RSTART, RLENGTH) ~ KEY) hit = 1
        if (substr(t, RSTART, RLENGTH) ~ /[(]case[[:space:]]/) live[id] = 1 # that ")" ends a pattern
        t = substr(t, 1, RSTART - 1) " " substr(t, RSTART + RLENGTH)
      }
      if (t ~ /[$][(]|\140/) live[id] = 1
      if (live[id] && s ~ KEY) hit = 1
    }
    # Key mode: give one word its role. An option takes a value only where the tool says
    # so: a value taken by mistake would turn a file into a pattern.
    function classify(w,    c, name) {
      if (skip != "") {
        c = skip; skip = ""
        if (c == ">" && mine && !err && w !~ /^([0-9]+|\/dev\/.*)$/) saved = 1
        if (c == "<" && strict[d]) shell = 1 # $(<list) gives names from a file
        if (c == "<<<") { data(w); if (w ~ KEY) spoken = flow = 1 }
        else if (c != "<<") role("f", w)
        else if (!sh && w !~ /^[0-9]/) {
          doc[++ids] = w; docs++; literal[ids] = quoted; runs[ids] = strict[d]
          c = d && !strict[d] ? V[d] : verb
          message_doc[ids] = c == "gh" || (c == "git" && (d ? P[d] : prog) == "m")
        }
        return
      }
      name = w; sub(/^.*\//, "", name)
      if (name ~ /^((ba|z|da|k|fi)?sh|ssh)$/) sh = shell = 1
      if (verb == "") {
        if (w ~ /^[A-Za-z_][A-Za-z0-9_]*=/ || w ~ /^(if|then|elif|else|while|until|do|done|fi|time|!|[{}])$/) { role("f", w); return }
        if (name ~ /^(xargs|parallel|eval|source|[.]|read|mapfile|readarray|su|cpio|kubectl|oc)$/) shell = 1
        if (w == "case" && d) hit = 1 # the ")" of a pattern would close the $( )
        if (name ~ /^(sudo|env|command|exec|nohup|nice|timeout|xargs|rtk)$/) { wrap = name; return }
        if (wrap && name !~ harmless && !sh) {
          if (w ~ /^-/ || w ~ /^[0-9.]+[smhd]?$/) { val = 1; role("f", w); return }
          # The value of an option, or already the program: "timeout 5 ./run.sh".
          if (val) { val = ""; unknown = 1; if (fed) shell = 1; role("f", w); return }
        }
        verb = name; val = ""; prog = name ~ /^(jq|[ef]?grep|rg|sed|g?awk)$/
        if (name !~ harmless) { unknown = 1; if (fed) shell = 1; if (strict[d]) flow = 1 } # it may open the names it gets
        if (strict[d] && name ~ ("^(" readers ")$")) shell = 1
        role("f", w)
        return
      }
      if (verb ~ /^(echo|printf)$/) {
        if (verb == "printf" && w ~ /^-v/) verb = "-" # sets a variable
        data(w); if (w ~ KEY) spoken = 1
        return
      }
      if (val != "") { c = substr(val, 1, 1); val = substr(val, 2); role(c, w); return }
      if (w == "--") { if (prog == 1) prog = 2; return }
      if (w ~ /^-/ && prog != 2) {
        if (verb == "jq") {
          if (w ~ /^--arg(json)?$/) val = "tt"
          else if (w ~ /^--(slurp|raw)file$/) val = "tf"
          else if (w == "--indent") val = "t"
          else if (w == "-L") val = "f"
          else if (w ~ /^(-[A-Za-z]*f|--from-file)$/) { val = "f"; prog = 0 }
        } else if (verb ~ /^([ef]?grep|rg)$/) {
          if (w ~ /^(-[A-Za-z]*e|--regexp)$/) { val = "t"; prog = 0 }
          else if (w ~ /^(-[A-Za-z]*f|--file)$/) { val = "f"; prog = 0 }
          else if (w ~ (verb == "rg" ? "^-[A-Za-z]*[ABCmgtTjMrE]$" : "^-[A-Za-z]*[ABCDdm]$") ||
            w ~ /^--(include|exclude|exclude-dir|glob|type|type-not|max-count|after-context|before-context)$/) val = "f"
          else if (w ~ /^(-[A-Za-z]*[ef]|--.*=)/ && w !~ /^--(include|exclude|exclude-dir|color|colour|glob|type)=/) prog = 0
        } else if (verb == "sed") {
          if (w ~ /^(-[A-Za-z]*e|--expression)$/) { val = "p"; prog = 0 }
          else if (w ~ /^(-[A-Za-z]*f|--file)$/) { val = "f"; prog = 0; shell = 1 }
          else if (w !~ /^-i/ && w ~ /^(-[A-Za-z]*[ef]|--.*=)/) { prog = 0; shell = 1 }
        } else if (verb ~ /^g?awk$/) {
          if (w ~ /^-[Fv]$/) val = "f"
          else if (w !~ /^-[Fv]/) { prog = 0; shell = 1 } # -f and others: the program is in a file
        } else if (verb == "git") {
          if (!prog && w ~ /^-[Cc]$/) val = "f"
          else if (prog == "m" && w ~ /^(-[a-z]*m|--message)$/) val = "m"
          else if (prog == "m" && w ~ /^(-[a-z]*m.|--message=)/) return
          else if (prog == "l" && w ~ /^(-S|-G|--grep)$/) val = "t"
          else if (prog == "l" && w ~ /^(-S.|-G.|--grep=)/) return
        } else if (verb == "gh") {
          if (w ~ /^(-b|--body|-t|--title|--notes)$/ || (prog == "api" && w ~ /^(-f|--raw-field)$/)) val = "m"
          else if (w ~ /^(-q|--jq)$/) val = "j"
          else if (w ~ /^--(body|title|notes)=/) return
          else if (w ~ /^--jq=/) { jqdata(w); return }
        }
        role("f", w)
        return
      }
      if (verb ~ /^(git|gh)$/) {
        if (!prog) prog = verb == "gh" ? w : (w ~ /^(commit|tag|merge|stash|notes)$/ ? "m" : (w == "log" ? "l" : "-"))
        if (verb == "git" && w == "grep" && prog == "-") { verb = "grep"; prog = 1; return }
      } else if (prog) {
        if (verb == "sed" && w == "") return # the empty suffix of sed -i on macOS
        prog = 0; role(verb == "jq" ? "j" : (verb ~ /^(sed|g?awk)$/ ? "p" : "t"), w)
        return
      }
      role("f", w)
    }
    function broken() { return q || d || docs }
    function verdict(    i, j, more) {
      # Text left open was read wrongly, or is broken. Both count as a hit.
      if (broken()) hit = 1
      do {
        more = 0
        for (i = 1; i <= ids && !hit; i++) {
          if (!named[i] || done[i] || message_doc[i] || !(shell || unknown || runs[i])) continue
          done[i] = more = 1
          if (sort_of[i] == "code" || (sort_of[i] == "prose" && !shell && !runs[i])) {
            for (j = 1; j <= size[i]; j++) if (names_file(body[i, j])) hit = 1
          } else {
            q = word = buf = ""; have = d = docs = fed = 0; reset()
            for (j = 1; j <= size[i]; j++) line(body[i, j])
            finish()
            if (broken()) hit = 1
          }
        }
      } while (more && !hit)
      if (piped && shell) hit = 1
      if (unknown && (saved || (spoken && flow))) hit = 1
      print hit ? "key" : "clear"
    }
    # One word ended: use it as a redirection target, the command name or an operand.
    function finish(    w, name) {
      if (!have) return
      flush(); w = word; word = ""; have = 0
      if (keys) { classify(w); return }
      if (verb == "-" && val && skip == "") { script[++scripts] = w; val = ""; return }
      w = substr(w, 1, 4096) # no path is longer
      if (skip != "") {
        if (skip == "<") show(w)
        else if (skip == "<<" && !sh && w !~ /^[0-9]/) { doc[++ids] = w; docs++ }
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
    function line(s,    i, c, m, n, t, tok, start, first) {
      if (docs) {
        i = ids - docs + 1 # the first open document
        t = s; sub(/^\t+/, "", t)
        if (s == doc[i] || t == doc[i]) docs--
        else if (keys) hold(s, i)
        return
      }
      if (keys && s ~ /hook|husky|alias/) unknown = 1 # git can run a file
      if (keys && s ~ /--files0-from|--batch|--stdin/) shell = 1 # names come from input
      start = s; first = ids
      gsub(/[\047"\\$\140 \t\r#<>();|&]/, "\n&\n", s)
      n = split(s, tok, "\n")
      for (i = m = 1; i <= n; i++) if (tok[i] != "") tok[m++] = tok[i]
      for (n = m; n <= m + 2; n++) tok[n] = ""
      n = m - 1
      for (i = 1; i <= n; i++) {
        c = tok[i]; t = tok[i + 1]
        if (q == "\047") { if (c == q) q = ""; else add(c); continue }
        if (c == "\\") { if (i == n) return; quoted = 1; add(t); i++; continue }
        if (q == "$") { if (c == "\047") q = ""; else add(c); continue }
        if (c == "$" && t == "(") { push(c); i++; continue }
        if (c == "\140") { if (d && kind[d] == c) pop(); else push(c); continue }
        if (q) { if (c == q) q = ""; else add(c); continue }
        if (c == "\047" || c == "\"") { q = c; have = quoted = 1 }
        else if (c == "$" && t == "\047") { q = c; have = 1; i++ }
        else if (c ~ /^[ \t\r]$/) finish()
        else if (c == "#" && !have) {
          # The view takes the quotes off a remote command, so this may be no comment.
          if (keys) for (; i <= n; i++) if (tok[i] ~ KEY) piped = 1
          break
        }
        else if (c == "<" || c == ">") {
          if (c == ">") flow = 1
          flush()
          err = word ~ /^[0-9]+$/
          if (err) { word = ""; have = 0 }
          finish(); skip = c
          if (c t tok[i + 2] == "<<<") { skip = keys ? "<<<" : ">"; i += 2 }
          else if (c t == "<<") {
            skip = "<<"; quoted = 0; i++
            if (tok[i + 1] ~ /^-/) { tok[i + 1] = substr(tok[i + 1], 2); if (tok[i + 1] == "") i++ }
          }
          else if (t == "&") { skip = ">"; i++ }
          else if (t ~ /^[>|]$/) i++
        }
        else if (c == "(") { finish(); push(c) }
        else if (c == ")") { if (d) pop(); else { finish(); reset() } }
        else if (c ~ /^[;|&]$/) {
          finish(); reset()
          fed = c == "|" && t != "|" && tok[i - 1] != "|"
          if (fed) flow = 1; else mine = 0
        }
        else add(c)
      }
      if (q) add("\n")
      else { finish(); reset(); if (n && tok[n] != "|") fed = mine = 0 }
      if (keys && ids > first && start !~ /[|].*(sh|xargs)/) {
        t = start ~ code || start ~ call ? "code" : (start ~ prose ? "prose" : "")
        for (i = first + 1; i <= ids; i++) sort_of[i] = t
      }
    }
    { line($0) }
    END {
      finish()
      if (keys) { verdict(); exit }
      for (j = 1; j <= scripts; j++) {
        q = word = buf = ""; have = d = docs = 0; reset()
        m = split(script[j], part, "\n")
        for (k = 1; k <= m; k++) line(part[k])
        finish()
      }
    }
  '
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
    # Check the remaining operands, including copies, key extraction and stdin.
    HIT=""
    if grep -qE '\b(cat|less|more|head|tail|xxd|strings|od|tac|nl|base64|bat|hexdump|rtk[[:blank:]]+read|cp|scp|ssh-keygen)\b|(^|[^[:alnum:]_./-])(/usr/bin/)?ssh[[:blank:]]|<' <<<"$CMD"; then
      if grep -qE '(\.ssh\b|id_(rsa|ed25519|ecdsa|dsa)|\.aws/|\.config/(gh|cloudflared)/|\.cloudflared/|\.gnupg/|\.git-credentials|\.pem\b|\.p12\b|\.kube/config|\.npmrc|\.codex/auth\.json)' <<<"$CMD"; then
        HIT=1
      # ".key" is also a property in code, so only the name of a file counts. A text
      # too long to read in time, or a failed scan, blocks.
      elif grep -qE '\.key\b' <<<"$CMD"; then
        [ "${#CMD}" -le 150000 ] && [ "$(printed_files "$CMD" keys)" = clear ] || HIT=1
      fi
    fi
    if [ -n "$HIT" ]; then
      log_block "Bash" "secret-read command"
      jq -cn '{decision:"block",reason:"secrets-guard: this command appears to read a secret file (ssh key / aws creds / .pem). Blocked. Read the value from an env var or a secrets manager instead."}'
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
