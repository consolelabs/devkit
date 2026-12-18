---
name: negative-control-must-compile
description: A negative control that is red because the break does not compile proves nothing.
---

`scripts/negative-control.sh` only looks at the exit code, so a break that leaves a Go variable unused gives `[build failed]`, which it reports as RED.

**Why:** the test never ran, so the block does not show that the test catches the break.

**How to apply:** read the Output lines of the block. They must name a failing test. When the build failed, keep the code compiling, for example turn `!isTable(x)` into `(false && !isTable(x))`.
