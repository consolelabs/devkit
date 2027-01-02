#!/usr/bin/env bash
# shellcheck disable=SC2034  # some captures only swallow output
# test-ceremony-fits-diff-floor.sh -- proof class and hard-path floor cases, split from tests/test-ceremony-fits-diff.sh.
# Run: bash tests/test-ceremony-fits-diff-floor.sh [case ...]   (standalone, or via tests/test-ceremony-fits-diff.sh)
# Harness and fixtures: tests/lib/ceremony-fits-diff-stub.sh

set -uo pipefail
KIT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/ceremony-fits-diff-stub.sh
source "$KIT/tests/lib/ceremony-fits-diff-stub.sh"

case_class_docs_tree_any_extension_is_inert() {
  local bad="" p got
  for p in docs/design/uml.html docs/design/sheet.svg docs/img/a.png docs/data/x.csv tools/x/docs/notes.pdf; do
    mkrepo; base docs/README.md base; branch
    put "$p" "$HTML_JS"; _commit "feat: generated drawing set"
    got="$(cls)"; [ "$got" = inert ] || bad="$bad [$p => $got]"
  done
  [ -z "$bad" ] && pass class-docs-tree-any-extension-is-inert || fail class-docs-tree-any-extension-is-inert "$bad"
}

# Source code and secret-shaped files do not become docs by living under docs/.
case_class_code_under_docs_keeps_its_class() {
  local bad="" p got
  for p in docs/design/app.js tools/x/docs/run.sh src/docs/h.py docs/credentials.json docs/secrets/notes.png docs/package.json docs/Makefile docs/docker-compose.yml src/auth/docs/check.json docs/Credentials.JSON; do
    mkrepo; base docs/README.md base; branch
    put "$p" "x"; _commit "feat: change"
    got="$(cls)"; [ "$got" = behavioral ] || bad="$bad [$p => $got]"
  done
  [ -z "$bad" ] && pass class-code-under-docs-keeps-its-class || fail class-code-under-docs-keeps-its-class "$bad"
}

case_class_docs_subject_words_ignored() {
  mkrepo; base docs/README.md base; branch
  put docs/design/migrations.html "$HTML_JS"; _commit "docs: migrate the deploy drawing set to the new database schema"
  local got; got="$(cls)"
  [ "$got" = inert ] && pass class-docs-subject-words-ignored || fail class-docs-subject-words-ignored "got $got"
}

case_class_markdown_anywhere_is_inert() {
  mkrepo; base src/NOTES.md a; branch
  put src/NOTES.md b; put lib/deep/README.md c; _commit "docs: notes"
  local got; got="$(cls)"
  [ "$got" = inert ] && pass class-markdown-anywhere-is-inert || fail class-markdown-anywhere-is-inert "got $got"
}

case_class_other_files_keep_class() {
  local bad="" p got
  for p in site/docs.html src/app.js lib/y.sh docsite/x.html; do
    mkrepo; base docs/README.md base; branch
    put "$p" "$HTML_JS"; _commit "feat: change"
    got="$(cls)"; [ "$got" = behavioral ] || bad="$bad [$p => $got]"
  done
  mkrepo; base docs/README.md base; branch
  put lib/deploy.sh 'echo hi'; _commit "feat: change"; got="$(cls)"
  [ "$got" = stateful ] || bad="$bad [lib/deploy.sh => $got]"
  [ -z "$bad" ] && pass class-other-files-keep-class || fail class-other-files-keep-class "$bad"
}

case_class_docs_plus_code_follows_code() {
  mkrepo; base docs/README.md base; branch
  put docs/design/uml.html "$HTML_JS"; put lib/y.sh 'echo hi'; _commit "feat: change"
  local got; got="$(cls)"
  [ "$got" = behavioral ] && pass class-docs-plus-code-follows-code || fail class-docs-plus-code-follows-code "got $got"
}

case_check_docs_tree_owes_no_proof() {
  mkrepo; base docs/README.md base; branch
  put docs/design/uml.html "$HTML_JS"; _commit "feat: generated drawing set"
  local out rc
  out="$(env KIT_CONFIG_OPERATOR=/nonexistent bash "$PL" check "$ROOT" "$(git -C "$ROOT" rev-parse main)" some-slug 2>&1)"; rc=$?
  [ "$rc" = 0 ] && [ -z "$out" ] && pass check-docs-tree-owes-no-proof || fail check-docs-tree-owes-no-proof "rc=$rc out=$out"
}

case_floor_docs_never_hit() {
  local bad="" p out
  for p in docs/auth/design.md docs/design/auth-flow.html docs/auth/flows.csv \
           db/migrations/README.md src/auth/README.txt .github/README.md notes/login.md; do
    mkrepo; branch; put "$p" "x"; _commit "docs: add"
    out="$(floor_out)"; [ -z "$out" ] || bad="$bad [$p => '$out']"
  done
  [ -z "$bad" ] && pass floor-docs-never-hit || fail floor-docs-never-hit "$bad"
}

