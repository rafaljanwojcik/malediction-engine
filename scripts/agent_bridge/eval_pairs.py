"""Agent bridge: the launch plan of a plan-against-no-plan evaluation (two-agent games in which one seat has the game
plan, optionally with the lessons, and the other has not). It prints the plan; it starts no game and reads nothing
from the network.

    python scripts/agent_bridge/eval_pairs.py pairs griza:polinore auric:vorendal --games 12 --token-dir T --workdir-base W
    python scripts/agent_bridge/eval_pairs.py ring <the 12 Seekers in ring order> --games 12 --token-dir T --workdir-base W
    python scripts/agent_bridge/eval_pairs.py mirrors --games 10 [--order <the 12 Seekers>] --token-dir T --workdir-base W
    python scripts/agent_bridge/eval_pairs.py all <the 12 Seekers in ring order> [--ring-games 12] [--mirror-games 10]
        --token-dir T --workdir-base W
        common: [--seed 1] [--lessons [--lessons-dir DIR]] [--port-base 9900] [--index-base 0] [--pairing-base 0]
                [--json]

Each pairing plays its games in pairs on one seed: the two games of a pair have the same seed and the same seats and
differ only in which seat has the game plan (player1 in the first, player2 in the second), so they can be compared
seed by seed. Every second pair swaps the seats (a no-op in a mirror). Any even number of games works; the plan's
header says, per pairing, who holds the plan from which seat how often (with 10: "a: p1 x3, p2 x2; b: p1 x2, p2 x3";
with a multiple of 4 each Seeker holds it from each seat equally). Seeds: pair k of pairing i plays seed
`seed + 100 * i + k`, so pairings never share a seed (at most 200 games a pairing).

The ring pairs each Seeker with the next in the order given (the last with the first); `mirrors` gives the 12
mirrors; `all` gives the ring, then the mirrors, numbered on. Two separate invocations that belong to one run take
`--index-base` (games so far) and `--pairing-base` (pairings so far), so ports, folders and seeds do not collide.

Each game gets its own port (`--port-base` + index; default 9900), token file (`--token-dir`) and game folder
(`--workdir-base`); the last two are required. `--lessons` gives the lessons to the seat with the game plan, all
games sharing ONE lessons file, `<lessons-dir>/lessons.json` (`--lessons-dir` required; the file is locked on every read and write; notes are
kept per pairing). With lessons carried over, the order of the games matters: the games are listed in a fixed order
(pairing by pairing, the two games of a pair together), and a note reaches only the games started after the game that
wrote it ended. Start them in the listed order.

No `--seat-timeout` is emitted: with one, a pilot's thinking time between calls counts against it, and planning
takes about 25 seconds.
"""

from __future__ import annotations

import argparse
import json
import shlex
import sys
from pathlib import Path

# the twelve Seekers (session.SEEKERS; a test keeps the two the same)
SEEKERS = (
    "auric",
    "griza",
    "ingor",
    "jonru",
    "liena",
    "londriel",
    "morrida",
    "nartak",
    "polinore",
    "sigrith",
    "thundersteps",
    "vorendal",
)
CLI = "scripts/agent_bridge/cli.py"
PORT_BASE = 9900
# ports another tool owns: the single-seat bridge's default, the TTS mod's, the connector's
RESERVED_PORTS = (8765, 8766, 9800)
SEED_STRIDE = 100  # pairing i's seeds start at seed + 100 * i
LESSONS_FILE = "lessons.json"


def parse_pairing(text: str) -> tuple[str, str]:
    """'griza:polinore' (or 'griza-polinore', 'griza,polinore') -> ('griza', 'polinore'); ValueError otherwise."""
    for sep in (":", ",", "-"):
        if sep in text:
            a, _, b = text.partition(sep)
            a, b = a.strip().lower(), b.strip().lower()
            break
    else:
        raise ValueError(f"a pairing is two Seekers joined by ':' (griza:polinore), not {text!r}")
    for k in (a, b):
        if k not in SEEKERS:
            raise ValueError(f"unknown Seeker {k!r} in {text!r}; choose from {', '.join(SEEKERS)}")
    return a, b


def check_order(order: list | tuple) -> list:
    """The twelve Seekers, each once, in the order given (lower case); ValueError otherwise."""
    got = [str(k).strip().lower() for k in order]
    unknown = [k for k in got if k not in SEEKERS]
    if unknown:
        raise ValueError(f"unknown Seeker {unknown[0]!r}; choose from {', '.join(SEEKERS)}")
    twice = sorted({k for k in got if got.count(k) > 1})
    if twice:
        raise ValueError(f"each Seeker once: {', '.join(twice)} given more than once")
    missing = [k for k in SEEKERS if k not in got]
    if missing:
        raise ValueError(f"the order needs all 12 Seekers; missing: {', '.join(missing)}")
    return got


