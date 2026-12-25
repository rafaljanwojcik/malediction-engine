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

The agreed measurement (docs/dev/game_metrics.md, "The paired design"):

    python scripts/agent_bridge/eval_pairs.py design auric:vorendal=8 londriel:morrida=7 ... --token-dir T
        --workdir-base W --lessons-dir L [--seeds 9] [--manifest M.json] [--brief-dir D [--repo R]]
        [--used-seeds FILE] [--seed 2001] [--port-base 9900]
    python scripts/agent_bridge/eval_pairs.py analyze mined.json [--manifest M.json] [--json]
    python scripts/agent_bridge/eval_pairs.py stop mined.json [--manifest M.json] [--outcome mean_lead_r2_on]

`design`: N seeds per matchup (`a:b=N`, else `--seeds`), each seed played twice on the same seats and Seekers, the
plan seat swapped (game A: the plan on player1; game B: on player2); every second seed swaps the Seekers' seats.
Seeds: pairing i plays `--seed` (default 2001) + 100 * i + k; a seed of the earlier 72 games (1-6, 101-106, ...,
1101-1106) or in `--used-seeds` (a manifest, mine_games output or a list of numbers) is refused, with the list. The
plan seat gets `--game-plan-seat X --lessons-seat X --lessons-file F`; the control seat no plan and no lessons. It
prints (or writes, `--manifest`) the manifest: per game its id (game_id: the Seekers on their seats, the seed, the plan
seat), the seed, matchup, plan seat, the Seekers' seats, the command and the folders; `--brief-dir` writes one pilot
brief per seat, without `plan` and `lessons` for the control seat. A game replayed after a failure: run its command
again with a new `--workdir` folder and write its id into a file `replay_of` in that folder (mine_games reads it).

`analyze`: per seed pair, plan seat minus control seat (each seat against itself across the two games, averaged); a
lead (mean_lead_r2_on, final_margin, lead_after_r1) is reported as the plan seat's lead per game, the mean of the
pair's two games. The mean, its standard error and a 95% interval, overall and per matchup; the setup measures apart.
A game with no result (no GAME OVER) leaves its whole pair out of every measure; `analyze` lists them. Games are
matched by id: two folders of one id are an error unless exactly one is a declared replay. `stop`: the agreed rule:
no verdict under 60 complete seed pairs; the first look at 120 games (60 pairs) on a 99% interval, the final look at
330 games (165 pairs) on a 95% one; one sentence: the look, the interval and "clear, the plan seat is better", "clear,
the plan seat is worse" or "not clear: continue to 330". Both read mine_games.py's `--json` output.

