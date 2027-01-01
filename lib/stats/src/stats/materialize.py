"""Materialize an IN-MEMORY DuckDB lens from the canonical files, per invocation.

`stats` is a projection: every query builds a fresh `:memory:` catalog, runs, and discards it.
A build reads only the sources of the tables the query names. The one file kept between runs is
the disposable `session_cache`; deleting it changes no answer. No source ledger is ever written.
The read guards (statement guard + a post-materialize `enable_external_access` latch) keep
user-supplied `query()` SQL from touching the filesystem.
"""

from __future__ import annotations

import json
import re

import duckdb

from . import adapters, ceremony, config, schemas

# Python-sourced tables: typed DDL columns, derived from the same `schemas.py`
# `(name, type)` spec that `adapters.py`'s column-name lists derive from. This
# used to be a second, hand-synced definition (the drift bug schemas.py's
# docstring describes); now there is exactly one spec per table.
_KIT_DDL = schemas.ddl(schemas.KIT_SCHEMA)
_TG_DDL = schemas.ddl(schemas.TG_SCHEMA)
_LEARNED_DDL = schemas.ddl(schemas.LEARNED_SCHEMA)
_KIT_GATES_DDL = schemas.ddl(schemas.KIT_GATES_SCHEMA)
_GIT_FIXES_DDL = schemas.ddl(schemas.GIT_FIXES_SCHEMA)
_IMPL_NOTES_DDL = schemas.ddl(schemas.IMPL_NOTES_SCHEMA)
_SESSIONS_DDL = schemas.ddl(schemas.SESSIONS_SCHEMA)
_SAFETY_DDL = schemas.ddl(schemas.SAFETY_SCHEMA)
_MEMORY_DDL = schemas.ddl(schemas.MEMORY_SCHEMA)
_REJECTED_FINDINGS_DDL = schemas.ddl(schemas.REJECTED_FINDINGS_SCHEMA)
_GIT_LINES_DDL = schemas.ddl(schemas.GIT_LINES_SCHEMA)
_SUBAGENT_RUNS_DDL = schemas.ddl(schemas.SUBAGENT_RUNS_SCHEMA)
_SUBAGENT_SCAN_DDL = schemas.ddl(schemas.SUBAGENT_SCAN_SCHEMA)
_LEDGER_LINES_DDL = schemas.ddl(schemas.LEDGER_LINES_SCHEMA)

# The transcript tables read about 2 GB of jsonl for a 14-day window on a busy host, so they
# fill only when a caller asks (the SQL names them, or `rebuild`/`show` names them). Every
# other query keeps its old cost; an unrequested table exists but is empty.
_HEAVY_TABLES = ("subagent_runs", "subagent_scan")
_HEAVY_RE = re.compile(r"\bsubagent_(runs|scan)\b", re.IGNORECASE)

# The ceremony lens window, set by `ceremony.from_lens` around one query and cleared after.
# `git_lines` and the transcript scan are bounded by its start, never full history.
_WINDOW: dict = {"frm": None, "to": None, "days": None}


def set_window(frm, to, days) -> None:
    _WINDOW.update(frm=frm, to=to, days=days)

# tide tables materialized (2 of the 5 documented; the rest intentionally omitted, see spec).
_TIDE_MOVES_COLS = (
    "id, ts, source_path, target_path, content_sha, size_bytes, route, confidence, "
    "ai_response_json, undone_at"
)
_TIDE_TIER_B_COLS = (
    "id, ts, cost_usd, input_tokens, output_tokens, cache_creation_tokens, "
    "cache_read_tokens, status, backend"
)

# Deterministic ORDER BY per table (spec-validate item 1): makes `show` output stable so
# the delete-and-rematerialize proof is contractual, not incidental on this host.
SHOW_ORDER = {
    "kit_runs": "rid",
    "kit_gates": "rid, gate",
    "git_fixes": "ts, sha, files",
    "impl_notes": "repo, file",
    "tide_moves": "id",
    "tide_tier_b_calls": "id",
    "tg_dialogs": "source_file, dialog_id",
    "learned": "date DESC, item, kind, home, status",
    "sessions": "first_ts, session_id",
    "safety": "ts, status",
    "memories": "store, slug",
    "rejected_findings": "repo, lens",
    "git_lines": "ts, sha",
    "subagent_runs": "first_ts, agent_id",
    "ledger_lines": "rid",
}

