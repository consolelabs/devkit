"""Disposable sqlite cache of parsed session rows, so a lens build reads only changed transcripts.

It is the ONE thing stats writes outside a proposal, and it is never a source: a row is used only
while its transcript still has the same mtime and size, and deleting the file changes no answer,
only the time of the next run. It holds the `SESSIONS_SCHEMA` columns (numbers, timestamps, slugs)
and the transcript path; no message text can reach it, because the parser never returns any.

Every failure means "no cache", never an error: a locked, read-only or full cache falls back to a
fresh parse, a corrupt file is deleted and built again, and a row that does not fit its transcript
or its types is parsed again. Sqlite has no checksums, so a flipped bit inside a number is not seen.
"""

from __future__ import annotations

import fcntl
import os
import re
import sqlite3
import sys
from pathlib import Path

from . import schemas

# Bump on ANY change to what `adapters._SessionTotals` counts: old rows are then parsed again.
SCHEMA_VERSION = 1
FILE_NAME = "stats-sessions.sqlite"
BUSY_TIMEOUT_S = 2.0

_COLS = schemas.column_names(schemas.SESSIONS_SCHEMA)
_KEYS = ["path", "mtime_ns", "size_bytes", "schema_version"]
_TEXT = [t == "VARCHAR" for _, t in schemas.SESSIONS_SCHEMA]
_TS_IDX = (_COLS.index("first_ts"), _COLS.index("last_ts"))
_TS_RE = re.compile(r"\d{4}-\d{2}-\d{2}T[0-9:.]{5,24}(?:Z|[+-]\d{2}:?\d{2})?", re.ASCII)
_DDL = ("CREATE TABLE IF NOT EXISTS session_rows (path TEXT PRIMARY KEY, mtime_ns INTEGER NOT NULL, "
        "size_bytes INTEGER NOT NULL, schema_version INTEGER NOT NULL, "
        + ", ".join(f"{c} {'TEXT' if t else 'INTEGER'}" for c, t in zip(_COLS, _TEXT)) + ")")


def _valid(row) -> bool:
    """A row the cache may hold: None (no counted session), or one with the right types, 64-bit
    numbers and plain ISO timestamps. A `timestamp` field with anything else in it stays out."""
    if row is None:
        return True
    return (all(isinstance(v, str) if text else type(v) is int and abs(v) < 2**63
                for v, text in zip(row, _TEXT))
            and all(_TS_RE.fullmatch(row[i]) for i in _TS_IDX))


class SessionCache:
    """`load()` once, `save()` in batches, `prune()` at the end. `directory=None` turns it off."""

    def __init__(self, directory: Path | None):
        self.path = directory / FILE_NAME if directory else None

    def load(self) -> dict[str, tuple[int, int, list | None]]:
        """`{transcript path: (mtime_ns, size, row)}`; a row of another version has mtime -1."""
        def read(con):
            out = {}
            for path, mtime, size, version, *row in con.execute(
                    f"SELECT {', '.join(_KEYS + _COLS)} FROM session_rows"):
                if not isinstance(path, str):
                    continue
                row = None if all(v is None for v in row) else row
                good = version == SCHEMA_VERSION and _valid(row) and (
                    row is None or row[:2] == [Path(path).stem, Path(path).parent.name])
                out[path] = (mtime if good else -1, size, row)
            return out
        return self._run(read, begin="BEGIN") or {}

    def save(self, entries: list[tuple[str, int, int, list | None]]) -> None:
        """Upsert one batch in one transaction, so a killed run keeps every finished batch."""
        rows = [(p, mtime, size, SCHEMA_VERSION, *(row or [None] * len(_COLS)))
                for p, mtime, size, row in entries if _valid(row)]
        names = _KEYS + _COLS
        sql = (f"INSERT INTO session_rows ({', '.join(names)}) VALUES ({', '.join('?' * len(names))}) "
               "ON CONFLICT(path) DO UPDATE SET "
               + ", ".join(f"{n}=excluded.{n}" for n in names[1:]))
        if rows:
            self._run(lambda con: con.executemany(sql, rows))

    def prune(self, paths: list[str]) -> None:
        if paths:
            self._run(lambda con: con.executemany(
                "DELETE FROM session_rows WHERE path = ?", [(p,) for p in paths]))

    def _connect(self):
        self.path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        os.close(os.open(self.path, os.O_RDWR | os.O_CREAT, 0o600))  # private from the first byte
        con = sqlite3.connect(self.path, timeout=BUSY_TIMEOUT_S, isolation_level=None)
        con.text_factory = lambda b: b.decode("utf-8", "replace")  # a damaged cell fails _valid
        try:
            con.execute("PRAGMA journal_mode=WAL")
            con.execute("PRAGMA synchronous=NORMAL")
            have = [r[1] for r in con.execute("PRAGMA table_info(session_rows)")]
            if have != _KEYS + _COLS:
                con.execute("BEGIN IMMEDIATE")
                con.execute("DROP TABLE IF EXISTS session_rows")
                con.execute(_DDL)
                con.execute("COMMIT")
        except BaseException:
            con.close()
            raise
        return con

    def _run(self, work, begin="BEGIN IMMEDIATE"):
        """Run `work(con)` in one transaction. None, and no further cache use, when it cannot."""
        for last_try in (False, True):
            if self.path is None:
                return None
            try:
                con = self._connect()
                try:
                    con.execute(begin)
                    out = work(con)
                    con.execute("COMMIT")
                    return out
                finally:
                    con.close()  # rolls back an open transaction
            except (sqlite3.Error, OSError, UnicodeError) as e:
                corrupt = isinstance(e, sqlite3.DatabaseError) and not isinstance(
                    e, (sqlite3.OperationalError, sqlite3.ProgrammingError))
                if last_try or not corrupt or not self._reset():
                    print(f"stats: session cache not used ({e}); transcripts are parsed directly",
                          file=sys.stderr)
                    self.path = None
        return None

    def _reset(self) -> bool:
        """Delete a corrupt cache. One process at a time, and only after a second look, so a
        good file another process has just built is kept. The main file goes last: until then
        nobody can create a new one whose -wal this would delete."""
        try:
            fd = os.open(self.path.parent, os.O_RDONLY)
        except OSError:
            return False
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            try:
                con = self._connect()
                try:
                    if con.execute("PRAGMA quick_check").fetchone()[0] == "ok":
                        return True
                finally:
                    con.close()
            except sqlite3.OperationalError:
                return False
            except sqlite3.DatabaseError:
                pass
            for suffix in ("-wal", "-shm", ""):
                Path(f"{self.path}{suffix}").unlink(missing_ok=True)
            return True
        except OSError:
            return False
        finally:
            os.close(fd)
