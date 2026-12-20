"""Agent bridge: replay recorded console games through the hint registry (core.HINTS, each alone; the lookups'
pointer, core.LOOKUP_HINT_ROWS, with `--pointer`) and report, per hint, how often it would fire per game and what the
pilot did next. It measures whether the model NEEDS a hint, not whether it obeys.

    python scripts/agent_bridge/audit_hints.py <game folder> [<game folder> ...] [--json out.json]
    python scripts/agent_bridge/audit_hints.py --pointer <game folder> [...] [--json out.json]

`--pointer` replays every game with the lookups on and every general hint competing for the reply (the pointer under
the same limits), each decision with the `deck enemy` answer recorded most recently before it, else a stand-in (the
enemy's printed list less every card the record's public lines show leaving before it: bid, cast, deployed, equipped,
discarded; an upper bound, counted apart), and for every pointer line shown re-checks by itself whether the threat was
live this round (docs/dev/agent_lookups.md): a deck card the enemy can play now (its echo covers the cheapest way, and
a card from hand needs a card in its public hand), a spell the unit may not ignore (Spell Immunity), damage without a
roll whose printed amount, raised by an enemy unit still to activate and less the unit's own Resistance, reaches its
health.

A game folder is a headless console game's record (serve / start_game's workdir): req/<n>.json (each request the
bridge sent the game side) and out/<n>.txt (its answer); or a TTS mod game's views.jsonl (AGENT_BRIDGE_RECORD_VIEWS=1:
the decisions and views only). The decisions and the views the bridge read are in it, so each
hint is run on each (decision, view) pair as the live bridge would, alone (one Core per hint, every other hint off:
its own edge-triggered fires, no competition for the reply budget). The `deck enemy` answer is in a record only when
the pilot asked for it; otherwise the audit answers with the enemy Seeker's printed standard list, every copy still to
come (an upper bound: the record has no piles), and says so.

Per fire it reads what followed:
  - a play: did the pilot take that line in the same activation (the play's verb in an answered option's label)?
    "missed" = it did not; a hint the pilot already takes unprompted is not needed;
  - a risk: did the loss it names follow within the round (the unit it names gone from the next views of the round)?
    Hints with no such loss to read are reported as fires only.

docs/dev/agent_hints.md, "The audit".
"""

from __future__ import annotations

import argparse
import collections
import copy
import json
import os
import re
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE / "tests"))

# a play's verb in an answered option's label (lower case), per play hint
PLAY_VERBS = {
    "proxy_attack": ("skill spirit master",),
    "heal_burst": ("cast somber surrender",),
    "pact_line": ("cast pact of demise",),
}
# a risk's loss: the unit the fact names is gone within the round (key index of the unit code in the fact key)
RISK_UNIT = {"low_health": 0, "lone_engager": 0, "husk_lands": 0}


def _num_key(p: Path) -> int:
    return int(p.stem)


def load_game(folder: Path) -> list:
    """The record in order: [(op, request, answer)]."""
    out = []
    for req in sorted((folder / "req").glob("*.json"), key=_num_key):
        n = req.stem
        ans = folder / "out" / f"{n}.txt"
        try:
            r = json.loads(req.read_text(encoding="utf-8"))
            a = json.loads(ans.read_text(encoding="utf-8")) if ans.exists() else None
        except ValueError:
            continue
        out.append((r.get("op"), r, a))
    return out


def seats(folder: Path) -> tuple[str | None, str | None]:
    """(the piloted seat's Seeker key, the enemy's) from decisions.jsonl's first row (p1 / p2 / me)."""
    f = folder / "decisions.jsonl"
    if not f.exists():
        return None, None
    try:
        row = json.loads(f.read_text(encoding="utf-8").split("\n", 1)[0])
    except ValueError:
        return None, None
    me = row.get("me") or "player1"
    p1, p2 = str(row.get("p1") or "").split(":")[0], str(row.get("p2") or "").split(":")[0]
    return (p1, p2) if me == "player1" else (p2, p1)


def standard_piles(enemy: str | None) -> dict:
    import decks

    deck = decks.TAGS["decks"].get(enemy or "") or {}
    return {
        "piles": True,
        "standard": True,
        "cards": [{"card": c, "n": n, "left": n} for c, n in deck.items()],
        "reuse": [],
        "_assumed": True,
    }