No `--seat-timeout` is emitted: with one, a pilot's thinking time between calls counts against it, and planning
takes about 25 seconds.
"""

from __future__ import annotations

import argparse
import json
import math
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
    Each row: {index, pairing, matchup, game, seed, p1, p2, plan_seat ("p1"/"p2"), plan_seeker}. `games` must be even, 2 to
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
                    "matchup": f"{a}:{b}",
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


# --- the agreed measurement: design, briefs, paired analysis, stopping -------------------------------------------

SEAT_OF = {"p1": "player1", "p2": "player2"}
PRIMARY = "mean_lead_r2_on"
# the outcomes and the quality measures of play (mine_games scalars), plan seat minus control seat
OUTCOMES = ("mean_lead_r2_on", "final_margin", "win")
# (counts per round: the two games of a pair differ in length, partly by who is winning)
QUALITY = (
    "own_losses_per_round",
    "mastery_given_by_losses_per_round",
    "own_carriers_lost_per_round",
    "own_seeker_defeats",
    "me_relic_claims_per_round",
    "me_husk_reclaims_per_round",
    "me_from_defeats_per_round",
    "opp_relic_claims_per_round",
    "opp_husk_reclaims_per_round",
    "opp_from_defeats_per_round",
    "kill80_taken_share",
    "claim_reachable_claimed_share",
    "risky_ends_50_this_round_per_round",
    "seeker_low_exposed_per_round",
    "overrides_50_per_round",
    "ap_left_with_attack_per_round",
    "unspent_echo_rounds_per_round",
    "echo_at_end",
    "spells_me_per_round",
)
# the setup, scored apart from play
SETUP = (
    "setup_bid_cost",
    "setup_bid_won",
    "corner_value",
    "r1_claims_me",
    "r1_claims_opp",
    "lead_after_r1",
)
# zero-sum measures (one seat's lead is the other's trail): a pair's value is the plan seat's figure per game, the
# mean of its two games, which is half the seat-averaged plan-minus-control difference
ZERO_SUM = ("mean_lead_r2_on", "final_margin", "lead_after_r1")
# the stop rule (agreed): a first look at 120 games (60 seed pairs, 99% interval), the final look at 330 games (165
# seed pairs, 95%); no verdict before the first look
FIRST_LOOK = 60
FINAL_LOOK = 165
SEED_BASE = 2001  # the default first seed of `design`: above every seed the earlier runs used
# the 72 games of the earlier run (12 pairings x 6 seeds: 1-6, 101-106, ..., 1101-1106): never used again
OLD_SEEDS = frozenset(100 * i + k for i in range(12) for k in range(1, 7))


def parse_design_pairing(text: str) -> tuple:
    """'auric:vorendal' -> ('auric', 'vorendal'); 'auric:vorendal=8' -> ('auric', 'vorendal', 8): this matchup's
    seeds (else `--seeds`)."""
    pair, eq, n = str(text).partition("=")
    a, b = parse_pairing(pair)
    if not eq:
        return a, b
    if not n.strip().isdigit() or int(n) < 1:
        raise ValueError(f"seeds per matchup after '=' must be a whole number 1 or more, not {n!r} in {text!r}")
    return a, b, int(n)


def read_used_seeds(path: str) -> set:
    """The seeds a file names: a manifest or mine_games output (its games' `seed`), a JSON list, or plain text (every
    whole number in it)."""
    import re

    text = Path(path).read_text(encoding="utf-8")
    try:
        data = json.loads(text)
    except ValueError:
        return {int(x) for x in re.findall(r"\d+", text)}
    if isinstance(data, dict):
        data = data.get("games") or []
    out = set()
    for x in data if isinstance(data, list) else []:
        v = x.get("seed") if isinstance(x, dict) else x
        if isinstance(v, int) and not isinstance(v, bool):
            out.add(v)
    return out


def design(
    pairings: list,
    seeds: int,
    seed: int = SEED_BASE,
    index_base: int = 0,
    pairing_base: int = 0,
    used: set | frozenset = frozenset(),
) -> list:
    """The agreed measurement's games: `seeds` seeds per matchup (a pairing ('a', 'b', n) has its own n), each seed
    played twice on the same seats and Seekers, the plan on player1 in game A and on player2 in game B; every second
    seed puts the matchup's second Seeker on player1, so seat and Seeker are balanced (with an even count, exactly).
    The plan seat gets the game plan and the lessons; the control seat neither. Seeds: pairing i plays `seed` + 100 *
    i + k. A seed of the earlier run (OLD_SEEDS) or in `used` is refused, with the list."""
    _whole(seeds, "seeds per matchup", 1)
    rows: list = []
    for n, p in enumerate(pairings):
        k = _whole(p[2], "seeds per matchup", 1) if len(p) > 2 else seeds
        rows += plan_games(
            [tuple(p[:2])],
            2 * k,
            seed=seed,
            index_base=index_base + len(rows),
            pairing_base=pairing_base + n,
        )
    again = sorted({r["seed"] for r in rows} & (set(OLD_SEEDS) | set(used)))
    if again:
        raise ValueError(
            f"seeds used before: {', '.join(map(str, again))} (choose another --seed; the earlier run used "
            "1-6, 101-106, ..., 1101-1106)"
        )
    return rows


def game_id(row: dict) -> str:
    """A game's stable id: its Seekers on their seats, its seed and its plan seat ('griza_polinore_s2001_planp1'); the
    folder label without its index, so a replay in another folder keeps it."""
    return f"{row['p1']}_{row['p2']}_s{row['seed']}_plan{row['plan_seat']}"


def manifest(rows: list, lessons_dir: str, brief_dir: str | None = None, **kw) -> dict:
    """The run's manifest: per game its seed, matchup, which seat has the plan, the two Seekers' seats, the exact
    `cli.py` arguments (the plan seat with `--lessons-seat` and the shared lessons file), the port, the token files,
    the game folder and the two briefs. Enough to reproduce the run game by game."""
    games = []
    for r in rows:
        args = serve_args(r, lessons=True, lessons_dir=lessons_dir, **kw)
        plan_seat = SEAT_OF[r["plan_seat"]]
        token = Path(args[args.index("--token-file") + 1])
        g = {
            "index": r["index"],
            "id": game_id(r),
            "label": label(r),
            "matchup": r["matchup"],
            "pairing": r["pairing"],
            "seed": r["seed"],
            "game": "A" if r["plan_seat"] == "p1" else "B",
            "plan_seat": plan_seat,
            "control_seat": "player2" if plan_seat == "player1" else "player1",
            "seekers": {"player1": r["p1"], "player2": r["p2"]},
            "plan_seeker": r["plan_seeker"],
            "port": int(args[args.index("--port") + 1]),
            "token_files": {s: f"{token}_{s}" for s in ("player1", "player2")},
            "workdir": args[args.index("--workdir") + 1],
            "args": args,
            "command": shlex.join(["python", CLI, *args]),
        }
        if brief_dir is not None:
            g["briefs"] = {s: str(Path(brief_dir) / f"{label(r)}_{s}.txt") for s in ("player1", "player2")}
        games.append(g)
    return {
        "design": {
            "unit": "the seed pair: the same seed, seats and Seekers twice, the plan on player1 (A) then player2 (B)",
            "plan_seat": "--game-plan-seat X --lessons-seat X --lessons-file F (the game plan, its round check and "
            "rules, and the lessons)",
            "control_seat": "no game plan, no lessons (the Seeker sheets and every fix, as the plan seat)",
            "primary_outcome": f"{PRIMARY}: the plan seat's mean mastery lead over rounds 2 on, per game (the mean "
            "of the pair's two games)",
            "stop_rule": f"first look at {2 * FIRST_LOOK} games ({FIRST_LOOK} seed pairs, 99% interval), final look "
            f"at {2 * FINAL_LOOK} ({FINAL_LOOK} seed pairs, 95%)",
            "replay": "a game replayed after a failure: run its command again with a new --workdir folder and write "
            "the game's id into a file named replay_of in that folder",
            "lessons_file": str(Path(lessons_dir) / LESSONS_FILE),
            "order_note": ORDER_NOTE,
        },
        "pairings": pairing_lines(rows),
        "games": games,
    }


COMMANDS = ("handbook", "rules", "deck", "orders", "threats", "odds", "combos", "husks", "kill-plan", "reach")
PLAN_LINES = (
    "Your seat has the game plan. Write it when a reply asks:",
    "- `plan setup` and its fields, at your first decision (the setup plan);",
    "- `plan game` and its fields, at your first deploy decision (the game plan);",
    "- `plan help` shows the fields of both.",
    'At each round\'s GAME PLAN CHECK, make the first step of your next act `"plan keep"`, or '
    '`"plan amend <field>: <text>"` to change one field. Example: `act "plan keep" "pass the bid"`.',
    "`lessons` shows the notes from earlier games of this matchup.",
)


def _name(key: str) -> str:
    return key[:1].upper() + key[1:]


def brief_text(game: dict, seat: str, repo: str = ".") -> str:
    """One pilot's brief: the planeval run's wording, its command list without `plan` and `lessons` for a seat that
    has neither, and the plan commands for the seat that has them."""
    other = "player2" if seat == "player1" else "player1"
    plan = seat == game["plan_seat"]
    token = Path(game["token_files"][seat]).as_posix()
    cmds = [*COMMANDS, *(("plan", "lessons") if plan else ()), "summary"]
    cmd_list = ", ".join(f"`{c}`" for c in cmds)
    lines = [
        "You are the pilot of one seat in a headless game of Malediction (a skirmish card game; first to 40 Mastery "
        f"at the end of a round, strictly ahead, wins). You play {seat} with the seeker {_name(game['seekers'][seat])} "
        f"against another agent playing {_name(game['seekers'][other])} on the other seat. The game is hosted and "
        "waits at your first decision. Play it to the end, to win.",
        "",
        "How you play: one shell command per step, through this CLI (Bash tool, exactly this prefix):",
        "",
        f"  cd '{Path(repo).as_posix()}' && python {CLI} --port {game['port']} --token-file '{token}' <command>",
        "",
        'Commands: `wait` (shows the current decision, or waits for your next one), `act "<answer>" '
        '["<answer>" ...]` (answers decisions; an answer is an option number or the text forms the prompt '
        f"describes), `state` (`state full` shows the whole current decision), {cmd_list}. Each has `--help`. A "
        "command the host refuses as an unknown function is not part of your seat's game: go on without it. Give "
        "every Bash call a timeout of at least 300000 ms; the other seat is an agent that thinks between its moves, "
        'so a `wait` can return "still waiting": call `wait` again, as often as needed, and never give up on it.',
        "",
    ]
    if plan:
        lines += [*PLAN_LINES, ""]
    lines += [
        "First step: run `handbook` once and read it fully (it is the playing briefing plus your Seeker's deck guide; "
        "about 30 KB). Then `state full` and play. Play exactly as the handbook and the replies tell a player to, "
        "including anything a reply asks of you at the start of the game or once it is over; you are standing in for "
        "a real user's AI opponent, so play at your best and keep going until the game reports its end. Do not "
        "concede. Do not stop early; if a command errors, read the error, check `state` and continue.",
        "",
        "Hard rules:",
        "- Use ONLY that CLI with that port and token file. Do not read or edit any file in the repo (no source code, "
        "no docs, no game folder), do not run git, do not run any other script or game tool, do not start or stop "
        "the server (do NOT run `stop`). The CLI's own replies are your only source of information about the game.",
        "- Do not write files.",
        "",
        "When the game is over (and anything the game-over reply asked for is done), run `summary` once and then "
        "reply with a report under 300 words:",
        "1. Result: winner, final mastery both sides, the round it ended and how (mastery, relic dominance, "
        "deck-out).",
        "2. Number of `act` calls you made (approximate is fine) and number of refused answers.",
        "3. Five lines on how the game went: what won or lost it, which of your Seeker's cards, skills and legacy you "
        "used and which you never used and why.",
        "4. What in the briefing or the replies was unclear, missing or misleading for playing this seeker well (be "
        "specific; this is the most useful part). Also list anything in a reply that looked like a fault (a wrong "
        "label, a number that contradicts the event log).",
        "5. Anything this brief got wrong.",
    ]
    return "\n".join(lines) + "\n"


def write_briefs(man: dict, brief_dir: str, repo: str = ".") -> list:
    """Each game's two briefs, `<brief_dir>/<label>_<seat>.txt`; returns the paths written."""
    d = Path(brief_dir)
    d.mkdir(parents=True, exist_ok=True)
    out = []
    for g in man["games"]:
        for s in ("player1", "player2"):
            p = d / f"{g['label']}_{s}.txt"
            p.write_text(brief_text(g, s, repo), encoding="utf-8", newline="\n")
            out.append(p)
    return out


