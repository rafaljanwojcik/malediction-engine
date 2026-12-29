"""Mine recorded agent-bridge games for more than their outcome: the lead through the game, a mastery ledger that must
reconcile with the final score, own losses and their circumstances, per-situation rows, mechanical misplays and
resource use. Read-only: it never touches the game.

    python scripts/agent_bridge/mine_games.py <game folder or packed record> [...] [--json out.json] [--by set|plan]
        [--seat player1|player2] [--summary summary.md] [--pack out.json.xz]

A game folder is a headless console game's record (start_game's workdir): req/<n>.json (each request the bridge sent
the game side) and out/<n>.txt (its answer: the decisions, the answers, the engine's events, the structured views),
agent_trail.jsonl (the pilot's calls and the text replies it read) and decisions.jsonl (the seats). A packed record
(--pack) holds the same, trimmed to what this tool reads, in one xz-compressed JSON file (the test fixtures).

A two-agent game's folder (`serve --two-seats`: agent_trail_player1.jsonl and agent_trail_player2.jsonl) is mined
once per seat, or for the seat `--seat player1|player2` names: that seat's requests and answers, its own trail, the
seat taken from that trail. Each such game carries `seat`, `game_plan` and `lessons` (the seat's switches from the
trail's `seat_switches` row; None when the host recorded none) and the game's seed; `--by plan` groups the games by
plan seat against control (`plan`, `control`, `unrecorded`).

Every metric, the record field it reads and its blind spots: docs/dev/game_metrics.md. A metric the record cannot
give is reported as None ("not available"), never guessed.
"""

from __future__ import annotations

import argparse
import collections
import contextlib
import hashlib
import json
import lzma
import math
import re
import statistics
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
RED = "player1"  # the mod's Red seat is player1 (Blue player2); the agent's own seat is read from decisions.jsonl

# --- loading ----------------------------------------------------------------------------------------------------

VIEW_KEEP_ME = ("mastery", "echo", "hand", "seeker", "seat", "best_shots", "gains", "spirit_master", "deck")
VIEW_KEEP_OPP = ("mastery", "echo", "seeker", "seat", "hand_size", "deck")
DEC_KEEP = ("id", "type", "unit", "unit_mine", "round", "own_activation", "ap", "status", "seat", "options")
# the setup decisions keep their INFO: the corner values (`corner N at (x,z), the enemy then deploys at corner M;
# value +X`) are in it, and the seat that lost the bid sees them nowhere else
SETUP_TYPES = ("setup_bid", "setup_bid_choice", "deployment_zone_choice")


def _num_key(p: Path) -> int:
    try:
        return int(p.stem)
    except ValueError:
        return -1


def _trim_view(v: dict) -> dict:
    out = {k: v.get(k) for k in ("round", "phase", "units", "husks", "win_at") if k in v}
    out["me"] = {k: (v.get("me") or {}).get(k) for k in VIEW_KEEP_ME if k in (v.get("me") or {})}
    out["opp"] = {k: (v.get("opp") or {}).get(k) for k in VIEW_KEEP_OPP if k in (v.get("opp") or {})}
    return out


def _trim_dec(d: dict) -> dict:
    out = {k: d.get(k) for k in DEC_KEEP if k in d}
    if d.get("type") in SETUP_TYPES and isinstance(d.get("info"), str):
        out["info"] = d["info"]
    if isinstance(d.get("stakes"), dict):  # a reaction window: the unit at stake and its attacker
        out["stakes"] = {k: d["stakes"].get(k) for k in ("unit", "attacker", "hp", "lethal")}
    if isinstance(out.get("options"), list):
        out["options"] = [
            {k: o.get(k) for k in ("code", "kind", "label", "ap", "target", "card", "price") if k in o}
            for o in out["options"]
            if isinstance(o, dict)
        ]
    return out


def _trim_answer(op: str, r: dict, a) -> tuple:
    """One (op, request, answer) entry cut to the fields this tool reads."""
    if not isinstance(a, dict):
        return (op, r, a)
    if op == "view":
        return (op, {"op": op}, {"view": _trim_view(a["view"])} if isinstance(a.get("view"), dict) else {})
    if op in ("answer", "decision"):
        keep = {k: a.get(k) for k in ("delivered", "events", "alarm", "moved_to", "status", "refused") if k in a}
        if op == "decision":
            keep.update(_trim_dec(a))
        if isinstance(a.get("next"), dict):
            keep["next"] = _trim_dec(a["next"])
        return (op, r, keep)
    if op == "toward":
        return (op, r, {k: a.get(k) for k in ("exposure", "x", "z") if k in a})
    return (op, r, {})


SEATS = ("player1", "player2")


def two_seat_folder(path: str | Path) -> bool:
    """A two-agent game's folder (`serve --two-seats`): one trail per seat, agent_trail_player1.jsonl and _player2."""
    p = Path(path)
    return p.is_dir() and (p / "agent_trail_player1.jsonl").exists()


def _read_trail(tf: Path) -> list:
    trail = []
    if tf.exists():
        for line in tf.read_text(encoding="utf-8", errors="replace").splitlines():
            try:
                o = json.loads(line)
            except ValueError:
                continue
            row = {"kind": o.get("kind"), "args": o.get("args"), "reply": str(o.get("reply") or "")}
            if o.get("seat"):
                row["seat"] = o.get("seat")
            trail.append(row)
    return trail


def load(path: str | Path, seat: str | None = None) -> dict:
    """A record: {name, entries: [(op, request, answer)], trail: [{kind, args, reply}], seats: (mine, enemy, seat)}.

    A two-agent game's folder (two_seat_folder) is read for ONE seat (`seat`, required there): that seat's requests
    and answers only, its own trail (agent_trail_<seat>.jsonl), the seat taken from that trail (decisions.jsonl names
    whichever seat decided first), and its game plan / lessons switches from the trail's `seat_switches` row (None
    when the host recorded none: host-wide switches)."""
    p = Path(path)
    if p.is_file():
        raw = lzma.decompress(p.read_bytes()) if p.suffix == ".xz" else p.read_bytes()
        rec = json.loads(raw.decode("utf-8"))
        rec["entries"] = [tuple(e) for e in rec["entries"]]
        return rec
    two = two_seat_folder(p)
    if seat is not None and seat not in SEATS:
        raise ValueError(f"--seat takes player1 or player2, not {seat!r}")
    if two and seat is None:
        raise ValueError(f"{p.name} is a two-agent game: name the seat (--seat player1 or player2)")
    if not two and seat is not None:
        raise ValueError(f"{p.name} is not a two-agent game (no agent_trail_player1.jsonl): --seat does not apply")
    entries = []
    for req in sorted((p / "req").glob("*.json"), key=_num_key):
        ans = p / "out" / f"{req.stem}.txt"
        try:
            r = json.loads(req.read_text(encoding="utf-8"))
            a = json.loads(ans.read_text(encoding="utf-8")) if ans.exists() else None
        except ValueError:
            continue
        if two and r.get("seat") != seat:
            continue  # the other seat's request: its own view, decisions and answers
        entries.append(_trim_answer(r.get("op"), r, a))
    trail = _read_trail(p / (f"agent_trail_{seat}.jsonl" if two else "agent_trail.jsonl"))
    seats = (None, None, RED)
    row = None
    df = p / "decisions.jsonl"
    if df.exists():
        try:
            row = json.loads(df.read_text(encoding="utf-8").split("\n", 1)[0])
            me = row.get("me") or RED
            if two:
                # the seat is the trail's own (every row names it), never decisions.jsonl's first decider
                me = next((t["seat"] for t in trail if t.get("seat")), seat)
            p1, p2 = str(row.get("p1") or "").split(":")[0], str(row.get("p2") or "").split(":")[0]
            seats = (p1, p2, me) if me == "player1" else (p2, p1, me)
        except ValueError:
            row = None
    rec = {"name": p.name, "entries": entries, "trail": trail, "seats": list(seats)}
    if df.exists():
        rec["decision_seq"] = decision_seq(df, seats[2])
    rows = _record_rows(p / "decisions" / "game_0.jsonl")
    if rows is not None:
        rec["record_rows"] = rows
    mrows = _mech_rows(p / "decisions" / "game_0.jsonl")  # S323: the mechanism counts' rows
    if mrows is not None:
        rec["mech_rows"] = mrows
    # a replay: the folder names the game id it replaces (eval_pairs.game_id) in a file `replay_of`
    rp = p / "replay_of"
    if rp.is_file():
        rec["replay_of"] = rp.read_text(encoding="utf-8").strip() or None
    if two:
        sw = next(
            (
                ((t.get("args") or {}).get("seat_switches") or {}).get(seats[2])
                for t in trail
                if t.get("kind") == "seat_switches"
            ),
            None,
        )
        # S302 (M15): the seat's summary file (calls, deciding seconds, the notes shown, the notes store's hash)
        sf = p / f"summary_{seat}.json"
        if sf.is_file():
            with contextlib.suppress(ValueError):
                rec["summary"] = json.loads(sf.read_text(encoding="utf-8"))
        rec["two_seat"] = {
            "seat": seats[2],
            "game_plan": sw.get("game_plan") if isinstance(sw, dict) else None,
            "lessons": sw.get("lessons") if isinstance(sw, dict) else None,
            "arm": arm_of(sw),
            "seed": row.get("seed") if isinstance(row, dict) else None,
        }
        if isinstance(sw, dict) and "deck" in sw:
            # S393: the deck the seat played, as the host recorded it (--deck-seat: the list's name and card counts;
            # None: its box deck); no key when the host had no --deck-seat (eval_pairs analyze checks it)
            rec["two_seat"]["deck"] = (
                {"name": str(sw["deck"]), "cards": dict(sw.get("deck_cards") or {})} if sw.get("deck") else None
            )
    return rec


def _h(obj) -> str:
    return hashlib.sha256(json.dumps(obj, sort_keys=True, default=str).encode("utf-8")).hexdigest()[:12]


def decision_seq(path: Path, seat: str) -> list:
    """S318 (fix round 7, the per-decision behaviour measures): the seat's decisions in decisions.jsonl, in order, each
    [kind, board, answer, first]: the decision type (or the item kind: placement, confirm_drop), a short hash of the
    position the seat saw, a short hash of its answer, and whether the answer is the built-in bot's first choice
    (bot_answers[0]; None without a bot list). decisions.jsonl records no menu order, so the bot's first choice is the
    reference "first option". Read whole; a bad line is skipped."""
    out: list = []
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        try:
            r = json.loads(line)
        except ValueError:
            continue
        if r.get("kind") != "decision" or r.get("me") != seat:
            continue
        d = r.get("decision") if isinstance(r.get("decision"), dict) else {}
        kind = d.get("type") or r.get("item_kind") or "?"
        ba = r.get("bot_answers") if isinstance(r.get("bot_answers"), list) else []
        ans = r.get("answer")
        first = (_h(ans) == _h(ba[0])) if ba else None
        out.append([str(kind), _h(r.get("position")), _h(ans), first])
    return out


RECORD_KINDS = ("claim", "swap", "defeat")  # S300: the match recorder's rows the relic track reads


def _record_rows(path: Path) -> list | None:
    """The match recorder's claim / swap / defeat rows (decisions/game_0.jsonl, both seats), or None without it."""
    if not path.is_file():
        return None
    out = []
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        if not any(k in line for k in ('"claim"', '"swap"', '"defeat"')):
            continue  # a cheap filter before parsing (the file is large; compact JSON)
        try:
            o = json.loads(line)
        except ValueError:
            continue
        if o.get("kind") in RECORD_KINDS:
            out.append(o)
    return out


# S323: the recorder's rows the mechanism counts read, each cut to the fields they use (both seats)
MECH_KINDS = ("deploy", "spell", "skill", "attack", "dmg", "claim", "swap", "defeat", "round_end", "result")
_MECH_KEEP = {
    "deploy": ("owner", "unit", "card", "round", "source"),
    "spell": ("seat", "card", "round"),
    "skill": ("seat", "unit", "skill", "round"),
    "attack": ("seat", "attacker", "target", "damage", "round", "act"),
    "dmg": ("amount", "by", "owner", "target", "round"),
    "claim": ("owner", "unit", "card", "relic", "round"),
    "swap": ("from_unit", "to_unit", "card", "card_type", "round"),
    "defeat": ("owner", "unit", "card", "killer", "killer_owner", "round"),
    "round_end": ("round",),
    "result": ("round",),
    "answer": ("seat", "unit", "a_kind", "menu", "type", "target", "round"),
    "decision": ("seat", "unit", "menu_seq", "round"),
}


def _mech_row(o: dict) -> dict | None:
    """One recorder row cut for the mechanism counts, or None when they do not read it: an answer only when it is a
    charge (`a_kind` or its value's action), a decision with its acting unit's engagement (dfeat.engaged_now) and the
    Seeker card of each seat (position.players), a spell's and a round end's unit ids as plain lists."""
    k = o.get("kind")
    if k == "answer":
        val = o.get("value") if isinstance(o.get("value"), dict) else {}
        if o.get("a_kind") != "charge" and val.get("action") != "charge":
            return None
    elif k not in MECH_KINDS and k != "decision":
        return None
    out = {"kind": k, **{f: o.get(f) for f in _MECH_KEEP[k] if f in o}}
    if k == "answer":
        out["a_kind"] = "charge"
    elif k == "decision":
        df = o.get("dfeat") if isinstance(o.get("dfeat"), dict) else {}
        if "engaged_now" in df:
            out["engaged"] = df["engaged_now"]
        pl = ((o.get("position") or {}) if isinstance(o.get("position"), dict) else {}).get("players")
        sk = {s: v.get("seeker") for s, v in (pl or {}).items() if isinstance(v, dict) and v.get("seeker")}
        if sk:
            out["seekers"] = sk
    elif k == "spell":
        us = (o.get("targets") or {}).get("units") if isinstance(o.get("targets"), dict) else None
        out["targets"] = [str(x) for x in us] if isinstance(us, list) else []
    elif k in ("round_end", "result"):
        out["units"] = [str(u.get("id")) for u in o.get("units") or [] if isinstance(u, dict) and u.get("id")]
    return out


def _mech_rows(path: Path) -> list | None:
    """S323: the match recorder's rows the mechanism counts read (decisions/game_0.jsonl, both seats, in order, each
    cut by _mech_row), or None without the file."""
    if not path.is_file():
        return None
    out = []
    keep = (*MECH_KINDS, "answer", "decision")
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        if not any(f'"kind":"{k}"' in line or f'"kind": "{k}"' in line for k in keep):
            continue
        if ('"kind":"answer"' in line or '"kind": "answer"' in line) and "charge" not in line:
            continue  # the many answers: only a charge is read (a cheap filter before parsing)
        try:
            o = json.loads(line)
        except ValueError:
            continue
        r = _mech_row(o) if isinstance(o, dict) else None
        if r is not None:
            out.append(r)
    return out


def _norm_name(s) -> str:
    return re.sub(r"[^a-z]", "", str(s or "").lower())


