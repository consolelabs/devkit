# SSH identity operands in secret checks

Status: VALIDATED (expanded operand checks pending final independent review)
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

Check everything after the ssh host as one remote command, local operators included, and never treat any of it as a literal, because its quotes have already been removed once. A harmless local echo after ssh can therefore block. Join a line that ends in an odd number of backslashes outside single quotes and comments, with nothing inserted. Keep a line that starts inside an open quote whole. Ignore quotes in comments, and ignore a document marker inside an open quote.

Distinguish public keys, a client configuration copy and a nonrecursive destination from private sources. Any cp option outside `-f -H -i -l -L -n -p -P -s -u -v -x` makes the last operand a possible source. A public-looking path fails closed when the file or any directory on its path is a symlink. The home and working directories and their parents are trusted, because macOS links `/var`. The check is local only: a remote scp path cannot be checked for links. A relative public path stays visible after any `cd`, `pushd` or `popd`. Only the first operand of jq, grep or rg is a pattern, and only a quoted one without a slash, after flags from `-a -c -E -F -H -h -i -j -L -l -M -N -n -o -q -R -r -S -s -u -v -w -x`, is dropped as data. Any other option before it, including value options such as `-A 2` or `--arg a b`, keeps the pattern visible and can block a harmless command. Drop echo and printf literals only in a one-line command whose unquoted text has no parenthesis, backtick, pipe, redirection, comment or backslash. Treat a quoted document as data only when cat writes it to a file outside `/dev` and `/proc`, or when it is a commit message in the exact `git commit [flags] -m "$(cat <<'EOF'` shape. The wider ssh match can block a commit message given on the command line that names ssh and an `.ssh` path. A document written to a file and executed by a later command is out of scope. Keep substitutions and interpreter input subject to inspection. This is a best-effort check on shell text. It does not interpret arbitrary shell programs.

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