# Read-only query guard (layer 1). `pragma` is deliberately NOT allowlisted: DuckDB's
# assignment PRAGMAs (e.g. `PRAGMA profiling_output='...'`) write a FILE, which a
# read_only=True connection alone does not block. DESCRIBE/SHOW cover read introspection.
_READ_FIRST = {"select", "with", "from", "values", "table", "describe", "show",
               "explain", "summarize"}
_MUTATORS = re.compile(
    r"\b(insert|update|delete|drop|create|alter|attach|detach|copy|replace|truncate|"
    r"install|load|export|import|call|set|begin|commit|rollback|checkpoint|vacuum|"
    r"reset|use)\b",
    re.IGNORECASE,
)


_PY_TYPES = {"VARCHAR": (str,), "INTEGER": (int,), "BIGINT": (int,), "BOOLEAN": (bool,),
             "DOUBLE": (float, int)}


def _bulk_insert(con, name: str, types: list[str], rows) -> bool:
    """Insert all rows as ONE JSON parameter. `executemany` costs about 0.1 ms per VALUE (duckdb
    looks for pandas again each time), so 5,000 sessions took seconds. False, with nothing
    inserted, when a value does not have its column's plain type: the caller binds one by one."""
    if not all(v is None or type(v) in _PY_TYPES[t] for r in rows for v, t in zip(r, types)):
        return False
    cells = ", ".join(f"(r->>{i})::{t}" for i, t in enumerate(types))
    try:
        con.execute(f"INSERT INTO {name} SELECT {cells} FROM (SELECT unnest(?::JSON[]) AS r)",
                    [json.dumps(rows, allow_nan=False)])
    except (duckdb.Error, ValueError):
        return False
    return True


def _load_python_table(con, name: str, ddl: str, cols, rows):
    # Belt-and-suspenders (schemas.assert_parity): cols and ddl both derive from the
    # same schemas.py spec, so this should never fire; it guards against a future edit
    # re-forking the two representations. See schemas.py docstring.
    schemas.assert_parity(cols, ddl)
    con.execute(f"CREATE TABLE {name} ({ddl})")
    if rows and not _bulk_insert(con, name, [d.split()[1] for d in ddl.split(", ")], rows):
        placeholders = ", ".join(["?"] * len(cols))
        con.executemany(f"INSERT INTO {name} VALUES ({placeholders})", rows)


def _empty_tide_table(con, name: str, cols: str):
    con.execute(f"DROP TABLE IF EXISTS {name}")
    con.execute(f"CREATE TABLE {name} ({', '.join(c + ' VARCHAR' for c in cols.split(', '))})")


def _load_tide(con, names):
    """Copy tide's tables via a READ_ONLY sqlite ATTACH. Each table is copied
    INDEPENDENTLY (MED-3): a missing/older-schema table falls back to an empty table on
    its own, never discarding a sibling that copied fine.

    `config.tide_db_path()` is None when `STATS_TIDE_DB` is unset (ops-toolkit-
    specific source, no default post-05K-move): treated identically to "path does not
    exist", never a crash.
    """
    tide_db = config.tide_db_path()
    attached = False
    if tide_db is not None and tide_db.exists():
        try:
            con.execute(f"ATTACH '{tide_db}' AS tide_src (TYPE sqlite, READ_ONLY)")
            attached = True
        except duckdb.Error:
            attached = False
    for name, cols in (("tide_moves", _TIDE_MOVES_COLS),
                       ("tide_tier_b_calls", _TIDE_TIER_B_COLS)):
        if name not in names:
            continue
        src = "moves" if name == "tide_moves" else "tier_b_calls"
        copied = False
        if attached:
            try:
                con.execute(f"CREATE TABLE {name} AS SELECT * FROM tide_src.{src}")
                copied = True
            except duckdb.Error:
                copied = False
        if not copied:
            _empty_tide_table(con, name, cols)
    if attached:
        try:
            con.execute("DETACH tide_src")
        except duckdb.Error:
            pass


_MATERIALIZED_TABLES = (
    "kit_runs", "kit_gates", "git_fixes", "impl_notes", "tide_moves",
    "tide_tier_b_calls", "tg_dialogs", "learned", "sessions", "safety",
    "memories", "rejected_findings", "git_lines", "subagent_runs", "subagent_scan",
    "ledger_lines",
)


def _build_brackets(gate_rows, cols, exclude):
    """`(rid, start_epoch, end_epoch)` for every `build` gate row that has an OUTCOME bracket."""
    i = {c: n for n, c in enumerate(cols)}
    out = []
    for r in gate_rows:
        if (r[i["gate"]] or "").strip().lower() != "build" or ceremony.is_excluded(r[i["rid"]], exclude):
            continue
        try:
            out.append((r[i["rid"]], float(r[i["start_ts"]]), float(r[i["end_ts"]])))
        except (TypeError, ValueError):
            continue
    return out