def mechanism(rows: list, seat: str, seeker_key: str | None = None) -> dict:
    """S323: per seat-game, the counts that show whether a tuned guide's plays happened, from the recorder's rows
    (_mech_rows), each defined for any deck:
    - seeker_first_deploy_round: the round of the seat's Seeker's first deploy (None: never deployed);
      seeker_deployed_by_spell: 1 when that deploy came from a spell that plays a unit (`source` spell_deploy, e.g.
      Answer the Call), else 0 (None: never deployed). The Seeker card is the seat's `seeker` in the decisions'
      position, else the deployed card whose name holds the Seeker key.
    - sacrifice_defeats: the seat's spells after which an own unit the spell targets was defeated with no enemy killer
      before the next spell or round end (a self-damage or sacrifice spell's defeat: Somber Surrender, Pact of Demise).
    - carrier_banish_casts: own relic carriers (claim / swap / defeat rows) that left the table with no defeat row, each
      booked to the seat's last spell targeting it before the round end that no longer lists it (Deadly Bargain).
    - seeker_charges: the seat's charge answers (a charge, a charge skill such as Rushdown) by its Seeker;
      seeker_chained_charges: those whose decision shows the Seeker already engaged (so with another enemy: a charge
      never targets an enemy it is engaged with); a charge with no decision row is not counted as chained.
    - largest_hit: the largest single damage the seat dealt to an enemy unit: an attack row's damage, or a dmg row on
      an enemy unit by an own unit (`by`), or with no `by` after the seat's own spell, skill or attack row (a skill
      attack such as Smite records no attack row); 0 when none.
    - seeker_skill:<name>: the Seeker's uses of each skill (skill rows by its unit).
    - best_activation_damage: the most attack damage one of the seat's units dealt in one activation (attack rows
      summed per activation `act` and attacker; 0 when none); activations_3plus_attacks: the activations in which one
      of its units made 3 or more attacks (Liastrum Mindcage's Single Minded, Onslaught, Sweep chains)."""
    rows = [r for r in rows or [] if isinstance(r, dict)]
    owner: dict = {}
    for r in rows:
        if r.get("kind") == "deploy" and r.get("unit"):
            owner[str(r["unit"])] = r.get("owner")
    cards = {str((r.get("seekers") or {}).get(seat)) for r in rows if (r.get("seekers") or {}).get(seat)}
    key = _norm_name(seeker_key)

    def is_seeker_card(card) -> bool:
        if cards:
            return str(card) in cards
        return bool(key) and key in _norm_name(card)

    seeker_units = {
        str(r["unit"])
        for r in rows
        if r.get("kind") == "deploy" and r.get("owner") == seat and r.get("unit") and is_seeker_card(r.get("card"))
    }
    first = next(
        (
            r
            for r in rows
            if r.get("kind") == "deploy" and r.get("owner") == seat and str(r.get("unit")) in seeker_units
        ),
        None,
    )
    out: dict = {
        "seeker_first_deploy_round": first.get("round") if first else None,
        "seeker_deployed_by_spell": (1 if first.get("source") == "spell_deploy" else 0) if first else None,
    }
    # sacrifice defeats
    sac = 0
    for i, r in enumerate(rows):
        if r.get("kind") != "spell" or r.get("seat") != seat:
            continue
        mine_t = {t for t in r.get("targets") or [] if owner.get(t) == seat}
        for x in rows[i + 1 :]:
            if x.get("kind") in ("spell", "round_end", "result"):
                break
            if (
                x.get("kind") == "defeat"
                and str(x.get("unit")) in mine_t
                and x.get("owner") == seat
                and x.get("killer_owner") in (None, seat)
            ):
                sac += 1
                break
    out["sacrifice_defeats"] = sac
    # relic carriers that left without a defeat, booked to the seat's last spell on them
    held: set = set()
    defeated = {str(r.get("unit")) for r in rows if r.get("kind") == "defeat"}
    last_spell: dict = {}
    seen_on_table: set = set()
    banish = 0
    for i, r in enumerate(rows):
        k = r.get("kind")
        if k == "claim" and r.get("owner") == seat:
            held.add(str(r.get("unit")))
        elif k == "swap" and r.get("card_type") == "relic":
            if str(r.get("from_unit")) in held:
                held.discard(str(r.get("from_unit")))
                if owner.get(str(r.get("to_unit"))) == seat:
                    held.add(str(r.get("to_unit")))
        elif k == "defeat":
            held.discard(str(r.get("unit")))
        elif k == "spell" and r.get("seat") == seat:
            for t in r.get("targets") or []:
                if t in held:
                    last_spell[t] = i
        elif k in ("round_end", "result"):
            now = set(r.get("units") or [])
            for u in sorted(set(last_spell)):
                if u not in now and u not in defeated:
                    banish += 1
                    held.discard(u)
                    del last_spell[u]
            seen_on_table |= now
    out["carrier_banish_casts"] = banish
    # charges by the Seeker, chained when its decision shows it engaged
    engaged = {r.get("menu_seq"): r.get("engaged") for r in rows if r.get("kind") == "decision" and "engaged" in r}
    charges = [
        r for r in rows if r.get("kind") == "answer" and r.get("seat") == seat and str(r.get("unit")) in seeker_units
    ]
    out["seeker_charges"] = len(charges)
    out["seeker_chained_charges"] = sum(1 for r in charges if engaged.get(r.get("menu")))
    # the largest single damage dealt to an enemy unit
    best, actor = 0, None
    for r in rows:
        k = r.get("kind")
        if k in ("spell", "skill", "attack"):
            actor = r.get("seat")
        if k == "attack" and r.get("seat") == seat and isinstance(r.get("damage"), int | float):
            best = max(best, r["damage"])
        elif k == "dmg" and r.get("owner") not in (None, seat) and isinstance(r.get("amount"), int | float):
            by = r.get("by")
            if (owner.get(str(by)) == seat) if by else actor == seat:
                best = max(best, r["amount"])
    out["largest_hit"] = best
    per_act: dict = collections.defaultdict(lambda: [0, 0])  # (act, attacker) -> [damage, attacks]
    for r in rows:
        if r.get("kind") == "attack" and r.get("seat") == seat and r.get("act") is not None:
            c = per_act[(r["act"], str(r.get("attacker")))]
            c[0] += r["damage"] if isinstance(r.get("damage"), int | float) else 0
            c[1] += 1
    out["best_activation_damage"] = max((c[0] for c in per_act.values()), default=0)
    out["activations_3plus_attacks"] = len({a for (a, _u), c in per_act.items() if c[1] >= 3})
    skills = collections.Counter(
        str(r.get("skill")) for r in rows if r.get("kind") == "skill" and str(r.get("unit")) in seeker_units
    )
    for name, n in sorted(skills.items()):
        out[f"seeker_skill:{name}"] = n
    return out


def relic_track(rows: list, seat: str) -> dict:
    """S300: the relic carriers from the recorder's rows, in order: a claim gives its unit the relic (S301 rows name
    the card, relic and husk; older rows the unit only), a deploy swap of a relic moves it to the receiving unit, a
    defeat drops it. {claims: [{round, side, unit, card, relic, husk}], swaps (relic swaps), deaths: [{round, side,
    unit, card, carrier, relic}]} with side "me" for the seat's own. A death is a carrier's when the recorder flagged it
    (its own `carrier`, written only when true; an old record without swap rows would otherwise keep a relic on a
    unit that handed it over, planeval2 033); the relic named is the track's."""
    held: dict = {}  # unit id -> relic name (None: a claim whose relic the row does not name)
    claims, deaths, swaps = [], [], 0

    def side(owner) -> str:
        return "me" if owner == seat else "opp"

    for r in rows or []:
        k = r.get("kind")
        if k == "claim":
            held[r.get("unit")] = r.get("relic")
            claims.append(
                {
                    "round": r.get("round"),
                    "side": side(r.get("owner")),
                    "unit": r.get("unit"),
                    "card": r.get("card"),
                    "relic": r.get("relic"),
                    "husk": r.get("husk"),
                }
            )
        elif k == "swap" and r.get("card_type") == "relic":
            swaps += 1
            fu = r.get("from_unit")
            relic = held.pop(fu, r.get("card")) if fu in held else r.get("card")
            held[r.get("to_unit")] = relic or r.get("card")
        elif k == "defeat":
            u = r.get("unit")
            relic = held.pop(u, None)
            relic = relic if r.get("carrier") else None
            deaths.append(
                {
                    "round": r.get("round"),
                    "side": side(r.get("owner")),
                    "unit": u,
                    "card": r.get("card"),
                    "carrier": bool(r.get("carrier")),
                    "relic": relic,
                }
            )
    return {"claims": claims, "swaps": swaps, "deaths": deaths}


def arm_of(sw: dict | None) -> str | None:
    """S298: a seat's measurement arm: as recorded (`arm` in its seat_switches row), else from its switches (an older
    record): "plan" (plan and lessons), "notes" (lessons only), "plan_only", "control"; None when not recorded."""
    if not isinstance(sw, dict):
        return None
    if sw.get("arm"):
        return str(sw["arm"])
    gp, le = sw.get("game_plan"), sw.get("lessons")
    if gp is None and le is None:
        return None
    return {(True, True): "plan", (False, True): "notes", (True, False): "plan_only"}.get(
        (bool(gp), bool(le)), "control"
    )


def records(path: str | Path, seat: str | None = None) -> list:
    """The records of one folder or packed file: a two-agent game's folder gives one per seat (or the seat named).
    S320 (triage8 L-P18: mine_out.txt's phantom "1*" and "2*" rows, an unexpanded pattern mined as an empty game): a
    path that is neither a folder nor a file is refused (ValueError)."""
    if not Path(path).exists():
        raise ValueError(f"no game folder or record at {str(path)!r}")
    if seat is None and two_seat_folder(path):
        return [load(path, s) for s in SEATS]
    return [load(path, seat)]


def pack(rec: dict, out: Path) -> None:
    out.write_bytes(lzma.compress(json.dumps(rec, separators=(",", ":")).encode("utf-8"), preset=9))


# --- the timeline -------------------------------------------------------------------------------------------------

ACT_RE = re.compile(r"^activate (M\d+)\b")
DEF_RE = re.compile(r"defeat: (you|enemy) \+(\d+)(?:, (you|enemy) -(\d+))?")
KILL_RE = re.compile(r"together kill (\d+)%")
CLAIM_RE = re.compile(r"^(Red|Blue)(?: \((?:you|enemy)\))? claims (.+?) with (.+?): \+(\d+) Mastery")
# S292: a claim event's side and the total it names ("... +10 Mastery (now 30)")
CLAIM_NOW_RE = re.compile(r"^(Red|Blue)(?: \((?:you|enemy)\))? claims .+?: \+\d+ Mastery \(now (-?\d+)\)")
CAST_RE = re.compile(
    r"^\[(spell|swift)\] (Red|Blue)(?: \((?:you|enemy)\))? casts (.+?)(?: \((?:channel|swift)\))?(?: on |$)"
)
BID_RE = re.compile(r"(Red|Blue)(?: \((?:you|enemy)\))? bid (.+?) \(echo (\d+)\)")
SOUL_RE = re.compile(r"^\[Soul Sacrifice\] (.+?) takes (\d+) damage instead of (\d+) echo for (.+?)\.")
BANISH_RE = re.compile(r"^\[banished\] (.+?): (Red|Blue) banishes (.+?) from the table")
OVER_RE = re.compile(
    r"GAME OVER: YOU (WON|LOST|DREW)[^(]*\(winner (\w+), (\w+), round (\d+), mastery \{'player1': (-?\d+), "
    r"'player2': (-?\d+)\}"
)
HEAD_RE = re.compile(
    r"=== ROUND (\d+) \(since your last view R(\d+)'s end phase passed: mastery you (-?\d+) -> (-?\d+), enemy "
    r"(-?\d+) -> (-?\d+)"
)
EXPO_AT_RE = re.compile(r"(?:EXPOSURE )?(M\d+) at \((-?\d+(?:\.\d+)?),(-?\d+(?:\.\d+)?)\): ([^\n]*)")


def _kill(text: str | None) -> int | None:
    """The highest 'together kill N%' in an exposure text, either half (None: no figure in it). See _kill_parts."""
    ks = [int(k) for k in KILL_RE.findall(text or "")]
    return max(ks) if ks else None


# An exposure text has up to two halves, each followed by its conditional figures ('with Liastrum Stride (seen
# played): ...'): 'rest of this round: ...' (the enemy activations left this round) and 'their next activations
# there: ...' (the enemy's next activations, next round). When the two are the same, the view writes one part:
# 'this round and their next activations: ...'.
HALF_RE = re.compile(
    r"(this round and their next activations|rest of this round|their next activations there)|together kill (\d+)%"
)
HALF_OF = {
    "this round and their next activations": "both",
    "rest of this round": "this",
    "their next activations there": "next",
}


def _kill_parts(text: str | None) -> dict:
    """The kill figures of an exposure text split by half: `this_round` (the rest of this round), `next_round` (their
    next activations) and `this_or_next` (the highest of all, what _kill gives). A half the text does not list has no
    enemy attack in it: 0. A figure before any half label (no record seen so) counts for both. All None when the text
    has no figure."""
    this, nxt = [], []
    half = "both"
    for m in HALF_RE.finditer(text or ""):
        if m.group(1):
            half = HALF_OF[m.group(1)]
            continue
        k = int(m.group(2))
        if half in ("this", "both"):
            this.append(k)
        if half in ("next", "both"):
            nxt.append(k)
    if not this and not nxt:
        return {"this_round": None, "next_round": None, "this_or_next": None}
    return {"this_round": max(this, default=0), "next_round": max(nxt, default=0), "this_or_next": max(this + nxt)}


RISK_KEYS = ("this_round", "next_round", "this_or_next")


def _risk_fields(prefix: str, parts: dict | None) -> dict:
    """{prefix_this_round, prefix_next_round, prefix_this_or_next} from _kill_parts (None: no figure known)."""
    parts = parts or {}
    return {f"{prefix}_{k}": parts.get(k) for k in RISK_KEYS}


def _view_parts(uu: dict | None) -> dict:
    """A view's unit entry: its exposure's parts; a unit with no exposure entry has no enemy reach shown (0)."""
    p = _kill_parts(((uu or {}).get("exposure") or {}).get("text"))
    return {k: (v or 0) for k, v in p.items()}


def _side_of(color: str, mine_seat: str) -> str:
    seat = "player1" if color == "Red" else "player2"
    return "me" if seat == mine_seat else "opp"


class Game:
    """One record laid out in order: views (V), decisions shown (D), answers (A) and engine events (E)."""

    def __init__(self, rec: dict):
        self.name = rec["name"]
        self.seats = rec.get("seats") or [None, None, RED]
        self.mine_seat = self.seats[2] or RED
        self.trail = rec.get("trail") or []
        self.items: list = []
        self.toward: list = []  # (item index, exposure text) from `toward` calls
        cur = None
        rnd = 1
        for op, r, a in rec["entries"]:
            if not isinstance(a, dict):
                continue
            if op == "view" and isinstance(a.get("view"), dict):
                v = a["view"]
                rnd = v.get("round") or rnd
                self.items.append({"k": "V", "v": v, "round": rnd, "phase": v.get("phase")})
            elif op == "decision" and a.get("events") and a.get("status") != "decision":
                # S292 (EH, 005 p2 / 000 p2 / 002 p1: the winner's final claims booked as `other` in the loser's
                # ledger): the game-over decision (status "over") carries the last events; no D item for it
                self._add_events(a.get("events"), a.get("round") or rnd)
            elif op == "decision" and a.get("status") == "decision":
                self._add_events(a.get("events"), a.get("round") or rnd)
                cur = a
                rnd = a.get("round") or rnd
                self.items.append({"k": "D", "d": a, "round": rnd})
            elif op == "answer":
                dec = cur if (cur and r.get("id") == cur.get("id")) else {"id": r.get("id")}
                nxt = a.get("next") if isinstance(a.get("next"), dict) else None
                ans_round = dec.get("round") or rnd
                self.items.append(
                    {
                        "k": "A",
                        "label": str(a.get("delivered") or ""),
                        "auto": bool(r.get("auto")),
                        "dec": dec,
                        "alarm": list(a.get("alarm") or []),
                        "moved_to": a.get("moved_to"),
                        "round": ans_round,
                    }
                )
                nround = (nxt or {}).get("round") or ans_round
                for e in a.get("events") or []:
                    s = str(e)
                    # the refresh's bids belong to the round they open; everything else to the answered decision's
                    er = nround if ("bid" in s and ("initiative" in s or "BID REVEAL" in s)) else ans_round
                    self.items.append({"k": "E", "text": s, "round": er})
                if nxt and nxt.get("status") == "decision":
                    cur = nxt
                    rnd = nxt.get("round") or rnd
                    self.items.append({"k": "D", "d": nxt, "round": rnd})
            elif op == "toward" and isinstance(a.get("exposure"), dict):
                self.toward.append((len(self.items), r.get("unit"), a.get("x"), a.get("z"), a["exposure"].get("text")))
        self.views = [i for i, it in enumerate(self.items) if it["k"] == "V"]
        self.over = self._game_over()
        self.original_husks = self._original_husks()

    def _add_events(self, events, rnd) -> None:
        """A decision's events, in order. S292 (EH, 012 p2: the other seat's end-phase claim reached this seat with its
        next decision, requested after a view that already showed the claim): a claim event that comes right after a
        view (only events between them) whose mastery for that side already holds its "(now N)" is that view's past,
        so it goes before the view."""
        for e in events or []:
            s = str(e)
            item = {"k": "E", "text": s, "round": rnd}
            m = CLAIM_NOW_RE.match(s)
            k = len(self.items) - 1
            while k >= 0 and self.items[k]["k"] == "E":
                k -= 1
            if m and k >= 0 and self.items[k]["k"] == "V":
                v = self.items[k]["v"]
                side = _side_of(m.group(1), self.mine_seat)
                now = ((v.get(side) or {}) if isinstance(v, dict) else {}).get("mastery")
                if isinstance(now, int | float) and now >= int(m.group(2)):
                    item["round"] = self.items[k]["round"]
                    self.items.insert(k, item)
                    continue
            self.items.append(item)

    # ---- basic facts

    def _game_over(self) -> dict | None:
        for t in reversed(self.trail):
            m = OVER_RE.search(t["reply"])
            if m:
                me = "player1" if self.mine_seat == "player1" else "player2"
                pm = {"player1": int(m.group(5)), "player2": int(m.group(6))}
                return {
                    "result": {"WON": "win", "LOST": "loss", "DREW": "draw"}[m.group(1)],
                    "winner": m.group(2),
                    "how": m.group(3),
                    "round": int(m.group(4)),
                    "me": pm[me],
                    "opp": pm["player2" if me == "player1" else "player1"],
                }
        return None

    def _original_husks(self) -> set:
        for i in self.views:
            v = self.items[i]["v"]
            if v.get("phase") in ("deploy", "action") and v.get("husks"):
                return {h.get("id") for h in v["husks"]}
        return set()

    def view(self, i: int) -> dict:
        return self.items[i]["v"]

    @staticmethod
    def units(v: dict) -> dict:
        return {str(u.get("id")): u for u in v.get("units") or [] if isinstance(u, dict)}

    def mastery(self, v: dict) -> tuple:
        return ((v.get("me") or {}).get("mastery"), (v.get("opp") or {}).get("mastery"))

    def seeker_card(self, side: str) -> str | None:
        for i in self.views:
            s = (self.view(i).get(side) or {}).get("seeker")
            if s:
                return s
        return None

    def last_view_before(self, idx: int) -> int | None:
        best = None
        for i in self.views:
            if i >= idx:
                break
            best = i
        return best

    def first_view_after(self, idx: int) -> int | None:
        for i in self.views:
            if i > idx:
                return i
        return None


