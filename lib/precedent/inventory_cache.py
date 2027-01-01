"""Incremental SQLite FTS5 cache for the inventory scan (inventory.py).

Stores scanned inventory units, section ops, items, and an FTS5 index in
`${XDG_CACHE_HOME:-~/.cache}/devkit/precedent/inventory.sqlite`. Each unit records stat
signatures only for the existing directories and files it actually inspects, skipping volatile
directories (`__pycache__`, `.git`, `node_modules`, `.venv`, `venv`, `site-packages`, `target`,
`dist`, `build`, and `.claude/worktrees`) and absent paths.

On a warm query, the DB is opened read-only and queried via FTS5. When a directory or file changes,
only the affected unit(s) are re-scanned and updated in place. Any read-only, corrupt, or unusable
cache falls back cleanly to a direct scan.

PRECEDENT_NO_CACHE=1 turns it off. PRECEDENT_CACHE_DIR moves it (default: the XDG cache dir).
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import sqlite3
import stat as stat_mod
import time
import urllib.parse
import zlib

VERSION = 2
KEEP = 8  # profiles kept per DB; oldest updated_ns go first
PRUNE_DIRS = frozenset((
    "__pycache__", ".git", "node_modules", ".venv", "venv",
    "site-packages", "target", "dist", "build",
))
TOKEN_SPLIT_RE = re.compile(r"[^a-z0-9]+")
_real_stat = os.stat


def enabled() -> bool:
    return not os.environ.get("PRECEDENT_NO_CACHE")


def cache_dir() -> str:
    return os.environ.get("PRECEDENT_CACHE_DIR") or os.path.join(
        os.environ.get("XDG_CACHE_HOME") or os.path.join(os.path.expanduser("~"), ".cache"),
        "devkit", "precedent")


def cache_db_path() -> str:
    return os.path.join(cache_dir(), "inventory.sqlite")


def profile_id(*key_parts: str) -> str:
    digest = hashlib.sha1("\0".join(os.path.abspath(p) for p in key_parts).encode()).hexdigest()
    return digest[:16]


def signature(path: str) -> list:
    try:
        st = _real_stat(path)
    except OSError:
        return [0]
    if stat_mod.S_ISDIR(st.st_mode):
        return [1, st.st_mtime_ns]
    return [2, st.st_mtime_ns, st.st_size, st.st_mode]


def is_pruned_path(path: str) -> bool:
    parts = path.split(os.sep)
    for i, part in enumerate(parts):
        if part in PRUNE_DIRS:
            return True
        if part == "worktrees" and i > 0 and parts[i - 1] == ".claude":
            return True
    return False


def deepest_existing_ancestor(path: str) -> str | None:
    cur = os.path.abspath(path)
    while True:
        if os.path.isdir(cur):
            return cur
        parent = os.path.dirname(cur)
        if parent == cur:
            return None
        cur = parent


def watches_valid(watches: list) -> bool:
    for p, sig in watches:
        if signature(p) != sig:
            return False
    return True


class WatchSet:
    """Collects stat signatures for existing directories and files only, excluding pruned dirs."""

    def __init__(self):
        self._map = {}

    def add(self, path: str) -> None:
        if not path:
            return
        try:
            abs_p = os.path.abspath(os.fspath(path))
        except TypeError:
            return
        if abs_p in self._map or is_pruned_path(abs_p):
            return
        sig = signature(abs_p)
        if sig[0] != 0:
            self._map[abs_p] = sig

    def dir(self, path: str) -> None:
        self.add(path)

    def file(self, path: str) -> None:
        self.add(path)

    def items(self) -> list:
        return [[p, sig] for p, sig in self._map.items()]


def _dedup_tokens(texts) -> str:
    seen = set()
    out = []
    for s in texts:
        if not s:
            continue
        for tok in TOKEN_SPLIT_RE.split(s.lower()):
            if tok and tok not in seen:
                seen.add(tok)
                out.append(tok)
    return " ".join(out)


def _term_forms_expr(term: str) -> str:
    forms = [term, term + "s", term + "es", term + "ed", term + "ing"]
    if term and term[-1].isalpha():
        dbl = term[-1]
        forms.append(term + dbl + "ed")
        forms.append(term + dbl + "ing")
    return "(" + " OR ".join(f'"{f}"' for f in forms) + ")"


def _single_fts_expr(terms: tuple, name_only: bool = False) -> str | None:
    n = len(terms)
    if n == 0:
        return None
    if n == 1:
        expr = _term_forms_expr(terms[0])
        return f"name : {expr}" if name_only else expr
    if n == 2:
        return f"{_term_forms_expr(terms[0])} AND {_term_forms_expr(terms[1])}"
    f0 = _term_forms_expr(terms[0])
    f1 = _term_forms_expr(terms[1])
    f2 = _term_forms_expr(terms[2])
    parts = [f"(({f0} AND {f1}) OR ({f0} AND {f2}) OR ({f1} AND {f2}))"]
    limit = min(n, 15)
    for i in range(3, limit, 2):
        if i + 1 < n:
            parts.append(f"({_term_forms_expr(terms[i])} OR {_term_forms_expr(terms[i + 1])})")
        else:
            parts.append(f"({_term_forms_expr(terms[i - 1])} OR {_term_forms_expr(terms[i])})")
    return " AND ".join(parts)


def build_fts_query(terms, query_terms_fn, clauses_cls) -> str | None:
    """Return an FTS5 MATCH expression that is a sound superset of score() > 0,
    None when no searchable terms exist, or '*' when full scan is safer (many clauses)."""
    if isinstance(terms, clauses_cls):
        if len(terms) > 16:
            return "*"
        sub_exprs = []
        for words in terms:
            ts = query_terms_fn(tuple(words))
            if not ts:
                continue
            sub = _single_fts_expr(ts, name_only=(len(ts) == 1))
            if sub:
                sub_exprs.append(f"({sub})")
        if not sub_exprs:
            return None
        return " OR ".join(sub_exprs)
    ts = query_terms_fn(tuple(terms))
    return _single_fts_expr(ts, name_only=False)


_SCHEMA_DDL = (
    "CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)",
    """CREATE TABLE profiles (
        profile_id TEXT PRIMARY KEY,
        root TEXT NOT NULL,
        kit_root TEXT NOT NULL,
        home TEXT NOT NULL,
        registry_path TEXT NOT NULL,
        meta_watches_json TEXT NOT NULL,
        layout_watches_json TEXT NOT NULL,
        updated_ns INTEGER NOT NULL
    )""",
    """CREATE TABLE units (
        profile_id TEXT NOT NULL,
        unit_key TEXT NOT NULL,
        unit_order INTEGER NOT NULL,
        watches_json TEXT NOT NULL,
        PRIMARY KEY (profile_id, unit_key)
    )""",
    """CREATE TABLE section_ops (
        profile_id TEXT NOT NULL,
        unit_key TEXT NOT NULL,
        unit_order INTEGER NOT NULL,
        seq INTEGER NOT NULL,
        op_type TEXT NOT NULL,
        title TEXT NOT NULL,
        skip_note TEXT
    )""",
    "CREATE INDEX idx_secops_order ON section_ops (profile_id, unit_order, seq)",
    "CREATE INDEX idx_secops_unit ON section_ops (profile_id, unit_key)",
    """CREATE TABLE entries (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        profile_id TEXT NOT NULL,
        unit_key TEXT NOT NULL,
        unit_order INTEGER NOT NULL,
        seq INTEGER NOT NULL,
        title TEXT NOT NULL,
        how TEXT NOT NULL,
        calls_json TEXT NOT NULL,
        text TEXT NOT NULL,
        item_json TEXT,
        dedup_kind TEXT NOT NULL,
        real_path TEXT NOT NULL,
        skill_dir_key TEXT NOT NULL,
        item_name_l TEXT NOT NULL,
        item_stem_l TEXT NOT NULL,
        suppressed INTEGER NOT NULL DEFAULT 0
    )""",
    "CREATE INDEX idx_entries_unit ON entries (profile_id, unit_key)",
    "CREATE INDEX idx_entries_name ON entries (profile_id, suppressed, item_name_l)",
    "CREATE INDEX idx_entries_stem ON entries (profile_id, suppressed, item_stem_l)",
    "CREATE VIRTUAL TABLE entries_fts USING fts5(name, body, tokenize='unicode61 remove_diacritics 0')",
)


def _ensure_schema(conn: sqlite3.Connection) -> None:
    try:
        row = conn.execute("SELECT value FROM meta WHERE key = 'schema_version'").fetchone()
        if row and row[0] == str(VERSION):
            return
    except sqlite3.OperationalError:
        pass
    for stmt in (
        "DROP TABLE IF EXISTS entries_fts",
        "DROP TABLE IF EXISTS entries",
        "DROP TABLE IF EXISTS section_ops",
        "DROP TABLE IF EXISTS units",
        "DROP TABLE IF EXISTS profiles",
        "DROP TABLE IF EXISTS meta",
    ):
        conn.execute(stmt)
    for stmt in _SCHEMA_DDL:
        conn.execute(stmt)
    conn.execute("INSERT INTO meta (key, value) VALUES ('schema_version', ?)", (str(VERSION),))


def _open_ro(db_path: str) -> sqlite3.Connection:
    uri = f"file:{urllib.parse.quote(os.path.abspath(db_path))}?mode=ro"
    return sqlite3.connect(uri, uri=True, timeout=5.0)


def _delete_unit(conn: sqlite3.Connection, pid: str, unit_key: str) -> None:
    conn.execute(
        "DELETE FROM entries_fts WHERE rowid IN (SELECT id FROM entries WHERE profile_id = ? AND unit_key = ?)",
        (pid, unit_key),
    )
    conn.execute("DELETE FROM entries WHERE profile_id = ? AND unit_key = ?", (pid, unit_key))
    conn.execute("DELETE FROM section_ops WHERE profile_id = ? AND unit_key = ?", (pid, unit_key))
    conn.execute("DELETE FROM units WHERE profile_id = ? AND unit_key = ?", (pid, unit_key))


def _delete_profile(conn: sqlite3.Connection, pid: str) -> None:
    conn.execute(
        "DELETE FROM entries_fts WHERE rowid IN (SELECT id FROM entries WHERE profile_id = ?)",
        (pid,),
    )
    conn.execute("DELETE FROM entries WHERE profile_id = ?", (pid,))
    conn.execute("DELETE FROM section_ops WHERE profile_id = ?", (pid,))
    conn.execute("DELETE FROM units WHERE profile_id = ?", (pid,))
    conn.execute("DELETE FROM profiles WHERE profile_id = ?", (pid,))


def _store_unit(conn: sqlite3.Connection, pid: str, unit_key: str, unit_order: int,
                watches: list, ops: list) -> None:
    _delete_unit(conn, pid, unit_key)
    conn.execute(
        "INSERT INTO units (profile_id, unit_key, unit_order, watches_json) VALUES (?, ?, ?, ?)",
        (pid, unit_key, unit_order, json.dumps(watches, separators=(",", ":"))),
    )
    sec_rows = []
    fts_rows = []
    for seq, op in enumerate(ops):
        kind = op[0]
        if kind == "ensure":
            sec_rows.append((pid, unit_key, unit_order, seq, "ensure", op[1], None))
        elif kind == "skip":
            sec_rows.append((pid, unit_key, unit_order, seq, "skip", op[1], op[2]))
        else:
            _, title, how, calls, text, item, dedup_kind, real_path, skill_dir_key = op
            item_json = (
                json.dumps({k: v for k, v in item.items() if k != "text"}, separators=(",", ":"))
                if item is not None else None
            )
            if item is not None:
                name_l = item["name"].lower()
                stem_l = os.path.splitext(name_l)[0] if item["kind"] == "script" else ""
            else:
                name_l = ""
                stem_l = ""
            raw_calls = json.dumps(calls, separators=(",", ":"))
            calls_stored = zlib.compress(raw_calls.encode("utf-8"), 1) if len(raw_calls) > 256 else raw_calls
            cur = conn.execute(
                "INSERT INTO entries "
                "(profile_id, unit_key, unit_order, seq, title, how, calls_json, text, item_json, "
                " dedup_kind, real_path, skill_dir_key, item_name_l, item_stem_l, suppressed) "
                "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0)",
                (pid, unit_key, unit_order, seq, title, how,
                 calls_stored, text, item_json,
                 dedup_kind, real_path, skill_dir_key, name_l, stem_l),
            )
            eid = cur.lastrowid
            fts_name = _dedup_tokens(c[0] for c in calls)
            fts_body = _dedup_tokens(c[1] for c in calls)
            fts_rows.append((eid, fts_name, fts_body))
    if fts_rows:
        conn.executemany(
            "INSERT INTO entries_fts (rowid, name, body) VALUES (?, ?, ?)",
            fts_rows,
        )
    if sec_rows:
        conn.executemany(
            "INSERT INTO section_ops (profile_id, unit_key, unit_order, seq, op_type, title, skip_note) "
            "VALUES (?, ?, ?, ?, ?, ?, ?)",
            sec_rows,
        )


def _recompute_suppressed(conn: sqlite3.Connection, pid: str) -> None:
    """Recompute cross-unit dedup flags in exact scan order."""
    seen_skills_real = set()
    seen_skills_dir = set()
    seen_reg_md = set()
    seen_paths = set()
    updates = []
    rows = conn.execute(
        "SELECT id, dedup_kind, real_path, skill_dir_key, suppressed "
        "FROM entries WHERE profile_id = ? ORDER BY unit_order, seq",
        (pid,),
    ).fetchall()
    for eid, dk, rp, sdk, cur_sup in rows:
        new_sup = 0
        if dk == "skill":
            if rp in seen_skills_real or sdk in seen_skills_dir:
                new_sup = 1
            else:
                seen_skills_real.add(rp)
                seen_skills_dir.add(sdk)
        elif dk == "reg_md":
            if rp in seen_reg_md:
                new_sup = 1
            else:
                seen_reg_md.add(rp)
        elif dk == "exec" or dk == "local_bin":
            if rp in seen_paths:
                new_sup = 1
        if new_sup == 0 and rp:
            seen_paths.add(rp)
        if new_sup != cur_sup:
            updates.append((new_sup, eid))
    if updates:
        conn.executemany("UPDATE entries SET suppressed = ? WHERE id = ?", updates)


def _meta_watches(registry_path: str, inv_file: str) -> list:
    ws = WatchSet()
    if registry_path:
        if os.path.isfile(registry_path):
            ws.file(registry_path)
        else:
            anc = deepest_existing_ancestor(registry_path)
            if anc:
                ws.dir(anc)
    ws.file(inv_file)
    ws.file(__file__)
    return ws.items()


def _query_sections(conn: sqlite3.Connection, pid: str, terms, words_str: str, flt, inv_mod):
    sec_rows = conn.execute(
        "SELECT unit_order, seq, op_type, title, skip_note "
        "FROM section_ops WHERE profile_id = ? ORDER BY unit_order, seq",
        (pid,),
    ).fetchall()

    fts_q = build_fts_query(terms, inv_mod.query_terms, inv_mod.Clauses)
    hit_rows = []
    if fts_q == "*":
        cand_rows = conn.execute(
            "SELECT id, unit_order, seq, title, how, calls_json, text, item_json "
            "FROM entries WHERE profile_id = ? AND suppressed = 0 ORDER BY unit_order, seq",
            (pid,),
        ).fetchall()
    elif fts_q is not None:
        cand_rows = conn.execute(
            "SELECT e.id, e.unit_order, e.seq, e.title, e.how, e.calls_json, e.text, e.item_json "
            "FROM entries_fts "
            "CROSS JOIN entries e ON e.id = entries_fts.rowid "
            "WHERE entries_fts MATCH ? AND e.profile_id = ? AND e.suppressed = 0",
            (fts_q, pid),
        ).fetchall()
        cand_rows.sort(key=lambda r: (r[1], r[2]))
    else:
        cand_rows = []

    items_by_id = {}
    for eid, uo, seq, title, how, calls_raw, text, item_json in cand_rows:
        calls = json.loads(
            zlib.decompress(calls_raw).decode("utf-8")
            if isinstance(calls_raw, (bytes, bytearray)) else calls_raw
        )
        s = inv_mod.eval_plan(terms, how, calls)
        if s > 0:
            item = json.loads(item_json) if item_json is not None else None
            if item is not None:
                item["text"] = text
                items_by_id[eid] = item
            hit_rows.append((uo, seq, title, s, text, item))

    sections = inv_mod.Sections(flt)
    sections.track_paths = False
    i = j = 0
    ns, nh = len(sec_rows), len(hit_rows)
    while i < ns or j < nh:
        take_sec = j >= nh or (
            i < ns and (sec_rows[i][0], sec_rows[i][1]) <= (hit_rows[j][0], hit_rows[j][1])
        )
        if take_sec:
            _, _, op_type, title, skip_note = sec_rows[i]
            if op_type == "ensure":
                sections.ensure(title)
            else:
                sections.set_skip(title, skip_note)
            i += 1
        else:
            _, _, title, s, text, item = hit_rows[j]
            sections.store(title, s, text, item)
            j += 1

    q = words_str.strip().lower()
    if q and len(q.split()) == 1:
        lookup = q[4:] if q.startswith("kit:") else q
        exact_rows = conn.execute(
            "SELECT id, text, item_json FROM entries "
            "WHERE profile_id = ? AND suppressed = 0 AND item_json IS NOT NULL "
            "AND (item_name_l = ? OR item_stem_l = ?) ORDER BY unit_order, seq",
            (pid, lookup, lookup),
        ).fetchall()
        for eid, text, item_json in exact_rows:
            if eid in items_by_id:
                continue
            item = json.loads(item_json)
            item["text"] = text
            items_by_id[eid] = item
            sections.catalog.append(item)

    return sections


def _check_profile_warm(conn: sqlite3.Connection, pid: str):
    """Return (True, None) when every meta/layout/unit watch matches, else (False, dirty_keys)."""
    row = conn.execute("SELECT value FROM meta WHERE key = 'schema_version'").fetchone()
    if not row or row[0] != str(VERSION):
        return False, None
    prow = conn.execute(
        "SELECT meta_watches_json, layout_watches_json FROM profiles WHERE profile_id = ?",
        (pid,),
    ).fetchone()
    if not prow:
        return False, None
    if not watches_valid(json.loads(prow[0])):
        return False, None
    if not watches_valid(json.loads(prow[1])):
        return False, None
    urows = conn.execute(
        "SELECT unit_key, watches_json FROM units WHERE profile_id = ?",
        (pid,),
    ).fetchall()
    dirty = []
    for ukey, wjson in urows:
        if not watches_valid(json.loads(wjson)):
            dirty.append(ukey)
    return (len(dirty) == 0), dirty


def _unlink_db_files(db_path: str) -> None:
    for suffix in ("", "-journal", "-wal", "-shm"):
        try:
            os.unlink(db_path + suffix)
        except OSError:
            pass


def _sync_and_query(db_path: str, pid: str, root: str, kit_root: str, home: str,
                    registry_path: str, registry_rows, terms, words_str: str, flt, inv_mod):
    os.makedirs(os.path.dirname(db_path), exist_ok=True)
    conn = sqlite3.connect(db_path, timeout=5.0, isolation_level=None)
    try:
        conn.execute("PRAGMA busy_timeout = 5000")
        conn.execute("BEGIN IMMEDIATE")
        try:
            _ensure_schema(conn)
            cur_meta = _meta_watches(registry_path, inv_mod.__file__)
            prow = conn.execute(
                "SELECT meta_watches_json, layout_watches_json FROM profiles WHERE profile_id = ?",
                (pid,),
            ).fetchone()
            existing_units = {
                ukey: (uorder, json.loads(wjson))
                for ukey, uorder, wjson in conn.execute(
                    "SELECT unit_key, unit_order, watches_json FROM units WHERE profile_id = ?",
                    (pid,),
                ).fetchall()
            }
            planned_units, new_layout = inv_mod.plan_units(root, kit_root, home, registry_rows)
            planned_keys = {ukey for ukey, _ in planned_units}
            changed = False

            for old_key in list(existing_units.keys()):
                if old_key not in planned_keys:
                    _delete_unit(conn, pid, old_key)
                    changed = True

            for order, (ukey, scan_fn) in enumerate(planned_units):
                existing = existing_units.get(ukey)
                if existing is not None:
                    old_order, old_watches = existing
                    if watches_valid(old_watches):
                        if old_order != order:
                            conn.execute(
                                "UPDATE units SET unit_order = ? WHERE profile_id = ? AND unit_key = ?",
                                (order, pid, ukey),
                            )
                            conn.execute(
                                "UPDATE section_ops SET unit_order = ? WHERE profile_id = ? AND unit_key = ?",
                                (order, pid, ukey),
                            )
                            conn.execute(
                                "UPDATE entries SET unit_order = ? WHERE profile_id = ? AND unit_key = ?",
                                (order, pid, ukey),
                            )
                            changed = True
                        continue
                rec = inv_mod.Recorder()
                rs = inv_mod.RecordingSections(rec)
                ws = WatchSet()
                scan_fn(rec, rs, ws)
                _store_unit(conn, pid, ukey, order, ws.items(), rs.ops)
                changed = True

            if changed or prow is None:
                _recompute_suppressed(conn, pid)

            conn.execute(
                "INSERT INTO profiles "
                "(profile_id, root, kit_root, home, registry_path, meta_watches_json, layout_watches_json, updated_ns) "
                "VALUES (?, ?, ?, ?, ?, ?, ?, ?) "
                "ON CONFLICT(profile_id) DO UPDATE SET "
                "root=excluded.root, kit_root=excluded.kit_root, home=excluded.home, "
                "registry_path=excluded.registry_path, meta_watches_json=excluded.meta_watches_json, "
                "layout_watches_json=excluded.layout_watches_json, updated_ns=excluded.updated_ns",
                (pid, root, kit_root, home, registry_path,
                 json.dumps(cur_meta, separators=(",", ":")),
                 json.dumps(new_layout, separators=(",", ":")),
                 time.time_ns()),
            )
            old_pids = [
                r[0] for r in conn.execute(
                    "SELECT profile_id FROM profiles ORDER BY updated_ns DESC LIMIT -1 OFFSET ?",
                    (KEEP,),
                ).fetchall()
            ]
            for old_pid in old_pids:
                _delete_profile(conn, old_pid)
            if conn.in_transaction:
                conn.execute("COMMIT")
        except Exception:
            if conn.in_transaction:
                try:
                    conn.execute("ROLLBACK")
                except sqlite3.Error:
                    pass
            raise
        return _query_sections(conn, pid, terms, words_str, flt, inv_mod)
    finally:
        conn.close()


def query_or_update(root: str, kit_root: str, home: str, registry_path: str,
                    registry_rows, terms, words_str: str, flt, inv_mod):
    """Return Sections served from SQLite FTS5 cache (read-only when warm, incremental on miss),
    or None if caching is unavailable/corrupt/read-only."""
    db_path = cache_db_path()
    pid = profile_id(root, kit_root, home, registry_path)

    if os.path.isfile(db_path):
        try:
            ro = _open_ro(db_path)
            try:
                warm, _dirty = _check_profile_warm(ro, pid)
                if warm:
                    return _query_sections(ro, pid, terms, words_str, flt, inv_mod)
            finally:
                ro.close()
        except sqlite3.DatabaseError:
            pass
        except (OSError, ValueError, RuntimeError):
            pass

    for attempt in range(2):
        try:
            return _sync_and_query(
                db_path, pid, root, kit_root, home, registry_path,
                registry_rows, terms, words_str, flt, inv_mod,
            )
        except sqlite3.DatabaseError:
            if attempt == 0:
                _unlink_db_files(db_path)
                continue
            return None
        except (OSError, ValueError, RuntimeError):
            return None
    return None