# --- the paired analysis -----------------------------------------------------------------------------------------

# two-sided t quantiles, df 1-30 (95%: 0.975; 99%: 0.995); beyond, a series in 1/df around the normal's quantile
T975 = (12.706, 4.303, 3.182, 2.776, 2.571, 2.447, 2.365, 2.306, 2.262, 2.228, 2.201, 2.179, 2.160, 2.145, 2.131)
T975 += (2.120, 2.110, 2.101, 2.093, 2.086, 2.080, 2.074, 2.069, 2.064, 2.060, 2.056, 2.052, 2.048, 2.045, 2.042)
T995 = (63.657, 9.925, 5.841, 4.604, 4.032, 3.707, 3.499, 3.355, 3.250, 3.169, 3.106, 3.055, 3.012, 2.977, 2.947)
T995 += (2.921, 2.898, 2.878, 2.861, 2.845, 2.831, 2.819, 2.807, 2.797, 2.787, 2.779, 2.771, 2.763, 2.756, 2.750)
Z = {0.95: (1.959964, T975), 0.99: (2.575829, T995)}


def t_quantile(df: int, level: float = 0.95) -> float:
    """The two-sided `level` (0.95 or 0.99) quantile of t with `df` degrees of freedom."""
    if df < 1:
        raise ValueError("an interval needs two seed pairs or more")
    z, table = Z[level]
    if df <= len(table):
        return table[df - 1]
    return z + (z**3 + z) / (4 * df) + (5 * z**5 + 16 * z**3 + 3 * z) / (96 * df**2)


