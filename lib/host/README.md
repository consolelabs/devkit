# host

Two host-level helpers: a load warning and the create for lock directories. The warning only warns. It never reroutes a job and never blocks one.

**Entry points**
- `lib/host/load-warn.sh [<what>]`: print one line to stderr when the 1-minute load average is over the threshold. `<what>` names the heavy run in the line. Always exits 0. An unreadable load or a non-numeric threshold prints nothing.
- `lib/host/load-warn.sh --over`: silent. Exit 0 when the load is over the threshold, 1 when it is not or cannot be read. `bin/test-affected` uses it to halve its job count.
- `lib/host/atomic-mkdir.sh`: source it, then `atomic_mkdir <dir>`. Exit 0 means this process made the directory. Use it for every lock directory, because `mkdir` from uutils can exit 0 for two racing processes.

The threshold is `KIT_LOAD_WARN` from the environment, else `[test].load_warn` in `kit.toml`, else 16. `KIT_LOAD_STUB=<number>` replaces the real load average for tests.

**Tests**: `bash tests/test-host-load-warn.sh` and `bash tests/test-lock-atomic-create.sh`. Callers are covered by `tests/test-test-affected-parallel.sh` and `tests/test-run-all-times.sh`.
