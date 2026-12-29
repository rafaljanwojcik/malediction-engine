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
        --workdir-base W --notes-file N [--arm plan|notes] [--against control|notes] [--seeds 9] [--manifest M.json]
        [--brief-dir D [--repo R]] [--used-seeds FILE ...] [--seed 4001] [--port-base 9900] [--pilot-model NAME]
    python scripts/agent_bridge/eval_pairs.py analyze mined.json [--manifest M.json ...] [--json]
    python scripts/agent_bridge/eval_pairs.py stop mined.json [--manifest M.json ...] [--outcome mean_lead_r2_on]

S302: the arm pairings: `--arm plan` (default; plan + notes against control), `--arm notes` (notes against
control), `--arm plan --against notes` (plan + notes against notes). `--notes-file` is required: the store is
checked (cli.notes_store_facts), copied read-only into the run folder (`--workdir-base`, notes_<sha16>.json), its
sha256 and live-note count go into the manifest and every game is pointed at the copy; `analyze` refuses a treated
seat whose record names another hash. Each design call with `--manifest` is written into `designs.json` in the run
folder: a later call there continues its game indexes, ports and pairings (and never reuses its seeds) unless
`--index-base` / `--pairing-base` say otherwise (a clash is refused). The default first seed is 4001: the 72 games'
seeds and the whole 2001-3599 block (the 120 games the notes were mined from, and their unused second design) are
refused. `analyze` and `stop` take several manifests and report per arm pairing.

`design`: N seeds per matchup (`a:b=N`, else `--seeds`), each seed played twice on the same seats and Seekers, the
plan seat swapped (game A: the plan on player1; game B: on player2); every second seed swaps the Seekers' seats.
Seeds: pairing i plays `--seed` (default 4001) + 100 * i + k; a seed of the earlier runs (OLD_SEEDS) or in
`--used-seeds` (manifests, mine_games output or lists of numbers) is refused, with the list. The
plan seat gets `--game-plan-seat X --lessons-seat X --lessons-file F`; the control seat no plan and no lessons. It
prints (or writes, `--manifest`) the manifest: per game its id (game_id: the Seekers on their seats, the seed, the plan
seat), the seed, matchup, plan seat, the Seekers' seats, the command and the folders; `--brief-dir` writes one pilot
brief per seat, without `plan` and `lessons` for the control seat. A game replayed after a failure: run its command
again with a new `--workdir` folder and write its id into a file `replay_of` in that folder (mine_games reads it).

