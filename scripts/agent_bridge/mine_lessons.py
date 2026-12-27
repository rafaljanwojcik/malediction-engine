"""Offline lessons miner: candidate lessons measured from both seats' records, a notes store with computed evidence,
and the deterministic pick of notes for one game. No model calls; the data it reads and writes stays local.

    python scripts/agent_bridge/mine_lessons.py candidates mined.json --manifest run.json --out candidates.json
    python scripts/agent_bridge/mine_lessons.py attach notes.json candidates.json
    python scripts/agent_bridge/mine_lessons.py select notes.json --candidates candidates.json --own liena \
        --enemy jonru --auto-effects [--live deck_clock_favours_me] [--limit 5] [--max-chars 800]
    python scripts/agent_bridge/mine_lessons.py check notes.json
    python scripts/agent_bridge/mine_lessons.py tags --seeker jonru

`mined.json` is `mine_games.py --json` output: one entry per seat-game (both seats of a two-agent game, the plan seat and
the control seat alike). A candidate is a condition on a seat-game (`carriers_lost_0`, `own_seeker_defeated`, ...)
measured in a scope (`all`, `own:<Seeker>`, `enemy:<Seeker>`, `matchup:<own>~<enemy>`): the seat-games with and without
it, the win rate and the mean mastery lead of each side, the difference with a 95% interval, and a mark: "strong" when
each side has at least STRONG_MIN seat-games and the interval excludes zero, else "weak"; "descriptive" for a condition
that ends the game (a deck-out), whose win rate says nothing. Candidate id: `<condition>@<scope>`.

Pairs (notes picked together interact): for every two strong candidates (of different conditions) whose populations
overlap, the seat-games in each of
the four cells (both conditions true, only the first, only the second, neither: in the order of `pair_key`), each cell
[seat-games, wins, sum of mean lead]. Which cell is the "both" cell of two notes depends on their signs (a "-" note
favours its condition false), so a pair is stored when at least one cell has `pair_min` seat-games (the threshold is
recorded in the output); `select` counts a pair as tested only when the cell of the two notes' favoured states holds
`pair_min`, else it is "untested". S306: PAIR_MIN = 3 (a matchup has only 14-16 games, so 5 left most pairs untested);
`attach` and `attach-games` write PAIR_MIN into the store as its `pair_min`. A picked note keeps at most UNTESTED_MAX
(2) untested partners of its scope class, and a new note may have at most UNTESTED_MAX such partners.

Notes store (one JSON file, local, never committed): {"notes": [note, ...]}. A note:
  id, text (<= TEXT_MAX characters, written by a person or a reviewing agent, never by this tool; phrased as a measured
  fact; may hold the placeholders {wr_with} {wr_without} {n_with} {n_without} {n} {lead_with} {lead_without}, filled
  from the evidence when shown, so its numbers are never typed by hand), keys {own: Seeker or "any", enemy: Seeker or
  "any", effects: [effect tags, bare or "own:"/"enemy:" prefixed]}, candidate (one candidate id), sign ("+": the note's
  favoured state is the condition true; "-": the condition false), optional when (a live condition tag the connector
  must find true), kind ("play" | "connector": connector notes are never shown to the playing agent), status ("live" |
  "retired"), and evidence (filled by `attach` from the named candidate only: never typed, never summed across notes).
  S298: optional `at` (AT_KEYS: "bid", "claim", "deploy"): the note is a decision-time fact, shown at that decision
  and never in the plan-time pick; S318: optional `when` {"decision": [DECISION_KINDS], "rounds": [lo, hi], "cond":
  [tags]}: the note is shown at a decision of a listed kind in those rounds while each cond tag holds (never in the
  plan-time pick), and optional `favours` {"match"|"avoid": regex} for the uptake measure; optional `keys.pair` [a,
  b] (either seat of the two Seekers matches); `source: "old"`
  (carried over from the old shared lessons file by `import-old`: weak evidence, no candidate, never refreshed by
  `attach`). `attach` also copies the pairs between the notes' candidates into the store (`pairs`, `pair_min`), so a
  notes file is a whole snapshot that `select` reads alone.

    python scripts/agent_bridge/mine_lessons.py import-old lessons.json --verdicts verdicts.txt --store notes.json

S300: a note may rest on its own listed games instead of a candidate (`source: "games"`): `for_games` /
`against_games` (seat-game tags "<game number>p<seat>", e.g. "096p1"), `games_checked` (how many games the reader went
through) and `games_seeker` (the Seeker whose seat the tags name). `attach-games` computes its evidence from mined.json
(never typed): the seat-games for and against (a tag of another Seeker's seat, an unknown tag, or a game in both lists
is left out and listed), the win rate of each side, the support for/(for+against) and its Wilson lower bound; "strong"
when that bound is above one half; `gain_lo` = the bound minus one half (the rank). A note the games turn against
(support at most one half over RETIRE_MIN games or more) is retired. Optional `needs_own` / `needs_enemy` [card names]:
`select` shows the note only when the effects list carries `own_card:<name>` / `enemy_card:<name>` for each (notes_view
adds the decks' cards there). Optional `tone` ("gain" | "risk" | "both": whether the fact is about what the seat's own
side did that paid, a danger, or both): a pick never shows risks only while a gain-side note matched. Optional
`leans: "passive"` (a note that pulls toward holding back, waiting or the deck
clock): `select` shows at most one such note a pick.

    python scripts/agent_bridge/mine_lessons.py attach-games notes.json mined.json
    python scripts/agent_bridge/mine_lessons.py attach-games notes.json old/mined.json pe4=planeval4/mined.json
"""

from __future__ import annotations

import argparse
import collections
import hashlib
import itertools
import json
import math
import re
import sys
from pathlib import Path

STRONG_MIN = 5  # seat-games on each side for a "strong" mark
SUPPORT_MIN = 4  # S307: supporting seat-games for a games note of this matchup to be shown (with 2:1 for/against)
MIN_CELL = 3  # seat-games on each side for a candidate to be listed
PAIR_MIN = 3  # seat-games in a pair's cell to store it, and in the needed cell to judge it (S306: 5 -> 3)
UNTESTED_MAX = 2  # untested partners (same scope class) a picked note may keep, and a new note may have (S306: 1 -> 2)
RETIRE_MIN = 5  # seat-games on each side before evidence against a note retires it
TEXT_MAX = 200
Z = 1.96
AT_KEYS = ("bid", "claim", "deploy")  # S298: the decisions a note may be keyed to (`at`)
# S318 (fix round 7, why7: every note was shown at R1 decision 1): a note's `when` {"decision": [kinds], "rounds": [lo,
# hi], "cond": [tags]} times it to the decision it is about. The decision kinds (notes_view.decision_kind maps a
# prompt type to one); a `when` string (the older form) is one cond tag. A note with a `decision` is shown only at a
# decision of that kind (never in the plan-time pick); one without stays a plan-time note.
DECISION_KINDS = (
    "setup_bid",
    "terrain",
    "husk_place",
    "mulligan",
    "deploy",
    "initiative",
    "activation",
    "swift",
    "relic_claim",
    "end_phase",
    # S321 (hints merged into the notes): a Last Wail prompt; a spell's amount prompt ("how much damage?")
    "last_wail",
    "spell_amount",
)
# S321: a note's origin: measured from games (a candidate, its own games, the old file) or written (a card or rule
# mechanism, converted from the per-Seeker hints and the strategy sheets: no evidence to measure, never weak)
ORIGINS = ("measured", "written")
WRITTEN = "written"


def written(n) -> bool:
    """S321: a written note (`source: "written"`): a mechanism, shown at its `when` like a measured note."""
    return isinstance(n, dict) and n.get("source") == WRITTEN


WHEN_FIELDS = ("decision", "rounds", "cond")
ROUND_MAX = 13


def when_of(n) -> dict | None:
    """A note's `when` as {"decision": [...], "rounds": [lo, hi] or None, "cond": [...]}, or None without one (S318).
    The older string form is one cond tag. Malformed parts are left out here (`when_problems` reports them)."""
    w = n.get("when") if isinstance(n, dict) else None
    if not w:
        return None
    if isinstance(w, str):
        return {"decision": [], "rounds": None, "cond": [w]}
    if not isinstance(w, dict):
        return None
    dec = w.get("decision")
    dec = [dec] if isinstance(dec, str) else [str(x) for x in dec or [] if isinstance(x, str)]
    cond = w.get("cond")
    cond = [cond] if isinstance(cond, str) else [str(x) for x in cond or [] if isinstance(x, str)]
    r = w.get("rounds")
    rounds = (
        [int(r[0]), int(r[1])]
        if isinstance(r, list | tuple) and len(r) == 2 and all(isinstance(x, int) for x in r)
        else None
    )
    return {"decision": dec, "rounds": rounds, "cond": cond}


def when_problems(w, known_cond=None) -> list:
    """S318: what is wrong with a `when` value ([] when sound or absent): a string or an object with only
    WHEN_FIELDS; `decision` one kind or a list of DECISION_KINDS; `rounds` [lo, hi] whole numbers 1..ROUND_MAX, lo <= hi;
    `cond` one tag or a list (with `known_cond`, each one of them); an object needs `decision` or `cond`."""
    if w is None:
        return []
    if isinstance(w, str):
        return [] if known_cond is None or w in known_cond else [f"unknown when {w!r}"]
    if not isinstance(w, dict):
        return ["when is neither a string nor an object"]
    out = []
    extra = sorted(set(w) - set(WHEN_FIELDS))
    if extra:
        out.append(f"when has unknown fields {extra} (fields: {', '.join(WHEN_FIELDS)})")
    dec = w.get("decision")
    if dec is not None:
        xs = [dec] if isinstance(dec, str) else dec
        if not isinstance(xs, list) or not xs or not all(isinstance(x, str) for x in xs):
            out.append("when.decision is not a kind or a list of kinds")
        else:
            bad = [x for x in xs if x not in DECISION_KINDS]
            if bad:
                out.append(f"when.decision {bad} (kinds: {', '.join(DECISION_KINDS)})")
    r = w.get("rounds")
    if r is not None and not (
        isinstance(r, list)
        and len(r) == 2
        and all(isinstance(x, int) and not isinstance(x, bool) for x in r)
        and 1 <= r[0] <= r[1] <= ROUND_MAX
    ):
        out.append(f"when.rounds {r!r} is not [lo, hi] with 1 <= lo <= hi <= {ROUND_MAX}")
    cond = w.get("cond")
    if cond is not None:
        xs = [cond] if isinstance(cond, str) else cond
        if not isinstance(xs, list) or not all(isinstance(x, str) for x in xs):
            out.append("when.cond is not a tag or a list of tags")
        elif known_cond is not None:
            out += [f"unknown when cond {x!r}" for x in xs if x not in known_cond]
    if not dec and not cond:
        out.append("when names neither a decision nor a cond")
    return out


