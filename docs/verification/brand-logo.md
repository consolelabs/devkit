# Proof: Devkit logo files

Command: xmllint --noout brand/*.svg && file brand/AppIcon.icns
Output:
```
brand/AppIcon.icns: Mac OS X icon, 109964 bytes, "ic12" type
```
Exit: 0
Verdict: PASS

## Negative control

A broken SVG fails the same check.

Command: xmllint --noout /tmp/bad.svg
Output:
```
/tmp/bad.svg:2: parser error : Couldn't find end of Start Tag svg line 1
```
Exit: 1
Verdict: RED

## Rollback

Revert this commit; nothing reads brand/ yet.
