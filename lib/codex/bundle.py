"""bundle.py -- read an installed Codex plugin folder once, and from the same bytes:

  1. compare every file with the git tree it was installed from, and
  2. compute the folder hash Codex approves (codex-rs hooks/src/engine/plugin_fingerprint.rs,
     "codex-plugin-bundle-v1").

Because both come from one read, the hash approve.sh writes covers exactly the files it
checked: a folder changed before, during or after the read cannot match that approval.

Usage: python3 -I bundle.py <plugin root> <git ls-tree -r -z output>
Prints "sha256:<hex>" and exits 0 when the files match; otherwise prints one line per
problem on stderr and exits 1. Exit 2: bad usage.
"""

import hashlib
import os
import stat
import struct
import sys

# Codex leaves these names out of its hash, and never looks inside them.
def codex_skips(name):
    return name in (b"__pycache__", b".venv") or name.endswith(b".pyc") or name.endswith(b".egg-info")

# Codex's own files in the folder: hashed by Codex, never in git.
NOT_IN_GIT = (b".git", b".codex-marketplace-install.json")


def u64(n):
    return struct.pack("<Q", n)


def git_blob(data):
    return hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest().encode()


def main():
    if len(sys.argv) != 3:
        print("usage: bundle.py <plugin root> <ls-tree -z file>", file=sys.stderr)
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

    got, problems = {}, []
    digest = hashlib.sha256(b"codex-plugin-bundle-v1")

    def walk(rel, hashed):
        # hashed: this path counts toward Codex's folder hash. Skipped paths are still read,
        # so a file Codex ignores is still compared with git.
        full = os.path.join(root, rel) if rel else root
        info = os.lstat(full)
        top = rel.split(b"/", 1)[0]
        if hashed:
            digest.update(u64(len(rel)) + rel)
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
            if top not in NOT_IN_GIT:
                got[rel] = git_blob(data)
        else:
            problems.append(b"not a regular file: " + rel)

    walk(b"", True)
    for path in sorted(set(want) | set(got)):
        if want.get(path) != got.get(path):
            problems.append(b"differs from git: " + path)
    if problems:
        for line in problems:
            print(line.decode("utf-8", "backslashreplace"), file=sys.stderr)
        return 1
    print("sha256:" + digest.hexdigest())
    return 0


if __name__ == "__main__":
    sys.exit(main())
