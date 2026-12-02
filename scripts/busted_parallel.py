"""Run the busted suite split across several processes.

    python scripts/busted_parallel.py              # plain pass, one shard per core
    python scripts/busted_parallel.py --shuffle    # shuffled pass (random shards, shuffled inside)
    python scripts/busted_parallel.py --jobs 2 spec/bot_spec.lua spec/effects

The spec files are dealt into shards and each shard is one `busted` process, so
tests still share a process with other files (which is what the shuffled pass is
for). Specs that write files or shell out all go into shard 0, so they never
race each other. The plain pass balances shards by the timings of the last run
(scripts/cache/busted_timings.json), or by file size when there are none.

Exit code 0 only when every shard reports 0 failures and 0 errors.
"""

from __future__ import annotations

import argparse
import json
import os
import random
import re
import shutil
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TIMINGS = ROOT / "scripts" / "cache" / "busted_timings.json"
SUMMARY = re.compile(r"(\d+) successes? / (\d+) failures? / (\d+) errors? / (\d+) pending")
ANSI = re.compile(r"\x1b\[[0-9;]*m")
BUSTED = shutil.which("busted") or "busted"
MAX_ARGS_CHARS = 6500
SIDE_EFFECTS = re.compile(rb'io\.popen|os\.execute|os\.tmpname|io\.open\([^)\n]*"[wa]b?"')


def find_specs(paths: list[str]) -> list[Path]:
    found: list[Path] = []
    for raw in paths:
        p = (ROOT / raw).resolve()
        if p.is_dir():
            found.extend(sorted(p.rglob("*_spec.lua")))
        elif p.is_file():
            found.append(p)
        else:
            sys.exit(f"no such spec path: {raw}")
    return sorted(set(found))


def rel(p: Path) -> str:
    return p.relative_to(ROOT).as_posix()


