#!/usr/bin/env bash
# proof-text.sh -- a proof of done that stands in text and not in a file: the text of a pull request, the
# text a `gh pr create` or `gh pr merge` call gives, or the branch description (git config branch.<b>.description).
# Sourced by hooks/ship-gate.sh, which collects the texts, and by proof-ledger.sh, which judges them.
# The form is in docs/verification/README.md, "The proof as text". Text is data here: nothing in it is ever run.

# pt_section: stdin = a text, stdout = its `## Proof` part, or nothing. HTML comments are dropped: a form that
# only stands in a comment is not a proof. The part ends at the next heading of level 1 or 2, but not at one that
# says "negative control", because negctl.sh prints such a heading. A link to an image of this repo on GitHub
# becomes the path of the image, so the check can look for it in the commit.
pt_section() {
  env LC_ALL=C awk '
    { sub(/\r$/, "") }
    !cm && /^ ? ? ?(```|~~~)/ {
      m = $0; sub(/^ +/, "", m); c = substr(m, 1, 1); k = 1; while (substr(m, k, 1) == c) k++; k--
      if (!fence) { fence = k; fc = c } else if (c == fc && k >= fence && substr(m, k + 1) ~ /^[ \t]*$/) fence = 0
      if (on) print; next
    }
    fence { if (on) print; next }
    {
      out = ""; s = $0
      while (s != "") {
        if (cm) { e = index(s, "-->"); if (!e) break; s = substr(s, e + 3); cm = 0; continue }
        b = index(s, "<!--"); if (!b) { out = out s; break }
        if (b > 1 && substr(s, b - 1, 1) == "`") { out = out substr(s, 1, b + 3); s = substr(s, b + 4); continue }   # shown as code
        out = out substr(s, 1, b - 1); s = substr(s, b + 4); cm = 1
      }
      l = tolower(out)
      if (l ~ /^ ? ? ?##[ \t]+proof[ \t]*#*[ \t]*$/) { on = 1; next }
      if (l ~ /^ ? ? ?##?[ \t]/ && l !~ /negative control/) on = 0
      if (on) print out
    }' | env LC_ALL=C sed -E 's#\]\(https://github\.com/[^/() ]+/[^/() ]+/(blob|raw)/[^/() ]+/([^() ?]+)(\?raw=(true|1))?\)#](\2)#g'
}

# pt_commit: stdin = a proof part, stdout = the word after its last `Commit:`. A line outside a code block wins
# over one inside, which can be output of a run.
pt_commit() {
  env LC_ALL=C awk '
    /^ ? ? ?(```|~~~)/ { fence = !fence; next }
    tolower($0) ~ /^[ \t>*-]*commit[*]*:/ {
      v = $0; sub(/^[^:]*:/, "", v); gsub(/[`*]/, "", v); sub(/^[ \t]+/, "", v); sub(/[ \t].*/, "", v)
      if (v == "") next
      if (fence) inner = v; else outer = v
    }
    END { print (outer != "" ? outer : inner) }'
}

# pt_red: 0 when the proof part on stdin shows a red run, by its verdict or by its exit code.
pt_red() { grep -qiE '^[[:space:]>*-]*((Verdict|Result)[*]*:[[:space:]*]*RED|Exit[*]*:[[:space:]*`]*[1-9])'; }

# pt_changed_after <root> <base> <head> <sha>: the files the branch itself changed after <sha>, one per line. A plain
# merge of the default branch adds none; one that drops what the default branch did names the file. Returns 2 when <sha> is not a commit of base..head.
pt_changed_after() {
  local root="$1" base="$2" head="$3" sha c own
  sha="$(printf '%s' "$4" | tr 'A-F' 'a-f')"
  [[ $sha =~ ^[0-9a-f]{7,64}$ ]] || return 2
  c="$(git -C "$root" rev-parse -q --verify "$sha^{commit}" 2>/dev/null)" || return 2
  case "$c" in "$sha"*) ;; *) return 2 ;; esac   # a branch can have a name that looks like a hash
  git -C "$root" merge-base --is-ancestor "$c" "$head" 2>/dev/null || return 2
  ! git -C "$root" merge-base --is-ancestor "$c" "$base" 2>/dev/null || return 2
  # --remerge-diff names what a merge commit changed by hand; a git without it lists every file both sides touched
  own="$(git -C "$root" -c core.quotePath=false log --no-show-signature --remerge-diff --format= --name-only --no-renames "$c..$head" "^$base" 2>/dev/null)" \
    || own="$(git -C "$root" -c core.quotePath=false log --no-show-signature -c --format= --name-only --no-renames "$c..$head" "^$base" 2>/dev/null)" || return 2
  env LC_ALL=C comm -12 <(printf '%s\n' "$own" | env LC_ALL=C sort -u) \
    <({ git -C "$root" -c core.quotePath=false diff --name-only --no-renames --ignore-submodules=none "$c" "$head"
        git -C "$root" -c core.quotePath=false log --no-show-signature --merges --remerge-diff --format= --name-only --no-renames "$c..$head" "^$base"
      } 2>/dev/null | env LC_ALL=C sort -u) | sed '/^$/d'
}

