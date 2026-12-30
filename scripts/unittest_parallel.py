"""Run the connector's unittest suite (scripts/agent_bridge/tests) split across several processes.

    python scripts/unittest_parallel.py                 # every test, one worker process per core
    python scripts/unittest_parallel.py --jobs 2
    python scripts/unittest_parallel.py test_r12 test_console.TestConsole   # only these modules or classes
    python scripts/unittest_parallel.py --shard 2/4     # CI: the second quarter of the suite (see test_shards.py)
    python scripts/unittest_parallel.py --fast          # skip the slow classes (the seeded console games)
    python scripts/unittest_parallel.py --slow          # only those

The unit of work is one test class: a class's setUpClass (often a whole seeded console game) runs once, in one
process, exactly as under `python -m unittest discover`. The classes are dealt to the workers heaviest first, by the
per-class timings of the last run (scripts/cache/unittest_timings.json, written after every run), else by the
committed scripts/test_timings.json, else by the size of the test file.

Each worker is one `python` process that runs its classes one after another with the same result object, from the
repo root, with the tests folder on sys.path (as discover puts it). The runner checks that the workers ran every
test the discovery found.

Exit code 0 only when every worker ran its tests with 0 failures, 0 errors and 0 unexpected successes.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TESTS = ROOT / "scripts" / "agent_bridge" / "tests"
PATTERN = "test_*.py"
TIMINGS = ROOT / "scripts" / "cache" / "unittest_timings.json"
SLOW_S = 20.0  # --fast / --slow: a class recorded at this many seconds or more is slow
RESULT = re.compile(r"^WORKER-RESULT (\{.*\})$", re.M)

sys.path.insert(0, str(Path(__file__).resolve().parent))
import test_shards  # noqa: E402

# ------------------------------------------------------------------------------------------------ discovery


def discover() -> dict[str, list[str]]:
    """{unit: [test ids]}, a unit being 'module.Class' (or 'module' when the module does not import)."""
    sys.path.insert(0, str(TESTS))
    suite = unittest.defaultTestLoader.discover(str(TESTS), pattern=PATTERN, top_level_dir=str(TESTS))
    units: dict[str, list[str]] = {}

    def walk(s) -> None:
        for t in s:
            if isinstance(t, unittest.TestSuite):
                walk(t)
                continue
            tid = t.id()
            # a module that failed to import is its own unit: running it reports the error
            failed = tid.startswith("unittest.loader._FailedTest.")
            unit = tid.rsplit(".", 1)[1 if failed else 0]
            ids = units.setdefault(unit, [])
            if tid not in ids:
                ids.append(tid)

    walk(suite)
    return units


def module_of(unit: str) -> str:
    return unit.split(".", 1)[0]


def weigher(units: dict[str, list[str]], timings: dict[str, float]):
    """A unit's weight: its recorded time, else its share of its file's size at the average seconds per byte."""
    per_module: dict[str, int] = {}
    for u in units:
        per_module[module_of(u)] = per_module.get(module_of(u), 0) + 1

    def size(u: str) -> float:
        p = TESTS / f"{module_of(u)}.py"
        return (p.stat().st_size if p.is_file() else 1000) / per_module[module_of(u)]

    known = [timings[u] / size(u) for u in units if u in timings and size(u)]
    per_byte = sum(known) / len(known) if known else 0.001

    def weight(u: str) -> float:
        return timings.get(u, size(u) * per_byte)

    return weight


def deal(units: list[str], weight, jobs: int) -> list[list[str]]:
    shards: list[list[str]] = [[] for _ in range(jobs)]
    load = [0.0] * jobs
    for u in sorted(units, key=lambda u: (-weight(u), u)):
        i = load.index(min(load))
        shards[i].append(u)
        load[i] += weight(u)
    return [s for s in shards if s]


def load_json(path: Path) -> dict[str, float]:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        return {str(k): float(v) for k, v in data.items()}
    except (OSError, ValueError, AttributeError):
        return {}


# ------------------------------------------------------------------------------------------------ one worker


class _SeenResult(unittest.TextTestResult):
    """A TextTestResult that keeps the id of every test it starts (the runner checks them against the discovery)."""

    def startTest(self, test):  # noqa: N802 (unittest's name)
        self.seen_ids = getattr(self, "seen_ids", set())
        self.seen_ids.add(test.id())
        super().startTest(test)


def worker(units: list[str]) -> int:
    """Run the given classes in this process, one after another; print each class's time and a result line."""
    os.chdir(ROOT)
    sys.path.insert(0, str(TESTS))
    runner = unittest.TextTestRunner(stream=sys.stdout, verbosity=2, resultclass=_SeenResult)
    result = runner._makeResult()
    result.startTestRun()
    times: dict[str, float] = {}
    for unit in units:
        started = time.time()
        try:
            suite = unittest.defaultTestLoader.loadTestsFromName(unit)
        except Exception as e:  # noqa: BLE001 (an import error is a test error, reported like discover does)
            suite = unittest.TestSuite([unittest.loader._make_failed_import_test(unit, unittest.TestSuite)])
            print(f"cannot load {unit}: {e!r}", flush=True)
        # each class as its own top-level run, so its tearDownClass runs (and is timed) before the next class starts
        result._testRunEntered = False
        suite.run(result)
        # the class is torn down: forget it, or the next class's first test would tear it down a second time
        result._previousTestClass = None
        times[unit] = round(time.time() - started, 2)
        sys.stdout.flush()
    result.stopTestRun()
    result.printErrors()
    summary = {
        "ran": result.testsRun,
        "ids": sorted(getattr(result, "seen_ids", set())),
        "failures": len(result.failures),
        "errors": len(result.errors),
        "skipped": len(result.skipped),
        "expected_failures": len(result.expectedFailures),
        "unexpected_successes": len(result.unexpectedSuccesses),
        "times": times,
    }
    print("WORKER-RESULT " + json.dumps(summary), flush=True)
    return 0


