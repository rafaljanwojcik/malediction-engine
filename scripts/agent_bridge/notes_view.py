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
# Step 12: the community notes store (written notes from the Malediction Stats material), read beside ours for a seat
# in the `plan` community mode only (pick's `community`); default the file beside this module
COMMUNITY_ENV = "AGENT_BRIDGE_COMMUNITY_NOTES_FILE"
COMMUNITY_FILE = Path(__file__).resolve().parent / "notes_community.json"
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
# Step 12 (the `plan` community mode): the community notes' board conditions (CONTENT_NOTES.md), made by
# community_tags only, never by live_tags / board_tags: a seat without the plan mode sees none of them (its replies and
# trail rows stay as they were). S340 (fix round 3, decision 5): "within 6 in" is RIM TO RIM (ALONE_IN), as the engine
# measures it (Bridge.within_rim: centres apart less both base radii, 0.001 in of float jitter): each unit row's
# `base_r` (lua/agent_view.lua, Movement.base_radius_of), FALLBACK_BASE_R for a row without one (the engine's own
# fallback). Line of effect is NOT checked (the view does not carry it).
COMMUNITY_WHEN_TEXT = {
    "enemy_seeker_unengaged": "the enemy Seeker is on the table, not engaged, with no other enemy unit within 6 in",
    "swift_vs_small": (
        "this swift window is a non-Seeker enemy costing 4 or less acting (or, at a spell played, an enemy spell "
        "costing 4 or less), not against your Seeker or a relic carrier of yours, and the window offers a payable "
        "swift of yours that cancels a spell or prevents or absorbs damage"
    ),
    "charge_lands_alone": "the unit acting is offered a charge that lands with no other unit of yours within 6 in",
    "own_seeker_can_claim": (
        "your Seeker (no relic) is acting and can claim a husk this round that another unit of yours could also claim"
    ),
    "own_seeker_undeployed": "your Seeker is not on the table",
    "small_hand_answer_payable": (
        "you hold 2 cards or fewer and one is a payable spell that cancels a spell or prevents damage"
    ),
}
# fix round 3 (decision 4): `enemy_key_unsupported:N` (S14-exposed) needs the unit within reach of the acting unit of
# yours THIS activation and is never the Seeker; `enemy_key_alone:N` (a deploy decision, Nar'Tak's guide) has no reach
# term and counts an enemy Seeker at every N
COMMUNITY_PARAM_COND = {
    "enemy_key_unsupported": (
        "an enemy non-Seeker unit costing {} or more, with no other enemy unit within 6 in, is within reach of your "
        "acting unit this activation"
    ),
    "enemy_key_alone": "an enemy Seeker or an enemy unit costing {} or more has no other enemy unit within 6 in",
}
COST_TOP = 10  # the thresholds an `enemy_key_*:N` tag is made for (enemy_key_alone: a Seeker counts at every one)
ALONE_IN = 6.0  # inches, rim to rim: "no other unit within 6 in"
FALLBACK_BASE_R = 0.75  # inches: the engine's FALLBACK_BASE_RADIUS_INCHES, for a unit row with no `base_r`
RIM_EPS = 0.001  # Bridge.within_rim's float jitter
SMALL_COST = 4  # swift_vs_small: the acting enemy unit's (or the cast spell's) cost at most
SMALL_HAND = 2  # small_hand_answer_payable: cards in hand at most
# R9 (decision 3): the condition kinds read from the enemy's piles (the `deck enemy` answer core caches, filled by the
# treated seat's lookups only): a community note may not name them (validate_store); the trail-only cond_log never
# reads piles
PILE_COND = ("enemy_left", "enemy_discard")
# R41: the spell a spell-played swift window answers, as lua/agent_view.lua prompt_info words it
_CASTING_RX = re.compile(r"\b(THE ENEMY IS|YOU ARE) CASTING (.+?) \((?:channel|swift), ")
# decision 4: the option kinds whose `target` a unit of yours can reach this activation (attack / charge; a spell's
# target pick)
REACH_KINDS = ("attack", "charge")