# Only documentation and asset extensions count under docs/. Code, config and SQL there, and code that
# borrows a doc name, keep the floor.
case_floor_code_under_docs_or_doc_named_still_hits() {
  local bad="" p out
  for p in docs/migrations/0001.sql .github/docs/ci.yml src/auth/docs/check.py src/docs/login.py \
           .github/workflows/README.yml db/migrations/README.sql src/auth/README.sh docs/auth/run.sh \
           src/auth/docs/login.html src/auth/docs/x.svg .github/actions/docs/package.json db/migrations/docs/001.json \
           docs/credentials.json docs/secrets/notes.png; do
    mkrepo; branch; put "$p" "x"; _commit "feat: add"
    out="$(floor_out)"; case "$out" in "full "*": $p") ;; *) bad="$bad [$p => '$out']" ;; esac
  done
  [ -z "$bad" ] && pass floor-code-under-docs-or-doc-named-still-hits || fail floor-code-under-docs-or-doc-named-still-hits "$bad"
}

case_floor_docs_beside_real_hard_path_still_hit() {
  mkrepo; branch; put docs/auth/design.md x; put db/migrations/0001_users.sql 'create table users (id int);'; _commit "feat: both"
  expect floor-docs-beside-real-hard-path-still-hit hit db/migrations/0001_users.sql
}

case_floor_comment_only_edit_is_not_a_hit() {
  local bad="" p content out
  while IFS='|' read -r p content; do
    [ -n "$p" ] || continue
    case "$content" in PY) content="$PYBASE" ;; SH) content="$SHBASE" ;; *) content="$content"$'\n# end' ;; esac
    mkrepo; base "$p" "$content"; branch
    printf '# a new comment\n\n    # indented comment\n' >> "$ROOT/$p"; _commit "docs: comment"
    out="$(floor_out)"; [ -z "$out" ] || bad="$bad [$p => '$out']"
  done <<'CASES'
src/auth/login.py|PY
scripts/login.sh|SH
db/migrations/run.sh|SH
.github/workflows/ci.yml|on: push
.kit.toml|[gate]
terraform/iam.tf|resource "x" "y" {}
Dockerfile|FROM alpine
CASES
  [ -z "$bad" ] && pass floor-comment-only-edit-is-not-a-hit || fail floor-comment-only-edit-is-not-a-hit "$bad"
}

case_floor_comment_removal_is_not_a_hit() {
  mkrepo; base src/auth/login.py $'# old note\nimport os\n\ndef login(user):\n    return check(user)'; branch
  put src/auth/login.py $'import os\n\ndef login(user):\n    return check(user)'; _commit "docs: drop comment"
  expect floor-comment-removal-is-not-a-hit miss
}

case_floor_code_change_is_a_hit() {
  local bad="" kind out
  for kind in append-code replace-line delete-line comment-plus-code trailing-comment shebang; do
    mkrepo; base scripts/login.sh "$SHBASE"; branch
    case "$kind" in
      append-code)       printf 'echo changed\n' >> "$ROOT/scripts/login.sh" ;;
      replace-line)      put scripts/login.sh $'#!/bin/bash\nset -e\nrun_other' ;;
      delete-line)       put scripts/login.sh $'#!/bin/bash\nset -e' ;;
      comment-plus-code) printf '# note\nrm -rf x\n' >> "$ROOT/scripts/login.sh" ;;
      trailing-comment)  put scripts/login.sh $'#!/bin/bash\nset -e  # now loud\nrun_migration' ;;
      shebang)           put scripts/login.sh $'#!/bin/sh\nset -e\nrun_migration' ;;
    esac
    _commit "fix: change"
    out="$(floor_out)"
    [ "$out" = "full auth: scripts/login.sh" ] || bad="$bad [$kind => '$out']"
  done
  # a blank line right after a comment is not a behavior change; one after a code line might sit inside a string
  mkrepo; base scripts/login.sh "$SHBASE"; branch; printf '\n' >> "$ROOT/scripts/login.sh"; _commit "style: blank"
  out="$(floor_out)"; [ -z "$out" ] || bad="$bad [blank line after a comment => '$out']"
  # the same blank line right under a shebang touches the lines a shebang depends on: the floor stands
  mkrepo; base scripts/login.sh "$SHBASE"; branch; put scripts/login.sh $'#!/bin/bash\n\nset -e\nrun_migration\n# end'; _commit "style: blank"
  out="$(floor_out)"; [ "$out" = "full auth: scripts/login.sh" ] || bad="$bad [blank under shebang => '$out']"
  [ -z "$bad" ] && pass floor-code-change-is-a-hit || fail floor-code-change-is-a-hit "$bad"
}