# ------------------------------------------------------------------------------------------------ the runner


def run_worker(index: int, units: list[str], log_dir: Path) -> dict:
    log = log_dir / f"worker_{index}.txt"
    started = time.time()
    # The class names go through a file: on Windows a command line holds 32,767 characters at most, and one
    # worker's share of the names can pass that (CreateProcess then fails with WinError 206).
    names = log_dir / f"worker_{index}_units.txt"
    names.write_text("\n".join(units), encoding="utf-8")
    with log.open("wb") as out:
        code = subprocess.call(
            [sys.executable, "-u", str(Path(__file__).resolve()), "--worker", f"@{names}"],
            cwd=ROOT,
            env={**os.environ, "PYTHONIOENCODING": "utf-8"},
            stdin=subprocess.DEVNULL,
            stdout=out,
            stderr=subprocess.STDOUT,
        )
    text = log.read_text(encoding="utf-8", errors="replace")
    found = RESULT.findall(text)
    summary = json.loads(found[-1]) if found else None
    return {
        "index": index,
        "code": code,
        "summary": summary,
        "seconds": time.time() - started,
        "log": log,
        "text": text,
    }


def failure_blocks(text: str) -> str:
    """The FAIL:/ERROR: blocks printErrors writes at the end of a worker's log."""
    m = re.search(r"^={20,}\n(?:FAIL|ERROR|UNEXPECTED SUCCESS):", text, re.M)
    end = text.rfind("WORKER-RESULT ")
    return text[m.start() : end] if m else text[-3000:]


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("names", nargs="*", help="test modules or module.Class names (default: the whole suite)")
    ap.add_argument("--jobs", type=int, default=os.cpu_count() or 2)
    ap.add_argument("--shard", default=None, help="i/N: run only slice i of N (CI; the same split in every job)")
    speed = ap.add_mutually_exclusive_group()
    speed.add_argument("--fast", action="store_true", help=f"only the classes recorded under {SLOW_S:.0f} s")
    speed.add_argument("--slow", action="store_true", help="only the slow classes (the seeded console games)")
    ap.add_argument("--list", action="store_true", help="print the units (and the shard split) and exit")
    ap.add_argument("--save-ci-timings", action="store_true", help="copy the local timings into test_timings.json")
    ap.add_argument("--worker", action="store_true", help=argparse.SUPPRESS)
    args = ap.parse_args()

    if args.worker:
        names = []
        for name in args.names:
            if name.startswith("@"):
                names.extend(Path(name[1:]).read_text(encoding="utf-8").split())
            else:
                names.append(name)
        return worker(names)

    local = load_json(TIMINGS)
    if args.save_ci_timings:
        if not local:
            sys.exit(f"no local timings yet ({TIMINGS.relative_to(ROOT).as_posix()}): run the suite first")
        test_shards.save_ci_timings("unittest", local)
        return 0

    units = discover()
    if args.names:
        wanted = set(args.names)
        units = {u: ids for u, ids in units.items() if u in wanted or module_of(u) in wanted}
        if not units:
            sys.exit(f"no test classes match {sorted(wanted)}")
    if args.fast or args.slow:
        # by the recorded class times; a class never timed counts as fast
        known = local or test_shards.ci_timings("unittest")
        units = {u: ids for u, ids in units.items() if (known.get(u, 0.0) >= SLOW_S) == bool(args.slow)}

    if args.shard:
        index, count = test_shards.parse_shard(args.shard)
        ci = test_shards.ci_timings("unittest")
        picked = test_shards.pick_slice(list(units), weigher(units, ci), index, count)
        units = {u: units[u] for u in picked}

    if not units:
        print("no test classes to run")
        return 0
    weight = weigher(units, local or test_shards.ci_timings("unittest"))
    jobs = max(1, min(args.jobs, len(units)))
    shards = deal(list(units), weight, jobs)
    expected = sorted({t for ids in units.values() for t in ids})
    where = f" (shard {args.shard})" if args.shard else ""

    if args.list:
        for i, s in enumerate(shards):
            print(f"worker {i}: {sum(weight(u) for u in s):.0f} s estimated")
            for u in s:
                print(f"  {u}  {weight(u):.1f} s, {len(units[u])} tests")
        return 0

    log_dir = Path(tempfile.mkdtemp(prefix="unittest_parallel_"))
    print(f"{len(expected)} tests in {len(units)} classes{where}, {len(shards)} workers; logs in {log_dir}", flush=True)
    started = time.time()
    with ThreadPoolExecutor(max_workers=len(shards)) as pool:
        results = list(pool.map(lambda pair: run_worker(pair[0], pair[1], log_dir), enumerate(shards)))

    bad = False
    ran_ids: set[str] = set()
    totals = dict(ran=0, failures=0, errors=0, skipped=0, unexpected_successes=0)
    new_times: dict[str, float] = {}
    for r in results:
        s = r["summary"]
        if s is None:
            bad = True
            print(f"worker {r['index']}: NO RESULT (exit {r['code']}, {r['seconds']:.0f} s), see {r['log']}")
            print(r["text"][-3000:])
            continue
        for k in totals:
            totals[k] += s[k]
        ran_ids.update(s["ids"])
        new_times.update(s["times"])
        print(
            f"worker {r['index']}: {s['ran']} tests, {s['failures']} failures, {s['errors']} errors, "
            f"{s['skipped']} skipped : {r['seconds']:.0f} s"
        )
        if s["failures"] or s["errors"] or s["unexpected_successes"] or r["code"] != 0:
            bad = True
            print(failure_blocks(r["text"])[:8000])
            print(f"(full log: {r['log']})")

    missing = [t for t in expected if t not in ran_ids]
    if missing and not bad:
        bad = True
        print(f"{len(missing)} discovered tests did not run, for example: {missing[:5]}")

    if new_times:
        merged = {**local, **new_times}
        TIMINGS.parent.mkdir(parents=True, exist_ok=True)
        TIMINGS.write_text(json.dumps(merged, indent=0, sort_keys=True), encoding="utf-8")

    wall = time.time() - started
    print(
        f"TOTAL {totals['ran']} tests, {totals['failures']} failures, {totals['errors']} errors, "
        f"{totals['skipped']} skipped{where} : {wall:.0f} s wall ({'FAILED' if bad else 'OK'})"
    )
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