def timed(n) -> bool:
    """S318: is the note timed to a decision kind (its `when` names one)?"""
    w = when_of(n)
    return bool(w and w["decision"])


def when_at(n, decision, rnd=None) -> bool:
    """S318: is a timed note due at a decision of kind `decision` in round `rnd` (its rounds, when it has them)?"""
    w = when_of(n)
    if not w or decision not in w["decision"]:
        return False
    if w["rounds"] and isinstance(rnd, int):
        return w["rounds"][0] <= rnd <= w["rounds"][1]
    return True


# S318: a note's optional `favours` {"match": regex} or {"avoid": regex}: the answer the note's fact would favour at
# the decision it is shown at (mine_games reads the seat's next act there: its steps and the step lines of the reply);
# the per-note uptake measure. A note without it is not counted.
FAVOURS_FIELDS = ("match", "avoid")


def favours_problems(f) -> list:
    """S318: what is wrong with a `favours` value ([] when sound or absent): an object with exactly one of
    FAVOURS_FIELDS, a regex that compiles."""
    if f is None:
        return []
    if not isinstance(f, dict) or len(f) != 1 or next(iter(f)) not in FAVOURS_FIELDS:
        return [f"favours is not one of {{{', '.join(repr(x) + ': <regex>' for x in FAVOURS_FIELDS)}}}"]
    rx = next(iter(f.values()))
    if not isinstance(rx, str) or not rx:
        return ["favours regex is not a non-empty string"]
    try:
        re.compile(rx)
    except re.error as e:
        return [f"favours regex does not compile ({e})"]
    return []


def favours_took(f, text: str) -> bool | None:
    """S318: did an answer's text take what `favours` favours (match found / avoid not found)? None without it."""
    if favours_problems(f) or not f:
        return None
    k, rx = next(iter(f.items()))
    hit = re.search(rx, str(text or ""), re.I) is not None
    return hit if k == "match" else not hit


# S304: the Seeker and Legacy cards by Seeker key (core.SEEKER_CARDS; this module does not import core)
SEEKER_CARD_KEYS = {
    "Auric Evenhand": "auric",
    "Will of the Forge": "auric",
    "Griza, Lingering Wound": "griza",
    "Ihreniv": "griza",
    "In'Gor, the Spiritbound": "ingor",
    "Effigy of Chaos": "ingor",
    "Mad Jonru, Starving Maw": "jonru",
    "Malwat Cauldron": "jonru",
    "Kar-Mamok": "liena",
    "Liena, Who Dreams": "liena",
    "Londriel, Spellwarden": "londriel",
    "Ark of Lamentation": "londriel",
    "Countess Morrida Umberland": "morrida",
    "Soul-Stitcher": "morrida",
    "Nar'Tak Bluebane": "nartak",
    "Guise of the Videre": "nartak",
    "Polinore, Prime Archivist": "polinore",
    "Runefold Gauntlet": "polinore",
    "Sigrith Andravos": "sigrith",
    "Andravon": "sigrith",
    "Thundersteps": "thundersteps",
    "Storm's Eye": "thundersteps",
    "Vorendal, the Dreadheart": "vorendal",
    "Heartlock": "vorendal",
}
# S304: each Seeker key and the spelling a note uses for it (`check` refuses the bare key in lower case, and any
# spelling of a key whose proper name differs: "Nartak" for Nar'Tak)
SEEKER_SPELLING = {k: k.capitalize() for k in set(SEEKER_CARD_KEYS.values())}
SEEKER_SPELLING.update({"ingor": "In'Gor", "nartak": "Nar'Tak"})

# --- conditions on one seat-game --------------------------------------------------------------------------------------
# Each returns True / False, or None when the seat-game is in neither side (not recorded, or not comparable).


def _s(g: dict, k: str):
    return (g.get("scalars") or {}).get(k)


def _losses(g: dict) -> list:
    return [x for x in g.get("losses") or [] if not (x.get("banished") or x.get("returned_to_hand"))]


def _ge(k: str, n: int):
    def f(g):
        v = _s(g, k)
        return None if v is None else v >= n

    return f


def _r1_ahead(g):
    a, b = _s(g, "r1_claims_me"), _s(g, "r1_claims_opp")
    if a is None or b is None or a == b:
        return None
    return a > b


def _bid_high(g):
    if not _s(g, "setup_bid_won"):
        return None
    c = _s(g, "setup_bid_cost")
    return None if c is None else c >= 3


def _deck_out(win: bool):
    def f(g):
        th = g.get("through") or {}
        if not th.get("result"):
            return None
        return th.get("ended_by") == "empty_deck" and (th.get("result") == "win") == win

    return f


def _lost_to(kind: str):
    def f(g):
        return any(x.get("killed_by") == kind for x in _losses(g))

    return f


def _no_carrier_lost(g):
    """No carrier lost, among seat-games that claimed a relic (a seat with no claim had no carrier to lose)."""
    lost, claims = _s(g, "own_carriers_lost"), _s(g, "me_relic_claims")
    if lost is None or not claims:
        return None
    return lost == 0


CONDITIONS = {
    # name: (test, description, descriptive)
    "carriers_lost_0": (
        _no_carrier_lost,
        "lost no relic carrier (vs one or more); seats that claimed at least one relic",
        False,
    ),
    "carriers_lost_2plus": (_ge("own_carriers_lost", 2), "lost two or more relic carriers (vs 0-1)", False),
    "own_seeker_defeated": (_ge("own_seeker_defeats", 1), "own Seeker defeated at least once", False),
    "seeker_low_exposed": (
        _ge("seeker_low_exposed", 1),
        "own Seeker at half health or less ended an activation in enemy reach",
        False,
    ),
    "r1_claims_ahead": (_r1_ahead, "more relic claims than the enemy in round 1 (vs fewer; level excluded)", False),
    "setup_bid_won": (
        lambda g: None if _s(g, "setup_bid_won") is None else bool(_s(g, "setup_bid_won")),
        "won the setup bid",
        False,
    ),
    "setup_bid_high_cost": (_bid_high, "won the setup bid at cost 3+ (vs 0-2; bid winners only)", False),
    "husk_reclaimed": (_ge("me_husk_reclaims", 1), "scored at least one husk reclaim", False),
    "lost_unit_to_own_effect": (_lost_to("own effect"), "lost a unit to its own side's effect", False),
    "lost_unit_to_no_roll": (_ge("losses_to_no_roll", 1), "lost a unit to no-roll damage (spell or effect)", False),
    "echo_at_end_8plus": (_ge("echo_at_end", 8), "ended the game with 8+ echo unspent", False),
    "enemy_deck_ran_out": (_deck_out(True), "the enemy had to draw from an empty deck (game over)", True),
    "own_deck_ran_out": (_deck_out(False), "own deck ran out (game over)", True),
}


def _diff_ci(w1, n1, w2, n2):
    """The win-rate difference and its 95% interval (Agresti-Caffo: one win and one loss added to each side, so a
    side of 0 or 100% on a few games still gets a width)."""
    d = w1 / n1 - w2 / n2
    a1, a2 = (w1 + 1) / (n1 + 2), (w2 + 1) / (n2 + 2)
    da = a1 - a2
    se = math.sqrt(a1 * (1 - a1) / (n1 + 2) + a2 * (1 - a2) / (n2 + 2))
    return d, [round(da - Z * se, 3), round(da + Z * se, 3)]


def _measure(rows: list, idx_with: list, idx_without: list) -> dict:
    nw, nwo = len(idx_with), len(idx_without)
    ww = sum(rows[i]["win"] for i in idx_with)
    wwo = sum(rows[i]["win"] for i in idx_without)
    lw = sum(rows[i]["lead"] for i in idx_with) / nw
    lwo = sum(rows[i]["lead"] for i in idx_without) / nwo
    d, ci = _diff_ci(ww, nw, wwo, nwo)
    return {
        "n_with": nw,
        "n_without": nwo,
        "wins_with": ww,
        "wins_without": wwo,
        "wr_with": round(ww / nw, 3),
        "wr_without": round(wwo / nwo, 3),
        "lead_with": round(lw, 2),
        "lead_without": round(lwo, 2),
        "lead_diff": round(lw - lwo, 2),
        "diff": round(d, 3),
        "ci": ci,
    }


def _strip_killer(k: str) -> str:
    """ "Red Vorendal, the Dreadheart (skill attack)" -> "Vorendal, the Dreadheart"; "a spell (Unmake)" -> "spell:
    Unmake"; a carried relic or a free / granted attack in brackets is dropped."""
    k = re.sub(r"^(Red|Blue) ", "", k or "")
    m = re.fullmatch(r"a spell \((.+)\)", k)
    if m:
        return f"spell: {m.group(1)}"
    return re.sub(r" \([^()]*\)$", "", k)


def load_manifests(paths) -> list:
    return [json.loads(Path(p).read_text(encoding="utf-8")) for p in paths]


