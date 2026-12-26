"""S298 (2026-12-25): the mined notes store at plan time, the enemy threat list and the game report.

The owner's rule: the plan and the notes exist to make the agent play better; nothing here stops, delays or refuses a
game action, and nothing floods the context: only what the model would miss and what matters.

- The notes file (`serve --notes-file PATH`, AGENT_BRIDGE_NOTES_FILE; default none: nothing is shown) is a store
  written by `mine_lessons.py` (offline, from both seats' records). It is read ONCE per process (`snapshot`): every
  game of a connector sees the same frozen notes. core.py shows the pick (`mine_lessons.select`: own Seeker, enemy
  Seeker, both decks' effect tags, the live condition tags this module can establish) at the seat's first decision, at
  most LIMIT notes / MAX_CHARS characters; `lessons more [word]` lists the others.
- A note's `when` tag (WHEN_TEXT) is shown only while live_tags finds it true; an unknown tag is never true.
- A note's `at` key ("bid", "claim", "deploy") is a decision-time fact: shown once at that decision, never in the pick.
- S318 (fix round 7): a note's `when` object {"decision": [kinds], "rounds": [lo, hi], "cond": [tags]} times it: shown
  at a decision of a listed kind (decision_kind) in those rounds while every cond tag holds, never in the plan-time
  pick; at most PER_DECISION such notes at a decision, PER_ROUND in a round, each note at most PER_GAME times a game
  (not twice in one round).
- threat_list: the enemy's starting list read by code (threats.py's classes and amounts, the card stats, the effect
  tags): what reaches the seat's Seeker and carriers from range or with no roll, removal, fast units, spell cancels and
  taxes, mill; shown once when the game plan is due (the first R1 deploy decision).
- write_report: the live `lessons write` is a game report: kept in the game folder and appended to REPORTS_FILE beside
  the notes file; never shown to a playing agent.
"""

from __future__ import annotations

import contextlib
import hashlib
import json
import math
import os
import re
import threading
import time
from pathlib import Path

import mine_lessons as ML

ENV = "AGENT_BRIDGE_NOTES_FILE"
REPORTS_FILE = "game_reports.jsonl"  # beside the notes file: one JSON row per report
GAME_REPORT_FILE = "game_reports.txt"  # in the game folder: every report of the game's seats, in order
LIMIT = 5
MAX_CHARS = 800
THREATS_MAX = 600
HEAD = "LESSONS (measured over earlier games of both seats; facts to weigh, not orders; `lessons more` lists others):"
MORE_HEAD = "LESSONS MORE (other notes; facts to weigh, not orders):"
AT_LABEL = {"bid": "the setup bid", "claim": "a relic claim", "deploy": "round-1 deployment"}
# the live condition tags the connector can establish now, and the words a reply uses for each (S318: the board
# conditions a timed note's `when.cond` may name; live_tags computes each from the seat's view)
WHEN_TEXT = {
    "deck_clock_favours_me": "the deck clock says the enemy runs out first and you are not behind on mastery",
    "deck_end_near": "a deck runs short within 2 rounds",
    "enemy_carrier_in_reach": "an enemy relic carrier is attackable this round",
    "own_carrier_threatened": "a relic carrier of yours is attackable this round",
    "enemy_carrier": "an enemy relic carrier is on the table",
    "own_carrier": "a relic carrier of yours is on the table",
    "own_seeker_on_board": "your Seeker is on the table",
    "own_seeker_half_hp": "your Seeker is at half health or less",
    "enemy_seeker_on_board": "the enemy Seeker is on the table",
    "behind": "you are behind on mastery",
    "ahead": "you are ahead on mastery",
    # S321 (the per-Seeker hints merged into the notes): board conditions any deck can meet, from the seat's view
    "proxy_attack_in_reach": "an attack through another unit of yours is listed now or after one move",
    "own_wounded_engaged": "a wounded unit of yours is engaged with an enemy",
    "heal_payable": "a heal spell in your hand is payable now",
    "trade_payable": "a spell in your hand that defeats your own unit and an engaged enemy is payable now",
    "spell_payable": "a channel spell in your hand is payable now",
    "cancel_payable": "a spell in your hand that cancels a spell is payable now",
    "enemy_carrier_engaged": "an enemy relic carrier is engaged with a non-Seeker unit of yours",
    "active_carrier_threatened": "the unit acting is a relic carrier of yours the enemy can attack this round",
    "own_carrier_wailing": "a relic carrier of yours is in its Last Wail",
    "own_spirit_engaged": "a Spirit of yours is engaged with an enemy",
    "own_unit_half_hp": "a unit of yours is at half health or less",
    "own_unit_kill_risk_80": "a unit of yours shows 80% or more kill risk this round",
    "own_seeker_carrier": "your Seeker carries a relic",
    "enemy_seeker_carrier": "the enemy Seeker carries a relic",
    "husk_claimable": "a unit of yours can claim a husk this round",
    "enemy_discard_reuse": "the enemy can play cards again from its discard",
    # S323 (the measured lessons of step 9): claim reach by unit kind, a melee unit offered a charge
    "claim_reach_melee_and_ranged": "a melee and a ranged unit of yours can both reach an unclaimed husk",
    "active_melee_carrier_charge_6in": "the unit acting is a melee relic carrier offered a charge from 6 in or more",
    "active_melee_seeker_charge": "the unit acting is your melee Seeker, not engaged, offered a charge",
}
CHARGE_FAR = 6.0  # S323: the distance (inches, the unit to the charge's landing) of a "moved 6+ in to attack"
# S321: the conditions with an argument, "<kind>:<arg>" (a card, a skill, a number, an effect class): the words for
# each (the argument goes in at {}). `prompt_card` needs the decision and `enemy_left` / `enemy_discard` the enemy's
# piles, which core.py passes to live_tags only when it has them (never true otherwise).
PARAM_COND = {
    "in_hand": "you hold {} in hand",
    "payable": "{} in your hand is payable now",
    "own_unit": "your {} is on the table",
    "enemy_unit": "the enemy's {} is on the table",
    "own_att": "a unit of yours bears {}",
    "enemy_att": "an enemy unit bears {}",
    "own_skill": "a unit or the Legacy of yours has {}",
    "enemy_skill": "an enemy unit or Legacy has {}",
    "own_carrier_hp_le": "a relic carrier of yours is at {} health or less",
    "enemy_carrier_hp_le": "an enemy relic carrier is at {} health or less",
    "prompt_card": "this decision is about {}",
    "enemy_left": "the enemy still has a card of class {} to come",
    "enemy_discard": "{} is in the enemy's discard",
}
NUMBER_COND = ("own_carrier_hp_le", "enemy_carrier_hp_le")
HP_TOP = 30  # the thresholds a `*_hp_le:N` tag is made for (no unit has more health)