# --- A. through the game ------------------------------------------------------------------------------------------


def lead_from_views(g: Game) -> dict:
    """{round: (me, opp)} from the structured views: the first view of each later round (no mastery changes in the
    Refresh Phase), the last round from the last view."""
    out: dict = {}
    for i in g.views:
        v = g.view(i)
        r = v.get("round") or 0
        if r > 1 and (r - 1) not in out:
            out[r - 1] = g.mastery(v)
    if g.views:
        v = g.view(g.views[-1])
        out[v.get("round") or 0] = g.mastery(v)
    return dict(sorted(out.items()))


def lead_curve(g: Game) -> dict:
    """{round: (me, opp)} after each round's End Phase. Rounds before the last: the trail's ROUND header (the mastery
    as the next round opens); the last round: the GAME OVER line. Without them: the views."""
    out: dict = {}
    for t in g.trail:
        for m in HEAD_RE.finditer(t["reply"]):
            n = int(m.group(1))
            out[n - 1] = (int(m.group(4)), int(m.group(6)))
    if not out:
        out = lead_from_views(g)
    if g.over:
        out[g.over["round"]] = (g.over["me"], g.over["opp"])
    return dict(sorted(out.items()))


def through_game(g: Game) -> dict:
    curve = lead_curve(g)
    fv = lead_from_views(g)
    agree = all(tuple(fv.get(r) or ()) == tuple(v) for r, v in curve.items())
    leads = {r: a - b for r, (a, b) in curve.items()}
    res: dict = {
        "lead_after_round": leads,
        "mastery_after_round": {r: list(v) for r, v in curve.items()},
        "views_agree": agree,
    }
    if g.over:
        res.update(
            {
                "result": g.over["result"],
                "ended_by": g.over["how"],
                "rounds": g.over["round"],
                "final_me": g.over["me"],
                "final_opp": g.over["opp"],
                "final_margin": g.over["me"] - g.over["opp"],
            }
        )
    if leads:
        vals = list(leads.values())
        res["mean_lead"] = round(statistics.mean(vals), 2)
        res["share_rounds_ahead"] = round(sum(x > 0 for x in vals) / len(vals), 3)
        # the round after which the sign of the lead never changes again (ahead for good / behind for good)
        rs = sorted(leads)
        final = leads[rs[-1]]
        sign = (final > 0) - (final < 0)
        frm = rs[-1]
        for r in reversed(rs):
            if ((leads[r] > 0) - (leads[r] < 0)) == sign:
                frm = r
            else:
                break
        res["decided_after_round"] = {"side": {1: "ahead", -1: "behind", 0: "level"}[sign], "from_round": frm}
    return res


# --- B. the mastery ledger ----------------------------------------------------------------------------------------

CAUSES = ("relic_claim", "husk_reclaim", "unit_defeat", "seeker_defeat", "carrier_lost", "other")
# S300: spells whose removal of a unit is not a defeat (Demanifest: "Return a non-Seeker unit ... to its owner's hand.
# It loses any equipped relic.") and whose defeat gives the other side half its worth (Gift of Flesh: "your opponents
# gain half the mastery (rounded down) they would normally gain")
RETURN_TO_HAND = ("Demanifest",)
HALF_WORTH = ("Gift of Flesh",)
CAST_TARGETS_RE = re.compile(r"\b([ME]\d+) \(")
# S318 (fix round 7, triage7 M1: the view's L1 fix moved a channel's targets out of the cast line, so a Demanifest in
# planeval5 023 was booked as a defeat worth +5): "[spell] Red (you)'s Demanifest targets E2 (Warden's Lancer)"
CAST_TARGETS_LINE_RE = re.compile(r"^\[(spell|swift)\] (Red|Blue)(?: \((?:you|enemy)\))?'s (.+?) targets (.+)$")


def _casts_on(evs: list) -> dict:
    """{unit code: [spells cast on it]} from the '[spell] / [swift] ... casts X (channel) on M3 (card), ...' lines and
    (S318) the separate '[spell] ... 's X targets E2 (card), ...' lines (each spell once per unit)."""
    out: dict = {}
    for e in evs:
        t = e["text"]
        m = CAST_RE.match(t)
        if m and " on " in t:
            spell, rest = m.group(3), t.split(" on ", 1)[1]
        else:
            m = CAST_TARGETS_LINE_RE.match(t)
            if not m:
                continue
            spell, rest = m.group(3), m.group(4)
        for code in CAST_TARGETS_RE.findall(rest):
            if spell not in out.get(code, []):
                out.setdefault(code, []).append(spell)
    return out


DEPLOY_RE = re.compile(r"^(player[12]|Red|Blue)(?: \((?:you|enemy)\))? deploys (.+?)\.?$")
RAW_ID_RE = re.compile(r"\b(deployed_\w+) \(([^()]+)\)")
_COSTS: dict | None = None


def _printed_cost(card: str) -> int | None:
    """A card's printed echo cost (data/card_database.json), which is its defeat's worth (Combat.defeat_mastery)."""
    global _COSTS
    if _COSTS is None:
        try:
            db = json.loads((HERE.parents[1] / "data" / "card_database.json").read_text(encoding="utf-8"))
        except (OSError, ValueError):
            db = {}
        _COSTS = {
            str(c.get("name")): int(c["echo_cost"])
            for c in (db.get("cards") or [] if isinstance(db, dict) else [])
            if isinstance(c, dict) and isinstance(c.get("echo_cost"), int | float) and c["echo_cost"] > 0
        }
    return _COSTS.get(card)


def _deployed_and_gone(evs: list, ua: dict, ub: dict, mine_seat: str, banished: list) -> list:
    """S320 (triage8 (f)): units deployed between two views that the later view does not hold: [(the side the defeat
    scores for, card, worth, the engine's raw id or None)]. A deploy is matched against the later view's NEW units of
    that side and card; a banished card (BANISH_RE) or one a Demanifest named is not a defeat."""
    deployed: list = []
    for e in evs:
        m = DEPLOY_RE.match(e["text"])
        if m:
            seat = m.group(1) if m.group(1).startswith("player") else ("player1" if m.group(1) == "Red" else "player2")
            deployed.append(("me" if seat == mine_seat else "opp", m.group(2).strip()))
    if not deployed:
        return []
    new = collections.Counter()
    for uid, u in ub.items():
        if uid not in ua:
            new[("me" if (bool(u.get("mine")) or uid.startswith("M")) else "opp", u.get("card"))] += 1
    returned = set()
    raw: dict = {}
    for e in evs:
        t = e["text"]
        for rid, card in RAW_ID_RE.findall(t):
            raw.setdefault(card, rid)
            if any(f"{c} targets" in t or f"casts {c}" in t for c in RETURN_TO_HAND):
                returned.add(card)
    left = list(banished)
    out = []
    for side, card in deployed:
        if new[(side, card)] > 0:
            new[(side, card)] -= 1
            continue
        if card in left:
            left.remove(card)
            continue
        if card in returned:
            continue
        out.append(("opp" if side == "me" else "me", card, _printed_cost(card), raw.get(card)))
    return out


def ledger(g: Game) -> dict:
    """Every mastery change between consecutive views, attributed: relic claims (an original husk), husk re-claims (a
    husk a carrier's defeat left), the worth of a defeated unit (its view's `defeat: ... +N` text) and the -10 its
    owner loses when it carried a relic. What the causes do not explain in an interval is booked as `other` and the
    game is reported as not reconciled."""
    tot = {s: collections.Counter() for s in ("me", "opp")}
    per_round: dict = collections.defaultdict(lambda: {"me": collections.Counter(), "opp": collections.Counter()})
    rows: list = []
    defeats: list = []
    vs = g.views
    if not vs:
        return {"available": False}
    start = g.mastery(g.view(vs[0]))

    def back_later(uid: str, card, b: int) -> bool:
        """The unit (same code, same card) is in a later view of the same round: a view that left it out (older records
        drop a unit waiting on Last Wail) is not its defeat."""
        rnd_b = g.view(b).get("round")
        for i in vs:
            if i <= b:
                continue
            v = g.view(i)
            if v.get("round") != rnd_b:
                return False
            u = g.units(v).get(uid)
            if u is not None and u.get("card") == card:
                return True
        return False

    for a, b in zip(vs, vs[1:], strict=False):
        va, vb = g.view(a), g.view(b)
        ma, mb = g.mastery(va), g.mastery(vb)
        if None in ma or None in mb:
            continue
        rnd = va.get("round") or 0
        evs = [g.items[k] for k in range(a + 1, b) if g.items[k]["k"] == "E"]
        explained = {"me": collections.Counter(), "opp": collections.Counter()}
        # claims, and which husks they were (newly used husks in the later view)
        claims = {"me": 0, "opp": 0}
        for e in evs:
            m = CLAIM_RE.match(e["text"])
            if m:
                claims[_side_of(m.group(1), g.mine_seat)] += 1
        used_a = {h.get("id") for h in va.get("husks") or [] if h.get("used")}
        new_used = {"me": [], "opp": []}
        for h in vb.get("husks") or []:
            if h.get("used") and h.get("id") not in used_a:
                new_used["me" if h.get("by") == "you" else "opp"].append(h.get("id"))
        for s in ("me", "opp"):
            ids = new_used[s]
            for k in range(claims[s]):
                hid = ids[k] if k < len(ids) else None
                cause = "relic_claim" if (hid is None or hid in g.original_husks) else "husk_reclaim"
                explained[s][cause] += 10
                rows.append({"round": rnd, "side": s, "cause": cause, "points": 10, "husk": hid})
        # units gone between the two views
        ua, ub = g.units(va), g.units(vb)
        banished = [m.group(3) for e in evs for m in [BANISH_RE.match(e["text"])] if m]
        banished_carriers: list = []
        casts = _casts_on(evs)
        for uid, u in ua.items():
            card = u.get("card")
            if uid in ub or back_later(uid, card, b):
                continue
            own = bool(u.get("mine")) or uid.startswith("M")
            gain_side, loss_side = ("opp", "me") if own else ("me", "opp")
            if card in banished:
                banished.remove(card)
                rows.append(
                    {"round": rnd, "side": gain_side, "cause": "banished (no mastery)", "points": 0, "unit": uid}
                )
                if u.get("carrier"):
                    banished_carriers.append((loss_side, uid))
                defeats.append(
                    {
                        "round": rnd,
                        "unit": uid,
                        "card": card,
                        "own": own,
                        "banished": True,
                        "seeker": False,
                        "carrier": bool(u.get("carrier")),
                        "worth": 0,
                        "item": b,
                        "last_view": a,
                    }
                )
                continue
            m = DEF_RE.search(str(u.get("defeat") or ""))
            worth = int(m.group(2)) if m else None
            pen = int(m.group(4)) if (m and m.group(4)) else 0
            on_it = casts.get(uid) or []
            if any(c in RETURN_TO_HAND for c in on_it):
                # S300 (planeval2 049/060/063): returned to its owner's hand: no mastery to the other side (the relic's
                # 10 the owner loses still shows in the views, so the defeat text's penalty stays booked)
                rows.append(
                    {
                        "round": rnd,
                        "side": gain_side,
                        "cause": "returned to hand (no mastery)",
                        "points": 0,
                        "unit": uid,
                    }
                )
                if pen:
                    explained[loss_side]["carrier_lost"] -= pen
                    rows.append({"round": rnd, "side": loss_side, "cause": "carrier_lost", "points": -pen, "unit": uid})
                defeats.append(
                    {
                        "round": rnd,
                        "unit": uid,
                        "card": card,
                        "own": own,
                        "returned_to_hand": True,
                        "seeker": False,
                        "carrier": bool(u.get("carrier")) or bool(pen),
                        "worth": 0,
                        "item": b,
                        "last_view": a,
                    }
                )
                continue
            if worth is not None and any(c in HALF_WORTH for c in on_it):
                worth //= 2  # S300 (082/086/091): Gift of Flesh: the other side gains half, rounded down
            # S300 (033: the enemy Seeker's defeat booked as unit_defeat): the view flags a Seeker unit; an older
            # record without the flag falls back on the Seeker card the view names (its own side's only)
            seeker = bool(u.get("seeker")) or card in (g.seeker_card("me"), g.seeker_card("opp"))
            cause = "seeker_defeat" if seeker else "unit_defeat"
            if worth is not None:
                explained[gain_side][cause] += worth
                rows.append({"round": rnd, "side": gain_side, "cause": cause, "points": worth, "unit": uid})
            if pen:
                explained[loss_side]["carrier_lost"] -= pen
                rows.append({"round": rnd, "side": loss_side, "cause": "carrier_lost", "points": -pen, "unit": uid})
            defeats.append(
                {
                    "round": rnd,
                    "unit": uid,
                    "card": card,
                    "own": own,
                    "seeker": seeker,
                    "carrier": bool(u.get("carrier")) or bool(pen),
                    "worth": worth,
                    "item": b,
                    "last_view": a,
                }
            )
        gone_new = _deployed_and_gone(evs, ua, ub, g.mine_seat, banished)
        for s, (x, y) in (("me", (ma[0], mb[0])), ("opp", (ma[1], mb[1]))):
            rest = (y - x) - sum(explained[s].values())
            # S320 (triage8 (f), 012p1 l97-l104: the enemy deployed Tragedy of the Wronged and sacrificed it with Pact
            # of Demise between two of the seat's views): a unit deployed and gone before any view showed it, booked
            # at its printed worth only where this side's mastery shows that much unexplained
            for gain_side, card, worth, rid in gone_new:
                if gain_side == s and worth and 0 < worth <= rest:
                    explained[s]["unit_defeat"] += worth
                    rest -= worth
                    rows.append(
                        {"round": rnd, "side": s, "cause": "unit_defeat", "points": worth, "unit": rid, "card": card}
                    )
            # a banished relic carrier: the older engine took the owner's 10 (base_pol_s3, plan_pol_s5), the run-3 one
            # did not (h3p_s8); booked only where the owner's mastery shows it
            for side, uid in banished_carriers:
                if side == s and rest <= -10:
                    explained[s]["carrier_lost"] -= 10
                    rest += 10
                    rows.append({"round": rnd, "side": s, "cause": "carrier_lost", "points": -10, "unit": uid})
            if rest:
                explained[s]["other"] += rest
                rows.append({"round": rnd, "side": s, "cause": "other", "points": rest})
            tot[s].update(explained[s])
            per_round[rnd][s].update(explained[s])
    final = g.mastery(g.view(vs[-1]))
    res = {
        "available": True,
        "start": {"me": start[0], "opp": start[1]},
        "totals": {s: {c: tot[s].get(c, 0) for c in CAUSES} for s in tot},
        "per_round": {r: {s: dict(c) for s, c in d.items()} for r, d in sorted(per_round.items())},
        "rows": rows,
        "last_view": {"me": final[0], "opp": final[1]},
    }
    checks = {}
    for s, k in (("me", 0), ("opp", 1)):
        named = sum(v for c, v in tot[s].items() if c != "other") + (start[k] or 0)
        want = g.over[s] if g.over else final[k]
        gross = sum(abs(r["points"]) for r in rows if r["side"] == s and r["cause"] == "other")
        # other_gross: what the causes booked in a different interval than the views showed the change (nets to 0)
        checks[s] = {"named_causes": named, "final": want, "other": tot[s].get("other", 0), "other_gross": gross}
    res["reconciles"] = all(c["named_causes"] == c["final"] for c in checks.values())
    res["check"] = checks
    res["_defeats"] = defeats
    return res