`analyze`: per arm pairing and seed pair, treated seat minus the other seat (each seat against itself across the two games, averaged); a
lead (mean_lead_r2_on, final_margin, lead_after_r1) is reported as the plan seat's lead per game, the mean of the
pair's two games. The mean, its standard error and a 95% interval, overall and per matchup; the setup measures apart.
A game with no result (no GAME OVER) leaves its whole pair out of every measure; `analyze` lists them. Games are
matched by id: two folders of one id are an error unless exactly one is a declared replay. `stop` (S302, the outcome
stage's rule), per arm pairing: no verdict under 20 complete seed pairs; the look at 40 games (20 pairs) on a 99%
interval stops when it is clear or when the treated seat's mean is not above zero (futility); the final look at 80
games (40 pairs) on a 95% one. The 24-game mechanism check has no stop rule. Both read mine_games.py's `--json`
output.

S406: a manifest `design` writes starts with a `run` block: `created` (UTC), `code` (git commit and dirty, and
`tree_hash`: one sha256 over the code files, TREE_GLOBS, CRLF read as LF), `content` (the sha256 of each file a seat
can be given, CONTENT_FILES, and the run's frozen notes store and deck file), `pilot_model` (`--pilot-model`) and the
games' options keys; each game carries `options` and `options_key` (option_switches: the switches that define its arm,
the same for both games of a seed pair). eval_index.py indexes every run's games by them; a manifest without the
block is read as before.

No `--seat-timeout` is emitted: with one, a pilot's thinking time between calls counts against it, and planning
takes about 25 seconds.
"""

from __future__ import annotations

import argparse
import collections
import json
import math
import re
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


def plan_games(
    pairings: list, games: int, seed: int = 1, index_base: int = 0, pairing_base: int = 0, stride: int = SEED_STRIDE
) -> list:
    """The games of the evaluation in their fixed order, numbered from `index_base`. Per pairing (numbered from
    `pairing_base`): games in pairs on one seed (pair k of pairing i: seed + 100 * i + k); the first game of a pair
    gives the plan to player1, the second to player2; every second pair puts the pairing's second Seeker on player1.
    Each row: {index, pairing, matchup, game, seed, p1, p2, plan_seat ("p1"/"p2"), plan_seeker}. `games` must be even, 2 to
    200. S323: `stride` (default 100) is the seed step between pairings (`design --seed-stride 1`: one seed per
    pairing, consecutive); a pairing then has at most 2 * stride games, so no two pairings share a seed."""
    _whole(stride, "--seed-stride", 1)
    if not isinstance(games, int) or isinstance(games, bool) or games < 2 or games % 2 or games > 2 * stride:
        raise ValueError(
            f"games per pairing must be even, 2 to {2 * stride} (each pair swaps the plan on one seed; seeds step "
            f"{stride} between pairings), not {games}"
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
                    "seed": seed + stride * pi + pair,
                    "p1": p1,
                    "p2": p2,
                    "plan_seat": plan_seat,
                    "plan_seeker": p1 if plan_seat == "p1" else p2,
                }
            )
    return rows


# S298: what the treated seat gets: the game plan + notes, or the notes alone (no plan steps). S321: "full": the
# notes (the merged store), the Seeker's combo sheet and the lookups (`threats`, `combos`), no setup plan, no game plan
# (2026-12-26) the community arms: today's player default on both seats (the tuned deck guide; no plan, no notes, no
# lookups) and the community advice stacked on the treated seat, general (HANDBOOK_COMMUNITY.md) or also the Seeker's
# community section (DECKS_COMMUNITY.md); against "released", here the release's default seat. S302:
# "community_deck" (label csd): community_seeker, and the treated seat plays its Seeker's first community deck list
# (community_decks.json) with that list's advice
# Step 12: "community_plan" (label cpr): the community content inside the treated seat's plan, lookups and notes
# (--community-mode plan, with the game plan, the lessons and the frozen notes store, the lookups and the tuned guide)
# S393: "community_plan_deck" (label cpd): exactly the community_plan seat, and it plays its Seeker's first community
# deck list with that list's advice (the community_deck arm's --deck-seat / --deck-list: the handbook's YOUR DECK LIST
# block with its LIST ADVICE)
# S407 (owner's decision 2026-12-29): "mstats_plan_deck" (label mpd): exactly the community_plan_deck seat, with the
# Malediction Stats content set (`serve --content-set mstats`: the *_MSTATS.* files, each falling back to its community
# file while missing; core.content_path): the Strategist (Malediction Stats) style as the cpd seat is the Strategist
# (Male Lab) one. Its list: the Seeker's first Malediction Stats list (community_decks.json), as cpd's
COMMUNITY_ARMS = (
    "community_general",
    "community_seeker",
    "community_deck",
    "community_plan",
    "community_plan_deck",
    "mstats_plan_deck",
)
# the community arms whose treated seat is shown the notes (--notes-file required); the others take none
COMMUNITY_NOTES_ARMS = ("community_plan", "community_plan_deck", "mstats_plan_deck")
# S407: each arm's content set where it is not the default "community" (`serve --content-set`)
CONTENT_SET_OF = {"mstats_plan_deck": "mstats"}
CONTENT_SET_FLAG = "--content-set"
# each community arm's --community-mode
COMMUNITY_MODE_OF = {
    "community_general": "general",
    "community_seeker": "seeker",
    "community_deck": "seeker",
    "community_plan": "plan",
    "community_plan_deck": "plan",
    "mstats_plan_deck": "plan",
}
# S393: the deck alone: the treated seat is the released seat of the community arms (no community advice, no plan, no
# notes, no lookups; the tuned guide) playing a deck list in place of its box deck, without the list's advice:
# "deck_only" (label dko) its Seeker's first list of community_decks.json, "ranked_deck" (label rdk) its first list
# of ranked_decks.json (--deck-file)
DECK_ONLY_ARMS = ("deck_only", "ranked_deck")
# the arms whose treated seat plays a deck list in place of its box deck
DECK_ARMS = ("community_deck", "community_plan_deck", "mstats_plan_deck", *DECK_ONLY_ARMS)
ARMS = ("plan", "notes", "full", "tuned", *COMMUNITY_ARMS, *DECK_ONLY_ARMS)
# the arms played against the released seat, and the ones whose treated seat is shown no notes (--notes-file refused)
RELEASED_ARMS = ("tuned", *COMMUNITY_ARMS, *DECK_ONLY_ARMS)
NO_NOTES_ARMS = (*(a for a in COMMUNITY_ARMS if a not in COMMUNITY_NOTES_ARMS), *DECK_ONLY_ARMS)
# S302 (M13): what the other seat gets: nothing (the control, the default) or the notes (plan + notes against notes).
# S321: "bare": no notes, no plan, no combo sheet, no lookups (`threats` and `combos` refused); "sheets": the combo
# sheet and the lookups, no notes, no plan. Every seat keeps the board facts and every fault fix.
# S323: "released": no notes, no plan, no combo sheet, no lookups, the released deck guide (the release's seat)
AGAINST = ("control", "notes", "bare", "sheets", "released")
# the arm pairings the tools can design and analyze: (treated arm, other seat's arm) -> its name
ARM_PAIRINGS = {
    ("plan", "control"): "plan_vs_control",
    ("notes", "control"): "notes_vs_control",
    ("plan", "notes"): "plan_vs_notes",
    ("full", "bare"): "full_vs_bare",
    ("full", "sheets"): "full_vs_sheets",
    # S323: the tuned deck guide and the measured lessons against the released seat
    ("tuned", "released"): "tuned_vs_released",
    ("community_general", "released"): "community_general_vs_released",
    ("community_seeker", "released"): "community_seeker_vs_released",
    ("community_deck", "released"): "community_deck_vs_released",
    ("community_plan", "released"): "community_plan_vs_released",
    ("community_plan_deck", "released"): "community_plan_deck_vs_released",
    ("mstats_plan_deck", "released"): "mstats_plan_deck_vs_released",
    ("deck_only", "released"): "deck_only_vs_released",
    ("ranked_deck", "released"): "ranked_deck_vs_released",
}
# the id's word for each arm pairing ("pvn": plan + notes against notes)
ARM_WORDS = {
    "plan_vs_control": "plan",
    "notes_vs_control": "notes",
    "plan_vs_notes": "pvn",
    "full_vs_bare": "fvb",
    "full_vs_sheets": "fvs",
    "tuned_vs_released": "tvr",
    "community_general_vs_released": "cgr",
    "community_seeker_vs_released": "csr",
    "community_deck_vs_released": "csd",
    "community_plan_vs_released": "cpr",
    "community_plan_deck_vs_released": "cpd",
    "mstats_plan_deck_vs_released": "mpd",
    "deck_only_vs_released": "dko",
    "ranked_deck_vs_released": "rdk",
}
WORD_PAIRING = {w: ap for ap, w in ARM_WORDS.items()}
COMMUNITY_PAIRINGS = tuple(ARM_PAIRINGS[(a, "released")] for a in COMMUNITY_ARMS)
# S393: every arm pairing against the released seat
RELEASED_PAIRINGS = tuple(ARM_PAIRINGS[(a, "released")] for a in RELEASED_ARMS)
# each arm pairing's (treated arm, other seat's arm)
PAIRING_ARMS = {ap: arms for arms, ap in ARM_PAIRINGS.items()}
# S321: the per-seat lookups switch the full / bare / sheets arms need from cli.py (`serve --two-seats --lookups-seat
# p1|p2|both|none`): a seat it names gets the combo sheet, the lookups (as AGENT_BRIDGE_LOOKUPS=1) and the `threats` /
# `combos` commands; a seat it does not name gets none of them. Not in cli.py yet (see merge8.md).
LOOKUPS_SEAT_FLAG = "--lookups-seat"
# S323: the per-seat tuned deck guide switch (`serve --two-seats --guide-seat p1|p2|both|none`)
GUIDE_SEAT_FLAG = "--guide-seat"
# (2026-12-26) the host's tuned guides' off switch: the tuned guide is the default since then, so every arm but
# "tuned" says the released DECKS.md explicitly (both seats), as every earlier run of those arms read it
RELEASED_GUIDES_FLAG = "--released-guides"
# the per-seat community mode (`serve --two-seats --community-seat p1|p2|both|none --community-mode general|seeker`)
COMMUNITY_SEAT_FLAG = "--community-seat"
COMMUNITY_MODE_FLAG = "--community-mode"
# S302: the per-seat community deck list (`serve --two-seats --deck-seat p1|p2|both|none --deck-list NAME`)
DECK_SEAT_FLAG = "--deck-seat"
DECK_LIST_FLAG = "--deck-list"
# S393: the host switches the deck_only / ranked_deck arms need, in the host since S395 (cli.py `serve`,
# two_seats.seat_switches(deck_file=, deck_advice=), core.handbook_text): `--deck-file PATH` (the file the deck seat's
# list is read from, the shape of community_decks.json; default community_decks.json) and `--deck-advice off` (the
# deck seat's handbook has the list without its advice). DECK_HOST_CHANGE is now only the error for a host older than
# S395 (seat_handbook's TypeError, the advice check)
DECK_FILE_FLAG = "--deck-file"
DECK_ADVICE_FLAG = "--deck-advice"
DECK_HOST_CHANGE = (
    "the host does not know --deck-file / --deck-advice yet: two_seats.seat_switches(deck_file=, deck_advice=) (the "
    "list read from that file, its advice off), cli.py `serve` passing both, and core.handbook_text showing the deck "
    "seat's list from its resolved cards without the LIST ADVICE block"
)
# S393: the ranked deck lists (the ranked_deck arm): the shape of community_decks.json, the first list per Seeker
RANKED_DECKS_PATH = Path(__file__).resolve().parent / "ranked_decks.json"
COMMUNITY_DECKS_NAME = "community_decks.json"
# the handbook's deck block and its advice (core.deck_list_block): what the delivery check looks for
DECK_LIST_HEAD = "YOUR DECK LIST:"
LIST_ADVICE_HEAD = "LIST ADVICE ("
# the commands of the lookups switch (what a bare seat's brief leaves out)
LOOKUP_COMMANDS = ("threats", "combos")


def arm_pairing(arm: str | None, against: str | None = None) -> str:
    """The arm pairing of a treated arm ("plan" default) against the other seat ("control" default); ValueError for a
    pairing the tools do not design (notes against notes)."""
    key = (arm or "plan", against or "control")
    if key not in ARM_PAIRINGS:
        raise ValueError(
            f"no arm pairing {key[0]} against {key[1]}: one of "
            + ", ".join(f"--arm {a} --against {b}" for a, b in ARM_PAIRINGS)
        )
    return ARM_PAIRINGS[key]


def _arm_word(row: dict) -> str:
    """The id's word for the game's arm pairing: "plan" (plan against control, and every older row), "notes" (notes
    against control) or "pvn" (plan + notes against notes)."""
    if row.get("arm") == "notes":
        return "notes"
    if row.get("arm") == "full":
        return ARM_WORDS[arm_pairing("full", row.get("against") or "bare")]
    if row.get("arm") in RELEASED_ARMS:
        return ARM_WORDS[arm_pairing(row["arm"], row.get("against") or "released")]
    return "pvn" if row.get("against") == "notes" else "plan"


def deck_sha(cards: dict) -> str:
    """S393: the sha256 of a deck list's cards ({card: copies}, keys sorted): the list's identity in the manifest."""
    import hashlib

    return hashlib.sha256(json.dumps(dict(cards), sort_keys=True).encode("utf-8")).hexdigest()


def deck_file_list(path, seeker: str, name: str | None = None) -> dict:
    """S393: a Seeker's deck list from a file of the shape of community_decks.json (the ranked_deck arm's
    ranked_decks.json): by name (None or "first": its first list), checked as two_seats.community_list checks one:
    {"seeker", "name", "cards", "source"}. ValueError with a plain message: no file, a file that is no JSON object, no
    list for the Seeker, an unknown name, an illegal list."""
    import two_seats as T

    p = Path(path)
    if not p.is_file():
        raise ValueError(
            f"no deck list file {p} (the ranked_deck arm reads the Seekers' lists from it: the shape of "
            f'{COMMUNITY_DECKS_NAME}, {{"<seeker>": {{"<list>": {{"source": ..., "cards": {{...}}}}}}}})'
        )
    try:
        data = json.loads(p.read_text(encoding="utf-8"))
    except ValueError as e:
        raise ValueError(f"the deck list file {p} is not JSON: {e}") from None
    if not isinstance(data, dict):
        raise ValueError(f"the deck list file {p} holds no object of Seekers")
    data = {k: v for k, v in data.items() if not str(k).startswith("_") and isinstance(v, dict)}
    lists = data.get(str(seeker))
    if not lists:
        raise ValueError(
            f"no deck list for {seeker} in {p.name} (it has lists for {', '.join(sorted(data)) or 'none'})"
        )
    key = next(iter(lists)) if name in (None, "", "first") else str(name)
    if key not in lists:
        raise ValueError(f"{seeker} has no deck list {key!r} in {p.name}; its lists: {', '.join(lists)}")
    entry = lists[key] if isinstance(lists[key], dict) else {}
    cards = dict(entry.get("cards") or {})
    bad = T.deck_problems(cards)
    if bad:
        raise ValueError(f"the {seeker} list {key!r} of {p.name} is not a legal deck: " + "; ".join(bad))
    return {"seeker": str(seeker), "name": key, "cards": cards, "source": str(entry.get("source") or "")}


def _deck_flags(row: dict, seat: str, arm: str, deck_file=None) -> list:
    """S393: the deck seat's `serve` flags of a deck arm: --deck-seat X --deck-list <the treated Seeker's first list>
    (community_decks.json, checked by two_seats.community_list; ranked_deck: the deck file's, --deck-file F), and
    --deck-advice off for the deck-only arms. A Seeker without a list, or an illegal list, is a ValueError."""
    import two_seats as T

    if arm == "ranked_deck":
        f = Path(deck_file) if deck_file else RANKED_DECKS_PATH
        out = [DECK_SEAT_FLAG, seat, DECK_LIST_FLAG, deck_file_list(f, row[seat])["name"], DECK_FILE_FLAG, str(f)]
    else:
        out = [DECK_SEAT_FLAG, seat, DECK_LIST_FLAG, T.community_list(row[seat])["name"]]
    if arm in DECK_ONLY_ARMS:
        out += [DECK_ADVICE_FLAG, "off"]
    return out


def label(row: dict) -> str:
    """A game's folder / file name: '003_griza_polinore_s2_planp2' ('..._notesp2' in the notes arm)."""
    return f"{row['index']:03d}_{row['p1']}_{row['p2']}_s{row['seed']}_{_arm_word(row)}{row['plan_seat']}"


def serve_args(
    row: dict,
    token_dir: str | None = None,
    workdir_base: str | None = None,
    lessons: bool = False,
    port_base: int = PORT_BASE,
    lessons_dir: str | None = None,
    arm: str | None = None,
    notes_file: str | None = None,
    against: str | None = None,
    deck_file: str | None = None,
) -> list:
    """The exact argument list of `cli.py` for one game (the global options, then `serve`). S298: `arm` (default the
    row's, else "plan"): "plan" gives the treated seat (row["plan_seat"]) the game plan, and with `notes_file` the
    lessons switch and the notes; "notes" gives it the lessons switch and the notes (`notes_file` required) and no
    game plan. S302: `against` (default the row's, else "control"): "control" gives the other seat neither; "notes"
    gives it the lessons switch and the notes (`--lessons-seat both`; `notes_file` required), so the treated seat's
    plan is measured against notes alone. S393: `deck_file` (the ranked_deck arm: the deck list file; default
    ranked_decks.json)."""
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
    arm = arm or row.get("arm") or "plan"
    against = against or row.get("against") or "control"
    if arm not in ARMS:
        raise ValueError(f"unknown arm {arm!r}: one of {', '.join(ARMS)}")
    arm_pairing(arm, against)
    lab = label({**row, "arm": arm, "against": against})
    out = ["--port", str(port), "--token-file", str(Path(token_dir) / f"token_{lab}")]
    out += ["serve", "--two-seats", "--p1-seeker", row["p1"], "--p2-seeker", row["p2"], "--seed", str(row["seed"])]
    if arm == "full":
        # S321: the treated seat: notes, sheet, lookups, no plans; the other: nothing (bare) or sheet + lookups
        if not notes_file:
            raise ValueError("the full arm needs --notes-file FILE: the treated seat is shown the merged notes")
        seat = row["plan_seat"]
        out += ["--game-plan-seat", "none", "--lessons-seat", seat]
        out += [LOOKUPS_SEAT_FLAG, "both" if against == "sheets" else seat]
    elif arm == "tuned":
        # S323: the treated seat: the tuned deck guide and the notes; the other: the released seat. Neither seat has a
        # plan, a combo sheet or the lookups (--lookups-seat none)
        if not notes_file:
            raise ValueError("the tuned arm needs --notes-file FILE: the treated seat is shown the measured lessons")
        seat = row["plan_seat"]
        out += ["--game-plan-seat", "none", "--lessons-seat", seat, LOOKUPS_SEAT_FLAG, "none", GUIDE_SEAT_FLAG, seat]
    elif arm in COMMUNITY_NOTES_ARMS:
        # Step 12: the treated seat: the game plan, the lessons (the frozen notes store), the lookups, the tuned guide
        # (--guide-seat both: a seat with the lookups would read the released one) and the community mode `plan`; the
        # other seat: exactly the released seat of the community arms (the tuned guide; no plan, notes or lookups)
        if not notes_file:
            raise ValueError(f"the {arm} arm needs --notes-file FILE: the treated seat is shown the notes")
        seat = row["plan_seat"]
        out += ["--game-plan-seat", seat, "--lessons-seat", seat, LOOKUPS_SEAT_FLAG, seat, GUIDE_SEAT_FLAG, "both"]
        out += [COMMUNITY_SEAT_FLAG, seat, COMMUNITY_MODE_FLAG, COMMUNITY_MODE_OF[arm]]
        if arm in DECK_ARMS:
            # S393 (cpd): and the treated seat plays its Seeker's first community list, with its advice
            out += _deck_flags(row, seat, arm)
        if arm in CONTENT_SET_OF:
            # S407 (mpd): the host reads the arm's content set (only the treated seat reads community content)
            out += [CONTENT_SET_FLAG, CONTENT_SET_OF[arm]]
    elif arm in DECK_ONLY_ARMS:
        # S393: the treated seat is the released seat (the tuned guide; no plan, notes, lookups or community advice:
        # --community-seat none, so both seats' community mode is "off", as the other community arms' released seat)
        # playing a deck list without its advice (--deck-advice off; ranked_deck: the list from --deck-file)
        if notes_file:
            raise ValueError(f"the {arm} arm shows no notes to either seat: leave out --notes-file")
        seat = row["plan_seat"]
        out += ["--game-plan-seat", "none", "--lessons-seat", "none", LOOKUPS_SEAT_FLAG, "none", GUIDE_SEAT_FLAG]
        out += ["both", COMMUNITY_SEAT_FLAG, "none", *_deck_flags(row, seat, arm, deck_file)]
    elif arm in COMMUNITY_ARMS:
        # today's player default on both seats (the tuned deck guide; no plan, no notes, no lookups: --guide-seat both),
        # the community advice on the treated seat (--community-seat X --community-mode M; the other seat's mode off)
        if notes_file:
            raise ValueError(f"the {arm} arm shows no notes to either seat: leave out --notes-file")
        seat = row["plan_seat"]
        out += ["--game-plan-seat", "none", "--lessons-seat", "none", LOOKUPS_SEAT_FLAG, "none", GUIDE_SEAT_FLAG]
        out += ["both", COMMUNITY_SEAT_FLAG, seat, COMMUNITY_MODE_FLAG, COMMUNITY_MODE_OF[arm]]
        if arm in DECK_ARMS:
            # S302: the treated seat plays its Seeker's first community deck list (checked here: a Seeker without one,
            # or an illegal list, is a ValueError before any game)
            out += _deck_flags(row, seat, arm)
    elif arm == "notes":
        if not notes_file:
            raise ValueError("the notes arm needs --notes-file FILE: the notes are all its seat gets")
        out += ["--game-plan-seat", "none", "--lessons-seat", row["plan_seat"]]
    elif against == "notes":
        if not notes_file:
            raise ValueError("plan against notes needs --notes-file FILE: both seats are shown the notes")
        out += ["--game-plan-seat", row["plan_seat"], "--lessons-seat", "both"]
    else:
        out += ["--game-plan-seat", row["plan_seat"]]
        if lessons:
            if lessons_dir is None:
                raise ValueError(
                    f"--lessons needs --lessons-dir DIR: the run's games share {LESSONS_FILE} there (never the "
                    "connector's own lessons file)"
                )
            out += ["--lessons-seat", row["plan_seat"], "--lessons-file", str(Path(lessons_dir) / LESSONS_FILE)]
        elif notes_file:
            out += ["--lessons-seat", row["plan_seat"]]
    if arm not in RELEASED_ARMS:
        # (2026-12-26) both seats on the released DECKS.md, as before the tuned guide became the default (the tuned
        # and community arms give both seats their own guide switch)
        out += [RELEASED_GUIDES_FLAG]
    if notes_file:
        out += ["--notes-file", str(notes_file)]
    out += ["--workdir", str(Path(workdir_base) / lab)]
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
# S302 (M15): what the connector did for the seat (mine_games' connector scalars), scored apart: calls, deciding
# seconds, plan re-shows, rule reminders, notes shown, the threat list said (1 / 0), rule stops (expected 0)
CONNECTOR = ("calls", "deciding_s", "reshows", "reminders", "notes_shown_n", "threats_said", "rule_stops")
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
# S302 (M14) the outcome stage's stop rule (owner, 2026-12-25), per arm pairing: a look at 20 complete seed pairs (40
# games) on a 99% interval, stopping when it is clear or when the treated seat's mean is not above zero (futility);
# the final look at 40 pairs (80 games) on a 95% interval; no verdict before the look. The 24-game mechanism check
# has no stop rule (it stays under the look).
FIRST_LOOK = 20
FINAL_LOOK = 40
SEED_BASE = 4001  # the default first seed of `design`: above every seed the earlier runs used or planned
# seeds never used again (S302, B2): the 72 games of the first run (12 pairings x 6 seeds: 1-6, 101-106, ...,
# 1101-1106), and the whole 2001-3599 block: the 120-game run the notes were mined from (2001-2707, planeval2
# run.json) and its unused second design (2801-3513, run2.json)
OLD_SEEDS = frozenset(100 * i + k for i in range(12) for k in range(1, 7)) | frozenset(range(2001, 3600))
OLD_SEEDS_TEXT = "1-6, 101-106, ..., 1101-1106 (the 72 games) and 2001-3599 (the 120 games and their second design)"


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
    if isinstance(data, int) and not isinstance(data, bool):
        data = [data]  # a file holding one number parses as a JSON number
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
    stride: int = SEED_STRIDE,
) -> list:
    """The agreed measurement's games: `seeds` seeds per matchup (a pairing ('a', 'b', n) has its own n), each seed
    played twice on the same seats and Seekers, the plan on player1 in game A and on player2 in game B; every second
    seed puts the matchup's second Seeker on player1, so seat and Seeker are balanced (with an even count, exactly).
    The plan seat gets the game plan and the lessons; the control seat neither. Seeds: pairing i plays `seed` + 100 *
    i + k (S323: `stride` in place of 100). A seed of the earlier run (OLD_SEEDS) or in `used` is refused, with the
    list."""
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
            stride=stride,
        )
    again = sorted({r["seed"] for r in rows} & (set(OLD_SEEDS) | set(used)))
    if again:
        raise ValueError(
            f"seeds used before: {', '.join(map(str, again[:12]))}{' ...' if len(again) > 12 else ''} (choose "
            f"another --seed; the earlier runs used {OLD_SEEDS_TEXT})"
        )
    return rows


