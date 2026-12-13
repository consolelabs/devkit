# SSH identity arguments

The first design used a sourced helper. The hook manifest pins the two entry scripts, so a separate helper would have been outside those checks. The parser now lives in the pinned guard and the runtime adapter asks it to check paths against the same command view.

A denial from the command check could hide a missing adapter check. The final tests use an innocuous link to an empty protected fixture to exercise only the adapter path check. They verify the denial reason for each runtime so a guard crash cannot count as a pass.

The extended fixtures found a local read hidden by the remote command scan: ssh consumed everything after the host, so a closing quote followed by a local `cat` was read as echo text. The scan now ends the remote part at the first unquoted operator. One quote walker serves both this split and the open-quote state across lines.

The linked-path check trusts the home and working directories and their parents. On macOS `/var` is a link, so a strict check on every component would fail closed on every public key under a temporary home.

The first independent review found eleven ways to hide a key read. Most of them used the echo literal exemption on text the scanner had already unquoted or misread. The fix narrows the exemptions instead of modelling more shell syntax. Text inside a remote command, and any line that starts inside an open quote, is never dropped as a literal. Only the first operand of jq, grep or rg is treated as a pattern. Any cp option outside a short safe list disables the directory exemption.

The broader ssh match can now block a commit message that names ssh and an `.ssh` path on the command line. A commit message passed through a quoted document is still data. Unclear: whether that false positive matters in practice.

The second review found seven more ways around the same exemptions: comments, subshells, process substitution, empty substitutions after the ssh host, attached grep options and loose heredoc markers. Tracking subshell depth across lines would add a second shell model. Instead an echo or printf literal is dropped only in a one-line command whose unquoted text has no parenthesis, backtick, pipe, redirection, comment or backslash. A grep, jq or rg pattern is dropped only after flag letters known to take no value. A data document needs a file target outside `/dev` and `/proc`, and a commit message document needs the exact `-m "$(cat <<'EOF'` shape. Cost: some harmless one-liners such as `echo 'note' > file` with a key path in the text are now blocked.

Once remote text could no longer be dropped, the split at the first local operator protected nothing: a negative control that disabled it stayed green. The split is removed. Everything after the ssh host is scanned as remote text, so a local echo literal after ssh is kept visible and can block.

The third review showed the split was still needed after all. Without it, remote unquoting turned a quoted local argument into a fake `ssh -i`, which replaced the real local key path with IDENTITY. The split is back, at unquoted `; | & < >`, and both halves are scanned with no literal drops. The earlier sentence that the split was removed no longer holds.

A data document is now judged after the whole command is read. Its body counts as data only when no line outside a document has an unquoted pipe, parenthesis or backtick. This replaces the `/dev` and `/proc` target check: without a pipe or subshell, nothing in the same command can run the text it writes. A file run by a later command stays out of scope. jq drops only a pure path filter such as `.items[].key`, and each search tool has its own set of flags that take no value. Echo literals now also need no unquoted `;`, `&` or `$` on the line. walk() tracks ANSI-C quotes, where a backslash escapes a quote.

Not fixed here: `normpath "/"` under Bash 3.2 with `set -u` expands an empty array. It predates this change and does not affect these checks.

The fourth review showed the pipe and subshell rule was too loose: `sh run.sh`, `. ./run.sh` or `chmod +x run.sh && ./run.sh` after the document runs it in the same command. A document body now counts as data only when every line outside documents is blank, a comment, another document marker, or the closing `)"` of the commit form. The earlier claim that nothing in the same command can run the text is withdrawn. ANSI-C quotes are detected at the `$`, so an escaped `\$'` no longer opens one, and `$'cd'` counts as a directory change. The split of ssh arguments also stops at `)` and a backtick.

The fifth review approved with nits, which are fixed. A document body also stays visible when the command ends in a continued line or mixes a cat document with a commit document, since a commit can run a hook file the same command just wrote. Any `$` inside a cd word is ignored. Documented, not fixed: the ssh split does not follow a substitution nested inside double quotes, so a crafted quote inside it can move the split point.
