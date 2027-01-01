"""The checks of test-lazy-cache.sh. argv: <temp dir> <lane-telemetry.sh>."""

import fcntl
import json
import multiprocessing
import os
import random
import signal
import sqlite3
import subprocess
import sys
import time
from pathlib import Path
from unittest import mock

import duckdb

from stats import adapters, materialize, schemas, session_cache

T, LANE_TELEMETRY = Path(sys.argv[1]), sys.argv[2]
RUNS, SESSIONS, CACHE = T / "log/runs", T / "sessions", T / "cache"
DB = CACHE / session_cache.FILE_NAME
PRIVATE_TEXT = "FAKE-PRIVATE_TEXT-a1b2c3"
failed = 0


def check(name, ok, detail=""):
    global failed
    failed += not ok
    print(f"{'PASS' if ok else 'FAIL'}  {name}{'' if ok else f' ({detail})'}")


def eq(name, got, want):
    check(name, got == want, f"want {want!r}, got {got!r}"[:600])


# ---- fixtures ----------------------------------------------------------------

def ts(n):
    return f"2026-03-01T{n // 3600:02d}:{n // 60 % 60:02d}:{n % 60:02d}.000Z"


def tool_result(n, text, is_error=False, **extra):
    return {"type": "user", "timestamp": ts(n), "message": {"role": "user", "content": [
        {"type": "tool_result", "content": text, "is_error": is_error}]}, **extra}


def assistant(n, text="done\n\U0001f431 Neko-san", stop="end_turn", tools=1):
    return {"type": "assistant", "timestamp": ts(n), "message": {
        "usage": {"input_tokens": n, "output_tokens": 2, "cache_read_input_tokens": 3,
                  "cache_creation_input_tokens": 4}, "stop_reason": stop,
        "content": [{"type": "text", "text": text}] + [{"type": "tool_use", "input": {}}] * tools}}


def write(path, lines):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(b"\n".join(
        x if isinstance(x, bytes) else json.dumps(x, ensure_ascii=False).encode() for x in lines) + b"\n")


def odd_line(r, n):
    """One line of a random kind, most of them shaped to fool a parser that does not decode."""
    dump = lambda d: json.dumps(d).encode()
    return r.choice([
        lambda: dump(tool_result(n, "x" * r.choice([5, 5000]))),
        lambda: dump(tool_result(n, "boom", is_error=True)),
        lambda: dump(tool_result(n, "boom", is_error="yes")),
        lambda: dump(tool_result(n, "boom", is_error=0)),
        lambda: json.dumps(tool_result(n, "a", True), separators=(",", ":")).encode(),
        lambda: dump(tool_result(n, json.dumps(assistant(n + 9000)))),
        lambda: dump(tool_result(n, "a", toolUseResult={"timestamp": ts(n + r.randint(-3000, 3000))})),
        lambda: dump(tool_result(n, "long " * 99))[: r.randint(1, 500)],
        lambda: dump({"timestamp": ts(n + 5000), "type": "user"}) + b"}",
        lambda: dump({"type": "snapshot", "snapshot": {"timestamp": ts(max(0, n - 2000))}}),
        lambda: dump({"type": "user", "timestamp": "timestamp"}),
        lambda: dump({"type": "user", "timestamp": 12}),
        lambda: dump({"type": "user", "timestamp": ts(n), "k": "timestamp"}),
        lambda: dump({"type": "user", "timestamp": "2026-03-09Tx \\ \" y"}),
        lambda: dump({"type": "system", "subtype": "compact_boundary", "timestamp": ts(n)}),
        lambda: dump({"type": "system", "subtype": "other", "timestamp": ts(n)}),
        lambda: dump(assistant(n)),
        lambda: dump(assistant(n, "no canary", r.choice(["end_turn", "tool_use"]), 2)),
        lambda: dump(assistant(n)).replace(b'"assistant"', b'"\\u0061ssistant"'),
        lambda: dump(tool_result(n, "x", True)).replace(b'"is_error"', b'"is\\u005ferror"'),
        lambda: dump({"type": "user", "timestamp": ts(n + 100)}).replace(b"timestamp", b"time\\u0073tamp"),
        lambda: b"[1, 2]", lambda: b"", lambda: b"  ", lambda: b"not json",
        lambda: b'\xff\xfe {"timestamp": "2026-03-01T23:00:00Z"}',
        lambda: dump({"type": "user", "timestamp": ts(n)}) + b"\r",
        lambda: dump({"type": "assistant", "timestamp": ts(n), "message": {
            "usage": {"input_tokens": "abc"}, "content": [3, {"type": "text", "text": "x"}]}}),
    ])()