def compute_candidates(
    games: list, manifests=None, min_cell=MIN_CELL, pair_min=PAIR_MIN, tags_by_seeker: dict | None = None
) -> dict:
    """Candidates, pairs and descriptive tables from mined seat-games (both seats). With `tags_by_seeker` ({Seeker:
    [effect tags of its deck]}) the scopes also pool by effect: `own_has:<tag>` and `enemy_has:<tag>`, so a fact
    measured on every deck with an effect reaches a deck not in the data."""
    labels = None
    if manifests:
        labels = {g.get("label") for m in manifests for g in m.get("games") or []}
    rows, skipped = [], 0
    for g in games:
        if labels is not None and g.get("set") not in labels:
            skipped += 1
            continue
        win = _s(g, "win")
        lead = _s(g, "mean_lead")
        if win is None or lead is None:
            skipped += 1
            continue
        rows.append({"g": g, "win": win, "lead": lead, "own": g.get("seeker"), "enemy": g.get("enemy")})
    rows.sort(key=lambda r: str(r["g"].get("game")))

    scopes = {"all": [i for i in range(len(rows))]}
    for i, r in enumerate(rows):
        for sc in (f"own:{r['own']}", f"enemy:{r['enemy']}", f"matchup:{r['own']}~{r['enemy']}"):
            scopes.setdefault(sc, []).append(i)
        for t in (tags_by_seeker or {}).get(r["own"]) or ():
            scopes.setdefault(f"own_has:{t}", []).append(i)
        for t in (tags_by_seeker or {}).get(r["enemy"]) or ():
            scopes.setdefault(f"enemy_has:{t}", []).append(i)

    # an effect scope holding exactly one Seeker's games repeats that Seeker's scope: dropped
    seeker_sets = {tuple(v) for k, v in scopes.items() if not k.split(":")[0].endswith("_has")}
    scopes = {k: v for k, v in scopes.items() if not k.split(":")[0].endswith("_has") or tuple(v) not in seeker_sets}
    states = {name: [f(r["g"]) for r in rows] for name, (f, _d, _x) in CONDITIONS.items()}
    cands, members = {}, {}
    for name, (_f, desc, descriptive) in CONDITIONS.items():
        for sc in sorted(scopes):
            idx = scopes[sc]
            w = [i for i in idx if states[name][i] is True]
            wo = [i for i in idx if states[name][i] is False]
            if len(w) < min_cell or len(wo) < min_cell:
                continue
            m = _measure(rows, w, wo)
            halves = []
            for par in (0, 1):
                hw = [i for i in w if (rows[i]["g"].get("seed") or 0) % 2 == par]
                hwo = [i for i in wo if (rows[i]["g"].get("seed") or 0) % 2 == par]
                if hw and hwo:
                    halves.append(
                        sum(rows[i]["win"] for i in hw) / len(hw) - sum(rows[i]["win"] for i in hwo) / len(hwo)
                    )
            m["halves_agree"] = (len(halves) == 2 and halves[0] * halves[1] > 0) if len(halves) == 2 else None
            if descriptive:
                m["strength"] = "descriptive"
            elif min(len(w), len(wo)) >= STRONG_MIN and (m["ci"][0] > 0 or m["ci"][1] < 0):
                m["strength"] = "strong"
            else:
                m["strength"] = "weak"
            m.update({"condition": name, "scope": sc, "describes": desc, "descriptive": descriptive})
            cid = f"{name}@{sc}"
            cands[cid] = m
            if m["strength"] == "strong":  # a pick shows strong notes only: pairs of weak ones would go unused
                members[cid] = (set(w), set(wo))

    pairs = {}
    ids = sorted(members)
    for a, b in itertools.combinations(ids, 2):
        if a.split("@")[0] == b.split("@")[0]:
            continue  # the same condition in two scopes: nested populations, not two facts
        ta, fa = members[a]
        tb, fb = members[b]
        cl = []
        for sa, sb in ((ta, tb), (ta, fb), (fa, tb), (fa, fb)):
            c = sa & sb
            cl.append([len(c), sum(rows[i]["win"] for i in c), round(sum(rows[i]["lead"] for i in c), 2)])
        if max(c[0] for c in cl) >= pair_min:
            pairs[pair_key(a, b)] = cl

    killers: dict = collections.defaultdict(collections.Counter)
    carriers: dict = collections.defaultdict(collections.Counter)
    for r in rows:
        for x in _losses(r["g"]):
            if x.get("killer") and x.get("killed_by") != "own effect":
                killers[r["enemy"]][_strip_killer(x["killer"])] += 1
            if x.get("carrier"):
                carriers[r["own"]][x.get("card")] += 1
    arms = collections.Counter(
        "unrecorded" if r["g"].get("game_plan") is None else ("plan" if r["g"]["game_plan"] else "control")
        for r in rows
    )
    return {
        "about": "candidate lessons measured by mine_lessons.py; local data, never committed",
        "seat_games": len(rows),
        "skipped_not_in_manifest": skipped,
        "arms": dict(sorted(arms.items())),
        "thresholds": {"min_cell": min_cell, "strong_min": STRONG_MIN, "z": Z},
        "pair_min": pair_min,
        "pairs_between": "strong candidates",
        "candidates": cands,
        "pairs": pairs,
        "tables": {
            "killers_by_enemy": {
                k: [[n, c] for n, c in sorted(v.items(), key=lambda t: (-t[1], t[0]))][:8]
                for k, v in sorted(killers.items())
            },
            "carrier_deaths_by_own": {
                k: [[n, c] for n, c in sorted(v.items(), key=lambda t: (-t[1], str(t[0])))]
                for k, v in sorted(carriers.items())
            },
        },
    }


def pair_key(a: str, b: str) -> str:
    x, y = sorted((a, b))
    return f"{x}||{y}"


def pair_lookup(cands: dict, a: str, b: str):
    """{(state of a, state of b): {n, wins, lead_sum}} or None when the pair is not stored."""
    cl = (cands.get("pairs") or {}).get(pair_key(a, b))
    if cl is None:
        return None
    first = sorted((a, b))[0]
    out = {}
    for (sx, sy), c in zip(((True, True), (True, False), (False, True), (False, False)), cl, strict=True):
        key = (sx, sy) if first == a else (sy, sx)
        out[key] = {"n": c[0], "wins": c[1], "lead_sum": c[2]}
    return out


# --- notes: evidence, retirement, rendering -------------------------------------------------------------------------


NULL_BAND = 0.15  # a "=" note (no measurable difference) holds while the interval stays within +-NULL_BAND


def evidence_from(cand: dict, sign: str) -> dict:
    """The note's evidence: the candidate's figures, and the gain in the note's direction (never summed).

    sign "+": the note favours the condition true; gain = diff, gain_lo = the interval's lower bound.
    sign "-": the note favours the condition false; gain = -diff, gain_lo = -(the upper bound).
    sign "=": the note states that the condition makes no measurable difference (the setup bid): gain_lo = NULL_BAND
    minus the interval's largest distance from zero, and it is "strong" only when that is positive."""
    k = 1 if sign == "+" else -1
    lo, hi = cand["ci"]
    keep = (
        "n_with",
        "n_without",
        "wins_with",
        "wins_without",
        "wr_with",
        "wr_without",
        "lead_with",
        "lead_without",
        "diff",
        "ci",
        "strength",
        "halves_agree",
    )
    e = {x: cand.get(x) for x in keep}
    if sign == "=":
        e["gain"] = round(NULL_BAND - abs(cand["diff"]), 3)
        e["gain_lo"] = round(NULL_BAND - max(abs(lo), abs(hi)), 3)
        big = min(cand["n_with"], cand["n_without"]) >= STRONG_MIN
        e["strength"] = "strong" if big and e["gain_lo"] > 0 else "weak"
        return e
    e["gain"] = round(k * cand["diff"], 3)
    e["gain_lo"] = round(lo if k == 1 else -hi, 3)
    return e


def attach(store: dict, cands: dict) -> dict:
    """Fill or refresh every note's evidence from the candidate it names; retire notes the data turned against
    (gain <= 0 with at least RETIRE_MIN seat-games on each side) or whose candidate no longer exists. In place."""
    cs = cands.get("candidates") or {}
    for n in store.get("notes") or []:
        if n.get("source") in ("old", "games", WRITTEN):
            continue  # S321 written: a mechanism, nothing to measure; old: carried over, its weak evidence stays as imported; games (S300): attach_games fills it
        c = cs.get(n.get("candidate"))
        if c is None or c.get("descriptive"):
            n.pop("evidence", None)
            if n.get("status") != "retired":
                n["status"] = "retired"
                n["retired_reason"] = f"candidate {n.get('candidate')} no longer exists (or is descriptive only)"
            continue
        e = evidence_from(c, n.get("sign", "+"))
        n["evidence"] = e
        big = min(e["n_with"], e["n_without"]) >= RETIRE_MIN
        if n.get("sign") == "=":
            if big and (e["ci"][0] > 0 or e["ci"][1] < 0) and n.get("status") != "retired":
                n["status"] = "retired"
                n["retired_reason"] = f"evidence turned against it: a difference appeared ({e['diff']:+.3f})"
            continue
        if e["gain"] <= 0 and min(e["n_with"], e["n_without"]) >= RETIRE_MIN and n.get("status") != "retired":
            n["status"] = "retired"
            n["retired_reason"] = (
                f"evidence turned against it: gain {e['gain']:+.3f} over {e['n_with'] + e['n_without']} seat-games"
            )
    # S298: the pairs between the notes' candidates travel with the store (a notes file is a whole snapshot)
    mine = {n.get("candidate") for n in store.get("notes") or [] if n.get("candidate")}
    games_pairs = {k: v for k, v in (store.get("pairs") or {}).items() if k.startswith("g:")}  # S304: attach_games'
    store["pairs"] = {k: v for k, v in (cands.get("pairs") or {}).items() if set(k.split("||")) <= mine}
    store["pairs"].update(games_pairs)
    store["pair_min"] = PAIR_MIN  # S306: the judge threshold is this module's (the candidates' may be higher)
    return store


def wilson_lo(k: int, n: int, z: float = Z) -> float:
    """The Wilson score interval's lower bound for k of n (0 for n = 0)."""
    if n <= 0:
        return 0.0
    p = k / n
    d = 1 + z * z / n
    return (p + z * z / (2 * n) - z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n))) / d


def seat_tag(g: dict) -> str | None:
    """A mined seat-game's tag: "<game number>p<1|2>" ("096_liena_jonru_s2601_planp1/player1" -> "096p1").
    S315: a seat-game of a named run (its `run`, set by `with_run` / `attach-games ... RUN=mined.json`) is
    "<run>:<game number>p<seat>" ("pe4:005p1"): eval runs all number their games from 000, so the run keeps them
    apart; the tags already in the store (no run) are unchanged."""
    m = re.match(r"^(\d+)_", str(g.get("set") or g.get("game") or ""))
    seat = str(g.get("seat") or "")
    if not m or seat not in ("player1", "player2"):
        return None
    run = str(g.get("run") or "").strip()
    return f"{run + ':' if run else ''}{m.group(1)}p{seat[-1]}"


RUN_RX = re.compile(r"^[A-Za-z][\w-]*$")


def with_run(games: list, run: str | None) -> list:
    """S315: copies of mined seat-games marked with run `run` (their tags become "<run>:<num>p<seat>"); none: as is."""
    if not run:
        return list(games or [])
    if not RUN_RX.match(run):
        raise ValueError(f"a run prefix is a word (letters, digits, '_' or '-', a letter first): {run!r}")
    return [dict(g, run=run) for g in games or []]


def read_mined_args(args: list) -> list:
    """S315: `attach-games`' mined files, each "mined.json" (tags as before) or "RUN=mined.json" (tags "RUN:...")."""
    out = []
    for a in args:
        run, sep, path = str(a).partition("=")
        if not sep or not RUN_RX.match(run) or Path(a).exists():
            run, path = None, a
        out += with_run(_read(path).get("games") or [], run)
    return out


def text_sha(text: str) -> str:
    """The first 12 hex of the SHA-256 of a note text (`tone_reviewed` holds it: a review covers that text only)."""
    return hashlib.sha256(str(text).encode("utf-8")).hexdigest()[:12]


