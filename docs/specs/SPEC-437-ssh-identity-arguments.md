# SSH identity operands in secret checks

Status: SHIPPED
Lane: full
Depth: standard (a bounded change to two existing checks with inert command fixtures)
Type: bug
File: `docs/specs/SPEC-437-ssh-identity-arguments.md`

## Problem

The Bash hook pairs a reader anywhere with a secret path anywhere. The runtime adapter separately replays paths as file reads. Both can block a harmless read when SSH uses a key for authentication. The Bash hook also misses SCP transfers, key input redirects and key extraction.

## Picture

```
Bash command -> classify each operand -> reader and transfer checks
                                      -> runtime path checks
```

## Design

design-bearing: yes

The pinned guard computes one view for both layers. The adapter requests the existing path checks with `--check-paths`. The helper lives inside that guard so no external helper can go missing or change independently of the checksum. On a helper error, log only the failure class and return a structured denial. Never evaluate shell text, open a key or log command contents.

Recognize ssh and scp at the start of a command and in a remote command. Parse separate and attached -i and -o IdentityFile arguments, including quoted spaces. Allow simple options, ports, grouped switches, and literal socket selectors. Stop at the first positional argument or unsupported option. Reject parent traversal and protected credential directories. Keep private directories, keys with key or PEM extensions, and every later use of a key visible.

The literal options before an identity are `-4 -6 -q -v -T -n` and `-p` with a port for ssh, and `-4 -6 -q -v -r -p` and `-P` with a port for scp, separate or grouped, plus `-o`. Any other option before the identity, such as `-t`, `-N`, `-C`, `-A`, `-l`, `-J` or scp `-O`, leaves the key visible, so the command is blocked. Leading variable assignments before the command are skipped.

End the ssh arguments at the first unquoted `;`, `|`, `&`, `<`, `>`, `)` or backtick. The quote tracking does not follow a substitution nested inside double quotes, so a crafted quote inside one can move the split point. Unquote the arguments once as the remote command, and scan the rest as local text with its quotes kept. Neither part drops literals, so a harmless local echo after ssh can block. Join a line that ends in an odd number of backslashes outside single quotes, ANSI-C quotes and comments, with nothing inserted. Track ANSI-C quotes, which open at an unescaped `$'` and where a backslash escapes a quote. Keep a line that starts inside an open quote whole. Ignore quotes in comments, and ignore a document marker inside an open quote.

Distinguish public keys, a client configuration copy and a nonrecursive destination from private sources. Any cp option outside `-f -H -i -l -L -n -p -P -s -u -v -x` makes the last operand a possible source. A public-looking path fails closed when the file or any directory on its path is a symlink. The home and working directories and their parents are trusted, because macOS links `/var`. The check is local only: a remote scp path cannot be checked for links. A relative public path stays visible after any `cd`, `pushd` or `popd`. Only the first operand of jq, grep or rg is a pattern. It is dropped as data only after flags that take no value in that tool: `-a -c -C -e -j -M -n -r -R -s -S` for jq, `-c -F -H -i -L -l -N -n -o -q -S -s -u -v -w -x` for rg, and `-c -E -F -H -h -i -L -l -n -o -q -R -r -s -v -w -x` for grep. For grep and rg it must be quoted without a slash. For jq it must be a quoted path filter such as `.items[].key`, because other jq expressions can print their own text. Any other option before it, including value options such as `-A 2` or `--arg a b`, keeps the pattern visible and can block a harmless command. Drop echo and printf literals only in a one-line command whose unquoted text has no separator, parenthesis, backtick, `$`, pipe, redirection, comment or backslash, and never inside a substitution. An echo of key text that writes to a file, carries a trailing comment, or sits in a multi-line command therefore stays visible and can block. Treat a quoted document as data only when cat writes it to a file, or when it is a commit message in the exact `git commit [flags] -m "$(cat <<'EOF'` shape, and only when the command holds nothing else: every line outside documents is blank, a comment or the closing `)"` of the commit form. Any other line, such as `sh run.sh` or `. ./run.sh`, could run the document in the same command. A file document followed by a commit document, or a command that ends in a continued line, also keeps the bodies visible. A file run by a later, separate command is out of scope. The wider ssh match can block a commit message given on the command line that names ssh and an `.ssh` path. Without a reader word, the direct check lets through an operand that no exemption dropped, such as a key path given to bare grep, rg or jq, or a non-simple echo. The adapter path check still blocks those, so the direct path is the weaker of the two there. Keep substitutions and interpreter input subject to inspection. This is a best-effort check on shell text. It does not interpret arbitrary shell programs.

A command-wide exemption would hide a remote read. A global path replacement would hide a transfer that reused the same name. The small literal grammar deliberately leaves complex shell expressions subject to existing checks. Direct Read and Edit rules stay unchanged.

## Task Breakdown

- [x] TASK-001: Classify the key operand in the pinned hook and keep adapter checks in sync. Acceptance: AC1 and AC2.
- [x] TASK-002: Exercise actual denials, replay and trust pins with inert inputs. Acceptance: AC2 and AC3.

## Acceptance criteria

- AC1: Harmless readers, ordinary copies and literal data pass.
- AC2: Private reads, payloads, redirects, active substitutions and extraction block even when the key also selects an identity.
- AC3: The direct path and the Codex, Devin and Antigravity adapters agree on shared fixtures. Runtime replay still catches a link to a protected file. No new runtime dependencies or live operations.

## Test plan

| Row | AC | Case | Expected |
|---|---|---|---|
| T1 | AC1 | Authentication with unrelated data | Allow |
| T2 | AC2 | Credential as input or payload | Explicit denial |
| T3 | AC3 | Link through each runtime | Explicit denial |
| T4 | AC3 | Hook hashes and manifest checks | Valid pins |

## Verification

Run `bash tests/test-ssh-identity.sh` with both Bash 3.2 and current Bash, using only inert commands. Check direct JSON denials and adapter-specific rejection signals. Require an adapter-only symlink denial on Codex, Antigravity and Devin. Run `bash lib/codex/repin.sh check`, the hook and entry suites, including Read, Edit, patch and manifest tampering controls. Verify that removing identity handling, transfer detection or adapter path checks independently fails the fixtures, then restore and repeat.

## After state

The hook still returns 2 on protected reads and 0 on permitted commands. Reverting this patch restores both previous checks. No state migration is needed.

## Review

Verdict: SHIP

Independent review by Gemini (antigravity, gemini-4-neon, effort high), read-only, on each head in turn. Rounds one to four asked for changes: 11, 7, 6 and 1 blocking findings, all reproduced as fixture rows that fail on the reviewed revision and pass after the fix. Round five approved 711b649a with six nits. Round six approved e7181aae, the hook and fixtures this PR ships, with no findings. Evidence: `docs/verification/ssh-identity-arguments.md`.