# ---- P: parity -----------------------------------------------------------------

r = random.Random(7)
bad = 0
for i in range(1500):
    f = T / "fuzz/p" / f"s{i}.jsonl"
    step = r.choice([0, 1, 50])
    write(f, [odd_line(r, 4000 + k * step + r.choice([0, 0, r.randint(-900, 900)])) for k in range(r.randint(0, 14))])
    if i % 3 == 0:
        f.write_bytes(f.read_bytes()[:-r.randint(1, 30)])  # a run killed in the middle of a line
    fast = adapters._parse_session_file(f)
    with mock.patch.object(adapters, "_PENDING_MAX_BYTES", 300):
        small = adapters._parse_session_file(f)
    with mock.patch.object(adapters, "_skip_ts", lambda raw: None):
        slow = adapters._parse_session_file(f)
    bad += not fast == small == slow
eq("P-skip 1500 random transcripts: skipping lines gives the row of decoding every line", bad, 0)

big = T / "big/p/s.jsonl"
write(big, [assistant(1)] + [tool_result(k, "y" * 200_000) for k in range(2, 60)] + [assistant(60)])
with mock.patch.object(adapters.json, "loads", wraps=json.loads) as loads:
    row = adapters._parse_session_file(big)
check("P-decode at most 1 of 58 tool_result lines between two assistant lines is decoded",
      loads.call_count <= 5, loads.call_count)
eq("P-decode first and last ts are right", row[2:4], [ts(1), ts(60)])

LEDGERS = {
    "plain": "T1 | START | lane=full classified=lite type=feat ctype=bug repo=r=x\n"
             "T2 | GATE | review | ran | a | b\nT3 | GATE | ship | ran | ok\nT4 | GATE | x | rejected | n\n",
    "a-b": "T1 | START | lane=a  classified=a\tx type=t\nT2 | START | lane=b\nT3 | START-AMEND | lane=c\n",
    "a": "T1 | START-AMEND | lane=c\nT2 | START | lane=z repo=late\nT3 | GATE | review | ran\n",
    "empty": "", "blank": "\n", "no-newline": "T1 | GATE | ship | ran", "no-start": "T1 | GATE | y | override | z\n",
    "multi-line": "T1 | START | lane=full\nT2 | GATE | review | ran | one\ttab\ncontinued text\n\n",
    "odd": "x\nT | GATE\nT | GATE | g\n | START | =v lane=\nT | OUTCOME | g | end | at=1 caught=true\n",
    "short-sep": "T1 |START | lane=q\nT2 | GATE |review | ran | r\nT3  |  GATE | s | ran | r\n",
    ".hidden": "T1 | START | lane=h\n", "viet": "T1 | START | lane=full repo=dự-án\nT2 | GATE | review | ran | tốt\n",
}
for name, text in LEDGERS.items():
    (RUNS / f"{name}.log").write_text(text, encoding="utf-8")
(RUNS / "dir.log").mkdir()
(RUNS / "gone.log").symlink_to(T / "nowhere")
shell = subprocess.run(["bash", "-c", 'source "$1" >/dev/null 2>&1 || true; set +e; _rows', "_", LANE_TELEMETRY],
                       capture_output=True, text=True).stdout
want = sorted(ln.split("\t") for ln in shell.splitlines())
eq("P-kit-rows read_kit gives the rows of lane-telemetry _rows()",
   [[str(v) for v in r] for r in adapters.read_kit()[1]], want)