def _population(n: dict, idx: dict) -> set:
    """S304: the seat-games a games note was read from: the seats of `games_seeker` (any: every seat) against
    `games_enemy` (default the note's own enemy key; any: every enemy)."""
    sk = n.get("games_seeker") or (n.get("keys") or {}).get("own")
    en = n.get("games_enemy") or (n.get("keys") or {}).get("enemy")
    return {
        t
        for t, g in idx.items()
        if (sk in (None, "any") or g.get("seeker") == sk) and (en in (None, "any") or g.get("enemy") == en)
    }


def _favoured(n: dict, pop: set) -> set:
    """S304: the seat-games of `pop` in a games note's favoured state: a gain or both note's for-games (the fact as
    stated); a risk note's: the seat-games without its fact (what following the note aims at)."""
    fo = {str(x) for x in n.get("for_games") or []}
    if n.get("tone") == "risk":
        return pop - fo
    return (fo - {str(x) for x in n.get("against_games") or []}) & pop


def _game_pairs(notes: list, idx: dict) -> dict:
    """S304: the four cells (both favoured, only the first, only the second, neither; first = pair_key order) of every
    two games notes over their shared population, [seat-games, wins, sum of mean lead] each, keyed "g:<id>" (an
    effect-keyed version is its card version's games: one key)."""
    win = {t: _s(g, "win") or 0 for t, g in idx.items()}
    lead = {t: _s(g, "mean_lead") or 0 for t, g in idx.items()}
    byid = {}
    for n in notes:
        if n.get("source") == "games" and not n.get("effect_of") and n.get("id"):
            byid[n["id"]] = n
    pops = {i: _population(n, idx) for i, n in byid.items()}
    out = {}
    for a, b in itertools.combinations(sorted(byid), 2):
        pop = pops[a] & pops[b]
        if not pop:
            continue
        fa, fb = _favoured(byid[a], pop), _favoured(byid[b], pop)
        cl = []
        for sa, sb in ((fa, fb), (fa, pop - fb), (pop - fa, fb), (pop - fa, pop - fb)):
            c = sa & sb
            cl.append([len(c), sum(win[t] for t in c), round(sum(lead[t] for t in c), 2)])
        out[pair_key(f"g:{a}", f"g:{b}")] = cl
    return out


def attach_games(store: dict, games: list) -> dict:
    """S300: evidence for the notes resting on their own games (`source: "games"`), from mined seat-games. In place.

    S304: "strong" also needs STRONG_MIN supporting seat-games and the seed halves to agree (in each half of the seeds,
    by parity, more for than against: `halves`); the Seeker's base rate over the note's population (`base_wr`,
    `n_base`) and, when the for-games won against the note's tone (a risk note above the base rate, a gain note below
    it), `tone_conflict` (not shown until the text is reworded and reviewed: `tone_reviewed` = text_sha of that text);
    the store's `pairs` gain the games notes' cells (_game_pairs) and `game_pairs` is set: the pair check then judges
    them."""
    idx = {}
    for g in games or []:
        t = seat_tag(g)
        if t:
            idx[t] = g
    for n in store.get("notes") or []:
        if n.get("source") != "games":
            continue
        fo, ag = [str(x) for x in n.get("for_games") or []], [str(x) for x in n.get("against_games") or []]
        mixed = sorted(set(fo) & set(ag))
        want = n.get("games_seeker") or (n.get("keys") or {}).get("own")
        sides: dict = {"for": [], "against": []}
        wrong, unknown = [], []
        for side, tags in (("for", fo), ("against", ag)):
            for t in sorted(set(tags) - set(mixed)):
                g = idx.get(t)
                if g is None:
                    unknown.append(t)
                elif want and want != "any" and g.get("seeker") != want:
                    wrong.append(t)
                else:
                    sides[side].append(g)
        nf, na = len(sides["for"]), len(sides["against"])
        wf = sum(_s(g, "win") or 0 for g in sides["for"])
        wa = sum(_s(g, "win") or 0 for g in sides["against"])
        lo = wilson_lo(nf, nf + na)
        halves = [[0, 0], [0, 0]]
        for j, side in enumerate(("for", "against")):
            for g in sides[side]:
                halves[(g.get("seed") or 0) % 2][j] += 1
        agree = all(f > a for f, a in halves)
        pop = _population(n, idx)
        n_base = len(pop)
        base_raw = sum(_s(idx[t], "win") or 0 for t in pop) / n_base if n_base else None
        base = round(base_raw, 3) if base_raw is not None else None
        e = {
            "source": "games",
            "n_for": nf,
            "n_against": na,
            "n_with": nf,
            "n_without": na,
            "wins_for": wf,
            "wins_against": wa,
            "wr_for": round(wf / nf, 3) if nf else None,
            "wr_against": round(wa / na, 3) if na else None,
            "games_checked": max(int(n.get("games_checked") or 0), nf + na),
            "support": round(nf / (nf + na), 3) if nf + na else None,
            "support_lo": round(lo, 3),
            "gain_lo": round(lo - 0.5, 3),
            "halves": halves,
            "halves_agree": agree,
            "base_wr": base,
            "n_base": n_base,
            "strength": "strong" if lo > 0.5 and nf >= STRONG_MIN and agree else "weak",
        }
        for k, v in (("mixed", mixed), ("wrong_seat", sorted(wrong)), ("unknown", sorted(unknown))):
            if v:
                e[k] = v
        t = n.get("tone")
        # S315 (notes step 6: 4/14 = 0.2857 read below a base rounded to 0.286): judged on the unrounded base, with a
        # tolerance for float noise
        eps = 1e-9
        if (
            nf
            and base_raw is not None
            and ((t == "risk" and wf / nf > base_raw + eps) or (t == "gain" and wf / nf < base_raw - eps))
        ):
            e["tone_conflict"] = {
                "tone": t,
                "wr_for": e["wr_for"],
                "base_wr": base,
                "reviewed": n.get("tone_reviewed") == text_sha(n.get("text", "")),
            }
        n["evidence"] = e
        if nf + na >= RETIRE_MIN and nf <= na and n.get("status") != "retired":
            n["status"] = "retired"
            n["retired_reason"] = f"its games turned against it: {nf} for, {na} against"
    pairs = {k: v for k, v in (store.get("pairs") or {}).items() if not k.startswith("g:")}
    pairs.update(_game_pairs(store.get("notes") or [], idx))
    store["pairs"] = pairs
    store["game_pairs"] = True
    store["pair_min"] = PAIR_MIN  # S306: an older store's 5 is replaced
    return store


def tone_ok(n: dict) -> bool:
    """S304: a note may be shown unless its games point against its framing and its text was not reviewed since."""
    tc = (n.get("evidence") or {}).get("tone_conflict")
    return not tc or bool(tc.get("reviewed"))


def _pct(x) -> str:
    return f"{round(100 * x)}%"


def render(n: dict) -> str:
    e = n.get("evidence") or {}
    if not e:
        return n.get("text", "")
    vals = {}
    for k in ("wr_with", "wr_without", "wr_for", "wr_against"):
        if isinstance(e.get(k), int | float):
            vals[k] = _pct(e[k])
    for k in ("n_for", "n_against", "wins_for", "wins_against", "n_base"):
        if isinstance(e.get(k), int):
            vals[k] = str(e[k])
    if isinstance(e.get("base_wr"), int | float):
        vals["base_wr"] = _pct(e["base_wr"])
    for k in ("n_with", "n_without"):
        if isinstance(e.get(k), int):
            vals[k] = str(e[k])
    if isinstance(e.get("n_with"), int) and isinstance(e.get("n_without"), int):
        vals["n"] = str(e["n_with"] + e["n_without"])
    for k in ("lead_with", "lead_without"):
        if isinstance(e.get(k), int | float):
            vals[k] = f"{e[k]:+.1f}"
    return re.sub(r"\{(\w+)\}", lambda m: vals.get(m.group(1), m.group(0)), n.get("text", ""))


WEAK_MARK = " (weak)"  # S304: a weak note in a shown block says so in one word


def supported(n: dict) -> bool:
    """S307: a note resting on its own games with SUPPORT_MIN or more supporting seat-games and at least twice as many
    for as against. Such a note of this matchup is shown (select) and carries no weak mark, strong or not."""
    e = n.get("evidence") or {}
    if n.get("source") != "games" or e.get("source", "games") != "games":
        return False
    f = e.get("n_for", e.get("n_with")) or 0
    a = e.get("n_against", e.get("n_without")) or 0
    return f >= SUPPORT_MIN and f >= 2 * a


def is_weak(n: dict) -> bool:
    """S307: neither strong (or descriptive) nor supported. S321: a written note is never weak."""
    if written(n):
        return False
    return (n.get("evidence") or {}).get("strength") not in ("strong", "descriptive") and not supported(n)


# S313 (why6: "Winning the setup bid made no measurable difference" read as "do not spend on the bid"): a null result
# (sign "=") is shown with this neutral tail; `check` refuses one worded as advice (NULL_ADVICE_RX)
NULL_TAIL = " (a fact, not advice either way)"
NULL_ADVICE_RX = re.compile(
    r"\b(?:do not|don't|never|avoid|no need|not worth|pointless|skip|save your|keep your|bid low|bid cheap|"
    r"a cheap card)\b",
    re.I,
)


def shown_text(n: dict) -> str:
    """The note as shown: rendered, and WEAK_MARK when its evidence is weak (is_weak: S307, a supported note is not).
    S313: a null result (sign "=") ends in NULL_TAIL."""
    return render(n) + (WEAK_MARK if is_weak(n) else "") + (NULL_TAIL if n.get("sign") == "=" else "")


def render_line(n: dict) -> str:
    return "- " + shown_text(n)


# --- selection --------------------------------------------------------------------------------------------------------


def _effects_set(effects) -> set:
    out = set()
    for t in effects or []:
        t = t.strip()
        if not t:
            continue
        out.add(t)
        if ":" in t:
            out.add(t.split(":", 1)[1])
    return out


def _matches(n, own, enemy, eff, live) -> bool:
    k = n.get("keys") or {}
    if k.get("own", "any") not in ("any", own) or k.get("enemy", "any") not in ("any", enemy):
        return False
    pair = k.get("pair")
    if pair and sorted(str(x) for x in pair) != sorted((str(own), str(enemy))):
        return False
    if k.get("effects") and not (set(k["effects"]) & eff):
        return False
    if any(t not in eff for t in k.get("effects_all") or ()):
        return False  # S304: an effect-keyed note needs every effect it names
    for pre, field in (("own_card:", "needs_own"), ("enemy_card:", "needs_enemy")):
        if any(f"{pre}{c}" not in eff for c in n.get(field) or ()):
            return False  # S300: a note naming a card holds only when that card is in this game's deck
    # S318: every cond tag of its `when` among the live tags (its decision and rounds: select's `decision`)
    return all(t in live for t in (when_of(n) or {}).get("cond") or ())