def cond_known(tag) -> bool:
    """S321: is `tag` a condition live_tags can establish: a WHEN_TEXT tag, or "<kind>:<arg>" of PARAM_COND (a whole
    number for NUMBER_COND, an effect tag of mine_lessons.EFFECT_TAGS for `enemy_left`, else any non-empty text)."""
    t = str(tag)
    if t in WHEN_TEXT:
        return True
    kind, sep, arg = t.partition(":")
    if not sep or kind not in PARAM_COND or not arg.strip():
        return False
    if kind in NUMBER_COND:
        return arg.isdigit() and 1 <= int(arg) <= HP_TOP
    if kind == "enemy_left":
        return arg in ML.EFFECT_TAGS
    return True


class _KnownCond:
    """`x in KNOWN_COND` is cond_known(x): what `mine_lessons.py check` validates a `when.cond` against."""

    def __contains__(self, tag) -> bool:
        return cond_known(tag)


KNOWN_COND = _KnownCond()


def cond_text(tag) -> str:
    """S321: the words for one condition tag (a parametrised one with its argument)."""
    t = str(tag)
    if t in WHEN_TEXT:
        return WHEN_TEXT[t]
    kind, _, arg = t.partition(":")
    return PARAM_COND[kind].format(arg) if kind in PARAM_COND else t


# S318 (fix round 7): the decision kinds of mine_lessons.DECISION_KINDS by prompt type (decision_kind); the words a
# timed note's line uses for each; at most PER_DECISION timed notes at one decision, PER_ROUND in one round, and one
# note at most PER_GAME times a game (never twice in one round)
KIND_OF_TYPE = {
    "setup_bid": "setup_bid",
    "setup_bid_choice": "setup_bid",
    "mulligan": "mulligan",
    "deploy_order": "deploy",
    "deploy_select": "deploy",
    "deploy_place": "deploy",
    "deploy_equip_select": "deploy",
    "deployment_zone_choice": "deploy",
    "initiative_bid_challenger": "initiative",
    "initiative_bid_holder": "initiative",
    "action_first_activator": "initiative",
    "action_select_unit": "activation",
    "action_choose_action": "activation",
    "proactive_swift_window": "swift",
    "swift_reaction": "swift",
    "relic_claim": "relic_claim",
    "end_phase_claim_order": "end_phase",
    # S321: the hints' prompts (husk_lands at a Last Wail, self_damage_reach at Somber Surrender's amount)
    "last_wail": "last_wail",
    "action_select_spell_slot_number": "spell_amount",
}
KIND_LABEL = {
    "setup_bid": "the setup bid",
    "terrain": "terrain placement",
    "husk_place": "husk placement",
    "mulligan": "the mulligan",
    "deploy": "deployment",
    "initiative": "the initiative",
    "activation": "this activation",
    "swift": "this swift window",
    "relic_claim": "a relic claim",
    "end_phase": "the end phase",
    "last_wail": "this Last Wail",
    "spell_amount": "this amount",
}
PER_DECISION = 2
PER_ROUND = 4
PER_GAME = 2

_lock = threading.Lock()
_snaps: dict = {}
_card_data: dict | None = None


def reset() -> None:
    """Forget the snapshots and the card data read (tests)."""
    global _card_data
    with _lock:
        _snaps.clear()
        _card_data = None


def notes_path() -> Path | None:
    p = os.environ.get(ENV)
    return Path(p) if p else None


NOTE_STATUS = ("live", "retired")
NOTE_KINDS = ("play", "connector")


def _list_of_str(v) -> bool:
    return isinstance(v, list) and all(isinstance(x, str) for x in v)


