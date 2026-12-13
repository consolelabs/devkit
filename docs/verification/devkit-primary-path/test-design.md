# Devkit path checks

A new consumer should run with the primary install alone. A refresh should recognize both generations of hooks and preserve unrelated commands. Existing installations should retain their data.

- Exercise fresh adoption, explicit pointer replacement and two refreshes in temporary repositories. Require a byte-identical second result.
- Compare both hook tables including flags, timeouts and async settings. Remove a hook and drop an argument in isolated fixtures to check that drift fails.
- Install into a temporary home and verify the legacy link, missing install, overrides and fallback for each config file.
- Run the new adoption checks against the parent implementation. Expect the old pointer and stale wiring to fail.