def t975(df: int) -> float:
    return t_quantile(df, 0.95)


def _seats(g: dict) -> tuple:
    """(player1's Seeker, player2's Seeker) of a mined seat record (its own Seeker and the enemy's)."""
    me, other = str(g.get("seeker")), str(g.get("enemy"))
    return (me, other) if g.get("seat") == "player1" else (other, me)


def analysis_rows(mined: list, man: dict | None = None) -> list:
    """One row per (game, seat) from mine_games' games: {id, pair, label, matchup, seed, seat, plan, finished,
    values (its scalars)}. A game is matched by its id (game_id: the Seekers on their seats, the seed, the plan seat),
    never by a sorted Seeker pair: with the manifest, through its folder label, else its folder's `replay_of` (a replay
    names the id it replaces), else its seed, seats and plan seat; without the manifest, from the seat's recorded
    switch (`game_plan`), the seed and the Seekers. `finished`: the record has a result (a GAME OVER); a manifest game
    with no mined row is a row of its own (`missing`, unfinished, no seat, label "<id> (not mined)"). Two folders of
    one id: the one with `replay_of` replaces the other; without exactly one such, a ValueError naming both. A seat
    whose plan switch is unknown is left out."""
    games = (man or {}).get("games", [])
    by_label = {g["label"]: g for g in games}
    by_id = {(g.get("id") or game_id(_row_of(g))): g for g in games}
    out = []
    for g in mined:
        seat = g.get("seat")
        folder = Path(str(g.get("game") or "").rsplit("/", 1)[0]).name
        replay = str(g.get("replay_of") or "").strip() or None
        key = None
        if g.get("game_plan") is not None:
            p1, p2 = _seats(g)
            plan_seat = seat if g["game_plan"] else ("player2" if seat == "player1" else "player1")
            key = {"p1": p1, "p2": p2, "seed": g.get("seed"), "plan_seat": "p1" if plan_seat == "player1" else "p2"}
        m = by_label.get(folder)
        if m is None and replay is not None and games:
            m = by_id.get(replay)
            if m is None:
                raise ValueError(f"{folder}: replay_of names {replay!r}, which is not a game of the manifest")
        if m is None and games and key is not None:
            m = by_id.get(game_id(key))
        if m is not None:
            gid = m.get("id") or game_id(_row_of(m))
            row = {"id": gid, "matchup": m["matchup"], "seed": m["seed"], "plan": seat == m["plan_seat"]}
        elif games or key is None:
            continue  # not a game of the manifest, or a seat whose plan switch is unknown
        else:
            # the matchup named in seat order sorted (a label for the per-matchup lines only; the pairing is the id)
            row = {
                "id": replay or game_id(key),
                "matchup": ":".join(sorted((key["p1"], key["p2"]))),
                "seed": g.get("seed"),
                "plan": bool(g["game_plan"]),
            }
        row.update(
            {
                "pair": row["id"].rsplit("_plan", 1)[0],
                "label": folder,
                "replay": replay is not None,
                "finished": bool((g.get("through") or {}).get("result")),
                "seat": seat,
                "values": g.get("scalars") or {},
            }
        )
        out.append(row)
    out = _one_folder_per_game(out)
    # fix round 2 (verify #8): a game of the manifest with no mined row at all is left out by its id, as an unfinished
    # game is (its pair is in no measure)
    seen = {r["id"] for r in out}
    for m in games:
        gid = m.get("id") or game_id(_row_of(m))
        if gid not in seen:
            out.append(
                {
                    "id": gid,
                    "matchup": m["matchup"],
                    "seed": m["seed"],
                    "plan": None,
                    "pair": gid.rsplit("_plan", 1)[0],
                    "label": f"{gid} (not mined)",
                    "replay": False,
                    "finished": False,
                    "missing": True,
                    "seat": None,
                    "values": {},
                }
            )
    return out