class _Rec:
    """A stand-in adapter: the replay's `deck enemy` answer."""

    def __init__(self):
        self.deck = {}

    def query(self, op, **kw):
        return self.deck if op == "deck" else {}


def audit_game(folder: Path) -> dict:
    os.environ["AGENT_BRIDGE_STRATEGY"] = "1"  # the per-Seeker layer on (off by default)
    import core as C

    mine, enemy = seats(folder)
    rec = load_game(folder)
    # the decisions shown, each with the view read after it, and the answers given to it
    steps: list = []
    cur = None
    deck_answer = None
    for op, r, a in rec:
        if op == "decision" and isinstance(a, dict) and a.get("status") == "decision":
            cur = {"d": a, "v": None, "answers": []}
            steps.append(cur)
        elif op == "answer" and isinstance(a, dict):
            if cur is not None and r.get("id") == cur["d"].get("id"):
                o = next((x for x in cur["d"].get("options") or [] if x.get("code") == r.get("code")), {})
                cur["answers"].append(str(o.get("label") or r.get("value") or "").lower())
            nxt = a.get("next")
            if isinstance(nxt, dict) and nxt.get("status") == "decision":
                cur = {"d": nxt, "v": None, "answers": []}
                steps.append(cur)
        elif op == "view" and isinstance(a, dict) and isinstance(a.get("view"), dict) and cur is not None:
            if cur["v"] is None:
                cur["v"] = a["view"]
        elif op == "deck" and (r.get("name") == "enemy" or r.get("side") == "enemy") and isinstance(a, dict):
            deck_answer = a
    if not rec:
        # a TTS mod game's record (AGENT_BRIDGE_RECORD_VIEWS=1): views*.jsonl, one {d, v} per decision shown; the
        # answers are not in it, so the plays' "taken" reads nothing there
        for f in sorted(folder.glob("views*.jsonl")):
            for line in f.read_text(encoding="utf-8").splitlines():
                try:
                    row = json.loads(line)
                except ValueError:
                    continue
                steps.append({"d": row.get("d") or {}, "v": row.get("v"), "answers": []})
    steps = [s for s in steps if s["v"] is not None]
    assumed = deck_answer is None
    piles = deck_answer or standard_piles(enemy)
    result: dict = {"game": folder.name, "seeker": mine, "enemy": enemy, "views": len(steps), "piles_assumed": assumed}
    per: dict = {}
    # HINTS, each alone (the lookups' pointer, core.LOOKUP_HINT_ROWS, has its own replay: `--pointer`, pointer_rate,
    # which needs the lookups on, every general hint competing and the `deck enemy` answer recorded at each decision)
    for name, h in C.HINTS.items():
        os.environ["AGENT_BRIDGE_HINTS_OFF"] = ",".join(n for n in C.ALL_HINTS if n != name)
        try:
            ad = _Rec()
            ad.deck = piles
            core = C.Core(ad)
            core.strategy = True
            core.lookups = False
            fires = []
            for i, s in enumerate(steps):
                d, v = s["d"], copy.deepcopy(s["v"])
                core._view_lines(v)
                before = dict(core.hint_counts)
                core._hint_lines(d, v)
                if core.hint_counts.get(name, 0) > before.get(name, 0):
                    keys = [
                        k for k, st in core.hint_state.items() if k[0] == name and st.get("round") == v.get("round")
                    ]
                    fires.append((i, keys[-1] if keys else (name,)))
        finally:
            os.environ.pop("AGENT_BRIDGE_HINTS_OFF", None)
        row = {"kind": h.kind, "group": h.group, "fires": len(fires)}
        if name in PLAY_VERBS:
            took = 0
            for i, _k in fires:
                rnd = steps[i]["v"].get("round")
                unit = steps[i]["d"].get("unit")
                act = []
                for s in steps[i:]:
                    if s["v"].get("round") != rnd or (s["d"].get("type") == "action_select_unit" and s is not steps[i]):
                        break
                    if unit and s["d"].get("unit") not in (None, unit):
                        break
                    act += s["answers"]
                took += any(a.startswith(PLAY_VERBS[name]) for a in act)
            row.update({"taken": took, "missed": len(fires) - took})
        elif name in RISK_UNIT:
            lost = 0
            for i, k in fires:
                uid = k[1 + RISK_UNIT[name]] if len(k) > 1 + RISK_UNIT[name] else None
                rnd = steps[i]["v"].get("round")
                later = [s["v"] for s in steps[i + 1 :] if s["v"].get("round") in (rnd, (rnd or 0) + 1)]
                gone = bool(later) and not any(
                    str(u.get("id")) == uid and (u.get("hp") or 0) > 0 for u in later[-1].get("units") or []
                )
                lost += gone
            row.update({"loss_followed": lost})
        elif name == "one_defeat_to_40":
            # the side the fact names reached the win total by the views of that round or the next
            reached = 0
            for i, k in fires:
                side = k[1] if len(k) > 1 else "risk"
                rnd = steps[i]["v"].get("round")
                win = steps[i]["v"].get("win_at") or 40
                later = [s["v"] for s in steps[i + 1 :] if s["v"].get("round") in (rnd, (rnd or 0) + 1)]
                who = "opp" if side == "risk" else "me"
                reached += any(((x.get(who) or {}).get("mastery") or 0) >= win for x in later)
            row.update({"loss_followed": reached})
        elif name == "self_damage_reach":
            # the amount chosen at that prompt is one the line names (it leaves the unit at or below the smallest
            # enemy no-roll damage)
            into = 0
            for i, _k in fires:
                lines = core._hint_self_damage_reach(steps[i]["d"], copy.deepcopy(steps[i]["v"])) or []
                m = re.search(r"amounts of (\d+) or more", lines[0][2] if lines else "")
                cut = int(m.group(1)) if m else None
                amt = [int(x) for a_ in steps[i]["answers"] for x in re.findall(r"^amount (\d+)", a_)]
                into += bool(cut and amt and max(amt) >= cut)
            row.update({"loss_followed": into})
        per[name] = row
    result["hints"] = per
    return result