def _scope_class(n) -> str:
    k = n.get("keys") or {}
    return (
        "general"
        if k.get("own", "any") == "any"
        and k.get("enemy", "any") == "any"
        and not k.get("effects")
        and not k.get("effects_all")  # S304: an effect-keyed version is specific
        and not k.get("pair")
        else "specific"
    )


def _cond(n) -> str:
    """The note's condition (the same fact in several scopes repeats); a note without a candidate is its own fact."""
    c = n.get("candidate")
    return str(c).split("@")[0] if c else f"id:{n.get('id')}"


def _specificity(n) -> tuple:
    """(Seekers keyed: 0-2, effects keyed: 0/1): a matchup note is more specific than a Seeker note than a general one."""
    k = n.get("keys") or {}
    seekers = int(k.get("own", "any") != "any") + int(k.get("enemy", "any") != "any")
    return (max(seekers, 2 if k.get("pair") else 0), int(bool(k.get("effects"))))


def borrowed(n) -> bool:
    """S307: an effect-scope note (an effect-keyed version of a matchup note: `effect_of`, or `scope: "effect"`): its
    figure was measured in another matchup and reaches this game only through an effect tag."""
    return bool(n.get("effect_of")) or n.get("scope") == "effect"


def _origin(n) -> tuple:
    """S307: the matchup a games note was read from: (games_seeker or keys.own, games_enemy or keys.enemy)."""
    k = n.get("keys") or {}
    return (n.get("games_seeker") or k.get("own", "any"), n.get("games_enemy") or k.get("enemy", "any"))


def _from_this_matchup(n, own, enemy) -> bool:
    """S307: a borrowed note whose games are this very matchup's (its card version did not hold here: the figure is
    about cards this game lacks, and its "another matchup" would be false): never shown."""
    return borrowed(n) and _origin(n) == (own, enemy)


def _tier(n) -> int:
    """S304, S307: the scope tier of a note (select matches keys first, so a keyed Seeker is this game's): 3 keyed to
    the matchup (both Seekers, or a pair), 2 to the own Seeker only, 1 to the enemy Seeker only or to effects or cards,
    0 general, -1 borrowed (an effect-scope note from another matchup: it only fills what is left)."""
    if borrowed(n):
        return -1
    k = n.get("keys") or {}
    own, enemy = k.get("own", "any") != "any", k.get("enemy", "any") != "any"
    if (own and enemy) or k.get("pair"):
        return 3
    if own:
        return 2
    if enemy or k.get("effects") or k.get("effects_all") or n.get("needs_own") or n.get("needs_enemy"):
        return 1
    return 0


def _side(n) -> str | None:
    """S307: whether a note is about scoring ("gain": kills, claims, reclaims, what paid) or protecting ("risk":
    losses, deaths, what to avoid): its `side`, read from its text; without one its `tone` (risk -> risk, gain or both
    -> gain, as before S307)."""
    s = n.get("side")
    if s in SIDES:
        return s
    t = n.get("tone")
    return "risk" if t == "risk" else ("gain" if t in GAIN_TONES else None)


def _eligible(n) -> bool:
    """S307: shown without include_weak: strong, or a supported note of this matchup (tier 3). S321: a written note
    (a mechanism) is eligible."""
    if written(n):
        return True
    return (n.get("evidence") or {}).get("strength") == "strong" or (_tier(n) == 3 and supported(n))


def _method(n) -> int:
    """S304: 0 a measured win-rate difference (a candidate), 1 a note on its own listed games, 2 an old note."""
    if n.get("source") == "old":
        return 2
    return 0 if n.get("candidate") else 1


def _score(n) -> float:
    """S304: the number a note is ranked by within its method: a candidate's lower bound of the win-rate gain in the
    note's direction (`gain_lo`); a games note's Wilson lower bound of its support (`support_lo`); an old note -1."""
    e = n.get("evidence") or {}
    v = e.get("support_lo") if _method(n) == 1 else e.get("gain_lo")
    if not isinstance(v, int | float) and _method(n) == 1 and isinstance(e.get("gain_lo"), int | float):
        v = e["gain_lo"] + 0.5
    return v if isinstance(v, int | float) and _method(n) != 2 else -1.0


def _rank_key(n):
    """S304, the ranking, plain and deterministic: (1) scope tier, higher first (_tier, S307: a matchup note outranks
    an own-Seeker note, then an enemy-Seeker / effect / card note, then a general one, then a borrowed effect note from
    another matchup, at any one decision); (2) method: measured differences before game
    lists before old notes (their numbers are not on one scale, so never compared); (3) the method's score, higher
    first; (4) more seat-games; (5) the id."""
    e = n.get("evidence") or {}
    return (-_tier(n), _method(n), -_score(n), -((e.get("n_with") or 0) + (e.get("n_without") or 0)), n["id"])


def _pair_id(n):
    """The id a note is paired under: its candidate, or (S304) "g:<id>" for a note on its own games (an effect-keyed
    version: its card version's id; it has the same games)."""
    if n.get("candidate"):
        return n["candidate"]
    if n.get("source") == "games":
        return f"g:{n.get('effect_of') or n.get('id')}"
    return None


def _pair_verdict(cands, p, n, pair_min):
    """("ok" | "against" | "untested" | "unpaired") for adding note n beside the already picked (stronger) note p.
    S304: two notes on their own games are judged from their games' cells (attach_games: `game_pairs` set); a pair
    not stored there has no shared seat-game: "untested". Without `game_pairs` (a store never attached) such notes pair
    as "unpaired" (allowed, not listed), as in S300."""
    pa, pn = _pair_id(p), _pair_id(n)
    games = p.get("source") == "games" or n.get("source") == "games"
    if games and not (p.get("candidate") and n.get("candidate")):
        if not cands.get("game_pairs"):
            return "unpaired"
        if not (pa and pn and pa.startswith("g:") and pn.startswith("g:")):
            return "untested"  # a measured candidate beside a games note: no shared cells
        cells = pair_lookup(cands, pa, pn)
        return _judge(cells, True, True, pair_min)
    if not pa or not pn:
        return "untested"
    cells = pair_lookup(cands, pa, pn)
    if "=" in (p.get("sign"), n.get("sign")):
        return "ok"  # a "no difference" fact favours no state: nothing to work against
    return _judge(cells, p.get("sign", "+") == "+", n.get("sign", "+") == "+", pair_min)


def _judge(cells, sp, sn, pair_min) -> str:
    """ "untested" when the cell of both favoured states holds fewer than pair_min seat-games; "against" when it wins
    less than the first note's favoured state alone by more than 1.96 * sqrt(p(1-p)/n_both); else "ok"."""
    if cells is None or cells[(sp, sn)]["n"] < pair_min:
        return "untested"
    both = cells[(sp, sn)]
    alone_n = cells[(sp, True)]["n"] + cells[(sp, False)]["n"]
    alone_wr = (cells[(sp, True)]["wins"] + cells[(sp, False)]["wins"]) / alone_n
    both_wr = both["wins"] / both["n"]
    margin = Z * math.sqrt(alone_wr * (1 - alone_wr) / both["n"])
    return "against" if both_wr < alone_wr - margin else "ok"


GAIN_TONES = ("gain", "both")
SIDES = ("gain", "risk")  # S307: a note's `side`


def _words(s: str) -> set:
    return set(re.findall(r"[a-z]+", str(s).lower()))


def _subject_names(effects, own, enemy) -> dict:
    """S304: {card name: [the forms a text may use]} for the cards of this game (the effects list's own_card: /
    enemy_card: entries), the two Seekers' own cards left out (notes name them in passing): the full name, each part
    of a comma name of 5+ characters, and the last word of a longer name (6+ characters) when no other card of the
    game ends in it ("Discharge" for Liastrum Discharge)."""
    keys = {str(own).lower(), str(enemy).lower()}
    names = sorted(
        {t.split(":", 1)[1] for t in effects or () if str(t).startswith(("own_card:", "enemy_card:"))},
    )
    names = [c for c in names if SEEKER_CARD_KEYS.get(c) not in keys and not (_words(c.replace("'", "")) & keys)]
    last = collections.Counter(c.split()[-1] for c in names if len(c.split()) > 1)
    out = {}
    for c in names:
        forms = [c] + [p.strip() for p in c.split(",") if "," in c and len(p.strip()) >= 5]
        w = c.split()[-1].strip(",")
        if len(c.split()) > 1 and "," not in c and len(w) >= 6 and last[w] == 1:
            forms.append(w)
        out[c] = forms
    return out


def _named(text: str, subjects: dict) -> set:
    return {c for c, forms in subjects.items() if any(re.search(rf"(?<!\w){re.escape(f)}(?!\w)", text) for f in forms)}


def _numbers(text: str) -> set:
    return {int(x) for x in re.findall(r"(?<![\w.])\d+(?![\w.])", text) if int(x) >= 3}


def _text_clash(p, n, subjects) -> dict | None:
    """S304, the text check inside one pick (the stronger note p is picked, n is next): the same fact twice (a card of
    this game and a number of 3+ in both texts) -> {"duplicate_of": p}; a gain note and a risk note on the same card
    (`tone` gain against risk) -> {"conflicts_with": p}; else None."""
    tp, tn = render(p), render(n)
    shared = _named(tp, subjects) & _named(tn, subjects)
    if not shared:
        return None
    if _numbers(tp) & _numbers(tn):
        return {"id": n["id"], "duplicate_of": p["id"]}
    if {p.get("tone"), n.get("tone")} == {"gain", "risk"}:
        return {"id": n["id"], "conflicts_with": p["id"]}
    return None


def _well_supported(n) -> bool:
    """A weak gain-side note that may still fill the gain side (S307): supported (SUPPORT_MIN+ supporting seat-games,
    at least twice as many for as against), on the gain side, and keyed to this seat's Seeker (not borrowed)."""
    return _side(n) == "gain" and supported(n) and _tier(n) >= 2


