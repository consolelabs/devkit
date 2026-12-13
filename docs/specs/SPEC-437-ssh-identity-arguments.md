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

End a remote command at the first unquoted local operator and check the rest as local commands. Join continued lines, and ignore a document marker inside an open quote.

Distinguish public keys, a client configuration copy and a nonrecursive destination from private sources. A long recursive or target directory option makes the last operand a source. A public-looking path must fail closed when it passes through any symlink, and a relative one stays visible after a directory change. Quoted jq selectors and search patterns are data. Treat literal print arguments and quoted data documents as text. Keep substitutions and interpreter input subject to inspection. This is a best-effort check on shell text. It does not interpret arbitrary shell programs.

A command-wide exemption would hide a remote read. A global path replacement would hide a transfer that reused the same name. The small literal grammar deliberately leaves complex shell expressions subject to existing checks. Direct Read and Edit rules stay unchanged.

## Task Breakdown

- [x] TASK-001: Classify the key operand in the pinned hook and keep adapter checks in sync. Acceptance: AC1 and AC2.
- [x] TASK-002: Exercise actual denials, replay and trust pins with inert inputs. Acceptance: AC2 and AC3.

## Acceptance criteria

- AC1: Harmless readers, ordinary copies and literal data pass.
- AC2: Private reads, payloads, redirects, active substitutions and extraction block even when the key also selects an identity.
- AC3: Both paths agree on shared fixtures. Runtime replay still catches a link to a protected file. No new runtime dependencies or live operations.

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