def deal(specs: list[Path], jobs: int, shuffle: bool, seed: int) -> list[list[Path]]:
    """Shard 0 takes every spec with side effects; the rest go to the lightest shard."""
    timings: dict[str, float] = {}
    if TIMINGS.is_file():
        try:
            timings = json.loads(TIMINGS.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            timings = {}
    sizes = {p: p.stat().st_size for p in specs}
    known = [timings[rel(p)] / sizes[p] for p in specs if rel(p) in timings and sizes[p]]
    per_byte = sum(known) / len(known) if known else 1.0

    def weight(p: Path) -> float:
        return timings.get(rel(p), sizes[p] * per_byte)

    shards: list[list[Path]] = [[] for _ in range(jobs)]
    load = [0.0] * jobs
    pinned = [p for p in specs if SIDE_EFFECTS.search(p.read_bytes())]
    for p in pinned:
        shards[0].append(p)
        load[0] += weight(p)
    rest = [p for p in specs if p not in set(pinned)]
    if shuffle:
        random.Random(seed).shuffle(rest)
    else:
        rest.sort(key=weight, reverse=True)
    for p in rest:
        i = load.index(min(load))
        shards[i].append(p)
        load[i] += weight(p)
    if not shuffle:
        shards = [sorted(s) for s in shards]
    return [s for s in shards if s]


def chunks(files: list[Path]) -> list[list[Path]]:
    """busted is a .bat on Windows, and cmd refuses a command line over 8191 characters."""
    out: list[list[Path]] = [[]]
    used = 0
    for f in files:
        cost = len(rel(f)) + 3
        if out[-1] and used + cost > MAX_ARGS_CHARS:
            out.append([])
            used = 0
        out[-1].append(f)
        used += cost
    return out


def run_shard(index: int, files: list[Path], extra: list[str], log_dir: Path) -> dict:
    """One shard is one busted process (or a few in a row, when its file list is too long for one)."""
    log = log_dir / f"shard_{index}.txt"
    started = time.time()
    code = 0
    counts: list[int] | None = [0, 0, 0, 0]
    with log.open("wb") as out:
        for part in chunks(files):
            cmd = [BUSTED, *extra, *[rel(f) for f in part]]
            before = out.tell()
            code = subprocess.call(cmd, cwd=ROOT, stdin=subprocess.DEVNULL, stdout=out, stderr=out) or code
            out.flush()
            with log.open("rb") as fh:
                fh.seek(before)
                found = SUMMARY.findall(ANSI.sub("", fh.read().decode("utf-8", errors="replace")))
            if not found or counts is None:
                counts = None
            else:
                counts = [a + int(b) for a, b in zip(counts, found[-1], strict=True)]
    text = ANSI.sub("", log.read_text(encoding="utf-8", errors="replace"))
    return {"index": index, "code": code, "counts": counts, "seconds": time.time() - started, "log": log, "text": text}


def record_timings(specs: list[Path], jobs: int) -> None:
    """Time each spec file on its own (jobs at a time) and save the result."""

    def one(p: Path) -> tuple[str, float]:
        started = time.time()
        subprocess.call(
            [BUSTED, rel(p)],
            cwd=ROOT,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        return rel(p), round(time.time() - started, 2)

    with ThreadPoolExecutor(max_workers=jobs) as pool:
        timings = dict(pool.map(one, specs))
    TIMINGS.parent.mkdir(parents=True, exist_ok=True)
    TIMINGS.write_text(json.dumps(timings, indent=0, sort_keys=True), encoding="utf-8")
    print(f"timed {len(timings)} spec files, total {sum(timings.values()):.0f} s -> {rel(TIMINGS)}")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("paths", nargs="*", default=["spec"], help="spec files or folders (default: spec)")
    ap.add_argument("--jobs", type=int, default=os.cpu_count() or 2)
    ap.add_argument("--shuffle", action="store_true", help="random shards, and busted --shuffle inside each")
    ap.add_argument("--seed", type=int, default=None, help="seed of a shuffled pass (printed, so it can be replayed)")
    ap.add_argument("--record-timings", action="store_true", help="time every spec file alone, save, and exit")
    args = ap.parse_args()

    specs = find_specs(args.paths)
    if not specs:
        sys.exit("no spec files found")
    jobs = max(1, min(args.jobs, len(specs)))
    if args.record_timings:
        record_timings(specs, jobs)
        return 0

    seed = args.seed if args.seed is not None else random.randrange(1, 2**31)
    extra = ["--shuffle", f"--seed={seed}"] if args.shuffle else []
    shards = deal(specs, jobs, args.shuffle, seed)
    log_dir = Path(tempfile.mkdtemp(prefix="busted_parallel_"))
    mode = f"shuffled, seed {seed}" if args.shuffle else "plain"
    print(f"{len(specs)} spec files in {len(shards)} shards ({mode}); logs in {log_dir}", flush=True)

    started = time.time()
    with ThreadPoolExecutor(max_workers=len(shards)) as pool:
        results = list(pool.map(lambda pair: run_shard(pair[0], pair[1], extra, log_dir), enumerate(shards)))

    total = [0, 0, 0, 0]
    bad = False
    for r in results:
        if r["counts"] is None:
            bad = True
            print(f"shard {r['index']}: NO SUMMARY (exit {r['code']}, {r['seconds']:.0f} s), see {r['log']}")
            print(r["text"][-2000:])
            continue
        total = [a + b for a, b in zip(total, r["counts"], strict=True)]
        s, f, e, p = r["counts"]
        print(f"shard {r['index']}: {s} successes / {f} failures / {e} errors / {p} pending : {r['seconds']:.0f} s")
        if f or e or r["code"] != 0:
            bad = True
            tail = re.split(r"\n(?=Failure|Error)", r["text"], maxsplit=1)
            print(tail[1][:6000] if len(tail) > 1 else r["text"][-3000:])
            print(f"(full log: {r['log']})")
    s, f, e, p = total
    wall = time.time() - started
    print(f"TOTAL {s} successes / {f} failures / {e} errors / {p} pending : {wall:.0f} s wall")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