def validate_store(st) -> list:
    """S304: the store's shape, checked once when it is read (so `lessons`, `lessons more` and the pick never meet a
    malformed note): a JSON object with a `notes` list; each note an object with a unique string `id`, a string `text`,
    `keys` an object (own / enemy strings, effects / effects_all / pair string lists), `status` live or retired, `kind`
    play or connector, `evidence` an object, `at` one of mine_lessons.AT_KEYS, `when` / `tone` / `leans` strings, the
    games and card lists string lists. The problems found, in note order ([] when sound)."""
    if not isinstance(st, dict) or not isinstance(st.get("notes"), list):
        return ["not a notes store (a JSON object with a `notes` list)"]
    out, seen = [], set()
    for i, n in enumerate(st["notes"]):
        if not isinstance(n, dict):
            out.append(f"note {i}: not an object")
            continue
        nid = n.get("id")
        who = f"note {i} ({nid!r})" if isinstance(nid, str) else f"note {i}"
        if not isinstance(nid, str) or not nid:
            out.append(f"{who}: no string id")
        elif nid in seen:
            out.append(f"{who}: duplicate id {nid!r}")
        else:
            seen.add(nid)
        if not isinstance(n.get("text"), str):
            out.append(f"{who}: text is not a string")
        k = n.get("keys", {})
        if not isinstance(k, dict):
            out.append(f"{who}: keys is not an object")
        else:
            for f in ("own", "enemy"):
                if f in k and not isinstance(k[f], str):
                    out.append(f"{who}: keys.{f} is not a string")
            for f in ("effects", "effects_all", "pair"):
                if k.get(f) is not None and not _list_of_str(k[f]):
                    out.append(f"{who}: keys.{f} is not a list of strings")
        if n.get("status") not in NOTE_STATUS:
            out.append(f"{who}: status {n.get('status')!r} (one of {', '.join(NOTE_STATUS)})")
        if n.get("kind", "play") not in NOTE_KINDS:
            out.append(f"{who}: kind {n.get('kind')!r} (one of {', '.join(NOTE_KINDS)})")
        if n.get("evidence") is not None and not isinstance(n["evidence"], dict):
            out.append(f"{who}: evidence is not an object")
        if n.get("at") is not None and n["at"] not in ML.AT_KEYS:
            out.append(f"{who}: at {n['at']!r} (one of {', '.join(ML.AT_KEYS)})")
        for f in ("tone", "leans", "candidate", "effect_of", "scope", "side"):
            if n.get(f) is not None and not isinstance(n[f], str):
                out.append(f"{who}: {f} is not a string")
        # S318: `when` a cond tag (the older string) or an object (decision kinds, rounds, cond tags); `favours` an
        # object with one regex (the shape only: an unknown tag is never true, `mine_lessons.py check` names it)
        out += [f"{who}: {p}" for p in ML.when_problems(n.get("when"))]
        out += [f"{who}: {p}" for p in ML.favours_problems(n.get("favours"))]
        if n.get("origin") is not None and n["origin"] not in ML.ORIGINS:
            out.append(f"{who}: origin {n['origin']!r} (one of {', '.join(ML.ORIGINS)})")  # S321
        if isinstance(n.get("side"), str) and n["side"] not in ML.SIDES:
            out.append(f"{who}: side {n['side']!r} (one of {', '.join(ML.SIDES)})")  # S307
        for f in ("for_games", "against_games", "needs_own", "needs_enemy"):
            if n.get(f) is not None and not _list_of_str(n[f]):
                out.append(f"{who}: {f} is not a list of strings")
    return out


def _live_count(st: dict) -> int:
    """Live play notes with evidence: the ones a pick can show (cli.notes_store_facts counts the same)."""
    return sum(
        1
        for n in st.get("notes") or []
        if n.get("status") == "live" and n.get("kind", "play") == "play" and (n.get("evidence") or ML.written(n))
    )


def snapshot(path=None) -> dict | None:
    """The notes file as read the first time this process asked for it: {"path", "sha" (16 hex; None when the store
    is not used), "sha256" (the file's whole SHA-256, when it could be read), "store", "n" (notes), "live" (live play
    notes with evidence)}; with "error" (a sentence) and an empty
    store when it cannot be read or its shape is not sound (validate_store: then nothing of it is shown); None when no
    file is set. Never read again: a frozen snapshot."""
    p = Path(path) if path else notes_path()
    if p is None:
        return None
    key = str(p.resolve()) if p.exists() else str(p)
    with _lock:
        if key in _snaps:
            return _snaps[key]
        sha256 = None
        try:
            raw = p.read_bytes()
            sha256 = hashlib.sha256(raw).hexdigest()
            st = json.loads(raw.decode("utf-8-sig"))
        except (OSError, ValueError) as e:
            err = f"cannot be read ({type(e).__name__}: {e})"
            snap = {"path": str(p), "sha": None, "sha256": sha256, "store": {"notes": []}, "n": 0, "live": 0}
            if sha256:
                err = f"is not JSON ({type(e).__name__}: {e})"
            snap["error"] = err
            _snaps[key] = snap
            return snap
        problems = validate_store(st)
        # "sha" stays None for a store that is not used (as before S304: a start-up check comparing it sees a change)
        snap = {"path": str(p), "sha": None if problems else sha256[:16], "sha256": sha256}
        if problems:
            more = f" (+{len(problems) - 3} more)" if len(problems) > 3 else ""
            snap.update(
                {"store": {"notes": []}, "n": 0, "live": 0, "error": "malformed: " + "; ".join(problems[:3]) + more}
            )
        else:
            snap.update({"store": st, "n": len(st["notes"]), "live": _live_count(st)})
        _snaps[key] = snap
        return snap


def snapshot_problem(snap: dict | None) -> str | None:
    """S304: why a set notes file must not be used for games (the start-up code stops on it), or None: no file set,
    or a sound store with at least one live play note."""
    if not snap:
        return None
    if snap.get("error"):
        return f"notes file {snap.get('path')} {snap['error']}"
    if not snap.get("live"):
        return f"notes file {snap.get('path')}: 0 live notes (sha256 {snap.get('sha256')})"
    return None