def _gain_side(
    picked,
    skipped,
    dropped,
    untested,
    cands,
    pair_min,
    chars,
    more,
    max_chars,
    limit,
    weak=(),
    subjects=None,
    passed=(),
):
    """S300: a pick whose notes are all risks while a gain-side note matched: the best one passed over for the limit
    or the budget, else the best weak but well-supported one (`weak`, _well_supported), joins the pick: in a free
    slot, else in place of the weakest picked note (dropped as "gain side for"); only when it fits the budget, works
    against no picked note and is not a second passive-leaning one. S307: the side is _side (a note's `side`, read
    from its text, else its tone): a defensive note toned "both" or "gain" no longer hides an all-defensive pick; the
    gain note is this seat's (tier 2+); one dropped only as "untested with" (`passed`: no pair measured, nothing
    against it) is considered after the passed-over ones, its untested pairs then listed. In place; returns (chars,
    more)."""
    if not picked or any(_side(n) != "risk" for n in picked):
        return chars, more
    risks = picked
    free = len(picked) < limit
    victim = None if free else risks[-1]
    rest = [n for n in picked if n is not victim]
    for g, kind in [*((x, "skipped") for x in skipped), *((x, "passed") for x in passed), *((x, "weak") for x in weak)]:
        if _side(g) != "gain" or _tier(g) < 2:
            continue  # S307: a gain note for this seat (its Seeker keyed), never a general or borrowed one
        if g.get("leans") == "passive" and any(n.get("leans") == "passive" for n in rest):
            continue
        if any(_pair_verdict(cands, p, g, pair_min) == "against" for p in rest):
            continue
        if any(_text_clash(p, g, subjects or {}) for p in rest):
            continue
        c = chars - (len(render_line(victim)) + 1 if victim else 0) + len(render_line(g)) + 1
        if c > max_chars:
            continue
        m = more if kind == "passed" else more - 1  # a passed note was dropped, not counted in `more`
        if kind == "passed":
            dropped[:] = [d for d in dropped if not (d.get("id") == g["id"] and "untested_with" in d)]
            untested.extend([p["id"], g["id"]] for p in rest if _pair_verdict(cands, p, g, pair_min) == "untested")
        if victim is None:
            picked.append(g)
            return c, m
        picked[picked.index(victim)] = g
        dropped.append({"id": victim["id"], "gain_side_for": g["id"]})
        untested[:] = [t for t in untested if victim["id"] not in t]
        return c, m
    return chars, more


def select(
    store,
    cands,
    own,
    enemy,
    effects=(),
    live=(),
    limit=5,
    max_chars=800,
    include_weak=False,
    pair_min=None,
    at=None,
    decision=None,
    rnd=None,
):
    """The pick for one game. Deterministic: the same inputs give the same output.

    `at` (S298): None, the plan-time pick: notes without an `at` key only; "bid" / "claim" / "deploy": only the notes
    of that decision (AT_KEYS); "*": every note whatever its `at`.
    `decision` (S318, one of DECISION_KINDS; `rnd` the round): only the notes timed to that decision kind (`when`
    decision, and its rounds), whatever their `at`; without it a timed note is never picked (it is not a plan-time
    note, nor an `at` note).

    1. Candidates: live play notes with evidence whose keys match (own / enemy exact or "any"; at least one listed
       effect tag present; `when` among the live tags); strong only unless include_weak.
    2. Rank (_rank_key): the scope tier, then the method (measured differences, game lists, old notes), then the
       method's score (a candidate's lower bound of the win-rate gain in the note's direction; a games note's Wilson
       lower bound of its support), then more seat-games, then the id.
    3. Walk the ranking. Before adding a note, check it against each note already picked (the stronger one):
       - "works against": the pair's cell with both notes' favoured states wins less than the stronger note's favoured
         state alone (over the pair's seat-games) by more than 1.96 * sqrt(p(1-p)/n_both): the note is dropped;
       (before the walk) "repeats": notes of the same condition and sign (the same fact in several scopes, or the
         very same candidate) keep only the most specific one (Seekers keyed, then effects keyed, then rank);
       - "untested" (pair not stored, or that cell has fewer than pair_min seat-games, PAIR_MIN = 3 by default):
         allowed, and reported, when the two notes have different scope classes (general: no own, enemy or effect key;
         specific: any key). With the same scope class, a picked note keeps at most UNTESTED_MAX (2) untested partners
         and a new note may have at most UNTESTED_MAX such partners; otherwise the new note is dropped as "untested
         with".
       - S300: at most one note with `leans: "passive"` (a second one is dropped as "passive with"); a note resting
         on its own games pairs as "unpaired" (allowed, not listed).
       - S300: a pick of risk notes only (`tone: "risk"`) takes the best passed-over gain-side note (`tone` "gain" or
         "both"), else the best weak one with STRONG_MIN+ supporting games and over twice as many for as against: in a
         free slot, else in place of its weakest risk note.
       - S304: two notes on their own games are judged from their favoured seat-games (attach_games' `g:` cells) by
         the same "works against" and "untested" rules; a text duplicate (a card of this game and a 3+ figure in both
         texts) or a conflict (a gain and a risk note on the same card) drops the weaker note (_text_clash).
       Then the limit and the character budget (the lines as shown, a weak note's WEAK_MARK included, plus a newline
       each): a note that does not fit is skipped and the walk goes on.
    S304: a note whose games point against its tone (tone_ok) is not matched; an effect-keyed version (`effect_of`)
    is matched only when its card-specific version does not hold for this game. The ranking is _rank_key (scope tier,
    method, score, seat-games, id).
    S313 (why6): at the setup bid (`at` "bid") a note whose evidence disagrees between its two halves
    (`halves_agree` False) is never matched.
    S307: eligible (without include_weak) = strong, or a supported note of this matchup (_eligible: SUPPORT_MIN+
    supporting seat-games, 2:1 for/against), so it outranks any borrowed effect note (tier -1) whatever its label; a
    borrowed note whose games are this matchup's is never matched (_from_this_matchup); the gain-side rule reads _side.
    Returns {picked, chars, more (matched, not shown and not dropped by the pair check), dropped, untested}."""
    pair_min = pair_min if pair_min is not None else cands.get("pair_min", PAIR_MIN)
    eff, live = _effects_set(effects), set(live or ())
    subjects = _subject_names(effects, own, enemy)
    # S304: an effect-keyed version (`effect_of`) only where its card-specific version does not hold
    holds = {
        n.get("id") for n in store.get("notes") or [] if not n.get("effect_of") and _matches(n, own, enemy, eff, live)
    }
    matched = [
        n
        for n in store.get("notes") or []
        if n.get("status") == "live"
        and n.get("kind", "play") == "play"
        and (n.get("evidence") or written(n))
        and tone_ok(n)
        and n.get("effect_of") not in holds
        and not _from_this_matchup(n, own, enemy)
        and (
            when_at(n, decision, rnd)
            if decision is not None
            else not timed(n) and (at == "*" or (n.get("at") or None) == at)
        )
        and not (at == "bid" and (n.get("evidence") or {}).get("halves_agree") is False)
        and _matches(n, own, enemy, eff, live)
    ]
    picked, dropped, untested, chars, more = [], [], [], 0, 0
    eligible = [n for n in matched if include_weak or _eligible(n)]
    more += len(matched) - len(eligible)
    # the same fact in several scopes: keep the most specific note of each (condition, sign)
    best: dict = {}
    by_rank = sorted(eligible, key=_rank_key)
    for n in sorted(by_rank, key=_specificity, reverse=True):  # stable: within a specificity, the rank order
        best.setdefault((_cond(n), n.get("sign", "+")), n)
    for n in by_rank:
        keep = best[(_cond(n), n.get("sign", "+"))]
        if keep is not n:
            dropped.append({"id": n["id"], "repeats": keep["id"]})
    eligible = sorted(best.values(), key=_rank_key)
    if decision is not None:
        # S321 (notes follow the board): at a decision a note whose board condition holds now comes before one with no
        # condition (stable: the rank order within each)
        eligible.sort(key=lambda n: 0 if (when_of(n) or {}).get("cond") else 1)
    partners: dict = collections.Counter()
    skipped: list = []  # eligible, passed over for the limit or the budget (in rank order)
    passed: list = []  # S307: eligible, dropped only as "untested with" (in rank order)
    for n in eligible:
        if len(picked) >= limit:
            more += 1
            skipped.append(n)
            continue
        bad, same_untested, other_untested = None, [], []
        if n.get("leans") == "passive":
            pas = next((p for p in picked if p.get("leans") == "passive"), None)
            if pas is not None:
                dropped.append({"id": n["id"], "passive_with": pas["id"]})
                continue
        for p in picked:
            clash = _text_clash(p, n, subjects)
            if clash:
                bad = clash
                break
            v = _pair_verdict(cands, p, n, pair_min)
            if v == "against":
                bad = {"id": n["id"], "works_against": p["id"]}
                break
            if v == "untested":
                (same_untested if _scope_class(p) == _scope_class(n) else other_untested).append(p)
        if bad is None and same_untested:
            full = [p for p in same_untested if partners[p["id"]] >= UNTESTED_MAX]
            if full or len(same_untested) > UNTESTED_MAX:
                bad = {"id": n["id"], "untested_with": (full or same_untested)[0]["id"]}
        if bad:
            dropped.append(bad)
            if "untested_with" in bad:
                passed.append(n)  # S307: may still fill the gain side (_gain_side)
            continue
        line = len(render_line(n)) + 1
        if chars + line > max_chars:
            more += 1
            skipped.append(n)
            continue
        picked.append(n)
        chars += line
        for p in same_untested:
            partners[p["id"]] += 1
            partners[n["id"]] += 1
        for p in same_untested + other_untested:
            untested.append([p["id"], n["id"]])
    weak = sorted(
        (n for n in matched if not _eligible(n) and not include_weak and _well_supported(n)),
        key=_rank_key,
    )
    if at is None and decision is None:  # S307: the plan-time block only; a decision's facts are not traded for balance
        chars, more = _gain_side(
            picked, skipped, dropped, untested, cands, pair_min, chars, more, max_chars, limit, weak, subjects, passed
        )
    untested.sort(key=lambda t: ([x["id"] for x in picked].index(t[0]), [x["id"] for x in picked].index(t[1])))
    return {"picked": picked, "chars": chars, "more": more, "dropped": dropped, "untested": untested}


# --- the card-facts guard ------------------------------------------------------------------------------------------


def _card_check(text: str):
    import card_facts

    return card_facts.check(text)


EFFECT_SOURCE = "measured in another matchup"  # S307: the clause every borrowed note carries (check refuses it missing)
GAME_NUMBER_RX = re.compile(r"(?<![\w.])0\d{2}(?![\w.])|\b(?:in|game|games|lost|won)\s+(?:0\d{2}|1[01]\d)\b")
INTERNAL_ID_RX = re.compile(r"\b(?:[A-Za-z][\w-]*:)?\d{3}p[12]\b|\b[a-z]+(?:_[a-z0-9]+)+\b")


def wording_refusals(text: str, seeker_keys=None) -> list:
    """S304: internal names in a note text: a game number ("in 105", "(084, 090)"), a seat-game tag or snake_case id
    ("096p1", "li_graze_mill"), a Seeker key in lower case ("liena") or a key spelled for a Seeker whose name differs
    ("Nartak" for Nar'Tak)."""
    out = []
    if GAME_NUMBER_RX.search(text):
        out.append(f"a game number in the text: {GAME_NUMBER_RX.search(text).group(0)!r}")
    m = INTERNAL_ID_RX.search(text)
    if m:
        out.append(f"an internal id in the text: {m.group(0)!r}")
    for key, proper in sorted((seeker_keys if seeker_keys is not None else SEEKER_SPELLING).items()):
        flags = re.IGNORECASE if proper and proper != key.capitalize() else 0
        m = re.search(rf"(?<![\w']){key}(?!\w)", text, flags)
        if m:
            out.append(f"a Seeker key in the text: {m.group(0)!r} (write {proper or key.capitalize()!r})")
    return out


