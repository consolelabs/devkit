#!/bin/bash
# Isolated proof: does a git refresh inside the installed plugin change the folder hash Codex approves?
# Works on a scratch copy only; the live install is read, never written.
set -euo pipefail
SP="$(mktemp -d)"
SRC="${1:-$HOME/.codex/plugins/cache/devkit/kit/2.4.0}"
[ -f "$SRC/.git/index" ] || { echo "Pass a pre-fix plugin folder containing .git/index" >&2; exit 1; }
echo "Scratch copies: $SP"
cat > "$SP/folder_hash.py" <<'PY'
import hashlib, os, stat, struct, sys
root = os.fsencode(sys.argv[1]); h = hashlib.sha256(b"codex-plugin-bundle-v1"); todo = [b""]
while todo:
    rel = todo.pop(); name = rel.rsplit(b"/", 1)[-1]
    if rel and (name in (b"__pycache__", b".venv") or name.endswith((b".pyc", b".egg-info"))):
        continue
    full = os.path.join(root, rel) if rel else root; st = os.lstat(full)
    h.update(struct.pack("<Q", len(rel)) + rel)
    if stat.S_ISDIR(st.st_mode):
        h.update(b"directory"); todo += [rel + b"/" + n if rel else n for n in sorted(os.listdir(full), reverse=True)]
    else:
        data = open(full, "rb").read(); h.update(b"file" + struct.pack("<Q", len(data)) + data)
print("sha256:" + h.hexdigest())
PY
h() { python3 -I "$SP/folder_hash.py" "$1"; }
mk() { local d; d="$(mktemp -d "$SP/iso.XXXXXX")/kit"; cp -Rp "$SRC" "$d"; echo "$d"; }

echo "live install        $(h "$SRC")"
A=$(mk); B=$(mk)
echo "copy A              $(h "$A")"
echo "copy B              $(h "$B")"
echo "-- negative control: copy B, no git command, read twice"
echo "B again             $(h "$B")"
echo "-- copy A: git status (refreshes the stat cache in .git/index)"
before=$(shasum -a 256 "$A/.git/index" | cut -c1-12)
git -C "$A" status --porcelain >/dev/null
after=$(shasum -a 256 "$A/.git/index" | cut -c1-12)
echo "index bytes         $before -> $after"
echo "A after git status  $(h "$A")"
echo "-- copy B: git status with optional locks off"
GIT_OPTIONAL_LOCKS=0 git -C "$B" status --porcelain >/dev/null
echo "B after no-lock     $(h "$B")"