def startup_line(snap: dict | None) -> str:
    """S304: the line the start-up code prints for the notes file read: its path, SHA-256 and live-note count, or the
    problem."""
    if not snap:
        return "notes file: none set (no notes are shown)"
    return snapshot_problem(snap) or (
        f"notes file {snap.get('path')}: sha256 {snap.get('sha256')}, {snap.get('live')} live notes of {snap.get('n')}"
    )


def _data() -> dict:
    global _card_data
    if _card_data is None:
        _card_data = ML.load_card_data()
    return _card_data


# ---------------------------------------------------------------------------------------------- live conditions
def live_tags(view: dict | None, decision: dict | None = None, piles: dict | None = None) -> set:
    """The `when` tags true now, from the seat's view (figures the connector already computes):
    - deck_clock_favours_me: the deck clock (the view's `clock`, as game_plan.snapshot reads it) says the enemy runs
      short of cards first, AND the seat's mastery lead is 0 or more. Unknown clock or lead: not true.
    S321: the board conditions of board_tags (the hints' triggers, any deck); `decision` (the prompt) and `piles`
    ({"enemy_left": {card: copies}, "enemy_discard": [card, ...]}, the `deck enemy` answer) when the caller has them.
    Evaluated at every decision against the view of that decision: a note follows the board."""
    import game_plan as G  # noqa: PLC0415

    out: set = set()
    if not isinstance(view, dict):
        return out
    with contextlib.suppress(Exception):  # a malformed view row never breaks the notes: those tags are not true
        out |= board_tags(view, decision, piles)
    s = G.snapshot(view)
    lead = s.get("lead")
    if G._clock_verdict(s.get("deck_short")) == "the enemy" and isinstance(lead, int | float) and lead >= 0:
        out.add("deck_clock_favours_me")
    # S318: the board conditions (WHEN_TEXT), each from figures the view already carries
    if isinstance(lead, int | float):
        if lead < 0:
            out.add("behind")
        elif lead > 0:
            out.add("ahead")
    ds, rnd = s.get("deck_short") or {}, s.get("round")
    shorts = [x for x in (ds.get("me"), ds.get("opp")) if isinstance(x, int)] if isinstance(ds, dict) else []
    if shorts and isinstance(rnd, int) and min(shorts) - rnd <= 2:
        out.add("deck_end_near")
    rc = view.get("race") if isinstance(view.get("race"), dict) else {}
    for side, tag in (("me", "enemy_carrier_in_reach"), ("opp", "own_carrier_threatened")):
        side_rc = rc.get(side) if isinstance(rc.get(side), dict) else {}
        for c in side_rc.get("carriers") or []:
            if isinstance(c, dict) and isinstance(c.get("by"), list) and c["by"]:
                out.add(tag)
    for u in view.get("units") or []:
        if not isinstance(u, dict) or not u.get("id"):
            continue
        mine = bool(u.get("mine")) or str(u["id"]).startswith("M")
        if u.get("carrier"):
            out.add("own_carrier" if mine else "enemy_carrier")
        if u.get("seeker"):
            out.add("own_seeker_on_board" if mine else "enemy_seeker_on_board")
            hp, mx = u.get("hp"), u.get("max_hp")
            if mine and isinstance(hp, int | float) and isinstance(mx, int | float) and mx > 0 and 2 * hp <= mx:
                out.add("own_seeker_half_hp")
    return out


_HEAL_RX = re.compile(r"\brecovers?\b[^.]*\bhealth\b")
_TRADE_RX = re.compile(r"^Defeat a non-Seeker ally you own and an enemy")
_SKILL_LEVEL = re.compile(r"\s+\d+$")
_KILL_RX = re.compile(r"together kill (\d+)%")


def _card_text(name: str) -> str:
    return str((_data()["cards"].get(str(name)) or {}).get("ability_text") or "")


def _skill_names(u: dict) -> list:
    s = u.get("skills")
    xs = s.split(",") if isinstance(s, str) else [x.get("name") if isinstance(x, dict) else x for x in s or []]
    return [_SKILL_LEVEL.sub("", str(x).strip()) for x in xs if x and str(x).strip()]


def _num_ok(x) -> bool:
    return isinstance(x, int | float) and not isinstance(x, bool)


