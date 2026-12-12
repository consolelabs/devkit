# Verification: uml-template-utf8-charset

The UML sheet template began with `<title>__TITLE__</title>` and declared no
encoding. A headless screenshot of a `file://` sheet then decodes the page as
Latin-1, so middle dots, arrows and Vietnamese text render garbled in the PNGs.
The fix puts `<meta charset="utf-8">` on line 1 of `lib/system-design/template.html`
(and in the committed `docs/design/kit-uml.html`). `tests/test-doc-figures.sh`
gains a section that checks the charset meta precedes `<title>` in the template,
in the committed sheet, and in a sheet built from the template, plus two negative
controls (no meta, meta after the title).

## RED run (old template and old sheet restored, new test kept)

```text
Command: bash tests/test-doc-figures.sh
Exit: 1
Output:
== UTF-8 charset before the title ==
  FAIL template.html carries <meta charset="utf-8"> ahead of <title>
  FAIL the committed docs/design/kit-uml.html carries it too
  FAIL the charset meta is the first line of the template (inside the first 1024 bytes a browser sniffs)
  FAIL a sheet built from the shipped template carries the charset meta
  PASS negative control: a sheet built from a template without the meta fails the check
  PASS negative control: a meta placed after the title fails the check
doc-figures: 56 passed, 4 failed (60 checks)
Verdict: RED (4/60 failed) with the pre-fix template and sheet; negative control held.
```

## GREEN run (fix in place)

```text
Command: bash tests/test-doc-figures.sh
Exit: 0
Output:
== UTF-8 charset before the title ==
  PASS template.html carries <meta charset="utf-8"> ahead of <title>
  PASS the committed docs/design/kit-uml.html carries it too
  PASS the charset meta is the first line of the template (inside the first 1024 bytes a browser sniffs)
  PASS a sheet built from the shipped template carries the charset meta
  PASS negative control: a sheet built from a template without the meta fails the check
  PASS negative control: a meta placed after the title fails the check
doc-figures: 60 passed, 0 failed (60 checks)
Verdict: GREEN (60/60 passed)
```

The negative control builds a sheet from a scratch copy of the engine whose template
has the meta line stripped (or moved after the title), then asserts the check exits
non-zero. The two controls are the proof the check can fail.

## Lints and structure

```text
Command: for t in test-locale-temp-env-lint test-pipefail-sigpipe-lint test-mktemp-cleanup test-operator-pin test-bash32-parse; do bash tests/$t.sh; done
Exit: 0
Output:
test-locale-temp-env-lint.sh: 5 passed, 0 failed
test-pipefail-sigpipe-lint.sh: 5 passed, 0 failed
PASS: 265 shell files scanned, 246 mktemp sites, 32 baselined, 0 new unguarded
operator-pin: 4 passed, 0 failed
test-bash32-parse: PASS under /bin/bash (3.2) (278 shipped shell files parsed; wrap session and report-lint runtime verified)

Command: shellcheck --norc -S warning tests/test-doc-figures.sh
Exit: 0
Output: (none)
```

## Not changed

The 15 PNGs under `docs/figures/` and `MANIFEST.tsv` are untouched: the manifest
digests cover the model blocks, not the template, so `doc-figures check` stays green.
Regenerating the PNGs with the fixed template is a separate change. The committed
`docs/design/kit-uml.html` got the one meta line inserted in place; a full re-render
would also drop its base-ref block and print CSS.