def _row_of(m: dict) -> dict:
    """A manifest game's plan row (an older manifest without `id`)."""
    return {
        "index": m.get("index", 0),
        "p1": m["seekers"]["player1"],
        "p2": m["seekers"]["player2"],
        "seed": m["seed"],
        "plan_seat": "p1" if m["plan_seat"] == "player1" else "p2",
    }


def _one_folder_per_game(rows: list) -> list:
    """Each game id read from one folder: a replay (`replay_of`) replaces the game it names; two folders of one id
    otherwise are an error that names both."""
    folders: dict = {}
    for r in rows:
        folders.setdefault(r["id"], {}).setdefault(r["label"], r["replay"])
    keep = {}
    for gid, fs in folders.items():
        if len(fs) == 1:
            keep[gid] = next(iter(fs))
            continue
        replays = [f for f, rp in fs.items() if rp]
        if len(replays) != 1:
            raise ValueError(
                f"game {gid} is in {len(fs)} folders: {', '.join(sorted(fs))}; a replay names the game it replaces in "
                "a file replay_of in its folder (exactly one replay per game)"
            )
        keep[gid] = replays[0]
    return [r for r in rows if keep[r["id"]] == r["label"]]


def _cell(r: dict) -> tuple:
    """A row's seed pair: (matchup, seed, pair id); a hand-made row without an id is its (matchup, seed)."""
    return (r["matchup"], r["seed"] or 0, r.get("pair") or "")