check("P-kit-rows the shell side gave a row per ledger", len(want) == len(LEDGERS) - 1, len(want))
(RUNS / "bytes.log").write_bytes(b"T1 | START | lane=full repo=\xff\xfe\r\nT2 | GATE | ship | ran\r\n")
eq("P-kit-rows a byte that is not UTF-8 and CRLF ends do not break the pass",
   [r[11] for r in adapters.read_kit()[1] if r[0] == "bytes"], [1])

COLS = "s VARCHAR, i INTEGER, b BIGINT, f DOUBLE, t BOOLEAN"
VALUES = [["it's \"q\" \\ \n\t", 1, 2**62, 0.1, True], [None] * 5, ["null", -5, 0, 3, False],
          ["", 0, -2**63, 1e-300, None], ["dự án \U0001f431", 2**31 - 1, 7, 1e22, True], ["\x01{}[]", 1, 1, -0.0, True]]
con = duckdb.connect(":memory:")
con.execute(f"CREATE TABLE a ({COLS}); CREATE TABLE b ({COLS})")
check("P-bulk plain rows load in bulk",
      materialize._bulk_insert(con, "a", ["VARCHAR", "INTEGER", "BIGINT", "DOUBLE", "BOOLEAN"], VALUES))
con.executemany("INSERT INTO b VALUES (?, ?, ?, ?, ?)", VALUES)
eq("P-bulk the same values as executemany", con.execute("FROM a").fetchall(), con.execute("FROM b").fetchall())
for odd in (["x", 1.5, 1, 1.0, True], ["x", 1, 1, float("nan"), True], [5, 1, 1, 1.0, True], ["x", 2**40, 1, 1.0, True]):
    check(f"P-bulk leaves {odd} to executemany", not materialize._bulk_insert(
        con, "a", ["VARCHAR", "INTEGER", "BIGINT", "DOUBLE", "BOOLEAN"], [VALUES[0], odd]))
eq("P-bulk a refused batch inserts nothing", con.execute("SELECT count(*) FROM a").fetchone()[0], len(VALUES))


# ---- L: laziness ---------------------------------------------------------------

READERS = ["read_runs", "read_git_lines", "read_subagents", "read_git_fixes", "read_impl_notes", "read_tgcleanup",
           "read_learned", "read_sessions", "read_safety", "read_memories", "read_rejected_findings"]


def calls(work):
    """{reader: call count} of every adapter reader while `work()` runs."""
    spies = {n: mock.Mock(wraps=getattr(adapters, n)) for n in READERS}
    simple = {t: (ddl, spies[read.__name__]) for t, (ddl, read) in materialize._SIMPLE_TABLES.items()}
    with mock.patch.multiple(adapters, **spies), mock.patch.object(materialize, "_SIMPLE_TABLES", simple):
        work()
    return {n: s.call_count for n, s in spies.items() if s.call_count}


NO_HEAVY = {n: 1 for n in READERS if n != "read_subagents"}
Q = materialize.query
for name, work, want in [
    ("show kit_runs", lambda: materialize.show("kit_runs"), {"read_runs": 1}),
    ("show sessions", lambda: materialize.show("sessions"), {"read_sessions": 1}),
    ("show git_lines", lambda: materialize.show("git_lines"), {"read_runs": 1, "read_git_lines": 1}),
    ("three run tables in one query", lambda: Q(
        "SELECT * FROM kit_runs JOIN kit_gates USING (rid) JOIN ledger_lines USING (rid)"), {"read_runs": 1}),
    ("a query that only says `sessions` as an alias and in a comment", lambda: Q(
        "SELECT count(*) AS sessions FROM KIT_Gates -- sessions"), {"read_runs": 1}),
    ("a CTE over two tables", lambda: Q(
        "WITH c AS (SELECT rid FROM main.kit_gates) SELECT * FROM c, (SELECT 1 FROM safety)"),
     {"read_runs": 1, "read_safety": 1}),
    ("SHOW TABLES falls back to every table but the transcripts", lambda: Q("SHOW TABLES"), NO_HEAVY),
    ("a catalog view falls back", lambda: Q("SELECT * FROM kit_runs, information_schema.tables"), NO_HEAVY),
    ("a table named by a string falls back", lambda: Q("FROM query_table('kit_' || 'runs')"), NO_HEAVY),
    ("SHOW TABLES inside a query falls back", lambda: Q("SELECT count(*) FROM kit_runs, (SHOW TABLES)"), NO_HEAVY),
    ("sqlite_master falls back", lambda: Q("SELECT count(*) FROM kit_runs, sqlite_master"), NO_HEAVY),
    ("a quoted query() falls back", lambda: Q("""SELECT * FROM kit_runs, "query"('FROM sqlite_master')"""), NO_HEAVY),
    ("a transcript table is read when named", lambda: Q("FROM subagent_scan"), {"read_runs": 1, "read_subagents": 1}),
    ("tables builds every table once", materialize.rebuild, {**NO_HEAVY, "read_subagents": 1}),
]:
    eq(f"L-reads {name}", calls(work), want)