# the public lines of a record that show a card of the enemy's leaving its deck and hand (played, bid, discarded,
# deployed, equipped); {C} its colour, {S} its seat (lua: BID REVEAL, the [spell]/[swift] cast lines, deploys, equips)
SEEN_LINES = (
    r"\b{C} bid (.+?) \(echo",
    r"\[(?:spell|swift)\] {C} casts (.+?)(?= \((?:channel|swift)\)| on | \{{|\"|$)",
    r"\b{S} deploys (.+?)(?=\"|$| \()",
    r"\b{S} equips (.+?) on ",
    r"\b{S} discards (.+?)\.",
)
SEAT_COLOUR = {"player1": "Red", "player2": "Blue"}


def enemy_seat(folder: Path) -> str | None:
    f = folder / "decisions.jsonl"
    try:
        row = json.loads(f.read_text(encoding="utf-8").split("\n", 1)[0])
    except (OSError, ValueError):
        return None
    return "player2" if (row.get("me") or "player1") == "player1" else "player1"


def seen_in(text: str, seat: str | None) -> collections.Counter:
    """The enemy's cards a record's text shows leaving (SEEN_LINES); a cast from its discard by a reuse effect ("C
    banishes X from C's discard pile" in the same reply) is not a second copy."""
    got: collections.Counter = collections.Counter()
    if not seat:
        return got
    c = SEAT_COLOUR[seat]
    for pat in SEEN_LINES:
        for m in re.finditer(pat.format(C=c, S=seat), text):
            card = m.group(1).strip()
            if "casts" in pat and f"{c} banishes {card} from {c}'s discard pile" in text:
                continue
            got[card] += 1
    return got


def stand_in(printed: dict, seen: collections.Counter) -> dict:
    """The audit's stand-in for a `deck enemy` answer the record lacks: the printed list less every card the record's
    public lines show leaving before that decision (an estimate: a card that leaves in a way the record does not word
    is still counted, so the stand-in is an upper bound of what is left)."""
    out = dict(printed)
    out["cards"] = [dict(c, left=max(0, int(c.get("left") or 0) - seen.get(c["card"], 0))) for c in printed["cards"]]
    out["_seen"] = dict(seen)
    return out