def left_out(rows: list) -> dict:
    """The games without a result (no GAME OVER) and their seed pairs: left out of every paired measure."""
    games = sorted({str(r.get("label") or r.get("id") or "") for r in rows if r.get("finished") is False})
    pairs = sorted({_cell(r) for r in rows if r.get("finished") is False})
    return {"games": games, "pairs": [f"{mu} seed {sd}" for mu, sd, _p in pairs]}


def seed_pairs(rows: list, measures) -> list:
    """Per seed pair (its two games): for each seat seen in both games, its value with the plan minus its value as
    control (the same seat, Seeker and seed), averaged over the seats; for a zero-sum measure (ZERO_SUM) half that,
    the plan seat's figure per game. A seat or a value missing in one game is left out; a pair with a game that has
    no result (unfinished) is left out whole. Each: {matchup, seed, diffs: {measure: d}}."""
    cell: dict = {}
    bad = {_cell(r) for r in rows if r.get("finished") is False}
    for r in rows:
        if _cell(r) in bad:
            continue
        side = cell.setdefault(_cell(r), {}).setdefault(r["seat"], {})
        k = "plan" if r["plan"] else "ctrl"
        if k in side:
            raise ValueError(f"seed pair {r['matchup']} seed {r['seed']}: two games give {r['seat']} as {k}")
        side[k] = r["values"]
    out = []
    for (mu, sd, _pid), seats in sorted(cell.items()):
        diffs = {}
        for k in measures:
            ds = []
            for v in seats.values():
                a, b = (v.get("plan") or {}).get(k), (v.get("ctrl") or {}).get(k)
                if isinstance(a, int | float) and isinstance(b, int | float):
                    ds.append(a - b)
            if ds:
                d = sum(ds) / len(ds)
                diffs[k] = d / 2 if k in ZERO_SUM else d
        if diffs:
            out.append({"matchup": mu, "seed": sd, "diffs": diffs})
    return out


def summarize(ds: list, level: float = 0.95) -> dict:
    """The mean difference over seed pairs, its standard error and its `level` interval (t, n - 1 df); with one pair
    the mean alone."""
    n = len(ds)
    if not n:
        return {"n": 0, "mean": None, "se": None, "lo": None, "hi": None}
    mean = sum(ds) / n
    if n < 2:
        return {"n": 1, "mean": mean, "se": None, "lo": None, "hi": None}
    sd = math.sqrt(sum((d - mean) ** 2 for d in ds) / (n - 1))
    se = sd / math.sqrt(n)
    h = t_quantile(n - 1, level) * se
    return {"n": n, "mean": mean, "se": se, "lo": mean - h, "hi": mean + h}


def paired_analysis(rows: list) -> dict:
    """Plan seat minus control seat over seed pairs: the outcomes and quality measures overall and per matchup, and
    the setup measures apart; `left_out`: the unfinished games and their pairs (in no measure)."""

    def block(measures) -> dict:
        pairs = seed_pairs(rows, measures)
        res = {"overall": {k: summarize([p["diffs"][k] for p in pairs if k in p["diffs"]]) for k in measures}}
        res["by_matchup"] = {
            mu: {
                k: summarize([p["diffs"][k] for p in pairs if p["matchup"] == mu and k in p["diffs"]]) for k in measures
            }
            for mu in sorted({p["matchup"] for p in pairs})
        }
        res["seed_pairs"] = len(pairs)
        return res

    return {"play": block((*OUTCOMES, *QUALITY)), "setup": block(SETUP), "left_out": left_out(rows)}