# --- own activations ----------------------------------------------------------------------------------------------


def activations(g: Game) -> list:
    """Own activations from the answers: `activate Mx` to `end activation` (or the next activation / round)."""
    acts: list = []
    cur = None
    for i, it in enumerate(g.items):
        if it["k"] != "A":
            continue
        lab = it["label"]
        m = ACT_RE.match(lab)
        if m:
            if cur:
                cur["end"] = i
                acts.append(cur)
            cur = {"unit": m.group(1), "round": it["round"], "start": i, "answers": [], "moves": [], "end": None}
            continue
        if cur is None:
            continue
        if it["round"] != cur["round"]:
            cur["end"] = i
            acts.append(cur)
            cur = None
            continue
        cur["answers"].append(i)
        mt = it.get("moved_to")
        if isinstance(mt, dict) and str(mt.get("unit")) == cur["unit"]:
            cur["moves"].append((i, mt.get("x"), mt.get("z")))
        if lab.startswith("end activation"):
            cur["end"] = i
            acts.append(cur)
            cur = None
    if cur:
        cur["end"] = len(g.items) - 1
        acts.append(cur)
    return acts


def _exposures(g: Game) -> list:
    """Every exposure figure shown for a unit at a spot: (round, unit, x, z, _kill_parts) from the trail's move plans
    and warnings ('Mx at (x,z): ... together kill N%') and from `toward` replies."""
    out = []
    rnd = 1
    for t in g.trail:
        txt = t["reply"]
        m = re.search(r"^R(\d+) \w+ \|", txt, re.M)
        if m:
            rnd = int(m.group(1))
        for mm in EXPO_AT_RE.finditer(txt):
            p = _kill_parts(mm.group(4))
            if p["this_or_next"] is not None:
                out.append((rnd, mm.group(1), float(mm.group(2)), float(mm.group(3)), p))
    for idx, unit, x, z, text in g.toward:
        p = _kill_parts(text)
        if p["this_or_next"] is not None and x is not None:
            out.append((g.items[idx - 1]["round"] if idx else 1, unit, float(x), float(z), p))
    return out


def end_exposure(g: Game, act: dict, expo: list) -> dict:
    """The kill risk the view gave the unit where it ended the activation, by half (`risk_this_round`,
    `risk_next_round`, `risk_this_or_next`: _kill_parts), and where it came from."""
    u = act["unit"]
    none = dict(_risk_fields("risk", None), source=None)
    if act["moves"]:
        _i, x, z = act["moves"][-1]
        if x is None:
            return none
        hits = [
            p
            for (r, uu, xx, zz, p) in expo
            if uu == u and r == act["round"] and abs(xx - x) < 0.15 and abs(zz - z) < 0.15
        ]
        if hits:
            return dict(
                _risk_fields("risk", hits[-1]), source="figure at the landing spot (move plan / warning / toward)"
            )
        # a view read after the last move and before the end shows the unit where it stands
        lv = g.last_view_before(act["end"] or act["start"])
        if lv is not None and lv > act["moves"][-1][0]:
            uu = g.units(g.view(lv)).get(u)
            if uu is not None:
                return dict(_risk_fields("risk", _view_parts(uu)), source="view after the move")
        return none
    lv = g.last_view_before(act["end"] or act["start"])
    if lv is None:
        return none
    uu = g.units(g.view(lv)).get(u)
    if uu is None:
        return none
    # a unit with no exposure entry in a view has no enemy reach shown (EXPOSURE: 'no enemy reach now')
    return dict(_risk_fields("risk", _view_parts(uu)), source="view (it did not move)")


def _defeat_index(g: Game, unit: str, after: int) -> int | None:
    """The answer whose reply raised 'Mx defeated' after item `after`."""
    for i in range(after + 1, len(g.items)):
        it = g.items[i]
        if it["k"] == "A" and f"{unit} defeated" in it["alarm"]:
            return i
    return None


def _died_before_next_activation(
    g: Game, act: dict, acts: list, during: bool = False, this_round: bool = False
) -> bool:
    """The unit's 'defeated' alarm, or a view without it, after the activation's end (`during`: from its start) and
    before its next activation (the record's end if none); `this_round`: also before the next round's first item."""
    nxt = next((a for a in acts if a["unit"] == act["unit"] and a["start"] > act["start"]), None)
    lim = nxt["start"] if nxt else len(g.items)
    if this_round:
        lim = min(lim, next((i for i in range(act["start"], len(g.items)) if g.items[i]["round"] > act["round"]), lim))
    frm = act["start"] if during else (act["end"] or act["start"])
    d = _defeat_index(g, act["unit"], frm)
    if d is not None and d < lim:
        return True
    return any(frm < i < lim and act["unit"] not in g.units(g.view(i)) for i in g.views)


# --- C. own losses ------------------------------------------------------------------------------------------------

ATTACK_RE = re.compile(r"^(Red|Blue) (.+?) (vs|retaliates vs|free-hits) (.+?)(?: \(([^()]*)\))? — " r".*damage=(\d+)")
DMG_RE = re.compile(r"^\[damage\] (M\d+|E\d+) \((.+?)\) lost (\d+) health to (.+)$")
HEADER_RE = re.compile(r"^\[OPP\] (E\d+) \((.+?)\):")


TARGET_CODE_RE = re.compile(r"(?:attack|charge) (M\d+|E\d+)\b")


def _attack_code(g: Game, k: int) -> str | None:
    """An attack line names the target's card only. The unit: the enemy bot's answer after it ('[OPP]
    action_choose_action -> attack M6 (...)'), else the reaction window just before it (its `stakes.unit`). None when
    neither is there."""
    for j in range(k + 1, min(k + 7, len(g.items))):
        it = g.items[j]
        if it["k"] != "E":
            continue
        t = it["text"]
        if ATTACK_RE.match(t):
            break
        if t.startswith("[OPP]") and ("-> attack" in t or "-> charge" in t or "granted attack" in t):
            m = TARGET_CODE_RE.search(t)
            if m:
                return m.group(1)
    for j in range(k - 1, max(k - 7, -1), -1):
        it = g.items[j]
        if it["k"] == "D" and isinstance(it["d"].get("stakes"), dict) and it["d"]["stakes"].get("unit"):
            return str(it["d"]["stakes"]["unit"])
        if it["k"] == "E" and ATTACK_RE.match(it["text"]):
            break
    return None


# the engine's plain cast line ('Red casts Pact of Demise on Tragedy of Greed, Spellbound Gargoyle.'; the '[spell]'
# line before it carries the codes)
PLAIN_CAST_RE = re.compile(r"^(Red|Blue)(?: \((?:you|enemy)\))? casts (.+?) on (.+?)\.?$")
# a cost paid in health instead of echo ('[Soul Sacrifice] Griza, Lingering Wound takes 3 damage instead of 3 echo
# for Twin Flames.'): the payer's own side's effect, whatever card allows it
PAID_RE = re.compile(r"^\[([^\]]+)\] (.+?) takes (\d+) damage instead of (\d+) echo")
# a damage source naming the unit it comes from ('Rend of E2 (Auric Evenhand)', 'Noxious Fumes of M4 (Revalis
# Penitent)', 'Death Throes of E3 (...)'; agent_view.lua AB.damage_source)
SRC_UNIT_RE = re.compile(r"\b(?:of|by) (M|E)\d+ \((.+?)\)")
# S300: a spell's own attack ('Rebounding Throw's attack by E1 (Auric Evenhand)'); bare enemy-side skills; Death Throes
SPELL_ATTACK_RE = re.compile(r"'s attack by (?:M|E)\d+\b")
# a spell's attack line label names the spell ("Rebounding Throw attack"); "free attack", "granted attack" and
# "skill attack" are lower case
SPELL_LABEL_RE = re.compile(r"^[A-Z][^()]* attack$")
ENEMY_SKILLS = ("Dire",)
DEATH_THROES = ("death_throes", "Death Throes")


def _damage_class(g: Game, k: int, card: str, src: str) -> str:
    """What dealt a '[damage] Mx (card) lost N health to <src>' line (an own unit), from the event text alone:

    - 'spell (no roll)': `a spell (...)`;
    - 'own effect': the source is the unit itself or one of its side's (`its own ...`, a named own unit `of Mx`, a
      bare skill name such as `Decaying` / `Recoil` / `Fang of the Damned` in the unit's own attack or activation, or
      an effect right after its own side's cast);
    - 'attack rider': damage an attack on it carries beyond the attack line's own (Rend, Devastate, a rider the older
      engine printed as `an effect`): the nearest attack line before it in the same reply has this unit as its target
      (and is by the named unit, when the source names one), or, for an unnamed `an effect`, this unit as attacker;
    - 'effect (no roll)': any other source (an enemy unit's aura such as Noxious Fumes, Death Throes, an enemy cast).
    """
    if src.startswith("a spell"):
        return "spell (no roll)"
    if src.startswith("its own"):
        return "own effect"
    own = "Red" if g.mine_seat == "player1" else "Blue"
    if SPELL_ATTACK_RE.search(src):
        return "attack"  # S300 (rules_checks_3 item 1): a spell's attack (Rebounding Throw, Trial of Stone) is rolled
    if src in ENEMY_SKILLS:
        return "effect (no roll)"  # S300 (080/086): Dire hurts the enemy that activates engaged with its holder
    if src in DEATH_THROES:
        # S300: the Death Throes of the unit that fell: the target of the nearest attack line before (an own
        # attacker's target is the enemy's unit); no attack line: the enemy's
        j = k - 1
        while j >= 0 and g.items[j]["k"] == "E":
            m = ATTACK_RE.match(g.items[j]["text"])
            if m:
                return "effect (no roll)" if m.group(1) == own else "own effect"
            j -= 1
        return "effect (no roll)"
    su = SRC_UNIT_RE.search(src)
    if su and su.group(1) == "M":
        return "own effect"
    unnamed = src == "an effect"
    # the nearest telling event before it in the same reply (the run of event items it belongs to)
    j = k - 1
    while j >= 0 and g.items[j]["k"] == "E":
        t = g.items[j]["text"]
        m = ATTACK_RE.match(t)
        if m:
            if m.group(4) == card and SPELL_LABEL_RE.match(str(m.group(5) or "")):
                return "attack"  # S301 records: a spell's attack line, labelled "(Rebounding Throw attack)"
            if m.group(4) == card and (su is None or su.group(2) == m.group(2)):
                return "attack rider"
            if su is None and m.group(2) == card and m.group(1) == own:
                return "attack rider" if unnamed else "own effect"
            return "effect (no roll)"
        if HEADER_RE.match(t):
            return "effect (no roll)"
        m = CAST_RE.match(t) or PLAIN_CAST_RE.match(t)
        if m and su is None and not unnamed:
            colour = m.group(2) if m.re is CAST_RE else m.group(1)
            return "own effect" if colour == own else "effect (no roll)"
        j -= 1
    # the start of the reply: a bare name in the reply to the own answer (its activation, its relic use)
    if su is None and not unnamed and j >= 0 and g.items[j]["k"] == "A":
        return "own effect"
    return "effect (no roll)"


def _cast_removes(g: Game, k: int, unit: str, card: str) -> bool:
    """The plain cast line at item k names the unit (by its code in the '[spell]' line just before it when there is
    one, else by its card) and is a removal: no later event that round damages or heals the unit (a damage spell
    prints its '[damage]' line, sometimes after a reaction window; a heal its '[heal]' line; a cast that defeats
    outright prints neither)."""
    m = PLAIN_CAST_RE.match(g.items[k]["text"])
    if not m:
        return False
    prev = g.items[k - 1] if k > 0 else None
    if prev and prev["k"] == "E" and CAST_RE.match(prev["text"]) and " on " in prev["text"]:
        if f"{unit} (" not in prev["text"]:
            return False
    elif card not in m.group(3):
        return False
    rnd = g.items[k]["round"]
    for j in range(k + 1, len(g.items)):
        it = g.items[j]
        if it["round"] != rnd:
            break
        if it["k"] != "E":
            continue
        d = DMG_RE.match(it["text"])
        if (d and d.group(1) == unit) or it["text"].startswith(f"[heal] {unit} "):
            return False
    return True


# S300: "As an ally would suffer lethal damage, choose another ally within 6 inches to be defeated" (the cast line
# names the saved ally, then the chosen one)
SACRIFICE_SECOND = ("Price of Devotion",)


def _killer(g: Game, unit: str, card: str, lo: int, hi: int, removal_only: bool = False) -> dict:
    """The last event in items lo..hi that hurt or removed the unit (`removal_only`: an effect that defeats outright,
    with no damage: a cast naming it, the caster's side deciding own / enemy)."""
    own = "Red" if g.mine_seat == "player1" else "Blue"
    for k in range(hi, lo - 1, -1):
        it = g.items[k]
        if it["k"] != "E":
            continue
        t = it["text"]
        m = CAST_RE.match(t)
        if m and m.group(3) in SACRIFICE_SECOND and " on " in t:
            # S300 (016/018/...: 'not found in the events'): the second ally named is the one defeated
            codes = CAST_TARGETS_RE.findall(t.split(" on ", 1)[1])
            if len(codes) >= 2 and codes[1] == unit:
                return {"how": "own effect", "by": f"own sacrifice ({m.group(3)})", "item": k}
        m = PLAIN_CAST_RE.match(t)
        if m and _cast_removes(g, k, unit, card):
            if m.group(1) == own:
                return {"how": "own effect", "by": m.group(2), "item": k}
            return {"how": "spell (no roll)", "by": f"a spell ({m.group(2)})", "item": k}
        if removal_only:
            continue
        m = DMG_RE.match(t)
        if m and m.group(1) == unit:
            src = m.group(4)
            return {"how": _damage_class(g, k, card, src), "by": src, "item": k}
        m = ATTACK_RE.match(t)
        if m and m.group(4) == card and _attack_code(g, k) in (None, unit):
            kind = {"vs": "attack", "retaliates vs": "retaliation (free)", "free-hits": "free hit"}[m.group(3)]
            by = f"{m.group(1)} {m.group(2)}" + (f" ({m.group(5)})" if m.group(5) else "")
            return {"how": kind, "by": by, "item": k}
        m = PAID_RE.match(t)
        if m and m.group(2) == card:
            return {"how": "own effect", "by": m.group(1), "item": k}
    return {"how": "not found in the events", "by": None, "item": None}


def _touches(it: dict, unit: str, card: str) -> bool:
    """An event that changes the unit's health or removes it."""
    if it["k"] != "E":
        return False
    t = it["text"]
    m = ATTACK_RE.match(t)
    if m and m.group(4) == card:
        return True
    m = DMG_RE.match(t)
    if m and m.group(1) == unit:
        return True
    if " casts " in t and (f"{unit} (" in t or card in t):  # a spell on it: its damage line can come later
        return True
    m = PAID_RE.match(t)
    return t.startswith(f"[heal] {unit} ") or bool(m and m.group(2) == card)


def _activation_start(g: Game, kill_item: int, lo: int) -> int | None:
    """The item where the killing activation began: an enemy activation's header or the own `activate` answer."""
    for k in range(kill_item, lo - 1, -1):
        it = g.items[k]
        if it["k"] == "E" and HEADER_RE.match(it["text"]):
            return k
        if it["k"] == "A" and ACT_RE.match(it["label"]):
            return k
    return None