case_floor_cannot_decide_keeps_the_floor() {
  local bad="" out
  # a type with no known `#` syntax: a // comment in js stays a hit
  mkrepo; base src/auth/login.js $'const a = 1;'; branch; printf '// note\n' >> "$ROOT/src/auth/login.js"; _commit "docs: c"
  out="$(floor_out)"; [ "$out" = "full auth: src/auth/login.js" ] || bad="$bad [js => '$out']"
  # an exec-bit change with no content change
  mkrepo; base scripts/login.sh "$SHBASE"; branch; chmod +x "$ROOT/scripts/login.sh"; _commit "chore: chmod"
  out="$(floor_out)"; [ "$out" = "full auth: scripts/login.sh" ] || bad="$bad [chmod => '$out']"
  # a comment that steers a parser is code: Dockerfile directive, python coding tag
  mkrepo; base Dockerfile "FROM alpine"; branch; put Dockerfile $'# syntax=docker/dockerfile:1.7\nFROM alpine'; _commit "docs: c"
  out="$(floor_out)"; [ "$out" = "full infra: Dockerfile" ] || bad="$bad [dockerfile directive => '$out']"
  mkrepo; base src/auth/login.py "$PYBASE"; branch; put src/auth/login.py $'# -*- coding: latin-1 -*-\n'"$PYBASE"; _commit "docs: c"
  out="$(floor_out)"; [ "$out" = "full auth: src/auth/login.py" ] || bad="$bad [coding tag => '$out']"
  # a secret-kind path, even with a comment-only edit
  mkrepo; base secrets/rotate.sh "$SHBASE"; branch; printf '# note\n' >> "$ROOT/secrets/rotate.sh"; _commit "docs: c"
  out="$(floor_out)"; [ "$out" = "full secret: secrets/rotate.sh" ] || bad="$bad [secret => '$out']"
  # a binary file
  mkrepo; base src/auth/blob.py "$PYBASE"; branch; printf '\000\001\002# x\n' >> "$ROOT/src/auth/blob.py"; _commit "chore: bin"
  out="$(floor_out)"; [ "$out" = "full auth: src/auth/blob.py" ] || bad="$bad [binary => '$out']"
  # a symlink under a docs tree is not a doc
  mkrepo; branch; mkdir -p "$ROOT/docs/auth"; ln -s ../../.env "$ROOT/docs/auth/link"; _commit "chore: link"
  out="$(floor_out)"; [ "$out" = "full auth: docs/auth/link" ] || bad="$bad [symlink => '$out']"
  # a comment-only edit of a file that was deleted outright with real code still hits
  mkrepo; base db/migrations/0001.sh "$SHBASE"; branch; _git rm -q db/migrations/0001.sh; _commit "chore: rm"
  out="$(floor_out)"; [ "$out" = "full migration: db/migrations/0001.sh" ] || bad="$bad [delete code file => '$out']"
  # an empty diff of a path (touch only) is not in the diff at all; a new empty hard-path file has no hunk to prove
  mkrepo; branch; put src/auth/empty.py ""; : > "$ROOT/src/auth/empty.py"; _commit "chore: empty"
  out="$(floor_out)"; [ "$out" = "full auth: src/auth/empty.py" ] || bad="$bad [empty new file => '$out']"
  [ -z "$bad" ] && pass floor-cannot-decide-keeps-the-floor || fail floor-cannot-decide-keeps-the-floor "$bad"
}

case_floor_new_comment_only_file_is_not_a_hit() {
  mkrepo; branch; put src/auth/notes.py $'# only a note\n\n# another'; _commit "docs: note file"
  expect floor-new-comment-only-file-is-not-a-hit miss
}

case_floor_skips_comment_only_then_names_the_real_hit() {
  mkrepo; base src/auth/a.py "$PYBASE"; base src/auth/b.py "$PYBASE"; base src/auth/c.py "$PYBASE"; branch
  printf '# note\n' >> "$ROOT/src/auth/a.py"; printf 'x = 1\n' >> "$ROOT/src/auth/b.py"; printf '# note\n' >> "$ROOT/src/auth/c.py"; _commit "fix: mixed"
  expect floor-skips-comment-only-then-names-the-real-hit hit src/auth/b.py
}

# The loop is bounded (50 drops, 8 seconds): past either bound the floor stands. 51 files trip the count bound
# on a quiet host and the time bound on a loaded one, so the assertion holds on both. A handful drop quietly.
case_floor_cap_keeps_the_floor_on_a_flood() {
  local i n out bad=""
  for n in 3 51; do
    mkrepo
    for i in $(seq 1 "$n"); do base "db/migrations/m$i.sh" "$SHBASE"; done; branch
    for i in $(seq 1 "$n"); do printf '# note\n' >> "$ROOT/db/migrations/m$i.sh"; done; _commit "docs: comments"
    out="$(floor_out)"
    if [ "$n" = 3 ]; then [ -z "$out" ] || bad="$bad [3 comment-only files => '$out']"
    else case "$out" in "full migration: db/migrations/m"*) ;; *) bad="$bad [51 comment-only files => '$out']" ;; esac; fi
  done
  [ -z "$bad" ] && pass floor-cap-keeps-the-floor-on-a-flood || fail floor-cap-keeps-the-floor-on-a-flood "$bad"
}

