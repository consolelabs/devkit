# SSH identity arguments

The first design used a sourced helper. The hook manifest pins the two entry scripts, so a separate helper would have been outside those checks. The parser now lives in the pinned guard and the runtime adapter asks it to check paths against the same command view.

A denial from the command check could hide a missing adapter check. The final tests use an innocuous link to an empty protected fixture to exercise only the adapter path check. They verify the denial reason for each runtime so a guard crash cannot count as a pass.

The extended fixtures found a local read hidden by the remote command scan: ssh consumed everything after the host, so a closing quote followed by a local `cat` was read as echo text. The scan now ends the remote part at the first unquoted operator. One quote walker serves both this split and the open-quote state across lines.

The linked-path check trusts the home and working directories and their parents. On macOS `/var` is a link, so a strict check on every component would fail closed on every public key under a temporary home.

The first independent review found eleven ways to hide a key read. Most of them used the echo literal exemption on text the scanner had already unquoted or misread. The fix narrows the exemptions instead of modelling more shell syntax. Text inside a remote command, and any line that starts inside an open quote, is never dropped as a literal. Only the first operand of jq, grep or rg is treated as a pattern. Any cp option outside a short safe list disables the directory exemption.

The broader ssh match can now block a commit message that names ssh and an `.ssh` path on the command line. A commit message passed through a quoted document is still data. Unclear: whether that false positive matters in practice.