def _last_view_with(g: Game, unit: str, before: int, alive: bool = False) -> int | None:
    """The last view before item `before` that shows the unit (with hp > 0 when `alive`)."""
    for i in reversed(g.views):
        if i >= before:
            continue
        u = g.units(g.view(i)).get(unit)
        if u is not None and (not alive or (u.get("hp") or 0) > 0):
            return i
    return None


def not_defeated(x: dict) -> bool:
    """A losses row that is no defeat: banished, or (S300) returned to its owner's hand."""
    return bool(x.get("banished") or x.get("returned_to_hand"))


def losses(g: Game, led: dict, acts: list, expo: list) -> list:
    """Each own unit defeated (a banished unit is listed with `banished`, not as a defeat): the round, its worth to the
    enemy, carrier or not, what killed it (the last event before its defeat that hurt or removed it), its hp in the
    last view before the killing activation began, the risk the view showed then and where it ended its own last
    activation."""
    out = []
    for d in led.get("_defeats") or []:
        if not d["own"]:
            continue
        if d.get("banished"):
            out.append({"round": d["round"], "unit": d["unit"], "card": d["card"], "banished": True})
            continue
        if d.get("returned_to_hand"):
            out.append(
                {
                    "round": d["round"],
                    "unit": d["unit"],
                    "card": d["card"],
                    "carrier": d.get("carrier"),
                    "returned_to_hand": True,
                }
            )
            continue
        # a unit at 0 health can stay on the board for a while (Last Wail's action before its removal): the damage
        # came after the last view that showed it alive, and the first 'Mx defeated' alarm after that view ends it
        lo = _last_view_with(g, d["unit"], d["item"], alive=True)
        lo = lo if lo is not None else d["last_view"]
        # its 'defeated' alarms up to its removal: the damage event can come with the last of them (after Last Wail)
        alarms = [
            k
            for k in range(lo + 1, d["item"])
            if g.items[k]["k"] == "A" and f"{d['unit']} defeated" in g.items[k]["alarm"]
        ]
        hi = alarms[-1] if alarms else d["item"]
        # the events of the killing reply follow its answer item
        j = hi + 1
        while j < len(g.items) and g.items[j]["k"] == "E":
            j += 1
        kil = _killer(g, d["unit"], d["card"], lo, j - 1)
        rfirst = next((k for k, it in enumerate(g.items) if it["round"] == d["round"]), lo)
        if kil["item"] is None:
            # an effect that defeats with no damage leaves the unit 'alive' in the views until its removal
            kil = _killer(g, d["unit"], d["card"], rfirst, lo, removal_only=True)
        if kil["item"] is None:
            # an attack shown before a swift reaction window deals its damage after the window: the event precedes
            # the last view that showed the unit alive
            kil = _killer(g, d["unit"], d["card"], rfirst, lo)
            if kil["item"] is not None:
                kil["note"] = "the hurting event precedes the last view showing it alive (damage after a window)"
        start = _activation_start(g, kil["item"], rfirst) if kil.get("item") is not None else None
        start = start if start is not None else (kil.get("item") or lo)
        lv = _last_view_with(g, d["unit"], start)
        # damage behind a reaction window lands after the last view: when the first view after the start comes before
        # any event that touches the unit, it shows the health the activation began with
        fv = g.first_view_after(start)
        if (
            fv is not None
            and d["unit"] in g.units(g.view(fv))
            and not any(_touches(g.items[k], d["unit"], d["card"]) for k in range(start, fv))
        ):
            lv = fv
        hp = risk = None
        if lv is not None:
            uu = g.units(g.view(lv)).get(d["unit"])
            hp = uu.get("hp")
            risk = _view_parts(uu)
        # every hurt in the killing activation, in order (the killing blow is the last)
        hurt = []
        if kil.get("item") is not None:
            for k in range(start, kil["item"] + 1):
                h = _killer(g, d["unit"], d["card"], k, k)
                if h["item"] is not None:
                    hurt.append(h["how"])
        own_acts = [a for a in acts if a["unit"] == d["unit"] and a["start"] < start]
        left = end_exposure(g, own_acts[-1], expo) if own_acts else _risk_fields("risk", None)
        names = [u.get("card") for u in (g.units(g.view(d["last_view"])).values()) if u.get("mine")]
        row = {
            "round": d["round"],
            "unit": d["unit"],
            "card": d["card"],
            "worth": d.get("worth"),
            "carrier": d.get("carrier"),
            "seeker": d.get("seeker"),
            "killed_by": kil["how"],
            "killer": kil["by"],
            "hurt_in_killing_activation": hurt,
            "hp_when_killing_activation_began": hp,
        }
        row.update(_risk_fields("risk_at_last_view_before", risk))
        row.update({f"risk_where_left_{k}": left[f"risk_{k}"] for k in RISK_KEYS})
        row["name_shared"] = names.count(d["card"]) > 1
        out.append(row)
    return out


# --- D. situations ------------------------------------------------------------------------------------------------


def _act_of(acts: list, unit: str, rnd: int, after: int) -> dict | None:
    for a in acts:
        if a["unit"] == unit and a["round"] == rnd and (a["end"] or 0) >= after:
            return a
    return None


def kill_chances(g: Game, acts: list) -> list:
    """Each (round, unit, target) the view first rated at kill >= 80% (BEST SHOTS / GAINS) while the unit could still
    act; taken = an attack, charge or skill on that target in the unit's activation that round; killed = the target
    absent from the first view after that activation."""
    seen: dict = {}
    for i in g.views:
        v = g.view(i)
        if v.get("phase") != "action":
            continue
        me = v.get("me") or {}
        units = g.units(v)
        rows = list((me.get("best_shots") or {}).get("shots") or []) + list(me.get("gains") or [])
        for row in rows:
            if not isinstance(row, dict) or (row.get("kill") or 0) < 80:
                continue
            u, t = str(row.get("unit")), str(row.get("target"))
            uu = units.get(u)
            if not uu or (uu.get("exhausted") and not uu.get("active")):
                continue
            key = (v.get("round"), u, t)
            if key not in seen:
                seen[key] = {"item": i, "row": row}
    out = []
    for (rnd, u, t), s in sorted(seen.items(), key=lambda kv: kv[1]["item"]):
        a = _act_of(acts, u, rnd, s["item"])
        took = False
        killed = None
        gone = False
        if a:
            # the target fell to another unit before this one acted: no choice was left
            probe = g.last_view_before(a["start"]) if a["start"] > s["item"] else None
            gone = probe is not None and t not in g.units(g.view(probe))
        if a and not gone:
            labs = [g.items[k]["label"] for k in a["answers"]]
            pat = re.compile(rf"^(attack|charge) {t}\b|^skill .*\bon {t}\b|\(target {t}\b")
            took = any(pat.search(x) for x in labs)
            fv = g.first_view_after(a["end"] or a["start"])
            if took and fv is not None:
                killed = t not in g.units(g.view(fv))
        out.append(
            {
                "round": rnd,
                "unit": u,
                "target": t,
                "shown_kill": s["row"].get("kill"),
                "worth": s["row"].get("worth"),
                "via": s["row"].get("via"),
                "activated": a is not None,
                "target_gone_first": gone,
                "taken": took,
                "killed": killed,
            }
        )
    return out


def claim_chances(g: Game) -> list:
    """Each (round, husk) an own unit could reach (the view's husk `could`) or claimed as things stand (`mine`)
    during that round's action phase; what followed: claimed by this seat at that round's End Phase or not."""
    occ: dict = {}
    last_mine: dict = {}
    for i in g.views:
        v = g.view(i)
        if v.get("phase") != "action":
            continue
        rnd = v.get("round")
        for h in v.get("husks") or []:
            if h.get("used"):
                continue
            mine = [x for x in (h.get("mine") or [])]
            could = [x for x in (h.get("could") or []) if str(x).startswith("M")]
            if mine or could:
                occ.setdefault((rnd, h.get("id")), {"item": i, "could": could, "mine": mine})
            last_mine[(rnd, h.get("id"))] = mine
    out = []
    led_claims = collections.defaultdict(list)
    for i in g.views:
        v = g.view(i)
        for h in v.get("husks") or []:
            if h.get("used"):
                led_claims[h.get("id")].append((i, v.get("round"), h.get("by")))
    for (rnd, hid), s in sorted(occ.items(), key=lambda kv: kv[1]["item"]):
        firsts = led_claims.get(hid) or []
        claimed = None
        for _i, r, by in firsts:
            claimed = (r, by)
            break
        # used first seen in a view of round rnd (end phase) or the first view of rnd+1
        by_me = bool(claimed and claimed[1] == "you" and claimed[0] in (rnd, (rnd or 0) + 1))
        if g.over and rnd == g.over["round"] and not by_me:
            by_me = None  # the record ends at the last End Phase: a claim there is not seen in a later view
        out.append(
            {
                "round": rnd,
                "husk": hid,
                "reachable_by": s["could"],
                "claiming_as_things_stand": last_mine.get((rnd, hid)) or [],
                "claimed_by_me": by_me,
            }
        )
    return out


def spirit_master(g: Game, acts: list) -> list | None:
    """Spirit Master available: core's proxy_attack test (the audit's) on each (decision, view) pair, first time per
    round and (unit, through, target); taken = an answer in the master's activation that round (at or after the
    fire) starting 'skill spirit master'."""
    try:
        sys.path.insert(0, str(HERE))
        import audit_hints as AH
        import core as C
    except Exception:  # noqa: BLE001 - the replay needs core; without it the metric is not available
        return None
    core = C.Core(AH._Rec())
    seen = set()
    out = []
    for i, it in enumerate(g.items):
        if it["k"] != "D":
            continue
        fv = g.first_view_after(i)
        if fv is None:
            continue
        # the view the bridge read for this decision: the first after it, before the next decision
        if any(g.items[k]["k"] == "D" for k in range(i + 1, fv)):
            continue
        try:
            lines = core._hint_proxy_attack(it["d"], json.loads(json.dumps(g.view(fv)))) or []
        except Exception:  # noqa: BLE001
            continue
        for key, _x, text in lines:
            k = (it["round"], tuple(key))
            if k in seen:
                continue
            seen.add(k)
            # the master's own activation that round (the audit reads the activation of the unit whose menu fired)
            a = _act_of(acts, str(key[0]), it["round"], i)
            labs = [g.items[x]["label"].lower() for x in (a["answers"] if a else [])]
            out.append(
                {
                    "round": it["round"],
                    "unit": key[0],
                    "through": key[1],
                    "target": key[2],
                    "shown": text,
                    "taken": any(x.startswith("skill spirit master") for x in labs),
                }
            )
    return out


def risky_ends(g: Game, acts: list, expo: list) -> tuple:
    """(a) each own activation that ended where the view gave the unit a kill risk >= 50% in either half of its
    exposure (each row carries the three figures: `risk_this_round`, `risk_next_round`, `risk_this_or_next`; the
    scalars count each); (b) the Seeker at half health or less ending an activation where an enemy can reach it (risk
    shown > 0, either half). What followed: died before its next activation (which can be next round)."""
    seeker = g.seeker_card("me")
    risky, seek, cover = [], [], [0, 0]
    for a in acts:
        ex = end_exposure(g, a, expo)
        cover[0] += 1
        if ex["risk_this_or_next"] is None:
            continue
        cover[1] += 1
        lv = g.last_view_before(a["end"] or a["start"])
        uu = g.units(g.view(lv)).get(a["unit"]) if lv is not None else None
        died = _died_before_next_activation(g, a, acts)
        row = {"round": a["round"], "unit": a["unit"]}
        row.update({f"risk_{k}": ex[f"risk_{k}"] for k in RISK_KEYS})
        row.update(
            {
                "source": ex["source"],
                "died": died,
                "died_this_round": _died_before_next_activation(g, a, acts, False, True),
            }
        )
        if ex["risk_this_or_next"] >= 50:
            risky.append(row)
        low = uu and uu.get("card") == seeker and uu.get("hp") is not None and uu.get("max_hp")
        if low and uu["hp"] * 2 <= uu["max_hp"] and ex["risk_this_or_next"] > 0:
            seek.append(dict(row, hp=uu["hp"], max_hp=uu["max_hp"]))
    return risky, seek, {"activations": cover[0], "with_a_figure": cover[1]}


# --- E. mechanical misplays ---------------------------------------------------------------------------------------


def ap_left_with_attack(g: Game) -> list:
    """'end activation' answered (not auto) while the menu listed an attack, charge or a skill on an enemy; the
    estimated cost: the best kill x worth the last view gave that unit (BEST SHOTS / GAINS), if any."""
    out = []
    for i, it in enumerate(g.items):
        if it["k"] != "A" or it["auto"] or not it["label"].startswith("end activation"):
            continue
        d = it["dec"]
        if d.get("type") != "action_choose_action":
            continue
        opts = [o for o in d.get("options") or [] if isinstance(o, dict)]
        att = [
            o["label"]
            for o in opts
            if o.get("kind") in ("attack", "charge") or re.match(r"^skill .* on E\d+", str(o.get("label") or ""))
        ]
        if not att:
            continue
        unit = d.get("unit")
        lv = g.last_view_before(i)
        ev = None
        if lv is not None:
            me = g.view(lv).get("me") or {}
            rows = list((me.get("best_shots") or {}).get("shots") or []) + list(me.get("gains") or [])
            evs = [
                (r.get("kill") or 0) / 100 * (r.get("worth") or 0)
                for r in rows
                if isinstance(r, dict) and str(r.get("unit")) == str(unit)
            ]
            ev = round(max(evs), 2) if evs else None
        out.append({"round": it["round"], "unit": unit, "ap": d.get("ap"), "offered": att, "est_cost": ev})
    return out


def unspent_echo(g: Game) -> list:
    """Rounds in which the own activation menu offered a spell (an option of kind spell / swift, its echo `price`),
    this seat cast none, and the echo left at the round's last view was at least the cheapest such price. No mastery
    cost: the record gives none, and unspent echo is kept for the next round (rules 3.2: "Echo is cumulative")."""
    offered: dict = collections.defaultdict(dict)
    cast_rounds = set()
    for it in g.items:
        if it["k"] == "D" and it["d"].get("type") == "action_choose_action":
            for o in it["d"].get("options") or []:
                if isinstance(o, dict) and o.get("kind") in ("spell", "swift") and isinstance(o.get("price"), int):
                    offered[it["round"]][str(o.get("card") or o.get("label"))] = o["price"]
        if it["k"] == "E":
            m = CAST_RE.match(it["text"])
            if m and _side_of(m.group(2), g.mine_seat) == "me":
                cast_rounds.add(it["round"])
    out = []
    for r, cards in sorted(offered.items()):
        if r in cast_rounds or not cards:
            continue
        lv = [i for i in g.views if g.items[i]["round"] == r]
        echo = (g.view(lv[-1]).get("me") or {}).get("echo") if lv else None
        if isinstance(echo, int) and echo >= min(cards.values()):
            out.append({"round": r, "offered": dict(sorted(cards.items())), "echo_left": echo})
    return out


def echo_at_end(g: Game) -> int | None:
    """Own echo in the last view: it scores nothing at the end."""
    return (g.view(g.views[-1]).get("me") or {}).get("echo") if g.views else None


STOP_RE = re.compile(r"STOPPED at step \d+ \('([^']*)'\): ([^\n]*)")


def overrides(g: Game, acts: list) -> list:
    """A step the bridge stopped on a warning (an EXPOSURE kill figure >= 50% or 'LETHAL') that the next act resent
    with '!'; what followed: the unit named died before its next activation."""
    out = []
    rounds = []  # the round each trail entry's reply shows (its head line, else the last one seen)
    rnd = 1
    for t in g.trail:
        m = re.search(r"^R(\d+) \w+ \|", t["reply"], re.M)
        rnd = int(m.group(1)) if m else rnd
        rounds.append(rnd)
    for k in range(1, len(g.trail)):
        t = g.trail[k]
        if t["kind"] != "act":
            continue
        steps = [s for s in (t["args"] or {}).get("plan") or [] if isinstance(s, str) and s.rstrip().endswith("!")]
        if not steps:
            continue
        pj = next((j for j in range(k - 1, -1, -1) if g.trail[j]["kind"] == "act"), None)
        prev = g.trail[pj]["reply"] if pj is not None else ""
        m = STOP_RE.search(prev)
        if not m:
            continue
        stopped, why = m.group(1), m.group(2)
        if not any(s.rstrip("! ").strip() == stopped.strip() for s in steps):
            continue
        risk = _kill(why)
        lethal = "LETHAL" in why
        if not (lethal or (risk is not None and risk >= 50)):
            continue
        um = (
            re.search(r"EXPOSURE (M\d+)", why)
            or re.search(r"\b(M\d+) at \(", why)
            or re.search(r"\((M\d+) hp \d+: LETHAL", why)
            or re.search(r"\b(M\d+)\b", why)
        )
        unit = um.group(1) if um else None
        out.append({"step": stopped, "unit": unit, "risk": risk, "lethal": lethal, "round": rounds[pj]})
    # what followed: the unit's next activation after the override's round
    for o in out:
        if not o["unit"]:
            o["died"] = None
            continue
        cand = [a for a in acts if a["unit"] == o["unit"] and a["round"] == o["round"]]
        o["died"] = _died_before_next_activation(g, cand[-1], acts, during=True) if cand else None
    return out