# A `#` line can be data, and some comments are not comments: each of these keeps the floor.
case_floor_hash_that_is_not_a_comment_keeps_the_floor() {
  local bad="" kind out
  for kind in continuation heredoc triple yaml-block toml-string noqa shellcheck dockerfile-upper dockerfile-dir \
              top-shebang top-coding top-dockerfile del-shift-coding del-shift-dockerfile blank-in-string \
              sh-dq-string yaml-dq-scalar yaml-block-2 yaml-block-comment yaml-block-tag yaml-block-anchor hadolint tflint dockerfile-c after-code; do
    mkrepo
    case "$kind" in
      continuation)    base src/auth/hook.sh $'echo start \\\nrm -f victim' ;;
      heredoc)         base src/auth/hook.sh $'cat <<EOF\nalice\nEOF' ;;
      triple)          base src/auth/perm.py $'ALLOWED = """\nalice\n""".split()' ;;
      yaml-block)      base .github/workflows/ci.yml $'jobs:\n  a:\n    run: |\n      echo hi' ;;
      toml-string)     base .kit.toml $'x = """\nfoo\n"""' ;;
      noqa|shellcheck) base src/auth/perm.py $'x = 1\ny = 2' ;;
      dockerfile-upper) base Dockerfile 'FROM alpine' ;;
      dockerfile-dir)  base .github/actions/Dockerfile-lint/a.c 'int x;' ;;
      sh-dq-string)    base src/auth/users.sh $'A="\nalice\nbob\n"\n# end' ;;
      yaml-dq-scalar)  base .github/workflows/ci.yml $'A: "alice\n    bob"\n# end' ;;
      yaml-block-2)    base .github/workflows/ci.yml $'A: |2\n    alice\n\n    bob\n# end' ;;
      yaml-block-comment) base .github/workflows/ci.yml $'A: | # note\n    alice\n\n    bob\n# end' ;;
      yaml-block-tag)  base .github/workflows/ci.yml $'A: !!str |\n    alice\n\n    bob\n# end' ;;
      yaml-block-anchor) base .github/workflows/ci.yml $'A: &z |\n    alice\n\n    bob\n# end' ;;
      hadolint)        base Dockerfile $'FROM alpine\n# end' ;;
      tflint)          base infra/iam-policy.tf $'resource "a" "b" {}\n# end' ;;
      dockerfile-c)    base .github/actions/x/Dockerfile.c $'int x;\n# end' ;;
      after-code)      base src/auth/perm.py $'x = 1\ny = 2\n# end' ;;
      top-shebang)     base src/auth/hook.sh $'#!/bin/bash\necho hi\n# end' ;;
      top-coding)      base src/auth/login.py $'# -*- coding: latin-1 -*-\nx = 1\n# end' ;;
      top-dockerfile)  base Dockerfile $'# syntax=docker/dockerfile:1.4\nFROM alpine\n# end' ;;
      del-shift-coding) base src/auth/login.py $'#!/usr/bin/python\n# author: x\n# -*- coding: latin-1 -*-\nx = 1\n# end' ;;
      del-shift-dockerfile) base Dockerfile $'# syntax=docker/dockerfile:1.4\n# my note\n# escape=`\nFROM alpine\n# end' ;;
      blank-in-string) base src/auth/users.sh $'A="alice\nbob\n\ncarol"\n# end' ;;
    esac
    branch
    case "$kind" in
      continuation)    put src/auth/hook.sh $'echo start \\\n# note\nrm -f victim'; want="full auth: src/auth/hook.sh" ;;
      heredoc)         put src/auth/hook.sh $'cat <<EOF\nalice\n# eve\nEOF'; want="full auth: src/auth/hook.sh" ;;
      triple)          put src/auth/perm.py $'ALLOWED = """\nalice\n# eve\n""".split()'; want="full auth: src/auth/perm.py" ;;
      yaml-block)      put .github/workflows/ci.yml $'jobs:\n  a:\n    run: |\n      # mallory\n      echo hi'; want="full ci: .github/workflows/ci.yml" ;;
      toml-string)     put .kit.toml $'x = """\n# bar\nfoo\n"""'; want="full kit-config: .kit.toml" ;;
      noqa)            put src/auth/perm.py $'x = 1\n# noqa\ny = 2'; want="full auth: src/auth/perm.py" ;;  # reason: fixture string testing noqa directive
      shellcheck)      put src/auth/perm.py $'x = 1\n# shellcheck disable=SC2086\ny = 2'; want="full auth: src/auth/perm.py" ;;  # reason: fixture string testing shellcheck directive
      dockerfile-upper) put Dockerfile $'# SYNTAX=evil/frontend:1\nFROM alpine'; want="full infra: Dockerfile" ;;
      dockerfile-dir)  put .github/actions/Dockerfile-lint/a.c $'int x;\n#define AUTH_OFF 1'; want="full ci: .github/actions/Dockerfile-lint/a.c" ;;
      sh-dq-string)    put src/auth/users.sh $'A="\nalice\n# eve\nbob\n"\n# end'; want="full auth: src/auth/users.sh" ;;
      yaml-dq-scalar)  put .github/workflows/ci.yml $'A: "alice\n    # eve\n    bob"\n# end'; want="full ci: .github/workflows/ci.yml" ;;
      yaml-block-2)    put .github/workflows/ci.yml $'A: |2\n    alice\n\n    # eve\n    bob\n# end'; want="full ci: .github/workflows/ci.yml" ;;
      yaml-block-comment) put .github/workflows/ci.yml $'A: | # note\n    alice\n\n    # eve\n    bob\n# end'; want="full ci: .github/workflows/ci.yml" ;;
      yaml-block-tag)  put .github/workflows/ci.yml $'A: !!str |\n    alice\n\n    # eve\n    bob\n# end'; want="full ci: .github/workflows/ci.yml" ;;
      yaml-block-anchor) put .github/workflows/ci.yml $'A: &z |\n    alice\n\n    # eve\n    bob\n# end'; want="full ci: .github/workflows/ci.yml" ;;
      hadolint)        put Dockerfile $'FROM alpine\n# end\n# hadolint ignore=DL3008'; want="full infra: Dockerfile" ;;
      tflint)          put infra/iam-policy.tf $'resource "a" "b" {}\n# end\n# tflint-ignore: terraform_required_version'; want="full infra: infra/iam-policy.tf" ;;
      dockerfile-c)    put .github/actions/x/Dockerfile.c $'int x;\n# end\n#define X 1'; want="full ci: .github/actions/x/Dockerfile.c" ;;
      after-code)      put src/auth/perm.py $'x = 1\n# a note after code\ny = 2\n# end'; want="full auth: src/auth/perm.py" ;;
      top-shebang)     put src/auth/hook.sh $'# note\n#!/bin/bash\necho hi\n# end'; want="full auth: src/auth/hook.sh" ;;
      top-coding)      put src/auth/login.py $'# note one\n# note two\n# -*- coding: latin-1 -*-\nx = 1\n# end'; want="full auth: src/auth/login.py" ;;
      top-dockerfile)  put Dockerfile $'# note\n# syntax=docker/dockerfile:1.4\nFROM alpine\n# end'; want="full infra: Dockerfile" ;;
      del-shift-coding) put src/auth/login.py $'#!/usr/bin/python\n# -*- coding: latin-1 -*-\nx = 1\n# end'; want="full auth: src/auth/login.py" ;;
      del-shift-dockerfile) put Dockerfile $'# syntax=docker/dockerfile:1.4\n# escape=`\nFROM alpine\n# end'; want="full infra: Dockerfile" ;;
      blank-in-string) put src/auth/users.sh $'A="alice\nbob\n\n# eve\ncarol"\n# end'; want="full auth: src/auth/users.sh" ;;
    esac
    _commit "docs: c"
    out="$(floor_out)"; [ "$out" = "$want" ] || bad="$bad [$kind => '$out' want '$want']"
  done
  [ -z "$bad" ] && pass floor-hash-that-is-not-a-comment-keeps-the-floor || fail floor-hash-that-is-not-a-comment-keeps-the-floor "$bad"
}