# Tables with one reader and no input from another table.
_SIMPLE_TABLES = {
    "git_fixes": (_GIT_FIXES_DDL, adapters.read_git_fixes),
    "impl_notes": (_IMPL_NOTES_DDL, adapters.read_impl_notes),
    "tg_dialogs": (_TG_DDL, adapters.read_tgcleanup),
    "learned": (_LEARNED_DDL, adapters.read_learned),
    "sessions": (_SESSIONS_DDL, adapters.read_sessions),
    "safety": (_SAFETY_DDL, adapters.read_safety),
    "memories": (_MEMORY_DDL, adapters.read_memories),
    "rejected_findings": (_REJECTED_FINDINGS_DDL, adapters.read_rejected_findings),
}
_RUN_TABLES = {"kit_runs", "kit_gates", "ledger_lines"}


def _materialize(con, tables: set[str] | None = None) -> None:
    """Load `tables` (None: every table) into the given in-memory connection, reading only their
    sources. A table that is not asked for is NOT created, so a query that reaches one fails
    loudly instead of reading an empty table."""
    want = set(_MATERIALIZED_TABLES) if tables is None else tables
    windowed = want & {"git_lines", *_HEAVY_TABLES}  # bounded by the latest GATE timestamp
    if want & _RUN_TABLES or windowed:
        runs = adapters.read_runs()
        for name, ddl, cols, rows in (
                ("kit_runs", _KIT_DDL, adapters.KIT_COLUMNS, runs.kit),
                ("kit_gates", _KIT_GATES_DDL, adapters.KIT_GATES_COLUMNS, runs.gates),
                ("ledger_lines", _LEDGER_LINES_DDL, adapters.LEDGER_LINES_COLUMNS, runs.lines)):
            if name in want:
                _load_python_table(con, name, ddl, cols, rows)
    if windowed:
        gate_cols = adapters.KIT_GATES_COLUMNS
        exclude = config.exclude_rids()
        ts_i = gate_cols.index("ts")
        start, _end = ceremony.resolve_window(
            [(r[0], r[ts_i]) for r in runs.gates],
            _WINDOW["days"] or ceremony.DEFAULT_WINDOW_DAYS, _WINDOW["frm"], _WINDOW["to"], exclude)
        if "git_lines" in want:
            _load_python_table(con, "git_lines", _GIT_LINES_DDL, *adapters.read_git_lines(since=start))
        if want & set(_HEAVY_TABLES):
            rcols, rrows, scols, srows = adapters.read_subagents(
                since=start, brackets=_build_brackets(runs.gates, gate_cols, exclude))
            _load_python_table(con, "subagent_runs", _SUBAGENT_RUNS_DDL, rcols, rrows)
            _load_python_table(con, "subagent_scan", _SUBAGENT_SCAN_DDL, scols, srows)
    for name, (ddl, read) in _SIMPLE_TABLES.items():
        if name in want:
            _load_python_table(con, name, ddl, *read())
    if want & {"tide_moves", "tide_tier_b_calls"}:
        _load_tide(con, want)


# Words that can list the catalog or reach a table by a built name: duckdb does not report what
# they read, so any of them anywhere in the text means a full build.
_CATALOG_RE = re.compile(
    r"information_schema|duckdb_|pg_|pragma_|sqlite_|query_table|\b(?:query|show|describe)\b",
    re.IGNORECASE)


def _tables_in(sqls: list[str]) -> set[str] | None:
    """The lens tables the statements read, or None when that is not certain (SHOW, DESCRIBE, a
    catalog view, a name the lens does not have). Duckdb's own parser names them; it gives up on
    `JOIN ... USING`, and then every lens table whose name stands in the text counts."""
    known = set(_MATERIALIZED_TABLES)
    con = duckdb.connect(":memory:")
    try:
        con.execute("SET enable_external_access=false")  # a name lookup must not open a file
        found: set[str] = set()
        for sql in sqls:
            try:
                names = {n.lower() for n in con.get_table_names(sql)}
            except duckdb.Error:
                names = known & set(re.findall(r"\w+", sql.lower()))
            if not names or _CATALOG_RE.search(sql) or not names <= known:
                return None
            found |= names
        return found
    finally:
        con.close()