def last_round_husk(g: Game, led: dict, ls: list) -> list:
    """Own relic carriers defeated in the last round played (each leaves a husk on the table); whether the enemy
    re-claimed a husk that round; the cost: the carrier's worth to the enemy, the 10 lost, and 10 if re-claimed."""
    if not g.over:
        return []
    last = g.over["round"]
    reclaimed = sum(
        1 for r in led.get("rows") or [] if r["round"] == last and r["side"] == "opp" and r["cause"] == "husk_reclaim"
    )
    out = []
    for x in ls:
        if x["round"] == last and not not_defeated(x) and x["carrier"]:
            out.append(
                {
                    "round": last,
                    "unit": x["unit"],
                    "enemy_reclaimed_that_round": reclaimed > 0,
                    "cost": (x["worth"] or 0) + 10 + (10 if reclaimed else 0),
                }
            )
    return out


# --- F. resource use ----------------------------------------------------------------------------------------------


def resources(g: Game) -> dict:
    spells = {"me": collections.Counter(), "opp": collections.Counter()}
    bids = {"me": [], "opp": []}
    soul = []
    seen_bids = set()
    for it in g.items:
        if it["k"] != "E":
            continue
        t = it["text"]
        m = CAST_RE.match(t)
        if m:
            spells[_side_of(m.group(2), g.mine_seat)][it["round"]] += 1
        if t.startswith("BID REVEAL"):
            for m2 in BID_RE.finditer(t):
                s = _side_of(m2.group(1), g.mine_seat)
                key = (it["round"], s, m2.group(2))
                if key not in seen_bids:
                    seen_bids.add(key)
                    bids[s].append({"round": it["round"], "card": m2.group(2), "cost": int(m2.group(3))})
        m = SOUL_RE.match(t)
        if m:
            soul.append({"round": it["round"], "health": int(m.group(2)), "for": m.group(4)})
    # echo spent: the sum of drops of each side's echo between consecutive views of one round (a gain and a spend
    # between two views net out)
    spent = {"me": collections.Counter(), "opp": collections.Counter()}
    for a, b in zip(g.views, g.views[1:], strict=False):
        va, vb = g.view(a), g.view(b)
        if va.get("round") != vb.get("round"):
            continue
        for s in ("me", "opp"):
            x, y = (va.get(s) or {}).get("echo"), (vb.get(s) or {}).get("echo")
            if isinstance(x, int) and isinstance(y, int) and y < x:
                spent[s][va.get("round")] += x - y
    return {
        "spells_per_round": {s: dict(sorted(c.items())) for s, c in spells.items()},
        "spells": {s: sum(c.values()) for s, c in spells.items()},
        "echo_spent_per_round": {s: dict(sorted(c.items())) for s, c in spent.items()},
        "echo_spent": {s: sum(c.values()) for s, c in spent.items()},
        "bids": bids,
        "bid_cards": {s: len(v) for s, v in bids.items()},
        "soul_sacrifice": soul,
        "soul_sacrifice_health": sum(x["health"] for x in soul),
    }


# --- G. setup, scored apart from play -----------------------------------------------------------------------------

# a corner's line in a setup decision's INFO or a zone-choice option ('corner 1 at (15,15), the enemy then deploys at
# corner 4; value -3.6 (...)')
CORNER_RE = re.compile(
    r"corner (\d) at \((-?\d+(?:\.\d+)?),(-?\d+(?:\.\d+)?)\), the enemy then deploys at corner (\d); "
    r"value ([+-]?\d+(?:\.\d+)?)"
)
OPP_CHOICE_RE = re.compile(r"^\[OPP\] setup_bid_choice -> (\w+)")
OPP_CORNER_RE = re.compile(r"^\[OPP\] deployment_zone_choice -> chooses corner (\d)")
OPPOSITE = {1: 4, 4: 1, 2: 3, 3: 2}
TOOK = {"deployment_zone": "zone", "initiative": "initiative"}
CAP_RE = re.compile(r"\bmax\s*(\d+)", re.I)


def _plan_events(g: Game) -> list:
    """The trail's plan records in order: (index, args) for rows of kind `plan` that carry an `event` (core writes one
    such row per plan event and a second row with the call's own text, which has no `event`)."""
    return [
        (i, t["args"])
        for i, t in enumerate(g.trail)
        if t.get("kind") == "plan" and isinstance(t.get("args"), dict) and t["args"].get("event")
    ]


def _bid_cap(g: Game) -> int | None:
    """The setup plan's `bid: max N` in force when the setup bid was revealed: the last setup_write or `bid` amend
    before the first trail reply that shows a BID REVEAL (all of them when no reply shows one). None: no setup plan,
    or its bid field names no cap."""
    reveal = next((i for i, t in enumerate(g.trail) if "BID REVEAL" in t["reply"]), len(g.trail))
    cap = None
    for i, a in _plan_events(g):
        if i > reveal:
            break
        text = None
        if a["event"] == "setup_write":
            text = (a.get("fields") or {}).get("bid") if isinstance(a.get("fields"), dict) else None
        elif a["event"] == "amend" and a.get("field") == "bid":
            text = a.get("new")
        if text is not None:
            m = CAP_RE.search(str(text))
            cap = int(m.group(1)) if m else None
    return cap


def setup_measures(g: Game, led: dict, th: dict, res: dict) -> dict:
    """The setup, apart from play: the setup bid's cost (each side), won or not, what its winner took (zone or
    initiative) and which seat chose the corner, this seat's corner and its value (the CORNER VALUE the setup
    decisions printed: +X favours this seat's corner), round-1 relic claims of each seat (claims, not points), the
    lead after round 1, and whether the bid paid more than the setup plan's `bid: max N`. None: not in the record."""
    won = took = took_by = corner = None
    table: dict = {}
    for it in g.items:
        if it["k"] == "D" and it["d"].get("type") in SETUP_TYPES:
            d = it["d"]
            texts = [str(d.get("info") or "")] + [str(o.get("label") or "") for o in d.get("options") or []]
            for t in texts:
                for m in CORNER_RE.finditer(t):
                    table[int(m.group(1))] = float(m.group(5))
            if d.get("type") == "setup_bid_choice":
                won = True
        elif it["k"] == "A":
            typ = (it.get("dec") or {}).get("type")
            if typ == "setup_bid_choice":
                won, took, took_by = True, TOOK.get(it["label"], it["label"] or None), "me"
            elif typ == "deployment_zone_choice":
                m = CORNER_RE.search(it["label"]) or re.match(r"corner (\d)", it["label"])
                corner = int(m.group(1)) if m else None
        elif it["k"] == "E":
            m = OPP_CHOICE_RE.match(it["text"])
            if m:
                won, took, took_by = False, TOOK.get(m.group(1), m.group(1)), "opp"
            m = OPP_CORNER_RE.match(it["text"])
            if m:
                corner = OPPOSITE.get(int(m.group(1)))
    cost = {s: next((b["cost"] for b in res["bids"][s] if b["round"] == 1), None) for s in ("me", "opp")}
    rows = led.get("rows") or [] if led.get("available") else None
    r1 = (
        {
            s: sum(1 for r in rows if r["round"] == 1 and r["side"] == s and r["cause"] == "relic_claim")
            for s in ("me", "opp")
        }
        if rows is not None
        else {"me": None, "opp": None}
    )
    cap = _bid_cap(g)
    # the setup bid's rule (rule 0, the setup plan's `bid: max N`): its nudges and overrides, scored here, not in play
    sb = _setup_bid_rule(g)
    return {
        "setup_bid_nudges": sb[0],
        "setup_bid_overrides": sb[1],
        "setup_bid_cost": cost["me"],
        "setup_bid_cost_opp": cost["opp"],
        "setup_bid_won": won,
        "took": took,
        "took_by": took_by,
        "corner": corner,
        "corner_value": table.get(corner) if corner is not None else None,
        "r1_claims_me": r1["me"],
        "r1_claims_opp": r1["opp"],
        "lead_after_r1": (th.get("lead_after_round") or {}).get(1),
        "bid_cap": cap,
        "bid_over_plan_cap": (cost["me"] > cap) if (cap is not None and cost["me"] is not None) else None,
    }


def _setup_bid_rule(g: Game) -> tuple:
    """(nudges, overrides) of rule 0, the setup bid's `bid: max N`; (None, None) for a seat without the two-plan
    records."""
    if plan_format(g) not in ("v2", "none"):
        return None, None
    evs = [a for _i, a in _plan_events(g)]
    return (
        sum(1 for a in evs if a["event"] == "rule_nudge" and _is_setup_rule(a)),
        sum(1 for a in evs if a["event"] == "rule_override" and _is_setup_rule(a)),
    )


def _is_setup_rule(a: dict) -> bool:
    """Rule 0 is the setup bid's (game_plan: the setup plan's `bid: max N`, checked at the setup bid)."""
    return a.get("n") == 0 or a.get("kind") == "bid"


# --- H. play: the lead from round 2 and the plan's use ------------------------------------------------------------

# the plan records of the two-plan trail (spec 2.10); an older trail has `write` (part plan / combos / threats) and
# `shown` instead
PLAN_EVENTS = (
    "setup_write",
    "game_write",
    "refused",
    "check_shown",
    "keep",
    "amend",
    "rule_set",
    "rule_off",
    "rule_nudge",
    "rule_override",
    "rule_again",
)
# core's rows of a plan seat that need no stored plan: the start, the first-act stop, the round check's stop, a skip
PLAN_SEAT_ROWS = ("start", "first_act_stop", "check_stop", "skip")
LEGACY_EVENTS = ("write", "shown", "material")
PLAN_PLAY_KEYS = (
    "plan_versions",
    "amends",
    "keeps_explicit",
    "keeps_implicit",
    "keeps_limit",
    "checks_shown",
    "nudges",
    "rule_again",
    "nudges_by_form",
    "overrides",
    "overrides_by_form",
    "override_rate",
    "overrides_then_lost",
    "override_rows",
)


def plan_format(g: Game) -> str | None:
    """`v2` (the two-plan records with a stored plan), `none` (a plan seat's two-plan rows but no plan ever stored:
    its counts are zero), `legacy` (only the older records: version 0) or None (no plan record at all)."""
    evs = [a["event"] for _i, a in _plan_events(g)]
    if any(e in ("setup_write", "game_write") for e in evs):
        return "v2"
    if any(e in PLAN_EVENTS or e in PLAN_SEAT_ROWS for e in evs):
        return "none"
    return "legacy" if any(e in LEGACY_EVENTS for e in evs) else None


def play_measures(g: Game, th: dict, acts: list) -> dict:
    """The lead by round and its mean from round 2 on (any record), and the plan's use (two-plan records only; None
    for a legacy record or a seat without a plan): versions, amends, keeps (explicit / implicit / limit), checks shown,
    rule nudges and overrides by form, later breaches sent (rule_again), the override rate (overrides per nudge), and
    overrides whose unit was defeated before its next activation."""
    leads = th.get("lead_after_round") or {}
    rs = sorted(leads)
    later = [leads[r] for r in rs if r >= 2]
    fmt = plan_format(g)
    out: dict = {
        "lead_by_round": [leads[r] for r in rs],
        "mean_lead_r2_on": round(statistics.mean(later), 2) if later else None,
        "plan_format": fmt,
    }
    out.update({k: None for k in PLAN_PLAY_KEYS})
    if fmt not in ("v2", "none"):
        if fmt == "legacy":
            parts = [a.get("part") for _i, a in _plan_events(g) if a["event"] == "write"]
            out["legacy_parts"] = sorted({p for p in parts if p})
        return out
    evs = [a for _i, a in _plan_events(g)]
    vs = [a.get("v") for a in evs if isinstance(a.get("v"), int)]
    vs += [a.get("v_to") for a in evs if isinstance(a.get("v_to"), int)]
    # play's rules only: the setup bid's rule 0 is scored with the setup
    nudges = [a for a in evs if a["event"] == "rule_nudge" and not _is_setup_rule(a)]
    ovs = [a for a in evs if a["event"] == "rule_override" and not _is_setup_rule(a)]
    keeps = _check_answers(evs)
    rows = []
    for o in ovs:
        # its nudge: the same rule at the decision the override names, else the last nudge of that rule before it.
        # The same rule: the same text when both rows carry it (fix round 2: `plan rule <n> off` renumbers the
        # rules), else the same number
        cand = [x for x in nudges if _same_rule(x, o)]
        nd = next((x for x in cand if x.get("decision") == o.get("nudge_decision")), None)
        if nd is None:
            before = [x for x in cand if evs.index(x) < evs.index(o)]
            nd = before[-1] if before else None
        unit = str((nd or {}).get("unit") or "")
        rnd = (nd or {}).get("round") or o.get("round")
        lost = None
        if re.fullmatch(r"M\d+", unit):
            own = [a for a in acts if a["unit"] == unit and a["round"] == rnd]
            lost = _died_before_next_activation(g, own[-1], acts, during=True) if own else None
        rows.append(
            {
                "n": o.get("n"),
                "form": (nd or {}).get("form"),
                "step": o.get("step"),
                "unit": unit or None,
                "round": rnd,
                "same_step": o.get("same_step"),
                "lost": lost,
            }
        )
    out.update(
        {
            "plan_versions": max(vs) if vs else 0,
            "amends": sum(1 for a in evs if a["event"] == "amend"),
            "keeps_explicit": sum(1 for a in keeps if a.get("how") == "explicit"),  # answers to a check only
            "keeps_implicit": sum(1 for a in keeps if a.get("how") == "implicit"),
            "keeps_limit": sum(1 for a in keeps if a.get("how") == "limit"),
            "checks_shown": sum(1 for a in evs if a["event"] == "check_shown"),
            "nudges": len(nudges),
            # a later breach of a rule already nudged this round, sent with its line: neither a nudge nor an override
            "rule_again": sum(1 for a in evs if a["event"] == "rule_again" and not _is_setup_rule(a)),
            "nudges_by_form": dict(sorted(collections.Counter(str(a.get("form")) for a in nudges).items())),
            "overrides": len(ovs),
            "overrides_by_form": dict(sorted(collections.Counter(str(r["form"]) for r in rows).items())),
            "override_rate": _rate(len(ovs), len(nudges)),
            "overrides_then_lost": sum(1 for r in rows if r["lost"]),
            "override_rows": rows,
        }
    )
    return out


def _rule_text(a: dict) -> str:
    return " ".join(str(a.get("text") or "").lower().split())


def _same_rule(nudge: dict, override: dict) -> bool:
    """A rule_nudge row and a rule_override row name the same rule: by its text when both carry one, else by n."""
    if _rule_text(nudge) and _rule_text(override):
        return _rule_text(nudge) == _rule_text(override)
    return nudge.get("n") == override.get("n")


def _check_answers(evs: list) -> list:
    """The keeps that answer a round check: the first keep after a check_shown row of the same round, before a change
    (an amend, a rule set or off, a new game plan) answers it (a keep with no check open, or a second one, answers
    nothing). A `limit` keep (the change limit closed the check: core writes it only while a check is open) counts
    once per check in that check's round, after the round's changes too."""
    out = []
    open_round = None
    shown_round = None
    limit_done = False
    for a in evs:
        e = a["event"]
        if e == "check_shown":
            open_round = shown_round = a.get("round")
            limit_done = False
        elif e == "keep" and a.get("how") == "limit":
            if shown_round is not None and a.get("round") == shown_round and not limit_done:
                out.append(a)
                limit_done = True
                open_round = None
        elif e == "keep" and open_round is not None and a.get("round") == open_round:
            out.append(a)
            open_round = None
        elif e in ("amend", "rule_off", "game_write") or (e == "rule_set" and a.get("parsed") is not False):
            if a.get("round") == open_round:
                open_round = None
    return out