def board_tags(view: dict, decision: dict | None = None, piles: dict | None = None) -> set:
    """S321: the board conditions (WHEN_TEXT's S321 tags and PARAM_COND's) of one view, for any deck: read from the
    view's own rows (me.hand / echo / legacy / best_shots / gains / spirit_master, units, race carriers, husks,
    opp.discard_reuse), the card texts (data/card_database.json) and, when given, the decision and the enemy's piles."""
    out: set = set()
    me = view.get("me") if isinstance(view.get("me"), dict) else {}
    opp = view.get("opp") if isinstance(view.get("opp"), dict) else {}
    echo = me.get("echo") if _num_ok(me.get("echo")) else 0
    units = [u for u in view.get("units") or [] if isinstance(u, dict) and u.get("id")]
    rows = {str(u["id"]): u for u in units}

    def mine(u):
        return bool(u.get("mine")) or str(u["id"]).startswith("M")

    own = [u for u in units if mine(u)]
    theirs = [u for u in units if not mine(u)]
    # the hand: cards held, payable ones, and the classes the hints read (a heal, the ally-for-enemy trade, a cancel)
    for c in me.get("hand") or []:
        if not isinstance(c, dict) or not c.get("card"):
            continue
        name, cost, ty = str(c["card"]), c.get("cost"), str(c.get("type") or "")
        out.add(f"in_hand:{name}")
        if not (_num_ok(cost) and cost <= echo):
            continue
        out.add(f"payable:{name}")
        text = _card_text(name) or str(c.get("text") or "")
        if ty in ("channel", "swift") and _HEAL_RX.search(text) and "An opponent chooses" not in text:
            out.add("heal_payable")
        if ty == "channel":
            out.add("spell_payable")
            if _TRADE_RX.match(text):
                out.add("trade_payable")
        if ty in ("channel", "swift") and re.search(ML.EFFECT_TAGS["spell_cancel"][1], text.lower()):
            out.add("cancel_payable")
    # skills: the Legacy's (own / enemy) and every unit's on the table
    for side, src in (("own", me), ("enemy", opp)):
        for x in (src.get("legacy") or {}).get("skills") or [] if isinstance(src.get("legacy"), dict) else []:
            nm = x.get("name") if isinstance(x, dict) else x
            if nm:
                out.add(f"{side}_skill:{nm}")
    for side, us in (("own", own), ("enemy", theirs)):
        for u in us:
            if (u.get("hp") or 0) <= 0:
                continue
            if u.get("card"):
                out.add(f"{side}_unit:{u['card']}")
            for s in _skill_names(u):
                out.add(f"{side}_skill:{s}")
            for a in u.get("att") or []:
                out.add(f"{side}_att:{a}")
            if u.get("carrier") and _num_ok(u.get("hp")):
                for k in range(max(1, int(math.ceil(u["hp"]))), HP_TOP + 1):
                    out.add(f"{side}_carrier_hp_le:{k}")
            if u.get("carrier") and u.get("seeker"):
                out.add(f"{side}_seeker_carrier")
    for u in own:
        hp, mx = u.get("hp"), u.get("max_hp")
        wounded = _num_ok(hp) and _num_ok(mx) and 0 < hp < mx
        if _num_ok(hp) and _num_ok(mx) and mx > 0 and hp > 0 and 2 * hp <= mx:
            out.add("own_unit_half_hp")
        if u.get("engaged") and wounded and not u.get("wail"):
            out.add("own_wounded_engaged")
        if u.get("engaged") and "Spirit" in (u.get("traits") or []):
            out.add("own_spirit_engaged")
        if u.get("wail") and u.get("carrier"):
            out.add("own_carrier_wailing")
        ex = u.get("exposure")
        m = _KILL_RX.search(str(ex.get("text") if isinstance(ex, dict) else ex or ""))
        if m and int(m.group(1)) >= 80:
            out.add("own_unit_kill_risk_80")
        if not u.get("seeker"):
            for e in u.get("engaged_with") or []:
                if (rows.get(str(e)) or {}).get("carrier") and not mine(rows.get(str(e)) or {"id": str(e)}):
                    out.add("enemy_carrier_engaged")
    # an attack through another own unit (Spirit Master): BEST SHOTS / GAINS rows with `through`, or one move away
    for g in list((me.get("best_shots") or {}).get("shots") or []) + list(me.get("gains") or []):
        if isinstance(g, dict) and g.get("skill") and g.get("through") and g.get("target") and not g.get("doomed"):
            out.add("proxy_attack_in_reach")
    for f in me.get("spirit_master") or []:
        if isinstance(f, dict) and (f.get("within") or f.get("one_move")):
            out.add("proxy_attack_in_reach")
    # the active own carrier the enemy can attack this round (race.opp carriers `by`)
    rc = view.get("race") if isinstance(view.get("race"), dict) else {}
    threatened = {
        str(c.get("target"))
        for c in (rc.get("opp") or {}).get("carriers") or []
        if isinstance(c, dict) and isinstance(c.get("by"), list) and c["by"]
    }
    if any(u.get("active") and str(u["id"]) in threatened for u in own):
        out.add("active_carrier_threatened")
    for h in view.get("husks") or []:
        if isinstance(h, dict) and not h.get("used") and (h.get("could_mine") or h.get("mine")):
            out.add("husk_claimable")
    if opp.get("discard_reuse"):
        out.add("enemy_discard_reuse")
    out |= _melee_tags(view, rows, decision)
    if isinstance(decision, dict):
        blob = json.dumps(
            {k: decision.get(k) for k in ("prompt", "about_text", "about", "options", "card")}, ensure_ascii=False
        )
        for name in _data()["cards"]:
            if len(name) >= 4 and name in blob:
                out.add(f"prompt_card:{name}")
    if isinstance(piles, dict):
        left = piles.get("enemy_left") or {}
        names = [k for k, v in left.items() if v] if isinstance(left, dict) else list(left)
        d = _data()
        for tag in ML.deck_effect_tags(names, d["cards"], d["skills"]):
            out.add(f"enemy_left:{tag}")
        for c in piles.get("enemy_discard") or []:
            out.add(f"enemy_discard:{c}")
    return out