def cond_known(tag) -> bool:
    """S321: is `tag` a condition live_tags can establish: a WHEN_TEXT tag, or "<kind>:<arg>" of PARAM_COND (a whole
    number for NUMBER_COND, an effect tag of mine_lessons.EFFECT_TAGS for `enemy_left`, else any non-empty text).
    Step 12: or one community_tags establishes (COMMUNITY_WHEN_TEXT; `enemy_key_unsupported:N` / `enemy_key_alone:N`,
    N 1..COST_TOP). Fix round 3 (R9): `enemy_left:` takes EFFECT_TAGS only again (no community tag reads piles)."""
    t = str(tag)
    if t in WHEN_TEXT or t in COMMUNITY_WHEN_TEXT:
        return True
    kind, sep, arg = t.partition(":")
    if sep and kind in COMMUNITY_PARAM_COND:
        return arg.isdigit() and 1 <= int(arg) <= COST_TOP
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
    if t in COMMUNITY_WHEN_TEXT:
        return COMMUNITY_WHEN_TEXT[t]
    kind, _, arg = t.partition(":")
    if kind in COMMUNITY_PARAM_COND:
        return COMMUNITY_PARAM_COND[kind].format(arg)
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
        # fix round 3 (R18): `excludes`, the note ids left out of a pick where this note is due (pick)
        if n.get("excludes") is not None and not _list_of_str(n["excludes"]):
            out.append(f"{who}: excludes is not a list of strings")
        if n.get("community") is True:
            out += [f"{who}: {p}" for p in _community_problems(n, st["notes"])]
    return out


def _community_problems(n: dict, notes: list) -> list:
    """Fix round 3 (R8): a community note (`community: true`) whose condition could never be true is refused, not
    silently dead: a `when` cond tag cond_known does not know, or a pile kind (PILE_COND: only the treated seat's lookups
    fill the piles, R9); a keys.effects / effects_all tag that is not "own:" / "enemy:" plus a tag effects_for or
    community_effects makes; an `excludes` id that is its own or not a note of this store."""
    out = []
    w = n.get("when")
    c = w.get("cond") if isinstance(w, dict) else w
    conds = [c] if isinstance(c, str) else (c if isinstance(c, list) else [])
    for t in conds:
        if not isinstance(t, str):
            continue  # the shape: when_problems
        if t.partition(":")[0] in PILE_COND:
            out.append(f"when cond {t!r} reads the enemy's piles (only the treated seat's lookups fill them)")
        elif not cond_known(t):
            out.append(f"unknown when cond {t!r} (nothing computes it)")
    k = n.get("keys") if isinstance(n.get("keys"), dict) else {}
    known = set(ML.EFFECT_TAGS) | set(ML.COMMUNITY_EFFECT_TAGS)
    for f in ("effects", "effects_all"):
        vals = k.get(f) or []
        if not _list_of_str(vals):
            continue  # the shape: reported above
        for t in vals:
            side, sep, bare = t.partition(":")
            if not sep or side not in ("own", "enemy") or bare not in known:
                out.append(f"keys.{f} {t!r} is not own:/enemy: and an effect tag the connector makes")
    ex = n.get("excludes")
    if _list_of_str(ex or []):
        ids = {x.get("id") for x in notes if isinstance(x, dict)}
        for i in ex or []:
            if i == n.get("id") or i not in ids:
                out.append(f"excludes {i!r} (an id of another note of this store)")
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


# ---------------------------------------------------------------------------------------------- step 12: community
def _alive(u: dict) -> bool:
    return _num_ok(u.get("hp")) and u["hp"] > 0 and not u.get("wail")


def _mine_row(u: dict) -> bool:
    return bool(u.get("mine")) or str(u.get("id")).startswith("M")


def _echo_cost(name) -> int | None:
    c = (_data()["cards"].get(str(name)) or {}).get("echo_cost")
    return c if _num_ok(c) else None


def _base_r(u: dict) -> float:
    """S340: a unit row's base radius (`base_r`, inches), FALLBACK_BASE_R when the row has none."""
    r = u.get("base_r")
    return r if _num_ok(r) and r >= 0 else FALLBACK_BASE_R


def _rim(a: dict, b: dict) -> float:
    """S340: rim-to-rim inches between two placed rows (Bridge.rim_distance_inches: never below 0)."""
    return max(0.0, math.hypot(a["x"] - b["x"], a["z"] - b["z"]) - _base_r(a) - _base_r(b))