# the opponent's totals in one seat's ledger, and the other seat's own figure for the same thing
OPP_FROM_OTHER = {
    "opp_relic_claims": "me_relic_claims",
    "opp_husk_reclaims": "me_husk_reclaims",
    "opp_from_defeats": "me_from_defeats",
    "opp_carrier_lost": "me_carrier_lost",
    "r1_claims_opp": "r1_claims_me",
    "opp_relic_claims_per_round": "me_relic_claims_per_round",
    "opp_husk_reclaims_per_round": "me_husk_reclaims_per_round",
    "opp_from_defeats_per_round": "me_from_defeats_per_round",
}


def cross_fill(games: list) -> list:
    """Where both seats of a two-agent game were mined, each seat's opponent totals are taken from the other seat's
    own figures (its `me_*`), which are complete: a seat's own record can miss the other side's claims (recap C §7:
    005 p2 booked the winner's last two claims, +20, as `other`). The figures the seat's own record gave are kept
    under `opp_own_record`; `opp_source` says which was used. In place; returns the games."""
    by: dict = collections.defaultdict(dict)
    for g in games:
        if g.get("seat"):
            by[str(g["game"]).rsplit("/", 1)[0]][g["seat"]] = g
    for pair in by.values():
        if len(pair) != 2:
            continue
        a, b = pair.get("player1"), pair.get("player2")
        for me, other in ((a, b), (b, a)):
            own = {}
            for k, src in OPP_FROM_OTHER.items():
                v = other["scalars"].get(src)
                if v is None:
                    continue
                own[k] = me["scalars"].get(k)
                me["scalars"][k] = v
                if k == "r1_claims_opp" and isinstance(me.get("setup"), dict):
                    me["setup"][k] = v
            me["opp_own_record"] = own
            me["opp_source"] = "other seat"
    return games


# --- one game -----------------------------------------------------------------------------------------------------


def mine(rec_or_path) -> dict:
    rec = rec_or_path if isinstance(rec_or_path, dict) else load(rec_or_path)
    g = Game(rec)
    acts = activations(g)
    expo = _exposures(g)
    led = ledger(g)
    ls = losses(g, led, acts, expo) if led.get("available") else None
    kc = kill_chances(g, acts)
    cc = claim_chances(g)
    sm = spirit_master(g, acts)
    risky, seek, cover = risky_ends(g, acts, expo)
    ov = overrides(g, acts)
    ap = ap_left_with_attack(g)
    ue = unspent_echo(g)
    lr = last_round_husk(g, led, ls or []) if led.get("available") else None
    res = resources(g)
    led.pop("_defeats", None)
    th = through_game(g)
    out = {
        "game": g.name,
        "set": re.sub(r"_s\d+$", "", g.name),
        "seed": int(m.group(1)) if (m := re.search(r"_s(\d+)$", g.name)) else None,
        "seeker": g.seats[0],
        "enemy": g.seats[1],
        "through": th,
        "ledger": led,
        "losses": ls,
        "kill_chances": kc,
        "claim_chances": cc,
        "spirit_master": sm,
        "risky_ends": risky,
        "risky_ends_cover": cover,
        "seeker_low_exposed": seek,
        "overrides": ov,
        "ap_left_with_attack": ap,
        "unspent_echo_rounds": ue,
        "echo_at_end": echo_at_end(g),
        "last_round_husks": lr,
        "resources": res,
        "setup": setup_measures(g, led, th, res),
        "play": play_measures(g, th, acts),
        "replay_of": rec.get("replay_of"),
        # S300: per-claim records and the carrier at each death, from the match recorder's rows (None without them)
        "relics": relic_track(rec["record_rows"], g.mine_seat) if rec.get("record_rows") is not None else None,
        # S323: the mechanism counts (a tuned guide's plays), from the recorder's rows (None without them)
        "mechanism": mechanism(rec["mech_rows"], g.mine_seat, g.seats[0]) if rec.get("mech_rows") is not None else None,
    }
    out["connector"] = connector_measures(g, rec)
    out["behaviour"] = behaviour(rec)  # S318: per-decision rows for the twin comparison (eval_pairs analyze)
    ts = rec.get("two_seat")
    if isinstance(ts, dict):
        # a two-agent game, mined for one seat: which seat, its switches (None: not recorded), the game's seed
        out["game"] = f"{g.name}/{ts.get('seat')}"
        out["seat"] = ts.get("seat")
        out["game_plan"] = ts.get("game_plan")
        out["lessons"] = ts.get("lessons")
        out["arm"] = ts.get("arm")
        if "deck" in ts:
            out["deck"] = ts["deck"]  # S393: the deck the seat played (load: the host's seat_switches row)
        if ts.get("seed") is not None:
            out["seed"] = ts.get("seed")
    out["scalars"] = scalars(out)
    return out


# S302 (M15): the rows and reply texts of a plan-caused stop (the plan rework removed them all: expected 0)
STOP_EVENTS = ("step_act_stop", "first_act_stop", "check_stop", "rule_override")
STOP_TEXTS = ("not sent: a plan step",)  # the old PLAN_STEP_REFUSED; the new text says the game steps were sent


# (2026-12-26) the length over which Claude Code's Bash tool keeps a command's output in a file (the pilots' CLI)
REPLY_FILE_CHARS = 30_000


def connector_measures(g: Game, rec: dict) -> dict:
    """S302 (M15): per seat-game, what the connector did for the seat: its calls and deciding seconds (the seat's
    summary file; None without it), the plan's re-shows by trigger (check_shown rows), the rule reminders (rule_nudge
    rows; the setup bid's rule 0 apart as reminders_setup), the notes shown at plan time (ids), the decision notes
    (ids), the plan fields a write dropped (`dropped` on game_write / setup_write rows; re-shows count every trigger,
    `hold` included), whether the threat list was said, the notes store's short hash and live-note count (the host's
    notes_store row, else summary.notes, else the trail's notes rows), the rule stops (STOP_EVENTS rows plus act
    replies with a STOP_TEXTS text: expected 0) and the seat's arm. A two-agent record only reads its own seat's."""
    summ = rec.get("summary") if isinstance(rec.get("summary"), dict) else {}
    plan = [a for _i, a in _plan_events(g)]
    trig: collections.Counter = collections.Counter()
    for a in plan:
        if a["event"] == "check_shown":
            for k in a.get("trigger") or ["(none recorded)"]:
                trig[str(k)] += 1
    nudges = [a for a in plan if a["event"] == "rule_nudge"]
    # S303: a plan write stores what parses and names the fields that did not (`dropped`; older rows: none)
    dropped = [
        str(x)
        for a in plan
        if a["event"] in ("game_write", "setup_write")
        for x in (
            a.get("dropped") if isinstance(a.get("dropped"), list) else [a["dropped"]] if a.get("dropped") else []
        )
    ]
    notes = [t.get("args") for t in g.trail if t.get("kind") == "notes" and isinstance(t.get("args"), dict)]
    store = next(
        (
            (t.get("args") or {}).get("notes_store")
            for t in g.trail
            if t.get("kind") == "notes_store" and isinstance(t.get("args"), dict)
        ),
        None,
    ) or summ.get("notes_store")
    sn = summ.get("notes") if isinstance(summ.get("notes"), dict) else {}
    shown_rows = [a for a in notes if a.get("event") == "shown"]
    shown = sn.get("shown")
    if shown is None and shown_rows:
        shown = [i for a in shown_rows for i in a.get("ids") or []]
    at = sn.get("at")
    if at is None and notes:
        at = [a.get("id") for a in notes if a.get("event") == "at"]
    threats = sn.get("threats_said")
    if threats is None and notes:
        threats = any(a.get("event") == "threats" and a.get("shown") for a in notes)
    sha = (store or {}).get("sha") or sn.get("file") or next((a.get("file") for a in shown_rows if a.get("file")), None)
    stop_rows = collections.Counter(a["event"] for a in plan if a["event"] in STOP_EVENTS)
    stop_replies = sum(
        1 for t in g.trail if t.get("kind") == "act" and any(x in str(t.get("reply") or "").lower() for x in STOP_TEXTS)
    )
    ts = rec.get("two_seat") if isinstance(rec.get("two_seat"), dict) else {}
    timed, per_round = note_uptake(g.trail)
    # (2026-12-26) the delivery check: the replies this seat's trail recorded (each request's reply as the session
    # returned it; an owed-reply notice put before it is not counted) longer than REPLY_FILE_CHARS, which Claude Code's
    # Bash tool shows as a file the pilot must open, and the longest
    sizes = [len(t["reply"]) for t in g.trail if t.get("reply")]
    return {
        "replies_over_30000": sum(1 for n in sizes if n > REPLY_FILE_CHARS),
        "largest_reply": max(sizes) if sizes else None,
        "notes_timed": timed,
        "notes_per_round": per_round,
        "arm": ts.get("arm"),
        "calls": summ.get("calls"),
        "deciding_s": summ.get("deciding_s"),
        "reshows": sum(trig.values()),
        "reshows_by_trigger": dict(sorted(trig.items())),
        "plan_fields_dropped": len(dropped),
        "plan_fields_dropped_names": dropped,
        "reminders": sum(1 for a in nudges if not _is_setup_rule(a)),
        "reminders_setup": sum(1 for a in nudges if _is_setup_rule(a)),
        "notes_shown": list(shown) if shown is not None else None,
        "notes_at": list(at) if at is not None else None,
        "threats_said": bool(threats) if threats is not None else None,
        "notes_file_sha": sha,
        "notes_live": (store or {}).get("live"),
        "rule_stop_rows": dict(sorted(stop_rows.items())),
        "rule_stops": sum(stop_rows.values()) + stop_replies,
        **({"community_chars": cc} if (cc := community_chars(g.trail)) is not None else {}),
        # Step 12, fix round 3 (R30): the community notes' uptake apart from ours (key absent when none was shown)
        **(
            {"community_notes_timed": ct[0], "community_notes_per_round": ct[1]}
            if (ct := note_uptake(g.trail, community=True))[0] or ct[1]
            else {}
        ),
        # Step 12, fix round 3 (R2): the community content files the seat's `plan` mode read (summary.community_files)
        **({"community_files": dict(summ["community_files"])} if isinstance(summ.get("community_files"), dict) else {}),
    }


# Step 12 (the `plan` community mode): the parts of the community text a seat is shown, by trail row
COMMUNITY_ROW_PART = {"start": "start", "combos": "combos", "matchups": "matchups"}


def community_chars(trail: list) -> dict | None:
    """Step 12: the characters of community content a seat was shown in one game, by part: the seeded starting plan
    (`community` start row), the plan's round lines (`plan` round_line rows), the community plays after the sheet and
    the matchup notes after `threats deck` (`community` combos / matchups rows), the community notes (`notes` timed rows
    marked `community`); `total` and the `ids` shown (sorted). None when the trail has no such row (every seat outside
    the mode: its record is as before). The trail-only cond_log rows are not shown text."""
    out = {"start": 0, "round_lines": 0, "combos": 0, "matchups": 0, "notes": 0}
    ids: set = set()
    seen = False
    for t in trail:
        a = t.get("args")
        if not isinstance(a, dict):
            continue
        kind, ev = t.get("kind"), a.get("event")
        part = None
        if kind == "community" and ev in COMMUNITY_ROW_PART:
            part = COMMUNITY_ROW_PART[ev]
        elif kind == "plan" and ev == "round_line":
            part = "round_lines"
        elif kind == "notes" and ev == "timed" and a.get("community") is True:
            part = "notes"
            ids.add(str(a.get("id")))
        if part is None:
            continue
        seen = True
        n = a.get("chars")
        out[part] += int(n) if isinstance(n, int) and not isinstance(n, bool) else 0
        ids |= {str(x) for x in a.get("ids") or []}
    if not seen:
        return None
    return {**out, "total": sum(out.values()), "ids": sorted(ids)}


def _act_text(row: dict) -> str:
    """An act's steps as sent and the reply's step lines ("step 1 '2': claim ... with M3": the label a bare number
    stood for)."""
    a = row.get("args")
    steps = a.get("plan") if isinstance(a, dict) else a
    steps = [str(x) for x in steps] if isinstance(steps, list) else [str(steps or "")]
    said = [ln.strip() for ln in str(row.get("reply") or "").split("\n") if ln.strip().startswith("step ")]
    return " | ".join(steps + said)


def note_uptake(trail: list, community: bool = False) -> tuple:
    """S318 (fix round 7): ([{id, round, kind, took}], {round: notes shown}). Each timed note shown (a `timed` notes
    row): `took` is whether the seat's next act (the answer to that decision) took what the note's `favours` favours
    (mine_lessons.favours_took: a match found / an avoid not found), None for a note without `favours` or with no act
    after it. Per round: every note line the seat was shown (the plan-time block's notes, `at`, `now_true` and `timed`
    notes), by the round of its row. Step 12, fix round 3 (R30): the community notes (rows marked `community`, the
    `plan` mode's notes_community.json) are counted apart: left out by default, the only ones with `community`."""
    import mine_lessons as ML  # noqa: PLC0415

    out: list = []
    per_round: collections.Counter = collections.Counter()
    for i, t in enumerate(trail):
        a = t.get("args")
        if t.get("kind") != "notes" or not isinstance(a, dict):
            continue
        if (a.get("community") is True) != community:
            continue
        ev, rnd = a.get("event"), a.get("round")
        if ev == "shown":
            per_round[str(rnd)] += len(a.get("ids") or [])
        elif ev in ("at", "now_true", "timed"):
            per_round[str(rnd)] += 1
        if ev != "timed":
            continue
        took = None
        if a.get("favours"):
            nxt = next((x for x in trail[i + 1 :] if x.get("kind") == "act"), None)
            if nxt is not None:
                took = ML.favours_took(a["favours"], _act_text(nxt))
        out.append({"id": a.get("id"), "round": rnd, "kind": a.get("kind"), "took": took})
    return out, dict(sorted(per_round.items(), key=lambda kv: (len(kv[0]), kv[0])))


def behaviour(rec: dict) -> dict | None:
    """S318: the seat's decisions for the twin comparison (decision_seq rows) and the share of them that are the
    built-in bot's first choice; None for a record without decisions.jsonl."""
    seq = rec.get("decision_seq")
    if seq is None:
        return None
    firsts = [x[3] for x in seq if x[3] is not None]
    return {"decisions": seq, "first_choice_share": _rate(sum(firsts), len(firsts))}


def _rate(num: int, den: int):
    return round(num / den, 3) if den else None


