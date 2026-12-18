# Implementation notes: host-guard-live-writers

Delta from the first PR head (bb72028d), after the review that asked for positive attribution.

- Attribution is by process ancestry, not process group. The review suggested the writer's process group. GNU `timeout` (CI, Homebrew gtimeout) moves its child to a new group, so a group test would call suite children live. The writer asks `ps` for the pid tree once and checks whether the guard pid is an ancestor. A fork happens only while a guard marker exists and the writer has no `KIT_WRITE_TRACE`.
- The guard registers in `/tmp/.devkit-host-guard.$UID/<pid>` (path override `KIT_HSG_MARK_DIR`, a test seam). A writer under `env -i` still finds the default dir, which is why `env -i` cannot hide.
- Tolerance now needs a positive live record for any created file. The run-log create rule from the first head is gone.
- Hook logs: the writers name only the hooks dir, not the file. Suite-only dir fails, live-only dir passes, both or neither fall back to the temp-path rule. That keeps `ship-gate.sh` and `slop-cleaner.sh`, which resolve the dir on every call, from failing live growth on their own. Cost: a live line naming a temp dir can still fail when a suite also resolved the real dir.
- Open question for the operator: live writers on older kit installs are invisible to the guard until they update. If the Mini nightly pages before that, widen the ops-toolkit ignore for `logs/runs/` temporarily rather than weakening the guard.
- `tests/run-all.sh` now has two guard lines (`hsg_trace_begin`, `hsg_trace_end`) plus a comment edit.