def steps_with_deck(folder: Path) -> list:
    """The decisions shown, each with the view read after it, the `deck enemy` answer recorded most recently before
    it (None when none was) and the enemy cards its public lines showed leaving before it: [{"d", "v", "deck",
    "seen"}]."""
    steps: list = []
    cur = None
    deck = None
    seat = enemy_seat(folder)
    seen: collections.Counter = collections.Counter()
    for op, r, a in load_game(folder):
        if op != "view" and isinstance(a, dict):
            seen += seen_in(json.dumps(a, ensure_ascii=False), seat)
        if op == "decision" and isinstance(a, dict) and a.get("status") == "decision":
            cur = {"d": a, "v": None, "deck": deck, "seen": collections.Counter(seen)}
            steps.append(cur)
        elif op == "answer" and isinstance(a, dict):
            nxt = a.get("next")
            if isinstance(nxt, dict) and nxt.get("status") == "decision":
                cur = {"d": nxt, "v": None, "deck": deck, "seen": collections.Counter(seen)}
                steps.append(cur)
        elif op == "view" and isinstance(a, dict) and isinstance(a.get("view"), dict) and cur is not None:
            if cur["v"] is None:
                cur["v"] = a["view"]
        elif op == "deck" and r.get("name") == "enemy" and isinstance(a, dict):
            deck = a
            if cur is not None:
                cur["deck"] = deck
    return [s for s in steps if s["v"] is not None]


def live_check(uid: str, why: list, d: dict, v: dict, deck: dict) -> list:
    """The classes of a pointer line that were live this round by the rule (decision B), re-checked here apart from
    threats.judge: the sources of each class (threats.sources), a deck card only when the enemy's echo covers its
    cheapest cost, a spell only when the unit has no Spell Immunity, a removal naming a non-Seeker unit not for a
    Seeker, damage without a roll only when its unconditional printed amount, plus the most an enemy unit still to
    activate raises a spell, less the unit's own Resistance (an item's "active only when ... half HP" at half health only), reaches its health,
    and the unit has no ready Persist."""
    import threats as T

    row = T.own_row(uid, v) or {}
    sr = T.sources(deck, v)
    echo = sr["echo"] or 0
    skills = str(row.get("skills") or "")
    immune = "Spell Immunity" in skills
    res = 0
    m = re.search(r"\bResistance (\d+)", skills)
    if m:
        res = int(m.group(1))
        half = (row.get("hp") or 0) * 2 <= (row.get("max_hp") or 0)
        # a Resistance its carried item grants only at half health (its printed phrase, never the item's name)
        att = " ".join(str((T._db().get(str(a)) or {}).get("ability_text") or "") for a in row.get("att") or [])
        only = re.search(
            r"Resistance (\d+) skill is active only when unit's health is lower than or equal than half HP", att
        )
        if only and not half:
            res = max(0, res - int(only.group(1)))
    hand = (v.get("opp") or {}).get("hand_size")
    amp = max([a.get("bonus") or 0 for a in sr["amp"] if a["kind"] == "table" and not a.get("exhausted")] + [0])
    out = []
    for k in why:
        ok = False
        for s in sr["classes"].get(k) or []:
            if s["kind"] == "deck":
                # a copy from hand (none with an empty hand: the public hand size) at its printed cost, or one a reuse
                # effect takes from a discard at that effect's cost
                ways = [s.get("printed")] if s.get("left") and hand != 0 else []
                ways += [s.get("reuse_cost")] if s.get("discard") or s.get("yours") else []
                if not any(not isinstance(c, int) or c <= echo for c in ways):
                    continue
            if s.get("spell") and immune:
                continue
            if k == "removal" and row.get("seeker") and "non-Seeker" in (s.get("text") or ""):
                continue
            if k == "no_roll":
                base = s.get("base")
                if base is None or ("Persist" in skills and not row.get("exhausted")):
                    continue
                if base + (amp if s.get("spell") else 0) - res < (row.get("hp") or 0):
                    continue
            if k == "forced" and s["kind"] == "table" and s.get("exhausted"):
                continue
            ok = True
            break
        if ok:
            out.append(k)
    return out