def scalars(m: dict) -> dict:
    """The per-game numbers the summary aggregates (None: not available in this record)."""
    th, led, rs = m["through"], m["ledger"], m["resources"]
    t = (led.get("totals") or {}) if led.get("available") else {}
    rounds = th.get("rounds") or 0
    ls = [x for x in m["losses"] or [] if not not_defeated(x)]
    kc, cc, sm = m["kill_chances"], m["claim_chances"], m["spirit_master"]
    cc_known = [c for c in cc if c["claimed_by_me"] is not None]
    # a kill the unit could still choose: it activated after the view and the target was still there
    kc_open = [x for x in kc if x["activated"] and not x["target_gone_first"]]
    r_this = [x for x in m["risky_ends"] if x["risk_this_round"] >= 50]
    r_next = [x for x in m["risky_ends"] if x["risk_next_round"] >= 50]
    s = {
        "win": (1 if th.get("result") == "win" else 0) if th.get("result") else None,
        "final_margin": th.get("final_margin"),
        "mean_lead": th.get("mean_lead"),
        "share_rounds_ahead": th.get("share_rounds_ahead"),
        "rounds": th.get("rounds"),
        "ledger_reconciles": (1 if led.get("reconciles") else 0) if led.get("available") else None,
        "me_relic_claims": (t.get("me") or {}).get("relic_claim"),
        "me_husk_reclaims": (t.get("me") or {}).get("husk_reclaim"),
        "me_from_defeats": ((t.get("me") or {}).get("unit_defeat", 0) + (t.get("me") or {}).get("seeker_defeat", 0))
        if t
        else None,
        "me_carrier_lost": (t.get("me") or {}).get("carrier_lost"),
        "opp_relic_claims": (t.get("opp") or {}).get("relic_claim"),
        "opp_husk_reclaims": (t.get("opp") or {}).get("husk_reclaim"),
        "opp_from_defeats": ((t.get("opp") or {}).get("unit_defeat", 0) + (t.get("opp") or {}).get("seeker_defeat", 0))
        if t
        else None,
        "opp_carrier_lost": (t.get("opp") or {}).get("carrier_lost"),
        "own_losses": len(ls),
        "own_losses_per_round": _rate(len(ls), rounds),
        "own_carriers_lost": sum(1 for x in ls if x["carrier"]),
        "own_seeker_defeats": sum(1 for x in ls if x["seeker"]),
        "mastery_given_by_losses": sum((x["worth"] or 0) + (10 if x["carrier"] else 0) for x in ls),
        "losses_flagged_50_this_round": sum(1 for x in ls if (x["risk_where_left_this_round"] or 0) >= 50),
        "losses_flagged_50_this_or_next": sum(1 for x in ls if (x["risk_where_left_this_or_next"] or 0) >= 50),
        "losses_to_no_roll": sum(1 for x in ls if x["killed_by"] in ("spell (no roll)", "effect (no roll)")),
        "kill80_shown": len(kc_open),
        "kill80_taken_share": _rate(sum(x["taken"] for x in kc_open), len(kc_open)),
        "kill80_killed_share_of_taken": _rate(
            sum(bool(x["killed"]) for x in kc_open if x["taken"]), sum(x["taken"] for x in kc_open)
        ),
        "claim_reachable": len(cc_known),
        "claim_reachable_claimed_share": _rate(sum(bool(x["claimed_by_me"]) for x in cc_known), len(cc_known)),
        "spirit_master_shown": len(sm) if sm is not None else None,
        "spirit_master_taken_share": _rate(sum(x["taken"] for x in sm), len(sm)) if sm is not None else None,
        "risky_ends_50_this_round": len(r_this),
        "risky_ends_50_this_round_per_round": _rate(len(r_this), rounds),
        "risky_ends_50_this_round_died_this_round_share": _rate(sum(x["died_this_round"] for x in r_this), len(r_this)),
        "risky_ends_50_next_round": len(r_next),
        "risky_ends_50_this_or_next": len(m["risky_ends"]),
        "risky_ends_50_this_or_next_per_round": _rate(len(m["risky_ends"]), rounds),
        "risky_ends_50_this_or_next_died_share": _rate(sum(x["died"] for x in m["risky_ends"]), len(m["risky_ends"])),
        "seeker_low_exposed": len(m["seeker_low_exposed"]),
        "overrides_50": len(m["overrides"]),
        "overrides_then_died": sum(1 for x in m["overrides"] if x["died"]),
        "ap_left_with_attack": len(m["ap_left_with_attack"]),
        "ap_left_est_cost": round(sum(x["est_cost"] or 0 for x in m["ap_left_with_attack"]), 2),
        "unspent_echo_rounds": len(m["unspent_echo_rounds"]),
        "echo_at_end": m["echo_at_end"],
        "last_round_carrier_lost": len(m["last_round_husks"] or []),
        "spells_me_per_round": _rate(rs["spells"]["me"], rounds),
        "spells_opp_per_round": _rate(rs["spells"]["opp"], rounds),
        "echo_spent_me_per_round": _rate(rs["echo_spent"]["me"], rounds),
        "echo_spent_opp_per_round": _rate(rs["echo_spent"]["opp"], rounds),
        "bid_cards_me": rs["bid_cards"]["me"],
        "bid_cards_opp": rs["bid_cards"]["opp"],
        "soul_sacrifice_health": rs["soul_sacrifice_health"],
    }
    # setup (scored apart from play) and the plan's use: the numeric ones (a yes / no as 1 / 0)
    su, pl = m.get("setup") or {}, m.get("play") or {}
    for k in SETUP_SCALARS:
        v = su.get(k)
        s[k] = int(v) if isinstance(v, bool) else v
    for k in PLAY_SCALARS:
        s[k] = pl.get(k)
    # S302 (M15): the connector's measures, per seat-game (None: not in this record)
    c = m.get("connector") or {}
    s["calls"] = c.get("calls")
    s["deciding_s"] = c.get("deciding_s")
    s["reshows"] = c.get("reshows")
    s["reminders"] = c.get("reminders")
    s["plan_fields_dropped"] = c.get("plan_fields_dropped")
    s["notes_shown_n"] = len(c["notes_shown"]) if c.get("notes_shown") is not None else None
    s["notes_at_n"] = len(c["notes_at"]) if c.get("notes_at") is not None else None
    s["threats_said"] = int(c["threats_said"]) if c.get("threats_said") is not None else None
    s["rule_stops"] = c.get("rule_stops")
    # the counts per round (a raw count grows with the game's length)
    for k in PER_ROUND:
        v = s.get(k)
        s[k + "_per_round"] = _rate(v, rounds) if isinstance(v, int | float) and not isinstance(v, bool) else None
    return s


# the counts that get a per-round version (own_losses, risky ends, spells and echo have theirs above)
PER_ROUND = (
    "mastery_given_by_losses",
    "own_carriers_lost",
    "me_relic_claims",
    "me_husk_reclaims",
    "me_from_defeats",
    "opp_relic_claims",
    "opp_husk_reclaims",
    "opp_from_defeats",
    "seeker_low_exposed",
    "overrides_50",
    "ap_left_with_attack",
    "unspent_echo_rounds",
)


SETUP_SCALARS = (
    "setup_bid_cost",
    "setup_bid_cost_opp",
    "setup_bid_won",
    "corner_value",
    "r1_claims_me",
    "r1_claims_opp",
    "lead_after_r1",
    "bid_over_plan_cap",
    "setup_bid_nudges",
    "setup_bid_overrides",
)
PLAY_SCALARS = (
    "mean_lead_r2_on",
    "plan_versions",
    "amends",
    "keeps_explicit",
    "keeps_implicit",
    "keeps_limit",
    "checks_shown",
    "nudges",
    "rule_again",
    "overrides",
    "override_rate",
    "overrides_then_lost",
)


# --- aggregation --------------------------------------------------------------------------------------------------


def _mean_sd(xs: list) -> tuple:
    xs = [x for x in xs if x is not None]
    if not xs:
        return None, None, 0
    return statistics.mean(xs), (statistics.stdev(xs) if len(xs) > 1 else 0.0), len(xs)


def plan_group(g: dict) -> str:
    """`--by plan`: the seat's arm (S302: "plan", "notes", "plan_only" or "control", as recorded; a notes seat is never
    filed under control); an older record without an arm: "plan" (the seat had the game plan) or "control";
    "unrecorded" (no per-seat record)."""
    arm = g.get("arm")
    if arm:
        return str(arm)
    gp = g.get("game_plan")
    return "unrecorded" if gp is None else ("plan" if gp else "control")


def by_set(games: list, key=None) -> dict:
    sets: dict = collections.defaultdict(list)
    for g in games:
        sets[key(g) if key else g["set"]].append(g)
    out = {}
    for s, gs in sorted(sets.items()):
        keys = list(gs[0]["scalars"])
        out[s] = {}
        for k in keys:
            mean, sd, n = _mean_sd([g["scalars"].get(k) for g in gs])
            out[s][k] = {"mean": mean, "sd": sd, "n": n}
    return out


def paired(games: list, base: str, hint: str) -> dict:
    """Hints minus baseline, per seed, for each scalar: the mean difference and its standard error."""
    b = {g["seed"]: g for g in games if g["set"] == base}
    h = {g["seed"]: g for g in games if g["set"] == hint}
    seeds = sorted(set(b) & set(h))
    out = {}
    if not seeds:
        return out
    for k in b[seeds[0]]["scalars"]:
        d = [
            h[s]["scalars"][k] - b[s]["scalars"][k]
            for s in seeds
            if h[s]["scalars"].get(k) is not None and b[s]["scalars"].get(k) is not None
        ]
        if len(d) > 1:
            sd = statistics.stdev(d)
            out[k] = {"diff": statistics.mean(d), "se": sd / math.sqrt(len(d)), "sd_diff": sd, "n": len(d)}
    return out


# metrics whose summary line needs a scale for "a moderate change": a signed mastery figure (points), else a
# relative change of the baseline mean
POINT_METRICS = {"final_margin": 10, "mean_lead": 5}


def summary_md(games: list) -> str:
    agg = by_set(games)
    pairs = [("b3p", "h3p", "Polinore"), ("b3a", "h3a", "Auric")]
    pd = {f"{h}-{b}": paired(games, b, h) for b, h, _ in pairs}
    keys = list(games[0]["scalars"])
    lines = [
        "# Griza run 3: metrics mined from the records",
        "",
        f"{len(games)} games. Generated by `scripts/agent_bridge/mine_games.py` (definitions and blind spots: "
        "docs/dev/game_metrics.md). Mean (SD between games) per set; paired difference by seed, hints minus "
        "baseline, with its standard error (SE).",
        "",
        "Watchable: the smallest paired difference ten seeds detect at 80% power (2.8 x SE, two-sided 5%) is at most "
        "a moderate change: 30% of the baseline mean for counts and shares, 5 points for the mean lead, 10 for the "
        "final margin. From two matchups, a metric must pass in both. A miss means ten games per arm cannot show a "
        "moderate change in it: too noisy to watch at this size.",
        "",
        "| Metric | b3p | h3p | h3p-b3p (SE) | b3a | h3a | h3a-b3a (SE) | Watchable |",
        "|---|---|---|---|---|---|---|---|",
    ]

    def cell(s, k):
        x = agg.get(s, {}).get(k) or {}
        if x.get("mean") is None:
            return "n/a"
        return f"{x['mean']:.2f} ({x['sd']:.2f})"

    verdict = {}
    for k in keys:
        if k == "ledger_reconciles":  # a check of the tool, not a metric of play
            continue
        ok = []
        diffs = []
        for b, h, _ in pairs:
            p = pd[f"{h}-{b}"].get(k)
            base = (agg.get(b, {}).get(k) or {}).get("mean")
            if not p or base is None:
                diffs.append("n/a")
                ok.append(False)
                continue
            diffs.append(f"{p['diff']:+.2f} ({p['se']:.2f})")
            mdd = 2.8 * p["se"]
            scale = POINT_METRICS.get(k, 0.3 * abs(base))
            ok.append(bool(scale) and mdd <= scale)
        verdict[k] = all(ok)
        lines.append(
            f"| {k} | {cell('b3p', k)} | {cell('h3p', k)} | {diffs[0]} | {cell('b3a', k)} | {cell('h3a', k)} | "
            f"{diffs[1]} | {'yes' if verdict[k] else 'no'} |"
        )
    # pooled occasions: every row of the per-situation lists, per set
    sets = ["b3p", "h3p", "b3a", "h3a"]
    pool = {s: collections.Counter() for s in sets}
    kills = {s: collections.Counter() for s in sets}
    for gm in games:
        s = gm["set"]
        if s not in pool:
            continue
        c = pool[s]
        for x in gm["kill_chances"]:
            if x["activated"] and not x["target_gone_first"]:
                c["kill >= 80% shown, open"] += 1
                c["... taken"] += x["taken"]
                c["... taken and killed"] += bool(x["killed"])
        for x in gm["claim_chances"]:
            if x["claimed_by_me"] is not None:
                c["claim reachable"] += 1
                c["... claimed that End Phase"] += bool(x["claimed_by_me"])
        for x in gm["spirit_master"] or []:
            c["Spirit Master shown"] += 1
            c["... used in that activation"] += x["taken"]
        for x in gm["risky_ends"]:
            if x["risk_this_round"] >= 50:
                c["ended an activation at kill risk >= 50% this round"] += 1
                c["... died this round"] += x["died_this_round"]
            c["ended an activation at kill risk >= 50% this round or next (either half)"] += 1
            c["... died before its next activation"] += x["died"]
        for x in gm["seeker_low_exposed"]:
            c["Seeker <= half health ended in reach"] += 1
            c["... Seeker died before its next activation"] += x["died"]
        for x in gm["overrides"]:
            c["warning (>= 50% / LETHAL) overridden with '!'"] += 1
            c["... the unit died"] += bool(x["died"])
        c["ended with an attack on the menu"] += len(gm["ap_left_with_attack"])
        for x in gm["losses"] or []:
            if not not_defeated(x):
                kills[s][x["killed_by"]] += 1
    rows = list(dict.fromkeys(k for s in sets for k in pool[s]))
    lines += ["", "Pooled occasions (each a row in the JSON; counts over the ten games of a set):", ""]
    lines += ["| Occasion | " + " | ".join(sets) + " |", "|---" * (len(sets) + 1) + "|"]
    for r in rows:
        lines.append(f"| {r} | " + " | ".join(str(pool[s].get(r, 0)) for s in sets) + " |")
    krows = list(dict.fromkeys(k for s in sets for k in kills[s]))
    lines += ["", "Own units defeated, by what dealt the last damage:", ""]
    lines += ["| Killed by | " + " | ".join(sets) + " |", "|---" * (len(sets) + 1) + "|"]
    for r in krows:
        lines.append(f"| {r} | " + " | ".join(str(kills[s].get(r, 0)) for s in sets) + " |")
    lines += ["", "Reconciliation (the ledger's named causes sum to the final score, both sides):", ""]
    bad = [g["game"] for g in games if not g["ledger"].get("reconciles")]
    lines.append(
        f"- {len(games) - len(bad)} of {len(games)} games reconcile" + (f"; not: {', '.join(bad)}" if bad else ".")
    )
    for g in games:
        if not g["ledger"].get("reconciles"):
            lines.append(f"  - {g['game']}: {json.dumps(g['ledger'].get('check'))}")
    return "\n".join(lines) + "\n", verdict


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("folders", nargs="+")
    ap.add_argument("--json", default=None)
    ap.add_argument("--by", default=None, choices=["set", "plan"], help="plan: the seats with the game plan vs without")
    ap.add_argument(
        "--seat",
        default=None,
        choices=SEATS,
        help="a two-agent game's folder: mine this seat only (default: each seat of it, one game each)",
    )
    ap.add_argument("--summary", default=None)
    ap.add_argument("--pack", default=None, help="write the one record given as a packed fixture (.json.xz)")
    a = ap.parse_args(argv)
    try:
        if a.pack:
            pack(load(a.folders[0], a.seat), Path(a.pack))
            return 0
        recs = []
        missing = 0
        for f in a.folders:
            # S320 (triage8 L-P18): a shell that does not expand a pattern ('games/1*' in PowerShell) passes it as
            # it is: expanded here; a pattern or path that names no game is said and skipped, never mined empty
            paths = [f]
            if any(ch in f for ch in "*?[") and not Path(f).exists():
                pf = Path(f)
                paths = sorted(str(x) for x in pf.parent.glob(pf.name)) if pf.parent.is_dir() else []
            if not paths or not all(Path(x).exists() for x in paths):
                print(f"error: no game folder or record matches {f!r} (skipped)", file=sys.stderr)
                missing += 1
                continue
            for x in paths:
                recs += records(x, a.seat)
    except ValueError as e:
        print(f"error: {e}", file=sys.stderr)
        return 2
    games = cross_fill([mine(r) for r in recs])
    for g in games:
        s = g["scalars"]
        rec = "reconciles" if g["ledger"].get("reconciles") else f"DOES NOT RECONCILE {g['ledger'].get('check')}"
        print(
            f"{g['game']:14} {g['through'].get('result')} {g['through'].get('final_me')}-{g['through'].get('final_opp')}"
            f" R{s['rounds']} lead {s['mean_lead']} | ledger {rec} | losses {s['own_losses']}"
        )
    out: dict = {"games": games}
    if a.by in ("set", "plan"):
        name = "by_set" if a.by == "set" else "by_plan"
        out[name] = by_set(games, plan_group if a.by == "plan" else None)
        for st, row in out[name].items():
            print(st, {k: (round(v["mean"], 2) if v["mean"] is not None else None) for k, v in row.items()})
    if a.summary:
        md, verdict = summary_md(games)
        out["watchable"] = verdict
        Path(a.summary).write_text(md, encoding="utf-8")
    if a.json:
        Path(a.json).write_text(json.dumps(out, indent=1, default=str), encoding="utf-8")
    return 2 if missing else 0


if __name__ == "__main__":
    raise SystemExit(main())