def ring(order: list | tuple) -> list:
    """Each Seeker paired with the next in the order (the last with the first): 12 pairings."""
    o = check_order(order)
    return [(o[i], o[(i + 1) % len(o)]) for i in range(len(o))]


def mirrors(order: list | tuple | None = None) -> list:
    """The 12 mirrors (a Seeker against itself), in the order given (default: SEEKERS)."""
    o = check_order(order) if order is not None else list(SEEKERS)
    return [(k, k) for k in o]


def _whole(v, name: str, low: int = 0) -> int:
    if not isinstance(v, int) or isinstance(v, bool) or v < low:
        raise ValueError(f"{name} must be a whole number {low} or more, not {v}")
    return v


def plan_games(pairings: list, games: int, seed: int = 1, index_base: int = 0, pairing_base: int = 0) -> list:
    """The games of the evaluation in their fixed order, numbered from `index_base`. Per pairing (numbered from
    `pairing_base`): games in pairs on one seed (pair k of pairing i: seed + 100 * i + k); the first game of a pair
    gives the plan to player1, the second to player2; every second pair puts the pairing's second Seeker on player1.
    Each row: {index, pairing, game, seed, p1, p2, plan_seat ("p1"/"p2"), plan_seeker}. `games` must be even, 2 to
    200."""
    if not isinstance(games, int) or isinstance(games, bool) or games < 2 or games % 2 or games > 2 * SEED_STRIDE:
        raise ValueError(
            f"games per pairing must be even, 2 to {2 * SEED_STRIDE} (each pair swaps the plan on one seed), not {games}"
        )
    _whole(seed, "the first seed")
    _whole(index_base, "--index-base")
    _whole(pairing_base, "--pairing-base")
    rows = []
    for n, (a, b) in enumerate(pairings):
        pi = pairing_base + n
        for g in range(games):
            pair = g // 2
            p1, p2 = (b, a) if pair % 2 == 1 else (a, b)
            plan_seat = "p1" if g % 2 == 0 else "p2"
            rows.append(
                {
                    "index": index_base + len(rows),
                    "pairing": pi,
                    "game": g,
                    "seed": seed + SEED_STRIDE * pi + pair,
                    "p1": p1,
                    "p2": p2,
                    "plan_seat": plan_seat,
                    "plan_seeker": p1 if plan_seat == "p1" else p2,
                }
            )
    return rows


def label(row: dict) -> str:
    """A game's folder / file name: '003_griza_polinore_s2_planp2'."""
    return f"{row['index']:03d}_{row['p1']}_{row['p2']}_s{row['seed']}_plan{row['plan_seat']}"


def serve_args(
    row: dict,
    token_dir: str | None = None,
    workdir_base: str | None = None,
    lessons: bool = False,
    port_base: int = PORT_BASE,
    lessons_dir: str | None = None,
) -> list:
    """The exact argument list of `cli.py` for one game (the global options, then `serve`)."""
    missing = [n for n, v in (("--token-dir", token_dir), ("--workdir-base", workdir_base)) if v is None]
    if missing:
        raise ValueError(
            f"{' and '.join(missing)} {'is' if len(missing) == 1 else 'are'} required: each game needs its own token "
            "file and game folder (--token-dir DIR --workdir-base DIR)"
        )
    port = _whole(port_base, "--port-base", 1) + row["index"]
    if port in RESERVED_PORTS or port > 65535:
        raise ValueError(
            f"game {row['index']} would serve on port {port}: choose a --port-base whose games avoid "
            f"{', '.join(map(str, RESERVED_PORTS))} and stay below 65536"
        )
    out = ["--port", str(port), "--token-file", str(Path(token_dir) / f"token_{label(row)}")]
    out += ["serve", "--two-seats", "--p1-seeker", row["p1"], "--p2-seeker", row["p2"], "--seed", str(row["seed"])]
    out += ["--game-plan-seat", row["plan_seat"]]
    if lessons:
        if lessons_dir is None:
            raise ValueError(
                f"--lessons needs --lessons-dir DIR: the run's games share {LESSONS_FILE} there (never the connector's "
                "own lessons file)"
            )
        out += ["--lessons-seat", row["plan_seat"], "--lessons-file", str(Path(lessons_dir) / LESSONS_FILE)]
    out += ["--workdir", str(Path(workdir_base) / label(row))]
    return out


def balance(rows: list) -> dict:
    """Per Seeker: games, games with the plan, and games with the plan per seat (what the alternation balances)."""
    out: dict = {}
    for r in rows:
        for seat in ("p1", "p2"):
            k = r[seat]
            b = out.setdefault(k, {"seats": 0, "plan": 0, "plan_p1": 0, "plan_p2": 0})
            b["seats"] += 1
            if r["plan_seat"] == seat:
                b["plan"] += 1
                b["plan_" + seat] += 1
    return out