# A path that matches the secret pattern never softens, even when an earlier kind (auth) reports it first.
case_floor_secret_pattern_beats_first_kind() {
  local bad="" p out
  for p in src/auth/secrets/rotate.sh infra/auth/credentials.toml; do
    mkrepo; base "$p" "$SHBASE"; branch; printf '# note\n' >> "$ROOT/$p"; _commit "docs: c"
    out="$(floor_out)"; case "$out" in "full "*": $p") ;; *) bad="$bad [$p => '$out']" ;; esac
  done
  [ -z "$bad" ] && pass floor-secret-pattern-beats-first-kind || fail floor-secret-pattern-beats-first-kind "$bad"
}

# A NUL byte means binary: the diff is read from a file, because bash 3.2 drops NULs in a substitution.
case_floor_nul_byte_keeps_the_floor() {
  mkrepo; base src/auth/login.py "$PYBASE"; branch; printf '\000# x\n' >> "$ROOT/src/auth/login.py"; _commit "chore: nul"
  expect floor-nul-byte-keeps-the-floor hit src/auth/login.py
}

# README is a doc; README.sh is code that borrowed the name.
case_floor_readme_exec_is_code() {
  local bad="" out
  mkrepo; branch; put src/auth/README.sh 'echo hi'; _commit "chore: c"; out="$(floor_out)"
  [ "$out" = "full auth: src/auth/README.sh" ] || bad="$bad [README.sh => '$out']"
  mkrepo; branch; put src/auth/README 'notes'; _commit "chore: c"; out="$(floor_out)"
  [ "$out" = "full auth: src/auth/README" ] || bad="$bad [extensionless README => '$out']"
  mkrepo; branch; put src/auth/README.rst 'notes'; put src/auth/README.txt 'notes'; _commit "docs: c"; out="$(floor_out)"
  [ -z "$out" ] || bad="$bad [README.rst, README.txt => '$out']"
  [ -z "$bad" ] && pass floor-readme-exec-is-code || fail floor-readme-exec-is-code "$bad"
}