def _alone(u: dict, side: list) -> bool:
    """No other unit of `side` (alive rows) within ALONE_IN inches of u, rim to rim (S340); False when a centre is not
    known (nothing is claimed about a unit the view does not place)."""
    if not (_num_ok(u.get("x")) and _num_ok(u.get("z"))):
        return False
    for o in side:
        if o is u or o.get("id") == u.get("id"):
            continue
        if not (_num_ok(o.get("x")) and _num_ok(o.get("z"))):
            return False
        if _rim(u, o) <= ALONE_IN + RIM_EPS:
            return False
    return True


def _reached(view: dict, d: dict, act: dict | None) -> set:
    """Decision 4: the unit ids the seat can reach THIS activation: with an acting unit of yours, the `target` of the
    decision's attack / charge options (REACH_KINDS) and the view's `active.reach` rows of that unit that attack now
    (`now`) or charge (`charge`); and the `target` of a spell's target pick (action_select_spell_target*)."""
    out: set = set()
    opts = [o for o in d.get("options") or [] if isinstance(o, dict) and o.get("target")]
    if act is not None:
        out |= {str(o["target"]) for o in opts if o.get("kind") in REACH_KINDS}
        a = view.get("active") if isinstance(view.get("active"), dict) else {}
        if str(a.get("id") or "") == str(act.get("id")):
            out |= {
                str(r["id"])
                for r in a.get("reach") or []
                if isinstance(r, dict) and r.get("id") and (r.get("now") or r.get("charge") is True)
            }
    if str(d.get("type") or "").startswith("action_select_spell_target"):
        out |= {str(o["target"]) for o in opts if o.get("kind") == "target"}
    return out


def _acting_own(rows: dict, decision) -> dict | None:
    """The decision's acting unit (its `unit`), else the view's active own unit; None when it is not the seat's."""
    d = decision if isinstance(decision, dict) else {}
    uid = str(d.get("unit") or "")
    u = rows.get(uid) if uid else next((x for x in rows.values() if x.get("active") and _mine_row(x)), None)
    return u if isinstance(u, dict) and _mine_row(u) else None


def _answer_text(c: dict) -> str:
    return (_card_text(str(c.get("card"))) or str(c.get("text") or "")).lower()


def _is_answer(c: dict, kinds) -> bool:
    """A hand card (the view's me.hand row) whose text holds one of `kinds` (spell_cancel of EFFECT_TAGS,
    damage_prevent of COMMUNITY_EFFECT_TAGS, damage_absorb of EFFECT_TAGS)."""
    text = _answer_text(c)
    for k in kinds:
        rx = (ML.EFFECT_TAGS.get(k) or ML.COMMUNITY_EFFECT_TAGS.get(k))[1]
        if re.search(rx, text):
            return True
    return False


def community_tags(view: dict | None, decision: dict | None = None, piles: dict | None = None) -> set:
    """Step 12 (CONTENT_NOTES.md): the community notes' condition tags true now, from the seat's view (units, husks,
    me.hand / echo, `active.reach`) and the decision (its `type`, `unit`, `options`, `stakes`, `info`,
    `swift_window`). Fix round 3 (R9, decision 3): never the enemy's piles (`piles` is accepted and not read). Only a
    seat in the `plan` community mode is shown notes keyed on them (the caller adds these to live_tags'); any seat's
    trail may log them (community_cond_log). A malformed row never raises: that tag is not true. "Within ALONE_IN" is
    rim to rim (S340; line of effect not checked).
    - enemy_seeker_unengaged: the enemy Seeker on the table, not engaged, no other enemy unit within ALONE_IN.
    - enemy_key_unsupported:N (N 1..COST_TOP; decision 4): an enemy NON-Seeker unit costing N or more, on the table
      with no other enemy unit within ALONE_IN, that the seat can reach this activation (_reached).
    - enemy_key_alone:N (N 1..COST_TOP; decision 4): an enemy Seeker (every N), or an enemy unit costing N or more, on
      the table with no other enemy unit within ALONE_IN (no reach term).
    - own_seeker_undeployed: no own Seeker on the table.
    - own_seeker_can_claim: the acting unit is the own Seeker with no relic, an unused husk lists it in claim reach
      (`mine` or `could_mine`) and lists another own unit with no relic and not Clumsy.
    - charge_lands_alone: the acting own unit is offered a charge whose landing (the option's x, z, with the acting
      unit's base) has no other own unit within ALONE_IN.
    - swift_vs_small (_swift_small): a swift window whose threat (the acting non-Seeker enemy unit, or at a spell
      played the enemy's spell) costs SMALL_COST or less, whose target is neither the own Seeker nor an own relic
      carrier, while the window offers a payable swift of the hand that cancels a spell or prevents or absorbs damage.
    - small_hand_answer_payable: 1 to SMALL_HAND cards in hand, one a payable channel or swift that cancels a spell or
      prevents damage."""
    out: set = set()
    if not isinstance(view, dict):
        return out
    for part in (_community_board, _community_hand):
        with contextlib.suppress(Exception):
            out |= part(view, decision, piles)
    return out