def check(store: dict, card_check=None, known_when=None, card_names=None, seeker_keys=None) -> list:
    """Notes the card-facts guard refuses (card_facts.check on the text as shown), and notes over TEXT_MAX. S300: an
    effect key that is not one of EFFECT_TAGS; with `known_when`, a `when` tag the connector does not establish; with
    `card_names`, a `needs_*` card the card data does not hold. S304: internal names in the text (wording_refusals:
    game numbers, seat-game tags and ids, Seeker keys; `seeker_keys` default SEEKER_SPELLING); with `card_names`, an
    effect-keyed version (`scope: "effect"`) that names a card (it must hold for any deck with the effect)."""
    out = []
    for n in store.get("notes") or []:
        refs = []
        k = n.get("keys") or {}
        for t in list(k.get("effects") or []) + list(k.get("effects_all") or []):
            bare = str(t).split(":", 1)[-1]
            if bare not in EFFECT_TAGS and bare not in COMMUNITY_EFFECT_TAGS:
                refs.append(f"unknown effect tag {bare!r}")
        # S318: the `when` object (decision kinds, rounds, cond tags the connector establishes)
        refs += when_problems(n.get("when"), known_when)
        if n.get("origin") is not None and n.get("origin") not in ORIGINS:
            refs.append(f"origin {n.get('origin')!r} (one of {', '.join(ORIGINS)})")
        if written(n):
            # S321: a written mechanism is shown at its decision only, and has nothing measured
            if not timed(n):
                refs.append("a written note needs `when.decision` (it is shown at its decision only)")
            if n.get("candidate") or n.get("for_games") or n.get("against_games"):
                refs.append("a written note has no candidate or games (nothing measured)")
        if timed(n) and n.get("at") is not None:
            refs.append("both `at` and `when.decision`: time it with `when` only")
        refs += favours_problems(n.get("favours"))
        if borrowed(n):
            # S307: a borrowed note says which side holds each effect, and where its figure comes from
            for t in list(k.get("effects") or []) + list(k.get("effects_all") or []):
                if ":" not in str(t):
                    refs.append(f"an effect-keyed note needs own: or enemy: on its tag {t!r} (whose deck holds it)")
            live = n.get("status", "live") == "live" and n.get("kind", "play") == "play"
            if live and EFFECT_SOURCE not in render(n):
                refs.append(f"an effect-keyed note must say where its figure comes from ({EFFECT_SOURCE!r})")
        if card_names is not None:
            for c in list(n.get("needs_own") or []) + list(n.get("needs_enemy") or []):
                if c not in card_names:
                    refs.append(f"needs a card not in the card data: {c!r}")
            if n.get("scope") == "effect":
                named = sorted(
                    c
                    for c in card_names
                    if len(c) >= 4 and re.search(rf"(?<!\w){re.escape(c)}(?!\w)", n.get("text", ""))
                )
                if named:
                    refs.insert(0, f"an effect-keyed note names a card: {', '.join(named)}")
        if n.get("kind", "play") == "play":
            refs += wording_refusals(render(n), seeker_keys)
            if n.get("sign") == "=" and NULL_ADVICE_RX.search(render(n)):
                # S313: a measured "no difference" is a fact, never advice (why6: bid_null read as "do not bid")
                refs.append(f"a null result worded as advice: {NULL_ADVICE_RX.search(render(n)).group(0)!r}")
        if len(n.get("text", "")) > TEXT_MAX:
            refs.append(f"text too long: {len(n['text'])} characters (max {TEXT_MAX})")
        if n.get("at") is not None and n.get("at") not in AT_KEYS:
            refs.append(f"unknown at {n.get('at')!r} (one of {', '.join(AT_KEYS)})")
        fn = card_check or _card_check
        r, _n = fn(render(n))
        refs += list(r)
        if refs:
            out.append({"id": n.get("id"), "refusals": refs})
    return out


# --- effect tags ------------------------------------------------------------------------------------------------------

# tag: (card types the text is read on or None for any, regex over the card's text and its skills' texts)
_SPELL = ("channel", "swift")
EFFECT_TAGS = {
    "mill": (None, r"(?:its|their|the attacker's) owner discards the top|opponent discards the top"),
    "fast_draw": (None, r"refresh phase, draw an extra card"),
    "no_roll_damage_spell": (_SPELL, r"\bdeal \d+ damage"),
    "area_damage": (None, r"\b(?:to )?(?:all|each)(?: other)? units? (?:within|nearby)|units within \d+ inches suffer"),
    "spell_cancel": (None, r"\bcancel (?:it|that spell)\b"),
    "spell_tax": (None, r"spells your opponents play cost \d+ extra echo"),
    "spell_immunity": (None, r"whenever a spell would affect this unit, it may ignore"),
    "forced_charge": (None, r"must charge"),
    "damage_absorb": (None, r"absorb damage that would be dealt to a nearby ally"),
    "unpreventable_damage": (None, r"cannot be prevented, absorbed"),
    "ability_strip": (None, r"loses all abilities"),
    "own_unit_sacrifice": (
        _SPELL,
        r"(?:that ally|it) is defeated|defeat (?:an?|a non-seeker) (?:\w+ )?ally you own|defeat those allies",
    ),
    "graze_proof": (None, r"graze is scored against this unit, it prevents the damage"),
    "echo_drain": (None, r"(?:owner|opponent)s? loses? \d+ echo|they lose \d+ echo"),
    "survive_lethal": (None, r"survives with 1 health"),
}


# Step 12 (community content, the `plan` community mode): effect tags the community notes and matchups are keyed on,
# kept OUT of EFFECT_TAGS so that deck_effect_tags, notes_view.effects_for and the mining stay as they were for every
# seat; read by community_deck_tags (notes_view.community_effects, `enemy_left:<tag>` in notes_view.community_tags).
# damage_prevent: a spell or a Legacy that prevents damage (Ward of Valcaris, Shield of Andravos, Price of Devotion,
# Resonant Guard; Andravon's Protection); hand_discard (fix round 3, decision 7): the opponent discards from its hand a
# card IT DOES NOT CHOOSE, as printed: a random card (Drown in Oblivion) or one the caster chooses (Demand Confession,
# Whispers from the Epitaph); never the top of its deck (that is `mill`). A discard whose text names no chooser is the
# discarder's choice and does not count (Enforce Balance's "must discard one card at a time"); Jinx ("each opponent
# discards a card") waits on the owner's rules answer and does not count until then.
COMMUNITY_EFFECT_TAGS = {
    "damage_prevent": (("channel", "swift", "legacy"), r"\bprevent (?:up to (?:\d+|x)|all|the) damage"),
    "hand_discard": (None, r"\bdiscards? a random card\b|\bchoose [^.]*\bfor them to discard\b"),
}


def _texts(card: dict, skills: dict) -> list:
    t = [card.get("ability_text") or ""]
    for s in card.get("skills") or []:
        name = s.get("name") if isinstance(s, dict) else s
        e = skills.get(name) or {}
        t += list((e.get("levels") or {}).values())
    return t


def deck_effect_tags(deck, cards: dict, skills: dict, table: dict | None = None) -> list:
    """The effect tags of a deck ({card: copies} or [card, ...]): a tag holds when any card's text (or the text of a
    skill it prints, at any level) matches the tag's pattern, for the card types the tag reads. Pure; sorted. `table`:
    the tags read (default EFFECT_TAGS)."""
    names = list(deck) if not isinstance(deck, dict) else [k for k, v in deck.items() if v]
    out = set()
    for name in names:
        c = cards.get(name)
        if not c:
            continue
        text = " ".join(_texts(c, skills)).lower()
        for tag, (types, rx) in (EFFECT_TAGS if table is None else table).items():
            if types and c.get("card_type") not in types:
                continue
            if re.search(rx, text):
                out.add(tag)
    return sorted(out)


def community_deck_tags(deck, cards: dict, skills: dict) -> list:
    """Step 12: the COMMUNITY_EFFECT_TAGS of a deck (as deck_effect_tags). Pure; sorted."""
    return deck_effect_tags(deck, cards, skills, COMMUNITY_EFFECT_TAGS)


DATA = Path(__file__).resolve().parents[2] / "data"