def _melee_tags(view: dict, rows: dict, decision: dict | None) -> set:
    """S323: the three lessons' conditions. claim_reach_melee_and_ranged: an unused husk lists in claim reach (now,
    `mine`, or after moves, `could_mine`) an own unit with RNG 0 and one with RNG above 0. With the decision's acting
    unit (its `unit`, else the view's active own unit) not engaged, of RNG 0 and offered a charge:
    active_melee_seeker_charge for the Seeker; active_melee_carrier_charge_6in for a non-Seeker relic carrier whose
    charge lands CHARGE_FAR inches or more from where it stands (a Seeker carrier gets the Seeker tag only)."""
    out: set = set()

    def mine(u):
        return bool(u.get("mine")) or str(u.get("id")).startswith("M")

    for h in view.get("husks") or []:
        if not isinstance(h, dict) or h.get("used"):
            continue
        ids = [str(x) for k in ("mine", "could_mine") for x in (h.get(k) if isinstance(h.get(k), list) else [])]
        rngs = [rows[i].get("rng") for i in ids if i in rows and mine(rows[i]) and _num_ok(rows[i].get("rng"))]
        if any(r == 0 for r in rngs) and any(r > 0 for r in rngs):
            out.add("claim_reach_melee_and_ranged")
    d = decision if isinstance(decision, dict) else {}
    uid = str(d.get("unit") or "")
    u = rows.get(uid) if uid else next((x for x in rows.values() if x.get("active") and mine(x)), None)
    if not isinstance(u, dict) or not mine(u) or u.get("engaged") or u.get("rng") != 0:
        return out
    charges = [o for o in d.get("options") or [] if isinstance(o, dict) and o.get("kind") == "charge"]
    if not charges:
        return out
    if u.get("seeker"):
        out.add("active_melee_seeker_charge")
    elif u.get("carrier") and _num_ok(u.get("x")) and _num_ok(u.get("z")):
        for o in charges:
            far = _num_ok(o.get("x")) and _num_ok(o.get("z")) and math.hypot(o["x"] - u["x"], o["z"] - u["z"])
            if far and far >= CHARGE_FAR:
                out.add("active_melee_carrier_charge_6in")
                break
    return out


def decision_kind(ty) -> str | None:
    """S318: the decision kind (mine_lessons.DECISION_KINDS) of a prompt type, or None (a prompt no note is timed to:
    a target pick, a reaction prompt other than a swift window, ...). Setup placement: terrain or husk."""
    t = str(ty or "")
    if t.startswith("turn:placement:terrain"):
        return "terrain"
    if t.startswith("turn:placement:husk"):
        return "husk_place"
    return KIND_OF_TYPE.get(t)


def cond_of(n: dict) -> list:
    """S318: a note's cond tags (its `when`'s; the older string form is one)."""
    return list((ML.when_of(n) or {}).get("cond") or [])


def cond_key(n: dict) -> str | None:
    """S318: a plan-time note's condition as one key (its cond tags joined), None for a note with none or a timed note
    (that one is shown at its decision, not as a now-true line)."""
    if ML.timed(n):
        return None
    c = cond_of(n)
    return "+".join(c) if c else None


def cond_true(n: dict, live) -> bool:
    return all(t in set(live or ()) for t in cond_of(n))


def _cond_words(n: dict) -> str:
    return " and ".join(cond_text(t) for t in cond_of(n))


def effects_for(own: dict | None, enemy: dict | None, own_extra=(), enemy_extra=()) -> list:
    """Both decks' effect tags (mine_lessons.deck_effect_tags), "own:" / "enemy:" prefixed; a list not known gives only
    its Seeker's and Legacy's cards (`*_extra`). S300: then the cards themselves, "own_card:<name>" /
    "enemy_card:<name>" (sorted), so `select` shows a note that needs a card (`needs_own` / `needs_enemy`) only when
    that card is in this game's deck."""
    d = _data()
    out, cards = [], []
    for pre, deck, extra in (("own", own, own_extra), ("enemy", enemy, enemy_extra)):
        names = [k for k, v in (deck or {}).items() if v] + [x for x in extra if x]
        out += [f"{pre}:{t}" for t in ML.deck_effect_tags(names, d["cards"], d["skills"])]
        cards += [f"{pre}_card:{c}" for c in sorted(set(names))]
    return out + cards


# ---------------------------------------------------------------------------------------------- the pick
def _store(snap: dict | None, skip=()) -> dict:
    st = (snap or {}).get("store") or {}
    notes = [n for n in st.get("notes") or [] if n.get("id") not in set(skip)]
    return {
        "notes": notes,
        "pairs": st.get("pairs") or {},
        "pair_min": st.get("pair_min", ML.PAIR_MIN),
        "game_pairs": bool(st.get("game_pairs")),  # S304: the games notes' cells are in `pairs`
    }


def pick(
    snap, own, enemy, effects=(), live=(), at=None, skip=(), limit=LIMIT, offered=None, decision=None, rnd=None
) -> dict:
    """mine_lessons.select over the snapshot (its own pairs), plan-time (`at` None) or one decision's notes. The
    budget leaves one character a line for the reply's indent. S304: `offered` (the relic names a relic claim offers;
    None: not known): a note naming its `relic` is picked only when that relic is offered. S318: `decision` (a kind
    of decision_kind) and `rnd`: the notes timed to that decision in that round (`when`) and no others."""
    st = _store(snap, skip)
    if offered is not None:
        have = set(offered)
        st["notes"] = [n for n in st["notes"] if not n.get("relic") or n["relic"] in have]
    if limit <= 0:
        return {"picked": [], "chars": 0, "more": 0, "dropped": [], "untested": []}
    return ML.select(
        st, st, own, enemy, effects, live, limit=limit, max_chars=MAX_CHARS - limit, at=at, decision=decision, rnd=rnd
    )


def note_line(n: dict) -> str:
    """One note of the block; a weak one ends in ML.WEAK_MARK (S304: one word, so it does not read as measured)."""
    return "  - " + ML.shown_text(n)


