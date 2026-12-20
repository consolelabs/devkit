# Proof of done: worker spec template test from a symlinked path

`tests/test-worker-spec-template.sh` now resolves `KIT_DIR` with `cd -P`, the same way the template's Kit root line resolves K. Headless, no visible surface.

The command below runs the test through a symlinked checkout path. The mutation restores the file from commit 1c6adce0, the master tip before this fix.

## Negative control (negctl)
Command: bash -c 't=$(mktemp -d) && ln -s "$PWD" "$t/link" && bash "$t/link/tests/test-worker-spec-template.sh"; rc=$?; rm "$t/link"; rmdir "$t"; exit $rc'
Exit: 0 (green before mutation)
Output:
    PASS  control: the untouched copy passes
    PASS  control: a renamed agents/slop-stripper.md fails the check, naming it
    PASS  the shared head has a kit-root line
    PASS  kit bin/ on PATH: K resolves to the kit root
    PASS  control: no gate on PATH fails closed with the message
    PASS  control: no gate on PATH never yields a K
    PASS  the shared head carries the Commits and Report lines
    PASS  the root WORKFLOW.md links the template

  test-worker-spec-template.sh: 10 passed, 0 failed

Mutation: git show 1c6adce0:tests/test-worker-spec-template.sh > tests/test-worker-spec-template.sh
Changed: tests/test-worker-spec-template.sh
Exit: 1 (under mutation, RED expected)
Output:
    PASS  control: the untouched copy passes
    PASS  control: a renamed agents/slop-stripper.md fails the check, naming it
    PASS  the shared head has a kit-root line
    FAIL  kit bin/ on PATH: K resolves to the kit root
    PASS  control: no gate on PATH fails closed with the message
    PASS  control: no gate on PATH never yields a K
    PASS  the shared head carries the Commits and Report lines
    PASS  the root WORKFLOW.md links the template

  test-worker-spec-template.sh: 9 passed, 1 failed

Restore: git checkout HEAD -- tests/test-worker-spec-template.sh
Exit: 0 (green after restore)
Verdict: PASS