def load_card_data(data_dir: Path = DATA) -> dict:
    def rd(name):
        try:
            return json.loads((data_dir / name).read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return {}

    db = rd("card_database.json")
    eff = rd("card_effect_tags.json")
    return {
        "cards": {c["name"]: c for c in db.get("cards") or [] if c.get("name")},
        "skills": rd("skill_taxonomy.json") or {},
        "decks": eff.get("decks") or {},
    }


def seeker_tags(seeker: str, data: dict) -> list:
    deck = (data.get("decks") or {}).get(seeker)
    return deck_effect_tags(deck, data["cards"], data["skills"]) if deck else []


def auto_effects(own: str, enemy: str, data: dict) -> list:
    return [f"own:{t}" for t in seeker_tags(own, data)] + [f"enemy:{t}" for t in seeker_tags(enemy, data)]


# --- the old shared lessons file, carried over once (S298) ------------------------------------------------------------

VERDICTS = ("keep", "drop", "connector")


def old_id(matchup: str, k: int) -> str:
    """An old note's id in a verdict file: `<matchup key>#<k>` (its 1-based place in that matchup's list)."""
    return f"{matchup}#{k}"


def old_note(matchup: str, k: int, text: str, verdict: str) -> dict:
    """An old note as a store note: weak evidence (no candidate, nothing measured), `source: old`, keyed to the two
    Seekers of its matchup for either seat (`keys.pair`); a connector verdict makes it `kind: connector` (never shown to
    a playing agent)."""
    a, _, b = str(matchup).partition("~")
    return {
        "id": f"old_{matchup}_{k}",
        "text": " ".join(str(text or "").split()),
        "keys": {"own": "any", "enemy": "any", "effects": [], "pair": [a, b]},
        "candidate": None,
        "sign": "+",
        "kind": "connector" if verdict == "connector" else "play",
        "status": "live",
        "source": "old",
        "evidence": {"strength": "weak", "source": "old", "gain_lo": -1.0, "n_with": 0, "n_without": 0},
    }


def read_verdicts(path) -> dict:
    """{old id: verdict} from a text file of lines `<id>: keep | drop | connector` (`#` starts a comment), or a JSON
    object of the same. ValueError on an unknown verdict."""
    t = Path(path).read_text(encoding="utf-8-sig")
    if t.lstrip().startswith("{"):
        raw = json.loads(t)
    else:
        raw = {}
        for ln in t.splitlines():
            if ln.lstrip().startswith("#"):
                continue  # a comment line (an id holds "#" itself: only a leading one, or " #" after it, comments)
            ln = re.sub(r"\s#.*$", "", ln)
            if not ln.strip():
                continue
            k, _, v = ln.rpartition(":")
            raw[k.strip()] = v.strip()
    out = {}
    for k, v in raw.items():
        v = str(v).strip().lower()
        if v not in VERDICTS:
            raise ValueError(f"{k}: unknown verdict {v!r} (one of {', '.join(VERDICTS)})")
        out[str(k).strip()] = v
    return out


def import_old(old: dict, verdicts: dict, store: dict) -> dict:
    """The old shared file's live notes (its `matchups`: `<a>~<b>` keys; the old `<a>_vs_<b>` keys are another round's
    and skipped) into the store, by verdict: keep -> a weak play note, connector -> a connector note, drop or no verdict
    -> left out. A note already in the store (same id) is not added again. In place; returns counts."""
    have = {n.get("id") for n in store.setdefault("notes", [])}
    cnt = collections.Counter()
    for mk, rows in sorted((old.get("matchups") or {}).items()):
        if "~" not in mk:
            continue
        for k, e in enumerate(rows or [], 1):
            v = verdicts.get(old_id(mk, k))
            if v is None:
                cnt["no verdict"] += 1
                continue
            if v == "drop":
                cnt["dropped"] += 1
                continue
            n = old_note(mk, k, (e or {}).get("text", ""), v)
            if n["id"] in have:
                cnt["already in the store"] += 1
                continue
            store["notes"].append(n)
            have.add(n["id"])
            cnt["kept" if v == "keep" else "connector"] += 1
    return dict(cnt)


# --- command line -----------------------------------------------------------------------------------------------------


def _read(p):
    return json.loads(Path(p).read_text(encoding="utf-8"))


def _write(p, obj):
    Path(p).write_text(json.dumps(obj, indent=1, ensure_ascii=False) + "\n", encoding="utf-8")


def _write_candidates(p, res: dict) -> None:
    """Indented, with one pair to a line (the pairs are many and each is four short cells)."""
    body = json.dumps({k: v for k, v in res.items() if k != "pairs"}, indent=1, ensure_ascii=False)
    pairs = ",\n".join(f"  {json.dumps(k)}: {json.dumps(v, separators=(',', ':'))}" for k, v in res["pairs"].items())
    Path(p).write_text(body[:-2] + ',\n "pairs": {\n' + pairs + "\n }\n}\n", encoding="utf-8")


def format_selection(r: dict, own: str, enemy: str, effects) -> str:
    lines = [f"lessons for {own} vs {enemy} (effects: {', '.join(effects) or 'none'})", ""]
    lines += [render_line(n) for n in r["picked"]] or ["(no note matched)"]
    lines += ["", f"picked {len(r['picked'])} notes, {r['chars']} characters; {r['more']} more matched (lookup)"]
    for d in r["dropped"]:
        if "works_against" in d:
            why = f"works against {d['works_against']}"
        elif "repeats" in d:
            why = f"repeats {d['repeats']}"
        elif "gain_side_for" in d:
            why = f"made room for the gain side: {d['gain_side_for']}"
        elif "passive_with" in d:
            why = f"a second passive-leaning note beside {d['passive_with']}"
        elif "duplicate_of" in d:
            why = f"repeats the fact of {d['duplicate_of']} (same card and figure)"
        elif "conflicts_with" in d:
            why = f"a risk against a gain on the same card as {d['conflicts_with']}"
        else:
            why = f"untested with {d['untested_with']}"
        lines.append(f"dropped: {d['id']} ({why})")
    for a, b in r["untested"]:
        lines.append(f"untested together: {a} + {b}")
    lines.append("picked ids: " + ", ".join(n["id"] for n in r["picked"]))
    return "\n".join(lines) + "\n"


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(
        description=__doc__.splitlines()[0], formatter_class=argparse.RawDescriptionHelpFormatter
    )
    sub = ap.add_subparsers(dest="cmd", required=True)
    c = sub.add_parser("candidates", help="measure candidate lessons from mined.json (both seats)")
    c.add_argument("mined")
    c.add_argument("--manifest", action="append", default=[])
    c.add_argument("--out", required=True)
    c.add_argument("--min-cell", type=int, default=MIN_CELL)
    c.add_argument("--pair-min", type=int, default=PAIR_MIN)
    c.add_argument("--no-effect-scopes", action="store_true", help="no own_has:/enemy_has: scopes")
    a = sub.add_parser(
        "attach", help="fill each note's evidence from its candidate; retire notes the data turned against"
    )
    a.add_argument("notes")
    a.add_argument("candidates")
    s = sub.add_parser(
        "select",
        help="the deterministic pick for one game",
        description=select.__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    s.add_argument("notes")
    s.add_argument("--candidates", default=None, help="candidates.json, for the pair check (without it: all untested)")
    s.add_argument("--own", required=True)
    s.add_argument("--enemy", required=True)
    s.add_argument("--effects", default="", help="tags, comma-separated, bare or own:/enemy: prefixed")
    s.add_argument("--auto-effects", action="store_true", help="add both decks' tags from the repo's card data")
    s.add_argument("--live", default="", help="live condition tags, comma-separated")
    s.add_argument("--limit", type=int, default=5)
    s.add_argument("--max-chars", type=int, default=800)
    s.add_argument("--include-weak", action="store_true")
    s.add_argument("--decision", default=None, choices=DECISION_KINDS, help="S318: the notes timed to this decision")
    s.add_argument("--round", type=int, default=None, help="S318: the round, with --decision")
    s.add_argument("--json", action="store_true")
    k = sub.add_parser("check", help="notes the card-facts guard refuses")
    k.add_argument("notes")
    ag = sub.add_parser("attach-games", help="evidence for the notes resting on their own games, from mined.json")
    ag.add_argument("notes")
    ag.add_argument(
        "mined", nargs="+", help="mined.json files; RUN=mined.json tags that run's seat-games RUN:<num>p<seat>"
    )
    io_ = sub.add_parser("import-old", help="carry the old shared lessons file's notes over, by a verdict list")
    io_.add_argument("old", help="the old shared lessons file (lessons.json)")
    io_.add_argument("--verdicts", required=True, help="lines `<matchup>#<k>: keep | drop | connector`")
    io_.add_argument("--store", required=True, help="the notes store to add to (made when missing)")
    t = sub.add_parser("tags", help="a Seeker deck's effect tags")
    t.add_argument("--seeker", action="append", required=True)
    o = ap.parse_args(argv)

    if o.cmd == "candidates":
        games = _read(o.mined).get("games") or []
        tags = None
        if not o.no_effect_scopes:
            data = load_card_data()
            seekers = {g.get(k) for g in games for k in ("seeker", "enemy")}
            tags = {sk: seeker_tags(sk, data) for sk in sorted(x for x in seekers if x)}
        res = compute_candidates(games, load_manifests(o.manifest), o.min_cell, o.pair_min, tags)
        res["effect_tags_by_seeker"] = tags
        _write_candidates(o.out, res)
        cs = res["candidates"].values()
        cnt = collections.Counter(x["strength"] for x in cs)
        print(
            f"{res['seat_games']} seat-games ({res['skipped_not_in_manifest']} skipped); {len(res['candidates'])} "
            f"candidates: {dict(sorted(cnt.items()))}; {len(res['pairs'])} pairs stored (a cell with >= {res['pair_min']})"
        )
        return 0
    if o.cmd == "attach":
        store = _read(o.notes)
        attach(store, _read(o.candidates))
        _write(o.notes, store)
        st = collections.Counter(n.get("status") for n in store.get("notes") or [])
        print(f"{len(store.get('notes') or [])} notes: {dict(sorted(st.items()))}")
        for n in store.get("notes") or []:
            if n.get("status") == "retired":
                print(f"retired: {n['id']}: {n.get('retired_reason')}")
        return 0
    if o.cmd == "select":
        store = _read(o.notes)
        cands = _read(o.candidates) if o.candidates else {"pairs": {}, "pair_min": PAIR_MIN}
        eff = [x for x in o.effects.split(",") if x.strip()]
        if o.auto_effects:
            eff += auto_effects(o.own, o.enemy, load_card_data())
        r = select(
            store,
            cands,
            o.own,
            o.enemy,
            eff,
            [x for x in o.live.split(",") if x.strip()],
            o.limit,
            o.max_chars,
            o.include_weak,
            decision=o.decision,
            rnd=o.round,
        )
        if o.json:
            print(json.dumps({**r, "picked": [n["id"] for n in r["picked"]]}, indent=1))
        else:
            sys.stdout.write(format_selection(r, o.own, o.enemy, eff))
        return 0
    if o.cmd == "attach-games":
        store = _read(o.notes)
        attach_games(store, read_mined_args(o.mined))
        _write(o.notes, store)
        gs = [n for n in store.get("notes") or [] if n.get("source") == "games"]
        st = collections.Counter((n.get("status"), (n.get("evidence") or {}).get("strength")) for n in gs)
        print(f"{len(gs)} notes on their own games: " + ", ".join(f"{a}/{b}: {c}" for (a, b), c in sorted(st.items())))
        for n in gs:
            e = n.get("evidence") or {}
            odd = {k: e[k] for k in ("mixed", "wrong_seat", "unknown") if k in e}
            if odd or n.get("status") == "retired":
                print(f"{n['id']}: {n.get('retired_reason') or ''} {odd}".rstrip())
        return 0
    if o.cmd == "check":
        import notes_view  # noqa: PLC0415

        names = set(load_card_data()["cards"])
        out = check(
            _read(o.notes),
            known_when=notes_view.KNOWN_COND,  # S321: the plain tags and the "<kind>:<arg>" ones
            card_names=names or None,
            seeker_keys=SEEKER_SPELLING,
        )
        for r in out:
            print(f"{r['id']}: " + " | ".join(r["refusals"]))
        print(f"{len(out)} notes refused")
        return 1 if out else 0
    if o.cmd == "import-old":
        st = _read(o.store) if Path(o.store).is_file() else {"notes": []}
        cnt = import_old(_read(o.old), read_verdicts(o.verdicts), st)
        _write(o.store, st)
        print(", ".join(f"{k}: {v}" for k, v in sorted(cnt.items())) or "nothing to import")
        return 0
    if o.cmd == "tags":
        data = load_card_data()
        for sk in o.seeker:
            print(f"{sk}: {', '.join(seeker_tags(sk, data))}")
        return 0
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