def block_lines(picked: list) -> list:
    return [HEAD, *[note_line(n) for n in picked]] if picked else []


def withdrawn_line(n: dict) -> str:
    t = ML.render(n)
    t = t if len(t) <= 90 else t[:87].rsplit(" ", 1)[0] + "..."
    return f"LESSONS: no longer holds now ({_cond_words(n)} is no longer true): {t}"


def now_true_line(n: dict) -> str:
    return f"LESSONS (now {_cond_words(n)}): {ML.render(n)}"


def at_line(n: dict) -> str:
    return f"LESSONS (at {AT_LABEL.get(n.get('at'), n.get('at'))}): {ML.shown_text(n)}"


def timed_line(n: dict, kind: str) -> str:
    """S318: one timed note at its decision (a measured fact, not an order). S321: a written note is a card or rule
    fact."""
    what = "a card or rule fact" if ML.written(n) else "a measured fact"
    return f"LESSONS (at {KIND_LABEL.get(kind, kind)}; {what}, not an order): {ML.shown_text(n)}"


def _mark(n: dict) -> str:
    if n.get("source") == "old":
        return " [an older note, not measured]"
    if ML.is_weak(n):  # S307: a supported note (4+ supporting games, 2:1) is not marked weak
        return " [weak evidence]"
    return ""


def more_text(snap, own, enemy, effects=(), live=(), word: str | None = None, shown=()) -> str:
    """`lessons more [word]`: the live play notes not shown yet: without a word those matching this game (keys and
    `when`), with a word every note whose text, id or keys hold it (its `when` still true); strong first, then by the
    evidence; at most LIMIT notes / MAX_CHARS characters, the rest counted."""
    if not snap:
        return "lessons more: no notes file is set for this game (no notes)"
    eff, live = ML._effects_set(effects), set(live or ())
    w = (word or "").strip().lower()
    rows = []
    for n in (snap.get("store") or {}).get("notes") or []:
        if n.get("status") != "live" or n.get("kind", "play") != "play" or not (n.get("evidence") or ML.written(n)):
            continue
        if not ML.tone_ok(n):
            continue  # S304: its games point against its framing: not shown until reworded
        if n.get("id") in set(shown):
            continue
        if not cond_true(n, live):
            continue  # S318: its cond tags (a timed note's decision does not matter for a lookup)
        if w:
            hay = " ".join([str(n.get("text", "")), str(n.get("id", "")), json.dumps(n.get("keys") or {})]).lower()
            if w not in hay:
                continue
        elif not ML._matches(n, own, enemy, eff, live):
            continue
        rows.append(n)
    # S304: an effect-keyed version only where its card-specific version does not hold (never both)
    holds = {
        n.get("id")
        for n in (snap.get("store") or {}).get("notes") or []
        if not n.get("effect_of") and ML._matches(n, own, enemy, eff, live)
    }
    rows = [n for n in rows if n.get("effect_of") not in holds and not ML._from_this_matchup(n, own, enemy)]
    rows.sort(key=lambda n: (ML.is_weak(n), ML._rank_key(n)))
    out, chars, left = [], 0, 0
    for n in rows:
        ln = "- " + ML.render(n) + _mark(n)
        if len(out) >= LIMIT or chars + len(ln) + 1 > MAX_CHARS:
            left += 1
            continue
        out.append(ln)
        chars += len(ln) + 1
    if not out:
        return "lessons more: no other note matches" + (f" {word!r}" if w else " this game")
    tail = f"(+{left} more: `lessons more <word>` narrows)" if left else "(no more)"
    return "\n".join([MORE_HEAD, *out, tail])


# ---------------------------------------------------------------------------------------------- the threat list
def _copies(n: int) -> str:
    return f" (x{n})" if n and n > 1 else ""


def _cost(card: dict) -> str:
    c = card.get("echo_cost")
    return f" [{c} echo]" if isinstance(c, int) and card.get("card_type") in ("channel", "swift") else ""


def _names_in(name: str, texts: list) -> bool:
    """Does any text name the card (its full name, or a part of a comma name of 5+ characters: "Alekia")?"""
    parts = [name] + [p.strip() for p in name.split(",") if len(p.strip()) >= 5]
    return any(p in t for t in texts for p in parts)


def _seeker_profile(name: str, c: dict) -> str:
    """ "Thundersteps POW 7 ACC 5 SPD 6 (Berserk 2, Cleave 1, Devastate 3)"; RNG first for a shooter."""
    s = c.get("stats") or {}
    r = s.get("range")
    out = name + (f" RNG {r}" if isinstance(r, int) and r >= 2 else "")
    for k, lab in (("power_hit", "POW"), ("accuracy", "ACC"), ("speed", "SPD")):
        if isinstance(s.get(k), int):
            out += f" {lab} {s[k]}"
    sk = [
        f"{x.get('name')} {x.get('level')}" if isinstance(x, dict) and x.get("level") else str(x)
        for x in c.get("skills") or []
    ]
    return out + (f" ({', '.join(sk)})" if sk else "")