eq("L-fallback SHOW TABLES lists every table", [r[0] for r in Q("SHOW TABLES")[1]], materialize.table_names())
try:
    Q("SELECT * FROM kit_runz")
    check("L-unknown a wrong table name is an error", False)
except duckdb.Error as e:
    check("L-unknown a wrong table name is an error that still suggests the right one", "kit_runs" in str(e), e)
outside = T / "outside.csv"
outside.write_text("a\n1\n")
try:
    Q(f"SELECT * FROM kit_runs, read_csv('{outside}')")
    check("L-guard a file read stays refused", False)
except duckdb.Error:
    check("L-guard a file read stays refused", True)


# ---- C: cache ------------------------------------------------------------------

def parsed(root=SESSIONS):
    """(rows, names of the files that were parsed) of one read."""
    with mock.patch.object(adapters, "_parse_session_file", wraps=adapters._parse_session_file) as p:
        rows = adapters.read_sessions(root)[1]
    return rows, sorted(c.args[0].stem for c in p.call_args_list)


def direct(root=SESSIONS):
    """The rows with the cache off."""
    with mock.patch.dict(os.environ, STATS_CACHE_DIR=""):
        return adapters.read_sessions(root)[1]


for i in range(40):
    write(SESSIONS / f"proj-{i % 3}" / f"s{i:02d}.jsonl",
          [assistant(i), tool_result(i + 5, PRIVATE_TEXT * 50), {"type": "custom-title", "t": PRIVATE_TEXT}])
write(SESSIONS / "proj-0/junk.jsonl", [b"{}"])
write(SESSIONS / "proj-0/leaky.jsonl", [{"type": "user", "timestamp": f"2026-03-01T00:00:00Z {PRIVATE_TEXT}"}])
DB.unlink(missing_ok=True)
materialize.query("SELECT count(*) FROM kit_gates")
check("C-lazy a query without sessions makes no cache file", not DB.exists())
truth = direct()
check("C-off an empty STATS_CACHE_DIR writes nothing", not DB.exists())
rows, files = parsed()
eq("C-cold every file is parsed once", len(files), 42)
eq("C-cold rows equal the uncached rows", rows, truth)
eq("C-mode only the owner can read the cache", oct(DB.stat().st_mode & 0o777), "0o600")
rows, files = parsed()
eq("C-warm only the file with text in its timestamp is parsed again", files, ["leaky"])
eq("C-warm rows equal the uncached rows", rows, truth)
check("C-private the cache holds no transcript text",
      all(PRIVATE_TEXT.encode() not in p.read_bytes() for p in CACHE.iterdir()))
stored = [d[1] for d in sqlite3.connect(DB).execute("PRAGMA table_info(session_rows)")]
eq("C-private the cache has only the key and the SESSIONS_SCHEMA columns", stored,
   ["path", "mtime_ns", "size_bytes", "schema_version", *schemas.column_names(schemas.SESSIONS_SCHEMA)])
(SESSIONS / "proj-0/leaky.jsonl").unlink()

with (SESSIONS / "proj-1/s01.jsonl").open("ab") as fh:
    fh.write(json.dumps(assistant(3000)).encode() + b"\n")
