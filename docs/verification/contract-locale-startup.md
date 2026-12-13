# Start Bash in each contract test locale

Two runs failed at the UTF-8 subshell before the C check ran. One macOS crash trace matched Bash 5.3.20 in the export builtin, through `sv_locale` and `libintl_setlocale`, before the file scan. The matcher is unchanged. Each check now starts the same Bash with its locale already set. The multibyte boundary and the executable call use distinct tokens so the first cannot hide a missing call.

## Green run

Use this Bash startup file as a deterministic tripwire. It exits on the original locale export without causing a real crash.

```bash
guard=$(mktemp) || exit 1
printf '%s\n' 'export() {' '  case "$*" in' "    'LC_ALL= LC_CTYPE= LANG='*) printf 'blocked in-process locale export\\n' >&2; exit 139 ;;" '  esac' '  builtin export "$@"' '}' > "$guard"
```

```text
Command: env BASH_ENV="$guard" /bin/bash tests/test-kit-contract.sh
Exit: 0
Output:
=== kit-contract: 34 passed, 0 failed ===
Command: env BASH_ENV="$guard" /opt/homebrew/bin/bash tests/test-kit-contract.sh
Exit: 0
Output:
=== kit-contract: 34 passed, 0 failed ===
Command: bash tests/test-locale-temp-env-lint.sh
Exit: 0
Output:
test-locale-temp-env-lint.sh: 5 passed, 0 failed
Command: bash tests/test-suppression-creep.sh
Exit: 0
Output:
test-suppression-creep.sh: 5 passed, 0 failed
Verdict: PASS
```

## Negative control

Read the original suite from Git with the same startup file. Then comment out only the executable call in a stream of the patched suite. Neither command edits the checkout.

```text
Command: git show 541108a7:tests/test-kit-contract.sh | env BASH_ENV="$guard" bash -c 'source /dev/stdin' tests/test-kit-contract.sh
Exit: 1
Output:
blocked in-process locale export
FAIL C2 rejected real call
=== kit-contract: 32 passed, 1 failed ===
Command: sed 's@exec "\$DIR/c2-real"@# exec "$DIR/c2-real"@' tests/test-kit-contract.sh | bash -c 'source /dev/stdin' tests/test-kit-contract.sh
Exit: 1
Output:
FAIL C2 rejected real call under en_US.UTF-8 (exit 1)
FAIL C2 rejected real call under C (exit 1)
=== kit-contract: 32 passed, 2 failed ===
Verdict: RED
```

Injecting a return of 139 for the UTF-8 check alone also produced a failed suite with the C check still passing. Running the unmodified suite again gave 34 passed, 0 failed.

## Not proven

The intermittent native crash did not recur during isolated replay. The tripwire tests removal of its trigger. A future scheduled run is needed for nightly confirmation.