# pt_from_command <dir> <command>: the text that a `gh pr create` or `gh pr merge` gives with --body-file or --body.
# Only a value that is written out counts: one with a variable or a substitution is known only when the shell runs it.
# A file counts only when nothing before the call, a cd apart, could write it first, and no later word names it: the
# gate reads it before the command runs. A relative path starts at <dir>. Standard input (`-`), a pipe or a device is not read.
pt_from_command() {
  local got f
  case "$2" in *--body*|*-F*|*-b*) ;; *) return 0 ;; esac
  got="$(printf '%s\n' "$2" | env LC_ALL=C awk '
    function endw() { if (inw) { w[++n] = wd; l[n] = lit }; wd = ""; inw = 0; lit = 1 }
    function take(kind, v, ok) { have[kind] = 1; val[kind] = v; good[kind] = ok }
    function endseg(   i, k, kind, len) {
      endw(); i = 1
      if (found) for (k = 1; k <= n; k++) if (w[k] == val["F"]) other = 1
      if (n && !found && w[1] != "cd" && !(w[1] ~ /(^|\/)gh$/)) other = 1
      while (i <= n && w[i] ~ /^[A-Za-z_][A-Za-z0-9_]*=/) i++
      if (!found && w[i] ~ /(^|\/)gh$/) {
        for (k = i + 1; k < n; k++) if (w[k] == "pr" && w[k + 1] ~ /^(create|new|merge)$/) break
        if (k < n) {
          found = 1
          for (k += 2; k <= n; k++) {
            if (w[k] == "--body-file" || w[k] == "-F") { k++; take("F", w[k], k <= n && l[k]) }
            else if (w[k] == "--body" || w[k] == "-b") { k++; take("T", w[k], k <= n && l[k]) }
            else if (match(w[k], /^(--body-file=|--body=|-F=?|-b=?)/)) {
              len = RLENGTH; kind = (w[k] ~ /^(--body-file|-F)/) ? "F" : "T"
              take(kind, substr(w[k], len + 1), l[k])
            }
          }
        }
      }
      for (k in w) delete w[k]
      n = 0
    }
    { s = (NR == 1 ? $0 : s "\n" $0) }
    END {
      len = length(s); lit = 1; q = ""
      for (i = 1; i <= len; i++) {
        c = substr(s, i, 1); nx = substr(s, i + 1, 1)
        if (q == "\047") { if (c == q) q = ""; else wd = wd c; continue }
        if (c == "$" || c == "`") lit = 0
        if (c == "\\") {
          i++
          if (nx == "\n") continue
          wd = wd ((q == "" || index("$`\"\\", nx)) ? nx : c nx); inw = 1; continue
        }
        if (q == "\"") { if (c == q) q = ""; else wd = wd c; continue }
        if (c == "\"" || c == "\047") { q = c; inw = 1; continue }
        if (c == "#" && !inw) { while (i < len && substr(s, i + 1, 1) != "\n") i++; continue }
        if (c == " " || c == "\t") { endw(); continue }
        if (c ~ /[;&|()<>\n]/) { endseg(); continue }
        if (c ~ /[*?{[]/) lit = 0
        wd = wd c; inw = 1
      }
      if (q != "") exit
      endseg()
      if (have["F"]) { if (good["F"] && !other) printf "F%s", val["F"] }
      else if (have["T"] && good["T"]) printf "T%s", val["T"]
    }')"
  case "$got" in
    T*) printf '%s' "${got#T}" ;;
    F*) f="${got#F}"
      case "$f" in ''|-) return 0 ;; \~/*) f="$HOME/${f#\~/}" ;; /*) ;; *) f="$1/$f" ;; esac
      [ ! -f "$f" ] || head -c 262144 "$f" 2>/dev/null ;;
  esac
  return 0
}

# pt_place <root>: where the repo wants its proofs, `place` in the table [docs.proof] of kit.toml (Repokit reads the
# same key), else of .kit.toml. Prints `text` (the default), `text-only` or `file`. Another value counts as the
# default and gives a note on stderr. Needs kit-config.sh.
pt_place() {
  local v
  v="$(_kit_toml_get "$1/kit.toml" docs.proof place)"
  [ -n "$v" ] || v="$(_kit_toml_get "$1/.kit.toml" docs.proof place)"
  case "$v" in \'*\') v="${v#?}"; v="${v%?}" ;; esac   # a TOML literal string
  case "$v" in
    text|text-only|file) ;;
    '') v=text ;;
    *) printf 'note: [docs.proof] place = "%s" is not text, text-only or file, so it counts as text.\n' "$(printf '%s' "${v:0:40}" | tr -d '[:cntrl:]')" >&2; v=text ;;
  esac
  printf '%s\n' "$v"
}
