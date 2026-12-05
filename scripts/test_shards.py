"""Split a test suite into slices for parallel CI jobs (used by busted_parallel.py and unittest_parallel.py).

Every CI job computes the same split from the same inputs: the list of test units, the committed timings in
scripts/test_timings.json (units missing from it are weighed by the caller's fallback) and, for a shuffled pass, a
seed every job shares (the workflow passes the run id). So the slices cover every unit exactly once, with no job
talking to another.

The committed timings only balance the slices; stale numbers cost speed, never coverage. Refresh them with
`--save-ci-timings` on either runner after the local timings are fresh.
"""

from __future__ import annotations

import json
import random
from collections.abc import Callable
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CI_TIMINGS = ROOT / "scripts" / "test_timings.json"


def parse_shard(text: str) -> tuple[int, int]:
    """'2/4' -> (1, 4): the slice index from 0, and the slice count."""
    try:
        i, n = (int(x) for x in text.split("/"))
    except ValueError:
        raise SystemExit(f"--shard wants i/N (for example 2/4), got {text!r}") from None
    if not 1 <= i <= n:
        raise SystemExit(f"--shard {text}: i must be between 1 and N")
    return i - 1, n


def ci_timings(suite: str) -> dict[str, float]:
    try:
        data = json.loads(CI_TIMINGS.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    got = data.get(suite)
    return {str(k): float(v) for k, v in got.items()} if isinstance(got, dict) else {}


def save_ci_timings(suite: str, timings: dict[str, float]) -> None:
    try:
        data = json.loads(CI_TIMINGS.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        data = {}
    data[suite] = {k: round(v, 1) for k, v in sorted(timings.items())}
    CI_TIMINGS.write_text(json.dumps(data, indent=1, sort_keys=True) + "\n", encoding="utf-8", newline="\n")
    print(f"saved {len(timings)} {suite} timings to {CI_TIMINGS.relative_to(ROOT).as_posix()}")


def pick_slice(
    units: list[str], weight: Callable[[str], float], index: int, count: int, seed: int | None = None
) -> list[str]:
    """The units of slice `index` of `count`, each onto the lightest slice so far: heaviest first (seed None), or, for
    a shuffled pass, the heavy units first and the rest in an order shuffled by the seed (which units share a job
    changes from run to run, and the slices stay balanced)."""
    order = sorted(set(units), key=lambda u: (-weight(u), u))
    if seed is not None:
        heavy_from = sum(weight(u) for u in order) / count / 8
        heavy = [u for u in order if weight(u) >= heavy_from]
        light = [u for u in order if weight(u) < heavy_from]
        random.Random(seed).shuffle(light)
        order = heavy + light
    slices: list[list[str]] = [[] for _ in range(count)]
    load = [0.0] * count
    for u in order:
        i = load.index(min(load))
        slices[i].append(u)
        load[i] += weight(u)
    return sorted(slices[index])