def game_id(row: dict) -> str:
    """A game's stable id: its Seekers on their seats, its seed and its plan seat ('griza_polinore_s2001_planp1'); the
    folder label without its index, so a replay in another folder keeps it."""
    return f"{row['p1']}_{row['p2']}_s{row['seed']}_{_arm_word(row)}{row['plan_seat']}"


ARM_WORD_RX = "plan|notes|pvn|fvb|fvs|tvr|cgr|csr|csd|cpr|cpd|mpd|dko|rdk"


def pair_of(gid: str) -> str:
    """A game id's seed pair: the id less its treated-seat suffix ('_planp1', '_notesp2', '_pvnp1', '_fvbp1')."""
    return re.sub(rf"_(?:{ARM_WORD_RX})p[12]$", "", str(gid))


def word_of(name: str) -> str | None:
    """The arm word of a folder label or game id ('..._notesp2' -> "notes"); None when it carries none."""
    m = re.search(rf"_({ARM_WORD_RX})p[12]$", str(name))
    return m.group(1) if m else None


def manifest(rows: list, lessons_dir: str, brief_dir: str | None = None, **kw) -> dict:
    """The run's manifest: per game its seed, matchup, which seat has the plan, the two Seekers' seats, the exact
    `cli.py` arguments (the plan seat with `--lessons-seat` and the shared lessons file), the port, the token files,
    the game folder and the two briefs. Enough to reproduce the run game by game. S298: `arm` ("plan" or "notes") and
    `notes_file` (passed to the treated seat) in `kw`; each game records its arm; `lessons_dir` (the older shared
    lessons file) is optional."""
    games = []
    notes_info = kw.pop("notes_info", None)
    deck_info = kw.pop("deck_info", None)  # S393: the frozen deck file (freeze_deck_file), ranked_deck
    arm = kw.get("arm") or "plan"
    against = kw.get("against") or "control"
    ap = arm_pairing(arm, against)
    seat_arms = {"treated": arm, "other": against}
    # Step 12, fix round 3 (R2, decision 10): the cpr arm's treatment is four content files the treated seat reads
    # from the repository: their sha256 now, recorded per game and checked by `analyze`
    community_files = _community_files_now(CONTENT_SET_OF.get(arm)) if arm in COMMUNITY_NOTES_ARMS else None
    for r in rows:
        r = {**r, "arm": arm, "against": against}
        args = serve_args(r, lessons=lessons_dir is not None, lessons_dir=lessons_dir, **kw)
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
            "arm": arm,
            "against": against,
            "arm_pairing": ap,
            "seat_arms": {
                plan_seat: seat_arms["treated"],
                ("player2" if plan_seat == "player1" else "player1"): seat_arms["other"],
            },
            "port": int(args[args.index("--port") + 1]),
            "token_files": {s: f"{token}_{s}" for s in ("player1", "player2")},
            "workdir": args[args.index("--workdir") + 1],
            "args": args,
            "command": shlex.join(["python", CLI, *args]),
        }
        if notes_info is not None:
            g["notes_sha"] = notes_info.get("sha")
        if community_files is not None:
            g["community_files"] = dict(community_files)
        if brief_dir is not None:
            g["briefs"] = {s: str(Path(brief_dir) / f"{label(r)}_{s}.txt") for s in ("player1", "player2")}
        # (2026-12-26) the handbook each seat's server serves (what its brief carries): the delivery check's reference
        g["handbooks"] = {s: handbook_facts(seat_handbook(g, s)) for s in ("player1", "player2")}
        if DECK_SEAT_FLAG in args:
            # S302: each seat's community deck list (its name, source and card counts); None: its box deck. S393: with
            # its file, its sha256 (deck_sha) and whether its advice is shown; the handbooks checked against it
            g["decks"] = seat_deck_lists(g)
            check_deck_handbooks(g)
        # S406: the options key that groups the games of one arm across runs (option_switches)
        g["options"] = options_text(arm, against, args, plan_seat)
        g["options_key"] = options_key(arm, against, args, plan_seat)
        games.append(g)
    return {
        "design": {
            "unit": "the seed pair: the same seed, seats and Seekers twice, the plan on player1 (A) then player2 (B)",
            "plan_seat": "the treated seat (`arm`): plan: --game-plan-seat X --lessons-seat X --notes-file F (the game "
            "plan, its re-shows and reminders, the notes and the threat list); notes: --game-plan-seat none "
            "--lessons-seat X --notes-file F",
            "control_seat": "the other seat (`against`): control: no game plan, no notes (the Seeker sheets, the board "
            "facts, the handbook and every fix, as the treated seat); notes: the notes and the threat list "
            "(--lessons-seat both)",
            "primary_outcome": f"{PRIMARY}: the plan seat's mean mastery lead over rounds 2 on, per game (the mean "
            "of the pair's two games)",
            "stop_rule": f"per arm pairing: a look at {FIRST_LOOK} complete seed pairs ({2 * FIRST_LOOK} games, 99% "
            "interval; stop when clear or when the treated seat's mean is not above zero), the final look at "
            f"{FINAL_LOOK} ({2 * FINAL_LOOK} games, 95%); the mechanism check has none",
            "replay": "a game replayed after a failure: run its command again with a new --workdir folder and write "
            "the game's id into a file named replay_of in that folder",
            "lessons_file": str(Path(lessons_dir) / LESSONS_FILE) if lessons_dir is not None else None,
            "order_note": ORDER_NOTE if lessons_dir is not None else None,
            "arm": f"{arm}: the treated seat (`plan_seat`) gets " + ARM_TEXT[arm],
            "against": f"{against}: the other seat gets " + AGAINST_TEXT[against],
            "arm_pairing": ap,
            "notes_file": kw.get("notes_file"),
            "notes": notes_info,
            **({"community_files": dict(community_files)} if community_files is not None else {}),
            # S393: the list each treated Seeker plays (name, file, sha256), and the deck file the design froze
            **({"decks": treated_decks(games)} if arm in DECK_ARMS else {}),
            **({"deck_file": dict(deck_info)} if deck_info is not None else {}),
        },
        "pairings": pairing_lines(rows),
        "games": games,
    }


# --- S406: the run's version: which code and content played it, and each game's options key --------------------------

REPO_ROOT = Path(__file__).resolve().parents[2]
# the files whose contents are the code a run played (tree_hash): (folder, glob) under the repo root; CRLF read as LF
TREE_GLOBS = (
    ("lua", "**/*.lua"),
    ("scripts/agent_bridge", "*.py"),
    ("scripts/agent_bridge", "*.lua"),  # bridge.lua and the hosts beside it
    ("scripts/agent_bridge", "*.md"),
    ("scripts/agent_bridge", "*.json"),
    ("scripts/bot_match", "**/*"),
)
# the files a seat can be given as text (handbooks, deck guides, deck lists, sheets, community content, the rules)
CONTENT_FILES = (
    "scripts/agent_bridge/HANDBOOK.md",
    "scripts/agent_bridge/HANDBOOK_COMMUNITY.md",
    "scripts/agent_bridge/DECKS.md",
    "scripts/agent_bridge/DECKS_TUNED.md",
    "scripts/agent_bridge/DECKS_COMMUNITY.md",
    "scripts/agent_bridge/community_decks.json",
    "scripts/agent_bridge/ranked_decks.json",
    "scripts/agent_bridge/COMBOS.json",
    "scripts/agent_bridge/COMBOS_COMMUNITY.json",
    "scripts/agent_bridge/COMMUNITY_PLAN.json",
    "scripts/agent_bridge/MATCHUPS_COMMUNITY.json",
    "scripts/agent_bridge/notes_community.json",
    # S407: the Malediction Stats content set and the Male Lab pick
    "scripts/agent_bridge/HANDBOOK_MSTATS.md",
    "scripts/agent_bridge/DECKS_MSTATS.md",
    "scripts/agent_bridge/COMBOS_MSTATS.json",
    "scripts/agent_bridge/MSTATS_PLAN.json",
    "scripts/agent_bridge/MATCHUPS_MSTATS.json",
    "scripts/agent_bridge/notes_mstats.json",
    "scripts/agent_bridge/malelab_decks.json",
    "scripts/agent_bridge/STRATEGY.json",
    "scripts/agent_bridge/COUNTER_RULES.json",
    "docs/reference/game_rules.md",
)
# the options key: switches that say nothing about the arm (the game's own port, files, seed and Seekers) are left
# out; switches naming a file or a Seeker's list count by presence only; the per-seat switches name the treated seat
# and the other seat, so the two games of a seed pair (the plan on player1, then player2) share one key
OPTION_DROP = ("--port", "--token-file", "--workdir", "--seed", "--p1-seeker", "--p2-seeker", "--pilot1", "--pilot2")
OPTION_DROP += ("--mod-port", "--my-seeker", "--bot-seeker")
OPTION_PRESENCE = ("--notes-file", "--lessons-file", "--deck-list")
OPTION_SEAT = (
    "--game-plan-seat",
    "--lessons-seat",
    "--lookups-seat",
    "--guide-seat",
    "--community-seat",
    "--deck-seat",
)


def normalised_bytes(path) -> bytes:
    """A file's bytes with CRLF read as LF (a checkout's line endings do not change a hash)."""
    return Path(path).read_bytes().replace(b"\r\n", b"\n")


def tree_files(root) -> list:
    """The repo-relative POSIX paths of the code files (TREE_GLOBS) under `root`, sorted; no caches."""
    root = Path(root)
    out = set()
    for folder, pat in TREE_GLOBS:
        base = root / folder
        if not base.is_dir():
            continue
        for p in base.glob(pat):
            if p.is_file() and "__pycache__" not in p.parts and p.suffix != ".pyc":
                out.add(p.relative_to(root).as_posix())
    return sorted(out)


def tree_hash(root) -> dict | None:
    """{"sha256", "files"}: one sha256 over the sorted relative paths and the CRLF-normalised contents of the code
    files under `root` (TREE_GLOBS); None when `root` has none of them."""
    import hashlib

    files = tree_files(root)
    if not files:
        return None
    h = hashlib.sha256()
    for rel in files:
        h.update(rel.encode("utf-8") + b"\0")
        h.update(hashlib.sha256(normalised_bytes(Path(root) / rel)).hexdigest().encode("ascii") + b"\n")
    return {"sha256": h.hexdigest(), "files": len(files)}


def content_hashes(root) -> dict:
    """{repo-relative path: sha256 of the CRLF-normalised file, None when absent} of CONTENT_FILES under `root`."""
    import hashlib

    out = {}
    for rel in CONTENT_FILES:
        p = Path(root) / rel
        out[rel] = hashlib.sha256(normalised_bytes(p)).hexdigest() if p.is_file() else None
    return out


def git_facts(root) -> tuple:
    """(commit, dirty) of the checkout at `root` (`git rev-parse HEAD`, `git status --porcelain`); None for what git
    cannot say (no git, not a checkout)."""
    import subprocess

    def run(*cmd):
        try:
            r = subprocess.run(["git", "-C", str(root), *cmd], capture_output=True, text=True, timeout=30)
        except (OSError, subprocess.SubprocessError):
            return None
        return r.stdout if r.returncode == 0 else None

    head = run("rev-parse", "HEAD")
    status = run("status", "--porcelain")
    return (head.strip() or None) if head else None, None if status is None else bool(status.strip())


def _seat_word(value: str, treated: str | None) -> str:
    """A per-seat switch's value seen from the treated seat: "treated", "other", or as it is (both, none)."""
    if value in ("p1", "p2", "player1", "player2") and treated in ("p1", "p2"):
        return "treated" if value[-1] == treated[-1] else "other"
    return value


def option_switches(args, plan_seat: str | None = None) -> list:
    """The sorted switches of a game's `cli.py` arguments that define its arm: OPTION_DROP left out, OPTION_PRESENCE
    and any value that looks like a path as "yes", --deck-file as its file stem (the frozen copy's hash suffix off),
    the per-seat switches (OPTION_SEAT) as treated / other / both / none. `plan_seat` the treated seat (p1, p2,
    player1 or player2)."""
    treated = None if plan_seat is None else ("p1" if str(plan_seat)[-1] == "1" else "p2")
    args = [str(a) for a in args or []]
    out = []
    i = 0
    while i < len(args):
        a = args[i]
        if not a.startswith("--"):
            i += 1  # the subcommand (serve)
            continue
        val = args[i + 1] if i + 1 < len(args) and not args[i + 1].startswith("--") else None
        i += 2 if val is not None else 1
        if a in OPTION_DROP:
            continue
        if val is None:
            out.append(a[2:])
            continue
        if a == DECK_FILE_FLAG:
            val = re.sub(r"_[0-9a-f]{16}$", "", Path(val.replace("\\", "/")).stem)
        elif a in OPTION_PRESENCE or "/" in val or "\\" in val or ":" in val:
            val = "yes"
        elif a in OPTION_SEAT:
            val = _seat_word(val, treated)
        out.append(f"{a[2:]}={val}")
    return sorted(out)


def options_text(arm: str | None, against: str | None, args, plan_seat: str | None = None) -> str:
    """The canonical text of a game's options: arm, against, then option_switches, space-separated."""
    return " ".join([f"arm={arm or 'plan'}", f"against={against or 'control'}", *option_switches(args, plan_seat)])