def _community_board(view: dict, decision, _piles) -> set:
    out: set = set()
    units = [u for u in view.get("units") or [] if isinstance(u, dict) and u.get("id")]
    rows = {str(u["id"]): u for u in units}
    alive = [u for u in units if _alive(u)]
    own = [u for u in alive if _mine_row(u)]
    theirs = [u for u in alive if not _mine_row(u)]
    if not any(u.get("seeker") for u in own):
        out.add("own_seeker_undeployed")
    act = _acting_own(rows, decision)
    d = decision if isinstance(decision, dict) else {}
    reached = _reached(view, d, act if act is not None and _alive(act) else None)
    for u in theirs:
        if not _alone(u, theirs):
            continue
        if u.get("seeker"):
            if not u.get("engaged"):
                out.add("enemy_seeker_unengaged")
            top = COST_TOP
        else:
            top = min(_echo_cost(u.get("card")) or 0, COST_TOP)
            if str(u["id"]) in reached:
                out |= {f"enemy_key_unsupported:{k}" for k in range(1, int(top) + 1)}
        out |= {f"enemy_key_alone:{k}" for k in range(1, int(top) + 1)}
    if act is not None and _alive(act):
        if act.get("seeker") and not act.get("carrier"):
            for h in view.get("husks") or []:
                if not isinstance(h, dict) or h.get("used"):
                    continue
                ids = [str(x) for k in ("mine", "could_mine") for x in (h.get(k) if isinstance(h.get(k), list) else [])]
                if str(act["id"]) not in ids:
                    continue
                for i in ids:
                    o = rows.get(i)
                    if (
                        i != str(act["id"])
                        and isinstance(o, dict)
                        and _mine_row(o)
                        and _alive(o)
                        and not o.get("carrier")
                        and "Clumsy" not in _skill_names(o)
                    ):
                        out.add("own_seeker_can_claim")
        others = [u for u in own if u is not act]
        for o in d.get("options") or []:
            if not (isinstance(o, dict) and o.get("kind") == "charge" and _num_ok(o.get("x")) and _num_ok(o.get("z"))):
                continue
            if _alone({"id": act["id"], "x": o["x"], "z": o["z"], "base_r": _base_r(act)}, others):
                out.add("charge_lands_alone")
                break
    if decision_kind(d.get("type")) == "swift" and _swift_small(view, d, rows):
        out.add("swift_vs_small")
    return out


def _info_text(d: dict) -> str:
    i = d.get("info")
    return " ".join(str(x) for x in i) if isinstance(i, list) else str(i or "")


def _spell_window(d: dict) -> bool:
    """R41: a swift window at a spell being played (lua/agent_view.lua swift_window kind "spell", window spell_play)."""
    sw = d.get("swift_window") if isinstance(d.get("swift_window"), dict) else {}
    return sw.get("kind") == "spell" or "window: spell played" in _info_text(d)