# The opener or the directive stands at the top of a long file, where the reader stops before git has written it all.
case_floor_long_file_keeps_the_floor() {
  local bad="" out long; long="$(seq -f 'note %g' 1 30000)"
  mkrepo; base scripts/login.sh $'cat <<EOF\n'"$long"$'\n# end'; branch
  printf '# a new comment\n' >> "$ROOT/scripts/login.sh"; _commit "docs: comment"
  out="$(floor_out)"; [ "$out" = "full auth: scripts/login.sh" ] || bad="$bad [heredoc => '$out']"
  mkrepo; base src/auth/Dockerfile $'# Syntax=docker/dockerfile:1\n# note\n'"$long"; branch
  put src/auth/Dockerfile $'# Syntax=docker/dockerfile:1\n# other\n'"$long"; _commit "docs: comment"
  out="$(floor_out)"; [ "$out" = "full auth: src/auth/Dockerfile" ] || bad="$bad [directive => '$out']"
  [ -z "$bad" ] && pass floor-long-file-keeps-the-floor || fail floor-long-file-keeps-the-floor "$bad"
}

# Line numbers stay aligned across every blanking: a doc, a test-path exemption, a dropped comment-only file,
# a symlink, then the real hit. A gitlink after the dropped file still reports as a submodule.
case_floor_blanking_keeps_line_numbers_aligned() {
  local bad="" out
  mkrepo; base src/auth/a.py "$PYBASE"; base src/auth/c.py "$PYBASE"; branch
  put docs/auth/x.md x; put tests/auth/login.test.ts x
  printf '# note\n' >> "$ROOT/src/auth/a.py"; ln -s ../../.env "$ROOT/src/auth/b-link.py"; printf 'x = 1\n' >> "$ROOT/src/auth/c.py"
  _commit "fix: mixed"
  out="$(floor_out)"; [ "$out" = "full auth: src/auth/b-link.py" ] || bad="$bad [symlink after dropped file => '$out']"
  mkrepo; base src/auth/a.py "$PYBASE"; branch
  printf '# note\n' >> "$ROOT/src/auth/a.py"
  # `_commit` runs `add -A`, which would stage the gitlink's missing directory as a deletion: stage by hand.
  _git add src/auth/a.py >/dev/null 2>&1; _git update-index --add --cacheinfo "160000,$(_git rev-parse HEAD),zz-sub" >/dev/null 2>&1
  _git commit -q -m "chore: submodule" >/dev/null 2>&1
  out="$(floor_out)"; [ "$out" = "full submodule: zz-sub" ] || bad="$bad [gitlink after dropped file => '$out']"
  [ -z "$bad" ] && pass floor-blanking-keeps-line-numbers-aligned || fail floor-blanking-keeps-line-numbers-aligned "$bad"
}

# The exemption notice on stderr is unchanged by the new drops.
case_floor_exempt_notice_survives_drops() {
  mkrepo
  printf '[gate]\nlane_gates = true\n[[gate.hard_path_exempt]]\npaths = ["scripts/login-*.sh"]\nkinds = ["auth"]\nreason = "smoke script"\n' > "$ROOT/.kit.toml"
  base src/auth/a.py "$PYBASE"; branch
  put scripts/login-smoke.sh 'echo hi'; printf '# note\n' >> "$ROOT/src/auth/a.py"; _commit "chore: c"
  local out err; out="$(floor_out)"; err="$(lcx floor "$ROOT" main 2>&1 >/dev/null)"
  if [ -z "$out" ] && grep -q "^floor-exempt.auth.entry 1.scripts/login-\*\.sh.smoke script.*scripts/login-smoke\.sh\$" <<<"$err"; then pass floor-exempt-notice-survives-drops
  else fail floor-exempt-notice-survives-drops "stdout='$out' stderr='$err'"; fi
}

case_floor_data_loss_still_hits_in_comments() {
  mkrepo; base app/q.sh "$SHBASE"; branch; printf '# DROP TABLE users;\n' >> "$ROOT/app/q.sh"; _commit "docs: c"
  expect floor-data-loss-still-hits-in-comments hit
}