def options_key(arm: str | None, against: str | None, args, plan_seat: str | None = None) -> str:
    """A stable short key of a game's options: '<arm>_vs_<against>:<10 hex of sha256(options_text)>'; the same for
    both games of a seed pair and for any order of the arguments."""
    import hashlib

    text = options_text(arm, against, args, plan_seat)
    return f"{arm or 'plan'}_vs_{against or 'control'}:{hashlib.sha256(text.encode('utf-8')).hexdigest()[:10]}"


def game_options_key(g: dict) -> str:
    """A manifest game's options key: its own (S406 manifests), else computed from its arguments (older ones)."""
    return g.get("options_key") or options_key(g.get("arm"), g.get("against"), g.get("args"), g.get("plan_seat"))


def run_block(man: dict, root=None, pilot_model: str | None = None, now=None) -> dict:
    """S406: the run's version, written into a manifest at design time: when (`created`, UTC), which code (`code`:
    git commit, dirty, tree_hash of TREE_GLOBS), which content a seat can be given (`content`: CONTENT_FILES' hashes,
    with the run's frozen notes store and deck file), the pilot model (`--pilot-model`, else None) and the options
    keys of its games."""
    import datetime

    root = Path(root) if root is not None else REPO_ROOT
    commit, dirty = git_facts(root)
    th = tree_hash(root)
    content = content_hashes(root)
    d = man.get("design") or {}
    if (d.get("notes") or {}).get("sha256"):
        content["run_notes_store"] = d["notes"]["sha256"]
    if (d.get("deck_file") or {}).get("sha256"):
        content["run_deck_file"] = d["deck_file"]["sha256"]
    now = now or datetime.datetime.now(datetime.UTC)
    return {
        "created": now.strftime("%Y-%m-%dT%H:%M:%SZ"),
        "code": {
            "git_commit": commit,
            "git_dirty": dirty,
            "tree_hash": th["sha256"] if th else None,
            "tree_files": th["files"] if th else 0,
        },
        "content": content,
        "pilot_model": pilot_model,
        "options_keys": sorted({g.get("options_key") for g in man.get("games") or [] if g.get("options_key")}),
    }


ARM_TEXT = {
    "plan": "the game plan, the notes and the threat list",
    "notes": "the notes and the threat list, no plan steps",
    "full": "the notes (the merged store) and the threat list, the Seeker's combo sheet and the lookups (threats, "
    "combos); no setup plan, no game plan (--game-plan-seat none --lessons-seat X --lookups-seat X|both)",
    "tuned": "its Seeker's tuned deck guide (DECKS_TUNED.md) and the notes (the measured lessons) with the threat "
    "list; no plan, no combo sheet, no lookups (--game-plan-seat none --lessons-seat X --lookups-seat none "
    "--guide-seat X)",
    "community_general": "today's player default (its Seeker's tuned deck guide; no plan, no notes, no combo sheet, no "
    "lookups; --guide-seat both) with the community advice stacked on it (HANDBOOK_COMMUNITY.md: its block and its "
    "swaps of HANDBOOK.md passages; --community-seat X --community-mode general)",
    "community_seeker": "as community_general, and the Seeker's section from DECKS_COMMUNITY.md when it has one (the "
    "tuned section with a community block; --community-mode seeker)",
    "community_deck": "as community_seeker, and it plays its Seeker's first community deck list (community_decks.json) "
    "instead of the box deck, its handbook with the list and its advice (--deck-seat X --deck-list NAME)",
    "community_plan": "the game plan, the notes (the frozen store) with the threat list, the combo sheet and the lookups, "
    "its Seeker's tuned deck guide, and the community content inside them (--community-mode plan): a seeded starting "
    "plan and a line a round, community plays after the sheet, matchup notes after `threats deck`, the community notes "
    "merged into the notes; the handbook with the swaps and the setup block only (--game-plan-seat X --lessons-seat X "
    "--lookups-seat X --guide-seat both --community-seat X --community-mode plan --notes-file F)",
    "community_plan_deck": "as community_plan, and it plays its Seeker's first community deck list "
    "(community_decks.json) instead of the box deck, its handbook with the list and its advice (--deck-seat X "
    "--deck-list NAME)",
    "mstats_plan_deck": "as community_plan_deck, with the Malediction Stats content set: the advice, the plan seed, "
    "the plays, the matchup notes and the community notes read from the *_MSTATS.* files (each falling back to its "
    "community file while missing; --content-set mstats)",
    "deck_only": "the released seat's configuration (no community advice, no plan, no notes, no combo sheet, no "
    "lookups; the tuned guide), playing its Seeker's first community deck list (community_decks.json) instead of the "
    "box deck: its handbook with the list, without the list's advice (--community-seat none --deck-seat X --deck-list "
    "NAME --deck-advice off)",
    "ranked_deck": "as deck_only, with its Seeker's first list of ranked_decks.json (--deck-file F)",
}
AGAINST_TEXT = {
    "control": "no plan and no notes",
    "notes": "the notes and the threat list, no plan steps",
    "bare": "no notes, no plan, no combo sheet, no lookups (`threats` and `combos` refused); board facts and every "
    "fix as the treated seat",
    "sheets": "the Seeker's combo sheet and the lookups (threats, combos); no notes, no plan",
    "released": "the release's seat: no notes, no plan, no combo sheet, no lookups (`threats` and `combos` refused); "
    "the released deck guide in the tuned arm, the tuned guide (today's default) in the community arms; board facts "
    "and every fix as the treated seat",
}
COMMANDS = ("handbook", "rules", "deck", "orders", "threats", "odds", "combos", "husks", "kill-plan", "reach")
PLAN_LINES = (
    "Your seat has the game plan. Write it when a reply asks:",
    "- `plan setup` and its fields, at your first decision (the setup plan);",
    "- `plan game` and its fields, at your first deploy decision (the game plan);",
    "- `plan help` shows the fields of both.",
    "The plan never stops a step. A GAME PLAN CHECK shows it again after a big change or two rounds; nothing waits "
    'for an answer. To change one field, make the first step of an act `"plan amend <field>: <text>"`.',
    "Notes from earlier games come in the replies; optional: `lessons more [word]` lists others, and after the game "
    "`lessons write <text>` stores a short report (never shown in play).",
)
# S298: the notes arm: the notes and the threat list, no plan steps
NOTES_LINES = (
    "Your seat is shown notes measured over earlier games (facts to weigh, not orders) and the enemy's threats, in "
    "the replies; nothing waits for them. Optional: `lessons more [word]` lists other notes, and after the game "
    "`lessons write <text>` stores a short report (never shown in play).",
)


# S321: the seats with the lookups switch (full, sheets)
LOOKUP_LINES = (
    "Your seat has the lookups: `threats deck` (what the enemy's cards can still do, by effect), `threats <your "
    "unit>` (what could punish it this round) and `combos` (your Seeker's sheet); optional, nothing waits for them.",
)


def _name(key: str) -> str:
    return key[:1].upper() + key[1:]


# (2026-12-26) the pilot's handbook in its brief: every brief written (write_briefs; both seats, every arm, so the two
# seats are treated alike) carries the full text the seat's server returns for `handbook`, between these lines
HANDBOOK_HEAD = "===== YOUR HANDBOOK: exactly what `handbook` returns for your seat ====="
HANDBOOK_END = "===== END OF YOUR HANDBOOK ====="
# the host-wide `serve` flags that change a handbook, as the environment variables cli.serve sets for them
HOST_FLAG_ENV = {
    "--released-guides": ("AGENT_BRIDGE_TUNED_GUIDES", "0"),
    "--lookups": ("AGENT_BRIDGE_LOOKUPS", "1"),
    "--strategy": ("AGENT_BRIDGE_STRATEGY", "1"),
}
HOST_VALUE_ENV = {"--community": "AGENT_BRIDGE_COMMUNITY", "--content-set": "AGENT_BRIDGE_CONTENT_SET"}


def _flag(args: list, name: str):
    return args[args.index(name) + 1] if name in args and args.index(name) + 1 < len(args) else None


def seat_deck_lists(game: dict) -> dict:
    """S302: each seat's community deck list as a game's `serve` arguments name it (--deck-seat / --deck-list, read
    as cli.serve reads them): {seat: {"name", "source", "cards", "file", "sha256", "advice"} or None (its box deck)}.
    S393: "file" the list file's name (community_decks.json, or the --deck-file's), "sha256" deck_sha of the cards,
    "advice" False with --deck-advice off. The lists are read here (two_seats.community_list; deck_file_list for a
    --deck-file), not by the host, so the record is the design's own reading of the list."""
    import two_seats as T

    args = [str(a) for a in game["args"]]
    sw = T.seat_switches(True, deck_seat=_flag(args, DECK_SEAT_FLAG), deck_list=_flag(args, DECK_LIST_FLAG))
    path = _flag(args, DECK_FILE_FLAG)
    advice = _flag(args, DECK_ADVICE_FLAG) != "off"
    out: dict = {}
    for s in ("player1", "player2"):
        name = ((sw or {}).get(s) or {}).get("deck")
        if not name:
            out[s] = None
            continue
        seeker = game["seekers"][s]
        lst = deck_file_list(path, seeker, name) if path else T.community_list(seeker, name)
        out[s] = {
            "name": lst["name"],
            "source": lst["source"],
            "cards": dict(lst["cards"]),
            "file": Path(path).name if path else COMMUNITY_DECKS_NAME,
            "sha256": deck_sha(lst["cards"]),
            "advice": advice,
        }
    return out


def treated_decks(games: list) -> dict:
    """S393: the design's record of the lists the treated seats play: {Seeker: {"name", "file", "sha256"}}."""
    out: dict = {}
    for g in games:
        d = (g.get("decks") or {}).get(g["plan_seat"])
        if d:
            out.setdefault(g["seekers"][g["plan_seat"]], {k: d[k] for k in ("name", "file", "sha256")})
    return out


def check_deck_handbooks(game: dict) -> None:
    """S393: the handbook a deck seat's server serves names its list (DECK_LIST_HEAD, so the pilot knows its cards);
    its LIST ADVICE is there exactly when the arm shows it (the deck-only arms never; community_deck and
    community_plan_deck when the list has advice lines, core._list_advice); a seat on its box deck has neither. Else a
    ValueError before any game: the host would serve another treatment than the design names."""
    import core as C

    for s in ("player1", "player2"):
        d = (game.get("decks") or {}).get(s)
        text = seat_handbook(game, s)
        has_list, has_advice = DECK_LIST_HEAD in text, LIST_ADVICE_HEAD in text
        if d is None:
            if has_list or has_advice:
                raise ValueError(f"{game['label']} {s}: a seat on its box deck would read a deck list block")
            continue
        if not has_list:
            raise ValueError(f"{game['label']} {s}: the handbook would not show the deck list {d['name']!r}")
        want = bool(d.get("advice", True)) and bool(C._list_advice(game["seekers"][s], d["cards"]))
        if has_advice != want:
            raise ValueError(
                f"{game['label']} {s}: the handbook would {'show' if has_advice else 'leave out'} the list advice of "
                f"{d['name']!r}, the {game.get('arm')} arm {'shows' if want else 'shows none'}"
                + ("" if want else f" ({DECK_HOST_CHANGE})")
            )


def _community_files_now(cset: str | None = None) -> dict:
    """Step 12, fix round 3 (R2): {file name: sha256} of the four community content files as they are now
    (core.community_files_sha, read afresh); a file that cannot be read is a ValueError (the arm would run without its
    treatment). S407: `cset` the arm's content set (AGENT_BRIDGE_CONTENT_SET while they are read; None: the
    default)."""
    import os

    import core as C

    saved = os.environ.get(C.CONTENT_SET_ENV)
    try:
        if cset:
            os.environ[C.CONTENT_SET_ENV] = cset
        else:
            os.environ.pop(C.CONTENT_SET_ENV, None)
        got = C.community_files_sha(fresh=True)
    finally:
        if saved is None:
            os.environ.pop(C.CONTENT_SET_ENV, None)
        else:
            os.environ[C.CONTENT_SET_ENV] = saved
    missing = [n for n, s in got.items() if not s]
    if missing:
        raise ValueError(f"the community_plan arm needs its content files; missing: {', '.join(missing)}")
    return got