def _swift_small(view: dict, d: dict, rows: dict) -> bool:
    """swift_vs_small. The threat: at a spell-played window the ENEMY's spell being cast (its printed cost; R41), else
    the acting enemy unit (`unit`: non-Seeker, its card's cost). The target: `stakes.unit` with `stakes.mine` (at an
    activation window stakes.unit is the ACTIVATING enemy, `mine` false: no target of yours). The answer (R10): a swift of the
    hand, payable, that cancels a spell or prevents or absorbs damage, AND offered by this decision (a `swift` option
    naming that card)."""
    if _spell_window(d):
        m = _CASTING_RX.search(_info_text(d))
        if not m or m.group(1) != "THE ENEMY IS":
            return False  # an unnamed spell is not judged; the seat's own spell is no enemy threat
        cost = _echo_cost(m.group(2))
    else:
        actor = rows.get(str(d.get("unit") or ""))
        if not isinstance(actor, dict) or _mine_row(actor) or actor.get("seeker"):
            return False
        cost = _echo_cost(actor.get("card"))
    if cost is None or cost > SMALL_COST:
        return False
    st = d.get("stakes") if isinstance(d.get("stakes"), dict) else {}
    tid = str(st.get("unit") or "")
    if tid:
        t = rows.get(tid) or {}
        own_target = bool(st.get("mine")) if "mine" in st else (bool(t) and _mine_row(t))
        if own_target and (st.get("seeker") or t.get("seeker") or st.get("carrier") or t.get("carrier")):
            return False
    offered = {
        str(o["card"])
        for o in d.get("options") or []
        if isinstance(o, dict) and o.get("kind") == "swift" and o.get("card")
    }
    me = view.get("me") if isinstance(view.get("me"), dict) else {}
    echo = me.get("echo") if _num_ok(me.get("echo")) else 0
    return any(
        isinstance(c, dict)
        and c.get("card")
        and str(c["card"]) in offered
        and str(c.get("type") or (_data()["cards"].get(str(c["card"])) or {}).get("card_type")) == "swift"
        and _num_ok(c.get("cost"))
        and c["cost"] <= echo
        and _is_answer(c, ("spell_cancel", "damage_prevent", "damage_absorb"))
        for c in me.get("hand") or []
    )


def _community_hand(view: dict, _decision, _piles) -> set:
    me = view.get("me") if isinstance(view.get("me"), dict) else {}
    hand = [c for c in me.get("hand") or [] if isinstance(c, dict) and c.get("card")]
    echo = me.get("echo") if _num_ok(me.get("echo")) else 0
    if not 1 <= len(hand) <= SMALL_HAND:
        return set()
    for c in hand:
        ty = str(c.get("type") or (_data()["cards"].get(str(c["card"])) or {}).get("card_type"))
        payable = ty in ("channel", "swift") and _num_ok(c.get("cost")) and c["cost"] <= echo
        if payable and _is_answer(c, ("spell_cancel", "damage_prevent")):
            return {"small_hand_answer_payable"}
    return set()


def community_effects(own: dict | None, enemy: dict | None, own_extra=(), enemy_extra=()) -> list:
    """Step 12: both decks' COMMUNITY_EFFECT_TAGS (mine_lessons.community_deck_tags), "own:" / "enemy:" prefixed, as
    effects_for (a list not known gives only its Seeker's and Legacy's cards, `*_extra`). For a seat in the `plan`
    community mode the caller adds these to effects_for's list (a community note's `keys.effects`)."""
    d = _data()
    out = []
    for pre, deck, extra in (("own", own, own_extra), ("enemy", enemy, enemy_extra)):
        names = [k for k, v in (deck or {}).items() if v] + [x for x in extra if x]
        out += [f"{pre}:{t}" for t in ML.community_deck_tags(names, d["cards"], d["skills"])]
    return out


def community_path() -> Path:
    """The community notes store: COMMUNITY_ENV when set, else notes_community.json beside this module (S407: the
    content set's file, core.content_path: notes_mstats.json for the Malediction Stats set when present)."""
    p = os.environ.get(COMMUNITY_ENV)
    if p:
        return Path(p)
    try:
        import core  # noqa: PLC0415 (imported at call time: core imports this module)

        return Path(core.content_path(COMMUNITY_FILE))
    except ImportError:
        return COMMUNITY_FILE


def community_snapshot(path=None) -> dict | None:
    """Step 12: the community notes store (community_path) as `snapshot` reads it: once per process, frozen."""
    return snapshot(path or community_path())