def stop_check(rows: list, outcome: str = PRIMARY) -> tuple:
    """(clear, line) by the agreed rule: no verdict under FIRST_LOOK complete seed pairs; from FIRST_LOOK pairs (120
    games) the first look on a 99% interval; from FINAL_LOOK pairs (330 games) the final look on a 95% interval. The
    line names the look, the interval and the verdict."""
    ds = [p["diffs"][outcome] for p in seed_pairs(rows, (outcome,)) if outcome in p["diffs"]]
    n = len(ds)
    word = "pair" if n == 1 else "pairs"
    if n < FIRST_LOOK:
        return False, (
            f"{outcome}: no verdict: {n} complete seed {word} of {FIRST_LOOK} for the first look ({FIRST_LOOK - n} "
            f"more; the first look is at {2 * FIRST_LOOK} games, the final one at {2 * FINAL_LOOK})"
        )
    final = n >= FINAL_LOOK
    level = 0.95 if final else 0.99
    s = summarize(ds, level)
    look = (
        f"final look ({n} seed pairs, {2 * n} games)"
        if final
        else f"first look ({n} seed pairs, {2 * n} games; the final look is at {FINAL_LOOK} pairs)"
    )
    if n == FIRST_LOOK:
        look = f"first look ({n} seed pairs, {2 * n} games)"
    if s["lo"] > 0:
        clear, verdict = True, "clear, the plan seat is better"
    elif s["hi"] < 0:
        clear, verdict = True, "clear, the plan seat is worse"
    else:
        clear = False
        verdict = "not clear at the final look: no difference shown" if final else "not clear: continue to 330"
    line = (
        f"{outcome}, {look}: {s['mean']:+.2f} per game (SE {s['se']:.2f}, {round(level * 100)}% interval "
        f"[{s['lo']:+.2f}, {s['hi']:+.2f}], {n} complete seed pairs): {verdict}"
    )
    return clear, line


def _fmt(s: dict) -> str:
    if s["mean"] is None:
        return "n/a"
    if s["se"] is None:
        return f"{s['mean']:+.2f} (1 pair)"
    return f"{s['mean']:+.2f} (SE {s['se']:.2f}, 95% [{s['lo']:+.2f}, {s['hi']:+.2f}], n {s['n']})"


SCALE_NOTE = (
    f"{', '.join(ZERO_SUM)}: the plan seat's lead per game (the mean of the pair's two games); the rest: the plan "
    "seat minus the control seat"
)


def analysis_text(res: dict) -> str:
    lines = [SCALE_NOTE]
    lo = res.get("left_out") or {"games": [], "pairs": []}
    if lo["games"]:
        ng, npairs = len(lo["games"]), len(lo["pairs"])
        lines.append(
            f"Left out (no GAME OVER): {ng} game{'s' if ng != 1 else ''} and {'their' if ng != 1 else 'its'} pair"
            f"{'s' if npairs != 1 else ''} ({npairs} seed pair{'s' if npairs != 1 else ''}): {', '.join(lo['games'])}"
            f"; pairs: {', '.join(lo['pairs'])}"
        )
    else:
        lines.append("Left out (no GAME OVER): none")
    for part, title in (("play", "Play: plan seat minus control seat"), ("setup", "Setup, scored apart")):
        b = res[part]
        lines.append(f"{title} ({b['seed_pairs']} seed pairs)")
        for k, s in b["overall"].items():
            lines.append(f"  {k}: {_fmt(s)}")
        for mu, row in b["by_matchup"].items():
            lines.append(f"  {mu}:")
            for k, s in row.items():
                lines.append(f"    {k}: {_fmt(s)}")
    return "\n".join(lines)


def _load_rows(mined_path: str, manifest_path: str | None) -> list:
    mined = json.loads(Path(mined_path).read_text(encoding="utf-8"))
    games = mined["games"] if isinstance(mined, dict) else mined
    man = json.loads(Path(manifest_path).read_text(encoding="utf-8")) if manifest_path else None
    return analysis_rows(games, man)