def seat_handbook(game: dict, seat: str) -> str:
    """The text a game's server returns to `seat` for `handbook`: its `serve` arguments (game["args"]) read as cli.serve
    reads them (two_seats.seat_switches, the host-wide flags as their environment variables, nothing else from this
    process's environment), the seat's switches as Core.set_seat_switches stores them, core.seat_handbook_kw of a
    two-seat Core, and core.handbook_text for the seat's Seeker (session.py `handbook`)."""
    import os
    import types

    import core as C
    import two_seats as T

    args = [str(a) for a in game["args"]]
    # S393: the deck file and advice switches, only when the game names them (two_seats.seat_switches knows them since
    # S395; a host older than that raises the TypeError below: DECK_HOST_CHANGE)
    deck_kw = {
        k: v
        for k, v in (
            ("deck_file", _flag(args, DECK_FILE_FLAG)),
            ("deck_advice", None if DECK_ADVICE_FLAG not in args else _flag(args, DECK_ADVICE_FLAG) != "off"),
        )
        if v is not None
    }
    try:
        sw = T.seat_switches(
            True,
            "--game-plan" in args,
            "--lessons" in args,
            _flag(args, "--game-plan-seat"),
            _flag(args, "--lessons-seat"),
            _flag(args, LOOKUPS_SEAT_FLAG),
            guide_seat=_flag(args, GUIDE_SEAT_FLAG),
            community_seat=_flag(args, COMMUNITY_SEAT_FLAG),
            community_mode=_flag(args, COMMUNITY_MODE_FLAG),
            deck_seat=_flag(args, DECK_SEAT_FLAG),
            deck_list=_flag(args, DECK_LIST_FLAG),
            seekers=game["seekers"],
            **deck_kw,
        )
    except TypeError as e:
        if deck_kw and "deck_" in str(e):
            raise ValueError(f"{game.get('label')}: {DECK_HOST_CHANGE} ({e})") from None
        raise
    env = {k: v for f, (k, v) in HOST_FLAG_ENV.items() if f in args}
    env.update({k: _flag(args, f) for f, k in HOST_VALUE_ENV.items() if _flag(args, f)})
    if sw is None:
        env.update({k: "1" for f, k in (("--game-plan", "AGENT_BRIDGE_GAME_PLAN"), ("--lessons", "AGENT_BRIDGE_LESSONS"))
                    if f in args})  # fmt: skip
    saved = {k: v for k, v in os.environ.items() if k.startswith("AGENT_BRIDGE_")}
    try:
        for k in saved:
            del os.environ[k]
        os.environ.update(env)
        if sw is None:
            kw = C.seat_handbook_kw(types.SimpleNamespace(two_seat=True, seat_switched=False))
        else:
            s = sw[seat]
            cm = s.get("community")
            core = types.SimpleNamespace(
                two_seat=True,
                seat_switched=True,
                plan_switch=bool(s["game_plan"]),
                lessons_switch=bool(s["lessons"]),
                lookups_switch=None if s.get("lookups") is None else bool(s["lookups"]),
                guide_switch=None if s.get("guide") is None else bool(s["guide"]),
                community_switch=None if cm is None else (C._community_of(cm) or "off"),
                deck_switch=T.seat_decks(sw, game["seekers"]).get(seat) if s.get("deck") else None,
            )
            kw = C.seat_handbook_kw(core)
        return C.handbook_text(game["seekers"][seat], **kw)
    finally:
        for k in env:
            os.environ.pop(k, None)
        os.environ.update(saved)


def handbook_facts(text: str | None) -> dict:
    """{chars, sha256} of a handbook text (None: {chars: None, sha256: None})."""
    import hashlib

    if text is None:
        return {"chars": None, "sha256": None}
    return {"chars": len(text), "sha256": hashlib.sha256(text.encode("utf-8")).hexdigest()}


def embedded_handbook(brief: str) -> str | None:
    """The handbook a brief carries (between HANDBOOK_HEAD and HANDBOOK_END), or None."""
    head = HANDBOOK_HEAD + "\n"
    if head not in brief or "\n" + HANDBOOK_END not in brief:
        return None
    rest = brief.split(head, 1)[1]
    return rest[: rest.rindex("\n" + HANDBOOK_END)]


def brief_text(game: dict, seat: str, repo: str = ".", handbook: str | None = None) -> str:
    """One pilot's brief: the planeval run's wording, its command list without `plan` and `lessons` for a seat that
    has neither, and the plan commands for the seat that has them. (2026-12-26) `handbook`: the seat's handbook text
    (seat_handbook), carried at the end between HANDBOOK_HEAD and HANDBOOK_END; the first step then says the pilot has
    it and need not run `handbook` first."""
    other = "player2" if seat == "player1" else "player1"
    treated = seat == game["plan_seat"]
    # S302: the seat's own arm (plan against notes: the other seat has the notes too)
    seat_arm = (game.get("seat_arms") or {}).get(seat)
    if seat_arm is None:
        seat_arm = (game.get("arm") or "plan") if treated else (game.get("against") or "control")
    notes_arm = seat_arm in ("notes", "full", "tuned")
    # Step 12: the community_plan seat has the game plan, the notes and the lookups
    plan = seat_arm in ("plan", *COMMUNITY_NOTES_ARMS)
    token = Path(game["token_files"][seat]).as_posix()
    # S321: bare has no lookups; S323: nor the tuned and released seats
    base = [
        c
        for c in COMMANDS
        if seat_arm not in ("bare", "released", *RELEASED_ARMS)
        or seat_arm in COMMUNITY_NOTES_ARMS
        or c not in LOOKUP_COMMANDS
    ]
    cmds = [*base, *(("plan", "lessons") if plan else ("lessons",) if notes_arm else ()), "summary"]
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
    elif notes_arm:
        lines += [*NOTES_LINES, ""]
    if seat_arm in ("full", "sheets", *COMMUNITY_NOTES_ARMS):
        lines += [*LOOKUP_LINES, ""]
    first = (
        "First step: run `handbook` once and read it fully (it is the playing briefing plus your Seeker's deck guide; "
        "about 25 KB). Then `state full` and play."
        if handbook is None
        else "First step: read your handbook fully: it is at the end of this brief, under the heading "
        f"`{HANDBOOK_HEAD}` (the playing briefing plus your Seeker's deck guide), exactly what `handbook` returns for "
        "your seat, so you do not need to run `handbook` at the start. Then `state full` and play."
    )
    lines += [
        first + " Play exactly as the handbook and the replies tell a player to, "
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
    if handbook is not None:
        lines += ["", HANDBOOK_HEAD + "\n" + handbook + "\n" + HANDBOOK_END]
    return "\n".join(lines) + "\n"


def write_briefs(man: dict, brief_dir: str, repo: str = ".") -> list:
    """Each game's two briefs, `<brief_dir>/<label>_<seat>.txt`, each with the seat's handbook (seat_handbook);
    returns the paths written."""
    d = Path(brief_dir)
    d.mkdir(parents=True, exist_ok=True)
    out = []
    for g in man["games"]:
        for s in ("player1", "player2"):
            p = d / f"{g['label']}_{s}.txt"
            p.write_text(brief_text(g, s, repo, handbook=seat_handbook(g, s)), encoding="utf-8", newline="\n")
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
    whose plan switch is unknown is left out.

    S302 (M13): each row carries `arm_pairing` (plan_vs_control, notes_vs_control, plan_vs_notes: the manifest's,
    else the folder label's or the replayed id's arm word, else the seat's recorded arm) and `arm` (the seat's own:
    plan, notes, control, or as recorded); the analysis groups by the arm pairing. (B3) A manifest game with a notes
    hash (`notes_sha`): a treated seat whose record names another hash, or none, is a ValueError naming the games."""
    games = (man or {}).get("games", [])
    by_label = {g["label"]: g for g in games}
    by_id = {(g.get("id") or game_id(_row_of(g))): g for g in games}
    out: list = []
    bad_notes: list = []
    bad_community: list = []
    bad_deck: list = []  # S393
    _same_community_files(games)
    for g in mined:
        seat = g.get("seat")
        folder = Path(str(g.get("game") or "").rsplit("/", 1)[0]).name
        replay = str(g.get("replay_of") or "").strip() or None
        key = None
        word = word_of(folder) or (word_of(replay) if replay else None)
        if word is not None:
            ap = WORD_PAIRING[word]
        elif g.get("arm") in ("full", "bare", "sheets", "released", *RELEASED_ARMS):
            ap = None  # S321: an arm the record names but no label: matched through the manifest only
        else:
            ap = "notes_vs_control" if g.get("arm") == "notes" or _notes_run(g) else "plan_vs_control"
        # plan against notes: both seats are recorded treated (plan, notes); the treated one is the plan seat
        treated = (g.get("arm") == "plan") if ap == "plan_vs_notes" and g.get("arm") else _treated(g)
        if treated is not None:
            p1, p2 = _seats(g)
            plan_seat = seat if treated else ("player2" if seat == "player1" else "player1")
            key = {"p1": p1, "p2": p2, "seed": g.get("seed"), "plan_seat": "p1" if plan_seat == "player1" else "p2"}
            if ap in ("full_vs_bare", "full_vs_sheets", *RELEASED_PAIRINGS):
                key["arm"], key["against"] = PAIRING_ARMS[ap]
            elif ap == "notes_vs_control":
                key["arm"] = "notes"
            elif ap == "plan_vs_notes":
                key["against"] = "notes"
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
            ap = m.get("arm_pairing") or arm_pairing(m.get("arm"), m.get("against"))
            if m.get("notes_sha") and seat == m["plan_seat"]:
                got = _notes_sha(g)
                if got != m["notes_sha"]:
                    bad_notes.append(f"{folder}/{seat} ({got or 'no hash recorded'})")
            if m.get("community_files") and seat == m["plan_seat"]:
                # Step 12, fix round 3 (R2): the treated seat read the community content the design recorded
                got_cf = (g.get("connector") or {}).get("community_files")
                if got_cf != m["community_files"]:
                    bad_community.append(f"{folder}/{seat} ({_files_diff(m['community_files'], got_cf)})")
            why = deck_mismatch(m, seat, g)
            if why:
                bad_deck.append(f"{folder}/{seat} ({why})")
        elif games or key is None:
            continue  # not a game of the manifest, or a seat whose plan switch is unknown
        else:
            # the matchup named in seat order sorted (a label for the per-matchup lines only; the pairing is the id)
            row = {
                "id": replay or game_id(key),
                "matchup": ":".join(sorted((key["p1"], key["p2"]))),
                "seed": g.get("seed"),
                "plan": bool(treated),
            }
        treated_arm, other_arm = PAIRING_ARMS[ap]
        row.update(
            {
                "arm_pairing": ap,
                "arm": g.get("arm") or (treated_arm if row["plan"] else other_arm),
                "pair": pair_of(row["id"]),
                "label": folder,
                "replay": replay is not None,
                "finished": bool((g.get("through") or {}).get("result")),
                "seat": seat,
                "values": g.get("scalars") or {},
            }
        )
        out.append(row)
    if bad_notes:
        sha = sorted({str(m.get("notes_sha")) for m in games if m.get("notes_sha")})
        raise ValueError(
            f"{len(bad_notes)} treated seat(s) did not play with the run's notes store (hash {', '.join(sha)}): "
            + ", ".join(bad_notes)
            + "; their games are not this run's treatment (replay them with the run's copy of the notes)"
        )
    if bad_community:
        raise ValueError(
            f"{len(bad_community)} treated seat(s) did not play with the community content the design recorded: "
            + ", ".join(bad_community)
            + "; their games are not this run's treatment (games of different content are never pooled)"
        )
    if bad_deck:
        raise ValueError(
            f"{len(bad_deck)} seat(s) did not play the deck the design recorded: "
            + ", ".join(bad_deck)
            + "; their games are not this run's treatment (replay them on the designed lists)"
        )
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
                    "arm_pairing": m.get("arm_pairing") or arm_pairing(m.get("arm"), m.get("against")),
                    "arm": None,
                    "plan": None,
                    "pair": pair_of(gid),
                    "label": f"{gid} (not mined)",
                    "replay": False,
                    "finished": False,
                    "missing": True,
                    "seat": None,
                    "values": {},
                }
            )
    return out


def _files_diff(want: dict, got) -> str:
    """The community files whose hash differs (or 'no hashes recorded')."""
    if not isinstance(got, dict):
        return "no hashes recorded"
    return "differs: " + ", ".join(sorted(n for n in set(want) | set(got) if want.get(n) != got.get(n)))


# S393: the arms whose mined seats must carry the deck they played (mine_games `deck`); a community_deck game mined
# before mine_games recorded it is still read (its deck unchecked, as before)
DECK_RECORD_REQUIRED = ("community_plan_deck", "mstats_plan_deck", *DECK_ONLY_ARMS)


def deck_mismatch(m: dict, seat: str, mined: dict) -> str | None:
    """S393: why a mined seat did not play the deck its manifest game recorded (`decks`: a list for the deck seat,
    None for a seat on its box deck), or None. The seat's record (mine_games `deck`: the host's seat_switches row,
    {"name", "cards"} or None for its box deck) is compared by list name and cards. A record without the key: refused
    in the DECK_RECORD_REQUIRED arms, else not checked (a game mined before the key)."""
    decks = m.get("decks")
    if not isinstance(decks, dict):
        return None
    want = decks.get(seat)
    if "deck" not in mined:
        if m.get("arm") in DECK_RECORD_REQUIRED:
            return "no deck recorded (mine the games with a mine_games.py that records the seat's `deck`)"
        return None
    got = mined.get("deck")
    if not want:
        return None if not got else f"played the list {got.get('name')!r}, the design has its box deck"
    if not isinstance(got, dict):
        return f"played its box deck, the design has the list {want['name']!r}"
    if got.get("name") != want["name"]:
        return f"played the list {got.get('name')!r}, the design has {want['name']!r}"
    if dict(got.get("cards") or {}) != dict(want["cards"]):
        return f"the list {want['name']!r} it played has other cards than the design's (sha {want.get('sha256')})"
    return None


def _same_community_files(games: list) -> None:
    """Step 12, fix round 3 (R2): the manifest games (one manifest or several merged) of one arm pairing that record
    community files record the same hashes; else a ValueError (content edited between design calls: never pooled)."""
    by_ap: dict = {}
    for m in games:
        cf = m.get("community_files")
        if isinstance(cf, dict):
            ap = m.get("arm_pairing") or arm_pairing(m.get("arm"), m.get("against"))
            by_ap.setdefault(ap, {}).setdefault(json.dumps(cf, sort_keys=True), []).append(m.get("label"))
    for ap, seen in by_ap.items():
        if len(seen) > 1:
            firsts = "; ".join(f"{labels[0]} (+{len(labels) - 1})" for labels in seen.values())
            raise ValueError(
                f"{ap}: the manifests' games record {len(seen)} different sets of community content files ({firsts}): "
                "games of different content are never pooled; analyze each design apart"
            )


def _treated(g: dict):
    """S298: is a mined seat the treated one? By its recorded arm ("plan" / "notes" treated, "control" not; an older
    record without `arm`: its game-plan switch); None when neither is recorded."""
    arm = g.get("arm")
    if arm in ("plan", "notes", "plan_only", "full", *RELEASED_ARMS):
        return True
    if arm in ("control", "bare", "sheets", "released"):
        return False
    gp = g.get("game_plan")
    return None if gp is None else bool(gp)


def _notes_sha(g: dict) -> str | None:
    """The notes store's short hash a mined seat recorded (mine_games `connector.notes_file_sha`: the host's
    `notes_store` row, else summary.notes.file, else the trail's notes rows); None when none is recorded."""
    c = g.get("connector") or {}
    return c.get("notes_file_sha") or g.get("notes_file_sha")