def rebuild() -> dict[str, int]:
    """Diagnostic probe: materialize in-memory + report a {table: row_count} map.
    The 'what would I see over the current log' surface of `stats rebuild` and `stats tables`."""
    con = duckdb.connect(":memory:")
    try:
        _materialize(con)
        return {t: con.execute(f"SELECT count(*) FROM {t}").fetchone()[0]
                for t in _MATERIALIZED_TABLES}
    finally:
        con.close()


def _read_conn(tables: set[str] | None = None, heavy: bool = True):
    """A FRESH in-memory connection with `tables` materialized from the log. None means every
    table; with `heavy` off the transcript tables then exist but stay empty.

    Security: materialization needs external filesystem access (the tide sqlite ATTACH), so
    the connection starts with it ON. Once materialization is done we LATCH it OFF
    (`SET enable_external_access=false`, a one-way DuckDB latch) BEFORE any user-supplied
    `query()` SQL runs, so a query can never COPY TO / read_csv / ATTACH a file. The
    statement guard (`is_read_only`) is the early, explicit refusal on top."""
    con = duckdb.connect(":memory:")
    if tables is not None or heavy:
        _materialize(con, tables)
    else:
        _materialize(con, set(_MATERIALIZED_TABLES) - set(_HEAVY_TABLES))
        con.execute(f"CREATE TABLE subagent_runs ({_SUBAGENT_RUNS_DDL})")
        con.execute(f"CREATE TABLE subagent_scan ({_SUBAGENT_SCAN_DDL})")
    try:
        con.execute("SET enable_external_access=false")
    except duckdb.Error:
        pass
    return con


def table_names() -> list[str]:
    return sorted(_MATERIALIZED_TABLES)


def show(name: str, limit: int | None = None):
    """Return (columns, rows) for a named table, in the pinned deterministic order."""
    if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", name):
        raise ValueError(f"invalid table name: {name!r}")
    if name not in _MATERIALIZED_TABLES:
        raise ValueError(f"no such table: {name} (have: {', '.join(table_names())})")
    con = _read_conn({name})
    try:
        order = SHOW_ORDER.get(name)
        sql = f"SELECT * FROM {name}"
        if order:
            sql += f" ORDER BY {order}"
        if limit is not None:
            sql += f" LIMIT {int(limit)}"
        rel = con.execute(sql)
        cols = [d[0] for d in rel.description]
        return cols, rel.fetchall()
    finally:
        con.close()


def is_read_only(sql: str) -> bool:
    """The statement guard: a read-only query starts with a read verb AND contains no
    mutating keyword. The read_only=True connection is the hard backstop; this is the
    early, explicit refusal (better error, refuses before touching DuckDB)."""
    stripped = re.sub(r"--[^\n]*", " ", sql)
    stripped = re.sub(r"/\*.*?\*/", " ", stripped, flags=re.DOTALL).strip().rstrip(";")
    if not stripped:
        return False
    # Reject multi-statement input: DuckDB executes every `;`-separated statement in one
    # call, so a read-verb FIRST statement cannot vouch for the rest. A read query is a
    # single statement (one trailing `;` already stripped above).
    if ";" in stripped:
        return False
    first = re.split(r"\s+", stripped, maxsplit=1)[0].lower()
    if first not in _READ_FIRST:
        return False
    return _MUTATORS.search(stripped) is None


def query(sql: str):
    """Run arbitrary READ-ONLY SQL (incl. cross-ledger JOINs). Read-only three ways:
    the statement guard (single read-verb statement, no mutator, no PRAGMA) refuses
    before execution; the connection is `read_only=True`; and `enable_external_access`
    is off so no statement can write the filesystem."""
    if not is_read_only(sql):
        raise PermissionError(
            "refused: read-only lens accepts only a single read query "
            "(SELECT/WITH/FROM/DESCRIBE/SHOW/EXPLAIN/SUMMARIZE), no mutating statements, "
            "no PRAGMA, no multi-statement"
        )
    return query_many([sql])[0]


def query_many(sqls: list[str]):
    """Several read-only queries on ONE lens build (a build costs minutes on a live corpus).
    Same guards as `query`; returns a `(cols, rows)` pair per statement, in order."""
    for sql in sqls:
        if not is_read_only(sql):
            raise PermissionError("refused: read-only lens accepts only single read queries")
    tables = _tables_in(sqls)
    con = _read_conn(tables, heavy=any(_HEAVY_RE.search(q) for q in sqls))
    try:
        out = []
        for sql in sqls:
            rel = con.execute(sql)
            out.append(([d[0] for d in rel.description], rel.fetchall()))
        return out
    finally:
        con.close()
