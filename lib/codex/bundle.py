"""bundle.py -- read an installed Codex plugin folder once, and from the same bytes:

  1. compare every file with the git tree it was installed from (Codex's .git and install
     record are not in git; .git is held to the shape below), and
  2. compute the folder hash Codex approves (codex-rs hooks/src/engine/plugin_fingerprint.rs,
     "codex-plugin-bundle-v1").

Codex's own `.git` folder is not in git, so it is held to the shape Codex writes: git data
folders only, no active hook, and a config that sets nothing but the keys below. Then no git
command run in the folder can start a program the check did not see. Git's own templates add
an empty `branches` folder and `hooks/*.sample`, which git never runs, so those may stay.

Codex also turns a command of the plugin into a skill file under MIGRATED. Such a file is
accepted only when its bytes are the ones made from that command file as it stands in git.

Because both come from one read, the hash approve.sh writes covers exactly the files it
checked: a folder changed before, during or after the read cannot match that approval.

Only --before-move accepts the copied .git directory. Never approve this first hash:
a Git refresh can rewrite the index without changing any tracked file.

Usage: python3 -I bundle.py <plugin root> <git ls-tree -r -z output> [--before-move]
Prints "sha256:<hex>" and exits 0 when the files match; otherwise prints one line per
problem on stderr and exits 1. Exit 2: bad usage.
"""

import hashlib
import re
import os
import stat
import struct
import sys

# Codex leaves these names out of its hash, and never looks inside them.
def codex_skips(name):
    return name in (b"__pycache__", b".venv") or name.endswith(b".pyc") or name.endswith(b".egg-info")

# Codex's own files in the folder: hashed by Codex, never in git.
GIT_DATA = {b"HEAD", b"config", b"index", b"packed-refs", b"objects", b"refs", b"logs", b"info",
            b"description", b"shallow", b"FETCH_HEAD", b"ORIG_HEAD"}
URL = b"https://github.com/consolelabs/devkit.git"
CONFIG_KEYS = {
    b"core": {b"repositoryformatversion", b"filemode", b"bare", b"logallrefupdates", b"ignorecase",
              b"precomposeunicode", b"symlinks"},
    b'remote "origin"': {b"url", b"fetch"},
    b"branch": {b"remote", b"merge"},
}
MIGRATED = b".codex-plugin/migrated-command-skills"
COMMAND = re.compile(rb"commands/([a-z0-9-]+)\.md")
SECTION = re.compile(rb'^\[(core|remote "origin"|branch "[A-Za-z0-9._/-]+")\]$')
SETTING = re.compile(rb"^([A-Za-z][A-Za-z0-9]*) = ([^\\\"#;]*)$")


def config_problems(data):
    """The one place the folder could name a program for git to run. Only plain settings."""
    section, out = None, []
    for raw in data.split(b"\n"):
        line = raw.strip()
        if not line:
            continue
        head, setting = SECTION.match(line), SETTING.match(line)
        if head:
            section = head.group(1).split(b" ")[0] if head.group(1).startswith(b"branch") else head.group(1)
        elif setting and section and setting.group(1).lower() in CONFIG_KEYS[section]:
            if section == b'remote "origin"' and setting.group(1).lower() == b"url" and setting.group(2) != URL:
                out.append(b".git/config: origin is not " + URL)
        else:
            out.append(b".git/config: not allowed: " + line[:80])
    return out


def migrated_skill(name, command):
    """The skill file Codex writes for commands/<name>.md, or None when it has another shape."""
    parts = re.fullmatch(rb'---\n(description: "[^\n]*")\n---\n+(.*?)\n*', command, re.S)
    if not parts:
        return None
    skill = b"source-command-" + name
    return (b'---\nname: "' + skill + b'"\n' + parts.group(1) + b"\n---\n\n# " + skill
            + b"\n\nUse this skill when the user asks to run the migrated source command `" + name
            + b"`.\n\n## Command Template\n\n" + parts.group(2) + b"\n")


def u64(n):
    return struct.pack("<Q", n)


def git_blob(data):
    return hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest().encode()


def main():
    before_move = sys.argv[3:] == ["--before-move"]
    if len(sys.argv) != 3 and not before_move:
        print("usage: bundle.py <plugin root> <ls-tree -z file> [--before-move]", file=sys.stderr)
        return 2
    root = os.fsencode(sys.argv[1])
    want = {}
    with open(sys.argv[2], "rb") as tree:
        for entry in tree.read().split(b"\0"):
            if not entry:
                continue
            meta, path = entry.split(b"\t", 1)
            mode, _kind, oid = meta.split(b" ")
            if mode != b"120000":  # Codex's copy has no symlinks
                want[path] = oid
    if not want:
        print("git lists no files", file=sys.stderr)
        return 1

    got, problems, skills = {}, [], {}
    digest = hashlib.sha256(b"codex-plugin-bundle-v1")

    def walk(rel, hashed):
        # hashed: this path counts toward Codex's folder hash. Skipped paths are still read,
        # so a file Codex ignores is still compared with git.
        full = os.path.join(root, rel) if rel else root
        info = os.lstat(full)
        top = rel.split(b"/", 1)[0]
        if rel == b".git" and not before_move:
            problems.append(b".git in plugin folder: run approve.sh to move it aside")
            return
        if hashed:
            digest.update(u64(len(rel)) + rel)
        if rel in (b".git/hooks", b".git/branches"):
            if not stat.S_ISDIR(info.st_mode):
                problems.append(b"not git data: " + rel)
        elif rel.startswith((b".git/hooks/", b".git/branches/")):
            if not (rel.startswith(b".git/hooks/") and rel.endswith(b".sample") and stat.S_ISREG(info.st_mode)):
                problems.append(b"not git data: " + rel)
        elif rel.startswith(b".git/") and rel.count(b"/") == 1 and rel[5:] not in GIT_DATA:
            problems.append(b"not git data: " + rel)
        if stat.S_ISDIR(info.st_mode):
            if hashed:
                digest.update(b"directory")
            for name in sorted(os.listdir(full)):
                child = rel + b"/" + name if rel else name
                walk(child, hashed and not codex_skips(name))
        elif stat.S_ISREG(info.st_mode):
            with open(full, "rb") as f:
                data = f.read()
            if hashed:
                digest.update(b"file" + u64(len(data)) + data)
            if rel != b".codex-marketplace-install.json" and top != b".git":
                got[rel] = git_blob(data)
                command = COMMAND.fullmatch(rel)
                if command and want.get(rel) == got[rel]:
                    skill = migrated_skill(command.group(1), data)
                    if skill:
                        skills[MIGRATED + b"/source-command-" + command.group(1) + b"/SKILL.md"] = git_blob(skill)
            elif rel == b".git/config":
                problems.extend(config_problems(data))
        else:
            problems.append(b"not a regular file: " + rel)

    walk(b"", True)
    git_dir = os.path.join(root, b".git")
    if os.path.lexists(git_dir) and not stat.S_ISDIR(os.lstat(git_dir).st_mode):
        problems.append(b"not git data: .git is not a folder")
    for path in sorted(set(want) | set(got)):
        if want.get(path) != got.get(path) and (path in want or skills.get(path) != got[path]):
            problems.append(b"differs from git: " + path)
    if problems:
        for line in problems:
            print(line.decode("utf-8", "backslashreplace"), file=sys.stderr)
        return 1
    print("sha256:" + digest.hexdigest())
    return 0


if __name__ == "__main__":
    sys.exit(main())