def _notes_run(g: dict) -> bool:
    """A control seat of a notes-arm game: its folder label says so (the id's '_notes' word)."""
    return "_notes" in Path(str(g.get("game") or "").rsplit("/", 1)[0]).name


def _row_of(m: dict) -> dict:
    """A manifest game's plan row (an older manifest without `id`)."""
    return {
        "index": m.get("index", 0),
        "p1": m["seekers"]["player1"],
        "p2": m["seekers"]["player2"],
        "seed": m["seed"],
        "plan_seat": "p1" if m["plan_seat"] == "player1" else "p2",
        "arm": m.get("arm"),
        "against": m.get("against"),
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


def _ap(r: dict) -> str:
    """A row's arm pairing (a hand-made row without one: plan against control)."""
    return r.get("arm_pairing") or "plan_vs_control"


def _cell(r: dict) -> tuple:
    """A row's seed pair: (matchup, seed, pair id, arm pairing); a hand-made row without an id is its (matchup,
    seed). S302: the arm pairing is part of it, so two arms on one seed never share a pair."""
    return (r["matchup"], r["seed"] or 0, r.get("pair") or "", _ap(r))


def left_out(rows: list) -> dict:
    """The games without a result (no GAME OVER) and their seed pairs: left out of every paired measure."""
    games = sorted({str(r.get("label") or r.get("id") or "") for r in rows if r.get("finished") is False})
    pairs = sorted({_cell(r) for r in rows if r.get("finished") is False})
    return {"games": games, "pairs": [f"{mu} seed {sd}" for mu, sd, _p, _a in pairs]}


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
    for (mu, sd, _pid, ap), seats in sorted(cell.items()):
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
            out.append({"matchup": mu, "seed": sd, "arm_pairing": ap, "diffs": diffs})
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


def arm_pairings_of(rows: list) -> list:
    """The arm pairings the rows hold, in ARM_PAIRINGS order."""
    have = {_ap(r) for r in rows}
    return [ap for ap in ARM_PAIRINGS.values() if ap in have] + sorted(have - set(ARM_PAIRINGS.values()))


def paired_analysis(rows: list) -> dict:
    """Treated seat minus the other seat over seed pairs, per arm pairing (S302, M13: `by_arm_pairing`, each with its
    play, setup and left_out); with one arm pairing (or none) its blocks are also the result's own `play`, `setup`
    and `left_out`, as before. Play: the outcomes and quality measures overall and per matchup; the setup measures
    apart; `left_out`: the unfinished games and their pairs (in no measure)."""
    aps = arm_pairings_of(rows)
    by = {ap: _paired_block([r for r in rows if _ap(r) == ap]) for ap in aps}
    res: dict = {"arm_pairings": aps, "by_arm_pairing": by}
    if len(aps) <= 1:
        res.update(by[aps[0]] if aps else _paired_block([]))
    return res


def _paired_block(rows: list) -> dict:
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

    return {
        "play": block((*OUTCOMES, *QUALITY)),
        "setup": block(SETUP),
        "connector": block(CONNECTOR),
        "left_out": left_out(rows),
    }


AP_TEXT = {
    "plan_vs_control": "plan + notes against control",
    "notes_vs_control": "notes against control",
    "plan_vs_notes": "plan + notes against notes",
    "full_vs_bare": "full (notes, sheets, lookups) against bare",
    "full_vs_sheets": "full (notes, sheets, lookups) against sheets",
    "tuned_vs_released": "tuned (the tuned deck guide, the measured lessons) against released",
    "community_general_vs_released": "community general (today's default with the community advice) against today's "
    "default",
    "community_seeker_vs_released": "community seeker (today's default with the community advice and Seeker sections) "
    "against today's default",
    "community_deck_vs_released": "community deck (community seeker, playing the Seeker's first community deck list) "
    "against today's default",
    "community_plan_vs_released": "community plan (plan, notes and lookups with the community content inside them) "
    "against today's default",
    "community_plan_deck_vs_released": "community plan with the community deck (plan, notes and lookups with the "
    "community content, playing the Seeker's first community deck list with its advice) against today's default",
    "mstats_plan_deck_vs_released": "Malediction Stats plan with their deck (plan, notes and lookups with the "
    "Malediction Stats content, playing the Seeker's first Malediction Stats list) against today's default",
    "deck_only_vs_released": "the community deck alone (today's default playing the Seeker's first community deck "
    "list, no advice) against today's default on the box deck",
    "ranked_deck_vs_released": "the ranked deck alone (today's default playing the Seeker's first ranked deck list, no "
    "advice) against today's default on the box deck",
}


def stop_check(rows: list, outcome: str = PRIMARY, arm_pairing_name: str | None = None) -> tuple:
    """(stop, line) by the outcome stage's rule (S302, M14), for one arm pairing (`arm_pairing_name`, else the rows'
    only one; rows of several arm pairings without a name are a ValueError): no verdict under FIRST_LOOK complete seed
    pairs; from FIRST_LOOK pairs (40 games) the look on a 99% interval: stop when it is clear (the interval above or
    below zero) or when the treated seat's mean is not above zero (futility), else continue; from FINAL_LOOK pairs (80
    games) the final look on a 95% interval. The line names the arm pairing, the look, the interval and the
    verdict."""
    aps = arm_pairings_of(rows)
    if arm_pairing_name is None:
        if len(aps) > 1:
            raise ValueError(f"the rows hold {len(aps)} arm pairings ({', '.join(aps)}): name one")
        arm_pairing_name = aps[0] if aps else "plan_vs_control"
    rows = [r for r in rows if _ap(r) == arm_pairing_name]
    ds = [p["diffs"][outcome] for p in seed_pairs(rows, (outcome,)) if outcome in p["diffs"]]
    n = len(ds)
    who = f"{arm_pairing_name} ({AP_TEXT.get(arm_pairing_name, arm_pairing_name)})"
    word = "pair" if n == 1 else "pairs"
    if n < FIRST_LOOK:
        return False, (
            f"{who}, {outcome}: no verdict: {n} complete seed {word} of {FIRST_LOOK} for the look ({FIRST_LOOK - n} "
            f"more; the look is at {2 * FIRST_LOOK} games, the final one at {2 * FINAL_LOOK})"
        )
    final = n >= FINAL_LOOK
    level = 0.95 if final else 0.99
    s = summarize(ds, level)
    look = f"final look ({n} seed pairs, {2 * n} games)" if final else f"look ({n} seed pairs, {2 * n} games)"
    if s["lo"] > 0:
        stop, verdict = True, "clear, the treated seat is better: stop"
    elif s["hi"] < 0:
        stop, verdict = True, "clear, the treated seat is worse: stop"
    elif final:
        stop, verdict = True, "not clear at the final look: no difference shown"
    elif s["mean"] <= 0:
        stop, verdict = True, "stop: the treated seat's mean is not above zero (futility)"
    else:
        stop, verdict = False, f"not clear: continue to {FINAL_LOOK} pairs ({2 * FINAL_LOOK} games)"
    line = (
        f"{who}, {outcome}, {look}: {s['mean']:+.2f} per game (SE {s['se']:.2f}, {round(level * 100)}% interval "
        f"[{s['lo']:+.2f}, {s['hi']:+.2f}], {n} complete seed pairs): {verdict}"
    )
    return stop, line


def stop_lines(rows: list, outcome: str = PRIMARY) -> list:
    """stop_check per arm pairing the rows hold: [(arm pairing, stop, line)]."""
    return [(ap, *stop_check(rows, outcome, ap)) for ap in arm_pairings_of(rows) or ["plan_vs_control"]]


def _fmt(s: dict) -> str:
    if s["mean"] is None:
        return "n/a"
    if s["se"] is None:
        return f"{s['mean']:+.2f} (1 pair)"
    return f"{s['mean']:+.2f} (SE {s['se']:.2f}, 95% [{s['lo']:+.2f}, {s['hi']:+.2f}], n {s['n']})"


SCALE_NOTE = (
    f"{', '.join(ZERO_SUM)}: the treated seat's lead per game (the mean of the pair's two games); the rest: the "
    "treated seat minus the other seat. Board facts, the handbook and the engine fixes reach every seat."
)


def _block_text(res: dict, title: str) -> list:
    lines = []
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
    for part, head in (
        ("play", f"Play: {title}"),
        ("setup", "Setup, scored apart"),
        ("connector", "Connector use, scored apart"),
    ):
        if part not in res:
            continue
        b = res[part]
        lines.append(f"{head} ({b['seed_pairs']} seed pairs)")
        for k, s in b["overall"].items():
            lines.append(f"  {k}: {_fmt(s)}")
        for mu, row in b["by_matchup"].items():
            lines.append(f"  {mu}:")
            for k, s in row.items():
                lines.append(f"    {k}: {_fmt(s)}")
    return lines


def _title(ap: str) -> str:
    treated, _, other = ap.partition("_vs_")
    return f"{treated} seat minus {other} seat"


def analysis_text(res: dict) -> str:
    lines = [SCALE_NOTE]
    by = res.get("by_arm_pairing")
    if not by:
        return "\n".join(lines + _block_text(res, "plan seat minus control seat"))
    for ap in res.get("arm_pairings") or list(by):
        if len(by) > 1:
            lines.append(f"=== {ap}: {AP_TEXT.get(ap, ap)}")
        lines += _block_text(by[ap], _title(ap))
    return "\n".join(lines)


def _load_manifests(paths) -> dict | None:
    """One manifest, or several merged (their games; the designs listed): None without any."""
    if not paths:
        return None
    if isinstance(paths, str | Path):
        paths = [paths]
    games, designs = [], []
    for p in paths:
        m = json.loads(Path(p).read_text(encoding="utf-8"))
        games += m.get("games") or []
        designs.append(m.get("design"))
    ids = [g.get("id") or game_id(_row_of(g)) for g in games]
    twice = sorted({i for i in ids if ids.count(i) > 1})
    if twice:
        raise ValueError(f"the manifests give one game id twice: {', '.join(twice[:5])}")
    return {"games": games, "designs": designs}


def _load_games(mined_path: str) -> list:
    mined = json.loads(Path(mined_path).read_text(encoding="utf-8"))
    return mined["games"] if isinstance(mined, dict) else mined


def _load_rows(mined_path: str, manifest_path=None, games=None) -> list:
    games = _load_games(mined_path) if games is None else games
    return analysis_rows(games, _load_manifests(manifest_path))


# --- S318 (fix round 7): measures of behaviour, so a batch is judged without the lead's 60 seed pairs ---------------

BEHAVIOUR_KINDS_SHOWN = 8  # the decision kinds listed by name (most decisions first); the rest in one line


def behaviour_analysis(rows: list, games: list) -> dict:
    """Per arm pairing, from the mined games' `behaviour` and `connector` (mine_games S318):
    (a) divergence: for each seed pair and each seat seen treated in one game and not in its twin, the seat's
    decisions walked in order while the board it saw is the same in both games (the position hash); the share of those
    decisions where its answer differs (overall and per decision kind); and per arm the share of all its decisions
    that are the built-in bot's first choice (decisions.jsonl records no menu order), with the paired difference;
    (b) per-note uptake: each timed note shown with a `favours`: how often the next act took what it favours;
    (c) notes shown per round: the mean count per treated seat-game by round.
    A pair with an unfinished game is left out, as in every other measure."""
    by_key = {}
    for g in games:
        folder = Path(str(g.get("game") or "").rsplit("/", 1)[0]).name
        by_key[(folder, g.get("seat"))] = g
    out: dict = {}
    for ap in arm_pairings_of(rows):
        rs = [r for r in rows if _ap(r) == ap and not r.get("missing")]
        bad = {_cell(r) for r in rs if r.get("finished") is False}
        cells: dict = {}
        for r in rs:
            if _cell(r) in bad:
                continue
            cells.setdefault(_cell(r), {}).setdefault(r["seat"], {})["plan" if r["plan"] else "ctrl"] = by_key.get(
                (r["label"], r["seat"])
            )
        same = diff = 0
        kinds: dict = collections.defaultdict(lambda: [0, 0])
        first = {"plan": [0, 0], "ctrl": [0, 0]}
        first_kind: dict = collections.defaultdict(lambda: {"plan": [0, 0], "ctrl": [0, 0]})
        first_d: list = []
        for seats in cells.values():
            for side in seats.values():
                a, b = side.get("plan"), side.get("ctrl")
                fa = fb = None
                for k, g in (("plan", a), ("ctrl", b)):
                    seq = ((g or {}).get("behaviour") or {}).get("decisions") or []
                    fs = [x[3] for x in seq if x[3] is not None]
                    first[k][0] += sum(fs)
                    first[k][1] += len(fs)
                    for x in seq:
                        if x[3] is not None:
                            first_kind[x[0]][k][0] += int(bool(x[3]))
                            first_kind[x[0]][k][1] += 1
                    if fs:
                        if k == "plan":
                            fa = sum(fs) / len(fs)
                        else:
                            fb = sum(fs) / len(fs)
                if fa is not None and fb is not None:
                    first_d.append(fa - fb)
                sa = ((a or {}).get("behaviour") or {}).get("decisions") or []
                sb = ((b or {}).get("behaviour") or {}).get("decisions") or []
                for x, y in zip(sa, sb, strict=False):
                    if x[1] != y[1]:
                        break  # the boards no longer match: nothing after this is the same situation
                    same += 1
                    kinds[x[0]][0] += 1
                    if x[2] != y[2]:
                        diff += 1
                        kinds[x[0]][1] += 1
        uptake: dict = collections.defaultdict(lambda: [0, 0, 0])  # id -> [shown, with favours and an act, took]
        per_round: dict = collections.defaultdict(list)
        treated_games = 0
        for seats in cells.values():
            for side in seats.values():
                g = side.get("plan")
                if not g:
                    continue
                treated_games += 1
                c = g.get("connector") or {}
                for t in c.get("notes_timed") or []:
                    u = uptake[str(t.get("id"))]
                    u[0] += 1
                    if t.get("took") is not None:
                        u[1] += 1
                        u[2] += int(bool(t["took"]))
                for rnd, n in (c.get("notes_per_round") or {}).items():
                    per_round[str(rnd)].append(n)
        out[ap] = {
            "matched_decisions": same,
            "diverged": diff,
            "diverged_share": round(diff / same, 3) if same else None,
            "by_kind": {
                k: {"matched": v[0], "diverged": v[1], "share": round(v[1] / v[0], 3) if v[0] else None}
                for k, v in sorted(kinds.items(), key=lambda kv: -kv[1][0])
            },
            "first_choice": {
                k: {"of": v[1], "share": round(v[0] / v[1], 3) if v[1] else None} for k, v in first.items()
            },
            "first_choice_diff": summarize(first_d),
            # the same per decision kind (a board-independent read: the twins' boards part at the first placement)
            "first_choice_by_kind": {
                kd: {
                    k: {"of": v[k][1], "share": round(v[k][0] / v[k][1], 3) if v[k][1] else None}
                    for k in ("plan", "ctrl")
                }
                for kd, v in sorted(first_kind.items(), key=lambda kv: -(kv[1]["plan"][1] + kv[1]["ctrl"][1]))
            },
            "uptake": {
                i: {"shown": v[0], "judged": v[1], "took": v[2], "share": round(v[2] / v[1], 3) if v[1] else None}
                for i, v in sorted(uptake.items(), key=lambda kv: (-kv[1][0], kv[0]))
            },
            "notes_per_round": {
                r: round(sum(xs) / treated_games, 2) if treated_games else None
                for r, xs in sorted(per_round.items(), key=lambda kv: (len(kv[0]), kv[0]))
            },
            "treated_games": treated_games,
            "mechanism": mechanism_diffs(cells),  # S323
        }
    return out


# S323: a mine_games `mechanism` count missing for a seat-game reads 0 when its key starts with one of these (a skill
# the Seeker never used in that game); any other key must be in both games
MECH_ZERO_PREFIXES = ("seeker_skill:",)


def mechanism_diffs(cells: dict) -> dict:
    """S323: per mine_games `mechanism` count, treated minus other: for each seed pair and each seat seen treated in
    one game and not in its twin, the seat's count treated minus its count as the other seat, averaged over the
    pair's seats; summarised over the pairs (n = pairs). Beside it the plain means over the treated and the other
    seat-games with their n. A count None (not available) leaves that seat out for it."""
    per: dict = collections.defaultdict(list)
    sides: dict = collections.defaultdict(lambda: {"plan": [], "ctrl": []})
    for seats in cells.values():
        pair: dict = collections.defaultdict(list)
        for side in seats.values():
            ma = ((side.get("plan") or {}).get("mechanism")) or None
            mb = ((side.get("ctrl") or {}).get("mechanism")) or None
            for k, m in (("plan", ma), ("ctrl", mb)):
                for key, v in (m or {}).items():
                    if isinstance(v, int | float) and not isinstance(v, bool):
                        sides[key][k].append(v)
            if not isinstance(ma, dict) or not isinstance(mb, dict):
                continue
            for key in sorted(set(ma) | set(mb)):
                zero = 0 if key.startswith(MECH_ZERO_PREFIXES) else None
                a, b = ma.get(key, zero), mb.get(key, zero)
                if isinstance(a, int | float) and isinstance(b, int | float):
                    pair[key].append(a - b)
        for key, ds in pair.items():
            per[key].append(sum(ds) / len(ds))
    out = {}
    for key in sorted(set(per) | set(sides)):
        t, o = sides[key]["plan"], sides[key]["ctrl"]
        out[key] = {
            "diff": summarize(per.get(key, [])),
            "treated": round(sum(t) / len(t), 3) if t else None,
            "n_treated": len(t),
            "other": round(sum(o) / len(o), 3) if o else None,
            "n_other": len(o),
        }
    return out


def behaviour_text(beh: dict) -> str:
    """The `analyze` text's own heading for behaviour_analysis."""
    lines = ["", "Behaviour (decisions and notes; read without the lead)"]
    for ap, b in beh.items():
        lines.append(f"  {ap} ({AP_TEXT.get(ap, ap)}):")
        sh = b["diverged_share"]
        lines.append(
            f"    (a) twin divergence: {b['diverged']} of {b['matched_decisions']} decisions made on the same board "
            f"differ ({'n/a' if sh is None else f'{sh:.1%}'})"
        )
        ks = list(b["by_kind"].items())
        for k, v in ks[:BEHAVIOUR_KINDS_SHOWN]:
            share = "n/a" if v["share"] is None else f"{v['share']:.1%}"
            lines.append(f"        {k}: {v['diverged']} of {v['matched']} ({share})")
        if len(ks) > BEHAVIOUR_KINDS_SHOWN:
            rest = ks[BEHAVIOUR_KINDS_SHOWN:]
            lines.append(
                f"        {len(rest)} other kinds: {sum(v['diverged'] for _k, v in rest)} of "
                f"{sum(v['matched'] for _k, v in rest)}"
            )
        fc = b["first_choice"]

        def pct(x):
            return "n/a" if x is None else f"{x:.1%}"

        lines.append(
            f"    (a) the bot's first choice: treated {pct(fc['plan']['share'])} of {fc['plan']['of']}, other seat "
            f"{pct(fc['ctrl']['share'])} of {fc['ctrl']['of']}; paired difference {_fmt(b['first_choice_diff'])}"
        )
        for k, v in list(b.get("first_choice_by_kind", {}).items())[:BEHAVIOUR_KINDS_SHOWN]:
            lines.append(
                f"        {k}: treated {pct(v['plan']['share'])} of {v['plan']['of']}, other {pct(v['ctrl']['share'])} "
                f"of {v['ctrl']['of']}"
            )
        if b["uptake"]:
            lines.append("    (b) note uptake (timed notes with `favours`: the next act took what the note favours):")
            for i, v in b["uptake"].items():
                took = f"{v['took']} of {v['judged']} ({pct(v['share'])})" if v["judged"] else "not judged"
                lines.append(f"        {i}: shown {v['shown']}, took {took}")
        else:
            lines.append("    (b) note uptake: no timed note shown")
        npr = b["notes_per_round"]
        lines.append(
            f"    (c) notes shown per round, mean per treated seat-game ({b['treated_games']}): "
            + (", ".join(f"R{r} {n}" for r, n in npr.items()) if npr else "none")
        )
        mech = b.get("mechanism") or {}
        if mech:
            lines.append(
                "    (d) mechanism counts (mine_games `mechanism`; the same seat across the pair's two games):"
            )
            for k, v in mech.items():
                d = v["diff"]
                diff = (
                    f"{d['mean']:+.2f} (n {d['n']} pair{'' if d['n'] == 1 else 's'})" if d["n"] else "n/a (n 0 pairs)"
                )
                lines.append(
                    f"        {k}: treated minus other {diff}; treated mean {v['treated']} (n {v['n_treated']}), "
                    f"other {v['other']} (n {v['n_other']})"
                )
    return "\n".join(lines)


# --- (2026-12-26) the delivery check: did each pilot get its handbook, and did any reply go to a file? -----------


def delivery_check(man: dict | None, mined: list) -> list:
    """Per manifest game and seat: the brief found and whether it carries a handbook (its length and hash), whether
    that hash is the one recorded at design (`handbooks`) and the one the seat's server serves now (seat_handbook);
    from the mined seat (mine_games connector), the replies over 30,000 characters and the longest. Without a
    manifest: the mined seats' reply counts only."""
    by = {}
    for g in mined:
        folder = Path(str(g.get("game") or "").rsplit("/", 1)[0]).name
        by[(folder, g.get("seat"))] = g.get("connector") or {}
    out = []
    games = (man or {}).get("games") or []
    if not games:
        for (folder, seat), c in sorted(by.items(), key=lambda kv: (kv[0][0], str(kv[0][1]))):
            out.append({"label": folder, "seat": seat, "replies_over_30000": c.get("replies_over_30000"),
                        "largest_reply": c.get("largest_reply"),
                        **({"community_chars": c["community_chars"]} if c.get("community_chars") is not None
                           else {})})  # fmt: skip
        return out
    for g in games:
        for s in ("player1", "player2"):
            row = {"label": g.get("label"), "seat": s}
            path = (g.get("briefs") or {}).get(s)
            text = None
            if path and Path(path).is_file():
                text = embedded_handbook(Path(path).read_text(encoding="utf-8"))
                row["brief"] = "found"
            else:
                row["brief"] = "none recorded" if not path else "missing"
            got = handbook_facts(text)
            rec = (g.get("handbooks") or {}).get(s) or {}
            try:
                now = handbook_facts(seat_handbook(g, s))
            except Exception as e:  # an old manifest whose arguments no longer parse
                now = {"chars": None, "sha256": None, "error": str(e)}
            row.update(
                {
                    "embedded": text is not None,
                    "chars": got["chars"],
                    "sha256": got["sha256"],
                    "matches_design": bool(got["sha256"]) and got["sha256"] == rec.get("sha256"),
                    "matches_server": bool(got["sha256"]) and got["sha256"] == now.get("sha256"),
                    "server_chars": now.get("chars"),
                }
            )
            if isinstance(g.get("decks"), dict):
                # S393: a deck seat's brief names its list (DECK_LIST_HEAD) and carries its advice exactly when the arm
                # shows it; a box-deck seat's brief has neither
                row.update(deck_delivery(g, s, text))
            c = by.get((g.get("label"), s))
            row["mined"] = c is not None
            row["replies_over_30000"] = (c or {}).get("replies_over_30000")
            row["largest_reply"] = (c or {}).get("largest_reply")
            if (c or {}).get("community_chars") is not None:
                # Step 12: the characters of community content this seat was shown in its replies
                row["community_chars"] = c["community_chars"]
            out.append(row)
    return out


def deck_delivery(game: dict, seat: str, handbook: str | None) -> dict:
    """S393: the delivery check's deck fields of one seat: `deck` (its list's name, or None: its box deck),
    `deck_list_in_brief` / `list_advice_in_brief` (DECK_LIST_HEAD / LIST_ADVICE_HEAD in the brief's handbook; None
    without one) and `deck_ok`: the list named for a deck seat, its advice there exactly when the design shows it
    (`advice` and advice lines for the list), neither for a box-deck seat."""
    import core as C

    d = (game.get("decks") or {}).get(seat)
    if handbook is None:
        return {
            "deck": (d or {}).get("name"),
            "deck_list_in_brief": None,
            "list_advice_in_brief": None,
            "deck_ok": False,
        }
    has_list, has_advice = DECK_LIST_HEAD in handbook, LIST_ADVICE_HEAD in handbook
    if d is None:
        ok = not has_list and not has_advice
    else:
        want = bool(d.get("advice", True)) and bool(C._list_advice(game["seekers"][seat], d["cards"]))
        ok = has_list and has_advice == want
    return {
        "deck": (d or {}).get("name"),
        "deck_list_in_brief": has_list,
        "list_advice_in_brief": has_advice,
        "deck_ok": ok,
    }


def delivery_text(rows: list) -> str:
    """The `analyze` text's delivery section."""
    lines = ["", "Delivery (the handbook in each brief; replies over 30,000 characters)"]
    if not rows:
        return "\n".join([*lines, "  none"])
    for r in rows:
        if "embedded" in r:
            hb = f"brief {r['brief']}, handbook {'embedded' if r['embedded'] else 'NOT embedded'}" + (
                f" ({r['chars']} chars, sha {str(r['sha256'])[:12]}; design "
                f"{'match' if r['matches_design'] else 'MISMATCH'}, server "
                f"{'match' if r['matches_server'] else 'MISMATCH'})"
                if r["embedded"]
                else ""
            )
        else:
            hb = "no manifest"
        rep = (
            f"replies over 30,000: {r['replies_over_30000']}, largest {r['largest_reply']}"
            if r.get("replies_over_30000") is not None
            else "replies: not mined"
        )
        if "deck_ok" in r:
            # S393: the deck list (and its advice) in the brief
            hb += (
                f"; deck {r['deck'] or 'box'}: list in brief {'yes' if r['deck_list_in_brief'] else 'no'}, advice "
                f"{'yes' if r['list_advice_in_brief'] else 'no'} ({'as designed' if r['deck_ok'] else 'NOT AS DESIGNED'})"
            )
        cc = r.get("community_chars")
        if isinstance(cc, dict):
            # Step 12: the community text shown in the game (start block, round lines, plays, matchups, notes)
            rep += (
                f"; community text {cc.get('total', 0)} chars ("
                + ", ".join(f"{k} {cc.get(k, 0)}" for k in COMMUNITY_CHAR_PARTS)
                + ")"
            )
        lines.append(f"  {r['label']} {r['seat']}: {hb}; {rep}")
    return "\n".join(lines)


# Step 12: the parts of mine_games' `community_chars` the delivery text names
COMMUNITY_CHAR_PARTS = ("start", "round_lines", "combos", "matchups", "notes")


# --- S302 (B3, minor 14): the run folder: the frozen notes copy and the ledger of design calls ---------------------

LEDGER_FILE = "designs.json"  # in --workdir-base: every design call of the run (indexes, pairings, ports, seeds)


def read_ledger(run_dir) -> list:
    p = Path(run_dir) / LEDGER_FILE
    if not p.is_file():
        return []
    data = json.loads(p.read_text(encoding="utf-8"))
    return data if isinstance(data, list) else []


def freeze_notes(notes_file: str, run_dir) -> dict:
    """The notes store checked (cli.notes_store_facts) and copied into the run folder as `notes_<sha16>.json`,
    read-only (an existing copy of the same hash is kept); every game of the run reads that copy. Returns the facts,
    with `path` the copy and `source` the file given."""
    import os
    import stat

    import cli  # noqa: PLC0415

    facts = cli.notes_store_facts(notes_file)
    d = Path(run_dir)
    d.mkdir(parents=True, exist_ok=True)
    copy = d / f"notes_{facts['sha']}.json"
    raw = Path(notes_file).read_bytes()
    import hashlib

    if hashlib.sha256(raw).hexdigest() != facts["sha256"]:
        raise ValueError(f"the notes file {notes_file} changed while it was read: run design again")
    if copy.is_file():
        if hashlib.sha256(copy.read_bytes()).hexdigest() != facts["sha256"]:
            raise ValueError(f"{copy} exists and is not a copy of {notes_file}: remove it or use another run folder")
    else:
        copy.write_bytes(raw)
        os.chmod(copy, stat.S_IREAD | stat.S_IRGRP | stat.S_IROTH)
    return {**facts, "path": str(copy), "source": str(notes_file)}


def freeze_deck_file(deck_file, run_dir) -> dict:
    """S393: the ranked_deck arm's deck list file copied into the run folder as `<stem>_<sha16>.json`, read-only (an
    existing copy of the same hash is kept), so every game of the run reads the lists the design read. A missing file
    is a ValueError naming it. Returns {path (the copy), source, sha256, sha}."""
    import hashlib
    import os
    import stat

    src = Path(deck_file)
    if not src.is_file():
        raise ValueError(
            f"no deck list file {src}: the ranked_deck arm reads each Seeker's first list from it (the shape of "
            f"{COMMUNITY_DECKS_NAME}; --deck-file names another)"
        )
    raw = src.read_bytes()
    sha256 = hashlib.sha256(raw).hexdigest()
    d = Path(run_dir)
    d.mkdir(parents=True, exist_ok=True)
    copy = d / f"{src.stem}_{sha256[:16]}.json"
    if copy.is_file():
        if hashlib.sha256(copy.read_bytes()).hexdigest() != sha256:
            raise ValueError(f"{copy} exists and is not a copy of {src}: remove it or use another run folder")
    else:
        copy.write_bytes(raw)
        os.chmod(copy, stat.S_IREAD | stat.S_IRGRP | stat.S_IROTH)
    return {"path": str(copy), "source": str(src), "sha256": sha256, "sha": sha256[:16]}


def _same_ap(e: dict, ap: str | None) -> bool:
    """S321: a ledger entry of arm pairing `ap` (an entry without one: every arm pairing's)."""
    return ap is None or e.get("arm_pairing", ap) == ap


def _design_bases(args, ledger: list, ap: str | None = None) -> tuple:
    """(index_base, pairing_base) of this design call: as given, else after every earlier call of the run (the
    ledger); an index, pairing or port of an earlier call given again is a ValueError. S321: the pairings (and so the
    seeds) count within the arm pairing `ap`: a second arm pairing in the run replays the first one's seeds."""
    idx = [i for e in ledger for i in e.get("indexes") or []]
    pairings = [i for e in ledger if _same_ap(e, ap) for i in e.get("pairings") or []]
    ib = args.index_base if args.index_base is not None else (max(idx) + 1 if idx else 0)
    pb = args.pairing_base if args.pairing_base is not None else (max(pairings) + 1 if pairings else 0)
    return ib, pb


def _check_against_ledger(man: dict, rows: list, ledger: list, ap: str | None = None) -> None:
    used_idx = {i for e in ledger for i in e.get("indexes") or []}
    used_ports = {i for e in ledger for i in e.get("ports") or []}
    used_pairings = {i for e in ledger if _same_ap(e, ap) for i in e.get("pairings") or []}
    clash = []
    if again := sorted({r["index"] for r in rows} & used_idx):
        clash.append(f"game indexes {again[0]}-{again[-1]}")
    if again := sorted({g["port"] for g in man["games"]} & used_ports):
        clash.append(f"ports {again[0]}-{again[-1]}")
    if again := sorted({r["pairing"] for r in rows} & used_pairings):
        clash.append(f"pairings {', '.join(map(str, again))}")
    if clash:
        raise ValueError(
            f"an earlier design call of this run ({LEDGER_FILE} in the run folder) has these already: "
            f"{'; '.join(clash)}; leave out --index-base / --pairing-base, or choose others"
        )


def _run_measurement(args) -> int:
    """`design`, `analyze` and `stop`."""
    if args.cmd == "design":
        # S302 (B3): both treated arms need the frozen notes store; it is copied into the run folder (--workdir-base).
        # The community arms show no notes to either seat: they take none (S393: nor the deck-only arms)
        community = args.arm in NO_NOTES_ARMS
        if args.deck_file is not None and args.arm != "ranked_deck":
            raise ValueError("--deck-file names the ranked_deck arm's lists: leave it out for --arm " + str(args.arm))
        if community and args.notes_file:
            raise ValueError(f"--arm {args.arm} shows no notes: leave out --notes-file")
        if not community and not args.notes_file:
            raise ValueError(
                f"--arm {args.arm} needs --notes-file FILE: the treated seat is shown the notes (the store is copied "
                "into the run folder and every game reads the copy)"
            )
        missing = [n for n, v in (("--token-dir", args.token_dir), ("--workdir-base", args.workdir_base)) if v is None]
        if missing:
            raise ValueError(
                f"{' and '.join(missing)} {'is' if len(missing) == 1 else 'are'} required: each game needs its own "
                "token file and game folder (--token-dir DIR --workdir-base DIR); --workdir-base is the run folder"
            )
        ap = arm_pairing(args.arm, args.against)
        ledger = read_ledger(args.workdir_base)
        ib, pb = _design_bases(args, ledger, ap if args.replay_seeds else None)
        used = set()
        for f in args.used_seeds or []:
            used |= read_used_seeds(f)
        # S321: with --replay-seeds, only this arm pairing's own seeds are refused: another arm pairing of the run is
        # replayed on the same seeds (full vs bare, then full vs sheets); without it every seed of the run is refused
        own = ap if args.replay_seeds else None
        used |= {sd for e in ledger if _same_ap(e, own) for sd in e.get("seeds") or []}
        rows = design(
            [parse_design_pairing(t) for t in args.pairings],
            args.seeds,
            seed=SEED_BASE if args.seed is None else args.seed,
            index_base=ib,
            pairing_base=pb,
            used=used,
            stride=args.seed_stride,
        )
        notes = None if community else freeze_notes(args.notes_file, args.workdir_base)
        # S393: the ranked lists are read from a frozen copy in the run folder
        deck = (
            freeze_deck_file(args.deck_file or RANKED_DECKS_PATH, args.workdir_base)
            if args.arm == "ranked_deck"
            else None
        )
        man = manifest(
            rows,
            args.lessons_dir,
            brief_dir=args.brief_dir,
            token_dir=args.token_dir,
            workdir_base=args.workdir_base,
            port_base=args.port_base,
            arm=args.arm,
            against=args.against,
            notes_file=notes["path"] if notes else None,
            notes_info=notes,
            **({"deck_file": deck["path"], "deck_info": deck} if deck else {}),
        )
        _check_against_ledger(man, rows, ledger, ap if args.replay_seeds else None)
        # S406: which code, content and pilot model played the run (eval_index.py reads it)
        man = {"run": run_block(man, pilot_model=args.pilot_model), **man}
        if args.brief_dir is not None:
            write_briefs(man, args.brief_dir, args.repo)
        text = json.dumps(man, indent=1)
        if args.manifest:
            Path(args.manifest).write_text(text + "\n", encoding="utf-8", newline="\n")
            ledger.append(
                {
                    "manifest": str(args.manifest),
                    "arm_pairing": ap,
                    "indexes": [r["index"] for r in rows],
                    "pairings": sorted({r["pairing"] for r in rows}),
                    "ports": [g["port"] for g in man["games"]],
                    "seeds": sorted({r["seed"] for r in rows}),
                    "notes_sha256": notes["sha256"] if notes else None,
                }
            )
            lp = Path(args.workdir_base) / LEDGER_FILE
            lp.parent.mkdir(parents=True, exist_ok=True)  # (the community arms freeze no notes there first)
            lp.write_text(json.dumps(ledger, indent=1) + "\n", encoding="utf-8", newline="\n")
            head = [*man["pairings"], f"arm pairing: {ap} ({AP_TEXT[ap]})"]
            if notes:
                head.append(
                    f"notes: {notes['path']} (copy of {notes['source']}), sha256 {notes['sha256']}, {notes['live']} "
                    f"live play notes of {notes['notes']}"
                )
            else:
                head.append("notes: none (the community and deck-only arms show no notes)")
            for k, d in (man["design"].get("decks") or {}).items():
                # S393: the list each treated Seeker plays
                head.append(f"deck: {k} plays {d['name']} ({d['file']}, sha256 {d['sha256'][:16]})")
            if deck:
                head.append(f"deck file: {deck['path']} (copy of {deck['source']}), sha256 {deck['sha256']}")
            if args.lessons_dir is not None:
                head.append("NOTE: " + ORDER_NOTE)
            print("\n".join(head))
            for g in man["games"]:
                print(f"#{g['index']:03d} {g['label']} treated seat {g['plan_seat']}\n    {g['command']}")
        else:
            print(text)
    elif args.cmd == "analyze":
        games = _load_games(args.mined)
        rows = _load_rows(args.mined, args.manifest, games)
        res = paired_analysis(rows)
        res["behaviour"] = behaviour_analysis(rows, games)  # S318
        res["delivery"] = delivery_check(_load_manifests(args.manifest), games)  # (2026-12-26)
        print(
            json.dumps(res, indent=1)
            if args.json
            else analysis_text(res) + behaviour_text(res["behaviour"]) + delivery_text(res["delivery"])
        )
    else:
        rows = _load_rows(args.mined, args.manifest)
        lo = left_out(rows)
        if lo["games"]:
            print(
                f"left out (no GAME OVER): {len(lo['games'])} game(s), {len(lo['pairs'])} seed pair(s): "
                + ", ".join(lo["games"])
            )
        for _ap_name, _stop, line in stop_lines(rows, args.outcome):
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
        "--arm",
        default="plan",
        choices=ARMS,
        help="what the treated seat gets: plan (plan + notes), notes (no plan), full (notes, sheet, lookups), tuned "
        "(the tuned deck guide and the notes), community_general or community_seeker (today's default with the "
        "community advice; no notes), community_deck (community_seeker playing the Seeker's first community list), "
        "community_plan (plan, notes and lookups with the community content inside them), community_plan_deck "
        "(community_plan playing the Seeker's first community list with its advice; --notes-file), mstats_plan_deck "
        "(community_plan_deck with the Malediction Stats content set; --notes-file), deck_only (the "
        "released seat playing the Seeker's first community list, no advice), ranked_deck (the released seat playing "
        "the Seeker's first list of ranked_decks.json, no advice)",
    )
    dz.add_argument(
        "--deck-file",
        default=None,
        help="S393, --arm ranked_deck: the file of the ranked lists (default scripts/agent_bridge/ranked_decks.json; "
        "the shape of community_decks.json); copied read-only into --workdir-base, its hash in the manifest",
    )
    dz.add_argument(
        "--against",
        default="control",
        choices=AGAINST,
        help="what the other seat gets: control (nothing; default), notes (--arm plan), bare or sheets (--arm full), "
        "released (--arm tuned, community_general, community_seeker, community_deck, community_plan, "
        "community_plan_deck, mstats_plan_deck, deck_only, ranked_deck)",
    )
    dz.add_argument(
        "--notes-file",
        default=None,
        help="the notes store the treated seat is shown (required, but the community arms other than community_plan, "
        "community_plan_deck and mstats_plan_deck, and deck_only and ranked_deck, take none); copied into "
        "--workdir-base, its hash in "
        "the manifest",
    )
    dz.add_argument(
        "--seed-stride",
        type=int,
        default=SEED_STRIDE,
        help=f"S323: the seed step between pairings (default {SEED_STRIDE}; 1 with --seeds 1: one seed per pairing, "
        "consecutive)",
    )
    dz.add_argument(
        "--replay-seeds",
        action="store_true",
        help="S321: play the seeds an earlier design call of this run (another arm pairing) played, in its pairing "
        "order; this arm pairing's own seeds are still refused",
    )
    dz.add_argument(
        "--used-seeds",
        default=None,
        nargs="+",
        help="files of seeds played before (a manifest, mine_games output or a list): none of them is used again",
    )
    dz.add_argument(
        "--pilot-model",
        default=None,
        help="S406: the model that pilots the seats (recorded in the manifest's run block; default unrecorded)",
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
        # design: default after the run's earlier design calls (designs.json in --workdir-base); the others 0
        q.add_argument(
            "--index-base",
            type=int,
            default=None if q is dz else 0,
            help="the first game's index (games planned so far)",
        )
        q.add_argument(
            "--pairing-base",
            type=int,
            default=None if q is dz else 0,
            help="the first pairing's number (pairings so far)",
        )
    for q in (p, r, m, a):
        q.add_argument("--lessons", action="store_true", help="the lessons on the seat with the game plan")
        q.add_argument("--json", action="store_true", help="the header and the rows as JSON, each with its arguments")
    for name, hlp in (
        ("analyze", "the paired analysis, per arm pairing"),
        ("stop", f"the stop rule's verdict per arm pairing at {FIRST_LOOK} or {FINAL_LOOK} seed pairs"),
    ):
        q = sub.add_parser(name, help=hlp)
        q.add_argument("mined", help="mine_games.py --json output of the games so far")
        q.add_argument(
            "--manifest", default=None, nargs="+", help="the run's manifest(s) (design --manifest; one per call)"
        )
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