def pairing_lines(rows: list) -> list:
    """The header: one line per pairing with its games, seeds and who holds the plan from which seat how often."""
    out = []
    for pi in sorted({r["pairing"] for r in rows}):
        sub = [r for r in rows if r["pairing"] == pi]
        a, b = sub[0]["p1"], sub[0]["p2"]
        who = []
        for k in dict.fromkeys((a, b)):
            n1 = sum(1 for r in sub if r["plan_seeker"] == k and r["plan_seat"] == "p1")
            n2 = sum(1 for r in sub if r["plan_seeker"] == k and r["plan_seat"] == "p2")
            who.append(f"{k}: p1 x{n1}, p2 x{n2}")
        seeds = sorted({r["seed"] for r in sub})
        out.append(
            f"pairing {pi}: {a} vs {b}, {len(sub)} games, seeds {seeds[0]}-{seeds[-1]}; the plan held by "
            + "; ".join(who)
        )
    return out


ORDER_NOTE = (
    "the lessons are carried over in one shared file: start the games in the order listed (a note reaches only the "
    "games started after the game that wrote it ended)"
)


def launch_plan(rows: list, as_json: bool = False, **kw) -> str:
    """The printed plan: the header (per pairing, the plan's balance), then one line per game in the fixed order
    (index, seed, the Seekers, which seat has the plan, the command); or the same as JSON."""
    games = [dict(r, label=label(r), args=serve_args(r, **kw)) for r in rows]
    head = pairing_lines(rows)
    note = ORDER_NOTE if kw.get("lessons") else None
    if as_json:
        return json.dumps({"pairings": head, "order_note": note, "games": games}, indent=1)
    lines = list(head)
    if note:
        lines.append("NOTE: " + note)
    for r in games:
        cmd = shlex.join(["python", CLI, *r["args"]])
        lines.append(
            f"#{r['index']:03d} seed {r['seed']}: player1 {r['p1']} vs player2 {r['p2']}, game plan on "
            f"{r['plan_seat']} ({r['plan_seeker']}){' with lessons' if kw.get('lessons') else ''}\n    {cmd}"
        )
    return "\n".join(lines)


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("pairs", help="the pairings named, e.g. griza:polinore auric:vorendal")
    p.add_argument("pairings", nargs="+")
    r = sub.add_parser("ring", help="the 12 Seekers in ring order: each against the next, the last against the first")
    r.add_argument("order", nargs="+")
    m = sub.add_parser("mirrors", help="the 12 mirrors")
    m.add_argument("--order", nargs="+", default=None)
    a = sub.add_parser("all", help="the ring over the order given, then the 12 mirrors, numbered on")
    a.add_argument("order", nargs="+")
    a.add_argument("--ring-games", type=int, default=12, help="games per ring pairing (even; default 12)")
    a.add_argument("--mirror-games", type=int, default=10, help="games per mirror (even; default 10)")
    for q in (p, r, m):
        q.add_argument("--games", type=int, default=4, help="games per pairing (even; default 4)")
    for q in (p, r, m, a):
        q.add_argument("--seed", type=int, default=1, help="the first seed (default 1)")
        q.add_argument("--lessons", action="store_true", help="the lessons on the seat with the game plan")
        q.add_argument(
            "--port-base", type=int, default=PORT_BASE, help=f"game i serves on this port + i (default {PORT_BASE})"
        )
        q.add_argument("--token-dir", default=None, help="required: one token file per game in this folder")
        q.add_argument("--workdir-base", default=None, help="required: one game folder per game in this folder")
        q.add_argument("--lessons-dir", default=None, help=f"with --lessons: the shared {LESSONS_FILE} in this folder")
        q.add_argument("--index-base", type=int, default=0, help="the first game's index (games planned so far)")
        q.add_argument("--pairing-base", type=int, default=0, help="the first pairing's number (pairings so far)")
        q.add_argument("--json", action="store_true", help="the header and the rows as JSON, each with its arguments")
    args = ap.parse_args(argv)
    try:
        base = dict(seed=args.seed, index_base=args.index_base, pairing_base=args.pairing_base)
        if args.cmd == "all":
            rows = plan_games(ring(args.order), args.ring_games, **base)
            rows += plan_games(
                mirrors(args.order),
                args.mirror_games,
                seed=args.seed,
                index_base=args.index_base + len(rows),
                pairing_base=args.pairing_base + 12,
            )
        else:
            if args.cmd == "pairs":
                pairings = [parse_pairing(t) for t in args.pairings]
            elif args.cmd == "ring":
                pairings = ring(args.order)
            else:
                pairings = mirrors(args.order)
            rows = plan_games(pairings, args.games, **base)
        text = launch_plan(
            rows,
            as_json=args.json,
            lessons=args.lessons,
            port_base=args.port_base,
            token_dir=args.token_dir,
            workdir_base=args.workdir_base,
            lessons_dir=args.lessons_dir,
        )
    except ValueError as e:
        print(f"error: {e}", file=sys.stderr)
        return 2
    sys.stdout.reconfigure(encoding="utf-8")
    print(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