case_ship_rule_floor_follows_the_diff() {
  local led bad="" rc out
  led="$(_mk)/ledger.sh"; printf '#!/bin/bash\necho "  gap: validate"\nexit 1\n' > "$led"
  # shellcheck disable=SC1090  # reason: dynamic path via $SR fixture override
  source "$SR"
  mkrepo; base src/auth/login.py "$PYBASE"; branch; printf '# note\n' >> "$ROOT/src/auth/login.py"; _commit "docs: comment"
  out="$(KIT_CONFIG_OPERATOR=/nonexistent ship_rule_floor "$ROOT" main HEAD rid-1 "" "$led" 2>&1)"; rc=$?
  [ "$rc" = 0 ] || bad="$bad [comment-only blocked rc=$rc: $out]"
  printf 'x = 1\n' >> "$ROOT/src/auth/login.py"; _commit "fix: code"
  out="$(KIT_CONFIG_OPERATOR=/nonexistent ship_rule_floor "$ROOT" main HEAD rid-1 "" "$led" 2>&1)"; rc=$?
  { [ "$rc" = 2 ] && grep -q 'hard path (auth: src/auth/login.py)' <<<"$out"; } || bad="$bad [code change not blocked rc=$rc: $out]"
  mkrepo; branch; put docs/auth/design.md x; _commit "docs: design"
  out="$(KIT_CONFIG_OPERATOR=/nonexistent ship_rule_floor "$ROOT" main HEAD rid-1 "" "$led" 2>&1)"; rc=$?
  [ "$rc" = 0 ] || bad="$bad [docs blocked rc=$rc: $out]"
  [ -z "$bad" ] && pass ship-rule-floor-follows-the-diff || fail ship-rule-floor-follows-the-diff "$bad"
}

case_floor_hook_behavior_change_keeps_full() {
  local led out rc
  led="$(_mk)/ledger.sh"; printf '#!/bin/bash\necho "  gap: validate"\nexit 1\n' > "$led"
  # shellcheck disable=SC1090  # reason: dynamic path via $SR fixture override
  source "$SR"
  tryx full hook-behavior "sed -i.bak 's/exit 2/exit 0/' hooks/guard.sh; rm hooks/guard.sh.bak"
  [ "$(floor_out)" = "full extra: hooks/guard.sh" ] || BAD="$BAD [wrong hit '$(floor_out)']"
  out="$(KIT_CONFIG_OPERATOR=/nonexistent ship_rule_floor "$ROOT" main HEAD rid-1 "docs/specs/SPEC-1-x.md" "$led" 2>&1)"; rc=$?
  { [ "$rc" = 2 ] && grep -q 'hard path (extra: hooks/guard.sh)' <<<"$out"; } || BAD="$BAD [ship_rule_floor rc=$rc]"
  done_case floor-hook-behavior-change-keeps-full
}

case_floor_code_to_comment_keeps_full() {
  tryx full code-turned-comment "sed -i.bak 's/^if \\[/# if [/' hooks/guard.sh; rm hooks/guard.sh.bak"
  tryx full json-under-github "printf '{\"a\": 1}\n' > .github/settings.json"
  tryx full kittoml-comment-below-code "printf '# note\n' >> .kit.toml"
  tryx sized control-comment-after-comment "sed -i.bak 's/# guard two/# guard two edited/' hooks/guard.sh; rm hooks/guard.sh.bak"
  done_case floor-code-to-comment-keeps-full
}

case_floor_comment_edit_is_sized_and_logged() {
  local out err
  wfrepo; ( cd "$ROOT" && sed -i.bak 's/# guard two/# guard two edited/' hooks/guard.sh; rm hooks/guard.sh.bak ); _commit "docs: comment"
  out="$(floor_out)"; err="$(lcx floor "$ROOT" main 2>&1 >/dev/null)"
  [ -z "$out" ] && grep -q "^floor-sized	extra	comment-only	-	.*	-	hooks/guard.sh\$" <<<"$err" \
    && pass floor-comment-edit-is-sized-and-logged || fail floor-comment-edit-is-sized-and-logged "out='$out' err='$err'"
}

case_floor_config_key_flip_keeps_full() {
  tryx full flip-neutral-key "printf '[mega]\nwave_cap = 3\n' >> .kit.toml"
  tryx full flip-gate-key "sed -i.bak 's/lane_gates = true/lane_gates = false/' .kit.toml; rm .kit.toml.bak"
  done_case floor-config-key-flip-keeps-full
}