def pointer_rate(folders: list) -> dict:
    """The pointer's firing rate over recorded games (`--pointer`), with every line's live classes."""
    os.environ["AGENT_BRIDGE_STRATEGY"] = "0"
    import core as C
    import threats as T

    games = []
    for folder in folders:
        mine, enemy = seats(folder)
        printed = standard_piles(enemy)
        ad = _Rec()
        core = C.Core(ad)
        core.lookups = True
        fires, menus = [], 0
        steps = steps_with_deck(folder)
        for i, s in enumerate(steps):
            d, v = s["d"], copy.deepcopy(s["v"])
            ad.deck = s["deck"] or stand_in(printed, s["seen"])
            core._view_lines(v)
            if d.get("type") == "action_choose_action" and d.get("own_activation"):
                menus += 1
            for ln in core._hint_lines(d, v):
                if not ln.startswith(C.POINTER_PREFIX):
                    continue
                uid = re.search(r"`threats (M\d+)`", ln).group(1)
                deck = T.adjust_resolving(ad.deck, v, d)
                why = dict(T.pointer_units(d, v, deck)).get(uid, [])
                live = live_check(uid, why, d, v, deck)
                fires.append(
                    {
                        "step": i,
                        "round": v.get("round"),
                        "unit": uid,
                        "why": why,
                        "live": live,
                        "real": bool(s["deck"]),
                        "hand": (v.get("opp") or {}).get("hand_size"),
                    }
                )
        recorded = any(s["deck"] for s in steps)
        games.append({"game": folder.name, "enemy": enemy, "menus": menus, "fires": fires, "recorded": recorded})
    return {"games": games}


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("folders", nargs="+")
    ap.add_argument("--json", default=None)
    ap.add_argument("--pointer", action="store_true", help="the lookups' pointer: rate and live share")
    a = ap.parse_args(argv)
    if a.pointer:
        r = pointer_rate([Path(f) for f in a.folders])
        for kind in (True, False):
            # a line read with a recorded `deck enemy` answer, or with the stand-in (the printed list less what the
            # record shows leaving): the stand-in's lines and their live share are an upper bound
            fs = [f for g in r["games"] for f in g["fires"] if f["real"] == kind]
            live = sum(1 for f in fs if f["live"] and f["live"] == f["why"])
            label = (
                "judged with a recorded `deck enemy` answer"
                if kind
                else "judged with the stand-in (printed list less the cards the record shows leaving; an upper bound)"
            )
            print(
                f"{label}: {len(fs)} lines; every class live {live}, some class live {sum(1 for f in fs if f['live'])}"
            )
        rec = [g for g in r["games"] if g["recorded"]]
        print(
            f"games with a recorded `deck enemy` answer: {len(rec)} ({sum(len(g['fires']) for g in rec)} lines); "
            f"without one: {len(r['games']) - len(rec)} ({sum(len(g['fires']) for g in r['games'] if not g['recorded'])}"
            " lines)"
        )
        n = len(r["games"])
        fs = [f for g in r["games"] for f in g["fires"]]
        menus = sum(g["menus"] for g in r["games"])
        print(f"{n} games; {len(fs)} lines, {len(fs) / max(1, n):.2f} a game, {len(fs) / max(1, menus):.3f} a menu")
        by = collections.Counter(k for f in fs for k in f["why"])
        print("reasons:", dict(by))
        if a.json:
            Path(a.json).write_text(json.dumps(r, indent=1), encoding="utf-8")
        return 0
    games = [audit_game(Path(f)) for f in a.folders]
    tot: dict = collections.defaultdict(lambda: collections.Counter())
    for g in games:
        for n, r in g["hints"].items():
            for k, x in r.items():
                if isinstance(x, int):
                    tot[n][k] += x
    print(
        f"{len(games)} games; piles assumed (no `deck enemy` in the record) in {sum(g['piles_assumed'] for g in games)}"
    )
    for n, c in tot.items():
        extra = " ".join(f"{k} {c[k]}" for k in ("taken", "missed", "loss_followed") if k in c)
        print(f"{n:22} fires {c['fires']:3} ({c['fires'] / max(1, len(games)):.1f}/game) {extra}")
    if a.json:
        Path(a.json).write_text(json.dumps(games, indent=1), encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
