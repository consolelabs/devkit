"""Write a synthetic corpus for timing the lens: bench_corpus.py <dir> <sessions> <run logs> [noise MB].

Each transcript carries one multi-MB `tool_result`; the optional last argument adds ONE transcript of
that many MB, 95 percent of it `tool_result` text. Fixed seed, no real data. Point `KIT_LEDGER_DIR` at
`<dir>/log` and `STATS_SESSIONS_DIR` at `<dir>/sessions`, then time any `stats` command."""

import json
import random
import sys
from pathlib import Path

ROOT, SESSIONS, LOGS = Path(sys.argv[1]), int(sys.argv[2]), int(sys.argv[3])
NOISE_MB = int(sys.argv[4]) if len(sys.argv) > 4 else 0
r = random.Random(1)
CODE = 'def f(x):\n    return "value" + x  # some line of a file\n'


def ts(n):
    return f"2026-0{1 + n // 1_000_000 % 9}-{1 + n // 86400 % 28:02d}T{n // 3600 % 24:02d}:{n // 60 % 60:02d}:{n % 60:02d}.000Z"


def transcript(path, turns, noise_bytes):
    n = r.randrange(5_000_000)
    with path.open("w", encoding="utf-8") as fh:
        for i in range(turns):
            fh.write(json.dumps({"type": "assistant", "uuid": str(n + i), "timestamp": ts(n + 2 * i), "message": {
                "usage": {"input_tokens": 9, "output_tokens": i, "cache_read_input_tokens": 500,
                          "cache_creation_input_tokens": 50},
                "stop_reason": r.choice(["tool_use", "end_turn"]),
                "content": [{"type": "text", "text": "words " * 60}, {"type": "tool_use", "input": {"c": "ls"}}]}}) + "\n")
            size = noise_bytes // turns
            fh.write(json.dumps({"type": "user", "uuid": str(n - i), "timestamp": ts(n + 2 * i + 1), "message": {
                "role": "user", "content": [{"type": "tool_result", "is_error": i % 17 == 0,
                                             "content": (CODE * (size // len(CODE) + 1))[:size]}]}}) + "\n")


for i in range(SESSIONS):
    d = ROOT / f"sessions/proj-{i % 20}"
    d.mkdir(parents=True, exist_ok=True)
    transcript(d / f"s{i:05d}.jsonl", 40, r.choice([200_000, 800_000, 3_000_000]))
if NOISE_MB:
    transcript(ROOT / "sessions/proj-0/noise.jsonl", 400, NOISE_MB * 950_000)
(ROOT / "log/runs").mkdir(parents=True, exist_ok=True)
for i in range(LOGS):
    lines = [f"{ts(i)} | START | lane=full classified={r.choice(['full', 'lite'])} type=feat repo=demo"]
    for g in ("spec", "build", "review", "ship"):
        lines += [f"{ts(i + 1)} | OUTCOME | {g} | start | at={i}",
                  f"{ts(i + 2)} | GATE | {g} | {r.choice(['ran', 'ran', 'skipped', 'override'])} | findings=2 note",
                  f"{ts(i + 3)} | OUTCOME | {g} | end | at={i + 9} caught={r.choice(['true', 'false'])} dur_s=9",
                  f"{ts(i + 3)} | TOKENS | in=1 out=2 cache_read=3 cache_create=4"]
    (ROOT / f"log/runs/run-{i:05d}.log").write_text("\n".join(lines) + "\n")