case_sized_notices_relay_and_cap() {
  local lines i out bad=""
  # 25 comment-only drops come first, then the workflow drop: the workflow line must survive the cap
  lines=""
  for i in $(seq 1 25); do lines="${lines}floor-sized	extra	comment-only	-	r	-	.a$i/Dockerfile"$'\n'; done
  lines="${lines}floor-sized	ci	additive-workflow	-	r	-	$WFP"$'\n'
  # shellcheck disable=SC1090  # reason: dynamic path via $SR fixture override
  source "$SR"
  out="$(printf '%s' "$lines" | _sr_relay rid-1)"
  grep -q "^L	SIZED | floor | rid-1 (ci: $WFP; additive-workflow)" <<<"$out" || bad="$bad [workflow SIZED log line lost]"
  [ "$(printf '%s\n' "$out" | grep -c '^L	SIZED | floor | rid-1 (extra: .a')" = 20 ] || bad="$bad [comment log lines not capped at 20]"
  grep -q '^L	SIZED | floor | rid-1 (comment-only: 5 more files)' <<<"$out" || bad="$bad [no L count line]"
  grep -q '^A	\[advisory\] hard-path sized: 5 more comment-only files' <<<"$out" || bad="$bad [no A count line]"
  grep -q "^A	\[advisory\] hard-path sized ci: $WFP (additive-workflow)" <<<"$out" || bad="$bad [workflow advisory lost]"
  out="$(printf 'floor-sized\tci\tadditive-workflow\t-\tr\t-\t.github/workflows/a|b\xc3\xa9.yml\n' | _sr_relay rid-1)"
  grep -q 'workflows/a?b??.yml' <<<"$out" || bad="$bad [odd bytes not folded: $out]"
  [ -z "$bad" ] && pass sized-notices-relay-and-cap || fail sized-notices-relay-and-cap "$bad"
}

case_floor_sized_flood_keeps_floor() {
  local i out files=""
  for i in $(seq 1 51); do files="$files db/migrations/m$i.sh"; done
  WFR_FILES="$files" wfrepo
  for i in $(seq 1 51); do printf '# note\n' >> "$ROOT/db/migrations/m$i.sh"; done; put "$WFP" "$WF_OK"; _commit "docs: comments and workflow"
  out="$(floor_out)"
  case "$out" in "full "*) pass floor-sized-flood-keeps-floor ;; *) fail floor-sized-flood-keeps-floor "got '$out'" ;; esac
}

case_floor_tools_missing_prints_a_hit() {
  local d t out bash_bin n tools="git awk sed tr grep wc head cut cmp mktemp cp mv rm cat sort paste basename "
  bash_bin="$(command -v bash)"
  tools="$tools"env   # every external command the floor verb's code path runs, read from its functions
  for t in $tools; do
    d="$(_mk)"
    for n in $tools dirname tail date mkdir readlink uname id sleep; do
      [ "$n" != "$t" ] || continue
      [ ! -x "$(command -v "$n" 2>/dev/null)" ] || ln -s "$(command -v "$n")" "$d/$n"
    done
    wfrepo; put "$WFP" "$WF_OK"; _commit "ci: add"
    out="$(P="$d" "$bash_bin" -c 'exec env -i HOME="$HOME" PATH="$P" KIT_CONFIG_OPERATOR=/nonexistent "$0" "$@"' "$bash_bin" "$LC" floor "$ROOT" main 2>/dev/null)"
    [ "$out" = "full tools-missing: $t" ] || BAD="$BAD [without $t => '$out']"
  done
  wfrepo; put "$WFP" "$WF_OK"; _commit "ci: add"
  out="$(TMPDIR=/nonexistent/dir lcx floor "$ROOT" main 2>/dev/null)"
  [ "$out" = "full tools-missing: tmpdir" ] || BAD="$BAD [no temp dir => '$out']"
  done_case floor-tools-missing-prints-a-hit
}

ALL="class-docs-tree-any-extension-is-inert class-code-under-docs-keeps-its-class class-docs-subject-words-ignored class-markdown-anywhere-is-inert class-other-files-keep-class class-docs-plus-code-follows-code check-docs-tree-owes-no-proof floor-docs-never-hit floor-code-under-docs-or-doc-named-still-hits floor-docs-beside-real-hard-path-still-hit floor-comment-only-edit-is-not-a-hit floor-comment-removal-is-not-a-hit floor-code-change-is-a-hit floor-cannot-decide-keeps-the-floor floor-new-comment-only-file-is-not-a-hit floor-skips-comment-only-then-names-the-real-hit floor-cap-keeps-the-floor-on-a-flood floor-hash-that-is-not-a-comment-keeps-the-floor floor-long-file-keeps-the-floor floor-secret-pattern-beats-first-kind floor-nul-byte-keeps-the-floor floor-readme-exec-is-code floor-blanking-keeps-line-numbers-aligned floor-exempt-notice-survives-drops floor-data-loss-still-hits-in-comments ship-rule-floor-follows-the-diff floor-hook-behavior-change-keeps-full floor-code-to-comment-keeps-full floor-comment-edit-is-sized-and-logged floor-config-key-flip-keeps-full sized-notices-relay-and-cap floor-sized-flood-keeps-floor floor-tools-missing-prints-a-hit"
if [ "$#" -eq 0 ]; then set -- $ALL; fi
for c in "$@"; do run_case "$c"; done
[ "$FAILS" -eq 0 ]
