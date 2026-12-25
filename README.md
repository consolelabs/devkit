# devkit

**Your agent says the tests pass. Would they fail if the code was wrong?**

devkit is a plugin for Claude Code that makes the agent answer that question. It breaks the code on purpose and checks that the tests notice.

<p>
  Install in<br>
  <a href="#claude-code"><img src="docs/figures/readme/get-claude-code.svg" height="40" alt="Install in Claude Code"></a>
  <a href="#codex"><img src="docs/figures/readme/get-codex.svg" height="40" alt="Install in Codex"></a>
  <a href="#antigravity"><img src="docs/figures/readme/get-antigravity.svg" height="40" alt="Install in Antigravity"></a>
  <a href="#devin"><img src="docs/figures/readme/get-devin.svg" height="40" alt="Install in Devin"></a>
</p>

![A terminal. A test named "big orders get 20 percent off" passes. devkit removes the discount from the code and runs the test again. It still passes, so the verdict is FAIL: test stayed green under the mutation.](docs/figures/readme/still-green.gif)

This test is called "big orders get 20 percent off". devkit took the discount out of the code, and the test still passed. It never checked the discount.

Once you switch it on for a repo, a merge by your agent is refused until this proof is there. From the first session, devkit also stops the commands you never want an agent to run.

## Try it before you install anything

1. Get the script, next to your repo:

   ```bash
   git clone --depth 1 https://github.com/consolelabs/devkit.git ../devkit
   ```

2. Commit your work, then pass your test command and an edit that breaks your code:

   ```bash
   bash ../devkit/bin/gate proof-ledger negctl . \
     "npm test" "perl -pi -e 's/0.8/1/' src/pricing.js"
   ```

Your file is restored at the end. A test that does its job gets this:

![The same check after the test was changed to assert that the price is 80. With the discount removed the test fails with "assert 100 == 80". After the restore it passes again, and the verdict is PASS.](docs/figures/readme/goes-red.png)

## Install

Needs `git` and `jq`.

### Claude Code

```bash
claude plugin marketplace add consolelabs/devkit && claude plugin install kit@devkit
```

Then open a new session.

### Codex

```bash
codex plugin marketplace add consolelabs/devkit && codex plugin add kit@devkit
```

Then open `/hooks` in Codex and trust the devkit hooks.

### Antigravity

```bash
git clone https://github.com/consolelabs/devkit.git ~/.claude/devkit
bash ~/.claude/devkit/bin/agent-hooks install --runtime agy
```

### Devin

```bash
git clone https://github.com/consolelabs/devkit.git ~/.claude/devkit
bash ~/.claude/devkit/bin/agent-hooks install --runtime devin
```

Claude Code gets everything on this page. The other three get 9 of the guards; [the setup guide](docs/guides/runtimes.md) adds the main commands.

## What it stops from the first session

Bash hooks read each command before it runs. The agent gets the reason back:

```text
git push --force origin feat/x
  BLOCKED: Force push is dangerous.
  Use --force-with-lease if you must overwrite remote history.

git push origin main
  BLOCKED: Do not push directly to main/master. Create a feature branch and open a PR.

git reset --hard HEAD~3
  BLOCKED: 'git reset --hard' discards uncommitted work.
  Use 'git stash' first, or 'git reset --keep'.

rm -rf ~/work
  BLOCKED: Destructive delete detected. Use 'trash' or 'mv' to a temp directory instead of rm -rf
  (build artifacts like node_modules/dist are allowlisted).
```

It also stops the agent from opening `.env`, SSH keys and AWS credentials. [Every hook and its message](docs/reference/hooks.md).

## Make "done" need proof

1. Turn it on in your repo:

   ```bash
   mkdir -p docs/verification && echo "# Proof of done" > docs/verification/README.md
   printf '[gate]\nproof_of_done = true\n' >> .kit.toml
   ```

2. Commit both files to your default branch.

Now a merge by your agent without proof ends like this:

```text
BLOCKED: ship-gate. This branch changes behavior and has no committed proof
that the change works.
  - docs/verification/bulk-discount.md with a real run, its output,
    and a check that fails without the change
Fix: /kit:verify
```

A typed "tests pass" is not accepted, and neither is a check that stayed green. Docs-only changes go through, and an override needs a reason, which is logged. [How the gate decides](docs/guides/gates-and-proof.md).

## Let it run the whole job

Run `/kit:start`, then say what you want in plain words. A typo gets a short path. A feature gets a spec, one agent that builds it, and separate agents that check it against the spec. A failed check gets at most two rounds of fixes, then it comes back to you.

[The quickstart](docs/QUICKSTART.md) takes a small change through all of it in about an hour. [The manual](docs/MANUAL.md) lists every command.

## What it cannot do

- **It is not a sandbox.** It catches accidents, not an agent that works around it. Keep branch protection on.
- **It reads the proof, it does not rerun it.** The merge check looks at what the agent recorded. It only sees merges the agent makes, not the button you press on GitHub.
- **It is ahead of its release.** The plugin installs the current `master`. The newest release is [v2.4.0](https://github.com/consolelabs/devkit/releases/tag/v2.4.0), where missing proof stops the push instead of the merge.
- **It fits one developer, or one lead with a few helpers.** There is no server and no account. To remove it: `claude plugin uninstall kit@devkit`.

The hooks make one network call of their own, a version check at most once a day. `KIT_UPDATE_CHECK=0` turns it off. [What it reads, writes and fetches](docs/SECURITY-TRANSPARENCY.md).

We build devkit with devkit. More than 100 recorded runs are in [docs/verification](docs/verification).

[Changelog](CHANGELOG.md) · [Contributing](CONTRIBUTING.md) · [Report a vulnerability](SECURITY.md) · [MIT license](LICENSE) · Made by [Console Labs](https://console.so)