def threat_list(
    enemy: dict | None, seeker: str | None = None, legacy: str | None = None, cap: int = THREATS_MAX, shown=()
):
    """The enemy's threats to the seat's Seeker and relic carriers, from its starting list {card: copies} (with its
    Seeker and Legacy): S304 the enemy Seeker's own attack profile (one entry) and the deck's melee killers (POW x
    ACC), then damage with no roll (most it deals), shooters (RNG, POW), removal, fast units (SPD: long charges), spell
    cancels and taxes, mill; at most 3 named a line, entries separated by ";" (card names hold commas), the whole at
    most `cap` characters. S304: `shown` (the notes already shown to the seat, or their texts): an entry whose card a
    shown note names is left out (the Seeker line stays: notes name Seekers in passing). None when the list is not
    known (an imported deck) or the card data cannot be read."""
    if not enemy:
        return None
    import threats as TH  # noqa: PLC0415

    db = TH._db()
    if not db:
        return None
    d = _data()
    names = {k: int(v or 0) for k, v in enemy.items() if v and k in db}
    pool = dict(names)
    for x in (seeker, legacy):
        if x and x in db:
            pool.setdefault(x, 1)
    said = [ML.render(x) if isinstance(x, dict) else str(x) for x in shown or ()]

    def stats(n):
        return db[n].get("stats") or {}

    sk = seeker if seeker and seeker in db and db[seeker].get("card_type") in ("seeker", "unit") else None
    units = [n for n in pool if db[n].get("card_type") in ("unit", "seeker") and n != sk]
    rows: dict = {k: [] for k in ("seeker", "melee", "no_roll", "shoot", "removal", "fast", "cancel", "tax", "mill")}
    if sk:
        rows["seeker"].append((0, _seeker_profile(sk, db[sk])))
    for n in sorted(pool):
        if n != sk and _names_in(n, said):
            continue  # S304: a shown note already names it
        cl = TH.card_classes(n)
        c = db[n]
        if "no_roll" in cl:
            amt = TH.damage_amount(n)
            dmg = f"up to {amt}" if amt else "varies"
            rows["no_roll"].append((-(amt or 0), f"{n} {dmg}{_cost(c)}{_copies(names.get(n, 0))}"))
        if "removal" in cl:
            rows["removal"].append((0, f"{n}{_cost(c)}{_copies(names.get(n, 0))}"))
        if "cancel" in cl:
            rows["cancel"].append((0, f"{n}{_cost(c)}{_copies(names.get(n, 0))}"))
        text = " ".join(ML._texts(c, d["skills"])).lower()
        for key, tag in (("tax", "spell_tax"), ("mill", "mill")):
            types, rx = ML.EFFECT_TAGS[tag]
            if (not types or c.get("card_type") in types) and re.search(rx, text):
                rows[key].append((0, f"{n}{_copies(names.get(n, 0))}"))
    for n in units:
        if _names_in(n, said):
            continue
        s = stats(n)
        r, p, a, spd = s.get("range"), s.get("power_hit"), s.get("accuracy"), s.get("speed")
        if isinstance(r, int) and r >= 6 and isinstance(p, int):
            rows["shoot"].append((-(p * (a or 1)), f"{n} RNG {r} POW {p}{_copies(names.get(n, 0))}"))
        if (not isinstance(r, int) or r <= 1) and isinstance(p, int) and isinstance(a, int):
            rows["melee"].append((-(p * a), f"{n} POW {p} ACC {a}{_copies(names.get(n, 0))}"))
        if isinstance(spd, int) and spd >= 8:
            rows["fast"].append((-spd, f"{n} SPD {spd}{_copies(names.get(n, 0))}"))
    labels = (
        ("seeker", "enemy Seeker"),
        ("melee", "melee attackers (POW x ACC)"),
        ("no_roll", "damage with no roll"),
        ("shoot", "shooters"),
        ("removal", "removal without damage"),
        ("fast", "fast units (long charges)"),
        ("cancel", "cancel or ignore your spells"),
        ("tax", "tax your spells"),
        ("mill", "mill your deck"),
    )
    head = "ENEMY THREATS (its starting list: what reaches your Seeker and carriers):"
    for k in (3, 2, 1):
        lines = [head]
        for key, label in labels:
            xs = [t for _s, t in sorted(rows[key])]
            if xs:
                more = f"; +{len(xs) - k} more" if len(xs) > k else ""
                lines.append(f"  - {label}: " + "; ".join(xs[:k]) + more)
        text = "\n".join(lines)
        if len(text) <= cap:
            return text if len(lines) > 1 else None
    return text[: cap - 3].rsplit(" ", 1)[0] + "..."


# ---------------------------------------------------------------------------------------------- the game report
def write_report(text: str, game_dir, meta: dict, notes_file=None) -> list:
    """A `lessons write` text as a game report: appended to GAME_REPORT_FILE in the game folder and, with a notes file
    set, as one JSON row to REPORTS_FILE beside it. Whole (no cap). The paths written."""
    row = {"t": round(time.time(), 3), **meta, "text": str(text)}
    out = []
    if game_dir:
        p = Path(game_dir) / GAME_REPORT_FILE
        try:
            p.parent.mkdir(parents=True, exist_ok=True)
            with open(p, "a", encoding="utf-8", newline="\n") as f:
                head = f"--- {meta.get('seat') or 'seat'} ({meta.get('seeker')} vs {meta.get('enemy')}), R{meta.get('round')}"
                f.write(head + "\n" + str(text) + "\n")
            out.append(str(p))
        except OSError:
            pass
    nf = Path(notes_file) if notes_file else notes_path()
    if nf is not None:
        p = nf.parent / REPORTS_FILE
        try:
            with _lock, open(p, "a", encoding="utf-8", newline="\n") as f:
                f.write(json.dumps(row, ensure_ascii=False) + "\n")
            out.append(str(p))
        except OSError:
            pass
    return out