def _run_measurement(args) -> int:
    """`design`, `analyze` and `stop`."""
    if args.cmd == "design":
        if args.lessons_dir is None:
            raise ValueError("--lessons-dir is required: the plan seat reads and writes the run's lessons file")
        rows = design(
            [parse_design_pairing(t) for t in args.pairings],
            args.seeds,
            seed=SEED_BASE if args.seed is None else args.seed,
            index_base=args.index_base,
            pairing_base=args.pairing_base,
            used=read_used_seeds(args.used_seeds) if args.used_seeds else frozenset(),
        )
        man = manifest(
            rows,
            args.lessons_dir,
            brief_dir=args.brief_dir,
            token_dir=args.token_dir,
            workdir_base=args.workdir_base,
            port_base=args.port_base,
        )
        if args.brief_dir is not None:
            write_briefs(man, args.brief_dir, args.repo)
        text = json.dumps(man, indent=1)
        if args.manifest:
            Path(args.manifest).write_text(text + "\n", encoding="utf-8", newline="\n")
            print("\n".join([*man["pairings"], "NOTE: " + ORDER_NOTE]))
            for g in man["games"]:
                print(f"#{g['index']:03d} {g['label']} plan on {g['plan_seat']}\n    {g['command']}")
        else:
            print(text)
    elif args.cmd == "analyze":
        res = paired_analysis(_load_rows(args.mined, args.manifest))
        print(json.dumps(res, indent=1) if args.json else analysis_text(res))
    else:
        rows = _load_rows(args.mined, args.manifest)
        lo = left_out(rows)
        if lo["games"]:
            print(
                f"left out (no GAME OVER): {len(lo['games'])} game(s), {len(lo['pairs'])} seed pair(s): "
                + ", ".join(lo["games"])
            )
        _ex, line = stop_check(rows, args.outcome)
        print(line)
    return 0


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
    dz = sub.add_parser("design", help="the agreed measurement: N seeds per matchup, each played twice, plan swapped")
    dz.add_argument("pairings", nargs="+")
    dz.add_argument("--seeds", type=int, default=9, help="seeds per matchup (default 9; each seed is two games)")
    dz.add_argument("--manifest", default=None, help="write the manifest JSON here (default: print it)")
    dz.add_argument("--brief-dir", default=None, help="write the two pilot briefs of each game in this folder")
    dz.add_argument("--repo", default=".", help="the repo folder the briefs' CLI line changes to (default .)")
    dz.add_argument(
        "--used-seeds",
        default=None,
        help="a file of seeds played before (a manifest, mine_games output or a list): none of them is used again",
    )
    for q in (p, r, m):
        q.add_argument("--games", type=int, default=4, help="games per pairing (even; default 4)")
    for q in (p, r, m, a, dz):
        if q is dz:
            q.add_argument("--seed", type=int, default=None, help=f"the first seed (default {SEED_BASE})")
        else:
            q.add_argument("--seed", type=int, default=1, help="the first seed (default 1)")
        q.add_argument(
            "--port-base", type=int, default=PORT_BASE, help=f"game i serves on this port + i (default {PORT_BASE})"
        )
        q.add_argument("--token-dir", default=None, help="required: one token file per game in this folder")
        q.add_argument("--workdir-base", default=None, help="required: one game folder per game in this folder")
        q.add_argument("--lessons-dir", default=None, help=f"the run's shared {LESSONS_FILE} in this folder")
        q.add_argument("--index-base", type=int, default=0, help="the first game's index (games planned so far)")
        q.add_argument("--pairing-base", type=int, default=0, help="the first pairing's number (pairings so far)")
    for q in (p, r, m, a):
        q.add_argument("--lessons", action="store_true", help="the lessons on the seat with the game plan")
        q.add_argument("--json", action="store_true", help="the header and the rows as JSON, each with its arguments")
    for name, hlp in (("analyze", "the paired analysis"), ("stop", "the stop rule's verdict at 120 or 330 games")):
        q = sub.add_parser(name, help=hlp)
        q.add_argument("mined", help="mine_games.py --json output of the games so far")
        q.add_argument("--manifest", default=None, help="the run's manifest (design --manifest)")
        if name == "analyze":
            q.add_argument("--json", action="store_true", help="the result as JSON")
        else:
            q.add_argument("--outcome", default=PRIMARY, help=f"the main outcome (default {PRIMARY})")
    args = ap.parse_args(argv)
    sys.stdout.reconfigure(encoding="utf-8")
    try:
        if args.cmd in ("design", "analyze", "stop"):
            return _run_measurement(args)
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
    except (ValueError, OSError) as e:
        print(f"error: {e}", file=sys.stderr)
        return 2
    print(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
