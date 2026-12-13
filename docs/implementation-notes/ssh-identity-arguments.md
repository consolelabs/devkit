# SSH identity arguments

The first design used a sourced helper. The hook manifest pins the two entry scripts, so a separate helper would have been outside those checks. The parser now lives in the pinned guard and the runtime adapter asks it to check paths against the same command view.

A denial from the command check could hide a missing adapter check. The final tests use an innocuous link to an empty protected fixture to exercise only the adapter path check. They verify the denial reason for each runtime so a guard crash cannot count as a pass.