(SESSIONS / "proj-2/s02.jsonl").unlink()
rows, files = parsed()
eq("C-append only the grown file is parsed", files, ["s01"])
eq("C-append rows equal the uncached rows", rows, direct())
paths = [p for (p,) in sqlite3.connect(DB).execute("SELECT path FROM session_rows")]
check("C-prune the rows of deleted files are gone", len(paths) == 40 and all(os.path.exists(p) for p in paths), len(paths))

write(T / "other/p/o.jsonl", [assistant(1)])
parsed(T / "other")
eq("C-roots a second root does not evict the first", parsed()[1], [])
(T / "other/p/o.jsonl").unlink()
parsed()
eq("C-roots a dead row of another root is pruned",
   sqlite3.connect(DB).execute("SELECT count(*) FROM session_rows").fetchone()[0], 40)

with mock.patch.object(session_cache, "SCHEMA_VERSION", 999):
    eq("C-version a new parser version parses everything again", len(parsed()[1]), 40)
parsed()
with mock.patch.object(subprocess, "run", side_effect=AssertionError("spawned a process")):
    eq("C-warm `show sessions` starts no process", len(materialize.show("sessions")[1]), 39)

f = SESSIONS / "proj-1/s04.jsonl"
before = f.stat()
with f.open("ab") as fh:
    fh.write(json.dumps(assistant(3500)).encode() + b"\n")
os.utime(f, ns=(before.st_atime_ns, before.st_mtime_ns))
eq("C-size a new size with the old mtime is parsed again", parsed()[1], ["s04"])
with mock.patch.object(os, "access", lambda p, mode: Path(p) != f):
    check("C-unreadable a cached transcript that cannot be read gives no row",
          "s04" not in [r[0] for r in parsed()[0]])
parsed()
(T / "real/deep").mkdir(parents=True)
(T / "link").symlink_to(T / "real/deep")
write(T / "real/sess/p/linked.jsonl", [assistant(1)])
eq("C-symlink `link/..` is resolved by the system, not as text",
   [r[0] for r in parsed(T / "link/../sess")[0]], ["linked"])

real = adapters._parse_session_file


def grow(path):
    row = real(path)
    with path.open("ab") as fh:
        fh.write(json.dumps(assistant(7000)).encode() + b"\n")
    return row


f = SESSIONS / "proj-0/s00.jsonl"
os.utime(f, ns=(1, 1))
with mock.patch.object(adapters, "_parse_session_file", grow):
    adapters.read_sessions()
eq("C-race a file that grew during its parse is parsed again", parsed()[1], ["s00"])
eq("C-race then the rows are right", parsed()[0], direct())


# ---- B: bad state --------------------------------------------------------------

truth = direct()


def heals(name):
    eq(f"B-{name} the rows are right", parsed()[0], truth)
    eq(f"B-{name} the next run is warm again", parsed(), (truth, []))


