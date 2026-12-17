"""Warm cache for the inventory scan (inventory.py).

The scan reads thousands of files across the repo, the registry's repos, skills, notes, bin and
launchd: about 1.5 s. Its result before scoring does not depend on the query, so inventory.py
records it once (a list of `ops`) and replays it per query.

The cache is valid while every path the scan touched still has the same signature: the stat
mtime_ns and size of a file, the mtime_ns of a directory, or "absent". That key is a superset of
`git ls-files` hash plus registry mtime: an added or removed file moves its directory's mtime, an
edited file moves its own, and the registry file is a dependency like any other. Any doubt is a
miss, and a miss is the plain scan plus one write.

PRECEDENT_NO_CACHE=1 turns it off. PRECEDENT_CACHE_DIR moves it (default: the XDG cache dir).
"""
import builtins
import hashlib
import json
import os
import stat as stat_mod
import subprocess

VERSION = 1
KEEP = 8  # cache files kept per dir; the oldest go first
_real_stat = os.stat


def enabled() -> bool:
    return not os.environ.get("PRECEDENT_NO_CACHE")


def cache_file(*key_parts: str) -> str:
    base = os.environ.get("PRECEDENT_CACHE_DIR") or os.path.join(
        os.environ.get("XDG_CACHE_HOME") or os.path.join(os.path.expanduser("~"), ".cache"),
        "devkit", "precedent")
    digest = hashlib.sha1("\0".join(os.path.abspath(p) for p in key_parts).encode()).hexdigest()
    return os.path.join(base, f"inventory-{digest[:16]}.json")


def signature(path: str) -> list:
    try:
        st = _real_stat(path)
    except OSError:
        return [0]
    return [1, st.st_mtime_ns, 0 if stat_mod.S_ISDIR(st.st_mode) else st.st_size]


class Track:
    """While active, every path the scan stats, lists, opens or hands to a subprocess is recorded
    with its signature at first touch (before the read, so a mid-scan edit makes the cache stale)."""

    def __init__(self):
        self.deps = {}
        self._saved = []

    def touch(self, p):
        try:
            p = os.path.abspath(os.fspath(p))
        except TypeError:
            return
        if isinstance(p, str) and p not in self.deps:
            self.deps[p] = signature(p)

    def _wrap(self, fn, run=False):
        def wrapped(*a, **k):
            if a:
                self.touch(a[0][-1] if run and a[0] else a[0])
            return fn(*a, **k)
        return wrapped

    def __enter__(self):
        for mod, name in ((os, "stat"), (os, "listdir"), (os, "scandir"), (os, "access"),
                          (builtins, "open"), (subprocess, "run")):
            orig = getattr(mod, name)
            self._saved.append((mod, name, orig))
            setattr(mod, name, self._wrap(orig, run=(mod is subprocess)))
        return self

    def __exit__(self, *exc):
        for mod, name, orig in self._saved:
            setattr(mod, name, orig)
        return False


def load(path: str):
    """The recorded ops when every dependency still matches, else None."""
    try:
        with open(path, encoding="utf-8") as fh:
            data = json.load(fh)
        if data.get("v") != VERSION:
            return None
        for p, sig in data["deps"].items():
            if signature(p) != sig:
                return None
        return data["ops"]
    except (OSError, ValueError, KeyError, AttributeError):
        return None


def save(path: str, deps: dict, ops: list) -> None:
    d = os.path.dirname(path)
    tmp = f"{path}.{os.getpid()}"
    try:
        os.makedirs(d, exist_ok=True)
        with open(tmp, "w", encoding="utf-8") as fh:
            json.dump({"v": VERSION, "deps": deps, "ops": ops}, fh, separators=(",", ":"))
        os.replace(tmp, path)
        files = sorted((os.path.join(d, n) for n in os.listdir(d) if n.startswith("inventory-")),
                       key=lambda f: _real_stat(f).st_mtime_ns, reverse=True)
        for old in files[KEEP:]:
            os.unlink(old)
    except (OSError, ValueError):
        try:
            os.unlink(tmp)
        except OSError:
            pass