def community_cond_log(csnap, view, decision=None, piles=None, own=None, enemy=None, effects=()) -> dict:
    """Step 12, the trail-only cond_log row (any seat, the plan mode or not; it changes no reply): at one decision,
    {"kind": decision_kind or None, "round", "tags": the condition tags the community notes name that are true now
    (live_tags | community_tags), "due": the community notes whose keys and `when` (decision kind, rounds, cond tags)
    hold now, by id, less the notes a due note `excludes`}, both sorted. `effects`: effects_for's list plus
    community_effects'. Fix round 3 (R9, decision 3): `piles` is NOT read (the treated seat's lookups alone fill them):
    every tag logged comes from data both seats hold alike. Never raises."""
    del piles  # decision 3: accepted for the caller's signature, never read
    out: dict = {"kind": None, "round": None, "tags": [], "due": []}
    with contextlib.suppress(Exception):
        d = decision if isinstance(decision, dict) else {}
        kind = decision_kind(d.get("type"))
        rnd = view.get("round") if isinstance(view, dict) else None
        rnd = rnd if isinstance(rnd, int) and not isinstance(rnd, bool) else None
        out.update(kind=kind, round=rnd)
        notes = [
            n
            for n in ((csnap or {}).get("store") or {}).get("notes") or []
            if isinstance(n, dict) and n.get("status") == "live" and n.get("kind", "play") == "play"
        ]
        if not notes:
            return out
        live = set(live_tags(view, decision, None)) | community_tags(view, decision, None)
        named = {t for n in notes for t in cond_of(n)}
        out["tags"] = sorted(named & live)
        if kind:
            eff = ML._effects_set(effects)
            due = [n for n in notes if ML.when_at(n, kind, rnd) and ML._matches(n, own, enemy, eff, live)]
            gone = _excluded(due)
            out["due"] = sorted(str(n.get("id")) for n in due if n.get("id") not in gone)
    return out


def _excluded(due: list) -> set:
    """Fix round 3 (R18, decision 7): the ids the notes due now leave out (each one's `excludes`)."""
    return {i for n in due if isinstance(n.get("excludes"), list) for i in n["excludes"] if isinstance(i, str)}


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
    snap,
    own,
    enemy,
    effects=(),
    live=(),
    at=None,
    skip=(),
    limit=LIMIT,
    offered=None,
    decision=None,
    rnd=None,
    community=None,
) -> dict:
    """mine_lessons.select over the snapshot (its own pairs), plan-time (`at` None) or one decision's notes. The
    budget leaves one character a line for the reply's indent. S304: `offered` (the relic names a relic claim offers;
    None: not known): a note naming its `relic` is picked only when that relic is offered. S318: `decision` (a kind
    of decision_kind) and `rnd`: the notes timed to that decision in that round (`when`) and no others.
    Step 12: `community` (community_snapshot(), passed for a seat in the `plan` community mode only; None: exactly as
    before): its notes join ours in the one pick, under the same `limit` and budget; a community note whose id one of
    ours holds is left out (ours wins). Its condition tags need community_tags / community_effects in `live` /
    `effects`.
    Fix round 3 (R18, decision 7): a note due now (live play note, timed to this decision and round, or plan-time when
    `decision` is None; keys and cond tags hold) leaves out the ids of its `excludes`, also when it is skipped or not
    shown itself (no note of our store carries the field: without `community` the pick is as before)."""
    st = _store(snap, skip)
    pool = list(((snap or {}).get("store") or {}).get("notes") or [])
    if community:
        ours = {n.get("id") for n in pool}
        theirs = [
            n
            for n in ((community or {}).get("store") or {}).get("notes") or []
            if isinstance(n, dict) and n.get("id") not in ours
        ]
        pool += theirs
        st["notes"] = st["notes"] + [n for n in theirs if n.get("id") not in set(skip)]
    excluders = [n for n in pool if isinstance(n, dict) and n.get("excludes")]
    if excluders:
        eff, lv = ML._effects_set(effects), set(live or ())
        due = [
            n
            for n in excluders
            if n.get("status") == "live"
            and n.get("kind", "play") == "play"
            and (ML.when_at(n, decision, rnd) if decision is not None else not ML.timed(n))
            and ML._matches(n, own, enemy, eff, lv)
        ]
        gone = _excluded(due)
        if gone:
            st["notes"] = [n for n in st["notes"] if n.get("id") not in gone]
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
