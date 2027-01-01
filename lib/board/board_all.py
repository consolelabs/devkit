#!/usr/bin/env python3
"""Single-process cross-repo renderer for `board all` (board.sh).

Reads boards.txt, states.tsv, and every registered BACKLOG.md in one Python process,
running local git upstream staleness probes in a bounded thread pool (never fetching,
failing open on missing/detached/unreachable remotes). Output matches backlog.sh and
board.sh byte-for-byte.
"""
from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
import os
import re
import subprocess
import sys

TAG_STRIP_RE = re.compile(r"#[uf]-(?:hi|mid|lo)")
FIRST_TAG_RE = re.compile(r"#[a-z][a-z0-9-]*")
LEARN_CLASS_RE = re.compile(r"#(?:eval|triage|absorb|learning)(?:[^a-z0-9-]|$)")
LEAD_SPLIT_RE = re.compile(r"[ \[(]")
STALE_TIMEOUT_S = 2.0
MAX_WORKERS = 16


def load_states(path: str):
    order = []
    known = set()
    inflight = set()
    with open(path, encoding="utf-8", errors="ignore") as fh:
        for raw in fh:
            line = raw.rstrip("\r\n")
            if not line or line.startswith("#"):
                continue
            parts = line.split("\t")
            if len(parts) < 2:
                continue
            st, cls = parts[0], parts[1]
            order.append(st)
            known.add(st)
            if cls == "active" and st != "queued":
                inflight.add(st)
    return order, known, inflight


def load_registry(path: str):
    home = os.environ.get("HOME", "")
    entries = []
    with open(path, encoding="utf-8", errors="ignore") as fh:
        for raw in fh:
            fields = raw.split()
            if not fields:
                continue
            name = fields[0]
            if name.startswith("#"):
                continue
            bpath = fields[1] if len(fields) > 1 else ""
            if bpath.startswith("~") and home:
                bpath = home + bpath[1:]
            entries.append((name, bpath))
    return entries