good = DB.read_bytes()
DB.write_bytes(b"this is not a database " * 400)
heals("garbage")
DB.write_bytes(good[: len(good) // 2])
heals("truncated")
DB.write_bytes(good[:4096] + b"\0" * (len(good) - 4096))
heals("zeroed")
DB.write_bytes(b"")
heals("empty")
for side in ("-wal", "-shm"):
    Path(f"{DB}{side}").write_bytes(b"junk" * 3000)
heals("stray-wal")
DB.unlink()
old = sqlite3.connect(DB)
old.executescript("CREATE TABLE session_rows (path TEXT, x INTEGER); INSERT INTO session_rows VALUES ('p', 1)")
old.close()
heals("old-layout")

for name, damage in (("bad-utf8", "first_ts = CAST(x'ff3132' AS TEXT)"), ("null-path", "path = NULL"),
                     ("other-name", "session_id = 's99'"), ("bad-type", "input_tokens = 'many'")):
    con = sqlite3.connect(DB, isolation_level=None)
    con.execute(f"UPDATE session_rows SET {damage} WHERE path LIKE '%s05.jsonl'")
    con.close()
    heals(f"row-{name}")
cache = session_cache.SessionCache(CACHE)
check("B-reset a healthy cache survives a second look", cache._reset() and parsed()[1] == [])
lock_dir = os.open(CACHE, os.O_RDONLY)
fcntl.flock(lock_dir, fcntl.LOCK_EX)
check("B-reset only one process at a time may delete", not cache._reset())
os.close(lock_dir)

with mock.patch.object(session_cache, "BUSY_TIMEOUT_S", 0.05):
    lock = sqlite3.connect(DB, isolation_level=None)
    lock.execute("BEGIN IMMEDIATE")
    os.utime(f, ns=(5, 5))
    eq("B-locked a writer's lock: the rows are right", parsed()[0], truth)
    lock.execute("ROLLBACK")
    lock.close()
    lock = sqlite3.connect(DB, isolation_level=None)
    lock.execute("PRAGMA locking_mode=EXCLUSIVE")
    lock.execute("BEGIN EXCLUSIVE")
    lock.execute("DELETE FROM session_rows WHERE path = 'none'")
    eq("B-locked an exclusive lock: the rows are right", parsed()[0], truth)
    lock.execute("ROLLBACK")
    lock.close()
check("B-locked a locked cache is not deleted", sqlite3.connect(DB).execute(
    "SELECT count(*) FROM session_rows WHERE path IS NOT NULL").fetchone()[0] == 40)
heals("unlocked")

for name, where in (("file-in-the-way", T / "outside.csv" / "x"), ("no-permission", Path("/proc/nope"))):
    with mock.patch.dict(os.environ, STATS_CACHE_DIR=str(where)):
        eq(f"B-{name} the rows are right", parsed()[0], truth)
ro = T / "ro"
ro.mkdir()
ro.chmod(0o500)  # root writes here anyway; for everyone else this is the read-only case
with mock.patch.dict(os.environ, STATS_CACHE_DIR=str(ro)):
    eq("B-read-only the rows are right", parsed()[0], truth)
ro.chmod(0o700)
(T / "dir" / session_cache.FILE_NAME).mkdir(parents=True)
with mock.patch.dict(os.environ, STATS_CACHE_DIR=str(T / "dir")):
    eq("B-directory a directory with the cache's name: the rows are right", parsed()[0], truth)


def killed():
    """Parse half of the files, then die without any cleanup."""
    n = [0]

    def dying(path):
        n[0] += 1
        if n[0] > 20:
            os.kill(os.getpid(), signal.SIGKILL)
        return real(path)
    adapters._parse_session_file = dying
    adapters._SAVE_EVERY_BYTES = 0
    adapters.read_sessions()


fork = multiprocessing.get_context("fork")
DB.unlink()
p = fork.Process(target=killed)
p.start()
p.join()
eq("B-killed the run died", p.exitcode, -signal.SIGKILL)
rows, files = parsed()
eq("B-killed the next run parses only what was not saved", len(files), 20)
eq("B-killed the rows are right", rows, truth)


def racer(start, out):
    start.wait()
    out.put(adapters.read_sessions()[1] == truth)


for name, before in (("cold", None), ("corrupt", b"junk" * 5000), ("warm", DB.read_bytes())):
    for suffix in ("", "-wal", "-shm"):
        Path(f"{DB}{suffix}").unlink(missing_ok=True)
    if before is not None:
        DB.write_bytes(before)
    start, out = fork.Event(), fork.Queue()
    racers = [fork.Process(target=racer, args=(start, out)) for _ in range(6)]
    for p in racers:
        p.start()
    start.set()
    eq(f"B-race 6 runs at once on a {name} cache all give the right rows", [out.get() for _ in racers], [True] * 6)
    for p in racers:
        p.join()
    eq(f"B-race {name}: the cache works afterwards", parsed()[0], truth)
    eq(f"B-race {name}: and is whole", sqlite3.connect(DB).execute("PRAGMA integrity_check").fetchone()[0], "ok")

print(f"== {failed} failed ==")
sys.exit(1 if failed else 0)
