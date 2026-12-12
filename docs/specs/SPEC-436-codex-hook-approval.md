# Spec: Codex hook approvals that survive devkit updates

Generated: 2026-12-12
Status: VALIDATED
Lane: normal
Depth: standard (the Codex trust and upgrade rules were read from its source and confirmed on a live install)
Type: spec-feature
File: `docs/specs/SPEC-436-codex-hook-approval.md`
References: `lib/codex/repin.sh`, `docs/specs/SPEC-288-codex-hook-parity.md`, Codex 0.177.3 source (`hooks/src/engine/plugin_trust.rs`, `core-plugins/src/marketplace_upgrade.rs`)

## Problem

Codex approves a plugin hook together with a hash of the whole plugin folder. At every start it also compares each git marketplace with its remote and reinstalls the plugin when the remote moved. The devkit marketplace followed `master`, so every devkit commit voided all 12 approvals. The guards then did not run, and each shell command printed an approval error.

## Design

design-bearing: yes

```
approve.sh update <commit>
  clone master from GitHub --> commit on master? named devkit? 12 hooks? --no--> refuse
        | yes
  marketplace ref = full commit --> codex reinstalls once, then never moves again
        |
approve.sh  list hooks == git manifest? --> read each file once: == git blob? and Codex folder hash
            --> listed hash == hash of the checked bytes? --no--> refuse
        | yes
  write the 12 approvals --> fresh Codex reports 12 trusted
```

Chosen: pin Codex to one commit; moving the pin and approving are one command, run at release time. Codex reads a full-commit `ref` locally, so it never moves on its own.

Rejected:
- **Follow `master` and re-approve from a scheduled job.** Guards are off between the commit and the next tick, each commit breaks Codex sessions that are already open, and every merge to `master` is granted trust on both machines with nobody looking.
- **`ref` = tag name.** Codex compares `ls-remote` output with the checked-out commit, so an annotated tag looks changed at every start, and a moved tag changes the code. A tag is accepted as input and stored as its commit.

## Tasks

- [x] TASK-001: `lib/codex/approve.sh` (default verb, `check`, `update`) and `tests/test-codex-approve.sh`. Acceptance: AC1 to AC5.
- [x] TASK-002: docs: install, runtime guide, release steps, and the wrong claim about old marketplace installs. Acceptance: the documented steps run as written.

## Acceptance criteria

- AC1: an install that equals git at a master commit gets exactly the 12 `kit@devkit` hooks approved, and no other plugin's.
- AC2: a changed, missing, extra or symlinked file, a `.git` folder that is not git data (a hooks folder, an unknown entry, a config key outside the eleven allowed (the ten Codex writes, plus `core.symlinks`), another origin), a commit off `master`, another source, or a hook count other than 12 exits non-zero and writes nothing.
- AC3: a folder changed while Codex hashes it, or between that and the check, is refused; the approved hash is the hash of the checked bytes. Codex must list exactly the commands git ships.
- AC4: after `update`, approvals survive Codex restarts while `master` is ahead of the pin.
- AC5: a failed install puts the old pin back.

## Verification

`bash tests/test-codex-approve.sh`, plus the real Codex run in `docs/verification/codex-hook-approval.md`.

## After state

Codex on a pinned machine keeps its 12 approvals until someone runs `approve.sh update`. A guard fix on `master` reaches Codex at the next `update`, not before.

## Limits

- `.git` and `.codex-marketplace-install.json` are Codex's, not git's: they are hashed into the approval but not compared with git. `.git` is held to git data with a config of plain settings; the install record is data no hook reads.

- The same user can write Codex's config directly; this command guards against wrong code, not against that user.
- Codex leaves `__pycache__`, `.venv`, `*.pyc` and `*.egg-info` out of its own hash, so it does not notice one added after approval. `approve.sh` refuses them at approval time.