def behind_count(backlog_path: str):
    d = os.path.dirname(backlog_path) or "."
    env = dict(os.environ)
    env["GIT_TERMINAL_PROMPT"] = "0"
    try:
        r = subprocess.run(
            ["git", "-C", d, "rev-list", "--count", "HEAD..@{u}"],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            stdin=subprocess.DEVNULL,
            text=True,
            timeout=STALE_TIMEOUT_S,
            env=env,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if r.returncode != 0:
        return None
    val = r.stdout.strip()
    if not val.isdigit():
        return None
    n = int(val)
    return n if n > 0 else None


def stale_marker(count) -> str:
    return f" [STALE: {count} behind upstream]" if count else ""


def stale_trailer(stale_items) -> str:
    if not stale_items:
        return ""
    return "\nSTALE CHECKOUTS, rows above may be out of date: " + " ".join(stale_items) + "\n"


def read_lines(path: str):
    with open(path, encoding="utf-8", errors="ignore") as fh:
        return [ln.rstrip("\r\n") for ln in fh]


def parse_backlog_rows(lines, id_re):
    rows = []
    for line in lines:
        if not id_re.match(line):
            continue
        parts = line.split("|")
        if len(parts) < 3:
            continue
        rid = parts[1].strip()
        title = parts[2].strip().replace("**", "")
        if len(title) > 72:
            title = title[:69] + "..."
        status = parts[-2].strip()
        lead = LEAD_SPLIT_RE.split(status, 1)[0]
        rows.append((rid, title, lead))
    return rows


def render_board(rows, states_order, known_states) -> str:
    by_state = {}
    unrec = []
    for rid, title, lead in rows:
        if lead in known_states:
            by_state.setdefault(lead, []).append((rid, title))
        else:
            unrec.append((rid, title, lead))
    out = []
    any_found = False
    for st in states_order:
        items = by_state.get(st)
        if not items:
            continue
        any_found = True
        out.append(f"{st}:")
        for rid, title in items:
            out.append(f"  {rid}  {title}")
    if unrec:
        out.append("UNRECOGNIZED:")
        for rid, title, lead in unrec:
            out.append(f"  {rid}  {title}  (status: {lead})")
    if not any_found:
        out.append("(no Active-queue rows found)")
    return "\n".join(out)


def render_next(rows) -> str:
    for rid, _title, lead in rows:
        if lead == "queued":
            return rid
    return "(no queued items)"


def render_priority(lines, prio_re, inflight_states, mode: str, cls: str) -> str:
    if mode not in ("counts", "brief", "overview", "full"):
        mode = "overview"
    if cls not in ("all", "work", "learn"):
        cls = "all"
    inflight = []
    t1, t2, t3, t4 = [], [], [], []
    unclass = 0
    hidden = 0
    for line in lines:
        if not prio_re.match(line):
            continue
        parts = line.split("|")
        if len(parts) < 3:
            continue
        rid = parts[1].strip()
        title_raw = parts[2].strip()
        title = title_raw[:49] + "..." if len(title_raw) > 52 else title_raw
        status = parts[-2].strip()
        lead = LEAD_SPLIT_RE.split(status, 1)[0]
        if lead in inflight_states:
            inflight.append(f"  {rid:<8} {title}  [{lead}]")
            continue
        if lead != "queued":
            continue
        is_learn = bool(LEARN_CLASS_RE.search(title_raw))
        if cls == "work" and is_learn:
            hidden += 1
            continue
        if cls == "learn" and not is_learn:
            hidden += 1
            continue
        if "#u-hi" in line:
            u = "hi"
        elif "#u-mid" in line:
            u = "mid"
        elif "#u-lo" in line:
            u = "lo"
        else:
            u = "?"
        if "#f-hi" in line:
            f = "hi"
        elif "#f-mid" in line:
            f = "mid"
        elif "#f-lo" in line:
            f = "lo"
        else:
            f = "?"
        stripped = TAG_STRIP_RE.sub("", line)
        m = FIRST_TAG_RE.search(stripped)
        wt = f"  {m.group(0)}" if m else ""
        dl = "  [deadline]" if "deadline" in line.lower() else ""
        row = f"  {rid:<8} {title}{wt}{dl}"
        if u == "hi" and f == "hi":
            t1.append(row)
        elif u == "hi":
            t2.append(row)
        elif f == "hi":
            t3.append(row)
        else:
            t4.append(row)
        if u == "?" or f == "?":
            unclass += 1

    is_c = mode == "counts"
    is_b = mode == "brief"
    is_f = mode == "full"
    out = []
    if inflight:
        out.append(f"IN FLIGHT        {len(inflight)}")
        if not is_c:
            out.extend(inflight)
            out.append("")
    out.append(f"DO NOW           (u-hi  f-hi)         {len(t1)}")
    if not is_c:
        out.extend(t1)
    out.append(f"URGENT, HARDER   (u-hi  f-mid|lo)     {len(t2)}")
    if not is_c:
        out.extend(t2)
    out.append(f"QUICK WINS       (u-lo|mid  f-hi)     {len(t3)}")
    if not is_c and not is_b:
        out.extend(t3)
    out.append(f"THE REST         (other queued)       {len(t4)}")
    if not is_c and not is_b:
        cap = 0 if is_f else 15
        lim = cap if (cap > 0 and len(t4) > cap) else len(t4)
        out.extend(t4[:lim])
        if cap > 0 and len(t4) > cap:
            out.append(f"  +{len(t4) - cap} more  (board priority full)")
    if unclass > 0 and not is_c:
        out.append(f"\n({unclass} queued row(s) missing #u/#f -- classify them)")
    if hidden > 0 and not is_c:
        kind = "learn-class" if cls == "work" else "work-class"
        alt = "learn" if cls == "work" else "all"
        out.append(f"\n({hidden} {kind} row(s) hidden -- priority {mode} {alt} shows them)")
    return "\n".join(out)


def _letter(x: str) -> str:
    return {"hi": "h", "mid": "m", "lo": "l"}.get(x, "?")


def render_priority_matrix(entries, prio_re, inflight_states, file_lines) -> str:
    repos = []
    counts = {}
    items = {}
    totals = [0, 0, 0, 0, 0]
    width = 6
    for name, path in entries:
        lines = file_lines.get(path)
        if lines is None:
            continue
        hi = mid = lo = unt = exc = 0
        for line in lines:
            if not prio_re.match(line):
                continue
            parts = line.split("|")
            if len(parts) < 3:
                continue
            rid = parts[1].strip()
            title = parts[2].strip()
            status = parts[-2].strip()
            lead = LEAD_SPLIT_RE.split(status, 1)[0]
            if lead in inflight_states:
                exc += 1
                continue
            if lead != "queued":
                continue
            if "#u-hi" in line:
                u = "hi"
            elif "#u-mid" in line:
                u = "mid"
            elif "#u-lo" in line:
                u = "lo"
            else:
                u = "?"
            if "#f-hi" in line:
                f = "hi"
            elif "#f-mid" in line:
                f = "mid"
            elif "#f-lo" in line:
                f = "lo"
            else:
                f = "?"
            if u == "hi":
                hi += 1
            elif u == "mid":
                mid += 1
            elif u == "lo":
                lo += 1
            else:
                unt += 1
            if u != "?":
                items.setdefault((name, u), []).append(
                    f"  {rid:<8} [{_letter(u)}/{_letter(f)}]  {title}\n"
                )
        repos.append(name)
        counts[name] = (hi, mid, lo, unt, exc)
        totals[0] += hi
        totals[1] += mid
        totals[2] += lo
        totals[3] += unt
        totals[4] += exc
        if len(name) > width:
            width = len(name)

    out = [
        "Priority matrix (queued rows, all repos) -- urgency x repo\n",
        f"{'repo':<{width}}  {'HIGH u':>6} {'MID u':>6} {'LOW u':>6} {'untagged':>9} {'executing':>10}",
    ]
    for r in repos:
        hi, mid, lo, unt, exc = counts[r]
        if hi + mid + lo + unt + exc > 0:
            out.append(f"{r:<{width}}  {hi:>6} {mid:>6} {lo:>6} {unt:>9} {exc:>10}")
    out.append(
        f"{'total queued':<{width}}  {totals[0]:>6} {totals[1]:>6} {totals[2]:>6} {totals[3]:>9} {totals[4]:>10}"
    )
    out.append("\nLegend: [u/f] = urgency / fit. h=high, m=mid, l=low.")
    tier_idx = (("hi", "HIGH", 0), ("mid", "MID", 1), ("lo", "LOW", 2))
    for tier, label, idx in tier_idx:
        tot = sum(counts[r][idx] for r in repos)
        out.append(f"\n--\n{label} urgency ({tot} rows)")
        for r in repos:
            bucket = items.get((r, tier))
            if bucket:
                out.append(f"\n{r}\n" + "".join(bucket).rstrip("\n"))
    return "\n".join(out) + "\n"


def main(argv) -> int:
    p = argparse.ArgumentParser()
    p.add_argument("--registry", required=True)
    p.add_argument("--states", required=True)
    p.add_argument("--sub", required=True)
    p.add_argument("--mode", default="overview")
    p.add_argument("--class", dest="cls", default="all")
    p.add_argument("--no-stale", action="store_true")
    args = p.parse_args(argv)

    states_order, known_states, inflight_states = load_states(args.states)
    entries = load_registry(args.registry)
    id_pat = os.environ.get("BACKLOG_ID_RE") or r"[A-Z]+-[0-9]+"
    id_re = re.compile(rf"^\| *{id_pat} *\|")
    prio_re = re.compile(r"^\| *[A-Z]+-[0-9]+ *\|")

    existing_paths = []
    seen_paths = set()
    for _name, path in entries:
        if path and os.path.isfile(path) and path not in seen_paths:
            seen_paths.add(path)
            existing_paths.append(path)

    stale_map = {}
    pool = None
    futures = {}
    if not args.no_stale and existing_paths:
        pool = ThreadPoolExecutor(max_workers=min(MAX_WORKERS, len(existing_paths)))
        for path in existing_paths:
            futures[path] = pool.submit(behind_count, path)

    try:
        file_lines = {}
        for path in existing_paths:
            if args.sub == "states":
                continue
            try:
                file_lines[path] = read_lines(path)
            except OSError:
                pass  # rendered as unreadable below, never as an empty board
    finally:
        if pool is not None:
            for path, fut in futures.items():
                try:
                    n = fut.result()
                except Exception:
                    n = None
                if n:
                    stale_map[path] = n
            pool.shutdown(wait=True)

    stale_items = []
    chunks = []
    if args.sub == "priority" and args.mode == "matrix":
        chunks.append(render_priority_matrix(entries, prio_re, inflight_states, file_lines))
        for name, path in entries:
            if path in seen_paths:
                cnt = stale_map.get(path)
                if cnt:
                    stale_items.append(f"{name}({cnt} behind)")
    elif args.sub == "priority":
        for name, path in entries:
            if path not in seen_paths:
                chunks.append(f"\n=== {name} ===\n(MISSING: {path})\n")
                continue
            cnt = stale_map.get(path)
            if cnt:
                stale_items.append(f"{name}({cnt} behind)")
            out = f"board: cannot read {path}" if path not in file_lines else render_priority(file_lines[path], prio_re, inflight_states, args.mode, args.cls)
            chunks.append(f"\n=== {name}{stale_marker(cnt)} ===\n{out}\n")
    else:
        states_text = "\n".join(states_order)
        for name, path in entries:
            if path not in seen_paths:
                chunks.append(f"\n=== {name} ===\n(MISSING: {path})\n")
                continue
            cnt = stale_map.get(path)
            if cnt:
                stale_items.append(f"{name}({cnt} behind)")
            if args.sub == "states":
                out = states_text
            elif path not in file_lines:
                out = (f"backlog.sh: no board at {path} (the kit's own board is not in the public tree; "
                       "set BACKLOG_FILE or pass a file)")
            else:
                rows = parse_backlog_rows(file_lines[path], id_re)
                out = render_next(rows) if args.sub == "next" else render_board(rows, states_order, known_states)
            if args.sub == "next":
                chunks.append(f"{name:<14} {out}{stale_marker(cnt)}\n")
            else:
                chunks.append(f"\n=== {name}{stale_marker(cnt)} ===\n{out}\n")

    trailer = stale_trailer(stale_items)
    if trailer:
        chunks.append(trailer)
    sys.stdout.write("".join(chunks))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
