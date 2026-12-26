"""Agent bridge, agent-facing core: transport-independent functions over a GameAdapter (adapter.py).

    wait_for_turn(timeout_s)  block until the agent's seat has a decision (routine prompts and prompts with one
                              option are answered by the built-in bot's first answer meanwhile, counted; a target
                              prompt never is)
    act(plan)                 a list of steps, run one by one; stops early on a step the engine did not carry
                              out (with its reason), a prompt the plan does not answer, or the end of the plan
    reach(unit)               what a unit can do this activation: attacks now, after a move, husks it can claim
    state(detail)             the public view now ("full" | "brief")
    rules(topic or card name) / handbook()
    start_game(...) / stop()  (the harness only: the TTS mod starts its own game)

Every reply is compact text. The first view of a game is full (terrain included); later ones repeat only what
changed.
"""

from __future__ import annotations

import json
import math
import os
import re
import time
from pathlib import Path
from typing import NamedTuple

from adapter import BadValue, GameAdapter

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]

# prompts with no choice in them (a die to roll, a confirmation): answered without waking the agent. Any other
# prompt is answered for the agent only when the ENGINE has exactly one legal answer (the bridge's `forced`), or
# by one of the agent's standing orders (`orders`).
DEFAULT_ROUTINE = (
    "die_roll",
    "confirm_drop",
    "setup_ready",
    "setup_bid_tiebreak_roll",
    "turn:confirm_drop",
)
# target / slot prompts: answered from the plan's own target or shown to the agent, never auto-answered
# (deploy_place too: a point anywhere legal is the agent's, even when one point is listed)
TARGET_PROMPTS = re.compile(r"(target|slot|position|point|granted|deploy_place)", re.I)
# S292 (A1): a spell's slot prompt that asks no unit (an item, a mode, a number, a card name)
SLOT_PROMPT = re.compile(r"slot_(?:item|mode|number|card_name)", re.I)
# S292 (A17): the option kinds a 'cast X' step may name by the start of a card name, and the prompts that pay a cast
CAST_KINDS = ("spell", "swift", "legacy", "relic", "channel")
PAYMENT_PROMPTS = ("optional_discard", "soul_sacrifice", "catalyst")
# S292 (A19): skills that are a charge (lua/cards.lua Rushdown: "This unit performs a charge ..."), offered only as the
# charge rows they tag
CHARGE_SKILLS = ("rushdown",)
# S292 (A16): the standing-order forms (Orders.__doc__), recognised when typed as a plan step
ORDER_FORM = re.compile(
    r"^(?:decline\s+\S+\s+always|decline swifts|swift\s+.+\s+(?:never|when\s.+|vs\s.+|if\s.+|at quiet points|only\s.+)"
    r"|absorb\s+(?:never|always|if\s.+|with\s.+)|andravon\s+(?:never|always|if\s.+)|legacy\s+\S+\s+(?:never|always)"
    r"|reserve\s+\d+|retaliate\s+(?:always|never)(?:\s+[me]\d+)?|push\s+(?:max|none)|claim\s+(?:first|second))$",
    re.I,
)
MAX_WAIT = 50.0
# S174 (the owner: "add this direction for the model in the decision tool ... so that this preference does not
# get lost"): ONE fixed play-direction line, the deliberate exception to "no advice in replies" (GAINS and STANDOFF
# stay facts). In the first reply of each round (not setup, not a reaction prompt) and at a unit's action menu
# while the seat has not attacked this round and GAINS lists an attack or a claim (once per activation). Never
# under the help-once rule.
PLAY_LINE = (
    "PLAY: be proactive and aggressive: make something happen this round; hold back only when the risk is really "
    "too high or to set up a better attack, never to wait the opponent out"
)
# S175 (anti-passivity round 2; the owner: "The bot is supposed to play, even if its highly likely it will loose and
# engine shows it small chances of success. Sometimes RNG works in your favour, sometimes good spell or combo appears
# in your hand, sometimes oponent makes mistake"): the PLAY line's second sentence, by the deck-end standing (the Lua
# side's `me.standing`, AB.deck_end_standing: STANDOFF's own reading)
PLAY_BEHIND = (
    "You lose (or draw) at the deck end as it stands: waiting loses for certain, a low-odds attack does not. Dice, a "
    "new card or an enemy mistake can turn it."
)
PLAY_AHEAD = "Do not sit on your lead: press it. Waiting the opponent out is not playing."
# S313 (P2, g000p1 / g005p1 / g020p1: "press your lead" shown to a seat behind on mastery whose deck-end standing was
# "you win" because the enemy runs short first): that seat's second sentence
PLAY_CLOCK_BEHIND = (
    "You are behind on mastery; the deck end wins for you only because the enemy runs short first{at}, and it wins "
    "sooner at {win} and ahead: do not wait it out."
)
# S292 (G22, owner's ruling 2026-12-24): the PLAY line for a seat the deck clock favours (the opponent comes up short
# first) that is not behind on mastery
PLAY_HOLD = (
    "PLAY: the deck clock runs the enemy out first and you are not behind on mastery: holding your position and "
    "denying the enemy's claims wins at {at}"
)
# S310 (triage5, g008p1: the hold line kept telling a seat to hold while the enemy shot its units down): the clock
# favours the seat and it is not behind, but on what the race shows the enemy can reach the win total this round
PLAY_HOLD_NOT = (
    "The deck clock runs the enemy out first ({at}), but holding wins only if it does not reach {win} and lead at an "
    "End Phase before that: on what the RACE shows it can reach {n} this round (its claims after moves, then the "
    "defeats of your units in its reach)"
)
# S320 (triage8 L-P8): the prompts of the End Phase (relic claims): no unit of the round's action phase is left
END_PHASE_PROMPTS = ("relic_claim", "end_phase_claim_order")
TWO_SEAT_WAIT = 100.0
# efficiency pass: a two-seat act that passed the turn waits on for the seat's next decision, the whole act call within
# this many seconds (the CLI's HTTP call allows 120)
ACT_CALL_S = 105.0
FOLD_LINE = "WAITED (this act waited through the opponent's play; no wait call needed): since then, and your decision:"
# the act's own lines that told the seat to call wait_for_turn, said for a reply that already waited
FOLDED_SAYS = {
    "; call wait_for_turn, then send the rest": "; send the rest at your decision below",
    "it goes on by itself at your next unit this round: call wait_for_turn": "it went on while this act waited (below)",
    "send them in your next act, after wait_for_turn shows your next unit choice": "send them in your next act, at "
    "your next unit choice",
    "send them after your next wait": "send them in your next act",
}
FOLDED_WORDS = re.compile("|".join(re.escape(k) for k in FOLDED_SAYS))


def folded_words(text: str) -> str:
    return FOLDED_WORDS.sub(lambda m: FOLDED_SAYS[m.group(0)], text)


# an opponent's answer that changed nothing: it declined (or passed) the reaction window a step of ours opened; any
# other opponent line (a cast, shown as "(a hidden choice)" and the public play, a retaliation, an activation) is not
OPP_DECLINED = re.compile(r"^\[OPP\] [\w:]+ -> (?!\(a hidden)(?:.*\s)?(?:decline|declined|pass)\b", re.I)
# round 12: the prompts the engine raises only when the answering seat holds something (a swift, a Fallen unit in
# hand or deck) or whose answer is a secret choice: the opponent's answer to one is never told to a seat, a pass
# included (its mere existence tells what the opponent holds). The same set as lua/agent_view.lua AB.HAND_GATED (the
# console's event lines and the mod's journal drop them there; this is the Python side's own filter). A swift it
# leads to is public by its cast line (SWIFT_CAST).
HAND_GATED_FALLBACK = (
    "proactive_swift_window",
    "swift_reaction",
    "convoke_fallen",
    "call_the_fallen",
    "deaths_whisper",
    # (round 17, review14a J13(2): Warding Insight's top / bottom answer is public, as a card moved at a table is
    # seen; the Lua side's AB.HAND_GATED dropped it, and so does this list)
    "action_use_spelleater",
    "soul_tethering",
    # round 12b (review9 S2): the opponent's Liastrum Transmuter opens only with a spell in hand the discount makes
    # castable (the Lua side's AB.HAND_GATED has it too)
    "liastrum_transmuter",
    # S290 (December 2026 FAQ p51): the order of two players' effects on one defeat, asked only while the seat holds
    # Back for More or a spell for Liastrum Transmuter (the Lua side's AB.HAND_GATED has it too)
    "defeat_effect_order",
)
LUA_VIEW = ROOT / "lua" / "agent_view.lua"


def lua_hand_gated(path: Path | None = None) -> set[str] | None:
    """Round 12c: the prompt types of lua/agent_view.lua's AB.HAND_GATED table (and any later
    `AB.HAND_GATED.x = true` / `AB.HAND_GATED["x"] = true` line), read from the file, so the two lists cannot
    drift; None when the file or the table is not there."""
    try:
        src = (path or LUA_VIEW).read_text(encoding="utf-8")
    except OSError:
        return None
    names: set[str] = set()
    lines = src.splitlines()
    for i, ln in enumerate(lines):
        if not re.match(r"^\s*AB\.HAND_GATED\s*=\s*\{", ln):
            continue
        for body in lines[i + 1 :]:
            code = body.split("--", 1)[0]
            names.update(re.findall(r"^\s*([a-z_][a-z0-9_]*)\s*=\s*true\b", code))
            names.update(re.findall(r'\[\s*"([a-z_][a-z0-9_]*)"\s*\]\s*=\s*true\b', code))
            if "}" in code:
                break
    names.update(re.findall(r"(?m)^[^-\n]*AB\.HAND_GATED\.([a-z_][a-z0-9_]*)\s*=\s*true\b", src))
    names.update(re.findall(r'(?m)^[^-\n]*AB\.HAND_GATED\[\s*"([a-z_][a-z0-9_]*)"\s*\]\s*=\s*true\b', src))
    return names or None


def lua_ap_costs(path: Path | None = None) -> dict:
    """Faults of runs 10-11 (item 14): the engine's flat action costs (lua/config.lua Config.AP_COST_ATTACK / MOVE /
    CHARGE / SHIFT), read from the file; the printed defaults where it is not there."""
    out = {"attack": 1, "move": 1, "charge": 2, "shift": 2}
    try:
        src = (path or ROOT / "lua" / "config.lua").read_text(encoding="utf-8")
    except OSError:
        return out
    for k in list(out):
        m = re.search(rf"(?m)^Config\.AP_COST_{k.upper()}\s*=\s*(\d+)", src)
        if m:
            out[k] = int(m.group(1))
    return out


AP_COSTS = lua_ap_costs()
_QUIET_ONLY: dict | None = None
# fix round (review of item 9: a regex over lua/effects/*.lua missed the three swifts defined as
# `Spells.DEFINITIONS[JonruSpells.X] = {`): the list is the Lua side's own table, pinned against the engine


def lua_quiet_swifts(path: Path | None = None) -> set[str] | None:
    """The card names of lua/agent_view.lua's AB.QUIET_SWIFTS table (the swifts SpellsSwift.is_reaction_only calls
    false: no timing.window, or a proactive one; spec/s291_faults9_review_spec.lua compares the table with the
    engine), read as lua_hand_gated reads AB.HAND_GATED; None when the file or the table is not there."""
    try:
        src = (path or LUA_VIEW).read_text(encoding="utf-8")
    except OSError:
        return None
    names: set[str] = set()
    lines = src.splitlines()
    for i, ln in enumerate(lines):
        if not re.match(r"^\s*AB\.QUIET_SWIFTS\s*=\s*\{", ln):
            continue
        for body in lines[i + 1 :]:
            code = body.split("--", 1)[0]
            names.update(re.findall(r'\[\s*"([^"]+)"\s*\]\s*=\s*true\b', code))
            if "}" in code:
                break
    return names or None


def quiet_only_swift(name: str) -> str | None:
    """Faults of runs 10-11 (item 9): the card's engine name when the engine makes it a swift with no reaction window
    (lua/agent_view.lua AB.QUIET_SWIFTS, pinned against SpellsSwift.is_reaction_only). Such a swift is never offered
    inside an attack's reaction window (spells_swift.lua offers a window only the cards whose timing.window is that
    window's), only at quiet points. None when it has a window, is no swift, or the table is not found (then nothing
    is judged). `name` in any case."""
    global _QUIET_ONLY
    if _QUIET_ONLY is None:
        _QUIET_ONLY = {n.lower(): n for n in lua_quiet_swifts() or ()}
    return _QUIET_ONLY.get(str(name or "").strip().lower())


# the Lua table is the source; the constant keeps the filter working where the Lua file is not beside this one (a
# type is never dropped: the union)
HAND_GATED = tuple(sorted(set(HAND_GATED_FALLBACK) | (lua_hand_gated() or set())))
HIDDEN_OPP_LINE = re.compile(r"^\[OPP\] (?:" + "|".join(re.escape(t) for t in HAND_GATED) + r") ->")
# a swift as the engine plays it, public to both seats: "[swift] Blue casts X on E8" (lua/agent_view.lua
# AB.swift_cast_line) or the engine's "Blue plays X in response to Y." (spells_swift.lua); group 1 is the seat word
# (round 12c: the Lua side's "[spell] Blue casts X (channel) on M12" line too: a channel the opponent plays inside
# this seat's activation is a Quicken reaction, public by that line)
SWIFT_CAST = re.compile(r"^(?:\[(?:swift|spell)\] (\S+) casts |(\S+) plays .+ in response\b)")
# the seat words the engine prints (lua/state.lua: player1 Red, player2 Blue; Bridge.seat_word falls back to the key)
SEAT_WORDS = {"player1": ("Red", "player1"), "player2": ("Blue", "player2")}


# round 12b: engine notes a seat can do nothing with (the bridge has no undo step): dropped
NOISE_LINE = re.compile(r"^Undo no longer available\b")
# round 12b (review9 E1): a line the game side marks for one seat only ("[private player1] ..."): kept for that seat,
# dropped for any other (and when the seat is not known yet)
PRIVATE_LINE = re.compile(r"^\[private (\w+)\]")
# round 12e: the parts of a CARRIERS line that move with the units (a point, a distance): not a reason to show it again
# fault triage 6: Orders notes of the bridge's own default behaviour (no order of the seat's): "BY DEFAULT", never
# "STANDING ORDERS DID"
DEFAULT_NOTE_STARTS = ("passed a quiet point after your carrier was damaged",)
# fault triage 13: the husk spot a carrier's line names ("if it falls, a husk at (x,z)"): part of its diff key
CARRIER_SPOT = re.compile(r"a husk at \((-?[\d.]+),(-?[\d.]+)\)")
CARRIER_SHAPE = re.compile(r'\(-?[\d.]+,-?[\d.]+\)|\(?-?[\d.]+" from the husk\)?')
# round 12c: the Lua side's deck fact (lua/agent_view.lua AB.deck_take_fact), "DECK: this takes ... (the enemy's: R15)"
DECK_FACT = re.compile(r"DECK: (?:this|a pick) takes .*?\(the enemy's: R[^)]*\)")


PLANNED = re.compile(r"\bplanned (?=[ME]\d+\b)")
# round 16: the setup prompts' DEPLOYMENT block (the Lua INFO: up to the TERRAIN PLACED list, or the end)
DEPLOY_BLOCK = re.compile(r"DEPLOYMENT: a zone is .*?(?= TERRAIN PLACED SO FAR|$)", re.S)


NUDGE = re.compile(r'the engine moves your point \(([^()]*)\) to \(([^()]*)\) \([^()]*?(-?[\d.]+)" away\)')


def clean_nudge(text) -> str:
    """Round 16 (review13a E15(2), review13b F18(2): "moves your point (10.5,12.3) to (10.5,12.3) (clamped to its SPD,
    0.1" away)"): an engine clamp of 0.1" or less, or to the same point, is no fact; the rest of the text stays."""
    if not text:
        return ""

    def keep(m: re.Match) -> str:
        return "" if m.group(1) == m.group(2) or float(m.group(3)) <= 0.1 else m.group(0)

    out = NUDGE.sub(keep, str(text))
    return re.sub(r"^(?:;\s*)+|(?:;\s*)+$", "", re.sub(r"(?:;\s*){2,}", "; ", out)).strip()


def _tidy(s: str) -> str:
    """Round 13: engine residue a seat can do nothing with: the raw answer label "me" of a console answer
    ("[OPP] setup_bid -> me Primal Totem" -> "-> Primal Totem"; a bare "-> me" -> "-> answered"; review10a T12(3),
    review10b B1) and a Lua table's print ("(table {destination=<table>})", review10c W19 / B14)."""
    if s.startswith("[OPP]"):
        s = re.sub(r" -> me(?= )", " ->", s)
        s = re.sub(r" -> me$", " -> answered", s)
        s = re.sub(r": me(?=,|$)", ": answered", s)
        # round 16 (review13a E15(9): "-> end activation end"; E8: the built-in bot's "planned M2" label is its plan, a
        # hint the seat must not read)
        s = re.sub(r" -> end activation end$", " -> end activation", s)
        s = PLANNED.sub("target ", s)
        # round 17 (review14b K13(2): "concurrent_trigger_order: k1", the engine's raw option key)
        s = re.sub(r"\b(concurrent_trigger_\w+)(:| ->) k\d+\b", r"\1\2 a trigger order chosen", s)
    # round 13 (review10b U15(4)): the TTS chat's button name, as the bridge's own option reads
    s = s.replace("click Skip rest to confirm", "answer 'skip terrain' to confirm")
    return re.sub(r"\s*\(table \{[^()]*\}\)", "", s)


def seat_events(lines, seat: str | None = None) -> list:
    """The event lines a seat may read: an opponent's answer to a hand-gated prompt (HAND_GATED) left out, the
    engine's undo notes dropped, a line marked private for another seat dropped."""
    out = []
    for e in lines or []:
        s = str(e)
        if HIDDEN_OPP_LINE.match(s) or NOISE_LINE.match(s):
            continue
        mp = PRIVATE_LINE.match(s)
        # (round 12c: the seat by its key or its word, "[private Red]")
        if mp and (seat is None or mp.group(1) not in SEAT_WORDS.get(seat, (seat,))):
            continue
        if isinstance(e, str) and s.startswith("Invalid move"):
            # round 14 (review11a Y10, review11b Z16(2), review11c V15(4)): the opponent's refused attempt changed
            # nothing on the table: its "[OPP] ... move to" line and the engine's refusal are left out (a seat's own
            # refusals stay: they follow no [OPP] line)
            k = len(out) - 1
            while k >= 0 and str(out[k]).startswith("Move clamped"):
                k -= 1
            if k >= 0 and re.match(r"^\[OPP\] .*\b(?:move|shift) to \(", str(out[k])):
                head = re.match(r"^(\[OPP\] [ME]\d+ \([^)]*\)):", str(out[k]))
                del out[k:]
                if head:
                    out.append(head.group(1) + ":")  # the activation's header stays, its refused first try goes
                continue
        out.append(_tidy(s) if isinstance(e, str) else e)
    return out


# round 17 (review14a J1: "the attack: E7 ranged, result table: 00000217f6dcb270"): a Lua table's address printed
# into a text is no fact: dropped wherever it shows
TABLE_ADDR = re.compile(r"(?:,?\s*(?:result\s+)?table:\s*(?:0x)?[0-9a-fA-F]{6,})")


COULD_PAIRS = re.compile(r"((?:[ME]\d+ -> [ME]\d+)(?:, [ME]\d+ -> [ME]\d+){5,})")


def _by_target(m: re.Match) -> str:
    """Round 17 (H17, review14a J-(6): 24 to 80 "M4 -> E4, M1 -> E4, ..." pairs per COULD line): the same pairs,
    grouped by target ("E4 by M4, M1; E1 by M4"): nothing left out, about half the words."""
    by: dict = {}
    for a, t in re.findall(r"([ME]\d+) -> ([ME]\d+)", m.group(1)):
        by.setdefault(t, []).append(a)
    return "; ".join(f"{t} by {', '.join(dict.fromkeys(a))}" for t, a in by.items())


# round 18 (review15b R6(a), review15c S13(a), review15a P12: the two EXPOSURE halves identical on most lines, 14 KB a
# seat): "rest of this round: X; their next activations there: X" said once
EXPO_HALVES = re.compile(r"rest of this round: (?P<a>[^;]+?); their next activations there: (?P<b>[^;\n]+)")
# fix round 4: the exposure halves' second label, as the agent reads it ("next round (their next activations) there:")
NEXT_ACTS = re.compile(r"(?<!next round \()their next activations( there)?: ")
# round 18 (R6(b), T11(a), S13(b)): "E1 COULD with X (seen ...), E2 COULD with X (seen ...)" per enemy: grouped
COULD_ITEM = r"[ME]\d+ COULD with [^,()]+? \([^()]*\)(?: or [^,()]+? \([^()]*\))*"
COULD_RUN = re.compile(rf"{COULD_ITEM}(?:, {COULD_ITEM})+")
COULD_ONE = re.compile(r"([ME]\d+) COULD with (.+)$")
BANISHED_SEEN = "(seen: banished, never cast)"
EXPOSED_LIST = re.compile(r"(exposed there to: )((?:[^;()\n]|\([^()]*\))+)")
# R6(c): an activation fact that changes nothing ("Regeneration +3 (hp 17 -> 17)" at full health)
ZERO_HEAL = re.compile(r"(?:; )?[A-Z][\w' ]+ \+\d+ \(hp (\d+(?:\.\d+)?) -> \1\)")


def _halves(m: re.Match) -> str:
    b, tail = m.group("b"), ""
    while b.endswith(")") and b.count(")") > b.count("("):
        b, tail = b[:-1], ")" + tail  # the bracket that closes the move-plan line, not the half's own
    if m.group("a").strip() == b.strip():
        # fix round (view_verify A6): each part alone, never added (the Lua AB.exposure_brief words)
        return f"each of this round and their next activations there: {m.group('a')}{tail}"
    return m.group(0)


def _could_run(m: re.Match) -> str:
    by: dict = {}
    for item in re.split(r", (?=[ME]\d+ COULD with )", m.group(0)):
        mm = COULD_ONE.match(item)
        if not mm:
            return m.group(0)
        by.setdefault(mm.group(2), []).append(mm.group(1))
    return ", ".join(f"{'/'.join(us)} COULD with {w}" for w, us in by.items())


def _exposed_list(m: re.Match) -> str:
    """R6(b): in an "exposed there to" list, a COULD whose card's only seen copy was banished unplayed is dropped
    while the list keeps another entry."""
    items = re.split(r", (?![^()]*\))", m.group(2))
    keep = [x for x in items if not (" COULD with " in x and x.rstrip().endswith(BANISHED_SEEN))]
    return m.group(1) + ", ".join(keep or items)


def _zero_effects(text: str) -> str:
    if "(on activation: " not in text:
        return text
    # (review P17) brackets two deep inside it: the next-round lethal tail's "(every unit activates each round)"
    out = re.sub(r" \(on activation: ((?:[^()]|\((?:[^()]|\([^()]*\))*\))*)\)", lambda m: _zero_one(m), text)
    return out


def _zero_one(m: re.Match) -> str:
    body = ZERO_HEAL.sub("", m.group(1)).strip("; ").strip()
    return f" (on activation: {body})" if body else ""


def scrub(text):
    """A reply with every printed Lua table address dropped (round 17, J1), and long attacker -> target pair lists
    grouped by target (H17)."""
    if not isinstance(text, str):
        return text
    if "table:" in text:
        text = TABLE_ADDR.sub("", text)
    if " -> " in text:
        text = COULD_PAIRS.sub(_by_target, text)
    if "highest " in text and ", last " in text:
        # round 18 (review15d T11(b): "highest Bloodfeast Raptor (8, R5), last Bloodfeast Raptor (8, R5)": one card)
        text = re.sub(r"highest ([^,;()]+ \(\d+, R\d+\)), last \1", r"highest and last: \1", text)
    if "their next activations there: " in text:
        text = EXPO_HALVES.sub(_halves, text)
    if "their next activations" in text:
        # fix round 4 (b3p_s5: pilots read the second half's figures as this round's threats): the label says next
        # round first (after EXPO_HALVES, which reads the Lua words); the Lua note "'their next activations' = next
        # round, ..." keeps its own quote
        text = NEXT_ACTS.sub(r"next round (their next activations)\1: ", text)
    if " COULD with " in text:
        text = EXPOSED_LIST.sub(_exposed_list, text)
        text = COULD_RUN.sub(_could_run, text)
    return _zero_effects(text)


def _number(v) -> bool:
    return isinstance(v, int | float) and not isinstance(v, bool)


def stake_damage(st: dict | None):
    """Round 17 (review14a J1, SEVERE: every `if lethal` order and the lethal guard were inert at hit windows): the
    damage at stake in a window: the stakes' `damage` (a number; the Lua side sets it at every window type), else a
    raw result table's `damage` (`result` {damage, result_type}, the engine's hit_scored context), else None."""
    if not isinstance(st, dict):
        return None
    for v in (st.get("damage"), st.get("net"), st.get("hit_damage")):
        if isinstance(v, dict):
            v = v.get("damage")
        if _number(v):
            return v
    r = st.get("result")
    if isinstance(r, dict) and _number(r.get("damage")):
        return r["damage"]
    return None


def stake_lethal(st: dict | None) -> bool:
    """Round 17 (J1): the window's hit defeats the unit at stake: the Lua `lethal` flag, or a known damage at or over
    its health (not for a window after the damage landed, `post_damage`, nor a hit already prevented)."""
    if not isinstance(st, dict) or st.get("damage_prevented"):
        return False
    if st.get("lethal"):
        return True
    dmg, hp = stake_damage(st), st.get("hp")
    return bool(not st.get("post_damage") and _number(dmg) and _number(hp) and 0 < hp <= dmg)


def rend_lethal(st: dict | None) -> bool:
    """Faults7 review P12: the Lua stakes' `rend_lethal` (the hit alone is not lethal, the attacker's Rend after it
    is; `lethal` stays the hit's own); absent on an older game side: False."""
    return (
        isinstance(st, dict) and bool(st.get("rend_lethal")) and not st.get("damage_prevented") and not stake_lethal(st)
    )


def rend_text(st: dict) -> str:
    """Faults7 review P12: the AT STAKE tail for the attacker's Rend after this hit (the Lua `rend`, `rend_lethal`)
    when the hit alone is not lethal; "" when the stakes carry no Rend."""
    r = st.get("rend")
    has = _number(r) and r > 0
    if stake_lethal(st) or not (has or rend_lethal(st)):
        return ""
    return (f", then Rend {_num(r)}" if has else ", then the attacker's Rend") + (
        " (LETHAL with the Rend)" if rend_lethal(st) else ""
    )


def _split_top(s: str) -> list[str]:
    """`s` split at ", " outside brackets (an [OPP] row's parts: "target: E2 (Sek'Takar, Scarred Arsonist)")."""
    out, depth, cur = [], 0, ""
    i = 0
    while i < len(s):
        ch = s[i]
        depth += ch == "("
        depth -= ch == ")"
        if depth == 0 and s.startswith(", ", i):
            out.append(cur)
            cur, i = "", i + 2
            continue
        cur += ch
        i += 1
    out.append(cur)
    return out


SLOT_OF = re.compile(r"\(for ([^()]+)\)\s*$")
CAST_PART = re.compile(r"^(?:action_choose_action -> |action_granted_\w+ -> )?cast (.+?)\s*$")
# round 18 (ruling 40; review15b R1, review15d R1 on Chaotic Impulse): every step that STARTS a cast, whatever its
# verb: the menu's "cast X" (also from another prompt: "chaotic_impulse -> cast X (revealed: X)"), "runefold X", the
# Runefold pick "plays from its discard X", Chaotic Impulse's "play (revealed: X)". Group 1 is the card.
WALK_START = re.compile(
    r"^(?:[\w:]+ -> )?(?:cast|runefold) (.+?)(?:\s*\(revealed: [^()]*\))?\s*$"
    r"|^runefold_pick -> plays from its discard (.+?)\s*$"
    r"|^[\w:]+ -> play \(revealed: ([^()]+)\)\s*$"
    # round 18c (review16d X2): a skill that plays a spell (Spell Recall) starts a cast walk at its menu step
    r"|^(?:[\w:]+ -> )?skill (Spell Recall)\s*$"
)
# round 18c (X2): the pickers through which such a verb chooses its card (the Lua side's CAST_PICKERS): their answer
# joins the held walk (a cancel there leaves nothing)
CAST_PICKER_PART = re.compile(r"^(?:action_select_skill_discard_spell|runefold_pick) -> ")
# round 18: the game side's structural mark on a cast walk's lines (the Lua contract): " {walk=N}" on a step or slot
# answer the other seat could read, " {walk=N played}" on the walk's played line (which comes FIRST: the game side
# pushes the steps after it). Python strips every mark before a line is printed.
RUNEFOLD_PART = re.compile(r"^((?:[\w:]+ -> )?)runefold (?!\().+$")  # (Lua's own "(a spell from its discard)" kept)


def _runefold_step(s: str) -> str:
    """Round 18 (the two-seat cast test, ruling 40): the other seat's Runefold menu step named a card ("runefold Twin
    Flames") its pick then did not play (it played Liastrum Stride): the pick line names the card, the menu step says
    the verb only."""
    if "runefold " not in s or not s.startswith("[OPP] "):
        return s
    mu = re.match(r"^(\[OPP\] [ME]\d+ \([^)]*\): )(.*)$", s)
    head, body = (mu.group(1), mu.group(2)) if mu else ("[OPP] ", s[6:])
    parts = _split_top(body) if mu else [body]
    parts = [RUNEFOLD_PART.sub(r"\1runefold (from its discard)", x) for x in parts]
    return head + ", ".join(parts)


def _kill_words(g: dict) -> str:
    """S270: a BEST SHOTS / GAINS row's kill chance; with Protection absorbers (the Lua `absorbers`) "kill X% while E4
    absorbs (Y% if not)"; with Caldera's Fist on the target (`fist` items) "with Caldera's Fist used (N items on E1; Y%
    if not)". Fix round 5 (the view builder's fields): `kill` is every defence together, `kill_unabsorbed` every one
    but Protection, `kill_nofist` every one but the Fist: each bracket leaves out only the defence it names."""
    k = f"kill {_num(g.get('kill') or 0)}%"
    ab = g.get("absorbers")
    if isinstance(ab, list) and ab:
        k += f" while {_join(ab)} {'absorbs' if len(ab) == 1 else 'absorb'}"
        if g.get("kill_unabsorbed") is not None:
            k += f" ({_num(g['kill_unabsorbed'])}% if not)"
    if g.get("fist") and g.get("kill_nofist") is not None:
        # S272 / fix round 4 (b3a_s4: "kill 100%" on E1 at hp 1, then Caldera's Fist took 2 off the hit twice): the
        # Lua `kill` counts the target's Caldera's Fist used (its owner destroys one of the target's `fist` items for
        # 2 fewer damage); `kill_nofist` is the figure if it is not
        n = g["fist"]
        k += (
            f" with Caldera's Fist used ({_num(n)} item{'s' if n != 1 else ''} on {g.get('target') or 'it'}; "
            f"{_num(g['kill_nofist'])}% if not)"
        )
    return k


def _draws_words(g: dict) -> str:
    """S292 (C1-c): what the attack draws (the Lua row's `draws`: retaliation, free hits, the kill plan's DRAWS words),
    with "LETHAL to the attacker" when the row's `draws_lethal` says so; "" when the row has none."""
    d = g.get("draws") if isinstance(g, dict) else None
    if not isinstance(d, str) or not d.strip():
        return ""
    return f"; DRAWS: {d.strip()}" + (" (LETHAL to the attacker)" if g.get("draws_lethal") else "")


def _gains_kill_words(g: dict) -> str:
    """A GAINS row's kill words (_kill_words). Fix round 5: the view builder prices Rend in every figure and no longer
    sends `rend_left_out`; an older view's flag says nothing (the figures it labels are the old ones)."""
    return _kill_words(g)


# the Lua AB.leaves_sole_husks text: "M1 leaves husk_6 (E2, E9 in claim range), ...: from there the enemy's claim there
# opens, +10 at the end phase (the enemy 5 -> 15) unless ..."
LEAVES_HUSK = re.compile(
    r"^\S+ leaves (?P<h>.+?), which it alone holds back now: from there (?P<who>the enemy's|your) claims? there opens?, "
    r"(?P<g>\+\d+) at the end phase \((?P<m>[^)]*)\)(?P<tail> unless another unit of (?:yours|theirs) denies (?:it|them) "
    r"then)?"
)


def _leaves_husk_words(g: dict) -> str:
    """Fix round 4 (h3a_s8; the Lua `leaves_husk`): the row's move takes its unit off a husk it alone holds back, in a
    few words with the mastery at stake ("; its move leaves husk_6 to the enemy's claim (E2, E9): +10 at the end phase
    (the enemy 5 -> 15)"); the Lua text as it is when its shape is not this one. "" without it."""
    t = g.get("leaves_husk")
    if not isinstance(t, str) or not t:
        return ""
    m = LEAVES_HUSK.match(t)
    if not m:
        return f"; LEAVES A HUSK: {t}"
    claim = "to the enemy's claim" if m.group("who") == "the enemy's" else "to your claim"
    hs = [re.sub(r" in claim range\)$", ")", h) for h in m.group("h").split("; ")]
    if len(hs) == 1:
        hs = re.sub(r"^(\S+) \(", lambda x: f"{x.group(1)} {claim} (", hs[0], count=1)
    else:
        # fix round 5 (review s4 D7): several husks, the claim said once for all of them
        hs = ", ".join(hs[:-1]) + f" and {hs[-1]} {claim}"
    return f"; its move leaves {hs}: {m.group('g')} at the end phase ({m.group('m')}){m.group('tail') or ''}"


def _move_to_words(g: dict) -> str:
    """S273 (the Lua `move_x` / `move_z`): the point a plan "after a move" moves its unit to (a Spirit Master's
    master included), " to (x,z)"; "" without it."""
    x, z = g.get("move_x"), g.get("move_z")
    return f" to ({_num(x)},{_num(z)})" if g.get("via") == "move" and _number(x) and _number(z) else ""


def _doomed_words(g: dict) -> str:
    """S273 (the Lua `doomed`, AB.pact_doomed): the target is the enemy a Pact of Demise now resolving defeats anyway
    once its ally's defeat completes (the row's expected gain is 0). "" without it."""
    return f"; Pact of Demise defeats {g['target']} anyway: attacking it gains nothing" if g.get("doomed") else ""


def _other_source(g: dict) -> str:
    """S267 (A3): the words of an attack row made by other means (the Lua side's `through` / `fang`): Spirit Master
    through a Spirit ally (1 AP each), Fang of the Damned's free attack (its bearer suffers 3 first)."""
    out = ""
    if g.get("through"):
        out += f" through {g['through']} with Spirit Master (1 AP each; 'skill Spirit Master on {g['through']}, {g['target']}')"
    if g.get("fang"):
        out += " (+1 free Fang of the Damned attack: it suffers 3 first)"
    return out


NO_VALID_TARGETS = re.compile(r"^No valid targets? for (.+?)\.?$")
WALK_MARK = re.compile(r"\s*\{walk=(\d+)( played)?\}")
REVEALED_TAG = re.compile(r"\s*\[revealed\]\s*$")
REFUSED_ANSWER = re.compile(r"^\[decision\] (\w+): .*asked again\.?$")
CAST_DONE = re.compile(r"^(?:\[(?:swift|spell)\] \S+(?: \((?:you|enemy)\))? casts (.+?)(?: \(\w+\))?(?: on .*)?$)")


def you_words(line: str, seat: str | None) -> str:
    """Round 13 (review10a T12(1)): the engine's seat colours in a line as this seat reads them, "Red (you)" and
    "Blue (enemy)" (the colour kept, so a line still matches the TTS chat); unchanged while the seat is unknown."""
    if seat not in SEAT_WORDS:
        return line
    mine = SEAT_WORDS[seat][0]
    other = next(w for k, (w, _) in SEAT_WORDS.items() if k != seat)
    return re.sub(
        r"\b(Red|Blue)\b(?! \((?:you|enemy)\))",
        lambda m: f"{m.group(1)} ({'you' if m.group(1) == mine else 'enemy' if m.group(1) == other else '?'})",
        line,
    )


# round 12b: the menus a step is played at (an option there is an action, never an optional answer) and the answer
# labels of optional reaction prompts (a step naming one when its prompt did not open is "not needed")
ACTION_TYPES = (
    "action_choose_action",
    "action_select_unit",
    "deploy_select",
    "deploy_place",
    "deploy_equip_select",
    "deploy_equip_target",
)
OPTIONAL_LABELS = {"do not distract": "distract", "distract": "distract"}
ACTION_VERB = re.compile(r"^(?:activate|move|shift|attack|charge|cast|skill|place|equip|end|targets?)\b|^\d+$", re.I)


# both players short at the same Refresh (owner ruling 2026-11-20, replacing R-S48-1's initiative tiebreak): one
# constant, so a new ruling changes one line
BOTH_SHORT_RULE = "the player with more mastery then wins, equal mastery is a draw"
STEPS_LINE = (
    "STEPS: 'move X,Z' | 'shift X,Z' | 'move toward <unit|husk|X,Z> [max N]' | 'move to reach E2 [ranged|melee]' | 'attack E2' | "
    "'charge E2' | 'cast <card> [on <unit> | at X,Z]' | 'skill <name> [on] <unit>' | 'end' (= the menu's 'end activation') | 'end all' (a move step "
    "ending in '!' goes through Hazardous terrain that would defeat the unit; a granted action takes the same "
    "attack / move / charge / shift / skill steps when its prompt lists them)"
)
# round 14: the view's internal diff keys (never printed): stats, shape keys, per-husk / carrier / roster entries
INTERNAL = ("s:", "k:", "hh:", "hk:", "cc:", "ck:", "ro:", "xp:", "sc:", "tr:")
# S275: the no-roll tail of an EXPOSURE unit line (Core._no_roll_tails), the words that mark it, and its strip
NR_TAIL = "; not in the kill %: "
NR_SAY = "could finish it with no roll"
NR_STRIP = re.compile(r"(; not in the kill %: |(?<=: no attack reaches it), but ).*$")
NR_GONE = "no attack reaches it"
# B2: the view's stop bar (lua AB.EXPOSURE_STOP_KILL): a carrier's / the Seeker's EXPOSURE line at it this round is
# never held
EXPOSURE_STOP_KILL = 0.10
# the this-round part of an EXPOSURE unit line (lua AB.exposure): "rest of this round: ..." (up to the next round's
# part), or "each of this round and their next activations: ..." when both parts have the same figures (raw, or as
# the agent reads it: "each of this round and next round (their next activations): ..."), and its plain figure
EXPO_NOW = re.compile(r"\b(?:rest of this round|each of this round and [^:]*?their next activations\)?(?: there)?): ")
EXPO_NEXT = re.compile(r";?\s*(?:next round \()?their next activations")
TOGETHER_KILL = re.compile(r"\btogether kill (\d+(?:\.\d+)?)%")


def _max_kill(text) -> float:
    """The kill chance THIS round of an EXPOSURE unit line, as a fraction: the first plain "together kill N%" of its
    this-round part (EXPO_NOW), the figure the Lua stop bar reads (a "with <card> (...)" condition's own figure after
    it, the next round's part, the husk clause and the no-roll tail after the figures are not it); 0 when the line
    has no this-round part. (Fix round, review B1 / S1: the "each of" form's figure came after the cut and read 0; a
    condition's figure counted.)"""
    t = str(text)
    m = EXPO_NOW.search(t)
    if not m:
        return 0.0
    part = t[m.end() :]
    if m.group(0).startswith("rest of"):
        part = EXPO_NEXT.split(part, 1)[0]
    k = TOGETHER_KILL.search(part)
    return float(k.group(1)) / 100 if k else 0.0


# S275: an own unit's "only denier" trait (AB.sole_denier's text), which gets the forced-movement tail
ONLY_DENIER = re.compile(r"^M\d+ is your only denier of ")
# efficiency pass (v43 player2: EXPOSURE, HUSKS, CARRIERS, RACE DEFEATS, DECK END / CLOCK 8% of the replies at reaction
# prompts): at these prompts inside the enemy's activation the board blocks below wait for the seat's next other
# reply, which diffs them against what the seat last saw (AT STAKE, the alarms, RACE, the units and EVENTS stay)
DEFER_AT = frozenset(
    (
        "swift_reaction",
        "andravons_protection",
        "damage_absorb",
        "retaliation_offer",
        "distract",
        "divine_retribution",
        "spell_immunity",
        "calderas_fist",
        "enforce_balance_discard",
        "concurrent_trigger_order",
        "concurrent_trigger_side",
    )
)
# S313 (P10): the swift windows that may open before an optional prompt a plan step names
SWIFT_WINDOWS = frozenset(("proactive_swift_window", "swift_reaction"))
DEFER_KEYS = frozenset(
    # S175: BEST SHOTS too (the seat's own attacks: held at a reaction prompt, shown at its next own decision)
    ("exposure", "husks", "k:husks_open", "carriers", "k:carriers", "race_defs", "deck_end", "clock", "best_shots")
)
DEFER_PREFIXES = ("xp:", "hh:", "hk:", "cc:", "ck:")


HEAD_PART = re.compile(r"^(you \(|enemy mastery|initiative |enemy swifts used|to activate this round)")


def head_delta(old: str, new: str) -> str:
    """Efficiency pass (v43 player2: the head line 9% of the replies, reprinted for one changed count): the round and
    phase, then only the parts that changed since the head line the seat last saw; the whole line at a new round or
    phase, or when a part came or went."""
    op, np_ = old.split(" | "), new.split(" | ")
    if not old or op[0] != np_[0]:
        return new

    def keyed(parts):
        out = {}
        for p in parts[1:]:
            m = HEAD_PART.match(p)
            if not m:
                return None
            out[m.group(1)] = p
        return out

    ko, kn = keyed(op), keyed(np_)
    if ko is None or kn is None or set(ko) != set(kn):
        return new
    ch = [p for k, p in kn.items() if ko[k] != p]
    if not ch or len(ch) == len(kn):
        return new
    return f"{np_[0]} | " + " | ".join(ch) + " (the other head facts: as before)"


def deferrable(k: str, lines: dict) -> bool:
    """A view key the reaction prompts defer (DEFER_KEYS); never a line carrying an alarm (the DECK CLOCK line holds
    the `!!! DECK` alarm and its own `!!!` mark)."""
    if not (k in DEFER_KEYS or k.startswith(DEFER_PREFIXES)):
        return False
    return "!!!" not in str(lines.get(k) or "")


# round 14: what moves with the units in a husk entry (a point, an inch distance): no reason to show it again
SHAPE = re.compile(r'\(-?[\d.]+,-?[\d.]+\)|-?\d+(?:\.\d+)?"')
# round 14 (review11a Y9): option labels that are the bot's fallback answers, never a real choice of the seat
DEAD_LABELS = ("first option", "first unit")
# round 14: a paid move shorter than this stops a 'move toward' step (the bridge's move stops use the same half inch)
TINY_MOVE = 0.5
# round 15 (review12c C6): prompt types the Lua side's PROMPT_WORDS word; PROMPT_HELP is their fallback
LUA_WORDED = ("molechs_augury", "runefold_pick", "pull_decision", "persist")
# Griza run 5 s10 (agent_trail DECISION #11-#12; verifier: per-option tags cost ~1,000 characters a menu): the Lua
# deploy_place options' `excludes` (listed points of another staged unit its base would overlap), each pair once
NOT_TOGETHER = "NOT TOGETHER (bases overlap): "
NOT_TOGETHER_MAX = 300


def not_together_line(opts: list) -> str | None:
    """ONE line for a menu whose options carry `excludes`: each pair of listed options once, under the lower code
    ("1 with 4,16,20; 2 with 16,18"), cut past NOT_TOGETHER_MAX characters with "(+N more pairs)"; None without pairs.
    (It replaces the old OVERLAPS line, read from a label form the Lua no longer emits.)"""
    codes = {str(o.get("code")) for o in opts if isinstance(o, dict)}
    pairs: set = set()
    for o in opts:
        if not isinstance(o, dict) or not isinstance(o.get("excludes"), list):
            continue
        for x in o["excludes"]:
            a, b = str(o.get("code")), str(x)
            if b in codes and a != b and a.isdigit() and b.isdigit():
                pairs.add(tuple(sorted((int(a), int(b)))))
    if not pairs:
        return None
    groups: dict = {}
    for a, b in sorted(pairs):
        groups.setdefault(a, []).append(b)
    parts, shown = [], 0
    for a, bs in groups.items():
        part = f"{a} with {','.join(str(b) for b in bs)}"
        if parts and len(NOT_TOGETHER) + len("; ".join([*parts, part])) > NOT_TOGETHER_MAX:
            break
        parts.append(part)
        shown += len(bs)
    rest = len(pairs) - shown
    more = f" (+{rest} more pair{'s' if rest != 1 else ''})" if rest else ""
    return NOT_TOGETHER + "; ".join(parts) + more


# round 14: 'end all', 'end all!', 'end all except M1, M4' (the '!' is read apart)
END_ALL = re.compile(r"^end all(?:\s+except\s+([me]\d+(?:\s*(?:,|\band\b)\s*[me]\d+)*))?\s*!?$", re.I)
HUSK_RULE = (
    'HUSK RULE: claim at the end phase within 1", unengaged, no enemy within 1"; a relic carrier or a Clumsy unit '
    "cannot claim; each husk gives one claim"
)
WIN_AT = 40
# S319: the deck end is "near" within this many rounds (game_plan.DECK_END_NEAR; the fallback when it is not installed)
DECK_END_NEAR = 2
# round 14 (review11c V2 / V3, review10d X3): the one rule every standing order keeps (Orders._guard)
GUARD_LINE = (
    "GUARD: no order answers alone a window where your relic carrier or Seeker is hit or targeted (unless the damage "
    "is known and not lethal), can be attacked by the unit activating, a lethal hit, or an absorb by a carrier / your "
    "Seeker / a unit the hit leaves at or under the same damage: you are woken with the facts and the order named; an "
    "order ending in '!' answers those too"
)
# round 14 (review11c V1): swifts the engine offers only at the quiet point after an event of this activation (a
# defeat, a unit card entering a discard): every such window wakes the seat. The Lua side names the event in each
# option's `trigger` ({kind, unit, text}) / the decision's `window_triggers`; these names and the text pattern are the
# fallback while it does not (a defeat leaves no line in the seat's event stream to read)
EVENT_SWIFTS = ("death undone", "ravenous swarm", "consume carcass")
EVENT_TEXT = re.compile(r"(?:defeated|entered a discard pile)(?: during)? this activation", re.I)


def prompt_key(d: dict) -> str:
    """S205 fix round (review F1): the key a prompt is known by here. Demand Spell's answer rides the engine's generic
    `optional_discard` (the view marks it `demand`): it is keyed "demand_spell", apart from the cast-cost offer (Syphon,
    Harvest), and no 'end all', standing order or routine answers it (a decline is the enemy's extra damage)."""
    ty = str(d.get("type") or "")
    if ty == "optional_discard" and d.get("demand"):
        return "demand_spell"
    # S206: Spellbreaker's offer rides the generic `ability_choice` (the view marks it `spellbreaker`); keyed apart so
    # it is helped and stopped on by name. Like Overwatch (declining is free) it is not NEVER_AUTO
    if ty == "ability_choice" and d.get("spellbreaker"):
        return "spellbreaker"
    # S207: Bloodboil's offer rides the generic `optional_discard` (the view marks it `bloodboil`); keyed apart so a
    # standing 'decline optional_discard' (meant for cast costs) never answers it. Declining is free: not NEVER_AUTO
    if ty == "optional_discard" and d.get("bloodboil"):
        return "bloodboil"
    # S222 fix round (R4): Whispers from the Epitaph's three steps ride the generic `ability_choice` (the view marks the
    # step); each has its own ASKED line. Lobotomy's any-seat pass opens a swift window on the seat's OWN activating
    # unit (the view's `activating.own`): keyed apart from a window an enemy opened
    if ty == "ability_choice" and d.get("whispers") in ("keep", "reveal", "discard"):
        return "whispers_" + str(d.get("whispers"))
    if ty == "swift_reaction" and isinstance(d.get("activating"), dict) and d["activating"].get("own"):
        return "own_activation_swift"
    # S224 fix round (F5): Expropriate's replay offer (a generic `ability_choice`) and Jonru's Mastercraft's "only that
    # ally / also others" question (a generic spell mode slot): the view marks each; each has its own ASKED line
    if ty == "ability_choice" and d.get("expropriate"):
        return "expropriate_replay"
    if ty == "action_select_spell_slot_mode" and d.get("mastercraft_mode"):
        return "mastercraft_mode"
    return ty


# S205 fix round (review F1): prompt keys the bridge never answers by itself (the agent always decides)
# (2026-12-23) agent_plan: the table's planning step (game_plan.STEP_TYPE): one option, never answered for the agent
NEVER_AUTO = ("demand_spell", "agent_plan")


def swift_trigger(o: dict, d: dict | None = None) -> str | None:
    """Round 14 (V1): why a card offered at a quiet point is castable NOW (an event of this activation), or None for
    a card castable at any quiet moment: the option's `trigger`, the decision's `window_triggers` entry for it, else
    the fallback (EVENT_SWIFTS, or the card text's 'defeated this activation' / 'entered a discard pile during this
    activation')."""
    card = str(o.get("card") or "")
    tr = o.get("trigger")
    if not tr and isinstance(d, dict):
        wt = d.get("window_triggers")
        if isinstance(wt, dict):
            wt = [dict(v, card=k) if isinstance(v, dict) else {"card": k, "text": str(v)} for k, v in wt.items()]
        for t in wt if isinstance(wt, list) else []:
            if isinstance(t, dict) and str(t.get("card") or "").lower() == card.lower():
                tr = t
    if isinstance(tr, dict) and tr:
        return str(tr.get("text") or tr.get("kind") or "an event this activation")
    if isinstance(tr, str) and tr:
        return tr
    if card.lower() in EVENT_SWIFTS or EVENT_TEXT.search(str(o.get("text") or "")):
        return "castable only after an event of this activation (its text: a defeat or a unit card discarded)"
    return None


# a cast / skill step: 'cast <card> [on|at <unit | X,Z>]', 'skill <name> M9' (the menu's own label form, a unit id
# after the name, with or without its card name in brackets), and a final '!' (cast anyway)
# (round 10: several unit ids for a multi-target skill, 'skill Spirit Master M5, E6' / 'skill Sweep on E1, E2')
CAST_STEP = re.compile(
    r"^(cast|skill)\s+(.+?)(?:\s+(?:on|at)\s+(.+?)|\s+([me]\d+(?:(?:\s*,\s*|\s+)[me]\d+)*)(?:\s*\([^)]*\))?)?\s*!?$",
    re.I,
)

# S292 (H1: the handbook reply over 29,000 characters): syntax blocks moved out of HANDBOOK.md, each shown once, the
# first time the prompt (or the reply) that needs it appears; the handbook keeps a one-line pointer to each
HELP_DEPLOY = (
    'Deploying: `"place X,Z"` or `"place near M3"` (a free legal point beside M3; `place near` fails when '
    'there is none and names your units that have one); `"place <card> near M3"`, `"place <card> X,Z"`, '
    '`"place <card>@(X,Z)"` place another staged unit (`"place Knight (staged 2) near M3"`). Listed points '
    "are legal; a typed point says its facts and stops when they are flagged (`!`). `NOT TOGETHER` pairs listed"
    " points whose bases overlap. `done` while placing returns every unplaced staged unit to hand (echo "
    "refunded), then opens the item step when an item or a swap can be played. A "
    'unit deployed within 1" of an enemy is engaged at once (rulebook p9); an Ambush unit may deploy wholly '
    "inside Concealing terrain (FAQ p18). The initiative player picks who deploys first (`I deploy first`), "
    "then the first activator (`I go first`): a unit you deploy can be attacked before it acts."
)
HELP_ITEMS = (
    "Items: Deploy phase, on a unit deployed now or an unengaged one. Call to Arms also needs an unengaged "
    "bearer; Barter may equip an engaged one. `swap attachments` (deploy prompt): two unengaged allies within"
    ' 1" swap or hand over items and relics, each attachment once a deploy phase (1 item + 1 relic; Man-at-'
    "Arms 2 items): move a relic off a wounded or exposed carrier."
)
HELP_END_ALL = (
    '`"end all"` ends this and every remaining activation of yours this round. It stops when the enemy acts '
    "against you, BEFORE a unit that can still attack, charge, or move and attack, at the deck alarm's kills "
    "and at a unit whose one defeat takes the enemy to 40+ (`end!`); `end all!` ends every unit regardless. "
    "It declines an optional prompt it opened (Necrophage); `end all!` declines those that score nothing. "
    "`end all except M1` (or `except M1, M4`) leaves those units. In a two-agent game it waits through the "
    "enemy's activations (`'end all' is waiting`: your next `wait_for_turn` goes on with it); `end all!` "
    "stops only at a defeat, mastery, or damage to a carrier or your Seeker. A plan plays one activation: "
    "steps after an `end` are dropped (listed), except that `end` directly followed by `end all` (or `end "
    "all!`) ends this unit even with a legal attack, then the others."
)
HELP_GRANT = (
    "A granted action (the prompt names it and its AP budget) takes attacks, moves and the listed skills: ONE"
    ' action up to the budget; Entrap the Mind a balance across actions. A grant of "an action that costs up '
    'to 2 AP" (Unstoppable Rush, Last Wail), and Entrap the Mind as its first action, may also charge '
    '(`"charge E2"`) or shift (`"shift X,Z"`: within SPD on a clear straight line, no free hits) for the '
    "whole 2 AP. The same refused answer a fourth time ends the grant."
)
HELP_TARGETS = (
    'A position or granted-move prompt takes `"at X,Z"`, `"X,Z"` or a listed option; a multi-target prompt '
    '`"targets E1, E2"` (fewer allowed). `"skill Onslaught on E6"` makes all three attacks at E6, `on E6, E7`'
    ' one at each (repeat a target for more); `"skill Spirit Master on M5, E6"` and `"skill Sweep on E1, E2"`'
    " take two units; a two-target card takes both in its order (the handbook's example). `\"cast <card> on "
    'M2"` / `"skill Heal M9"` answer a target prompt; target prompts are never answered for you. A cast whose'
    " grant its target cannot use, whose benefit needs an attack not legal now, or whose area hits your "
    "carrier or Seeker stops (`!` casts). A COULD line is what a public effect in view would allow; a skill "
    "step that would do nothing is refused unsent (`!`)."
)
HELP_ORDERS = (
    "Standing orders (`orders`) answer reactions without waking you: `absorb never | always | if prevents "
    "defeat | if saves N on cost M`, `absorb with M10` (that absorber absorbs), `absorb never except M10`, "
    "`andravon never | if prevents defeat | if saves N` (discards your cheapest card), `swift <card> vs "
    "seeker | carrier | any [M3]` (reaction windows; casts it for you), `swift <card> if lethal | carrier | "
    "seeker | dmg>=N` (asks you only when one holds, else declines), `swift <card> when <unit | seeker | "
    "carrier | any> activates [and can attack <M3 | seeker | carrier | any>]` (activation-start windows such "
    'as Dreadheart\'s Presence; casts it for you; "can attack" includes after a move or charge), `swift <card>'
    " at quiet points` (a quiet point is passed for you unless such an order names a card offered, an event "
    "made one castable (TRIGGERED), your Seeker or a carrier lost health this activation, the unit activating"
    " can attack one at half health or less or with a 10% kill chance, or a unit whose defeat takes the enemy"
    " to 40 or a sole denier, or damage with no roll can defeat your Seeker or a carrier this round: a `QUIET"
    " POINT` line, once an activation for those units; `QUIET POINTS` names the cards passed, once a round; "
    "Somber Surrender, with no trigger, is offered ONLY at quiet points in the enemy's activation; in yours, on "
    "your unit's menu), `reserve N` (echo a swift may not "
    "go below), `retaliate always | never [M3]`, `push max | none`, `claim first | second`, `legacy <prompt> "
    "never | always`, `decline <prompt> always` (any optional prompt by type, e.g. `decline necrophage "
    "always`), `swift <card> never`, `decline swifts`, `swift <card> only after attacks` / `only when a unit "
    "of mine is targeted`, `clear`. One text, one order per line (or `;` `,`); a new order replaces one of "
    "the same kind; each `orders` reply lists them. A swift window is answered only when the orders name "
    "every swift offered (or `decline swifts`). An uncovered prompt wakes you, and so does a lethal hit that "
    "takes either side to 40 or changes who leads at 40. The GUARD: no order declines alone a window where "
    "your carrier or Seeker is hit, targeted or attackable by the unit activating, or a lethal hit, nor "
    "absorbs with a carrier, your Seeker or a unit the hit leaves at or under the same damage: you get an "
    "`ORDER HELD` line (`!` on an order answers those too). Quiet-making: `decline soul_tethering always` (or"
    " everkeep_reliquary, spell_immunity, calderas_fist). No orders: every choice wakes you but the quiet "
    "points above."
)
# the prompt types whose first ASKED line carries one of them (Core._decision_text)
PROMPT_HELP_MORE = {
    # S292 fix round (C9: the first-activator sentence came after deploy_order had asked who deploys first): the
    # first deploy prompt of any kind
    "deploy_order": HELP_DEPLOY,
    "deploy_select": HELP_DEPLOY,
    "deploy_place": HELP_DEPLOY,
    "deploy_equip_select": HELP_ITEMS,
    "action_granted_ap_choose": HELP_GRANT,
    "action_granted_choose": HELP_GRANT,
    "action_select_spell_target": HELP_TARGETS,
    "action_select_skill_target": HELP_TARGETS,
    "action_select_spell_slot_position": HELP_TARGETS,
    "action_select_skill_position": HELP_TARGETS,
    "action_granted_move": HELP_TARGETS,
}

# one line per prompt: what is being asked (the card a prompt names is quoted from the card data below it)
PROMPT_HELP = {
    "action_choose_action": "your unit's action: move / shift / attack / charge / cast / skill / end (AP cost shown)",
    "action_select_unit": "choose which of your units activates now (every unit activates once a round)",
    "action_first_activator": "you may activate first this round or defer to the opponent",
    "action_select_spell_target": "choose the target(s) of the spell you are casting",
    "action_select_skill_target": "choose the target of the skill you are using",
    "action_select_spell_slot_position": "choose the point the spell is cast at",
    # round 18 (review15d T6: Teleport's prompt had no ASKED line and no grammar)
    "action_select_skill_position": "choose the point the skill puts the unit at: a listed point, or any point 'at X,Z' "
    "(the engine judges it)",
    "action_select_spell_slot_mode": "choose how the spell resolves (its modes)",
    "action_granted_attack_target": "an effect grants a free attack: choose its target",
    "action_granted_move": "an effect grants a free move: choose where",
    "action_granted_choose": "an effect grants a free action: choose it",
    "action_granted_ap_choose": "an effect grants your unit an action worth its AP budget (one action unless the "
    "grant is a balance): attack a listed target, use a listed skill, 'move X,Z', a listed 'charge E2' or "
    "'shift X,Z' when the grant offers them, or 'end the grant' (end_granted) to give it up",
    "action_granted_charge_pick": "your granted charge landed in reach of several enemies: choose the one it attacks "
    "('charge E2'), or cancel to choose again",
    "deploy_order": "who deploys first this round",
    "deploy_select": "stage a unit from your hand (pay its echo) or finish staging ('done staging')",
    "deploy_place": "place the staged unit: a listed point, 'place X,Z' (fully inside your zone, or within 1\" and in "
    "line of effect of an unengaged own unit from an earlier round), 'place near M3' (the unit this prompt names) or "
    "'place <card> near M3' (another staged unit; 'place Knight (staged 2) near M3' for a card staged twice)",
    "deploy_equip_select": "equip an item from your hand on a unit (pay its echo), 'swap attachments' when listed, "
    "or done",
    "deploy_equip_target": "choose the unit that receives the item",
    # round 13b (engine S160, review10d X6): the attachment swap's two pickers
    "deploy_swap_source": "attachment swap: choose the first unit (its items and relics are listed), or cancel",
    "deploy_swap_target": "attachment swap: choose the ally that takes the one attachment (no free slot: it gives one of the same kind back), or cancel",
    "relic_claim": "a unit at a husk claims a relic: choose which relic (texts below); the relic gives 10 "
    "mastery and its effect; 'claim deck' takes the top of the relic deck unseen; a husk gives one claim only",
    # review9 B11: FAQ CHAOTIC IMPULSE "do I still need to spend echo to play it? A: Yes."
    # round 12c: an unplayed spell stays on top of the deck (owner ruling 2026-11-15; the Lua prompt says so too)
    "chaotic_impulse": "Chaotic Impulse revealed the spell named below from the top of your deck: play it paying its "
    "echo, or it stays on top of your deck",
    "liastrum_transmuter": "Liastrum Transmuter (legacy): play a spell from your hand for 2 echo less (the spells it "
    "allows are listed), or decline (nothing spent)",
    "distract": "Distract: exhaust your unit to make the hit a critical graze (a unit that has not activated this "
    "round is exhausted and loses its activation), or do not distract",
    "call_the_fallen": "Call the Fallen: take a basic or elite Fallen unit from your deck (searched, revealed, added to "
    "your hand: one card off your deck), or decline",
    # S292 (A3): the card's window is every attack ("performing attacks or being attacked"): the order that quiets it
    "calderas_fist": "Caldera's Fist: destroy the named item on your unit to make this attack deal 2 more or 2 fewer "
    "damage (the attack and damage are shown), or decline (it is asked at every attack your unit makes or takes; the "
    "order 'decline calderas_fist always' stops it waking you)",
    # round 14 (review11d Q14): the discarded card's own text does not apply (a discarded Shield prevents 3, not 10)
    "andravons_protection": "Andravon's Protection (legacy): discard a card from your hand to prevent up to 3 of the "
    "damage about to hit your unit (any card prevents 3: a discarded swift gives up its own cast), or decline",
    # S260 (fault 9): the legacy fires on a FULL prevention ("Whenever you fully prevent the damage that would be dealt
    # by an enemy attack against an ally you own, that ally may perform an attack against that enemy"): no damage taken
    "divine_retribution": "Divine Retribution (legacy): you fully prevented an enemy attack's damage: your unit may "
    "attack that enemy, or decline",
    # round 16 (review13c G6, ruling 37): every bid card is banished whoever wins (rules, Bidding Mechanic); an
    # unopposed bid wins (rules 4.1)
    "initiative_bid_challenger": "bid a card face-down for initiative this round, or pass (you keep your card and the "
    "holder keeps initiative). A bid COSTS the card: it is banished whether you win or lose; if the holder does not "
    "contest, your bid wins",
    "initiative_bid_holder": "you hold initiative: contest the opponent's bid with a card (your card is banished "
    "whether you win or lose, the challenger's too), or 'pass the bid' (you keep your card; the challenger then "
    "takes initiative)",
    "setup_bid": "bid a card for the choice of deployment zone or initiative in round 1 (no pass: both players bid "
    "one card, rules 3.7; the cheapest card is the low bid)",
    "setup_bid_choice": "you won the setup bid: take the deployment zone choice or the initiative",
    "deployment_zone_choice": "choose your deployment corner",
    "mulligan": "keep your opening hand or redraw it",
    # S292 (A39): two absorbers are asked in turn
    "damage_absorb": "a unit may absorb the damage aimed at an ally (Protection / Martyr): choose or decline (with "
    "two absorbers in reach, a decline asks the next one)",
    # S292 (A27, 084_p2: raw JSON options and no ASKED line); lua/cards.lua SKILL_DB["Death's Whisper"]
    "deaths_whisper": "Death's Whisper: 'Whenever a unit within 6 inches of this unit is defeated, look at the top card "
    "of your deck. You may place it on the bottom of your deck.' (bottom: it goes under your deck; top: it stays "
    "your next draw)",
    "knockback_decision": "push the target back (Knockback): choose the distance, up to the skill's level",
    # review9b N22: the text and its cost as facts (the old "Pays when ..." was advice)
    "relentless_surge": "Relentless Surge (legacy): 'Whenever you activate an ally you own, you may discard a card. If "
    "you do, that ally moves up to 3 inches.' (a card from your hand for a free move of up to 3\"; the order "
    "'legacy relentless_surge never' stops it waking you)",
    "swift_reaction": "a swift reaction window (an enemy action on the unit AT STAKE): cast a swift from your hand "
    "(echo shown) or decline",
    # review9b N20(4): a retaliation is also drawn by a move away, a charge or a ranged attack (rules 6.6)
    "retaliation_offer": "your unit may retaliate (rules 6.6: an engaged enemy moves, charges, shoots or uses an "
    "ability that provokes it; or a Counterattack / Riposte): a 0-AP melee attack on it, or decline",
    # round 14 (review11c V12; rules 4.4: the players alternate claims, the first claimer picks first from the
    # face-up relics)
    "end_phase_claim_order": "you hold initiative: claim relics first or second at this end phase (the players "
    "alternate claims; the first claimer picks first from the face-up relic display)",
    # round 14 (review11c V14, review11d Q9)
    "spell_immunity": "Spell Immunity: your unit may ignore this spell (yours too: 'do not ignore' keeps a spell of "
    "yours; the order 'decline spell_immunity always' answers 'do not ignore')",
    "soul_tethering": "Soul Tethering (legacy): 'Once per activation, you may choose a basic Fallen ally you own and "
    "discard a basic Fallen unit. If you do, the chosen ally gains any one of the discarded unit's abilities until the "
    "end of the activation.' (the order 'decline soul_tethering always' stops it waking you)",
    "everkeep_reliquary": "Everkeep Reliquary: trade it for a relic of the display (no mastery: you give up its +2 "
    "ACC / +2 DEF for the new relic), or pass (the order 'decline everkeep_reliquary always' passes every one)",
    # round 12c: prompts the engine used to answer for a console seat with the bot's own pick (the seat is remote now)
    "enforce_balance_discard": "Enforce Balance (the enemy's swift): choose the card you discard (one per answer)",
    # S256: the standing answer of _auto_rule (every trigger but one declined by an order: answered for you)
    "concurrent_trigger_order": "your abilities triggered at the same time: choose the one that resolves next (with "
    "Relentless Surge in it, 'legacy relentless_surge never' settles it too: the other trigger goes first)",
    "concurrent_trigger_side": "abilities of both sides triggered at once (you hold initiative): choose whose resolve "
    "first",
    # S290 (December 2026 FAQ p51)
    "defeat_effect_order": "one defeat triggered your effect and the enemy's (you hold initiative): choose whose "
    "resolves first",
    "essence_burst": "Essence Burst (legacy): choose the engaged enemy that suffers the healing spell's cost as damage",
    "soul_sacrifice": "Soul Sacrifice: pay this spell's cost with the bearer's health, or with echo",
    "catalyst": "Catalyst: exhaust the bearer to make this cast 2 echo cheaper, or do not",
    "convoke_fallen": "Convoke Fallen: replace your unit being defeated with a listed Fallen unit from your deck (one "
    "card off it), or decline",
    "necrophage": "Necrophage: banish a listed unit card from a discard pile to gain its abilities, or decline",
    "proactive_swift_window": "a quiet point or swift step: cast one listed swift now, or pass",
    # round 15 (review12c C6): remote-seat prompts that came with no ASKED
    "molechs_augury": "Molech's Augury (legacy) revealed the top card of your deck (named in ABOUT; not a spell): "
    "keep it on top (the next Augury reveals it again) or discard it (one card off your deck)",
    "runefold_pick": "Runefold Acquisition: pick a basic or elite spell from your discard to cast (its cost +1 echo, "
    "shown); it is banished after it resolves",
    "pull_decision": "your unit's Pull: choose the pull distance (each option says how far the target really moves)",
    # S292 (A22): what the survivor is left with
    "persist": "Persist: exhaust your unit to survive this lethal damage (a refreshed unit only; not against a "
    "defeat that is not damage), or do not persist. It survives on 1 health: no attack misses, so almost any hit or "
    "graze that is not reduced defeats it; a unit not yet activated this round loses its activation (Persist "
    "exhausts it)",
    "demand_confession_discard": "Demand Confession: choose the enemy card it discards",
    # round 17 (review14b K13(3): the prompt came with no ASKED)
    "jinx_discard": "Jinx (an enemy unit with Jinx was defeated) or your Legacy's Feverish Study (the refresh): choose "
    "the card from your hand you discard (it goes face up)",
    "triumvirate_refresh": "Triumvirate Liturgy: choose the exhausted ally it refreshes",
    # engine S200: the generic labelled-button choice (Stance: +N ACC or +N SPD until the activation ends)
    # S222 fix round (R4): Whispers from the Epitaph's steps (prompt_key) and Lobotomy's pass on your own activation
    "whispers_keep": "WHISPERS FROM THE EPITAPH (your spell): you look at the top X cards of your deck (X = your "
    "discard pile): add ONE to your hand (hidden from the enemy); the rest are shuffled into your deck",
    "whispers_reveal": "WHISPERS FROM THE EPITAPH (the enemy's spell): reveal cards from your hand, one per answer, "
    "until X are revealed (they become public); the enemy may then make you discard one of them",
    "whispers_discard": "WHISPERS FROM THE EPITAPH (your spell): the enemy revealed the listed cards; you may choose "
    "one for them to discard, or none",
    # S224 fix round (F5): Expropriate's replay offer and Jonru's Mastercraft's mode question (prompt_key)
    "expropriate_replay": "EXPROPRIATE (your swift): the spell named below is cancelled and back in its owner's "
    "discard pile; you may play it now without spending echo, with your own targets and choices (a channel does not "
    "count toward your channel limit; the enemy may answer it); it then goes back to its owner's discard pile. Send "
    "replay or decline",
    "mastercraft_mode": "JONRU'S MASTERCRAFT (your spell): the first ally is chosen; defeat only that ally, or also "
    'other allies you own within 3" of it (you pick them next; every ally defeated pays the enemy its cost in '
    "mastery and adds its cost to the unit you may then take from your deck)",
    "own_activation_swift": "YOUR OWN unit is being activated: a swift castable as any player's unit activates "
    "(Lobotomy: a non-Seeker ENEMY of your choice loses all its abilities until this activation ends) -- cast it or "
    "decline; your standing 'when ... activates' orders are about enemy activations and do not answer it",
    "ability_choice": "an ability of your unit asks you to choose one option (the source, the unit and each option's "
    "effect are below); send one listed option (an answer naming none is refused and asked again)",
    # engine S204: the generic optional discard (Syphon, Harvest), offered while a cast is being paid (Demand Spell's
    # answer rides the same type and is keyed "demand_spell" below)
    "optional_discard": "you may discard a card from your hand to make this cast cheaper (Syphon, Harvest: the "
    "source, the spell and the price are below; never the spell itself; the card goes only once the cast has paid); "
    "send a listed card, or decline",
    # S205 fix round (review F1): Demand Spell's answer, keyed apart (prompt_key); never answered for you
    "demand_spell": "DEMAND SPELL: an enemy unit's attack on your unit has rolled (the roll and the result are below); "
    "before its damage you may discard a SPELL from your hand: then it deals its damage, else that damage plus its "
    "extra damage (both totals are below). Send a listed spell, or decline (no order or 'end all' answers this for "
    "you)",
    "spellbreaker": "SPELLBREAKER: the enemy played a spell during the activation of its unit within reach of your "
    "Striga Hunter(s), and paid for it. You may exhaust one listed Hunter: it attacks that unit with +N POW; a hit or "
    "a critical hit cancels the spell (it does not resolve; its echo stays spent, the card is discarded), a graze "
    "does not and the Hunter stays exhausted. Each Hunter's odds are below. Send a Hunter, or decline (free)",
    # S207: Bloodboil's offer, keyed apart (prompt_key)
    "bloodboil": "BLOODBOIL (your Legacy): the enemy played a spell during the activation of its unit (named below). "
    "You may discard any card from your hand (public): then one of your listed allies makes a free melee attack on "
    "that unit (no POW bonus; the ally is not exhausted; the spell is not cancelled). Once per enemy activation, used "
    "only by a discard. Send a listed card, or decline (free; 'end all!' declines it)",
    "turn:placement": "place a piece of setup terrain or a husk: a listed point, or any point 'X,Z' (terrain: "
    "'X,Z yaw N'; the engine's placement check judges it, rules 3.2-3.3). Each player places 4 terrain pieces; "
    "'skip terrain' is listed only when no piece of yours fits, and only proposes to end terrain placement early: "
    "the opponent must agree (rules 3.2)",
}


def _join(x) -> str:
    if isinstance(x, list | tuple):
        return ", ".join(str(t) for t in x)
    return str(x)


def step_target(m: re.Match) -> str:
    """A CAST_STEP match's target: a unit id with its card name in brackets ('on M9 (Herald)') is the id; a point
    or anything else as written."""
    t = (m.group(3) or m.group(4) or "").strip()
    mu = re.match(r"^([me]\d+)\s*\(.*\)$", t, re.I)
    return mu.group(1) if mu else t


class ReachLeg(str):
    """The second leg of a 'move to reach E4' (after its free Dash leg), inserted into the plan: `reach_melee` is the
    melee target whose engagement at the landing was already judged (None: a ranged landing, or unknown)."""

    reach_melee: str | None = None


class KeptTarget(str):
    """S317 (triage7 A9): the unit a cast step named, kept across the cast's mode / card prompts (_mode_target_steps):
    sent only at the cast's target prompt; at any other prompt of the cast it is kept again, unsent."""


def step_targets(t: str | None) -> list[str]:
    """The unit ids a step's target names: 'E6' -> ['E6'], 'M5, E6' / 'M5 and E6' / 'M5 E6' -> ['M5', 'E6']; [] for a
    point or nothing."""
    parts = [x.strip().upper() for x in re.split(r"\s*,\s*|\s+and\s+|\s+", str(t or "").strip()) if x.strip()]
    return parts if parts and all(re.match(r"^[ME]\d+$", x) for x in parts) else []


def winner_now(mine: float, opp: float, win: float = WIN_AT) -> str | None:
    """Who wins if the round ended with these totals: "you", "enemy" or None (rules 10, Victory Conditions: 40+
    mastery ends the game at the end of the End Phase, the player with most mastery wins; a tie plays on)."""
    if max(mine, opp) < win or mine == opp:
        return None
    return "you" if mine > opp else "enemy"


def tokens(text: str) -> int:
    """A rough token count (characters / 4)."""
    return (len(text) + 3) // 4


def _num(v) -> str:
    if v is None:
        return "?"
    if isinstance(v, float):
        return f"{v:.1f}".rstrip("0").rstrip(".")
    return str(v)


def _rim(v) -> str:
    """Faults7 #10 (Griza n6p_s10: a 1.04" landing said "in claim range (1" rim to rim)"): a husk rim distance within
    0.1" of the 1" claim range to the hundredth (the engine allows 1.0 + 0.001), else as _num."""
    if isinstance(v, int | float) and not isinstance(v, bool) and abs(float(v) - 1.0) < 0.1:
        # (review P7) just past the bound (1.001-1.01) to the thousandth: an out-of-range rim never reads "1"
        return f"{float(v):.{3 if 1.001 < float(v) < 1.01 else 2}f}".rstrip("0").rstrip(".")
    return _num(v)


def _pt(v) -> str:
    """S190: a point's coordinate as the Lua side checked it (to the hundredth; _num rounds to a tenth)."""
    if isinstance(v, float):
        return f"{v:.2f}".rstrip("0").rstrip(".")
    return _num(v)


def _p4(v) -> str:
    """S294 (info faults, group 1): a point's coordinate as the Lua side judged a later leg of 'move toward X all' (to
    the ten-thousandth: the farthest legal point at the reach limit, rounded to a tenth, was past it)."""
    if isinstance(v, int | float) and not isinstance(v, bool):
        return f"{float(v):.4f}".rstrip("0").rstrip(".")
    return _num(v)


def _a(word: str) -> str:
    """S190 fix round (review M2: "a attack"): the word with its article."""
    return ("an " if str(word)[:1].lower() in "aeiou" else "a ") + str(word)


# S190 fix round (review M2): the prompts where an attack or a charge is itself chosen (agent_view.lua: the action menu,
# granted_options for the four granted-action prompts, action_charge_pick_target and its granted twin); every other
# prompt's rows are no attack or charge (kind_of: "answer", "target", ...)
CHOOSES_ATTACK = frozenset(
    {
        "action_choose_action",
        "action_granted_ap_choose",
        "action_granted_choose",
        "action_granted_move",
        "action_granted_attack_target",
        "action_charge_pick_target",
        "action_granted_charge_pick",
    }
)


def rules_text(topic: str = "") -> str:
    text = (ROOT / "docs" / "reference" / "game_rules.md").read_text(encoding="utf-8")
    if not topic:
        heads = re.findall(r"^#{2,3} .+$", text, re.M)
        return "Rule sections (call rules with a word from one, or a card / skill / relic name):\n" + "\n".join(heads)
    # round 14 (review11b Z9): a glossary term first ('rules nearby': "- **Nearby**: Within 1" and in LoE.")
    # round 16 (review13c section 9: 'rules nearby' 3.0K and 'rules push' 3.8K for a one-line answer): a glossary
    # term alone answers; the sections are capped; 'rules <word>!' gives the sections in full
    whole = topic.strip().endswith("!")
    t = topic.strip().rstrip("!").strip().lower()
    gloss = [
        ln.strip() for ln in text.splitlines() if re.match(r"^\s*[-*]\s+\*\*" + re.escape(t) + r"\*\*\s*:", ln, re.I)
    ]
    if gloss and not whole:
        return "\n".join(gloss) + f"\n(the rule sections that mention it: 'rules {t}!')"
    parts = re.split(r"(?m)^(?=#{2,3} )", text)
    idx = [k for k, p in enumerate(parts) if t in p.splitlines()[0].lower()] or [
        k for k, p in enumerate(parts) if t in p.lower()
    ]
    hits = []
    for k in idx[:2]:
        p = parts[k]
        if p.startswith("## ") and not p.strip().split("\n", 1)[1:]:
            # round 14 (Z9: 'rules Defeating' gave the bare heading): a level-2 heading with no body of its own
            # comes with its subsections
            j = k + 1
            while j < len(parts) and parts[j].startswith("### "):
                p += parts[j]
                j += 1
        hits.append(p)
    if not hits and not gloss:
        return f"No rule section mentions {topic!r}."
    out = "\n".join(gloss + hits)
    cap = 4000 if whole else 1500
    return out[:cap] + (
        (f"\n[... cut: 'rules {t}!' gives it all]" if not whole else "\n[...]") if len(out) > cap else ""
    )


_NAMES: list[str] | None = None


def known_names() -> list[str]:
    """Every card, skill and relic name in the static card data (data/: card_database.json with its cards' skills,
    skill_taxonomy.json, relic_card_id_to_name.json); public data, no game state."""
    global _NAMES
    if _NAMES is None:
        names: set[str] = set()
        data = ROOT / "data"
        try:
            for c in json.loads((data / "card_database.json").read_text(encoding="utf-8")).get("cards") or []:
                names.add(str(c.get("name")))
                names.update(str(s.get("name")) for s in c.get("skills") or [] if isinstance(s, dict))
        except (OSError, ValueError):
            pass
        for f in ("skill_taxonomy.json", "relic_card_id_to_name.json"):
            try:
                j = json.loads((data / f).read_text(encoding="utf-8"))
            except (OSError, ValueError):
                continue
            if f.startswith("skill"):
                names.update(str(k) for k in j)
            else:
                names.update(str(v) for k, v in j.items() if not str(k).startswith("_"))
        _NAMES = sorted(n for n in names if n and n != "None")
    return _NAMES


def names_starting(topic: str) -> list[str]:
    """The known names whose start is `topic` up to a word end ('Runefold' -> Runefold Acquisition, Runefold
    Gauntlet, Runefold Ward; 'Molech' -> Molech's Augury), any case."""
    t = topic.strip().lower()
    if not t:
        return []
    # Griza run 4 (item 19: an apostrophe breaks the pilot's shell): a name may be given without its apostrophes
    t2 = t.replace("'", "")
    return [
        n
        for n in known_names()
        if re.match(re.escape(t) + r"(?![\w])", n.lower())
        or re.match(re.escape(t2) + r"(?![\w])", n.lower().replace("'", ""))
    ]


# S267 (L): the twelve Seekers' keys by their Seeker card and their Legacy card (data/card_effect_tags.json "decks";
# the same table as agent_view.lua's AB.SEEKER_KEYS, which puts the key in the view)
SEEKER_CARDS = {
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


def seeker_key(name: str | None) -> str | None:
    """S267 (L): a Seeker key ("morrida") from a key, a Seeker card's or a Legacy card's full name ("Countess Morrida
    Umberland"), any case; None when no standard Seeker has it."""
    if not name:
        return None
    low = _seeker_norm(name)
    keys = set(SEEKER_CARDS.values())
    if low in keys:
        return low
    for card, key in SEEKER_CARDS.items():
        if _seeker_norm(card) == low:
            return key
    return SEEKER_ALIASES.get(low)


def _seeker_norm(name) -> str:
    """S269: a name as a person types it: case-free, apostrophes optional, spaces folded."""
    return re.sub(r"\s+", " ", str(name or "").strip().lower().replace("'", "").replace("’", ""))


def _seeker_aliases() -> dict:
    """S269 (owner's request: "In'Gor", "Mad Jonru", "Nar'Tak"): the short names of each Seeker card -- the part
    before the comma, its leading words ("Countess Morrida", lua/setup.lua's name) and each word of three letters or
    more -- that name exactly ONE Seeker; a short name two Seekers share is no alias (it never matches two sections)."""
    seen: dict = {}
    for card, key in SEEKER_CARDS.items():
        if card in SEEKER_LEGACIES:
            continue
        words = card.split(",")[0].split()
        lead = {_seeker_norm(" ".join(words[:i])) for i in range(1, len(words) + 1)}
        for a in lead | {_seeker_norm(w) for w in words if len(w) >= 3}:
            seen.setdefault(a, set()).add(key)
    return {a: next(iter(ks)) for a, ks in seen.items() if len(ks) == 1}


# the Legacy cards of SEEKER_CARDS (full names only: "Will of the Forge" gives no "will" alias)
SEEKER_LEGACIES = {
    "Will of the Forge",
    "Ihreniv",
    "Effigy of Chaos",
    "Malwat Cauldron",
    "Ark of Lamentation",
    "Soul-Stitcher",
    "Guise of the Videre",
    "Runefold Gauntlet",
    "Andravon",
    "Storm's Eye",
    "Heartlock",
}
SEEKER_ALIASES = _seeker_aliases()


LIVE_ONLY = "<!-- live-only -->"


def _drop_live_only(hb: str, live: bool) -> str:
    """S292 (H1): HANDBOOK.md's sections marked live-only (the marker on the line after the `## ` heading) are left
    out for a headless game (`live` False); the marker line itself is never shown."""
    out = []
    for p in re.split(r"(?m)^(?=## )", hb):
        lines = p.split("\n")
        marked = len(lines) > 1 and lines[0].startswith("## ") and lines[1].strip() == LIVE_ONLY
        if marked and not live:
            continue
        out.append("\n".join(x for x in lines if x.strip() != LIVE_ONLY))
    return "".join(out)


def handbook_text(
    seeker: str | None = None,
    strategy: bool | None = None,
    plan: bool | None = None,
    lessons: bool | None = None,
    live: bool | None = None,
    lookups: bool | None = None,
    tuned: bool | None = None,
) -> str:
    """The handbook for a Seeker. `plan` / `lessons` (None: the host's switches, game_plan_on / lessons_on) are one
    seat's own switches in a two-agent game with per-seat switches (seat_handbook_kw). S292 (H1): `live` False (a
    headless two-seat game) leaves out the live-only sections; None or True keeps them. S322: `lookups` (None: the
    host's switch, lookups_on) is one seat's own lookups switch (`serve --two-seats --lookups-seat`). S323: `tuned`
    True reads the Seeker's section from DECKS_TUNED.md when it has one (_deck_section), False the released DECKS.md;
    None (2026-12-26) the host's switch, tuned_guides_on (one seat's own: `serve --two-seats --guide-seat`)."""
    hb = _drop_live_only((HERE / "HANDBOOK.md").read_text(encoding="utf-8"), live is not False)
    key = seeker_key(seeker) or (_seeker_norm(seeker) if seeker else None)
    lk = lookups_on() if lookups is None else lookups
    if tuned is None:
        # the host's default: the tuned guide, except for a seat with the lookups on (its combo sheet is the home of
        # its combos there, and both together pass the reply cap: test_s292_handbook); `--guide-seat` still decides
        tuned = tuned_guides_on() and not lk
    p = _deck_section(key, tuned) if key else ""
    if p:
        hb += "\n\n" + p
        # the strategy layer: the Seeker's full notes after its deck guide (switch on, an entry for it)
        st = strategy_of(key) if (strategy_on() if strategy is None else strategy) else None
        if st and st.get("guide"):
            hb = hb.rstrip("\n") + "\n\n" + STRATEGY_HEAD + "\n" + "\n".join(st["guide"]) + "\n"
    if lk:
        # the lookups' help (docs/dev/agent_lookups.md): only with the switch on, so the handbook is unchanged while off
        hb += lookups_help()
    # the game plan's and the lessons' help (docs/dev/agent_game_plan.md): "" while both switches are off; joined
    # with one blank line before it
    ph = plan_help(plan, lessons)
    return hb.rstrip("\n") + "\n" + ph if ph else hb


# S323: the tuned deck guides: the released sections of some Seekers (eight today) with a "Signature combos
# (how to carry them out; suggestions ...)" block; a Seeker it does not hold reads DECKS.md. An evaluation arm until
# 2026-12-26; since then read by default (owner's decision: the blocks are suggestions, never orders). The host-wide
# off switch: AGENT_BRIDGE_TUNED_GUIDES=0 (`serve --released-guides`, `mcp_server.py --released-guides`); one seat's
# own in a two-agent game: `serve --two-seats --guide-seat`.
DECKS_TUNED = "DECKS_TUNED.md"


def tuned_guides_on() -> bool:
    """The tuned deck guides' switch: ON unless AGENT_BRIDGE_TUNED_GUIDES=0 (`serve --released-guides`,
    `mcp_server.py --released-guides`); read at each call."""
    return os.environ.get("AGENT_BRIDGE_TUNED_GUIDES") != "0"


def _deck_section(key: str | None, tuned: bool | None = None) -> str:
    """The Seeker's section ("## <key>" exactly; S269: never a prefix) of DECKS_TUNED.md when `tuned` and it has
    one, else of DECKS.md; "" when there is none. `tuned` None: the host's switch (tuned_guides_on)."""
    if tuned is None:
        tuned = tuned_guides_on()
    for name in (DECKS_TUNED, "DECKS.md") if tuned else ("DECKS.md",):
        f = HERE / name
        if not key or not f.exists():
            continue
        for p in re.split(r"(?m)^(?=## )", f.read_text(encoding="utf-8")):
            if p.split("\n", 1)[0].strip().lower() == "## " + key:
                return p
    return ""


_HB_RAW: str | None = None


def _handbook_raw() -> str:
    """HANDBOOK.md as written (the game plan's copy check reads it; read once)."""
    global _HB_RAW
    if _HB_RAW is None:
        try:
            _HB_RAW = (HERE / "HANDBOOK.md").read_text(encoding="utf-8")
        except OSError:
            _HB_RAW = ""
    return _HB_RAW


def _deck_guide(seeker: str | None, tuned: bool | None = None) -> str:
    """The Seeker's DECKS.md section ("" when there is none); S323: `tuned`, its DECKS_TUNED.md section when it has
    one (the same section the seat's handbook shows); None: the host's switch (tuned_guides_on)."""
    key = seeker_key(seeker) or (_seeker_norm(seeker) if seeker else None)
    return _deck_section(key, tuned)


def decks_text() -> str:
    """DECKS.md as served whole (mcp_server.py's `malediction://decks` resource): with the tuned guides on
    (tuned_guides_on), each Seeker's section that DECKS_TUNED.md holds is replaced by its tuned section; off, DECKS.md
    byte for byte."""
    text = (HERE / "DECKS.md").read_text(encoding="utf-8")
    if not tuned_guides_on():
        return text
    out = []
    for p in re.split(r"(?m)^(?=## )", text):
        head = p.split("\n", 1)[0].strip().lower()
        t = _deck_section(head[3:].strip(), True) if head.startswith("## ") else ""
        # the tuned section in place, with the released section's own trailing newlines (the next heading's spacing)
        out.append(t.rstrip("\n") + p[len(p.rstrip("\n")) :] if t else p)
    return "".join(out)


def seat_handbook_kw(core) -> dict:
    """The handbook's switches for one seat: {} (the host's switches, as before) unless the seat's Core was given its
    own (Core.set_seat_switches: `serve --two-seats --game-plan-seat / --lessons-seat`), then that seat's."""
    # S292 (H1): a headless two-seat game has no live TTS table: its handbook leaves the live-only sections out
    live = {"live": False} if core is not None and getattr(core, "two_seat", False) is True else {}
    if core is None or not getattr(core, "seat_switched", False):
        return live
    # S322: the seat's own lookups switch when the host gave it one (--lookups-seat); else the host's, as before
    lk = getattr(core, "lookups_switch", None)
    # S323: the seat's own deck guide switch when the host gave it one (--guide-seat); else no key (the host's switch,
    # tuned_guides_on: since 2026-12-26 the tuned guide unless switched off)
    gd = getattr(core, "guide_switch", None)
    return {
        "plan": bool(core.plan_switch),
        "lessons": bool(core.lessons_switch),
        **({"lookups": bool(lk)} if lk is not None else {}),
        **({"tuned": bool(gd)} if gd is not None else {}),
        **live,
    }


# ---------------------------------------------------------------------------------------------- the lookups
# docs/dev/agent_lookups.md. Two lookups the agent calls itself: `threats deck` and `threats <own unit>` (threats.py:
# the enemy's deck by effect class, and what could punish one own unit this round) and `combos` (combos.py: a short
# sheet for the Seeker played). OFF by default; AGENT_BRIDGE_LOOKUPS=1, `serve --lookups` or `mcp_server.py --lookups`
# turns them on. While off every reply is today's. While on the old answers stay as they were (bare `threats`,
# `threats <enemy unit>`, `combos <unit>`); added: `threats deck`, the class view before the old answer of
# `threats <own unit>`, the sheet for bare `combos`, ONE start line, the pointer hint (LOOKUP_HINT_ROWS:
# threats_lookup, under the hints' limits) and the counts in `summary`.
POINTER_PREFIX = "LOOKUP: "
START_PREFIX = "LOOKUPS AVAILABLE: "
THREATS_START = (
    START_PREFIX + "`threats deck` lists what the enemy's cards can still do, by effect; `threats <your unit>` adds "
    "what could punish that unit this round."
)
# the line bare `threats` ends with while the switch is on (its old answer above it, unchanged)
THREATS_DECK_TAIL = "(`threats deck`: what the enemy's cards can still do, by effect)"
# the lines the switch adds to a view reply: the start line and the pointer
LOOKUP_START_PREFIXES = (POINTER_PREFIX, START_PREFIX)
LOOKUPS_HELP_HEAD = "## Lookups (call them when they help)"
# the call counts per form (summary.lookup_calls): each form answered / refused (a bad argument, nothing to read) /
# failed (an error, answered as the switch off does); the old forms are counted too, with the switch on or off, so
# the arms of an experiment compare
LOOKUP_FORMS = ("threats deck", "threats <own unit>", "combos", "threats", "threats <enemy unit>", "combos <unit>")
LOOKUP_OUTCOMES = ("answered", "refused", "failed")


def lookups_on() -> bool:
    """The lookups' switch: OFF unless AGENT_BRIDGE_LOOKUPS=1 (`serve --lookups`, `mcp_server.py --lookups`)."""
    return os.environ.get("AGENT_BRIDGE_LOOKUPS") == "1"


def lookups_help() -> str:
    """The handbook's lookups section (appended only while the switch is on)."""
    return (
        f"\n\n{LOOKUPS_HELP_HEAD}\n"
        "- `threats` and `threats <enemy unit>` answer as above. Added while the lookups are on:\n"
        "- `threats deck`: what the enemy's cards can still do, by effect (removal without damage, damage without a "
        "roll, forced movement, exhausting a unit, extra attacks and refreshes, cancels a spell, reach after a move, "
        "healing, cards coming back), with the copies "
        "still possible and each card's echo cost. Public only: its printed list less what is on the table and in its "
        "face-up piles; never its hand.\n"
        "- `threats <your unit>`: what could punish that unit this round (what the enemy can pay for now, its own "
        "defences, what depends on where units stand), what only later, then the answer above for that unit.\n"
        "- `combos`: a short sheet on how to play your Seeker, when there is one. `combos <unit>`: as above.\n"
        "- A `LOOKUP:` line names `threats <your unit>` when it may change your choice for that unit.\n"
    )


def _lookup_module(name: str):
    """threats.py or combos.py, imported when first needed; None when the install does not hold it (the Claude Desktop
    bundle, scripts/build_mcpb.py, ships a fixed file list): the lookups then answer as the switch off does."""
    import importlib

    try:
        return importlib.import_module(name)
    except ImportError:
        return None


def _combos_module():
    """combos.py (the `combos` sheets), or None."""
    return _lookup_module("combos")


# ---------------------------------------------------------------------------------------------- the game plan, lessons
# docs/dev/agent_game_plan.md. The agent writes its own plan (`plan write / amend`, `plan material`; game_plan.py) and,
# after a game, a few lines on what decided it (`lessons write`, read back with `lessons`). Two switches, both OFF by
# default: AGENT_BRIDGE_GAME_PLAN=1 (`serve --game-plan`, `mcp_server.py --game-plan`) and AGENT_BRIDGE_LESSONS=1
# (`serve --lessons [--lessons-file PATH]`). While both are off nothing of it is read, asked or shown.
def game_plan_on() -> bool:
    """The game plan's switch: OFF unless AGENT_BRIDGE_GAME_PLAN=1."""
    return os.environ.get("AGENT_BRIDGE_GAME_PLAN") == "1"


def lessons_on() -> bool:
    """The lessons' switch: OFF unless AGENT_BRIDGE_LESSONS=1."""
    return os.environ.get("AGENT_BRIDGE_LESSONS") == "1"


def _game_plan_module():
    """game_plan.py, or None (an install without it answers the commands with "not installed")."""
    return _lookup_module("game_plan")


def _plan_rules_module():
    """plan_rules.py (the rule lines' checks), or None (an install without it checks no rule)."""
    return _lookup_module("plan_rules")


def _notes_module():
    """notes_view.py (S298: the mined notes, the enemy threat list, the game report), or None."""
    return _lookup_module("notes_view")


def fresh_notes_state() -> dict:
    """S298: one game's notes state: the plan-time block and the threat list said; the notes shown (ids); the `when`
    notes shown and still true; the withdrawals waiting for the next re-show (with the plan's check part) or the next
    decision; the live tags at the last look; the decision-time notes said; both decks' effect tags once known."""
    return {
        "block": False,
        "threats": False,
        "shown": [],
        "when_live": [],
        "withdrawn": [],
        "live": None,
        "at": [],
        "effects": None,
    }


# (2026-12-24) the parts of the game plan a seat with the switch on gets: the setup plan, the game plan, the round check
# and the rule checks (all four by default). A hidden ablation switch for later runs, AGENT_BRIDGE_PLAN_PARTS=setup,
# game,check,rules (any subset; unknown words are ignored); recorded in the trail's plan `start` row and the summary.
PLAN_PARTS = ("setup", "game", "check", "rules")


def plan_parts() -> frozenset:
    """The plan parts on (PLAN_PARTS, AGENT_BRIDGE_PLAN_PARTS; unset: all)."""
    raw = os.environ.get("AGENT_BRIDGE_PLAN_PARTS")
    if raw is None:
        return frozenset(PLAN_PARTS)
    return frozenset(w for w in re.split(r"[\s,]+", raw.strip().lower()) if w in PLAN_PARTS)


SHEET_HEAD = "YOUR SEEKER'S SHEET (once a game; `combos sheet` shows it again):"


def plan_help(plan: bool | None = None, lessons: bool | None = None) -> str:
    """The handbook's game plan / lessons section: "" while both switches are off (None: the host's switch)."""
    plan = game_plan_on() if plan is None else plan
    lessons = lessons_on() if lessons is None else lessons
    mod = _game_plan_module() if (plan or lessons) else None
    return mod.help_text(plan, lessons) if mod is not None else ""


# ---------------------------------------------------------------------------------------------- the strategy layer
# Per-Seeker notes to weigh, never orders (decks.py STRATEGY, written to STRATEGY.json): a round card once at the start
# of every round, the full notes in `handbook <seeker>`, and the per-Seeker hints (HINTS, group "seeker") a
# Seeker's entry lists. OFF by default (owner, 2026-12-19); switched on by AGENT_BRIDGE_STRATEGY=1 (`serve
# --strategy`): while off none of it is read or shown. The GENERAL hints (HINTS, group "general") are not part of
# the layer: they stay on whatever the switch says (AGENT_BRIDGE_HINTS_OFF=general turns them off).
STRATEGY_FILE = HERE / "STRATEGY.json"
STRATEGY_HEAD = "### Strategy notes (to weigh, not orders)"
STRATEGY_CARD = "STRATEGY NOTES (once a round): "
STRATEGY_NOTE = "NOTE: "
_STRATEGY: dict | None = None
_DIRECT: set | None = None
_TAGGED: set | None = None
_TAG_CARDS: dict | None = None
_CHOOSER: set | None = None
_CARD_TEXT: dict | None = None
_CARD_SKILLS: dict | None = None
_CARD_SKILL_LV: dict | None = None  # S310: {card: {skill: printed level}}
_CARD_COST: dict | None = None


def strategy_on() -> bool:
    """The switch: OFF unless AGENT_BRIDGE_STRATEGY=1 (`serve --strategy`, `mcp_server.py --strategy`; read at each
    call, so the flag sets it once). Owner decision 2026-12-19: a 40-game comparison showed the per-Seeker layer did
    not change the agent's play, so it is shown only when switched on. AGENT_BRIDGE_NO_STRATEGY and `--no-strategy`
    (the old switch) are accepted and change nothing."""
    return os.environ.get("AGENT_BRIDGE_STRATEGY") == "1"


def strategy_of(key: str | None) -> dict | None:
    """The strategy entry of Seeker `key` ({"card", "guide", "when"}), or None (no entry, no file)."""
    global _STRATEGY
    if _STRATEGY is None:
        try:
            _STRATEGY = json.loads(STRATEGY_FILE.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            _STRATEGY = {}
    e = _STRATEGY.get(str(key or "")) if key else None
    return e if isinstance(e, dict) else None


def direct_damage_cards() -> set:
    """The cards data/card_effect_tags.json tags `damage_direct` (damage with no attack roll), Legacies left out (no
    Legacy is drawn or discarded): the classification the decks' "good at" line already uses."""
    global _DIRECT, _TAGGED, _TAG_CARDS
    if _DIRECT is None:
        try:
            cards = json.loads((ROOT / "data" / "card_effect_tags.json").read_text(encoding="utf-8")).get("cards") or {}
        except (OSError, ValueError):
            cards = {}
        _TAGGED = set(cards)
        _TAG_CARDS = cards
        # a card whose effect its caster's OPPONENT chooses ("An opponent chooses an effect for you to resolve":
        # Dilemma of Fate) deals its damage only if the damaged side picks it: never damage the enemy "can deal" to it
        try:
            db = json.loads((ROOT / "data" / "card_database.json").read_text(encoding="utf-8")).get("cards") or []
        except (OSError, ValueError):
            db = []
        global _CHOOSER, _CARD_TEXT, _CARD_SKILLS, _CARD_SKILL_LV
        _CARD_TEXT = {str(c.get("name")): str(c.get("ability_text") or "") for c in db if isinstance(c, dict)}
        _CARD_SKILL_LV = {
            str(c.get("name")): {
                str(s.get("name")): int(s["level"]) if _number(s.get("level")) else 1
                for s in c.get("skills") or []
                if isinstance(s, dict)
            }
            for c in db
            if isinstance(c, dict)
        }
        _CARD_SKILLS = {
            str(c.get("name")): {str(s.get("name")) for s in c.get("skills") or [] if isinstance(s, dict)}
            for c in db
            if isinstance(c, dict)
        }
        global _CARD_COST
        _CARD_COST = {
            str(c.get("name")).lower(): c["echo_cost"]
            for c in db
            if isinstance(c, dict) and _number(c.get("echo_cost"))
        }
        chooser = {n for n, t in _CARD_TEXT.items() if re.search(r"\bAn opponent chooses\b", t)}
        _CHOOSER = chooser
        _DIRECT = {
            n
            for n, c in cards.items()
            if isinstance(c, dict)
            and "damage_direct" in (c.get("tags") or [])
            and c.get("type") != "legacy"
            and n not in chooser
        }
    return _DIRECT


def opponent_chooses_cards() -> set:
    """The cards whose effect the caster's opponent chooses ("An opponent chooses an effect for you to resolve")."""
    direct_damage_cards()
    return _CHOOSER or set()


# a spell that prevents damage, as its printed text says it ("Prevent up to 5 damage", "Prevent up to X damage")
_PREVENT_TEXT = re.compile(r"\b[Pp]revent (?:up to )?(?:\d+|X|all)\b[^.]*\bdamage\b")
# the cards the Lua standard-list fact counted ("... (2x Neutralizing Ward, 1x Runefold Ward), ...")
_STD_COUNTED = re.compile(r"cancels / preventions \(([^)]*)\)")


def spell_answer_kind(name: str) -> str | None:
    """S310 (triage5 class 10): what a spell card does against the other seat's spells, read from its printed text,
    never its name: "cancels a spell" (threats.py's cancel class: "cancel it", "ignore that spell", "spells cannot be
    played"), "prevents damage" (a "Prevent ... damage" text); None for any other card or a unit / item."""
    th = _lookup_module("threats")
    if th is None:
        return None
    c = th._db().get(str(name)) or {}
    if str(c.get("card_type")) not in ("swift", "channel"):
        return None
    if "cancel" in th.card_classes(str(name)):
        return "cancels a spell"
    if _PREVENT_TEXT.search(str(c.get("ability_text") or "")):
        return "prevents damage"
    return None


def std_list_with_left_out(line: str, deck: dict | None) -> str:
    """S310 (triage5 class 10, g014p1: "3 cancels / preventions (2x Neutralizing Ward, 1x Runefold Ward), 0 still to
    come" against a list with two Reversion and two Resonant Guard): the Lua fact (AB.standard_list_fact) counts two
    engine effect kinds only; the list's other cards that cancel a spell or prevent damage (spell_answer_kind) are
    named after it, with their printed copies, so "0 still to come" is not read as "no answer left". The line as it
    is when the list is unknown or holds none."""
    if not isinstance(deck, dict) or not deck:
        return line
    m = _STD_COUNTED.search(line)
    counted = {re.sub(r"^\s*\d+x\s+", "", p).strip().lower() for p in (m.group(1).split(",") if m else [])}
    more = []
    for name in sorted(deck):
        n = deck[name]
        if str(name).lower() in counted or not _number(n) or n <= 0:
            continue
        kind = spell_answer_kind(name)
        if kind:
            more.append(f"{int(n)}x {name} ({kind})")
    if not more:
        return line
    return f"{line}; not counted, also in the list: {', '.join(more)}"


def card_text_of(name: str) -> str:
    """A card's printed text (data/card_database.json ability_text), "" when it has none."""
    direct_damage_cards()
    return (_CARD_TEXT or {}).get(name, "")


_SKILL_TAX: dict | None = None
# the skill's own unit makes melee attacks: "This unit performs a melee attack", "... two separate melee attacks",
# "... up to three separate melee attacks" (Smite's printed "melee atack" too)
_OWN_MELEE_TEXT = re.compile(r"^This unit performs (?:a|an|two|three|up to \w+)(?: separate)? melee at+acks?\b")


def own_melee_skill_cost(name: str) -> int | None:
    """Faults7 review P3: the AP of a skill whose every printed level makes its OWN unit perform melee attacks only
    (data/skill_taxonomy.json: Wild Strike, Smite, Sweep, Onslaught); None when it is not one or it cannot be told
    (Spirit Master: another unit attacks; Bombardment: ranged; Discharge Spell: "an attack" of either kind)."""
    global _SKILL_TAX
    if _SKILL_TAX is None:
        try:
            _SKILL_TAX = json.loads((ROOT / "data" / "skill_taxonomy.json").read_text(encoding="utf-8"))
        except (OSError, ValueError):
            _SKILL_TAX = {}
    low = str(name or "").strip().lower()
    sk = next((v for k, v in (_SKILL_TAX or {}).items() if str(k).lower() == low), None)
    lv = sk.get("levels") if isinstance(sk, dict) else None
    if not isinstance(lv, dict) or not lv or not _number(sk.get("ap_cost")):
        return None
    if not all(_OWN_MELEE_TEXT.match(str(t)) and "ranged" not in str(t).lower() for t in lv.values()):
        return None
    return int(sk["ap_cost"])


def card_skill_level(name: str, skill: str) -> int | None:
    """S310: the level a card prints for a skill (data/card_database.json skills; 1 when it prints none), None when the
    card does not print the skill."""
    direct_damage_cards()
    return ((_CARD_SKILL_LV or {}).get(name) or {}).get(skill)


def card_skill_names(name: str) -> set:
    """The skill names a card prints (data/card_database.json skills), an empty set when it has none."""
    direct_damage_cards()
    return (_CARD_SKILLS or {}).get(name, set())


# a heal as a printed card says it ("An ally recovers 5 health", "Another ally recovers health equal to ...")
_HEAL_TEXT = re.compile(r"\brecovers?\b[^.]*\bhealth\b")


def heals_on_cast(name: str) -> bool:
    """The card heals when it resolves: data/card_effect_tags.json tags it `heal` AND its printed text makes a unit
    recover health, and its caster chooses the effect (not Dilemma of Fate). The tag alone is broader than a heal: it
    also covers returning a unit from the discard (Deadly Bargain: "return one unit from your discard to your hand";
    Death Undone), which heals nobody (fix round 4: heal_burst offered Deadly Bargain as Essence Burst's heal)."""
    direct_damage_cards()
    t = (_TAG_CARDS or {}).get(name) or {}
    return (
        "heal" in (t.get("tags") or [])
        and name not in opponent_chooses_cards()
        and bool(_HEAL_TEXT.search(card_text_of(name)))
    )


def declared_window_card(name: str) -> str | None:
    """The card's printed name when its only swift window is the declaration of an attack or of its target ("As an
    opponent declares an attack against an ally": Rush of Salvation; Shifting Winds), where the attack is not rolled
    yet and its damage is unknown; else None. `name` in any case."""
    direct_damage_cards()
    low = str(name or "").strip().lower()
    for n, t in (_CARD_TEXT or {}).items():
        if n.lower() == low:
            return n if re.match(r"As an opponent declares (?:an attack|the target of)", t) else None
    return None


def card_cost(name: str):
    """A card's printed echo cost (data/card_database.json echo_cost), any case; None when unknown."""
    direct_damage_cards()
    return (_CARD_COST or {}).get(str(name or "").strip().lower())


def tagged_cards() -> set:
    """Every card data/card_effect_tags.json classifies (the twelve standard decks' cards only): a card outside it is
    never counted by direct_damage_cards, so a count over such cards is a count of the tagged ones only."""
    direct_damage_cards()
    return _TAGGED or set()


# ---------------------------------------------------------------------------------------------- the hints
# docs/dev/agent_hints.md. ONE registry: every hint the bridge can add to a reply. Each is a fact about the position
# (never an order), computed by Core._hint_<name> from the view; it FIRES when it becomes true or gets worse, never on
# every reply while it stays true. Groups: GENERAL (every seat and Seeker; off only by AGENT_BRIDGE_HINTS_OFF=general
# or by name) and SEEKER (only when the seat's Seeker's STRATEGY entry lists it, and only with the strategy switch on,
# which is off by default).
# To disable one for good, delete its row (and its _hint_ function); at run time AGENT_BRIDGE_HINTS_OFF="a,b" (names,
# or the words general / seeker), `serve --hints-off a,b`.
class Hint(NamedTuple):
    name: str
    group: str  # "general" | "seeker"
    tier: str  # "early" (a round or two ahead) | "decision" (about the prompt in front of the agent)
    priority: int  # higher first; a relic carrier or Seeker dying, or the game ending at the next End Phase, ranks top
    cap_round: int  # lines per round at most
    cap_game: int  # lines per game at most
    precondition: str  # one sentence
    line: str  # the line's shape
    fields: str  # the view facts it reads
    why: str  # the loss it answers (the twenty recorded games)
    kind: str = "risk"  # "risk" (a loss to avoid) | "play" (a strong line of the deck, available now)


HINT_KINDS = ("risk", "play")
HINTS_PER_REPLY = 2
# per kind: a round, a game
HINTS_PER_ROUND = {"risk": 3, "play": 2}
HINTS_PER_GAME = {"risk": 12, "play": 8}
# (hint, the fact key's first part) of the facts that lose the game at the next End Phase: exempt from the per-round
# caps (fix round 4, triage faults3 #9: h3p_s1's one_defeat_to_40 came true in R6 after three risks had been shown)
DECISIVE_HINTS = {("one_defeat_to_40", "risk")}
# (hint, its key's first parts) of the facts that spend no game cap (fix round 5, review s4 F5: one_defeat_to_40's fact
# for a unit being placed is its own key per card; a deploy round of three cards would spend the hint's 4 for the game)
GAME_CAP_FREE = {("one_defeat_to_40", "risk", "deploy")}
# (hint, the fact key's first part) of the facts that say every own unit's defeat ends the game, when the fact's metric
# says so (its first part True): shown once per changed state (new or worse) and at most once a round, outside every
# cap (the round's, the game's, the hint's own; the reply's two lines and their priority order still hold); it still
# counts in them (fix round 6, review s5 3c: the hint's game cap of 4, spent by earlier gain and risk lines, hid the
# enemy at 37 and 38)
ENDS_THE_GAME = {("one_defeat_to_40", "risk")}
HINTS = {
    h.name: h
    for h in (
        Hint(
            "proxy_attack", "seeker", "decision", 92, 2, 4,
            "BEST SHOTS / GAINS name an attack made through another own unit (a proxy-attack skill such as Spirit "
            "Master) for the active unit or one that has not activated; or me.spirit_master says one move of the "
            "master brings an engaged Spirit within reach.",
            "NOTE (play): M2 can attack E6 through M1 with Spirit Master (now): 2 attacks with M2's profile, kill 99%, "
            "mean 4 dmg, worth 4; M1 makes the attack, so a retaliation answers M1, not M2",
            "me.best_shots / me.gains rows skill/through/n/kill/mean/worth/via; me.spirit_master rows "
            "master/spirit/rim/within/one_move; units exhausted/active/engaged/engaged_with",
            "Spirit Master, the deck's main damage, went unused while a Spirit stood in melee.",
            "play",
        ),
        Hint(
            "pact_line", "seeker", "decision", 88, 1, 3,
            "A payable channel that defeats an own non-Seeker ally and an engaged enemy of its rank or lower (Pact of "
            "Demise), where the enemy carries a relic or the ally is a Spirit with Last Wail (an own carrier's -10 is "
            "counted in the net).",
            "NOTE (play): Pact of Demise (2) on M3 and E4 (engaged): both defeated; you +3, the enemy +3; E4 carries "
            "a relic: the enemy -10, a husk at (x,z) where it stood; net +10 for you; M3 acts once first (Last Wail)",
            "me.hand/echo/legacy, units engaged/traits/defeat/carrier/x/z (engaged_with when sent), race carriers, "
            "best shots, card text",
            "Removal of a relic carrier swings about 20 mastery; the deck's Pact sat in hand.",
            "play",
        ),
        Hint(
            "heal_burst", "seeker", "decision", 86, 1, 3,
            "Essence Burst, a payable heal spell, and a wounded own unit engaged with an enemy whose health is at or "
            "below the spell's cost.",
            "NOTE (play): Somber Surrender (3) heals M3 (hp 4/10), engaged with E2: Essence Burst then deals 3 to one "
            "of them, which defeats E2 (hp 3, +4) (before its reductions); 1 from M4 (10 -> 9) first",
            "me.legacy/hand/echo, units hp/engaged/x/z (engaged_with when sent), card tags and text",
            "The heal-as-damage finisher was not seen by pilots who called it the deck's most reliable kill.",
            "play",
        ),
        Hint(
            "low_health", "general", "decision", 100, 2, 12,
            "A relic carrier or the Seeker of the seat is at half health or less while the enemy has damage that "
            "needs no attack roll still to come, reachable in a discard or on the table.",
            "LOW HEALTH: carrier M2 at 4/10; the enemy can still deal damage without an attack roll (counts and names)",
            "units hp/max_hp/carrier/seeker; `deck enemy` piles; card tags",
            "Carriers and Seekers at low health died to spells that needed no roll.",
        ),
        Hint(
            "one_defeat_to_40", "general", "early", 95, 1, 4,
            "One defeat of any unit of a side (its row's defeat worth), or of the unit a deploy prompt places (its "
            "option text), takes the other side's mastery to the win total; the losing side's fact is exempt from "
            "the round caps.",
            "NOTE: the enemy 33/40: one defeat of your M4 (Card, +7) gives the enemy 40, 40 or more at the next End "
            "Phase if ahead then",
            "me/opp mastery, win_at, units defeat/carrier, deploy_place option text",
            "Games ended at the End Phase after one defeat nobody had counted.",
        ),
        Hint(
            "last_round_claims", "general", "decision", 85, 1, 2,
            "The deck clock's last round before the deciding Refresh, and the husk claims in reach (one per unit) change "
            "the result.",
            "NOTE: last round by the deck clock (...): mastery you 20, enemy 25, as things stand you lose; husk "
            "claims in reach ... change that: ...",
            "clock, race claims, husks could, mastery",
            "Last-round claims were left on the table in games lost by less than 10.",
        ),
        Hint(
            "husk_lands", "seeker", "decision", 90, 2, 6,
            "A Last Wail prompt of an own carrier, an own carrier's menu with a move or charge while an enemy can attack "
            "it this round, or a Pact of Demise target prompt with an enemy carrier on the table.",
            "NOTE: M2 carries a relic (why): if it falls, a husk at (x,z): who can claim it",
            "decision type/unit/options, race carriers text",
            "A carrier's husk fell where the enemy claimed it.",
        ),
        Hint(
            "self_damage_reach", "seeker", "decision", 80, 2, 4,
            "A prompt asks how much damage to deal to an own unit up to its health (Somber Surrender's amount), and the "
            "enemy has damage without an attack roll.",
            "NOTE: M3 is at 8; amounts of 6 or more leave it at 2 or less, the smallest enemy damage without an "
            "attack roll counted (Card)",
            "decision options/unit, units hp, `deck enemy` piles, card tags",
            "Somber Surrender's damage left the own unit in reach of a small damage spell.",
        ),
        Hint(
            "lone_engager", "general", "decision", 60, 2, 4,
            "An own non-Seeker unit (its defeat feeds the enemy) is engaged and two or more enemy units can attack it.",
            "NOTE: M4 (Card, hp 6) is engaged and 2 enemy units can attack it (E1, E3); its defeat gives the enemy +5 "
            "(20 -> 25); your units not yet activated besides it: M2",
            "units engaged/exposure/defeat/exhausted, opp mastery",
            "Units fed into a fight one at a time against a group.",
        ),
    )
}  # fmt: skip
# The lookups' pointer (docs/dev/agent_lookups.md): a row of the same shape, run by the same engine under the same
# limits (_hint_lines: edge-triggered facts, kind risk, the reply's two lines and the kind's per-round and per-game
# caps, its own caps; counted in `hints`) and listed in the same table, but kept beside HINTS: tests/test_strategy.py
# pins every HINTS row to a captured real view on which it fires, and the pointer runs only with the lookups on, which
# those captures were not made with. Its function is Core._pointer_<name>.
LOOKUP_HINT_ROWS = {
    h.name: h
    for h in (
        Hint(
            "threats_lookup", "general", "decision", 40, 1, 3,
            "The lookups switch on; the activation menu of an own relic carrier or the Seeker where, THIS ROUND, a "
            "class the enemy can use bites (threats.pointer_units: its echo covers the card, the unit's own defences "
            "and the card's own limits do not stop it; one card's damage without a roll reaches its health, a forced "
            "movement while it is in claim range of a husk, a removal); no `threats <unit>` for it this round, and no "
            "LOW HEALTH line about it in the same reply. Judged at every prompt: dropped away from that menu.",
            "LOOKUP: `threats M2` lists what the enemy's cards could do to M2 (relic carrier) this round",
            "decision type/unit/own_activation, units hp/carrier/seeker/skills/traits/exhausted/engaged_with, husks "
            "mine, opp echo, `deck enemy` piles (asked last), card text classes (threats.py)",
            "Run 3: the losses came from what the view does not know (no-roll damage, forced movement, removal); a "
            "lookup helps only when it is used at the moment it applies.",
        ),
    )
}  # fmt: skip
LOOKUP_HINTS = set(LOOKUP_HINT_ROWS)
ALL_HINTS = {**HINTS, **LOOKUP_HINT_ROWS}
# The orientation hints (docs/dev/agent_hints.md, "Orientation"): a block about the matchup, not a fact of the decision
# in front of the agent, shown once at the game's start (round 1) and once more at round 2's first decision; outside
# the per-reply engine (_hint_lines: its two lines a reply and the kinds' caps), off by name or with its group through
# AGENT_BRIDGE_HINTS_OFF, counted in the summary's `hints`, listed in the same table. Function: Core._orient_<name>,
# returning True (show), False (judged: nothing to show) or None (cannot judge yet: tried again at the next reply).
ORIENTATION_HINT_ROWS = {
    h.name: h
    for h in (
        Hint(
            "melee_vs_ranged", "general", "start", 0, 1, 2,
            "The seat's own deck has a ranged share under 0.2 and the enemy's 0.5 or more (ranged_share: the unit "
            "copies of a deck list with a printed range above 0); the seat's own from its own cards once 20 are seen "
            "(its `deck` answer, hand, units), else its Seeker's printed list when every own card seen (4 or more) "
            "fits it, a foreign card or an exceeded count ruling the list out for the game; the enemy's from a `deck "
            "enemy` answer already read, else its printed standard list when the view's standard-list fact says it "
            "plays one; either unknown: never. Shown at the first decision of round 1 and of round 2 that is not a "
            "reaction prompt in the enemy's activation.",
            "MELEE AGAINST RANGED (you have almost no range, most of theirs shoot; to weigh, not orders): five "
            "lines (MELEE_VS_RANGED)",
            "the seat's `deck` answer, me.hand, own unit rows; opp.standard_list (kept), opp.legacy card, the enemy "
            "Seeker's row; a cached `deck enemy` answer (cards n); data/card_database.json stats.range, "
            "card_effect_tags.json decks",
            "Run 5, a melee deck against a ranged one: the losses fell back and attacked late; the wins fought by R2-R3 "
            "with several attackers on one target.",
            "orientation",
        ),
    )
}  # fmt: skip
ORIENTATION_ROUNDS = (1, 2)
# the own cards a `deck` answer, the hand and the own units must show before the seat's own share is judged (a deck is
# 30 cards; most of it seen)
OWN_DECK_SEEN_MIN = 20
# the own cards seen (hand, units) that must all fit the Seeker's printed list before that list is taken as the deck
OWN_DECK_FIT_MIN = 4
# the shares the matchup block needs (docs/reference/deck_profiles.md "Ranged share")
RANGED_SHARE_MINE_BELOW = 0.2
RANGED_SHARE_THEIRS_FROM = 0.5
# Every rule claim checked (2026-12-21): a move then an attack, 1 AP each of the 2 (game_rules.md 6.1-6.3); a charge's
# target rim within 2x SPD + melee reach, line of sight at the declaration (6.4); tall terrain (1" or more) blocks line
# of sight, and so do units and husks (8, 9.1; Pinpoint: "can trace line of sight through other units"); a ranged
# attack while engaged is legal and every engaged enemy may retaliate first, a move away provokes the same, a shift
# does not (6.2, 6.3, 6.5, 6.6; lua/actions.lua ranged_attack retaliation); EXPOSURE's kill % is every enemy that
# can reach the unit attacking it together (lua/agent_view.lua AB.exposure).
MELEE_VS_RANGED = (
    "MELEE AGAINST RANGED (you have almost no range, most of theirs shoot; to weigh, not orders):\n"
    "- Waiting is not safe: a shooter can move, then shoot; falling back may not leave its reach. Test wins fought by "
    "R2-R3.\n"
    "- The approach costs a round under fire: once, together, ending where the group charges next round (2x SPD + "
    "reach, line of sight); tall terrain and units in the way block their sight.\n"
    "- Hit first what came forward (husk claimers, melee units, a shooter in reach): two or three attacks on one "
    "target a round, not one alone.\n"
    "- EXPOSURE's kill % has every enemy in reach on that one unit; they cannot shoot you all. A high figure on the "
    "first unit in buys the rest's arrival.\n"
    "- An engaged shooter can still shoot, but each enemy engaged with it may retaliate first, also if it moves off "
    "(a 2-AP shift does not)."
)
_UNIT_RANGE: dict | None = None
_STD_DECKS: dict | None = None


def _deck_data() -> None:
    global _UNIT_RANGE, _STD_DECKS
    if _UNIT_RANGE is None:
        try:
            db = json.loads((ROOT / "data" / "card_database.json").read_text(encoding="utf-8")).get("cards") or []
        except (OSError, ValueError):
            db = []
        # a unit card's printed range (a Seeker card is not a unit card: deck_profiles.md counts it apart)
        _UNIT_RANGE = {
            str(c.get("name")): (c.get("stats") or {}).get("range") or 0
            for c in db
            if isinstance(c, dict) and c.get("card_type") == "unit"
        }
        try:
            tags = json.loads((ROOT / "data" / "card_effect_tags.json").read_text(encoding="utf-8"))
        except (OSError, ValueError):
            tags = {}
        _STD_DECKS = {k: dict(v) for k, v in (tags.get("decks") or {}).items() if isinstance(v, dict)}


def standard_deck(key: str | None) -> dict | None:
    """A standard Seeker deck's printed list {card: copies} (data/card_effect_tags.json "decks"), or None."""
    _deck_data()
    d = (_STD_DECKS or {}).get(str(key or ""))
    return dict(d) if d else None


def answer_deck(q) -> dict | None:
    """The printed list {card: copies} of a `deck enemy` answer (its `cards`' n), or None when it holds none (a custom
    deck's list is hidden: `standard` false; a busy or refused answer: no `piles`)."""
    if not (isinstance(q, dict) and q.get("piles") and q.get("standard") and isinstance(q.get("cards"), list)):
        return None
    out: dict = {}
    for c in q["cards"]:
        if isinstance(c, dict) and c.get("card") and _number(c.get("n")):
            out[str(c["card"])] = out.get(str(c["card"]), 0) + int(c["n"])
    return out or None


def ranged_share(cards: dict | None) -> float | None:
    """The fraction of a deck list's unit copies with a printed range above 0 (docs/reference/deck_profiles.md "Ranged
    share", scripts/policy/study6.py `profile`): from the card data, whatever deck the list is; None with no unit card
    the data knows."""
    _deck_data()
    units = [(n, k) for n, k in (cards or {}).items() if n in (_UNIT_RANGE or {}) and _number(k)]
    total = sum(int(k) for _, k in units)
    if not total:
        return None
    return sum(int(k) for n, k in units if (_UNIT_RANGE or {}).get(n, 0) > 0) / total


def hints_off() -> set:
    """The run-time hint switch: AGENT_BRIDGE_HINTS_OFF="name1,name2" (or "general" / "seeker" for a group)."""
    return {x.strip() for x in os.environ.get("AGENT_BRIDGE_HINTS_OFF", "").split(",") if x.strip()}


def hints_table_md() -> str:
    """The registry as the Markdown table docs/dev/agent_hints.md holds (a test keeps the two equal)."""
    rows = [
        "| name | kind | group | tier | priority | per round / game | precondition | line | reads | why |",
        "|---|---|---|---|---|---|---|---|---|---|",
    ]
    for h in (*ALL_HINTS.values(), *ORIENTATION_HINT_ROWS.values()):
        cells = [h.name, h.kind, h.group, h.tier, str(h.priority), f"{h.cap_round} / {h.cap_game}", h.precondition,
                 h.line, h.fields, h.why]  # fmt: skip
        rows.append("| " + " | ".join(c.replace("|", "/") for c in cells) + " |")
    return "\n".join(rows)


def direct_damage_amount(card: str) -> int | None:
    """The damage a damage_direct card's tag text names ("Deal 2 damage to ..."), or None."""
    direct_damage_cards()
    why = ((_TAG_CARDS or {}).get(card) or {}).get("why") or {}
    m = re.search(r"(\d+) damage", str(why.get("damage_direct") or ""))
    return int(m.group(1)) if m else None


class Orders:
    """Standing orders: a short reaction policy the bridge applies without waking the agent. One order per line:

        absorb never | absorb always | absorb if prevents defeat | absorb if saves N on cost M
        absorb with <M10 | carrier | seeker> | absorb never except <M10 [M3 ...] | carrier | seeker>   (round 17)
        andravon never | andravon if prevents defeat | andravon if saves N        (discards the cheapest card)
                                    (round 13: a decline of a LETHAL hit wakes the agent, and a 'never' one of a
                                    hit on a relic carrier or the Seeker too; 'never!' declines every one silently)
        swift <card> vs seeker | carrier | any [unit]        (reaction windows only: an attack, damage, a spell;
                                    casts the card for you)
        swift <card> if lethal | carrier | seeker | dmg>=N [| ...]   (that card's windows wake the agent when one
                                    condition holds, else they are declined silently; at an activation start
                                    carrier / seeker = the activating enemy can attack it, lethal / dmg never holds
                                    there, and your own unit's activation start is declined)
        swift <card> when <E5 | seeker | carrier | any> activates [and can attack <M3 | seeker | carrier | any>]
                                    (activation-start windows only: casts the card for you as the unit activates;
                                    "can attack" counts attacks after a move and charges; that card's other
                                    activation starts are declined)
        swift <card> never | decline swifts                   (every window)
        swift <card> at quiet points    (wake me at a quiet point / swift step where that card is castable; with
                                    none, a quiet point is passed without waking you, unless a card offered there
                                    was made castable by an event: Death Undone after your unit's defeat, round 14)
        swift <card> only after attacks | swift <card> only when a unit of mine is targeted
                                    (that card's other windows are declined without waking you)
        reserve N                                                              (echo a swift may not go below)
        retaliate always | never [M3]
        push max | push none
        claim first | claim second
        legacy <prompt> never | always       (e.g. legacy relentless_surge never)
        decline <prompt> always              (any optional prompt by its type, e.g. decline necrophage always)
        clear

    Orders may come as one text (one per line, or separated by ';' or ','), or as a list.

    A prompt no order covers wakes the agent; so does any prompt whose loss decides the game (a lethal hit on a
    relic carrier, or a defeat that takes either side to 40), whatever the orders say.

    Round 14 (review11c V2 / V3, review10d X3): one guard for every order kind (GUARD_LINE): an order never answers
    alone a window where the seat's relic carrier or Seeker is attacked, targeted or attackable by the activating
    unit, a hit that is lethal, or an absorb by a carrier / Seeker or by a unit the hit leaves at or under the same
    damage: the agent is woken with the facts and the order named (`held`); an order line ending in '!' keeps it
    automatic."""

    def __init__(self):
        self.lines: list[str] = []
        self.absorb: list[tuple] = []
        # round 17 (review14c L12: 15 calls for four hits, three declines of a carrier's absorb): absorbers by name
        self.absorb_with: set = set()  # 'absorb with M10': that unit (or carrier / seeker) absorbs
        self.absorb_except: set = set()  # 'absorb never except M10': every other absorber declines
        self.andravon: list[tuple] = []
        self.swift: list[tuple] = []
        self.swift_when: list[tuple] = []  # round 12c (review9b N11): (card, who, mark) for activation-start windows
        self.swift_quiet: set = set()  # round 12c: cards to be asked about at quiet points (else they are passed)
        # (round, card) of every card a silent quiet-point pass left uncast (Core names each once a round: round 14)
        self.quiet_passed: set = set()
        # round 18c (X1): (round, activating unit, cards, units) of each quiet point the guard woke the seat for
        self.quiet_woken: set = set()
        # Griza run 4 (item 12): Core's check of damage with no attack roll that can defeat the seat's Seeker or a
        # relic carrier this round (d -> (units, text) or None); None: no such check
        self.quiet_risk = None
        self.quiet_risk_woken: dict = {}  # its key (round, unit, cards, units) -> the decision id it woke the seat at
        # S269: the Lua damage record's rows (their `seq`) already named with a quiet-point pass -> the decision id that
        # named them (the same decision applied again names them again; any other does not). Reset per game.
        self.hit_reported: dict = {}
        self.hit_max_seq = 0  # S269: the highest record number seen (a lower one: the record restarted)
        self.reserve = 0
        self.retaliate: dict = {}
        self.push: str | None = None
        self.claim: str | None = None
        self.prompts: dict = {}  # prompt type -> "never" (decline) | "always" (take the first non-decline option)
        self.swift_never: set = set()
        self.swift_only: dict = {}  # card -> "attacks" | "targeted": the windows that card may wake the agent in
        self.swift_if: dict = {}  # round 13 (review10d X8): card -> [("lethal",) | ("carrier",) | ("dmg", N) ...]
        # round 14: the order kinds (kind_of) sent with a final '!': the guard never holds them (round 13's 'never!')
        self.bang: set = set()
        self.never_noted: set = set()  # round 13: (round, card) a 'swift X never' consequence line was given for
        self.decline_swifts = False
        self.kinds: dict = {}
        self.units: dict = {}  # the last view's units (Core sets it): an activating unit's SEEKER / RELIC flags
        self.hand: dict = {}  # round 14: card (lower case) -> copies in the last view's hand (Core sets it)
        self.held: dict = {}  # round 14: decision id -> the guard's line (the order it held, and why)

    @staticmethod
    def kind_of(ln: str) -> str:
        """The kind an order line sets: a later call's order of the same kind replaces the earlier one (a final '!'
        is not part of it: 'absorb never!' replaces 'absorb never')."""
        ln = ln.rstrip("!").rstrip()
        m = re.match(r"^swift\s+(.+?)\s+only\s", ln)
        if m:
            return "swift-only:" + m.group(1)
        m = re.match(r"^swift\s+(.+?)\s+when\s", ln)
        if m:
            return "swift-when:" + m.group(1)
        m = re.match(r"^swift\s+(.+?)\s+at\s+quiet\s+points$", ln)
        if m:
            return "swift-quiet:" + m.group(1)
        m = re.match(r"^swift\s+(.+?)\s+if\s", ln)
        if m:
            return "swift-if:" + m.group(1)
        m = re.match(r"^swift\s+(.+?)\s+(?:vs\s|never$)", ln)
        if m:
            return "swift:" + m.group(1)
        m = re.match(r"^absorb\s+with\s+(\S+)$", ln)
        if m:
            return "absorb-with:" + m.group(1)
        m = re.match(r"^retaliate\s+\w+(?:\s+([me]\d+))?$", ln)
        if m:
            return "retaliate:" + (m.group(1) or "*")
        m = re.match(r"^(?:legacy\s+([\w' -]+?)\s+\w+|decline\s+([\w' -]+?)\s+always)$", ln)
        if m and ln != "decline swifts":
            return "prompt:" + (m.group(1) or m.group(2)).strip().replace(" ", "_").replace("'", "")
        return ln.split()[0] if ln.split() else ln

    def set(self, text) -> str:
        """Add orders. An order replaces the active order of the same kind (orders of one kind sent together
        stand together: 'absorb if prevents defeat; absorb if saves 3 on cost 5'). Returns the full active list."""
        if isinstance(text, list | tuple):
            text = "\n".join(str(t) for t in text)
        new: dict = {}
        cleared = False
        for raw in re.split(r"[\n;,]+", text or ""):
            # S292 fix round (C3: "Dreadheart’s Presence" with a curly apostrophe was refused as no card name)
            ln = " ".join(raw.strip().lower().replace("\u2019", "'").replace("\u2018", "'").split())
            if ln == "clear":
                new, cleared = {}, True
            elif ln:
                new.setdefault(self.kind_of(ln), []).append(ln)
        kinds = {} if cleared else dict(getattr(self, "kinds", {}))
        # fix round 5 (review s4 F6): a kind whose new lines are all refused or not understood keeps its standing lines
        # (the new ones are still loaded below, so the reply says why they failed; _load then drops them from kinds)
        probe = Orders()
        probe._load([ln for lines in new.values() for ln in lines])
        for k, lines in new.items():
            if k in kinds and all(ln in probe.failed for ln in lines):
                new[k] = kinds[k] + lines
        kinds.update(new)
        keep = {
            k: getattr(self, k)
            for k in (
                "units",
                "quiet_passed",
                "never_noted",
                "hand",
                "held",
                "quiet_woken",
                "quiet_risk",
                "quiet_risk_woken",
            )
        }
        self.__init__()
        self.kinds = kinds
        self.__dict__.update(keep)
        return self._load([ln for lines in kinds.values() for ln in lines])

    @staticmethod
    def _unknown_card(card: str, raw: str) -> str | None:
        """S292 (A8, 108_p2: two orders glued into one line were accepted with the card "lobotomy when any activates
        and can attack any swift lobotomy"): a swift order's card that is no card name, nor words of one, is refused
        (the reason, or None). No card data: nothing is refused."""
        names = [n.lower().replace("'", "") for n in known_names()]
        c = str(card).strip().lower().replace("'", "")
        if not names or not c:
            return None
        rx = re.compile(r"(?<![\w])" + re.escape(c) + r"(?![\w])")
        if any(rx.search(n) for n in names):
            return None
        return (
            f"'{raw.strip()}': '{card}' is not a card name (no card of that name in the card data); send one order per "
            "line or per argument"
        )

    def _load(self, lines) -> str:
        bad = []
        refused = []  # understood, but can never act as meant (fix round 4): said with what works instead
        self.failed = set()  # fix round 5: the lines refused or not understood (normalized), read by set()
        for raw in lines:
            ln0 = " ".join(str(raw).strip().lower().replace("\u2019", "'").replace("\u2018", "'").split())
            if not ln0:
                continue
            # round 14: a final '!' keeps the order automatic where the guard would wake the agent
            ln = ln0.rstrip("!").rstrip()
            if ln0.endswith("!"):
                self.bang.add(self.kind_of(ln))
            if ln == "decline swifts":
                self.decline_swifts = True
                self.lines.append(ln0)
                continue
            mk = re.match(r"^swift\s+(.+?)\s+(?:at\s+quiet\s+points|never|only\s.+|if\s.+|vs\s.+|when\s.+)$", ln)
            if mk:
                # the card as the branch below reads it (its own pattern: 'if' and 'vs' take the longest name)
                for rx_ in (
                    r"^swift\s+(.+?)\s+at\s+quiet\s+points$",
                    r"^swift\s+(.+?)\s+never$",
                    r"^swift\s+(.+?)\s+only\s+(?:after attacks|when a unit of mine is targeted)$",
                    r"^swift\s+(.+?)\s+if\s+(.+)$",
                    r"^swift\s+(.+?)\s+vs\s+(?:seeker|carrier|any)(?:\s+[me]\d+)?$",
                    r"^swift\s+(.+?)\s+when\s+(?:the\s+)?(?:seeker|carrier|any|[me]\d+)\s+activates"
                    r"(?:\s+and\s+can\s+attack\s+(?:your\s+)?(?:seeker|carrier|any|[me]\d+))?$",
                ):
                    mr = re.match(rx_, ln)
                    if mr:
                        why = self._unknown_card(mr.group(1), raw)
                        if why:
                            refused.append(why)
                            self.failed.add(ln0)
                        break
                if ln0 in self.failed:
                    continue
            m = re.match(r"^swift\s+(.+?)\s+at\s+quiet\s+points$", ln)
            if m:
                self.swift_quiet.add(m.group(1))
                self.lines.append(ln0)
                continue
            m = re.match(r"^swift\s+(.+?)\s+never$", ln)
            if m:
                self.swift_never.add(m.group(1))
                self.lines.append(ln0)
                continue
            m = re.match(r"^swift\s+(.+?)\s+only\s+(after attacks|when a unit of mine is targeted)$", ln)
            if m:
                self.swift_only[m.group(1)] = "attacks" if m.group(2) == "after attacks" else "targeted"
                self.lines.append(ln0)
                continue
            m = re.match(r"^swift\s+(.+?)\s+if\s+(.+)$", ln)
            if m:
                conds = []
                for c in re.split(r"\s*(?:\||\bor\b)\s*", m.group(2)):
                    md = re.match(r"^(?:dmg|damage)\s*>=\s*(\d+)$", c)
                    if c in ("lethal", "carrier", "seeker"):
                        conds.append((c,))
                    elif md:
                        conds.append(("dmg", int(md.group(1))))
                    else:
                        conds = []
                        break
                quiet = quiet_only_swift(m.group(1))
                if conds and quiet:
                    # faults of runs 10-11 (item 9, l11p_s24 row 143: 'swift somber surrender if lethal' accepted): an
                    # 'if' order is judged at an attack's reaction window, where a swift with no window never comes
                    refused.append(
                        f"'{raw.strip()}': {quiet} has no reaction window (the engine offers it only at quiet points, "
                        "never inside an attack's windows), so this order would never fire; what works there: "
                        f"'swift {quiet} at quiet points' (asks you at each quiet point where it is castable)"
                    )
                    self.failed.add(ln0)
                    continue
                real = declared_window_card(m.group(1))
                if conds and real and any(c[0] in ("lethal", "dmg") for c in conds):
                    # fix round 4 (b3p_s9, h3p_s9: every window declined, the killing hit included): the card's only
                    # window is the attack's declaration, before the roll: the damage is never known there
                    refused.append(
                        f"'{raw.strip()}': {real}'s window opens as the attack is declared, before its roll, so its "
                        "damage (lethal, dmg>=N) is never known there and the order would decline every window; what "
                        f"works there: 'swift {real} vs carrier | seeker | any [M3]' or 'swift {real} if carrier | "
                        "seeker'"
                    )
                    self.failed.add(ln0)
                    continue
                if conds:
                    self.swift_if[m.group(1)] = conds
                    self.lines.append(ln0)
                    continue
            m = re.match(r"^absorb\s+with\s+([me]\d+|carrier|seeker)$", ln)
            if m:
                self.absorb_with.add(m.group(1).upper() if m.group(1)[0] in "me" else m.group(1))
                self.lines.append(ln0)
                continue
            m = re.match(
                r"^absorb\s+never\s+except\s+((?:[me]\d+|carrier|seeker)(?:\s+(?:and\s+)?(?:[me]\d+|carrier|seeker))*)$",
                ln,
            )
            if m:
                for w in re.split(r"\s+(?:and\s+)?", m.group(1)):
                    if w:
                        self.absorb_except.add(w.upper() if w[0] in "me" else w)
                self.absorb.append(("never",))
                self.lines.append(ln0)
                continue
            m = re.match(
                r"^(absorb|andravon)\s+(never|always|if prevents defeat|if saves (\d+)(?: on cost (\d+))?)$", ln
            )
            if m:
                rule = ("never",) if m.group(2).startswith("never") else ("always",) if m.group(2) == "always" else None
                if rule is None:
                    rule = ("defeat",) if "defeat" in m.group(2) else ("saves", int(m.group(3)), int(m.group(4) or 0))
                getattr(self, m.group(1)).append(rule)
                self.lines.append(ln0)
                continue
            m = re.match(r"^swift\s+(.+?)\s+vs\s+(seeker|carrier|any)(?:\s+([me]\d+))?$", ln)
            if m:
                self.swift.append((m.group(1), m.group(2), (m.group(3) or "").upper() or None))
                self.lines.append(ln0)
                continue
            m = re.match(
                r"^swift\s+(.+?)\s+when\s+(?:the\s+)?(seeker|carrier|any|[me]\d+)\s+activates"
                r"(?:\s+and\s+can\s+attack\s+(?:your\s+)?(seeker|carrier|any|[me]\d+))?$",
                ln,
            )
            if m:

                def norm(w):
                    return w.upper() if w and w[0] in "me" else w

                self.swift_when.append((m.group(1), norm(m.group(2)), norm(m.group(3))))
                self.lines.append(ln0)
                continue
            m = re.match(r"^reserve\s+(\d+)$", ln)
            if m:
                self.reserve = int(m.group(1))
                self.lines.append(ln0)
                continue
            m = re.match(r"^retaliate\s+(always|never)(?:\s+([me]\d+))?$", ln)
            if m:
                self.retaliate[(m.group(2) or "*").upper()] = m.group(1)
                self.lines.append(ln0)
                continue
            m = re.match(r"^push\s+(max|none)$", ln)
            if m:
                self.push = m.group(1)
                self.lines.append(ln0)
                continue
            m = re.match(r"^(?:legacy\s+([\w' -]+?)\s+(never|always)|decline\s+([\w' -]+?)\s+always)$", ln)
            if m:
                name = (m.group(1) or m.group(3)).strip().replace(" ", "_").replace("'", "")
                self.prompts[name] = m.group(2) or "never"
                self.lines.append(ln0)
                continue
            m = re.match(r"^claim\s+(first|second)$", ln)
            if m:
                self.claim = m.group(1)
                self.lines.append(ln0)
                continue
            bad.append(raw.strip())
            self.failed.add(ln0)
        out = "STANDING ORDERS: " + (
            "; ".join(self._covers(x) for x in self.lines)
            if self.lines
            else "none (every choice wakes you, except quiet points with nothing at stake: handbook, Standing orders)"
        )
        if self.lines:
            out += "\n" + GUARD_LINE
        if self.retaliate:
            out += (
                "\nNOTE retaliate: it acts only when the engine offers a retaliation (an engaged enemy moves away, "
                "charges or shoots; rules, Retaliation), so it may rarely have anything to act on"
            )
        if self.swift_never:
            # round 13 (review10a T12(6)): an activation start is a window too
            out += (
                "\nNOTE swift never: activation starts are windows too ('swift <card> when ... activates' answers "
                "only those)"
            )
        if refused:
            out += "\nREFUSED: " + " | ".join(refused[:5])
            self.kinds = {k: [x for x in v if not any(r.startswith(f"'{x.strip()}'") for r in refused)]
                          for k, v in self.kinds.items()}  # fmt: skip
            self.kinds = {k: v for k, v in self.kinds.items() if v}
        if bad:
            out += "\nNOT UNDERSTOOD: " + " | ".join(bad[:5]) + " (ORDER FORMS below)"
            # round 17 (review14a J9: 'swift Curse of Lethargy carrier' got only the handbook pointer): the nearest
            # forms of each line
            tips = [t for t in (self._suggest(x) for x in bad[:5]) if t]
            if tips:
                out += "\nNEAREST FORMS: " + " | ".join(tips)
            self.kinds = {k: [x for x in v if x not in bad] for k, v in self.kinds.items()}
            self.kinds = {k: v for k, v in self.kinds.items() if v}
        return out

    @staticmethod
    def _suggest(raw: str) -> str | None:
        """Round 17 (J9): the order forms nearest an order line that was not understood, as text, or None."""
        ln = " ".join(str(raw).strip().lower().rstrip("!").split())
        w = ln.split()
        if not w:
            return None
        if w[0] == "swift" and len(w) > 1:
            rest = ln[6:]
            card, tail = rest, ""
            for n in sorted(known_names(), key=len, reverse=True):
                if rest.startswith(n.lower()) and (len(rest) == len(n) or rest[len(n)] == " "):
                    card, tail = n, rest[len(n) :].strip()
                    break
            else:
                mt = re.match(r"^(.+?)\s+(seeker|carrier|any|lethal|[me]\d+)$", rest)
                if mt:
                    card, tail = mt.group(1), mt.group(2)
            who = re.sub(r"^(?:vs|if|when|on|for)\s+", "", tail) or "carrier"
            if who == "lethal" or who.startswith("dmg"):
                return f"'swift {card} if {who}' (reaction windows)"
            if not re.match(r"^(?:seeker|carrier|any|[me]\d+)$", who):
                who = "carrier"
            vs = who if who in ("seeker", "carrier", "any") else f"any {who.upper()}"
            cond = who if who in ("seeker", "carrier") else "lethal"
            act = who.upper() if who[0] in "me" else who
            return (
                f"'swift {card} when {act} activates' (activation-start windows: Curse of Lethargy, Dreadheart's "
                f"Presence) | 'swift {card} vs {vs}' (reaction windows on your unit) | 'swift {card} if {cond}'"
            )
        if w[0] in ("absorb", "andravon"):
            return f"'{w[0]} never | always | if prevents defeat | if saves N" + (
                " on cost M'" if w[0] == "absorb" else "'"
            )
        forms = {
            "retaliate": "'retaliate always | never [M3]'",
            "push": "'push max | none'",
            "claim": "'claim first | second'",
            "reserve": "'reserve N'",
            "decline": "'decline <prompt type> always' (e.g. decline soul_tethering always) | 'decline swifts'",
            "legacy": "'legacy <prompt type> never | always' (e.g. legacy relentless_surge never)",
        }
        return forms.get(w[0])

    @staticmethod
    def _covers(ln: str) -> str:
        """Round 12c (review9b N11): an order with the windows it covers, as the listing shows it (round 14: every
        kind, not only the swift ones)."""
        s = ln.rstrip("!").rstrip()
        for rx, tag in (
            # S292 (A2 / H12): the 'vs' and 'when' forms cast the card without waking you
            (r"^swift\s+.+?\s+vs\s", "reaction windows] [casts it for you"),
            (r"^swift\s+.+?\s+when\s", "activation starts] [casts it for you"),
            (r"^swift\s+.+?\s+at\s+quiet\s+points$", "quiet points"),
            # S292 (A8): activation starts too (carrier / seeker: the activating enemy can attack it)
            (
                r"^swift\s+.+?\s+if\s",
                "reaction windows: asks you when one holds, else declines] [activation starts too: carrier / seeker = "
                "the activating enemy can attack it; your own unit's activation is declined",
            ),
            (r"^swift\s+.+?\s+only\s", "its other reaction windows declined"),
            (r"^swift\s+.+?\s+never$|^decline swifts$", "every window"),
            (r"^absorb\s+with\s", "damage_absorb prompts of that absorber"),
            (r"^absorb\s+never\s+except\s", "damage_absorb prompts: the named absorbers wake you"),
            (r"^absorb\s", "damage_absorb prompts"),
            (r"^andravon\s", "andravons_protection prompts"),
            (r"^retaliate\s", "retaliation offers"),
            (r"^push\s", "knockback distances"),
            (r"^claim\s", "end_phase_claim_order"),
            (r"^reserve\s", "the echo a swift cast by an order keeps"),
        ):
            if re.match(rx, s):
                return ln + f" [{tag}]"
        m = re.match(r"^(?:legacy\s+([\w' -]+?)\s+\w+|decline\s+([\w' -]+?)\s+always)$", s)
        if m:
            return ln + f" [{(m.group(1) or m.group(2)).strip().replace(' ', '_')} prompts]"
        return ln

    @staticmethod
    def trigger_kind(d: dict) -> str:
        """Round 12c (review9b N11): "activation" for a swift window that opens as a unit is activated (Dreadheart's
        Presence: window_type enemy_activation_start), else "reaction". Read from whatever names the window: a
        `trigger` / `window` field, `swift_window`, the stakes' window, the INFO line's "window: X"."""
        vals = [d.get(k) for k in ("trigger", "trigger_kind", "window", "window_type")]
        sw = d.get("swift_window")
        if isinstance(sw, dict):
            vals += [sw.get(k) for k in ("trigger", "kind", "window")]
        st = d.get("stakes")
        if isinstance(st, dict):
            vals.append(st.get("window"))
        # S181 fix round T-G D2: the INFO line names the window in plain words (WINDOW_NAMES); a recorded payload
        # has the id there
        mi = re.search(r"\bwindow: ([^.;|\n]+)", str(d.get("info") or ""))
        if mi:
            w = mi.group(1).strip()
            vals.append(WINDOW_IDS.get(w, w))
        if any(isinstance(v, str) and "activat" in v.lower() for v in vals):
            return "activation"
        return "reaction"

    def _activating(self, d: dict) -> tuple[str | None, dict]:
        """The unit an activation-start window is about (its id, and its flags from the decision or the last view):
        the Lua side's `activating` (or `stakes.activation`: {unit, seeker, carrier, can_attack, ...})."""
        a = d.get("activating")
        sa = (d.get("stakes") or {}).get("activation") if isinstance(d.get("stakes"), dict) else None
        if not isinstance(a, dict) and isinstance(sa, dict):
            a = sa
        if isinstance(a, dict):
            return (str(a.get("id") or a.get("unit") or "").upper() or None), a
        sw = d.get("swift_window") if isinstance(d.get("swift_window"), dict) else {}
        uid = a if isinstance(a, str) else sw.get("unit") or sw.get("actor") or d.get("unit")
        uid = str(uid).upper() if uid else None
        return uid, (self.units.get(uid) or {}) if uid else {}

    # S294 (info faults, group 11): the skills that make Lobotomy ("a non-Seeker enemy loses all its abilities until this
    # activation ends") worth a look at an activation start
    LOBOTOMY_SKILLS = ("Protection", "Overwatch", "Spell Immunity", "Relentless", "Rend")
    # S320 (triage8 M15, 002p1 R2: the default declined Lobotomy on an enemy with Counterattack and Riposte, and the
    # attacker took both retaliations): on your OWN unit's activation, these on an enemy it can attack matter too
    LOBOTOMY_TARGET_SKILLS = ("Counterattack", "Riposte", "Persist", "Distract")

    def _lobotomy_default(self, d: dict):
        """S294 (info faults, group 11: an activation-start window with Lobotomy castable woke the pilot at almost every
        activation, own and enemy, and broke running plans): with no order naming Lobotomy, a window that offers only
        Lobotomy is declined unless it could matter this activation -- the activating ENEMY can attack something (its
        `can_attack` list; no list: you are woken) or holds one of LOBOTOMY_SKILLS; on your OWN unit's activation, an
        enemy it can attack holds one. Said once per game. Any 'swift lobotomy ...' order replaces this default."""
        if self.decline_swifts or self.trigger_kind(d) != "activation":
            return None
        cards = {str(o.get("card") or "").lower() for o in d.get("options") or [] if o.get("kind") == "swift"}
        if cards != {"lobotomy"}:
            return None
        named = (
            {str(t[0]).lower() for t in self.swift if t}
            | {str(c).lower() for c, _, _ in self.swift_when}
            | {str(c).lower() for c in self.swift_never}
            | {str(c).lower() for c in self.swift_only}
            | {str(c).lower() for c in self.swift_if}
        )
        if "lobotomy" in named:
            return None
        uid, flags = self._activating(d)
        sw = d.get("swift_window") if isinstance(d.get("swift_window"), dict) else {}
        own = bool(flags.get("own")) or bool(sw.get("own"))
        ca = flags.get("can_attack")
        if isinstance(ca, dict) and not ca:
            ca = []

        def skills_of(code) -> str:
            return str((self.units.get(str(code).upper()) or {}).get("skills") or "")

        def has_key_skill(code) -> bool:
            sk = skills_of(code)
            return any(re.search(rf"\b{k}\b", sk) for k in self.LOBOTOMY_SKILLS)

        if own:
            if isinstance(ca, list) and any(
                has_key_skill(x) or any(re.search(rf"\b{k}\b", skills_of(x)) for k in self.LOBOTOMY_TARGET_SKILLS)
                for x in ca
            ):
                return None
            # S317 (triage7 A5d, g005p2 R4): the unit's own moves near a refreshed Overwatch enemy, and the attacks
            # its Graft can grant an ally, matter too (`can_attack` is only its own attacks)
            foes = [
                u
                for u in (self.units or {}).values()
                if isinstance(u, dict) and u.get("mine") is False and not u.get("seeker") and (u.get("hp") or 1) > 0
            ]
            if any(re.search(r"\bOverwatch\b", str(u.get("skills") or "")) and not u.get("exhausted") for u in foes):
                return None
            if uid and re.search(r"\bGraft\b", skills_of(uid)) and any(has_key_skill(u.get("id")) for u in foes):
                return None
        else:
            if not isinstance(ca, list) or ca or (uid and has_key_skill(uid)):
                return None
        o = self._opt(d, "decline")
        if not o:
            return None
        note = f"declined Lobotomy as {uid or 'a unit'} activates" + (
            " (your own unit; no enemy it can attack has "
            + ", ".join(self.LOBOTOMY_SKILLS + self.LOBOTOMY_TARGET_SKILLS)
            + "; no refreshed enemy has Overwatch)"
            if own
            else " (it can attack nothing and has none of " + ", ".join(self.LOBOTOMY_SKILLS) + ")"
        )
        if not getattr(self, "lobotomy_noted", False):
            self.lobotomy_noted = True
            note += " [default: Lobotomy at an activation start wakes you only when it could matter; any 'swift lobotomy ...' order replaces this]"
        return o["code"], note

    def _never_note(self, d: dict, cards) -> str:
        """Round 13 (review10a: 'swift Curse of Lethargy never' also declined the activation it was kept for): the
        first time a round that a 'swift X never' order declines a window, what it covers, in one short tail."""
        hit = sorted(c for c in cards if c in self.swift_never and (d.get("round"), c) not in self.never_noted)
        if not hit:
            return ""
        self.never_noted |= {(d.get("round"), c) for c in hit}
        if declared_window_card(hit[0]):
            # Griza run 4 (item 14, l4p s18): a card whose only window is an attack's declaration (Rush of Salvation)
            # never opens at an activation start
            return (
                f" ['swift {hit[0]} never' declines it at every window it opens in (it opens only as an opponent "
                "declares an attack or its target); 'vs ...' narrows it]"
            )
        return (
            f" ['swift {hit[0]} never' declines it at every window, activation starts included; 'swift <card> when "
            "... activates' or 'vs ...' narrow it]"
        )

    @staticmethod
    def _opt(d: dict, kind: str):
        return next((o for o in d.get("options") or [] if o.get("kind") == kind), None)

    def _rule_ok(self, rules, st) -> bool | None:
        """True / False when a rule decides, None when no rule covers it."""
        verdict = None
        for r in rules:
            if r[0] == "never":
                verdict = False if verdict is None else verdict
            elif r[0] == "always":
                return True
            elif r[0] == "defeat":
                if stake_lethal(st):
                    return True
                verdict = False if verdict is None else verdict
            elif r[0] == "saves":
                dmg = stake_damage(st) or 0
                if dmg >= r[1] and (st.get("cost") or 0) >= r[2]:
                    return True
                verdict = False if verdict is None else verdict
        return verdict

    def _order_text(self, keys) -> str:
        """The active order lines of these kinds (kind_of), joined; the guard's line names them."""
        out = [ln for k in keys for ln in self.kinds.get(k, [])]
        return " | ".join(f"'{x}'" for x in out) or "your orders"

    def _stake_facts(self, d: dict, st: dict, at_start: bool = False) -> str | None:
        """Round 14 (the guard): what is at stake for the seat in this window, as facts, or None: its relic carrier or
        Seeker hit / targeted (the stakes on its own unit), a lethal hit on its unit, or at an activation start the
        activating enemy's reach check on the seat's carrier / Seeker."""
        if at_start:
            uid, fl = self._activating(d)
            if fl.get("own"):
                return None  # S222 fix round (R4): the seat's own unit activating threatens nothing of the seat's
            bits = [
                w
                for k, w in (("can_attack_carrier", "a relic carrier"), ("can_attack_seeker", "the Seeker"))
                if fl.get(k)
            ]
            if not bits:
                return None
            return (
                f"{uid or 'the unit activating'} can attack {' and '.join(bits)} of yours this activation (reach check)"
            )
        if not st or st.get("mine", True) is False:
            return None
        u = st.get("unit") or "your unit"
        bits = []
        # round 17 (review14a J1): one lethal test for every window type (stake_lethal: the flag, or a known damage at
        # or over the hp, the hit_scored window's `result.damage` too)
        if stake_lethal(st):
            bits.append(f"the hit is LETHAL to {u} (hp {_num(st.get('hp'))}, damage {_num(stake_damage(st))})")
        elif rend_lethal(st):
            # faults7 review P12: the hit alone is not lethal, the attacker's Rend after it is (the Lua `rend_lethal`)
            bits.append(
                f"the hit and the Rend after it are LETHAL to {u} (hp {_num(st.get('hp'))}, damage "
                f"{_num(stake_damage(st))}{rend_text(st).split(' (LETHAL')[0]})"
            )
        elif st.get("fist_lethal"):
            # fix round 4 (S272 stakes, b3a_s4): the attacker's side's Caldera's Fist (+2, after any absorb) makes it
            # lethal
            bits.append(f"Caldera's Fist can make the hit LETHAL to {u} (hp {_num(st.get('hp'))})")
        # round 16 (review13a E10: Noxious Fumes ticks of 2-3 on a 14-hp Seeker held twice each): the carrier and
        # Seeker hold only where their defeat is possible at this window: a known damage that is not lethal (or a
        # hit that has landed and left it alive) holds nothing
        dmg = stake_damage(st)
        known = _number(dmg) or bool(st.get("post_damage"))
        lethal = stake_lethal(st) or rend_lethal(st)
        if not lethal and known:
            return "; ".join(bits) or None
        if st.get("carrier"):
            bits.append(f"{u} is your relic carrier")
        if st.get("seeker"):
            bits.append(f"{u} is your Seeker")
        return "; ".join(bits) or None

    def _absorber_facts(self, st: dict) -> str | None:
        """Round 14 (review11c V3): an absorb by order costs the absorber: a relic carrier or the Seeker, or a unit left
        at or under the same damage (the next such hit defeats it) is the agent's call."""
        ab = str(st.get("absorber") or "").upper()
        if not ab:
            return None
        u = self.units.get(ab) or {}
        bits = []
        if st.get("absorber_carrier") or u.get("carrier"):
            bits.append(f"the absorber {ab} is your relic carrier")
        if st.get("absorber_seeker") or u.get("seeker"):
            bits.append(f"the absorber {ab} is your Seeker")
        # round 17 (review14c L2): the absorber takes the damage before the target's own reductions (FAQ p34); the
        # Lua side's `absorbed` (what the absorber takes) when sent
        hp = st.get("absorber_hp", u.get("hp"))
        dmg = st.get("absorbed") if _number(st.get("absorbed")) else stake_damage(st)
        after = st.get("absorber_hp_after")
        if after is None and isinstance(hp, int | float) and isinstance(dmg, int | float):
            after = hp - dmg
        if isinstance(after, int | float) and isinstance(dmg, int | float) and dmg > 0 and after <= dmg:
            bits.append(
                f"absorbing leaves {ab} at hp {_num(max(after, 0))}"
                + (" (defeated)" if after <= 0 else f", which the same damage ({_num(dmg)}) defeats")
            )
        # fix round 4 (S272 stakes, b3a_s4 L98: "absorbed: M1 survives", then Caldera's Fist's +2 on the damage past
        # the absorber defeated M1): the absorb saves the unit only if the attacker's side does not use the Fist
        pa, pf = st.get("protected_hp_after"), st.get("protected_hp_after_fist")
        if _number(pa) and _number(pf) and pa > 0 >= pf:
            bits.append(
                f"absorbed, {st.get('unit')} survives at {_num(pa)} unless Caldera's Fist is used on the rest (then "
                "defeated)"
            )
        return "; ".join(bits) or None

    def _held_by(self, d: dict, keys, why: str | None) -> bool:
        """Round 14: the guard. True (and the agent's line kept under the decision's id) when `why` says the window is
        at stake and not every order answering it ends in '!'."""
        keys = [k for k in keys if k]
        if not why or (keys and all(k in self.bang for k in keys)):
            return False
        self.held[d.get("id")] = (
            f"ORDER HELD: {self._order_text(keys)} would answer this alone, but {why}: answer it yourself (an order "
            "ending in '!' answers such windows too)"
        )
        return True

    def _swift_keys(self, cards) -> list:
        """The order kinds that name these cards (the guard's '!' check and its line)."""
        keys = []
        for c in cards:
            for k in (f"swift:{c}", f"swift-when:{c}", f"swift-only:{c}", f"swift-if:{c}"):
                if k in self.kinds:
                    keys.append(k)
        if self.decline_swifts:
            keys.append("decline")
        return keys

    def _last_copy(self, card: str) -> str:
        """Round 14 (review11c V13): an order's cast of the last copy in hand says so. Griza run 4 (item 14, b4p s14
        L107-L111: "the order has no card now", then the absorber prompt was cancelled, the card stayed and the order
        cast it again): the cast is not paid yet when the note is given."""
        n = self.hand.get(str(card).lower())
        if n is not None and n <= 1:
            return (
                f" (your last {card} in hand: once the cast resolves the order has no card left; a cancel at its next "
                "prompt keeps the card, and the order stays live)"
            )
        return ""

    def _carrier_hits(self, d: dict) -> str:
        """S269: the Lua side's `carriers_hit` rows (AB.quiet_carriers_hit: { seq, unit, amount, source }, a pure read
        of this round's hits) not named yet, as "M3 lost 3 hp (an attack by E2)"; each row is named at one decision
        only (the same decision applied again names it again). An older game side's plain strings are said as they
        come."""
        rows = d.get("carriers_hit")
        if not isinstance(rows, list):
            return ""
        did = d.get("id")
        seqs = [h["seq"] for h in rows if isinstance(h, dict) and isinstance(h.get("seq"), int)]
        if seqs and max(seqs) < self.hit_max_seq:
            # the record restarted (a reload of the game side): the old numbers mean nothing now
            self.hit_reported = {}
        self.hit_max_seq = max([self.hit_max_seq, *seqs]) if seqs else self.hit_max_seq
        per: dict = {}
        for h in rows:
            if isinstance(h, str):
                per.setdefault(h, [])
                continue
            if not isinstance(h, dict) or h.get("seq") is None:
                continue
            # keyed by the row's own facts too: a restarted number never matches an old hit
            key = (h["seq"], d.get("round"), h.get("unit"), h.get("amount"), h.get("source"))
            if self.hit_reported.get(key, did) != did:
                continue
            self.hit_reported[key] = did
            u = str(h.get("unit") or "?")
            per.setdefault(u, []).append(h)
        parts = []
        for u, hs in per.items():
            if not hs:
                parts.append(u)
                continue
            srcs = [str(h["source"]) for h in hs if h.get("source")]
            total = sum(int(h.get("amount") or 0) for h in hs)
            # S315 (triage6 L27, g002p1: "M1 (-10: an attack by E5)" read as mastery): the health lost, in words
            parts.append(f"{u} lost {total} hp" + (f" ({', '.join(dict.fromkeys(srcs))})" if srcs else ""))
        return ", ".join(parts)

    def apply(self, d: dict):
        """(option code, what it did) when an order answers this decision, else None (wake the agent)."""
        ty = str(d.get("type") or "")
        if prompt_key(d) in NEVER_AUTO:
            return None  # S205 fix round (review F1): no order answers a Demand Spell prompt
        st = d.get("stakes") or {}
        if st.get("damage_prevented"):
            st = dict(st, lethal=False)  # round 12e: the hit is already prevented (a reopened window)
        if ty == "proactive_swift_window":
            # round 12c: every quiet point / swift step where the seat holds a castable swift is a prompt now (the
            # console seat is remote). Passed without waking the agent and with no note, unless a card offered has a
            # 'swift <card> at quiet points' order (then the agent decides); the cards passed are named once a round
            # (Core._quiet_line). Round 14 (review11c V1, SEVERE): a card made castable by an event of this activation
            # (Death Undone after the seat's unit was defeated) always wakes the agent, unless 'swift <card> never'
            # names it
            sw = [o for o in d.get("options") or [] if o.get("kind") == "swift"]
            cards = {str(o.get("card") or "") for o in sw}
            if any(c.lower() in self.swift_quiet for c in cards):
                return None
            trig = {str(o.get("card") or "") for o in sw if swift_trigger(o, d)}
            if any(c.lower() not in self.swift_never for c in trig):
                return None
            # round 18c (review16d X1, SEVERE): the Lua `quiet_guard` (this window's stake: a Seeker, relic carrier,
            # one-defeat unit or sole denier the activating enemy, or an enemy still to act, has a 10% kill chance on;
            # S281: a Seeker or carrier hit this enemy activation, or at half health or less and attackable) wakes the
            # seat instead of the silent pass, once an activation per card and stake; an explicit decline ('swift X
            # never', 'decline swifts') still passes, except the guard's carrier / Seeker rule (an order ending in '!'
            # passes)
            qg = d.get("quiet_guard") if isinstance(d.get("quiet_guard"), dict) else None
            if qg and qg.get("units"):
                open_cards = sorted(
                    c for c in cards if c and c.lower() not in self.swift_never and not self.decline_swifts
                )
                if not open_cards:
                    keys = self._swift_keys(c.lower() for c in cards)
                    if qg.get("carrier_seeker") and self._held_by(d, keys, str(qg.get("text") or "a quiet point")):
                        return None
                else:
                    k = (d.get("round"), qg.get("act"), tuple(open_cards), tuple(sorted(str(u) for u in qg["units"])))
                    if k not in self.quiet_woken:
                        self.quiet_woken.add(k)
                        self.held[d.get("id")] = (
                            f"QUIET POINT: {qg.get('text')}. No order of yours covers this window: answer it ('pass' "
                            "passes; asked once per activation for these units; 'swift <card> never' passes such "
                            "windows)"
                        )
                        return None
            # Griza run 4 (item 12, b4p s18 L97: Somber Surrender passed while the carrier stood at 2 and the enemy
            # held Liastrum Discharge, which then defeated it): damage with no attack roll the public facts show able to
            # defeat the Seeker or a relic carrier this round wakes the seat too, once an activation per card and units
            open_cards = sorted(c for c in cards if c and c.lower() not in self.swift_never and not self.decline_swifts)
            risk = self.quiet_risk(d) if open_cards and callable(self.quiet_risk) else None
            if risk:
                k = ("no_roll", d.get("round"), str(d.get("unit") or ""), tuple(open_cards), tuple(risk[0]))
                # (the same decision applied again wakes again; another one with the same key is passed)
                if self.quiet_risk_woken.setdefault(k, d.get("id")) == d.get("id"):
                    self.held[d.get("id")] = (
                        f"QUIET POINT: {', '.join(open_cards)} castable now; {risk[1]}. No order of yours covers this "
                        "window: answer it ('pass' passes; asked once per activation for these units; 'swift <card> "
                        "never' passes such windows)"
                    )
                    return None
            o = self._opt(d, "pass") or next(
                (x for x in d.get("options") or [] if str(x.get("label")).lower() == "pass"), None
            )
            if not o:
                return None
            self.quiet_passed |= {(d.get("round"), c) for c in cards if c}
            if trig:
                keys = self._swift_keys(c.lower() for c in trig)
                return o[
                    "code"
                ], f"passed {', '.join(sorted(trig))} at a quiet point after its event ({self._order_text(keys)})"
            hit = self._carrier_hits(d)
            if hit:
                # S267 (J): the seat's relic carrier was damaged since the last quiet point named it: said with the pass
                names = ", ".join(sorted(c for c in cards if c))
                return o["code"], (
                    f"passed a quiet point after your carrier was damaged: {hit} "
                    f"({names} castable then; 'swift <card> at quiet points' asks you there)"
                )
            return o["code"], None
        if st.get("decides"):
            return None

        def wakes(kind: str) -> bool:
            # round 13 (review10d X3), round 14 (the guard): a decline never lets a unit die silently, nor a relic
            # carrier or the Seeker take a hit unasked ('never!' and any order ending in '!' keep it silent)
            return self._held_by(d, [kind], self._stake_facts(d, st))

        if ty == "damage_absorb" and (self.absorb or self.absorb_with):
            ab = str(st.get("absorber") or "").upper()
            au = self.units.get(ab) or {}

            def named(group: set) -> bool:
                return bool(ab) and (
                    ab in group
                    or ("carrier" in group and bool(st.get("absorber_carrier") or au.get("carrier")))
                    or ("seeker" in group and bool(st.get("absorber_seeker") or au.get("seeker")))
                )

            if named(self.absorb_with):
                ok = True
            elif named(self.absorb_except):
                # 'absorb never except M10': M10's absorb follows the other absorb rules, else wakes the agent
                ok = self._rule_ok([r for r in self.absorb if r[0] != "never"], st)
            else:
                ok = self._rule_ok(self.absorb, st)
            if ok is False and wakes("absorb"):
                return None
            if ok and self._held_by(d, ["absorb"], self._absorber_facts(st)):
                return None
            o = self._opt(d, "absorb" if ok else "decline") if ok is not None else None
            if o:
                return o["code"], f"{'absorbed' if ok else 'declined to absorb'} for {st.get('unit')} ({o['label']})"
        if ty == "andravons_protection" and self.andravon:
            ok = self._rule_ok(self.andravon, dict(st, damage=min(3, stake_damage(st) or 0)))
            if ok is False and wakes("andravon"):
                return None
            if ok is False:
                o = self._opt(d, "decline")
                return (o["code"], f"declined Andravon's Protection for {st.get('unit')}") if o else None
            if ok:
                cards = [o for o in d.get("options") or [] if o.get("kind") == "discard"]
                cards.sort(key=lambda o: int(re.search(r"\((\d+)\)", o["label"]).group(1)))
                if cards:
                    return cards[0]["code"], f"Andravon's Protection for {st.get('unit')}: {cards[0]['label']}" + (
                        self._last_copy(str(cards[0].get("card") or "")) if cards[0].get("card") else ""
                    )
        if ty == "swift_reaction":
            lob = self._lobotomy_default(d)
            if lob:
                return lob
        if ty == "swift_reaction" and (
            self.swift or self.swift_when or self.swift_never or self.decline_swifts or self.swift_only or self.swift_if
        ):
            echo = st.get("echo") or 0
            sw = d.get("swift_window") or {}
            # round 12c (review9b N11): 'vs' orders answer reaction windows, 'when ... activates' orders activation
            # starts; neither covers the other kind (a 'vs any' cast at the first enemy activation was the fault)
            at_start = self.trigger_kind(d) == "activation"

            def cost_ok(o) -> bool:
                mc = re.search(r"\((\d+)\)", str(o.get("label")))
                return echo - (int(mc.group(1)) if mc else 0) >= self.reserve

            own_start = False
            if at_start:
                uid, flags = self._activating(d)
                # S222 fix round (R4): Lobotomy's any-seat pass on the seat's OWN activating unit: the 'when ...
                # activates' orders (and their seeker / carrier marks) are about ENEMY activations, so none fires here
                own_start = bool(flags.get("own")) or bool(sw.get("own"))
                blind = set()  # cards whose 'can attack' condition the decision gives no reach data for
                # S294 pass 2 (group 6, g067p1 row 182: the order cast Curse of Lethargy as Londriel activated; Spell
                # Immunity let its owner ignore it): no order casts on an activating enemy with Spell Immunity
                sk_ = str(flags.get("skills") or (self.units.get(uid or "") or {}).get("skills") or "")
                immune = None if own_start or not re.search(r"\bSpell Immunity\b", sk_) else uid
                immune_skip: list = []
                for card, who, mark in [] if own_start else self.swift_when:
                    if card in self.swift_never:
                        continue
                    if immune:
                        immune_skip.append(card)
                        continue
                    if who == "seeker" and not flags.get("seeker") or who == "carrier" and not flags.get("carrier"):
                        continue
                    if who not in ("seeker", "carrier", "any") and who != uid:
                        continue
                    if mark:
                        ca = flags.get("can_attack")
                        if isinstance(ca, dict) and not ca:
                            ca = []  # an empty Lua table may come as {} (the mod's JSON encoder)
                        if not isinstance(ca, list):
                            blind.add(card)
                            continue
                        ok = (
                            bool(ca)
                            if mark == "any"
                            else bool(flags.get("can_attack_" + mark))
                            if mark in ("seeker", "carrier")
                            else mark in [str(x).upper() for x in ca]
                        )
                        if not ok:
                            continue
                    for o in d.get("options") or []:
                        if o.get("kind") == "swift" and str(o.get("card") or "").lower() == card and cost_ok(o):
                            # S292 (A9, 133_p1: "as E3 activates" read as the wrong unit): the unit's card is named
                            ucard = flags.get("card") or (self.units.get(uid or "") or {}).get("card")
                            who_txt = f"{uid} ({ucard})" if uid and ucard else (uid or "a unit")
                            return o["code"], f"cast {o['card']} as {who_txt} activates" + self._last_copy(o["card"])
            cards = {str(o.get("card") or "").lower() for o in d.get("options") or [] if o.get("kind") == "swift"}
            if at_start:
                # S292 (A8, 108_p2 / 109_p2 / 110_p1 / 121_p1: 'swift lobotomy if lethal | carrier | seeker' covered no
                # Lobotomy window, so every activation start woke the pilot): at an activation start an 'if' order's
                # carrier / seeker reads "the activating enemy can attack your carrier / Seeker" (its reach check);
                # lethal / dmg>=N cannot be known before any attack; on your own unit's activation none holds. A card
                # whose condition holds wakes you; otherwise its window is declined
                if_cards = {c for c in cards if c in self.swift_if and c not in self.swift_never}
                if_hold = (
                    set()
                    if own_start
                    else {
                        c
                        for c in if_cards
                        if any(
                            cd[0] in ("carrier", "seeker") and flags.get("can_attack_" + cd[0])
                            for cd in self.swift_if[c]
                        )
                    }
                )
                named = (
                    set(self.swift_never)
                    if own_start
                    else {c for c, _, _ in self.swift_when}
                    | self.swift_never
                    | {c for c in cards if c in self.swift_only}
                )
                named |= if_cards - if_hold
                named -= blind - self.swift_never  # no reach data for its condition: it wakes the agent
                if not own_start:
                    # S292 fix round (C7: with no reach data the 'if' order declined silently and the GUARD, reading
                    # the same missing flags, could not wake you): a carrier / seeker 'if' card with no `can_attack`
                    # list wakes you, as a 'when ... can attack' card does
                    ca_ = flags.get("can_attack")
                    if not isinstance(ca_, list) and not (isinstance(ca_, dict) and not ca_):
                        named -= {c for c in if_cards if any(cd[0] in ("carrier", "seeker") for cd in self.swift_if[c])}
                if self.decline_swifts or (cards and cards <= named):
                    # round 14 (review11c V2): the activating unit can attack the seat's carrier or Seeker: woken
                    if self._held_by(d, self._swift_keys(cards), self._stake_facts(d, st, at_start=True)):
                        return None
                    o = self._opt(d, "decline")
                    uid, _ = self._activating(d)
                    note = f"declined a swift window as {uid or 'a unit'} activates" + self._never_note(d, cards)
                    skipped = sorted(
                        {
                            str(x.get("card"))
                            for x in d.get("options") or []
                            if x.get("kind") == "swift" and str(x.get("card") or "").lower() in immune_skip
                        }
                    )
                    if skipped:
                        note += (
                            f" ({', '.join(skipped)} not cast: {immune} has Spell Immunity, its owner may ignore the "
                            "spell)"
                        )
                    return (o["code"], note) if o else None
                return None

            def only_ok(card: str) -> bool:
                # round 9 (review6 c21): the window the bridge says opened (swift_window: what the enemy did)
                cond = self.swift_only.get(card)
                if cond == "attacks":
                    return sw.get("kind") == "attack"
                if cond == "targeted":
                    return bool(sw.get("mine"))
                return True

            for card, vs, who in self.swift:
                if not only_ok(card):
                    continue
                if who and who != st.get("unit"):
                    continue
                if vs == "seeker" and not st.get("seeker") or vs == "carrier" and not st.get("carrier"):
                    continue
                if not st.get("mine", True):
                    continue
                for o in d.get("options") or []:
                    if o.get("kind") == "swift" and str(o.get("card") or "").lower() == card:
                        cost = int(re.search(r"\((\d+)\)", o["label"]).group(1))
                        if echo - cost >= self.reserve:
                            return o["code"], f"cast {o['card']} for {st.get('unit')} ({st.get('window')})" + (
                                self._last_copy(o["card"])
                            )

            def if_holds(card: str) -> bool:
                # round 13 (review10d X8): 'swift <card> if lethal | carrier | seeker | dmg>=N'
                for c in self.swift_if.get(card) or []:
                    if c[0] == "dmg" and (stake_damage(st) or 0) >= c[1]:
                        return True
                    if c[0] == "lethal" and stake_lethal(st):
                        return True
                    if c[0] in ("carrier", "seeker") and st.get(c[0]):
                        return True
                return False

            # decline only when an order covers every swift offered: 'decline swifts', or each card is named
            named = {c for c, _, _ in self.swift} | self.swift_never | {c for c in cards if not only_ok(c)}
            named |= {c for c in cards if c in self.swift_if and not if_holds(c)}
            named -= {c for c in cards if c in self.swift_if and if_holds(c) and c not in self.swift_never}
            if self.decline_swifts or (cards and cards <= named):
                # round 14 (the guard): a decline of a window on the seat's carrier or Seeker, or of a lethal hit
                if self._held_by(d, self._swift_keys(cards), self._stake_facts(d, st)):
                    return None
                o = self._opt(d, "decline")
                names = sorted({str(x.get("card")) for x in d.get("options") or [] if x.get("kind") == "swift"})
                what = (
                    WINDOW_NAMES.get(st.get("window"), st.get("window"))
                    or ", ".join(n for n in names if n and n != "None")
                    or "no swift named"
                )
                on = f" on {st['unit']}" if st.get("unit") else ""
                # S292 (A10, 096_p2: fourteen "declined a swift window (Arcane Mirroring)" lines, none saying after
                # what): the enemy action that opened it (the Lua swift_window text)
                ma_ = re.search(r"THE ENEMY'S 1-AP ACTION that opened it: ([^.]+)", str(sw.get("text") or ""))
                if ma_:
                    what = f"{what}: {ma_.group(1).strip()}"
                note = f"declined a swift window{on} ({what})" + self._never_note(d, cards)
                return (o["code"], note) if o else None
            return None
        if ty == "retaliation_offer" and self.retaliate:
            mode = self.retaliate.get(str(d.get("unit") or "").upper()) or self.retaliate.get("*")
            if mode:
                o = self._opt(d, "retaliate" if mode == "always" else "decline")
                if o:
                    return o[
                        "code"
                    ], f"{'retaliated' if mode == 'always' else 'declined retaliation'} ({d.get('unit')})"
        if ty == "knockback_decision" and self.push:
            # S176 (f12): the menu lists the distances ascending and the "no push" row LAST (round 16, D11), so
            # "the first push row" was push 1" and "the last" was no push: pick each by its label
            pushes = [o for o in d.get("options") or [] if o.get("kind") == "push"]
            none = [o for o in pushes if str(o.get("label") or "").lower().startswith("no ")]
            dists = [o for o in pushes if o not in none]
            o = (dists[-1] if dists else None) if self.push == "max" else (none[0] if none else None)
            if o:
                return o["code"], o["label"]
        about = str(d.get("about") or "").lower().replace(" ", "_").replace("'", "")
        name = ty if ty in self.prompts else next((n for n in self.prompts if n and (n in ty or n in about)), None)
        if prompt_key(d) == "bloodboil":
            # S207: keyed apart -- only its own order answers it, never one for the cast-cost optional_discard
            name = "bloodboil" if "bloodboil" in self.prompts else None
        mode = self.prompts.get(name) if name else None
        if mode:
            opts = d.get("options") or []
            no = [
                o
                for o in opts
                if o.get("kind") in ("decline", "pass")
                or re.match(r"^(decline|pass|do not|no |skip|cancel)", str(o.get("label")).lower())
            ]
            yes = [o for o in opts if o not in no]
            o = (no or [None])[0] if mode == "never" else (yes or [None])[0]
            # round 14 (the guard): a decline by 'decline <prompt> always' / 'legacy <prompt> never' where the seat's
            # carrier or Seeker, or a lethal hit, is at stake wakes the agent
            # faults7 #53 (Londriel b1i_s3: 'decline spell_immunity always' held at every one of the seat's own spells
            # on its Seeker): 'do not ignore' at the seat's OWN spell keeps it, nothing of the seat's is at stake (the
            # Lua INFO line marks it "(your own spell)"); an own damage spell on it (a Cataclysmic Blast) still holds
            own_spell = (
                name == "spell_immunity"
                and "(your own spell)" in str(d.get("info") or "")
                and str(d.get("about") or "") not in direct_damage_cards()
                and not stake_lethal(st)
            )
            if o and o in no and not own_spell and self._held_by(d, [f"prompt:{name}"], self._stake_facts(d, st)):
                return None
            if o:
                return o["code"], f"{ty}: {o['label']} (standing order)"
        if ty == "end_phase_claim_order" and self.claim:
            want = "first" if self.claim == "first" else "second"
            o = next((x for x in d.get("options") or [] if want in str(x.get("label")).lower()), None)
            if o:
                return o["code"], f"claim order: {o['label']}"
        return None


class StepUnavailable(Exception):
    """S178 round 5 (L6): a query a plan step needs cannot be answered right now (Core._step_query)."""


# S181 fix round T-G D2: the engine's swift window ids in plain words, the same table as agent_view.lua's
# AB.WINDOW_NAMES (tests/test_s181_fix.py compares them)
WINDOW_NAMES = {
    "action_phase_any": "any time in the action phase",
    "action_resolved": "after an enemy action",
    "after_attack_roll": "after the attack roll",
    "ally_lethal_damage": "lethal damage to an ally",
    "attack_declared": "attack declared",
    "damage_about_to_be_dealt": "before damage is dealt",
    "damage_suffered": "damage suffered",
    "enemy_activation_start": "enemy activation start",
    "enemy_defeated": "enemy defeated",
    "first_activator_declared": "first activator declared",
    "hit_scored": "hit scored",
    "spell_play": "spell played",
}
WINDOW_IDS = {v: k for k, v in WINDOW_NAMES.items()}
# S222 fix round (R4): agent_view.lua's AB.OWN_ACTIVATION_WINDOW, the same window opened on the seat's own unit
OWN_ACTIVATION_WINDOW = "your unit's activation start"
WINDOW_IDS[OWN_ACTIVATION_WINDOW] = "enemy_activation_start"

# S181 fix round T-D: the tails a 'move toward' option's label carries, as the agent reads it (built where the labels
# are made: agent_view.lua's move menu and granted_options add " [crosses Hazardous N]" after the goal's name and
# AB.left_words' distance; this file's OPTIONS line adds " (#k of that label)", "@(x,z)", " [NAP]" and
# " (on activation: ...)"); the name and distance brackets are judged in _match_step
MENU_TAILS = re.compile(
    r"\s*(?:\[crosses hazardous \d+\]|@\(\s*-?[\d.]+\s*,\s*-?[\d.]+\s*\)|\[\d+(?:\.\d+)?ap\]|\(#\d+ of that label\)"
    r"|\(on activation:[^()]*\))\s*"
)

# S181 item 6: the adapters' own query failures (adapter.py, http_adapter.py), as their error texts start
BRIDGE_ERRORS = (
    "the game is busy",
    "unknown query",
    "the query failed",
    "the mod reconnected",
    "no result",
    "the TTS mod is not connected",
    "the game did not answer the query",
    "the game is still computing this query",
)


class Core:
    def __init__(self, adapter: GameAdapter, routine=DEFAULT_ROUTINE, auto_single: bool = True, two_seat: bool = False):
        self.adapter = adapter
        # a two-agent game: the other seat is a pilot too, so an act returns when the opponent is to decide, except
        # for a reaction window a step opened mid-activation (_through_window: a decline lets the plan go on), and a
        # wait that times out says so as {"status": "waiting", "who": "opponent"}
        self.two_seat = two_seat
        self.my_seeker: str | None = None  # S267 (L): the seat's Seeker key, from the first view (_view_lines)
        self._step_card: str | None = None  # S267 (E): the card of the agent's last explicit step (_deliver)
        self._step_dec: tuple | None = None  # S269: once the act ended, the one prompt that card still names
        self.act_wait_s = 5.0 if two_seat else MAX_WAIT
        # two seats: how long a plan waits for the opponent to answer a reaction window one of its steps opened
        # mid-activation (a decline lets the plan go on; anything else stops it)
        self.window_wait_s = MAX_WAIT
        # round 18 (review15b / 15c: 18 to 49 "waiting (again)" replies a game in long enemy turns): a two-seat wait
        # blocks up to TWO_SEAT_WAIT (the CLI's HTTP call allows 120 s); a single seat keeps MAX_WAIT
        self.max_wait = TWO_SEAT_WAIT if two_seat else MAX_WAIT
        # efficiency pass: how long a two-seat act that passed the turn waits on for this seat's next decision (0: it
        # returns at once, for a driver that plays both seats from one thread)
        self.act_fold_s = TWO_SEAT_WAIT
        self.routine = set(routine)
        self.auto_single = auto_single
        self.cur: dict | None = None
        self.last: dict = {}  # the last rendered line of each view element
        self.stats = {"wakeups": 0, "auto_answers": 0, "steps": 0, "refusals": 0, "acts": 0}
        self.by_type: dict = {}
        self.auto_by_type: dict = {}
        self.sizes: dict = {"full": [], "update": [], "act": []}
        self.events: list[str] = []
        self.events_all: list = []  # faults of runs 10-11 (5a): the last shown EVENTS block whole ('state events')
        # faults of runs 10-11 (5a): every card of this seat's units seen this game (an event names a unit by card)
        self.own_cards_seen: set = set()
        self.over: dict | None = None
        self.link_epoch: int | None = None  # the mod adapter's hello counter at the last decision (None: console)
        self.reconnect_note = False  # the next view says the game reconnected
        self.terrain_shown: bool | str = False  # "placing": during setup placement (the list is shown as it grows)
        self.terrain_last: list = []  # the terrain lines last shown
        self.quiet_shown: set = set()  # the quiet-point swifts already named (_quiet_line)
        self.steps_shown = 0
        self.mastery_by_round: dict = {}
        self._extra_steps: list = []
        self._plan_after: list = []  # faults of runs 10-11 (item 14): the plan's steps after the one being matched
        self._plan_rest: list | None = None  # S292 fix round (C4): the same, also mid-run, for the CLOSED IN stop
        self.orders = Orders()
        self.orders.quiet_risk = self._quiet_no_roll  # Griza run 4 (item 12)
        self._quiet_deck: tuple | None = None  # its own `deck enemy` read (the hints' _low_deck is left as it is)
        self._deck_raised: tuple | None = None  # (public-state key, the exception) of a `deck enemy` query that raised
        self._nr_said: dict = {}  # S275: uid -> (round, fact) of the no-roll tail last printed (Core._no_roll_tails)
        self._nr_pending: dict = {}  # S275: uid -> (round, fact) of the tails in the last view's lines
        self.order_notes: list[str] = []
        self.trail = lambda fn, args, reply: None  # set by the session: the agent-facing record
        self.seat: str | None = None
        self.alarms: list[str] = []  # what the enemy did to the agent's units since the plan's last activation
        # (live_g3, fault 1) a plan whose last sent step the game had not confirmed when the act returned (a slow TTS):
        # its remaining steps, carried out by the next wait when the confirmation and this seat's next decision come
        self.paused_plan: dict | None = None
        self._ans_round = None  # the round of this seat's last answered decision
        self.stat_keys: dict = {}  # unit id -> its printed-stats part, shown again only when it changes
        self.score: tuple | None = None  # (your mastery, the enemy's, the win mark) of the last view
        self.hand_types: dict = {}  # card name (lower case) -> its type, from the last view's hand
        self._melee_next: str | None = None  # the enemy the plan's next step attacks (a move step's intent)
        self._melee_cost: int | None = None  # the AP that attack costs (0: the reach leg, already judged)
        self._plan_sent = False  # a step of the running plan was sent (the last view's echo / hand may be stale)
        self.units_now: dict = {}  # unit id -> its entry in the last view
        self.hand_costs: list = []  # (card, cost) of the seat's hand in the last view
        self.end_all_round = None  # round 10: the round an 'end all' was sent in and has not finished (it goes on)
        self.end_all_force = False
        self.end_all_except: set = set()  # round 14: the units an 'end all except M1' leaves (kept while it goes on)
        self._ea_except: set = set()
        self.end_all_declined: dict = {}  # round 14: round -> the optional prompts 'end all!' declined (said once)
        self.end_all_snap: dict | None = None
        self._end_all_paused = False
        self.end_all_budget_s = 45.0  # an 'end all' waits through the opponent's activations this long per call
        # LD3-2: the whole act call's budget (the session caps it below its reply bound) and the session's release
        # event (a newer call of the seat ends this call's waits)
        self.call_s = ACT_CALL_S
        self.interrupt = None
        self._bound_base = None  # the session's record of the uncapped waits
        self.play_round = None  # S174: the round the PLAY line was last shown in as the round's first
        self.play_key = None  # S174: the (round, unit) menu it was last shown at
        # round 12b
        self.labels_seen: dict = {}  # an answer label (lower case) -> the prompt type it was offered at
        self.deck_alarm: dict | None = None  # the seat's own `!!! DECK` alarm in the last view (its facts)
        self.deck_stop_round = None  # the round 'end all' last stopped on that alarm (once a round)
        self.echo_now = None  # the seat's echo in the last view
        self.round_now = None
        self.active_rim: dict = {}  # enemy id -> rim distance from the active unit, the last view's
        self.active_id: str | None = None
        self.mastery_seen: dict = {}  # round -> every total this seat's views showed in it
        self._ended: list = []  # the units an 'end all' run ended
        self.view_no = 0  # views read so far (a plan's outcome lines need a view taken after it)
        self.game_seen = None  # S-D: the mod adapter's game id at the last decision (None: not a mod game)
        # round 13
        self.shown: tuple | None = None  # (id, type) of the decision last rendered to the seat
        # S180 (owner ruling "the bridge numbers what it shows"): ((id, gen, type), N) of the decision last shown as
        # DECISION #N, and ((id, gen, type), refused) of this seat's last answer (_shown_no)
        self.shown_no: tuple | None = None
        self._dno_ans: tuple | None = None
        # S180 fix round (REVIEW180B m3): (game id, shown_no) of the Core a second start_mod_game replaced
        self._carry_no: tuple | None = None
        self.facts_dec = None  # S178 round 6 (D43): the decision id the last view's facts (BEST SHOTS) were read for
        self.hand_now: list | None = None  # the last view's hand (None: the view had no hand list)
        self.text_seen: set = set()  # cards whose text a HAND line has shown this game
        self.texts_noted = False  # the "texts at first sight" note was given
        self.last_full: tuple | None = None  # (decision id, text) of the last 'state full' reply
        self.kp_footer = False  # the kill plan's fixed footer was shown this game
        self.echo_pending = None  # the echo before a cast whose prompts are still open (its line waits for it)
        # S260 fix round: the card of a cast step whose prompts were still open, unpaid, at the end of the last reply
        self.cast_unpaid: str | None = None
        self.own_claim: dict = {}  # husk id -> the seat's units the view says can claim it now
        # round 13b: the last view's race.me.attackable (the Lua side's reach check for every unit; None: not sent)
        self.race_attackable: list | None = None
        # round 14
        self.info_seen: dict = {}  # prompt type -> (round, INFO text) last shown
        self.forty_noted: set = set()  # the sides whose 40+ total the 40 rule was said beside
        self.roster_round = None  # the round the whole roster was last shown in
        # round 15
        self.first_answer: tuple | None = None  # (decision id, label, round) of the seat's last first-activator answer
        self.ends_said: set = set()  # (round, card) of an own-defeat stop already given (A11: once a round per card)
        self.terrain_game = False  # the whole TERRAIN list was shown once this game ('state terrain' repeats it)
        self.deck_end_key: str | None = None  # the Lua side's race.me.deck_end_key of the last view
        self.deck_end_parts: list | None = None  # the DECK END parts last shown (only the changed ones again)
        self.deck_stop_said = None  # the round the no-kill 'end all' line was said in
        self.race_kills = None  # the last view's race.me.kills / spell_kills (None: not sent)
        self.race_spell_kills = None
        self.moves_noted = None  # C10: the round the sample-moves line was said in
        self._pick_card: str | None = None  # C5: the card a 'runefold <card>' step picks at its runefold_pick
        # round 16
        # S317 (triage7 A10): (round, unit, x, z) of landings whose EXPOSURE a move stop showed
        self.exposure_shown_at: set = set()
        self._want_target: str | None = None  # E9: the unit a 'skill X on M4' step sent as the plain row must get
        self.render_round = None  # G9: the round of the last rendered view (a round turned in between: a marker)
        self.render_score: tuple | None = None  # G9: (you, enemy) mastery at that view
        self.render_hand: list | None = None  # G9: the hand card names at that view
        self.render_used: dict = {}  # G9: husk id -> who used it, at that view
        self.husks_used: dict = {}  # husk id -> "you" / "enemy" / "" of the last view's used husks
        self.end_drop_said = False  # the long "steps after an 'end' are dropped" text was given this game
        self.declines_by_hand: dict = {}  # efficiency: swift card set -> swift windows declined by hand this game
        self.decline_noted: set = set()  # the card sets a standing-order note was given for
        self.opt_text_seen: set = set()  # (card, text) of a swift option text a reaction window showed this game
        self.deploy_block: str | None = None  # the setup DEPLOYMENT block last shown
        self.waits_said = 0  # plain "waiting" replies given (the second and later are short)
        # round 17 (M1 / K7): the other seat's cast lines held until the cast resolves (card -> [(head, part)])
        self.cast_hold: dict = {}
        self.cast_played: set = set()  # cards whose played line came before their held steps (public then)
        # round 18 (ruling 40): the game side's walk marks: walk id -> held parts; the walk ids seen played
        self.walk_hold: dict = {}
        self.walk_played: set = set()
        self.stops_said: set = set()  # round 18 (R2): (round, unit, reason) of a landing stop already made
        # faults8 gap 1: (round, unit, goal) of a 'move toward' that a stop was shown for (Core._bang_farther)
        self.move_stop_shown: set = set()
        # S294 pass 2 (group 1): (round, unit, goal) -> {leg index: the stop keys shown for it} of a 'move toward X all'
        # whose stop was shown; (round, unit, x, z) -> {"mid", "shown"} of each later leg queued as a typed move
        self.legs_shown: dict = {}
        self.legs_queued: dict = {}
        self.terrain_rows: list = []  # faults8 F3b: the last full view's terrain rows (terrain does not move)
        self._turn_passed = False  # round 18 (R4): the last act's reply passed the turn
        self.first_strike_seen: tuple | None = None  # round 18: (decision id, the first-strike AT STAKE text)
        self.std_list: str | None = None  # round 18b (P4 / T3): the last `opp.standard_list` seen
        self.deck_enemy_said = False  # round 18 (P4): the `deck enemy` command named once a game
        self.done_said: set = set()  # round 18 (P1 / S6): (round, staged names) of a 'done' stop already made
        self._auto_activated: str | None = None  # the unit an auto-answered unit choice activated (said once)
        self._auto_label: str | None = None  # its option's words ("M8 (Cabra Mauler)")
        self.notwin_said: set = set()  # E7: (round, card) of a hand swift a reaction window's line named
        # faults7 #41: (unit, skill lower case) -> (the skill's name, the unit's AP before it), sent in the running plan
        # in this activation (review P5: cleared at each plan and unit choice; Endless Rage activates a unit again)
        self.skills_used: dict = {}
        self.no_target_said: set = set()  # faults7 #42: the cards whose NOT OFFERED condition was said this game
        self._repeat_stops: list = []  # faults7 #8: the repeat danger stops of the landing being judged (_stops)
        self.sums_left_said = False  # H3: the spell sums' left-out list was said this game
        # S292 fix round (C8: a second game in the same session never showed them again): the ORDER FORMS and END ALL
        # help blocks are said once a game
        self.orders_help_said = False
        self.end_all_help_said = False
        self.noattack_said = None  # H15: the round the 'end all' no-kill line was said in
        # S175 (anti-passivity round 2): the last view's BEST SHOTS (the Lua side's me.best_shots), the deck-end
        # standing (me.standing.result), the round of the seat's last attack (me.last_attack_round), the round an
        # attack or a charge of this seat was last sent in (between views), the round the passive-round stop was made
        self.best_shots: dict | None = None
        self.gains_live = False
        self.standing: str | None = None
        self.last_attack_round = None
        self.attack_sent_round = None
        self.passive_stop_round = None
        self._react_card: str | None = None  # fix round 4: the card of the reaction's unit at stake
        self.help_seen: set = set()  # efficiency pass: the prompt types whose PROMPT_HELP was shown this game
        # the strategy layer (strategy_on): the switch, the round its card was last shown in, trigger -> the round its
        # line was last said in, and the strategy state a
        # replaced Core of the same TTS game hands on (session.carry_numbering: game id, round, said)
        self.strategy = strategy_on()
        self.strat_round = None
        # the enemy-deck facts read for the hints (Core._enemy_piles: key, facts); per hint, the failures (summary,
        # the session record)
        self._low_deck: tuple | None = None
        # the seat's own deck's ranged share once its `deck` answer showed most of it (Core._note_own_deck)
        self._own_share: float | None = None
        # the seat's own `deck` answer last read {card: copies}, and whether a card it was seen with is not its Seeker's
        # printed list (Core._own_share_now)
        self._own_deck_seen: dict | None = None
        self._own_foreign = False
        self.trigger_failures: dict = {}
        # the hints (_hint_lines): key -> {m, round, present} of each fact said or dropped; the facts waiting to be
        # shown; per hint the lines shown this game, per (hint, round) and per round
        self.hint_state: dict = {}
        self.hint_pending: dict = {}
        self._hint_seq = 0
        self.hint_counts: dict = {}
        self.hint_round_counts: dict = {}
        self.hints_round: dict = {}  # (kind, round) -> lines shown
        self.hint_kind_counts: dict = {}  # kind -> lines shown this game
        self._hint_last: list = []
        self._hint_shown_since: list = []  # the hints shown since the session record last took them
        self.view_record: str | None = None  # a views.jsonl path (session.py, AGENT_BRIDGE_RECORD_VIEWS=1)
        self._hint_failed: dict = {}  # hint -> the round it last raised in (not run again that round)
        self._carry_strat: tuple | None = None
        self._strat_tail = ""  # the strategy lines the last _render ended with ("\n" + line each)
        # the lookups (lookups_on; docs/dev/agent_lookups.md): the switch, the calls per form this game, the
        # (round, unit) pairs `threats <unit>` was called for (the pointer is not shown for them), the start lines
        # shown, the last view read (the lookups answer from it, never building a new one when there is one)
        self.lookups = lookups_on()
        self.lookup_calls: dict = {f: dict.fromkeys(LOOKUP_OUTCOMES, 0) for f in LOOKUP_FORMS}
        self.lookup_seen: set = set()
        self.lookups_started = False
        self._lookup_bypass = False
        self.view_now: dict | None = None
        # the game plan and the lessons (game_plan_on / lessons_on; docs/dev/agent_game_plan.md): the switches; the
        # plan (game_plan.Plan, None while off); the start block shown (and its round); the first act's one stop said;
        # the round of the last reminder; the seat's own starting list (its `deck` answer and hand at its first
        # decision in setup); the deck lists read for the material and the refusals; the end-of-game line said; the
        # lessons' counts
        self.plan_switch = game_plan_on()
        self.lessons_switch = lessons_on()
        # the switches were set for this seat alone (set_seat_switches; a two-agent host's --game-plan-seat /
        # --lessons-seat): the handbook then reads them, not the host's (seat_handbook_kw)
        self.seat_switched = False
        # S322: the seat's own lookups switch (set_seat_switches with --lookups-seat; None: the host's, as before) and
        # whether the Seeker's combo sheet is shown (_sheet_lines; on for every agent seat unless that switch is off)
        self.lookups_switch: bool | None = None
        self.sheet_on = True
        # S323: the seat's own deck guide switch (set_seat_switches with --guide-seat; None: the host's switch,
        # tuned_guides_on)
        self.guide_switch: bool | None = None
        self.plan_parts = plan_parts()
        self.plan = None
        self._ensure_plan()
        self.plan_started = False
        self.plan_start_round = None
        self.plan_stop_said = False
        self.plan_first_stop = False
        # (2026-12-24) the game plan's start line said (the seat's first R1 deploy decision); a Core made later in the
        # game (no plan stop, one line); the rule nudges (plan_rules.Nudges.to_dict: once per rule per round); the
        # Seeker's sheet shown (once a game, every agent seat)
        self.plan_game_said = False
        self.plan_late = False
        self.plan_nudges: dict = {}
        self.sheet_said = False
        self.plan_own: dict | None = None
        self.plan_own_full = False  # plan_own read before any card left the deck and hand (the lessons' fingerprint)
        self._plan_lists_cache: dict | None = None
        self.lessons_said = False
        self.lessons_calls = {"read": 0, "written": 0, "refused": 0, "consolidated": 0}
        self.lesson_entry: dict | None = None  # this game's stored lesson (a second write replaces it)
        # the consolidation's ask said this game, the notes it showed (what `lessons consolidate` replaces), and the
        # one consolidation of the game done (docs/dev/agent_game_plan.md, "Decks and consolidation")
        self.lessons_asked = False
        self.lessons_ask_rows: list | None = None
        self.lessons_consolidated = False
        # S298: the mined notes' state of this game (fresh_notes_state), the game folder (session.py sets it: the game
        # report is kept there) and whether this reply showed the plan again (the notes' withdrawals wait for it)
        self.notes_state = fresh_notes_state()
        self.game_dir = None
        self._reshown_now = False
        self._carry_plan_game = None  # the game id whose plan session.carry_numbering carried over
        self._plan_skip = False  # (2026-12-23) `plan skip` is answering the table's planning step
        self.host_seekers: tuple | None = None  # (mine, enemy) as the host started the game (session.py sets it)
        self.ended: dict | None = None  # {"outcome", "round"} of a game conceded or stopped (session.py sets it)

    # the fields a new game in the same session keeps (the session's counters, the agent's own policy, the wiring)
    KEEP_ACROSS_GAMES = (
        "adapter",
        "two_seat",
        "act_wait_s",
        "window_wait_s",
        "max_wait",
        "act_fold_s",
        "routine",
        "auto_single",
        "stats",
        "by_type",
        "auto_by_type",
        "sizes",
        "orders",
        "trail",
        "seat",
        "end_all_budget_s",
        "call_s",
        "interrupt",
        "_bound_base",
        "strategy",
        "trigger_failures",
        "view_record",
        "lookups",
        "plan_switch",
        "lessons_switch",
        "seat_switched",
        "lookups_switch",
        "sheet_on",
        "guide_switch",
        "game_dir",
    )

    # the game plan's and the lessons' state of one game: a re-pairing in the same game carries it at once
    # (session.carry_numbering); a first decision from another game resets it (_reset_plan_state)
    PLAN_STATE = (
        "plan",
        "plan_started",
        "plan_start_round",
        "plan_stop_said",
        "plan_first_stop",
        "plan_game_said",
        "plan_late",
        "plan_nudges",
        "sheet_said",
        "plan_own",
        "plan_own_full",
        "_plan_lists_cache",
        "lessons_said",
        "lessons_calls",
        "lesson_entry",
        "lessons_asked",
        "lessons_ask_rows",
        "lessons_consolidated",
        "notes_state",
    )

    def _reset_plan_state(self) -> None:
        """A fresh plan and lessons state (the switches as they are): the carried state belonged to another game."""
        self.plan = None
        self._ensure_plan()
        self.plan_started = False
        self.plan_start_round = None
        self.plan_stop_said = False
        self.plan_first_stop = False
        self.plan_game_said = False
        self.plan_late = False
        self.plan_nudges = {}
        self.sheet_said = False
        self.plan_own = None
        self.plan_own_full = False
        self._plan_lists_cache = None
        self.lessons_said = False
        self.lessons_calls = {"read": 0, "written": 0, "refused": 0, "consolidated": 0}
        self.lesson_entry = None
        self.lessons_asked = False
        self.lessons_ask_rows = None
        self.lessons_consolidated = False
        self.notes_state = fresh_notes_state()

    def set_seat_switches(
        self, plan: bool, lessons: bool, lookups: bool | None = None, guide: bool | None = None
    ) -> None:
        """This seat's own game plan and lessons switches (a two-agent host with --game-plan-seat / --lessons-seat;
        docs/dev/agent_game_plan.md, "Per-seat switches"), set before its first decision: a seat with both off reads
        what a host without the switches gives (no start block, the commands refused, no handbook section).
        S322: `lookups` (--lookups-seat; None: unchanged) is the seat's lookups AND its combo sheet: off, the seat gets
        no sheet, no lookups' start line or pointer, no lookups' handbook section (cli.check_request refuses `threats`
        / `combos` for it). S323: `guide` (--guide-seat; None: unchanged, the host's switch) is the seat's tuned deck
        guide (True: its handbook and the plan's copy check read DECKS_TUNED.md's section for its Seeker when there is
        one; False: the released DECKS.md)."""
        self.plan_switch, self.lessons_switch = bool(plan), bool(lessons)
        self.seat_switched = True
        if guide is not None:
            self.guide_switch = bool(guide)
        if lookups is not None:
            self.lookups_switch = bool(lookups)
            self.lookups = bool(lookups)
            self.sheet_on = bool(lookups)
        self.plan = None
        self._ensure_plan()

    def _ensure_plan(self) -> None:
        """A fresh plan book (game_plan.PlanBook: the setup plan, the game plan, their versions, the round check)
        while the game plan's switch is on and game_plan.py is installed (None otherwise)."""
        if self.plan_switch and self.plan is None:
            mod = _game_plan_module()
            self.plan = mod.PlanBook() if mod is not None else None

    def _book(self):
        """The plan book, or None while the switch is off. What a re-paired connector carried (PLAN_STATE) is taken
        as a book (game_plan.PlanBook.adopt: a book, its to_dict data, an older three-part plan)."""
        p = self.plan
        if p is None:
            return None
        mod = _game_plan_module()
        if mod is not None and not isinstance(p, mod.PlanBook):
            self.plan = p = mod.PlanBook.adopt(p)
        return p

    def _plan_flush(self) -> None:
        """The plan book's queued trail rows (kind `plan`, docs/dev/agent_game_plan.md "What is recorded") written."""
        book = self.plan
        drain = getattr(book, "drain_events", None)
        if not callable(drain):
            return
        for ev in drain():
            self.trail("plan", ev, "")

    def _new_game(self) -> None:
        """S-D: a decision after this seat's game ended, or from another TTS game id (the player started a new game
        at the table): everything rendered so far belonged to the old game, so the next view is a full one."""
        keep = {k: getattr(self, k) for k in self.KEEP_ACROSS_GAMES}
        Core.__init__(self, self.adapter)
        self.__dict__.update(keep)
        self.plan = None
        self._ensure_plan()  # a new game, a new plan (the switch as the session had it)
        self.orders.quiet_passed = set()
        self.orders.quiet_woken = set()
        self.orders.quiet_risk_woken = {}
        self.orders.hit_reported = {}  # S269: the damage rows named belong to the old game
        self.orders.hit_max_seq = 0

    def _check_new_game(self, d: dict) -> None:
        if d.get("status") != "decision":
            return
        key = getattr(self.adapter, "game_id", None)
        if self.over is not None or (key is not None and self.game_seen is not None and key != self.game_seen):
            self._new_game()
        prev_epoch = self.link_epoch  # read AFTER a new game reset it: a new game is not a reconnection
        if self._carry_no is not None:
            # S180 fix round (REVIEW180B m3): the replaced Core's count goes on only in the same game
            gid, sn = self._carry_no
            self._carry_no = None
            if key is not None and key == gid and self.shown_no is None:
                self.shown_no = sn
        if self._carry_plan_game is not None:
            # session.carry_numbering gave this Core the replaced Core's plan at once: kept in the same TTS game only
            gid = self._carry_plan_game
            self._carry_plan_game = None
            if key is None or key != gid:
                self._reset_plan_state()
        if self._carry_strat is not None:
            # a re-paired Core of the same TTS game: the round card already shown, the hints' state, caps and counts
            # go on (session.carry_numbering)
            gid, rnd, said = self._carry_strat
            self._carry_strat = None
            if key is not None and key == gid:
                if self.strat_round is None:
                    self.strat_round = rnd
                for k, x in said.items():
                    setattr(self, k, x)
        if key is not None:
            self.game_seen = key
        epoch = d.get("link_epoch")
        if epoch is not None:
            self.link_epoch = epoch
            if prev_epoch is not None and epoch != prev_epoch:
                # the mod said hello again (a reconnect or a reload): the cached decision and everything rendered so
                # far belong to the old link, and unit codes may have changed
                self.cur = None
                self.last = {}
                self._nr_said = {}  # S275: the full view below carries the no-roll tails again
                self.terrain_shown = False
                self.reconnect_note = True

    # ------------------------------------------------------------------ S180: the decision number
    @staticmethod
    def _dkey(d: dict | None) -> tuple:
        """A decision's identity on the game side: (id, generation, type). A re-send (a reconnect, a stale answer's
        re-send, an unchanged refusal) has the same; a reload's decisions have a new generation."""
        d = d or {}
        return (d.get("id"), d.get("gen"), d.get("type"))

    def _shown_no(self, d: dict) -> int:
        """S180 (owner ruling: "the bridge numbers what it shows; only the agent seat's own resolutions count"): the
        number this seat reads in `DECISION #N` for decision `d`, given when it is shown. One per distinct decision
        shown to this seat, counted from 1 in this Core (each seat of a two-seat game has its own): the same for the
        same decision sent again, and for the ONE re-ask of the decision last shown straight off this seat's own
        refused answer to it (the decision that answer's reply named as next, or a body marked `refused`: the mod's
        re-raise under a new id); anything else is the next number. The re-ask mark is spent by the first other
        decision shown, whatever it is (S180 fix round, REVIEW180B M1: a decision taken by the bot, by the two-seat
        timeout or by a slow carry, then another of the same type, never shares a number). Decisions the bridge
        answers itself and a plan's inner steps are not shown and take none. Never the game side's id."""
        key = self._dkey(d)
        sn = self.shown_no
        if sn is not None and sn[0] == key:
            return sn[1]
        a = self._dno_ans
        self._dno_ans = None  # spent: by this re-ask, or by any other decision shown
        if (
            sn is not None
            and a is not None
            and a[0] == sn[0]
            and d.get("type") == sn[0][2]
            and (bool(d.get("refused")) or (a[1] and a[2] == key))
        ):
            self.shown_no = (key, sn[1])
            return sn[1]
        n = (sn[1] if sn is not None else 0) + 1
        self.shown_no = (key, n)
        return n

    def _shown_no_of(self, d: dict | None) -> int | None:
        """The number decision `d` was shown under, or None when it is not the decision last shown."""
        sn = self.shown_no
        return sn[1] if sn is not None and d is not None and sn[0] == self._dkey(d) else None

    def _answered(self, d: dict, r) -> None:
        """S180: this seat's last answer (any: the agent's step, a plan's, a routine one): (its decision, whether the
        engine refused it -- an adapter error is not the engine's refusal --, the decision its reply named next)."""
        refused = isinstance(r, dict) and bool(r.get("refused")) and not r.get("error")
        nxt = r.get("next") if isinstance(r, dict) else None
        nkey = self._dkey(nxt) if isinstance(nxt, dict) and nxt.get("status") == "decision" else None
        self._dno_ans = (self._dkey(d), refused, nkey)
        self._ans_round = d.get("round") if isinstance(d, dict) else None

    def taken_elsewhere(self) -> None:
        """S180 fix round (REVIEW180B M1): the decision this seat was shown was answered for it (the two-seat timeout's
        built-in bot): an act on it is refused, and no later decision is its re-ask."""
        self.cur = None
        self._dno_ans = None

    # the adapters' stale-answer texts (http_adapter.py answer(), bridge.lua answer()): "(a newer decision is
    # pending)" / "(it is no longer pending)"; an older text "(current Y)" is read by what Y says
    STALE_ID = re.compile(r"\bstale decision id (\d+) \(([^)]*)\)")
    DECISION_ID = re.compile(r"\bdecision (\d+)\b")

    def _shown_ids(self, text: str) -> str:
        """S180: an adapter message naming a decision by the game side's id, as this seat reads it: its shown number,
        or "that decision" for one it was not shown under a number. Only what the adapter said is said (S180 fix
        round, REVIEW180B M2): a newer decision is pending only when the adapter says so."""
        sn = self.shown_no

        def no(gid: str) -> int | None:
            return sn[1] if sn is not None and str(sn[0][0]) == gid else None

        def stale(m) -> str:
            gid, why = m.group(1), m.group(2)
            if why.startswith("current "):
                cur = why[len("current ") :]
                why = "it is no longer pending" if cur in ("None", gid) else "it is no longer the one pending"
            n = no(gid)
            return f"stale decision #{n} ({why})" if n is not None else f"that decision is stale ({why})"

        def plain(m) -> str:
            n = no(m.group(1))
            return f"decision #{n}" if n is not None else "that decision"

        return self.DECISION_ID.sub(plain, self.STALE_ID.sub(stale, text))

    # ------------------------------------------------------------------ helpers
    def _routine(self, d: dict) -> bool:
        ty = str(d.get("type") or "")
        if prompt_key(d) in NEVER_AUTO:
            return False  # S205 fix round (review F1): even its one answer (an empty hand's decline) is the agent's
        if any(ty == r or ty.startswith(r + ":") for r in self.routine):
            return True
        if TARGET_PROMPTS.search(ty):
            return False  # a target is the agent's choice, even with one option
        if ty.startswith("deploy_swap_") or any(o.get("kind") == "swap" for o in d.get("options") or []):
            return False  # round 13b (engine S160): an open attachment swap is the agent's choice
        # only when the engine itself has one legal answer: a list the bot trimmed to its own choice is not that
        return self.auto_single and bool(d.get("forced")) and len(d.get("options") or []) == 1

    def _answers(self, d: dict) -> bool:
        """A decision the bridge answers without the agent: a routine one, a standing order's, an immaterial one."""
        if not self._routine(d) and self._step_prompt(d):
            return False  # S267 (E): the prompt the agent's own step opened is the agent's
        return bool(self._routine(d) or self.orders.apply(d) or self._auto_rule(d))

    def _auto_rule(self, d: dict):
        """Round 14 (review11c V11, review11a (e)): a prompt whose answer changes nothing, answered and said in one
        line: `concurrent_trigger_order` the game side marks `immaterial` (independent triggers of different units);
        `end_phase_claim_order` when only one side has a claim at this end phase (the race's claims now). (code,
        note) or None. Never where the guard's stakes are (none of these carry any)."""
        ty = str(d.get("type") or "")
        if prompt_key(d) in NEVER_AUTO:
            return None  # S205 fix round (review F1)
        opts = d.get("options") or []
        oa = d.get("only_answer")
        aa = [o for o in opts if o.get("auto_answerable")]
        if not oa and len(aa) == 1:
            oa = {"code": aa[0]["code"]}  # the Lua row mark (round 15 Lua side: `auto_answerable = true`)
        if oa and opts:
            # round 15 (review12a A6: Price of Devotion's "save which ally? 1=target M2 | 2=cancel": the lethal
            # target is fixed by the window): the Lua side marks a prompt with one real answer (`only_answer`: its
            # code, or {code, why}); answered and said in one line, stakes or not (the choice is the window's)
            code = str(oa.get("code") if isinstance(oa, dict) else oa)
            o = next((x for x in opts if str(x.get("code")) == code), None)
            if o:
                why = oa.get("why") if isinstance(oa, dict) else None
                return o["code"], f"{ty}: {o.get('label')} (its one real answer" + (f": {why}" if why else "") + ")"
        if not opts or d.get("stakes"):
            return None
        ctx = d.get("context") if isinstance(d.get("context"), dict) else {}
        if ty == "concurrent_trigger_order" and (d.get("immaterial") or ctx.get("immaterial")):
            labs = ", ".join(str(o.get("label")) for o in opts)
            return opts[0][
                "code"
            ], f"concurrent triggers resolved in the order listed ({labs}): the order changes nothing"
        if ty == "concurrent_trigger_order" and len(opts) >= 2:
            # round 17 (review14b K12: "Relentless Surge" vs "Regeneration" with 'legacy relentless_surge never'
            # set): every trigger but one is declined by a standing order, so it does nothing whenever it resolves
            def declined(o) -> bool:
                # round 18 (review15c S4: the engine's label is "resolve next: Relentless Surge", so the key kept the
                # prefix and never matched): the prefix and the " — unit [code]" tail go
                lab = re.sub(r"^\s*resolve next:\s*", "", str(o.get("label") or ""), flags=re.I)
                k = re.split(r"\s+[—-]\s+", lab)[0].strip().lower()
                k = k.replace(" ", "_").replace("'", "")
                return self.orders.prompts.get(k) == "never"

            live = [o for o in opts if not declined(o)]
            if len(live) == 1 and len(opts) - 1 == sum(1 for o in opts if declined(o)):
                return live[0]["code"], (
                    f"concurrent triggers: {live[0].get('label')} first; the others your orders decline "
                    f"({', '.join(str(o.get('label')) for o in opts if declined(o))}), so the order changes nothing"
                )
        if ty == "end_phase_claim_order":
            try:
                rc = (self._view(None) or {}).get("race")
            except Exception:  # noqa: BLE001 (a busy game: the agent answers)
                return None
            if not (isinstance(rc, dict) and isinstance(rc.get("me"), dict) and isinstance(rc.get("opp"), dict)):
                return None
            mine, theirs = rc["me"].get("claims"), rc["opp"].get("claims")
            if not isinstance(mine, list | dict) or not isinstance(theirs, list | dict):
                return None
            if mine and theirs:
                return None
            o = next((x for x in opts if "first" in str(x.get("label")).lower()), opts[0])
            who = "neither side has" if not (mine or theirs) else "only you have" if mine else "only the enemy has"
            return o[
                "code"
            ], f"claim order: {who} a claim at this end phase, so the order changes nothing ({o['label']})"
        return None

    def _pull(self, timeout_s: float) -> dict:
        """The next decision for the agent, routine ones answered meanwhile."""
        t0 = time.monotonic()
        while True:
            left = max(0.5, timeout_s - (time.monotonic() - t0))
            d = self.adapter.decision(left)
            self._check_new_game(d)
            self.events += self._seat_lines(d.get("events"), d)
            self._private(d)
            if d.get("status") != "decision":
                if d.get("status") == "over":
                    self.over = self._seat_result(d)
                return d
            routine = self._routine(d)
            own_step = not routine and self._step_prompt(d)
            if not routine:
                self._step_card = None
            by_order = None if routine or own_step else (self.orders.apply(d) or self._auto_rule(d))
            if self._routine(d) or by_order:
                code = by_order[0] if by_order else (d["options"] or [{"code": "1"}])[0]["code"]
                r = self.adapter.answer(d["id"], code=code, timeout_s=left, auto="order" if by_order else "auto")
                self._answered(d, r)
                if by_order and by_order[1]:
                    self.order_notes.append(by_order[1])
                    self.stats["order_answers"] = self.stats.get("order_answers", 0) + 1
                self.trail("auto", {"type": d.get("type"), "code": code, "order": by_order and by_order[1]}, "")
                self.stats["auto_answers"] += 1
                self.auto_by_type[d.get("type")] = self.auto_by_type.get(d.get("type"), 0) + 1
                if d.get("type") == "action_select_unit" and not by_order:
                    # round 16 (review13a E5: Revalis was activated for the seat and died to its own Decaying, with
                    # no line that it had been activated): the forced pick is said, with the row's own facts
                    o1 = next((x for x in d.get("options") or [] if x.get("code") == code), {})
                    self._auto_activated = self._unit_of(o1)
                    self._auto_label = re.sub(r"^\s*activate\s+", "", str(o1.get("label") or ""), flags=re.I) or None
                    # round 17 (M12): the row's text already holds its on_activation fact: said once
                    tx = "; ".join(
                        dict.fromkeys(
                            x.strip()
                            for k in ("on_activation", "text")
                            if o1.get(k)
                            for x in str(o1[k]).split("; ")
                            if x.strip()
                        )
                    )
                    self.events.append(
                        f"({o1.get('label') or 'the only unit'}: the unit choice had one answer, so it was activated "
                        "for you" + (f"; {tx}" if tx else "") + ")"
                    )
                self.events += self._seat_lines(r.get("events"), d, own=d.get("type"))
                self._private(r)
                self.alarms += r.get("alarm") or []
                if time.monotonic() - t0 >= timeout_s or self._released():
                    return {"status": "waiting"}
                continue
            return d

    def _released(self) -> bool:
        """LD3-2 (b): a newer call of this seat released this call's waits (session.Session.interrupt)."""
        ev = getattr(self, "interrupt", None)
        return ev is not None and ev.is_set()

    def _seat_lines(self, lines, d: dict | None = None, own: str | None = None) -> list:
        """Round 17 (review14d M1, review14b K7, review14a M1 class; rulings 33, 34, 40): seat_events, then nothing of
        the OTHER seat's cast reaches this seat until the cast resolves (its `[spell]` / `[swift]` line, or a public
        cancel by a counter): the cast step and its slot answers ("(for X)") are held, its refused answers and the
        engine's refusal lines are dropped, and a cast cancelled by its caster leaves no line at all. `own`: the
        decision type this seat itself answered in this reply (its own refusals stay).

        Round 18 (review15b R1, review15d R1: a cancelled `runefold X` and a cancelled Chaotic Impulse `play` reached
        the other seat): (1) the game side's structural mark rules first: a line or part marked " {walk=N}" passes only
        once " {walk=N played}" was seen (in this reply or an earlier one), else it is held and never shown unless
        that walk plays; every mark is stripped. (2) Unmarked lines keep the defensive hold, now for every verb that
        starts a cast (WALK_START: cast, runefold, the Runefold pick, Chaotic Impulse's play), and a "[revealed]" tag
        no longer lets a walk's line through; a new walk, or a later public step of the same seat, drops a held walk
        that never played (no trace of it, ever). (3) What a card's text reveals before the cast (Chaotic Impulse's
        top card) stays public as the reveal alone."""
        evs = [self._trigger_sides(e) for e in seat_events(lines, self.seat or (d or {}).get("seat"))]
        out: list = []
        hold = self.cast_hold
        whold = self.walk_hold
        wplayed = self.walk_played

        def held_card(name: str) -> str:
            return str(name).strip().lower()

        def mark(p: str) -> tuple[str, int | None, bool]:
            ms = list(WALK_MARK.finditer(p))
            m = ms[-1] if ms else None
            if m is None:
                return p, None, False
            return WALK_MARK.sub("", p), int(m.group(1)), bool(m.group(2))

        def emit(parts: list) -> None:
            run_head, run = None, []
            for head, part in parts + [(None, None)]:
                if run and (head != run_head or not head):
                    out.append(f"{run_head}: {', '.join(run)}")
                    run = []
                if part is None:
                    break
                if head:
                    run_head = head
                    run.append(part)
                else:
                    out.append(part)

        def flush(card: str) -> None:
            emit(hold.pop(card, []))

        def drop_unplayed(but: str | None = None) -> None:
            for c in [c for c in hold if c != but]:
                hold.pop(c, None)  # a walk that ended without its played line: never played, so no trace

        names = None
        for e in evs:
            if not isinstance(e, str):
                out.append(e)
                continue
            s = e
            mr = REFUSED_ANSWER.match(s)
            if mr and (own is None or mr.group(1) != own) and mr.group(1).startswith("action_select_spell"):
                # the other seat's refused slot answer: its answer (held) and the engine's reason line go
                for c in list(hold):
                    if hold[c] and hold[c][-1][1] and SLOT_OF.search(hold[c][-1][1]):
                        hold[c].pop()
                        break
                if out and isinstance(out[-1], str) and not out[-1].startswith(("[", "(")):
                    names = names if names is not None else {n.lower() for n in known_names()}
                    mn = re.match(r"^([^:]{2,60}): ", out[-1])
                    if mn and (mn.group(1).strip().lower() in names or mn.group(1).strip().lower() in hold):
                        out.pop()
                continue
            sc, wn, wpl = mark(s)
            md = CAST_DONE.match(sc)
            if md:
                card = held_card(md.group(1))
                if wn is not None:
                    wplayed.add(wn)
                    emit(whold.pop(wn, []))  # (the game side sends the steps after this line; any earlier ones too)
                hit = next((c for c in hold if card == c or card.startswith(c + " ") or c in card), None)
                if hit:
                    flush(hit)
                else:
                    # the game side may send a played cast's steps after its played line (round 17 Lua: the walk
                    # is pushed once it leaves the spell prompts): those are public now
                    self.cast_played.add(card)
                out.append(sc)
                continue
            if hold and " is cancelled" in sc:
                hit = next((c for c in hold if c in sc.lower()), None)
                if hit:
                    flush(hit)  # cancelled by a counter (Neutralizing Ward): it was played, so public
                out.append(sc)
                continue
            if not s.startswith("[OPP] "):
                if wn is not None and wn not in wplayed:
                    whold.setdefault(wn, []).append((None, sc))
                    continue
                # (round 18: a "[revealed]" tag no longer passes here: only [OPP] lines carry it, and they are read
                # part by part below)
                if hold and not sc.startswith("[") and not sc.startswith("("):
                    mn = re.match(r"^([^:]{2,60}): ", sc)
                    if mn and mn.group(1).strip().lower() in hold:
                        continue  # the engine's word on a held cast's answer (a refusal reason): never shown
                out.append(sc)
                continue
            mu = re.match(r"^(\[OPP\] [ME]\d+ \([^)]*\)): (.*)$", s)
            head, body = (mu.group(1), mu.group(2)) if mu else (None, s)
            parts = _split_top(body) if mu else [body]
            pub: list = []
            for p0 in parts:
                p, pn, _pp = mark(p0)
                ms_c = SLOT_OF.search(p)
                if ms_c and re.search(r"-> cancel\b|^cancel\b|: cancel\b", p):
                    # S189 fix (TestHiddenCasts, seed 4): the other seat's cancel at a slot of a cast is never shown,
                    # whatever reaches it: a cancel that ends the cast leaves nothing of it (below), and one the engine
                    # refuses ("this target cannot be declined": its notice comes BEFORE the answer's line, and the
                    # cast was already played, so the line is unmarked and its card is in cast_played) did nothing
                    played_c = held_card(ms_c.group(1))
                    if pn is None and not any(played_c == c or c.startswith(played_c + " ") for c in self.cast_played):
                        self.cast_played.clear()  # (as any part that is not a played cast's step)
                        hold.pop(played_c, None)  # a cast its caster cancelled: nothing of it, ever
                    continue
                if pn is not None:
                    # the structural mark: a step of walk pn, public once that walk was played
                    if pn in wplayed:
                        pub.append(p)
                    else:
                        whold.setdefault(pn, []).append((head, p))
                    continue
                bare = REVEALED_TAG.sub("", p[6:] if not mu and p.startswith("[OPP] ") else p)
                mc = WALK_START.match(bare)
                ms = SLOT_OF.search(p)
                start = next((g for g in mc.groups() if g), None) if mc else None
                cn = held_card(ms.group(1) if ms else start) if (ms or start) else None
                if cn and any(cn == c or c.startswith(cn + " ") for c in self.cast_played):
                    pub.append(p)  # a step of a cast already played (its line came first)
                    continue
                self.cast_played.clear()
                if start and not ms:
                    drop_unplayed(but=cn)  # a new walk: any earlier one held unplayed was never played
                    rv = re.match(r"^([\w:]+) -> (?:play|cast .+?) \(revealed: ([^()]+)\)", bare)
                    if rv:
                        # (d): Chaotic Impulse's reveal is public by its text, before the cast: the reveal alone
                        ln = f"[OPP] {rv.group(1)} -> reveals {rv.group(2).strip()} (the top card of its deck)"
                        if ln not in out:
                            out.append(ln)
                    hold.setdefault(cn, []).append((head, p))
                    continue
                if ms:
                    hold.setdefault(held_card(ms.group(1)), []).append((head, p))
                    continue
                if hold and CAST_PICKER_PART.match(bare):
                    hold[list(hold)[-1]].append((head, p))  # (round 18c: a cast picker's answer is its walk's)
                    continue
                if hold and "[revealed]" in p:
                    # a "[revealed]" part while a walk is held unplayed is that walk's (never let through alone)
                    hold[list(hold)[-1]].append((head, p))
                    continue
                if hold:
                    drop_unplayed()  # a later public step of the seat: that walk ended unplayed
                pub.append(p)
            if pub:
                out.append(f"{head}: {', '.join(pub)}" if head else pub[0])
        return self._rolled_damage([_runefold_step(WALK_MARK.sub("", x)) if isinstance(x, str) else x for x in out])

    ROLL_DAMAGE = re.compile(
        r"^(.*?(?:\bvs|\bfree-hits) (.+?)(?: \([^()]*\))? — d20=.*?(?:→|->) (\w+)), damage=(\d+)(.*)$"
    )
    PHASING_LINE = re.compile(r"^\[Phasing\] (.+?) prevents the graze damage \((\d+) -> 0\)")

    def _rolled_damage(self, lines: list) -> list:
        """S267 (I): the engine's roll line says "damage=N", the damage ROLLED, before the target's Resistance and
        Phasing (combat.lua; they apply in Combat.apply_damage). Said so ("rolled damage N"), with the engine's own
        figure when this reply carries it (the [Phasing] line after it: 0), else, for a target whose skills hold
        Resistance (its card one unit only, an attacker without Relentless), "; Resistance K applies" with no
        computed result (S269: Shielded, the Aegis aura and Protection apply in the same pipeline)."""
        out = []
        # Griza run 4 (item 5): the damage rolled or dealt to each card since the last view (Core._view_lines resets it)
        seen = self.__dict__.setdefault("_dmg_seen", {})
        # (fix round, view_verify A5) and the health recovered (a `[heal]` line): a heal can lift the unit above half
        healed = self.__dict__.setdefault("_heal_seen", {})
        # S319: the Resistance grants "during this activation" seen this game, card -> (level, source)
        scoped = self.__dict__.setdefault("_scoped_res", {})
        last_card = None
        for i, x in enumerate(lines):
            m = self.ROLL_DAMAGE.match(x) if isinstance(x, str) else None
            mg = self.SCOPED_RESISTANCE.match(x) if isinstance(x, str) and not m else None
            if mg:
                scoped[mg.group(2).strip().lower()] = (int(mg.group(3)), mg.group(1).strip())
            if not m:
                # S294 pass 2 (rules check A10, g014p1: "Resistance 2 off: above half health (Helm of Wrath)" with an
                # earlier hit's Devastate rider left out of the damage seen): a rider adds to the last roll's target
                mrd = self.RIDER_LINE.match(x) if isinstance(x, str) else None
                if mrd and last_card:
                    seen[last_card] = seen.get(last_card, 0) + int(mrd.group(1))
                md = self.DAMAGE_LINE_CARD.match(x) if isinstance(x, str) else None
                if md:
                    seen[md.group(1).strip().lower()] = seen.get(md.group(1).strip().lower(), 0) + int(md.group(2))
                mh = self.HEAL_LINE_CARD.match(x) if isinstance(x, str) else None
                if mh:
                    k = mh.group(1).strip().lower()
                    healed[k] = healed.get(k, 0) + int(mh.group(2))
                out.append(x)
                continue
            card, n = m.group(2).strip(), int(m.group(4))
            tail = ""
            for y in lines[i + 1 :]:
                if not isinstance(y, str) or self.ROLL_DAMAGE.match(y):
                    break
                mp = self.PHASING_LINE.match(y)
                if mp and mp.group(1).strip().lower() == card.lower():
                    tail = ", 0 after Phasing"
                    break
            if not tail and n > 0:
                us = [u for u in (getattr(self, "units_now", None) or {}).values() if str(u.get("card")) == card]
                mr = re.search(r"\bResistance (\d+)", str(us[0].get("skills") or "")) if len(us) == 1 else None
                att = re.match(r"^(?:\S+ \(\w+\) )?(.+?) (?:vs|retaliates vs|free-hits) ", m.group(1))
                ac = att.group(1).strip() if att else ""
                # S294 (info faults: "Resistance 2 applies" on a Relentless attacker's hits): the engine's raw line
                # names the side with no "(you)" / "(enemy)" tag yet ("Blue Anga Ravager vs ..."), so the side word
                # and a leading "[tag] " are taken off too; "Relentless Surge" is not Relentless
                names = {ac, re.sub(r"^(?:\[[^\]]*\] )?(?:Red|Blue) ", "", ac)}
                relentless = any(
                    re.search(r"\bRelentless\b(?! Surge)", str(u.get("skills") or ""))
                    for u in (getattr(self, "units_now", None) or {}).values()
                    if str(u.get("card")) in names
                )
                if mr and not relentless:
                    # S269: never a computed figure: the same pipeline also applies Shielded, the Aegis aura and
                    # Protection (combat.lua), which this reply does not know; the engine's own figures are its lines
                    tail = f"; Resistance {int(mr.group(1))} applies"
                    cond = self._half_hp_resistance(us[0])
                    if cond:
                        tail = self._half_hp_tail(us[0], card, cond)
                    sc = scoped.get(card.lower())
                    if not cond and sc and sc[0] == int(mr.group(1)) and card_skill_level(card, "Resistance") is None:
                        # S319 (triage7 M22 / R3b, the Python half): a Resistance granted "during this activation"
                        # (Chimer Improvement) ends with that activation (decisions.md: the opponent's included); the
                        # snapshot may be from inside it while this roll is in a later one (fixV7 hides such a grant
                        # only on a unit that is not active), so the tail says the limit, not "applies"
                        # S320 (triage8 L-P3, 004p1 / 004p2 R8: on hits inside that activation "applies only inside
                        # ..." read as "it does not apply"): said as the grant's span, which this hit may be inside
                        tail = (
                            f"; Resistance {sc[0]} ({sc[1]}) applies during the activation it was granted in, and "
                            "ends with it"
                        )
                # S294 pass 2 (rules check A5, g096p1 / g098p1: the hp change did not add up with Shielded 2 unsaid):
                # Shielded ("While this unit is refreshed ... it suffers N fewer damage"), not against Relentless
                msh = re.search(r"\bShielded (\d+)", str(us[0].get("skills") or "")) if len(us) == 1 else None
                # S313 (R4): the active unit is exhausted (activation exhausts at its start), though the view marks
                # it `active`, not `exhausted`
                if msh and not relentless and not us[0].get("exhausted") and not us[0].get("active"):
                    tail += f"; Shielded {int(msh.group(1))} applies (it is refreshed)"
            if n > 0:
                seen[card.lower()] = seen.get(card.lower(), 0) + n
            last_card = card.lower()
            # S319 (fixE7 D15): the engine's damage note (", damage=6 (POW 4 + 2 from modifiers)") explains the rolled
            # figure, so it stays beside it, before a Resistance / Shielded tail
            suf = m.group(5)
            mn = re.match(r"^ \((?:POW \d+|natural 1)[^()]*\)", suf)
            note = mn.group(0) if mn else ""
            out.append(f"{m.group(1)}, rolled damage {n}{note}{tail}{suf[len(note) :]}")
        return out

    # the engine's activation-scoped grant ("[Chimer Improvement] Preserved Atrocity gains Resistance 2 during this
    # activation"; lua/effects/jonru_spells.lua ungrants it on on_activation_end)
    SCOPED_RESISTANCE = re.compile(r"^\[([^\]]+)\] (.+?) gains Resistance (\d+) during this activation\b")

    # the engine's rider line after a roll ("Rogarth, the Breaker's Devastate adds 2 damage to the attack.")
    RIDER_LINE = re.compile(r"^.+?'s [\w' -]+? adds (\d+) damage to the attack\b")
    DAMAGE_LINE_CARD = re.compile(r"^\[damage\] [ME]\d+ \(([^()]*)\) lost (\d+) health\b")
    # bridge.lua's Combat.recover_health hook: "[heal] M1 (<card>) 3 -> 6 (healed 3, ...)"
    HEAL_LINE_CARD = re.compile(r"^\[heal\] [ME]\d+ \(([^()]*)\) \d+ -> \d+ \(healed (\d+)\b")
    # a printed condition on a Resistance an attachment grants (Helm of Wrath: "Resistance 2 skill is active only when
    # unit's health is lower than or equal than half HP")
    HALF_HP_RESISTANCE = re.compile(r"\bResistance (\d+) skill is active only when [^.]*\bhalf HP\b", re.I)

    def _half_hp_resistance(self, u: dict) -> tuple | None:
        """Griza run 4 (item 5, l4p s25 L36: "Resistance 2 applies" on two hits at 10/10 and 6/10 with Helm of Wrath):
        (level, attachment) when the unit's only Resistance is one an attachment grants on its printed half-health
        condition (data/card_database.json ability_text); (level, attachment, printed level) when the unit's own card
        prints a lower Resistance (S310); None when the card prints one as high, another attachment gives a Resistance
        too, or there is no such attachment."""
        cond = None
        for a in [str(a) for a in u.get("att") or []]:
            m = self.HALF_HP_RESISTANCE.search(card_text_of(a))
            if m:
                cond = (int(m.group(1)), a)
            elif "Resistance" in card_skill_names(a):
                return None
        base = card_skill_level(str(u.get("card") or ""), "Resistance")
        if cond and base is not None:
            # S310 (triage5, g006p2: Akhenzan Shieldmage, printed Resistance 1, with Helm of Wrath at 12/12 read
            # "Resistance 2 applies"; the engine applied 1): the engine's live level is the highest whose condition
            # holds (EffectRegistry.primary_source): the printed one above half health, the Helm's at or below
            if base >= cond[0]:
                return None
            return (cond[0], cond[1], base)
        return cond

    def _half_hp_tail(self, u: dict, card: str, cond: tuple) -> str:
        """The roll line's tail for a half-health Resistance: its hp in the last view (hp falls only by damage) and the
        damage rolled or dealt to its card since that view, in this reply's lines (rolled damage is at least what was
        dealt): at or below half before any of it, and still after every heal of its card seen since that view (a
        `[heal]` line), it applies; above half after all of the damage, it is off; else the condition is said.

        Order (fix round, view_verify A5): every view is read while the console's game stands still -- it moves only
        inside a `decision` / `answer` request, whose reply carries every line logged up to its end (bridge.lua
        AB.events) -- so a line in a reply after a view happened after it, and a view after a reply includes that
        reply's lines (Core._view_lines resets the count then). The TTS mod's journal prints no `damage=` roll line, so
        no tail is written there."""
        lv, src = cond[0], cond[1]
        base = cond[2] if len(cond) > 2 else None  # S310: the card's own printed Resistance, below the Helm's
        hp, mx = u.get("hp"), u.get("max_hp")
        unsure = (
            f"; Resistance {lv} applies only at or below half health ({src})"
            if base is None
            else f"; Resistance {base} applies, {lv} at or below half health ({src})"
        )
        if not (_number(hp) and _number(mx)) or mx <= 0:
            return unsure
        if (hp + self.__dict__.get("_heal_seen", {}).get(card.lower(), 0)) * 2 <= mx:
            return f"; Resistance {lv} applies"
        if (hp - self.__dict__.get("_dmg_seen", {}).get(card.lower(), 0)) * 2 > mx:
            if base is not None:
                return f"; Resistance {base} applies (its card's); Resistance {lv} ({src}) off: above half health"
            return f"; Resistance {lv} off: above half health ({src})"
        return unsure

    TRIGGER_SIDES = re.compile(r"^Concurrent triggers — yours: (.*) \| theirs: (.*)$")

    def _trigger_sides(self, e):
        """S294 pass 2 (group 14, g034p2 / g036p1 / g046p2 / g078p2 / g086p2: both seats read "yours: Jinx -- Tragedy
        of Greed | theirs: ..." though Tragedy of Greed was player1's): the engine prints the concurrent-trigger line
        from the INITIATIVE seat's side (ui.lua _show_concurrent_trigger_side: "yours" = the initiative player's), and
        it reaches both seats. Rewritten for this seat: its own side first when it holds initiative, else swapped; with
        initiative unknown, named by initiative."""
        m = self.TRIGGER_SIDES.match(e) if isinstance(e, str) else None
        if not m:
            return e
        ini_side, other = m.group(1), m.group(2)
        ini = getattr(self, "_ini_word", None)
        if ini == "you":
            return f"Concurrent triggers — yours: {ini_side} | the enemy's: {other} (you hold initiative)"
        if ini == "enemy":
            return f"Concurrent triggers — yours: {other} | the enemy's: {ini_side} (the enemy holds initiative)"
        return f"Concurrent triggers — the initiative player's: {ini_side} | the other player's: {other}"

    def _private(self, r: dict) -> None:
        """Round 12b (review9 E1, Mind Harvest): lines the game side gives this seat only (`private`, a list of
        strings in a decision or answer reply, built for the requesting seat): shown in this seat's next reply, kept
        nowhere else (not in the summary, not in a shared record)."""
        for x in r.get("private") or []:
            self.events.append(f"PRIVATE (your seat only): {x}")

    @staticmethod
    def _deck_against(ck: dict | None, v: dict) -> bool:
        """S163 (live drive 1, L3): is the deck clock against this seat (the `!!! DECK` alarm and the DECK END block):
        not in setup, and this seat comes up short strictly first, or both come up short at one Refresh while this
        seat is strictly behind on mastery (level there is a draw as things stand: the plain clock line). The Lua
        side's AB.race_deck_end builds its facts on the same condition."""
        if not ck or v.get("phase") == "setup":
            return False
        first = ck.get("first_short")
        m = (v.get("me") or {}).get("mastery") or 0
        o = (v.get("opp") or {}).get("mastery") or 0
        # round 16 (review13d H1, the ten-round 20-20 standoff: a level seat read no DECK END, no alarm): LEVEL at a
        # shared short Refresh counts too (a draw as things stand, +1 net to be ahead), except at 0-0 in round 1,
        # before anything could score (the S163 first-view case)
        level_ok = m == o and not (m == 0 and (v.get("round") or 0) <= 1)
        return first == "me" or (first == "both" and bool(ck.get("both_short_round")) and (m < o or level_ok))

    @staticmethod
    def _deck_end_near(ck: dict, v: dict) -> bool:
        """S319: game_plan.deck_end_near on the clock's counts (the first short Refresh within DECK_END_NEAR rounds);
        the same test inline when game_plan.py is not installed."""
        snap = {
            "deck_short": {
                "me": (ck.get("me") or {}).get("short_round"),
                "opp": (ck.get("opp") or {}).get("short_round"),
            },
            "round": v.get("round") if isinstance(v.get("round"), int) else None,
        }
        gp = _game_plan_module()
        if gp is not None and hasattr(gp, "deck_end_near"):
            return bool(gp.deck_end_near(snap))
        shorts = [x for x in snap["deck_short"].values() if isinstance(x, int)]
        return bool(shorts) and isinstance(snap["round"], int) and min(shorts) - snap["round"] <= DECK_END_NEAR

    def _clock_line(self, ck: dict, v: dict) -> str:
        """The deck race as facts (round 9: one formula for both seats, the bridge's AB.short_round from the
        engine's draw rule): each deck, the cards a Refresh draws, the first Refresh it cannot complete with no extra
        draws, and how many extra draws bring that one Refresh earlier; then who comes up short first. Both short at
        the same Refresh: the rule (more mastery wins, equal is a draw) and both totals now, as facts. The alarm (a
        fact, no instruction): Core._deck_against -- outside setup, this seat comes up short strictly first, or both
        come up short together while this seat is behind on mastery (a loss there as things stand; level is a draw,
        said by the clock line alone)."""
        me, op = ck.get("me") or {}, ck.get("opp") or {}

        def side(x):
            r, k = x.get("short_round"), x.get("earlier_after")
            out = f"deck {x.get('deck')}"
            if x.get("opening_draw"):
                # round 13b: in setup a hand of 0 still draws the opening hand from it (the Lua clock counts it)
                out += f" ({_num(x['opening_draw'])} drawn to the opening hand first)"
            if r:
                out += f", short at the R{r} Refresh"
                if k and _number(v.get("round")) and r - 1 <= v["round"]:
                    # S292 (E3b, 003_p2: "enemy deck 0, short at the R11 Refresh (R10 after 1)" during R10): no earlier
                    # Refresh is left; a draw beyond the deck's cards is a loss at once (phases.lua draw rule)
                    out += f" (a draw beyond its {x.get('deck')} card{'s' if x.get('deck') != 1 else ''} loses at once)"
                elif k:
                    out += (
                        f" (R{r - 1} after {k} extra draw{'s' if k != 1 else ''})"
                        if x is me
                        else f" (R{r - 1} after {k})"
                    )
            # round 12c: the known effects of that side that draw, and that take cards off its deck without a draw
            # (the Lua clock's extra_draws / deck_takers: its own hand for this seat, shown cards for the enemy)
            known = [
                f"{lab} {_join(x[key])}"
                for key, lab in (("extra_draws", "draws:"), ("deck_takers", "takes off it:"))
                if x.get(key)
            ]
            if known:
                out += " [" + "; ".join(known) + "]"
            return out

        need = me.get("need") or op.get("need") or 2
        first, rnd = ck.get("first_short"), v.get("round") or 0
        m = (v.get("me") or {}).get("mastery") or 0
        o = (v.get("opp") or {}).get("mastery") or 0
        if not self._deck_end_near(ck, v):
            # S319 (triage7 item 1, fixN7 point 3: 10 of 24 pilots built a setup plan on "R9 / R13", a deck end no
            # game in 48 reached): a deck end more than game_plan.DECK_END_NEAR rounds away is one neutral line of the
            # counts, no Refresh round and no win-path words; the mastery history below still records this view
            self.mastery_by_round.setdefault(rnd, m)
            self.mastery_seen.setdefault(rnd, set()).add(m)

            def count(x):
                n = f"deck {x.get('deck')}"
                if x.get("opening_draw"):
                    n += f" ({_num(x['opening_draw'])} drawn to the opening hand first)"
                return n

            return (
                f"DECK CLOCK ({need}/Refresh): you {count(me)} | enemy {count(op)}; no deck end within {DECK_END_NEAR} "
                "rounds"
            )
        s = f"DECK CLOCK ({need}/Refresh, no extra draws counted): you {side(me)} | enemy {side(op)}"
        # who comes up short first, in the words the strategy layer's last_round_claims line repeats
        ft = self._clock_first_text(ck, m, o)
        if ft:
            s += " | " + ft
        short = [me.get("short_round"), op.get("short_round")]
        if any(r and r - rnd <= 2 for r in short):
            s = "!!! " + s
        # the round each mastery total was first seen at; `since` is the first round of the current unchanged run
        # (review7: the old clause named the round two back, not the round the total dates from)
        self.mastery_by_round.setdefault(rnd, m)
        # round 12b (review9 B16(11)): "since the start of R_k" only over rounds whose every seen total was this one
        self.mastery_seen.setdefault(rnd, set()).add(m)

        def same(r0) -> bool:
            seen = self.mastery_seen.get(r0)
            return seen == {m} if seen else self.mastery_by_round.get(r0) == m

        since = rnd
        for r0 in sorted((k for k in self.mastery_by_round if k < rnd), reverse=True):
            if not same(r0):
                break
            since = r0
        stale = rnd >= 3 and self.mastery_by_round.get(rnd - 2) is not None and m <= self.mastery_by_round[rnd - 2]
        r = me.get("short_round")
        win = v.get("win_at") or WIN_AT
        # round 14 (review11d Q2: the alarm was down a whole round after a +3 while still behind): the alarm is up
        # whenever this seat comes up short first, or behind at a shared short Refresh, whatever it scored lately.
        # S163 (live drive 1, L3): never in setup, and LEVEL at a shared short Refresh is a draw as things stand:
        # the clock line above says it, no alarm (round 11's level gate is gone). One condition with the Lua side's
        # AB.race_deck_end: Core._deck_against.
        against = self._deck_against(ck, v)
        if o >= win:
            # round 18 (review15c S13(e): "+14 net needed to be ahead there" after the enemy reached 43/40): the 40+
            # line is the fact then, not the deck race
            against = False
        if first == "me" and against:
            # round 12b: the points needed, from the totals now: 40 or more and ahead at an End Phase before it
            need = max(win - m, o - m + 1)
            alarm = (
                f"!!! DECK: you come up short at the R{r} Refresh before the enemy"
                + (f"; your mastery has been {_num(m)} since the start of R{since}" if stale else "")
                + ". That Refresh is a loss unless the game ends first; "
                + (
                    f"+{_num(need)} needed before it ({_num(win)} or more and ahead of the enemy's {_num(o)})"
                    + self._after_claims_need(v, m, o, win)
                    if need > 0
                    # round 16 (review13b F15: "+-3 needed" at 43/40): no "needed" clause at 40 or more and ahead
                    else f"you are at {_num(m)}, {_num(win)} or more and ahead of the enemy's {_num(o)} now: it must "
                    "still hold at the end of the End Phase"
                )
            )
            s += "\n" + alarm
            self.deck_alarm = {"text": alarm, "m": m, "o": o, "need": need}
        elif first == "both" and against:
            # behind at a shared short Refresh (S163: level is a draw there, no alarm); the clock line above keeps the
            # fact in every view
            where = "behind" if m < o else "level: a draw as things stand"
            need = o - m + 1
            alarm = (
                f"!!! DECK: you and the enemy come up short at the R{r} Refresh; there {BOTH_SHORT_RULE}. Mastery now: "
                f"you {_num(m)}, enemy {_num(o)} (you are {where}"
                + (f"; yours has been {_num(m)} since the start of R{since}" if stale else "")
                + f"); +{_num(need)} net needed to be ahead there (your gain minus the enemy's)"
                + (f"; +{_num(need - 1)} to draw" if m < o else " (+0 to draw)")
                # round 18 (review15b R9, review15a P15: the need beside RACE's claims now, enemy claims included)
                + self._after_claims_need(v, m, o, win, net=True)
            )
            s += "\n" + alarm
            self.deck_alarm = {"text": alarm, "m": m, "o": o, "need": need}
        return s

    @staticmethod
    def _after_claims_need(v: dict, m, o, win, net: bool = False) -> str:
        """Round 17 (review14c L14: "+40 needed" beside RACE's "after those claims: 20, needs 20"): the need once the
        undenied claims now are made (the Lua race's after_claims), as a clause, else "". Round 18 (review15b R9,
        review15a P15): the enemy's claims now count too (an enemy-only claim moved the need, unsaid), and at a shared
        short Refresh the need is the net one (`net`)."""
        rc = v.get("race") if isinstance(v.get("race"), dict) else {}
        ac = (rc.get("me") or {}).get("after_claims") if isinstance(rc.get("me"), dict) else None
        oc = (rc.get("opp") or {}).get("after_claims") if isinstance(rc.get("opp"), dict) else None
        m2 = ac["mastery"] if isinstance(ac, dict) and _number(ac.get("mastery")) else m
        o2 = oc["mastery"] if isinstance(oc, dict) and _number(oc.get("mastery")) else o
        if m2 <= m and o2 <= o:
            return ""
        n2 = o2 - m2 + 1 if net else max(win - m2, o2 - m2 + 1)
        return f" (+{_num(max(n2, 0))} after the end-phase claims: you {_num(m2)}, the enemy {_num(o2)})"  # S181 item 8

    def _seat_result(self, d: dict) -> dict:
        """The game-over record with ONE result: `outcome` is this seat's (win / loss / draw), beside the game's
        winner and reason (the engine's own "outcome" word, "win" by someone, is dropped: it read as a contradiction)."""
        if d.get("status") == "over" and not d.get("_seat_result"):
            d["_seat_result"] = True
            w = d.get("winner")
            # the engine's draw (owner ruling 2026-11-20: both decks short at one Refresh, equal mastery) is
            # winner "draw"; no winner reads as a draw too. S-D: a TTS seat switched to the built-in bot (or ended in
            # TTS) has no result for the agent ("none"), and an end with neither a winner nor a reason claims none
            if d.get("switched"):
                d["outcome"] = "none"
            elif not w and not d.get("reason"):
                d["outcome"] = "unknown"
            else:
                d["outcome"] = (
                    "draw"
                    if not w or w == "draw"
                    else ("?" if not self.seat else ("win" if w == self.seat else "loss"))
                )
            d.pop("game_outcome", None)
        return d

    def _woke(self, d: dict) -> None:
        if d.get("seat") and not self.seat:
            self.seat = d["seat"]
        if d.get("status") == "decision":
            self.stats["wakeups"] += 1
            self.by_type[d.get("type")] = self.by_type.get(d.get("type"), 0) + 1

    # ------------------------------------------------------------------ rendering
    @staticmethod
    def _gains_line(gains, husks, active=None) -> str | None:
        """S174 (anti-stall): the GAINS line: per own unit that can still attack this round, the Lua side's AB.gains
        entry (that unit alone on its best target: the plan's attacks, the kill chance and mean damage of the kill
        plan's reading, the defeat's worth, a carrier's swing), the active unit first; then the husks the seat can
        claim now, reach in claim range after moves, or deny (the HUSKS facts). Facts only. None when there is none."""
        rows = []
        aid = str(active.get("id")) if isinstance(active, dict) and active.get("id") else None
        ent = [g for g in gains or [] if isinstance(g, dict) and g.get("unit") and g.get("target")]
        ent.sort(key=lambda g: 0 if str(g.get("unit")) == aid else 1)
        via_w = {"now": "", "move": ", after a move", "charge": ", a charge"}
        for g in ent:
            verb = "charge" if g.get("via") == "charge" else "attack"
            s = (
                f"{g['unit']}{' (active)' if str(g['unit']) == aid else ''} {verb} {g['target']}"
                + _other_source(g)
                + (" (carrier)" if g.get("carrier") else "")
                + f" ({g.get('kind') or 'melee'} x{_num(g.get('n') or 1)}{via_w.get(str(g.get('via')), '')}"
                + f"{_move_to_words(g)}): "
                + f"{_gains_kill_words(g)}, mean {_num(g.get('mean') or 0)} dmg, worth {_num(g.get('worth'))}"
            )
            if g.get("carrier") and g.get("swing") is not None:
                pen = (g.get("swing") or 0) - (g.get("worth") or 0)
                s += f", swing {_num(g.get('swing'))} (+{_num(g.get('worth'))} you, -{_num(pen)} the enemy)"
            s += _leaves_husk_words(g) + _doomed_words(g) + _draws_words(g)
            rows.append(s)
        hparts = []
        for h in husks or []:
            if not isinstance(h, dict) or h.get("used"):
                continue
            hid = str(h.get("id"))
            if h.get("mine"):
                # S181 item 8 (claims read as made "now", in the action phase): a claim is made at the end phase
                hparts.append(f"claim {hid} at the end phase as things stand ({_join(h['mine'])})")
            elif h.get("could"):
                # the Lua side's `could` names both sides' units (the HUSKS line's): the seat's own only (M codes)
                own = [
                    x for x in (h["could"] if isinstance(h["could"], list) else [h["could"]]) if str(x).startswith("M")
                ]
                if own:
                    notes = [str(x) for x in h.get("could_notes") or [] if str(x).split(" ")[0] in own]
                    hparts.append(
                        f"{hid} in claim range after moves ({_join(own)}"
                        + (f"; {'; '.join(notes)}" if notes else "")
                        + ")"
                    )
            if h.get("deny_theirs"):
                hparts.append(f"deny the enemy's claim of {hid} ({_join(h['deny_theirs'])})")
        if hparts:
            rows.append("husks: " + "; ".join(hparts))
        if not rows:
            return None
        return "GAINS this round (each unit alone, its best target): " + " | ".join(rows)

    @staticmethod
    def _shot_texts(bs, skip=(), live=False) -> list[str]:
        """S175: the BEST SHOTS entries (the Lua side's me.best_shots.shots) as texts, the units in `skip` left out;
        `live`: a doomed target's too (S273: the Pact of Demise defeats it anyway; no stop recommends it)."""
        out = []
        shots = bs.get("shots") if isinstance(bs, dict) else None
        via_w = {"now": "", "move": ", after a move", "charge": ", a charge"}
        for g in shots if isinstance(shots, list) else []:
            if not (isinstance(g, dict) and g.get("unit") and g.get("target")) or str(g["unit"]) in skip:
                continue
            if live and g.get("doomed"):
                continue
            verb = "charge" if g.get("via") == "charge" else "attack"
            s = (
                f"{g['unit']} {verb} {g['target']}"
                + _other_source(g)
                + (" (carrier)" if g.get("carrier") else "")
                + f" ({g.get('kind') or 'melee'} x{_num(g.get('n') or 1)}{via_w.get(str(g.get('via')), '')}"
                + f"{_move_to_words(g)}): "
                + f"hit {_num(g.get('hit') or 0)}% an attack, mean {_num(g.get('mean') or 0)} dmg, "
                + f"{_kill_words(g)}, worth {_num(g.get('worth'))} if killed"
            )
            if g.get("carrier") and g.get("swing") is not None:
                s += f" (swing {_num(g.get('swing'))})"
            s += f", kill x worth {_num(g.get('ev') or 0)}" + _doomed_words(g) + _draws_words(g)
            out.append(s)
        return out

    @classmethod
    def _best_shots_line(cls, bs) -> str | None:
        """S175 (anti-passivity round 2): the BEST SHOTS line: the seat's top attacks this round by expected mastery
        (kill chance x worth, a carrier's swing), then mean damage, kill chance 0 included (the Lua side's
        AB.best_shots, the GAINS figures); with no legal attack for any unit that can still act, the closest own unit
        and enemy (rim to rim). Facts only. None without the payload."""
        if not isinstance(bs, dict):
            return None
        rows = cls._shot_texts(bs)
        if rows:
            # S270: the Lua side's legend (why hit % may sit far below kill %), once with the figures
            lg = bs.get("legend")
            return (
                "BEST SHOTS this round (your top attacks by kill chance x worth, then mean damage; low odds included"
                + (f"; {lg}" if isinstance(lg, str) and lg else "")
                + "): "
                + " | ".join(rows)
            )
        no = bs.get("none")
        if isinstance(no, dict) and no.get("unit") and no.get("target"):
            # S190 fix round (review m4: "the closest" beside a nearer Totem): the Lua side (AB.best_shots) picks the
            # closest unit that can still move, and a unit with no SPD only when no unit that moves can act
            who = (
                "no unit of yours that can move can still act; the closest that can act"
                if not no.get("spd")
                else "the closest of your units that can still move"
            )
            return (
                f"BEST SHOTS: no attack is legal for any of your units this round; {who}: {no['unit']} is "
                f'{_num(no.get("dist"))}" (rim to rim) from {no["target"]} '
                # S190 (live11: "(speed 0, 2 moves this round)" for a Totem)
                + (
                    "(speed 0: it cannot move)"
                    if not no.get("spd")
                    else f"(speed {_num(no.get('spd'))}, {_num(no.get('moves'))} "
                    f"move{'' if no.get('moves') == 1 else 's'} this round)"
                )
                # S316 (triage6 E4): the own grants the Lua side's count leaves out (AB.attack_grant_words)
                + (
                    f"; not counted: an attack through {no['could']}"
                    if isinstance(no.get("could"), str) and no["could"]
                    else ""
                )
            )
        return None

    @staticmethod
    def _deck_end_line(me: dict, op: dict, alarm: bool, win: float = WIN_AT, now=None, short=None) -> str | None:
        """Round 13b (the Lua side's AB.race_deck_end, sent while the seat's deck clock is against it): one DECK END
        line under the clock and its alarm, read defensively: `decided` {round, net} (the net needed to be ahead at a
        shared short Refresh; its text's rule is the clock line's, and the net is left out while this seat's own
        `!!! DECK` alarm says it; `net_needed` when no `decided`), `attackable` [{target, worth, carrier, by}] with
        `attackable_rest`, `held` {units, echo, cards, text} (what scores nothing there; the unit names from its text)
        and the enemy side's `same_result`. None when the Lua side sent none of them."""
        dc = me.get("decided") if isinstance(me.get("decided"), dict) else {}
        at, hd, sr = me.get("attackable"), me.get("held"), op.get("same_result")
        extra = any(me.get(k) for k in ("kills", "spell_kills", "two_round", "reach2"))
        if not (dc or me.get("net_needed") is not None or at is not None or hd or sr or extra):
            return None
        rnd = dc.get("round")
        if rnd is None:
            m = re.search(r"\bR(\d+) Refresh", str((hd or {}).get("text") if isinstance(hd, dict) else hd or sr or ""))
            rnd = int(m.group(1)) if m else short
        if rnd is None and isinstance(me.get("alarm"), dict):
            rnd = me["alarm"].get("round")  # the Lua side's race.me.alarm {round, rounds_left, text}
        parts = []
        net = dc.get("net", me.get("net_needed"))
        if isinstance(net, int | float) and not alarm:
            parts.append(f"+{_num(net)} net to be ahead there" + (f" (+{_num(net - 1)} to draw)" if dc else ""))
        rest = me.get("attackable_rest")
        rest = rest if isinstance(rest, int | float) and rest > 0 else 0
        if isinstance(at, dict) and not at:
            at = []  # an empty Lua table
        if isinstance(at, str) and at:
            parts.append(at)
        elif isinstance(at, list):
            rows = []
            for k in at:
                if isinstance(k, str):
                    rows.append(k)
                elif isinstance(k, dict) and k.get("target"):
                    # round 14 (review11d Q3): the kill plan's own figure this round, when the Lua side sends it
                    kl = k.get("kill", k.get("kill_pct"))
                    kl = (
                        f" kill {_num(kl)}%"
                        if isinstance(kl, int | float) and not isinstance(kl, bool)
                        else " (no kill this round)"
                        if kl is False
                        else f" {kl}"
                        if isinstance(kl, str) and kl
                        else ""
                    )
                    rows.append(
                        f"{k['target']} {_num(k.get('worth'))}"
                        + (" carrier" if k.get("carrier") else "")
                        + (f": {_join(k['by'])}" if k.get("by") else "")
                        + kl
                    )
            if rows:
                parts.append(
                    "attackable this round (worth: by): "
                    + "; ".join(rows)
                    + (f" (+{_num(rest)} enemy units not attackable)" if rest else "")
                )
            else:
                # S316 (triage6 E4): the own grants the Lua side's count leaves out (race.me.attackable_could)
                cw = me.get("attackable_could")
                cw = [f"not counted: an attack through {cw}"] if isinstance(cw, str) and cw else []
                tail = "; ".join(([f"{_num(rest)} enemy units"] if rest else []) + cw)
                parts.append("no enemy unit attackable this round" + (f" ({tail})" if tail else ""))
        # round 14 (review11d Q3): kills a spell in the seat's own hand makes now, and a two-round reach fact when
        # nothing scores this round (single engine checks the Lua side sends; text or lists)
        kl = me.get("kills")
        if isinstance(kl, list) and kl:
            # the Lua side's race.me.kills: [{target, kill, absorbed, text}], the kill plan's figure this round
            parts.append(
                "kill plans this round: "
                + "; ".join(
                    str(k.get("text") or f"{k.get('target')} {_num(k.get('kill'))}%") if isinstance(k, dict) else str(k)
                    for k in kl
                )
            )
        for key, lab in (
            ("spell_kills", "castable kills"),
            ("two_round", "within two rounds of moves"),
            ("reach2", "no kill this round; reached by path"),
        ):
            v = me.get(key)
            if isinstance(v, dict) and not v:
                v = None
            if isinstance(v, str) and v:
                parts.append(v if v.lower().startswith(lab) else f"{lab}: {v}")
            elif isinstance(v, list) and v:
                txt = [str(x.get("text") or x) if isinstance(x, dict) else str(x) for x in v]
                parts.append(f"{lab}: " + "; ".join(txt))
        if isinstance(hd, str) and hd:
            parts.append(hd)
        elif isinstance(hd, dict):
            bits = []
            n = hd.get("units")
            if isinstance(n, list) and n:
                bits.append(f"{len(n)} unit{'s' if len(n) != 1 else ''} in hand ({_join(n)})")
            elif isinstance(n, int | float) and n:
                mu = re.search(r"in hand \(([^)]*)\)", str(hd.get("text") or ""))
                bits.append(f"{_num(n)} unit{'s' if n != 1 else ''} in hand" + (f" ({mu.group(1)})" if mu else ""))
            for k in ("echo", "cards"):
                if hd.get(k):
                    bits.append(f"{_num(hd[k])} {k}")
            if bits:
                parts.append("held then scores nothing: " + ", ".join(bits))
        if sr:
            tail = " (a loss as things stand)" if "loss" in str(sr) else ""
            parts.append(f"the enemy reaching {_num(win)} before it is the same result for you{tail}")
        if not parts:
            return None
        # round 14 (review11d Q19): the rounds left to score before that Refresh (a count, from the round now)
        al = me.get("alarm") if isinstance(me.get("alarm"), dict) else {}
        left = me.get("rounds_left", dc.get("rounds_left", al.get("rounds_left")))
        if not isinstance(left, int | float) and rnd and isinstance(now, int) and rnd > now:
            left = rnd - now
        tail = ""
        if isinstance(left, int | float) and isinstance(now, int):
            tail = f"; R{now}: {_num(left)} round{'s' if left != 1 else ''} left to score" + (
                f" (R{now}-R{now + int(left) - 1})" if left > 1 else ""
            )
        return "DECK END" + (f" (R{rnd} Refresh{tail})" if rnd else "") + ": " + " | ".join(parts)

    @staticmethod
    def _race_line(rc: dict, me: dict, op: dict, win: float, alarm: bool = False, parts: dict | None = None) -> str:
        """The race as single engine facts (round 9, review6: no expected value, no chance, no forecast): each side's
        mastery and the points it needs; the husks the engine's claim check allows NOW, with who can deny each this
        round; the other side's units whose defeat alone gives the points needed (worth only), with the side's units
        the reach check says can attack each this round. The game is won at the end of the End Phase by both totals
        (40 or more and strictly ahead)."""

        def side(name: str, foe: str, r: dict, m0, o_tot) -> str:
            m = r.get("mastery", m0) or 0
            need = r.get("need", max(0, win - m))
            s = f"{name} {_num(m)}/{win}, " + (f"needs {_num(need)}" if need > 0 else f"at {win} or more")
            if r.get("pending"):
                # S267 (D): the Lua side counted a defeat waiting on its Last Wail
                s += f" ({r['pending']})"

            def deniers(c: dict) -> list:
                # round 16 (review13b F14: "husk_1 by E6 (deniable by ..., M5 (engaged with E4 now) denies E4's claim
                # only)"): a clause about a claimer this claim does not list is left out
                by = {str(x).upper() for x in (c.get("by") or [])} if isinstance(c.get("by"), list) else None
                out = []
                for x in c.get("denied_by") or []:
                    mo = re.search(r"denies ([ME]\d+)'s claim only", str(x))
                    if mo and by is not None and mo.group(1).upper() not in by:
                        continue
                    out.append(x)
                return out

            def deny_tail(c: dict) -> str:
                return f" (deniable by {_join(deniers(c))})" if deniers(c) else ""

            # 2026-12-23 (race triage, b10p_s28: "husk_1 by E4; husk_5 by E4" under "+10 each"): a unit that is the
            # only claimer now of two or more husks is said once, at its first husk ("husk_1 or husk_5 by E4 (one
            # claim)"): a claim equips the relic and a relic carrier cannot claim, so one unit claims one husk
            cl = [c for c in r.get("claims") or [] if isinstance(c, dict)]
            sole: dict = {}
            for c in cl:
                by = c.get("by") if isinstance(c.get("by"), list) else []
                if len(by) == 1:
                    sole.setdefault(str(by[0]), []).append(c)
            claims = []
            for c in cl:
                by = c.get("by") if isinstance(c.get("by"), list) else []
                grp = sole.get(str(by[0])) if len(by) == 1 else None
                if grp and len(grp) > 1:
                    if c is grp[0]:
                        claims.append(
                            " or ".join(f"{g.get('husk')}{deny_tail(g)}" for g in grp) + f" by {by[0]} (one claim)"
                        )
                    continue
                claims.append(f"{c.get('husk')} by {_join(c.get('by') or [])}" + deny_tail(c))
            if claims:
                s += "; end-phase claims as things stand (+10 each): " + "; ".join(claims)  # S181 item 8
            ac = r.get("after_claims")
            # round 16 (review13c G7: "after those claims: 43, at 40 or more; your units worth 7+ ...: M1 4 (after the
            # claims now)"): once the claims reach the win total, a defeat counted only with them is left out
            claims_win = (
                isinstance(ac, dict)
                and isinstance(ac.get("mastery"), int | float)
                and ac["mastery"] >= win
                and not (isinstance(ac.get("need"), int | float) and ac["need"] > 0)
            )
            if isinstance(ac, dict) and ac.get("mastery") is not None and ac.get("mastery") != m:
                # round 15 (review12d D7): the totals once the undenied claims now are made
                an = ac.get("need")
                s += f"; after those claims: {_num(ac['mastery'])}" + (
                    f", needs {_num(an)}" if isinstance(an, int | float) and an > 0 else f", at {win} or more"
                )
            # 2026-12-23 (race triage: b10p_s28 forecast 31, the End Phase 41): the Lua `after_moves`, the total if the
            # units in claim range after moves (the HUSKS line's) claim too, one unit per husk, any denial ignored (an
            # upper bound); said only above the figure before it, with the win total when that is then strictly above
            # the other side's total now (fix round item 2: its total as the Lua side bases `after_claims`, pending
            # defeats counted; never its own optimistic figure, so both sides can carry the warning)
            am = r.get("after_moves")
            amm = am.get("mastery") if isinstance(am, dict) else None
            base = ac["mastery"] if isinstance(ac, dict) and _number(ac.get("mastery")) else m
            if _number(amm) and amm > base:
                s += (
                    f"; if {'your ' if name == 'you' else ''}units in claim range after moves also claim: "
                    f"up to {_num(amm)}"
                )
                if amm >= win and _number(o_tot) and amm > o_tot:
                    s += f" ({_num(win)} or more: the game can end this End Phase)"
            # round 12e: the other side's relic carriers as the Lua side words them (AB.race `carriers[].text`); a
            # carrier there is not listed again among the defeats
            cs = [c for c in (r.get("carriers") or []) if isinstance(c, dict) and c.get("text")]
            shown = {str(c.get("target")) for c in cs}
            # round 13b: the DECK END line's attackable list has every worth; the defeats are not said again here
            # round 16 (review13d H2): both decks short at one Refresh: the totals there decide (the Lua `decided_at`
            # {round, need}: the net to be ahead); the defeat list is counted against the lower need, as the Lua side
            # builds it
            da = r.get("decided_at") if isinstance(r.get("decided_at"), dict) else None
            lab_need = need
            ahead = False
            if da and isinstance(da.get("need"), int | float):
                s += f"; at the R{_num(da.get('round'))} Refresh (both decks short) " + (
                    f"+{_num(da['need'])} net to be ahead" if da["need"] > 0 else "ahead now"
                )
                # round 17 (review14a J2: a seat 12 ahead read every unit "worth 1+ (enough only to be ahead at the
                # shared short Refresh)", the largest repeated line): a side ahead there lists only the defeats that
                # meet its real need
                ahead = da["need"] <= 0 or r.get("ahead") is True
                lab_need = need if ahead else min(need, max(1, da["need"]))
            # round 16 (review13a E5, the Lua `certain`): the other side's units their own activation defeats
            cert = [str(c.get("text") or c.get("unit")) for c in r.get("certain") or [] if isinstance(c, dict)]
            if cert:
                # S315 (triage6 E8, g010p1: "certain" for a Decaying defeat the owner then avoided with Deadly
                # Bargain): the damage is due at the unit's own activation; its owner may remove it before then
                s += "; due at its own activation this round (unless its owner removes it first): " + "; ".join(cert)
            if need > 0 and r.get("defeats") and not isinstance(r.get("attackable"), list):
                ks = [
                    k
                    for k in r.get("defeats") or []
                    if not (k.get("carrier") and str(k.get("target")) in shown)
                    and not (claims_win and k.get("with_claims"))
                    and not (ahead and k.get("at_refresh"))
                ]
                defs = [
                    f"{k.get('target')} {_num(k.get('worth'))}"
                    + (" carrier" if k.get("carrier") else "")
                    + (" (after the end-phase claims)" if k.get("with_claims") else "")  # S181 item 8
                    # round 16 (review13a E6, the Lua `opens`): the claims its defeat opens, +10 each
                    + (f" (+{_num(k['opens'])}: the claims its defeat opens)" if k.get("opens") else "")
                    + (" (enough only to be ahead at the shared short Refresh)" if k.get("at_refresh") else "")
                    # round 17 (review14b K8): a defeat that alone takes that side to the win total
                    + (f" ({_num(win)} or more)" if k.get("reaches_win") else "")
                    + f": {_join(k.get('by'))}"
                    for k in ks
                    if k.get("by")
                ]
                rest = [str(k.get("target")) for k in ks if not k.get("by")]
                if defs or rest:
                    if _number(r.get("defeats_need")) and r["defeats_need"] > 0:
                        # round 18 (review15b R9): the header's worth is the need the Lua side judged the entries by
                        lab_need = r["defeats_need"]
                    lst = (
                        f"{foe} units worth {_num(lab_need)}+ (worth, then who can attack it this round): "
                        + "; ".join(defs + ([f"not attackable this round: {', '.join(rest)}"] if rest else []))
                    )
                    if parts is not None:
                        # round 17 (J2): its own diff unit (shown when it changed)
                        parts[name] = lst
                    else:
                        s += "; " + lst
            return s

        sr = rc["me"].get("seeker_risk")
        risk = f" | {sr['text']}" if isinstance(sr, dict) and sr.get("text") else ""  # round 15 (B15): own Seeker
        return (
            "RACE (facts; a carrier's owner also loses 10; decided by both totals at the end of the End Phase): "
            + side("you", "enemy", rc["me"], me.get("mastery"), rc["opp"].get("mastery", op.get("mastery")))
            + " | "
            + side("enemy", "your", rc["opp"], op.get("mastery"), rc["me"].get("mastery", me.get("mastery")))
            + risk
        )

    def _view(self, *a, **k) -> dict:
        """The adapter's view, with round 18b's `opp.standard_list` kept (the Lua side sends it only when it was
        built anew: a view read for a helper or an order must not swallow it)."""
        v = self.adapter.view(*a, **k)
        sl = ((v or {}).get("opp") or {}).get("standard_list") if isinstance(v, dict) else None
        if isinstance(sl, str) and sl:
            self.std_list = sl
        return v

    def _view_lines(self, v: dict) -> dict:
        """The view as keyed lines (the diff unit)."""
        L: dict = {}
        me, op = v.get("me") or {}, v.get("opp") or {}
        if isinstance(v.get("terrain"), list) and v["terrain"]:
            # faults8 F3b: the terrain a full view sends, kept for the no-roll reads (Arcane's channel discount)
            self.terrain_rows = v["terrain"]
        # S267 (L): the seat's Seeker key (the Lua side's, else from its Seeker card's name), for the handbook
        sk = me.get("seeker_key") or seeker_key(me.get("seeker"))
        if sk:
            self.my_seeker = sk
        win = v.get("win_at") or WIN_AT
        ini = v.get("initiative")
        ini = "you" if ini and ini == me.get("seat") else ("enemy" if ini else "?")
        self._ini_word = ini  # S294 pass 2 (group 14): the concurrent-trigger line's sides, from this seat

        L["head"] = (
            f"R{v.get('round')} {v.get('phase')} | you ({me.get('seat')}) mastery {me.get('mastery')}/{win} echo "
            f"{me.get('echo')} deck {me.get('deck')} | enemy mastery {op.get('mastery')}/{win} echo {op.get('echo')} "
            f"hand {op.get('hand_size')} deck {op.get('deck')} | initiative {ini}"
            # round 17 (review14c L8: "enemy swifts seen: Endless Rage (5)" for eight rounds after its one copy was
            # banished as a bid): the Lua list is the enemy's face-up discard and banish piles, so it says that
            + (
                f" | enemy swifts used (played or bid: in its discard / banish): " f"{_join(op['revealed_swifts'])}"
                if op.get("revealed_swifts")
                else ""
            )
            + self._to_activate(v, me, op)
        )
        # round 15 (review12c C7, the leader that sat still): the Lua side's race facts for a seat the clock is not
        # against too (mastery since a round, its own units the enemy can damage with no reply, the two-round reach)
        rcm = (v.get("race") or {}).get("me") if isinstance(v.get("race"), dict) else None
        # round 17 (review14c L7: 19 RACE FACTS lines copied DECK END for a seat short ALONE that was level): level
        # counts only at a shared short Refresh
        ck0 = v.get("clock") if isinstance(v.get("clock"), dict) else {}
        lvl = (me.get("mastery") or 0) == (op.get("mastery") or 0) and ck0.get("first_short") == "both"
        # round 16 (review13d H1): a level seat at a shared short Refresh gets them too (it also gets DECK END now)
        # round 18 (review15d T10): no race facts once the game is over
        if (
            isinstance(rcm, dict)
            and v.get("phase") != "game_over"
            and self.over is None
            and (not self._deck_against(v.get("clock"), v) or lvl)
        ):
            lead = []
            for key, lab in (
                ("trend", "mastery"),
                ("exposed", "exposed with no reply"),
                ("two_round", "within two rounds of moves"),
                ("reach2", "no kill this round; reached by path"),
            ):
                x = rcm.get(key)
                if isinstance(x, list) and x:
                    x = "; ".join(str(e.get("text") or e) if isinstance(e, dict) else str(e) for e in x)
                if isinstance(x, str) and x:
                    lead.append(x if x.lower().startswith((lab, "since")) else f"{lab}: {x}")
            if lead:
                L["race_facts"] = "RACE FACTS: " + " | ".join(lead)
        # round 14 (the Lua side's me.legacy, review11a Y3; opp.known_cards, review11b Z1): shown when they change
        lg = me.get("legacy")
        if isinstance(lg, dict) and lg.get("skills"):
            sk = [f"{x.get('name')}: {x.get('text')}" if isinstance(x, dict) else str(x) for x in lg["skills"] if x]
            L["legacy"] = f"LEGACY {lg.get('card') or ''}: " + " | ".join(sk)
        ci = me.get("closed_in")
        # S292 (B13): the units CLOSED IN now (id -> text), for the 'activate' step's stop
        self.closed_now = {
            str(x.get("id")): str(x.get("text") or "no legal move now")
            for x in (ci if isinstance(ci, list) else [])
            if isinstance(x, dict) and x.get("id") and x.get("kind") != "hazard"
        }
        if isinstance(ci, list) and ci:
            # round 16 (review13d H7): the Lua side's own units with no legal move, a view fact (shown when it changes)
            # round 17 (review14d M11, review14a / 14c: "closed in: ...; closed in: ..." named no unit): the id first
            def ci_text(x) -> str:
                if not isinstance(x, dict):
                    return str(x)
                uid, t = str(x.get("id") or ""), str(x.get("text") or "")
                if not t:
                    return uid
                return t if not uid or t.startswith(uid) else f"{uid}: {t}"

            # round 17 (the Lua `kind`): a unit whose only ways out cross Hazardous terrain is not closed in
            hz = [x for x in ci if isinstance(x, dict) and x.get("kind") == "hazard"]
            cl = [x for x in ci if x not in hz]
            if cl:
                L["closed_in"] = "CLOSED IN (no legal move now): " + "; ".join(ci_text(x) for x in cl)
            if hz:
                L["route_hazard"] = "ONLY THROUGH HAZARDOUS (every way out crosses it): " + "; ".join(
                    ci_text(x) for x in hz
                )
        olg = op.get("legacy")
        if isinstance(olg, dict) and (olg.get("skills") or olg.get("card")):
            # round 16 (review13b F2: the enemy's face-up Legacy, never shown): the Lua side's opp.legacy, as yours
            sk = [
                f"{x.get('name')}: {x.get('text')}" if isinstance(x, dict) else str(x) for x in olg.get("skills") or []
            ]
            L["opp_legacy"] = f"ENEMY LEGACY {olg.get('card') or ''}" + (": " + " | ".join(sk) if sk else "")
        kc = op.get("known_cards")
        if isinstance(kc, list) and kc:
            L["known"] = "ENEMY CARDS KNOWN (public): " + "; ".join(
                str(x.get("text") or x.get("card")) if isinstance(x, dict) else str(x) for x in kc
            )
        sl = op.get("standard_list")
        if isinstance(sl, str) and sl:
            self.std_list = sl
        if self.std_list and v.get("phase") != "game_over":
            # round 18b (review15a P4, review15d T3, review15c question 1): the Lua public deck-list fact, kept here
            # so a view read elsewhere cannot swallow it; the line shows again only when it changes
            L["std_list"] = self.std_list
            # S310 (triage5 class 10): the list's other cancels and preventions, named after the Lua count
            if "cancels / preventions" in self.std_list:
                L["std_list"] = std_list_with_left_out(self.std_list, self._enemy_deck_list(v))
        dr = op.get("discard_reuse")
        if isinstance(dr, str) and dr and v.get("phase") != "game_over":
            # S265: the Lua ENEMY DISCARD fact (its piles, the live reuse effects and what each reaches), sent every
            # view; shown again only when it changes
            L["enemy_discard"] = dr
        ck = v.get("clock")
        self.deck_alarm = None
        self.view_no += 1
        self.round_now = v.get("round")
        if isinstance(me.get("echo"), int | float):
            self.echo_now = me["echo"]
        # review9 B16(10): no clock once the game is over (it said "short at the R14 Refresh" after it)
        if ck and v.get("phase") != "game_over":
            L["clock"] = self._clock_line(ck, v)
        # S319 (triage7 item 1): the deck end's win-path words (DECK END, RACE's deck clauses) only within
        # DECK_END_NEAR rounds, as the clock line itself
        near = bool(ck) and self._deck_end_near(ck, v)
        rc = v.get("race")
        self.race_attackable = None
        self.race_kills = self.race_spell_kills = None
        self.deck_end_key = None
        # round 17 (review14d M17(6), review14a: "you 10/40, needs 36" after the game ended): no race once it is over
        if (
            isinstance(rc, dict)
            and isinstance(rc.get("me"), dict)
            and isinstance(rc.get("opp"), dict)
            and v.get("phase") != "game_over"
        ):
            rn = v.get("round") if isinstance(v.get("round"), int) else None
            sh = ((ck or {}).get("both_short_round") or ((ck or {}).get("me") or {}).get("short_round")) if ck else None
            de = self._deck_end_line(rc["me"], rc["opp"], self.deck_alarm is not None, win, rn, sh)
            # S163 (live drive 1, L3): the block only while the clock is against the seat (the Lua side's condition,
            # checked here too: never in setup; with a clock, short first or behind at a shared short Refresh)
            if de and v.get("phase") != "setup" and (not ck or (near and self._deck_against(ck, v))):
                L["deck_end"] = de
            dk = rc["me"].get("deck_end_key")
            self.deck_end_key = str(dk) if dk is not None else None
            at = rc["me"].get("attackable")
            self.race_attackable = [] if isinstance(at, dict) and not at else at if isinstance(at, list) else None
            # round 15 (review12a A7): what can KILL this round (the 'end all' alarm stop reads it)
            for key, attr in (("kills", "race_kills"), ("spell_kills", "race_spell_kills")):
                kv = rc["me"].get(key)
                setattr(self, attr, [] if isinstance(kv, dict) and not kv else kv if isinstance(kv, list) else None)
            rparts: dict = {}
            L["race_now"] = self._race_line(rc, me, op, win, alarm=self.deck_alarm is not None, parts=rparts)
            # round 17 (review14d M15): a Seeker off the board, in its Seeker zone (the Lua `seeker_zone` {card, text})
            sz = [
                str(rc[k]["seeker_zone"].get("text") or rc[k]["seeker_zone"].get("card"))
                for k in ("me", "opp")
                if isinstance(rc[k].get("seeker_zone"), dict)
            ]
            if sz:
                L["seeker_zone"] = "SEEKER ZONE: " + " | ".join(sz)
            od = rc["me"].get("one_defeat")
            # S315 (triage6 E11, g020p2: "!!!" beside "attackable this round: none"): the Lua `quiet` flag (no enemy
            # can attack those units this round) keeps the line a plain fact, without the alarm mark
            od_quiet = isinstance(od, dict) and bool(od.get("quiet"))
            od = od.get("text") if isinstance(od, dict) else od
            if isinstance(od, str) and od:
                # round 17 (review14b K8): one own defeat takes the enemy to 40 (the Lua side's line)
                if od_quiet:
                    L["one_defeat"] = re.sub(r"^!!!\s*", "", od)
                else:
                    L["one_defeat"] = od if od.startswith("!!!") else "!!! " + od
            ow = rc["me"].get("one_win")
            ow = ow.get("text") if isinstance(ow, dict) else ow
            if isinstance(ow, str) and ow:
                # S189 (item 8): the seat's own win by one or two enemy defeats (the Lua side's AB.win_defeats)
                L["one_win"] = ow if ow.startswith("!!!") else "!!! " + ow
            ol = rc["me"].get("own_loss")
            ol = ol.get("text") if isinstance(ol, dict) else ol
            if isinstance(ol, str) and ol:
                # S190 (item 12): the seat at 40 or more, and one own defeat (a relic carrier's -10) takes it below
                # (the Lua side's AB.race, from the CARRIERS entries' own figures)
                L["own_loss"] = ol if ol.startswith("!!!") else "!!! " + ol
            if rparts and v.get("phase") != "game_over":
                # round 17 (J2): the defeat lists, a line of their own, repeated only when they change
                L["race_defs"] = "RACE DEFEATS: " + " | ".join(f"{k}: {t}" for k, t in rparts.items())
            if ck and near and ck.get("first_short") == "opp" and v.get("phase") != "setup":
                # round 16 (review13c G14: the seat the clock favours read only "the enemy comes up short first"):
                # what that Refresh means for it, from the totals
                orr = (ck.get("opp") or {}).get("short_round")
                # S190 (live11 #59: "needs 26 ... (it needs 23)" at 42 to 17): the race's own need (it must pass a
                # seat at 40 or more), the figure the line's "needs" already says
                on = rc["opp"].get("need")
                if not isinstance(on, int | float):
                    on = max(0, win - (op.get("mastery") or 0))
                L["race_now"] += (
                    f" | the enemy's deck comes up short first (R{_num(orr)} Refresh): that Refresh is the enemy's loss "
                    f"unless it reaches {_num(win)} and leads at an End Phase before it (it needs {_num(on)})"
                )
            if (
                ck
                and near
                and ck.get("first_short") == "both"
                and ck.get("both_short_round")
                and v.get("phase") != "setup"
                and self.deck_alarm is None  # the alarm says it for a seat behind or level
                and not isinstance(rc["me"].get("decided_at"), dict)  # the Lua side's own figure, in the line
            ):
                # round 16 (review13d H2: "needs 20" for ten rounds of a 20-20 game both decks end at R13): the
                # totals at that Refresh decide too, by the net
                m0, o0 = me.get("mastery") or 0, op.get("mastery") or 0
                L["race_now"] += (
                    f" | at the R{ck['both_short_round']} Refresh (both decks short) more mastery wins: "
                    + (
                        f"you need +{_num(o0 - m0 + 1)} net to be ahead" + (" (level: a draw)" if m0 == o0 else "")
                        if m0 <= o0
                        else f"the enemy needs +{_num(m0 - o0 + 1)} net to be ahead (+{_num(m0 - o0)} to draw)"
                    )
                )
            # round 12e: the relic carriers as the Lua side words them (AB.race `carriers[].text`: the enemy's under
            # race.me, yours under race.opp), one line; re-shown when a fact other than a distance or a point changes
            cobj = [
                c
                for side in ("me", "opp")
                for c in rc[side].get("carriers") or []
                if isinstance(c, dict) and c.get("text")
            ]
            cs = [str(c["text"]).replace(" by the reach check", "") for c in cobj]
            if cs:
                L["carriers"] = "CARRIERS: " + " | ".join(cs)
                # round 14 (review11c section 9, review11d Q18: the largest line kind): each carrier its own diff unit,
                # keyed by the Lua side's `key` (its facts) when sent, else its text less points and distances
                keys = [str(c["key"]) if c.get("key") is not None else None for c in cobj]
                L["k:carriers"] = "|".join(keys) if all(keys) else CARRIER_SHAPE.sub("", L["carriers"])
                spots = [f"{round(float(x))},{round(float(z))}" for x, z in CARRIER_SPOT.findall(L["carriers"])]
                if spots:
                    L["k:carriers"] += "|spots=" + ";".join(spots)  # fault triage 13
                for c, k in zip(cs, keys, strict=True):
                    cid = (re.match(r"^([ME]\d+)\b", c) or re.match(r"^(\S+)", c)).group(1)
                    L["cc:" + cid] = c
                    # fault triage 13: the husk spot (to the inch) is in the key, so a moved carrier's line is shown
                    # again (the Lua key and the fallback both leave points out)
                    sp = CARRIER_SPOT.search(c)
                    spot = f"|spot={round(float(sp.group(1)))},{round(float(sp.group(2)))}" if sp else ""
                    L["ck:" + cid] = (k if k else CARRIER_SHAPE.sub("", c)) + spot
        ss = me.get("spell_sums")
        if isinstance(ss, list) and ss:
            # round 16b (review13d H3): the most damage the seat's own hand spells deal one enemy this round (the Lua
            # rows' text); a row the DECK END block already carries is not said twice
            rows = [r for r in ss if isinstance(r, dict) and r.get("text")]
            shown = [r for r in rows if not (r.get("in_deck_end") and "deck_end" in L)]
            if shown:
                L["spell_sums"] = "SPELLS IN HAND, summed (your own hand): " + " | ".join(str(r["text"]) for r in shown)
            lo = next((r.get("left_out") for r in rows if r.get("left_out")), None)
            if lo and not self.sums_left_said:
                self.sums_left_said = True
                L["sums_left"] = f"  (spell sums leave out: {_join(lo)})"
        mine_r, enemy_r = [], []
        for u in v.get("units") or []:
            flags = [
                f
                for f, on in (
                    ("ACTIVE", u.get("active")),
                    ("EXH", u.get("exhausted")),
                    ("ENG", u.get("engaged")),
                    ("SEEKER", u.get("seeker")),
                    ("RELIC", u.get("carrier")),
                )
                if on
            ]
            if u.get("wail"):
                # S267 (D): a Spirit at 0 health waiting on (or acting through) its Last Wail: still on the board
                # S269: while the offer is open it is a choice not yet made (the enemy's Spirit too): "may act once"
                # S269: an older game side sends no `wail_acting`: only that its Last Wail is pending
                flags.append(
                    "DEFEATED (Last Wail pending)"
                    if "wail_acting" not in u
                    else "DEFEATED (Last Wail: acting now, its one action; then it is removed)"
                    if u.get("wail_acting")
                    else "DEFEATED (Last Wail: it may act once, then it is removed)"
                )
            # S189 (item 1): a carried relic with its own text (the Lua side's relic_text: "<relic>: <text>")
            atts = [str(a) for a in u.get("att") or []]
            rt = str(u.get("relic_text") or "")
            if rt:
                atts = [rt if rt.startswith(a + ":") else a for a in atts]
            att = f" [{', '.join(atts)}]" if atts else ""
            pos = f"hp {_num(u.get('hp'))}/{_num(u.get('max_hp'))} @({_num(u.get('x'))},{_num(u.get('z'))})"
            if u.get("no_attack"):
                # S189 fix 2 (verify MINOR-3): a unit that prints no RNG, ACC or POW (the Lua `no_attack`): "no
                # attack", as its staging line and the `card` query say, never "rng0 acc0 pow h0/g0/c0"
                stats = f"{u.get('card')} spd{_num(u.get('spd'))} def{_num(u.get('def'))} no attack{att}"
            else:
                stats = (
                    f"{u.get('card')} spd{_num(u.get('spd'))} rng{_num(u.get('rng'))} def{_num(u.get('def'))} "
                    f"acc{_num(u.get('acc'))} pow {u.get('pow') or '?'}{att}"
                )
            L["u:" + u["id"]] = f"{u['id']} {stats} {pos}" + (" " + " ".join(flags) if flags else "")
            L["s:" + u["id"]] = stats
            short = f"{u['id']} {pos}" + (" " + " ".join(flags) if flags else "")
            L["ro:" + u["id"]] = short  # round 14: the roster's diff unit
            if u.get("skills"):
                # round 16 (review13c G3: Dire 3, Hit and Run, Regeneration 2 shown nowhere): the Lua side's printed
                # and granted skills; a STATS line is shown again only when it changes
                stats += f" [skills: {_join(u['skills'])}]"
                L["u:" + u["id"]] = f"{u['id']} {stats} {pos}" + (" " + " ".join(flags) if flags else "")
                L["s:" + u["id"]] = stats
            if u.get("defeat"):
                # S189 (item 1): what its defeat scores, each side (AB.defeat_words)
                stats += f"; {u['defeat']}"
                L["u:" + u["id"]] = f"{u['id']} {stats} {pos}" + (" " + " ".join(flags) if flags else "")
                L["s:" + u["id"]] = stats
            L["sc:" + u["id"]] = stats  # efficiency pass: the stats less the traits (a traits-only STATS line)
            if u.get("traits") and u.get("mine"):
                # S275: a lone denier the enemy can move by force (Core._forced_tail), said on its "only denier" trait
                tr = [str(t) for t in u["traits"]]
                for i, t in enumerate(tr):
                    if ONLY_DENIER.match(t):
                        tr[i] = t + self._forced_tail(u, v)
                u = dict(u, traits=tr)
            if u.get("traits"):
                L["u:" + u["id"]] += " (" + _join(u["traits"]) + ")"
                L["s:" + u["id"]] = stats + " (" + _join(u["traits"]) + ")"
                L["tr:" + u["id"]] = _join(u["traits"])
            (mine_r if u["id"].startswith("M") else enemy_r).append(short)
        L["roster"] = "ENEMIES: " + ("; ".join(enemy_r) or "none") + " | YOURS: " + ("; ".join(mine_r) or "none")
        # round 17 (review14d M3 / M4, review14a J6, review14b: Epher "kills 0%" three times beside a summed 19.5 on 16
        # hp): each own unit's summed exposure as the Lua side words it, one line, shown when it changes
        xs = []
        # S275: damage with no roll that could finish the Seeker or a carrier, beside the kill % (attacks only)
        nrt = self._no_roll_tails(v)
        said_x: dict = {}
        for u in v.get("units") or []:
            xt = self._exposure_text(u) if u.get("mine") or str(u.get("id", "")).startswith("M") else ""
            tail = nrt.get(str(u.get("id")))
            if xt:
                xs.append(
                    (xt if xt.startswith(str(u.get("id"))) else f"{u.get('id')}: {xt}") + (tail[0] if tail else "")
                )
            elif tail and tail[1] and not tail[2]:
                xs.append(tail[0])
            elif tail and tail[1]:
                # said this round: not printed again, but its view key stays (no "no enemy reach now" for it)
                said_x[str(u.get("id"))] = tail[0]
        # S189 (item 4d): beside the risk figures, the score when the seat is behind on mastery
        behind = ""
        mm, om = me.get("mastery"), op.get("mastery")
        # faults of runs 10-11 (item 7, l11p_s24 row 156: "behind on mastery, 25 to 29" beside RACE's "15 ... 32" with
        # a Last Wail defeat pending): the RACE line's figures (the pending defeats counted), said so
        rcx = v.get("race") if isinstance(v.get("race"), dict) else {}
        rme, rop = rcx.get("me") or {}, rcx.get("opp") or {}
        pend = ""
        if (rme.get("pending") or rop.get("pending")) and _number(rme.get("mastery")) and _number(rop.get("mastery")):
            mm, om = rme["mastery"], rop["mastery"]
            pend = f" with the pending defeats counted, as in RACE (now {_num(me.get('mastery'))} to {_num(op.get('mastery'))})"
        if isinstance(mm, int | float) and isinstance(om, int | float) and mm < om:
            behind = f"; you are behind on mastery, {_num(mm)} to {_num(om)}{pend}"
        L["k:behind"] = behind
        if xs:
            L["exposure"] = f"EXPOSURE (your units{behind}): " + " | ".join(xs)
            for t in xs:
                L["xp:" + t.split(":", 1)[0].split()[0]] = t
        for uid, t in said_x.items():
            L["xp:" + uid] = t
        # S174 (anti-stall, the owner: "stating what it can gain, not just the risks"): beside the risks, what the
        # seat's units can gain this round (the Lua side's AB.gains: each unit alone, its best target) and the husks
        # it can claim or deny (the HUSKS facts); shown when it changes, never deferred (not a DEFER block)
        gl = self._gains_line(me.get("gains"), v.get("husks"), v.get("active"))
        if gl:
            L["gains"] = gl
        # S273: GAINS lists something besides attacks on a target the Pact of Demise defeats anyway (the PLAY line)
        live = [g for g in me.get("gains") or [] if not (isinstance(g, dict) and g.get("doomed"))]
        self.gains_live = gl is not None and (
            len(live) == len(me.get("gains") or []) or self._gains_line(live, v.get("husks")) is not None
        )
        so = me.get("standoff")
        if isinstance(so, dict) and so.get("text"):
            # S174: once a round (the text names the round count), from the 2nd round in a row with no attack by
            # this seat
            L["standoff"] = str(so["text"])
        # S175 (anti-passivity round 2): the seat's top attacks this round, low odds included, or the closest unit
        # and enemy when none is legal; shown when it changes, never deferred. The stops of a passive round read them
        self.best_shots = me.get("best_shots") if isinstance(me.get("best_shots"), dict) else None
        st = me.get("standing")
        self.standing = str(st.get("result")) if isinstance(st, dict) and st.get("result") else None
        self.last_attack_round = me.get("last_attack_round")
        bl = self._best_shots_line(self.best_shots)
        if bl:
            L["best_shots"] = bl
        hs, used = [], []
        mine_m, opp_m = me.get("mastery") or 0, op.get("mastery") or 0
        self.score = (mine_m, opp_m, win)
        self.hand_types = {str(c.get("card")).lower(): str(c.get("type")) for c in me.get("hand") or []}
        if "hand" in me:
            # round 14 (review11c V13): the orders say when a cast spends the last copy in hand
            counts: dict = {}
            for c in me.get("hand") or []:
                counts[str(c.get("card")).lower()] = counts.get(str(c.get("card")).lower(), 0) + 1
            self.orders.hand = counts
        # round 9 (review6): the husk lines are the engine's checks only; who would "win" with a claim is not said
        # (the RACE line has the totals and the claims allowed now)
        self.own_claim = {}
        self.husk_enemy_rim = {}  # round 17 (K9): husk id (lower case) -> the nearest enemy's rim distance
        self.husk_enemy_within: set = set()  # S292 (E5): husk ids (lower case) an enemy stands nearby (engine check)
        # S292 fix round (C1): husk ids whose reply carried `enemy_within` at all (true or false): for those the
        # engine's answer is final, and the rounded rim is read only for an older view that sends no key
        self.husk_enemy_known: set = set()
        self.husks_used = {}
        for h in v.get("husks") or []:
            if h.get("used"):
                self.husks_used[str(h["id"])] = str(h.get("by") or "")
                by = {"you": " (you)", "enemy": " (enemy)"}.get(h.get("by") or "", "")
                used.append(f"{h['id']}{by}")
                continue
            # round 13 (review10b U15(3)): a side with no distance (no unit on the board yet) is left out, not "?"
            near = [
                f'{w} {_rim(h.get(k))}"'
                # faults8 gap 11: the Lua side's reason when the seat's nearest unit there denies nothing
                + (f" ({h['mine_note']})" if k == "mine_rim" and h.get("mine_note") else "")
                for w, k in (("you", "mine_rim"), ("enemy", "enemy_rim"))
                if h.get(k) is not None
            ]
            s = f'{h["id"]}@({_num(h.get("x"))},{_num(h.get("z"))}) open' + (
                ", nearest: " + " ".join(near) if near else ""
            )
            self.own_claim[str(h["id"]).lower()] = [str(x) for x in h.get("mine") or []]
            if _number(h.get("enemy_rim")):
                self.husk_enemy_rim[str(h["id"]).lower()] = h["enemy_rim"]
            # S292 (E5 cause A, 109_p2): the engine's own "an enemy stands nearby" (agent_view.lua `enemy_within`:
            # within 1" and in line of effect), never the rim rounded to a tenth
            if "enemy_within" in h:
                self.husk_enemy_known.add(str(h["id"]).lower())
            if h.get("enemy_within"):
                self.husk_enemy_within.add(str(h["id"]).lower())
            if h.get("mine"):
                s += f"; YOU CAN CLAIM with {', '.join(h['mine'])}"
            if h.get("theirs"):
                s += f"; ENEMY CAN CLAIM with {', '.join(h['theirs'])}"
            if h.get("could"):
                s += f"; in claim range after moves: {_join(h['could'])}"
                # S294 (info faults, group 2): what that route takes (Hazardous on the way, Boosting speed)
                if isinstance(h.get("could_notes"), list) and h["could_notes"]:
                    s += f" ({'; '.join(str(x) for x in h['could_notes'])})"
            # round 12e: a claimer in range refused only by the other side's units (AB.held_back), the husk said once
            hb = [str(x).replace(f" is in claim range of {h['id']}, held", " held") for x in h.get("held_back") or []]
            if hb:
                s += "; " + "; ".join(hb)
            if h.get("blocked"):
                s += f"; blocked: {'; '.join(h['blocked'])}"
            if h.get("could_with"):
                s += f"; COULD with a public effect: {_join(h['could_with'])}"
            if h.get("deny_mine"):
                s += f"; ENEMY CAN DENY your claim: {_join(h['deny_mine'])}"
            if h.get("deny_theirs"):
                s += f"; YOU CAN DENY their claim: {_join(h['deny_theirs'])}"
            hs.append(s)
            L["hh:" + str(h["id"])] = s  # round 14 (review11a/d): each husk its own diff unit, moved distances aside
            L["hk:" + str(h["id"])] = str(h["key"]) if h.get("key") is not None else SHAPE.sub("", s)
        if used:
            hs.append("claimed, used up: " + ", ".join(used))
        L["husks"] = "HUSKS: " + (" | ".join(hs) if hs else "none")
        # round 13 (review10a/b efficiency): once every husk is used up the line is repeated only when it changes
        L["k:husks_open"] = "1" if len(hs) - (1 if used else 0) > 0 else ""
        hand = me.get("hand") or []
        self.hand_now = hand if "hand" in me else None
        # round 13: the HAND line's names (its diff key); the line itself, with each card's text at first sight
        # only, is written when it is shown (_hand_line)
        L["hand"] = "HAND: " + (
            "; ".join(f"{c['card']} ({c.get('type')}, {_num(c.get('cost'))})" for c in hand) if hand else "empty"
        )
        L["k:hand"] = L["hand"]
        a = v.get("active")
        self.active_id = a.get("id") if isinstance(a, dict) else None
        self.active_rim = {
            r["id"]: r.get("rim") for r in (a or {}).get("reach") or [] if isinstance(r, dict) and r.get("id")
        }
        if a:
            # the enemies the active unit can attack or charge now, and those that threaten it; the others in one
            # count (reach <unit> has every enemy, with why not and the attacks after a move)
            parts, rest = [], 0
            for r in a.get("reach") or []:
                can = [f"attack now ({r['now']})"] if r.get("now") else []
                if r.get("charge"):
                    can.append("charge")
                if r.get("threatens"):
                    can.append("THREATENS-YOU")
                if can:
                    parts.append(f'{r["id"]} {_num(r.get("rim"))}" ' + ", ".join(can))
                else:
                    rest += 1
            if rest:
                parts.append(f"{rest} more out of reach now")
            L["active"] = (
                f"ACTIVE {a['id']} ap {_num(a.get('ap'))} spd {_num(a.get('spd'))}: "
                + ("; ".join(parts) if parts else "no enemy")
                + " (reach <unit>: every enemy, attacks after a move)"
                # round 10 (review7 c2): an AP cap on the unit, named with its source
                + (f" | AP CAP: {'; '.join(a['caps'])}" if a.get("caps") else "")
            )
        # the last view's units (round 10: a reaction's outcome is read from them)
        self.units_now = {u["id"]: u for u in v.get("units") or [] if u.get("id")}
        # faults of runs 10-11 (5a): every card of this seat's units seen this game (an event names a unit by card)
        self.own_cards_seen.update(
            str(u.get("card")) for u in self.units_now.values() if u.get("mine") and u.get("card")
        )
        self._dmg_seen = {}  # Griza run 4 (item 5): the damage seen since this view (Core._rolled_damage)
        self._heal_seen = {}  # fix round (view_verify A5): and the health recovered since it
        self.view_now = v  # the lookups read the last view (Core._lookup)
        self.orders.units = self.units_now
        self.hand_costs = [
            (str(c.get("card")), c.get("cost") or 0)
            for c in me.get("hand") or []
            if isinstance(c.get("cost"), int | float)
        ]
        return L

    @staticmethod
    def _to_activate(v: dict, me: dict, op: dict) -> str:
        """Round 15 (review12b Z13 / B15, review12c C1, review12d: the count of units still to activate this round):
        the Lua side's `to_activate` (a count or the unit codes) per side, else, in the action phase, the units on
        the board not exhausted (public flags)."""
        if v.get("phase") != "action":
            return ""

        def side(x: dict, pre: str):
            t = x.get("to_activate")
            us_ = x.get("to_activate_units")
            if isinstance(t, int | float) and not isinstance(t, bool) and isinstance(us_, list):
                return _num(t) + (f" ({', '.join(str(u) for u in us_)})" if pre == "E" and us_ else "")
            if isinstance(t, list):
                return f"{len(t)}" + (f" ({', '.join(str(u) for u in t)})" if pre == "E" and t else "")
            if isinstance(t, int | float) and not isinstance(t, bool):
                return _num(t)
            us = [u for u in v.get("units") or [] if str(u.get("id", "")).startswith(pre)]
            if not us:
                return None
            left = [str(u["id"]) for u in us if not u.get("exhausted") and not u.get("active")]
            return f"{len(left)}" + (f" ({', '.join(left)})" if pre == "E" and left else "")

        a, b = side(me, "M"), side(op, "E")
        if a is None and b is None:
            return ""
        # faults of runs 10-11 (item 6, b11p_s23 row 62: "you 0" while M3, activated for the seat in that reply, was
        # ACTIVE with 2 AP): an active unit is no longer one to activate; with none left besides it, said so
        act = [str(u["id"]) for u in v.get("units") or [] if u.get("active") and str(u.get("id", "")).startswith("M")]
        tail = f" (besides {', '.join(act)}, active now)" if act and str(a or 0) == "0" else ""
        return f" | to activate this round: you {a or 0}{tail}, enemy {b or 0}"

    def _terrain_lines(self, v: dict) -> list[str]:
        out = []
        for t in v.get("terrain") or []:
            regs = "; ".join(
                f"{r.get('kind')} @({_num(r.get('x'))},{_num(r.get('z'))}) r{_num(r.get('r'))}"
                for r in t.get("regions") or []
            )
            sk = ", ".join(t.get("skills") or []) or "no skills"
            out.append(
                f"  {t.get('name')} @({_num(t.get('x'))},{_num(t.get('z'))}) r{_num(t.get('r'))} [{sk}]"
                + (f" obstacles: {regs}" if regs else " (no obstacle regions)")
            )
        return (
            ["TERRAIN (tall blocks moves and line of effect, short blocks moves; Hazardous N = damage):"] + out
            if out
            else []
        )

    def _deferred(self, d: dict, lines: dict) -> list:
        """Efficiency pass: at a reaction prompt inside the enemy's activation (DEFER_AT, by public facts) the board
        blocks below are not repeated; the seat's next other reply shows what changed since it last SAW them (the
        diff base stays the last shown). Returns the names of those that changed (a DEFERRED line names them)."""
        out = []
        xk = [x for x in lines if x.startswith("xp:")]
        if any(self._xp_changed(self.last.get(x), lines[x]) for x in xk) or any(
            x.startswith("xp:") and x not in lines for x in self.last
        ):
            out.append("EXPOSURE")
        if "husks" in lines and self._husks_delta(lines):
            out.append("HUSKS")
        if "carriers" in lines and self.last.get("k:carriers") != lines.get("k:carriers"):
            out.append("CARRIERS")
        for k, name in (("race_defs", "RACE DEFEATS"), ("deck_end", "DECK END"), ("clock", "DECK CLOCK")):
            if k in lines and deferrable(k, lines) and self.last.get(k) != lines[k]:
                out.append(name)
        return out

    def _defer_here(self, d: dict, full: bool, asked: bool) -> bool:
        return (
            not full
            and not asked
            and d.get("status") == "decision"
            and str(d.get("type")) in DEFER_AT
            and bool(self.last)
            and self._out_of_turn(d)
        )

    def _render(self, d: dict, full: bool, asked: bool = False) -> str:
        active = d.get("unit") if (d.get("type") == "action_choose_action" and d.get("unit_mine", True)) else None
        # review9b N19: the terrain placed so far at every placement prompt (when it changed), and the whole list once
        # more at the first view after placement (the first full view came before any piece was down)
        placing = str(d.get("type") or "").startswith("turn:placement")
        want_terrain = (full and not self.terrain_shown) or placing or self.terrain_shown == "placing"
        v = self._view(active, full=want_terrain) if want_terrain else self._view(active)
        lines = self._view_lines(v)
        # S178 round 6 (LIVE05 D43): the decision the view facts (BEST SHOTS) were read for
        self.facts_dec = d.get("id")
        if self.view_record is not None and d.get("status") == "decision" and isinstance(v, dict):
            # AGENT_BRIDGE_RECORD_VIEWS=1 (a TTS mod game, which keeps no console record): the decision and the view
            # read for it, so audit_hints.py can replay the game (about 40 KB a view: off by default)
            try:
                with open(self.view_record, "a", encoding="utf-8", newline="\n") as f:
                    f.write(json.dumps({"d": d, "v": v}, ensure_ascii=False, default=str) + "\n")
            except (OSError, ValueError):
                pass
        out = []
        prev_round = self.render_round
        rt = self._round_turn(v)
        if rt:
            out.append(rt)
        if isinstance(v, dict) and v.get("as_of_last_decision"):
            # S190 fix round (review m8): the HTTP adapter's fallback (the game gave no view now): the figures are the
            # last decision's, not the board now
            out.append(
                "AS OF YOUR LAST DECISION: the game gave no view now (it is busy); every figure below (health, "
                "positions, counts) is as it was at your last decision, not now"
            )
        if self.reconnect_note:
            self.reconnect_note = False
            out.append("RECONNECTED: the game link was re-established; unit codes may have changed (full view below).")
        tl = self._terrain_lines(v) if want_terrain else []
        if tl and not placing:
            self.terrain_game = True
        if want_terrain:
            if full or tl != self.terrain_last:
                self.terrain_last = tl
            else:
                tl = []
            self.terrain_shown = "placing" if placing else True
        if full:
            out.append("UNITS (M = yours, E = enemy; distances rim to rim, inches; stats as now, items included):")
            out.append(HUSK_RULE)
            out += [
                self._hand_line(True) if k == "hand" else lines[k]
                for k in lines
                if not k.startswith(INTERNAL) and k != "roster"
            ]
            self._nr_mark(lines[k] for k in lines if k.startswith("xp:"))
            self.roster_round = self.round_now
            if "deck_end" in lines:
                hd, _, bd = lines["deck_end"].partition(": ")
                self.deck_end_parts = [self.round_now, hd, bd.split(" | "), self.deck_end_key]
            out += tl
            if not tl and self.terrain_game:
                out.append("TERRAIN: as listed before (it does not change after setup; 'state terrain' lists it)")
        else:
            out += tl
            gone = [k for k in self.last if k.startswith("u:") and k not in lines]
            if gone:
                out.append("GONE (defeated or removed): " + ", ".join(k[2:] for k in gone))
            defer = self._defer_here(d, full, asked)
            deferred = self._deferred(d, lines) if defer else []
            hold: set = set()  # view keys whose diff base stays the seat's last shown value
            for k in lines:
                if defer and deferrable(k, lines):
                    continue
                if k.startswith("u:"):
                    # a unit's stats line again only when its stats changed (new unit, item, buff)
                    uid = k[2:]
                    if self.last.get("s:" + uid) != lines["s:" + uid]:
                        if (
                            "s:" + uid in self.last
                            and self.last.get("sc:" + uid) == lines.get("sc:" + uid)
                            and lines.get("tr:" + uid)
                        ):
                            # efficiency pass (v43 player2: STATS 7% of the replies, most of them a changed trait fact
                            # under the same stats): only its traits (hp, point and flags: the ENEMIES / YOURS line)
                            out.append(f"STATS {uid} (stats as before) traits now: {lines['tr:' + uid]}")
                        else:
                            out.append("STATS " + lines[k])
                elif k.startswith(INTERNAL):
                    continue
                elif k == "carriers":
                    if self.last.get("k:carriers") != lines["k:carriers"]:
                        out.append(self._carriers_delta(lines))
                elif k == "hand":
                    if self.last.get("k:hand") != lines["k:hand"]:
                        out.append(self._hand_line(False))
                elif k == "husks":
                    # round 13: every husk used up and the line unchanged: not repeated; round 14: only the husks
                    # whose facts changed (a distance or a point alone is no change)
                    hd = self._husks_delta(lines)
                    if hd:
                        out.append(hd)
                elif k == "roster":
                    rd = self._roster_delta(lines)
                    if rd:
                        out.append(rd)
                elif k == "exposure":
                    # round 17: only the units whose exposure changed
                    xk = [x for x in lines if x.startswith("xp:")]
                    chk = [x for x in xk if self._xp_changed(self.last.get(x), lines[x])]
                    gone_x = [x[3:] for x in self.last if x.startswith("xp:") and x not in lines]
                    held_x = []
                    if active and not asked:
                        # efficiency pass (v43 player2: EXPOSURE 21% of the replies, a third of it the other units'
                        # lines at the active unit's menus): at its own menu only the active unit's changed line; the
                        # others that changed are named, and shown whole at the next reply that is not this menu
                        # B2 (Griza n5p_s3: carrier M6 at kill 99% held on its last menu): a carrier's or the
                        # Seeker's line at the view's stop bar (AB.EXPOSURE_STOP_KILL) is never held
                        urgent = {
                            f"xp:{u.get('id')}"
                            for u in v.get("units") or []
                            if isinstance(u, dict) and (u.get("carrier") or u.get("seeker"))
                        }
                        urgent = {x for x in chk if x in urgent and _max_kill(lines[x]) >= EXPOSURE_STOP_KILL}
                        held_x = [x for x in chk if x != f"xp:{active}" and x not in urgent]
                        chk = [x for x in chk if x == f"xp:{active}" or x in urgent]
                        hold.update(held_x)
                    ch = [lines[x] for x in chk]
                    self._nr_mark(ch)
                    if ch or gone_x or held_x:
                        out.append(
                            "EXPOSURE (your units"
                            + (", changed" if len(ch) < len(xk) else "")
                            + str(lines.get("k:behind") or "")
                            + "): "
                            + " | ".join(
                                ch
                                + ([f"no enemy reach now: {', '.join(gone_x)}"] if gone_x else [])
                                + (
                                    [
                                        f"changed too: {', '.join(x[3:] for x in held_x)} (shown after this menu; "
                                        "'state brief' now)"
                                    ]
                                    if held_x
                                    else []
                                )
                            )
                        )
                elif k == "deck_end":
                    dd = self._deck_end_delta(lines[k])
                    if dd:
                        out.append(dd)
                elif k == "head":
                    if self.last.get(k) != lines[k]:
                        out.append(head_delta(str(self.last.get(k) or ""), lines[k]))
                elif k in ("warn", "race", "active") or self.last.get(k) != lines[k]:
                    out.append(lines[k])
            if defer:
                if deferred:
                    out.append(
                        f"DEFERRED (changed; at your next non-reaction prompt, 'state brief' now): {', '.join(deferred)}"
                    )
                hold.update(k for k in set(lines) | set(self.last) if deferrable(k, lines))
            if hold:
                # the diff base of a held block stays what the seat last saw
                keep = {k: x for k, x in lines.items() if k not in hold}
                # (in the last view's order: a set's order changes with the hash seed)
                keep.update({k: x for k, x in self.last.items() if k in hold})
                lines = keep
        self.last = lines
        en = ((v.get("me") or {}).get("exposure_note") if isinstance(v, dict) else None) or None
        if isinstance(en, str):
            # S270: the Lua side's note (enemies counted on several EXPOSURE lines), once, right after that line
            ix = next((i for i, x in enumerate(out) if isinstance(x, str) and x.startswith("EXPOSURE (")), None)
            if ix is not None:
                out.insert(ix + 1, en)
        if self.score and d.get("status") == "decision":
            # round 14 (brief item 4): the 40 rule once a game per side, where a total first shows 40 or more
            for side, total in (("you", self.score[0]), ("the enemy", self.score[1])):
                if isinstance(total, int | float) and total >= self.score[2] and side not in self.forty_noted:
                    self.forty_noted.add(side)
                    out.append(
                        f"40+: {side} {_num(total)}/{_num(self.score[2])}: the round still has to end (both totals "
                        "decide at the end of the End Phase: 40 or more and ahead); a carrier's defeat takes 10 off "
                        "its owner before then"
                    )
        if self.order_notes:
            # round 15 (review12c C14(8)): the same note twice is one entry with its count
            cnt: dict = {}
            for nt in self.order_notes:
                cnt[nt] = cnt.get(nt, 0) + 1
            notes = [nt + (f" (x{n})" if n > 1 else "") for nt, n in cnt.items()]
            # fault triage 6: what the bridge did by its own default (no order of the seat's) is labelled so
            dflt = [nt for nt in notes if nt.startswith(DEFAULT_NOTE_STARTS)]
            mine = [nt for nt in notes if not nt.startswith(DEFAULT_NOTE_STARTS)]
            if mine:
                out.append("STANDING ORDERS DID: " + "; ".join(mine[-8:]))
            if dflt:
                out.append("BY DEFAULT (no order of yours; the bridge's built-in behaviour): " + "; ".join(dflt[-8:]))
            self.order_notes = []
        ql = self._quiet_line()
        if ql:
            out.append(ql)
        if self.events:
            if rt and isinstance(prev_round, int) and isinstance(v.get("round"), int):
                # fault triage 14 (s4 L104: R5's last enemy activation read as R6's, under the R6 banner): the lines
                # are everything since the seat's last reply, which was in R<prev>; the game side marks no round in
                # them, so the span is said, and where it ends
                rnd = v["round"]
                out.append(
                    f"EVENTS (since your last reply, in R{prev_round}: in order through the end of R{prev_round}"
                    + (f" to R{rnd - 1}" if rnd - prev_round > 1 else "")
                    + f" into R{rnd}):"
                )
                out += ["  " + you_words(str(e), self.seat) for e in self._event_lines(d)]
                out.append(f"  -- now R{rnd} --")
            else:
                out.append("EVENTS:")
                out += ["  " + you_words(str(e), self.seat) for e in self._event_lines(d)]
            if getattr(self, "_ev_tap", None) is not None:
                self._ev_tap += list(self.events)  # S292 (D2): a folded wait's events, for the AFTER line
            self.events = []
        pl = self._play_line(d, v, lines)
        if pl:
            out.append(pl)
        out.append(self._decision_text(d, full))
        self._strat_tail = ""
        # the strategy layer's round card (switch on) and the hints (docs/dev/agent_hints.md): after the reply's facts
        hl = self._hint_lines(d, v)
        sl = (
            self._sheet_lines(d, v)
            + (self._strategy_lines(d, v) if self.strategy else [])
            + self._orientation_lines(d, v)
            + self._lookup_start_lines(d, v)
            + self._plan_lines(d, v)
            + self._notes_lines(d, v)
            + hl
        )
        if sl:
            out += sl
            self._strat_tail = "".join("\n" + x for x in sl)
        if d.get("status") == "decision":
            self.shown = (d.get("id"), d.get("type"))  # round 13: the decision this seat was last shown
        return "\n".join(out)

    def _trigger_failed(self, name: str) -> None:
        """A trigger that raised: counted per trigger (Core.summary's `trigger_failures`, the session record), never
        shown in the agent's replies."""
        self.trigger_failures[name] = self.trigger_failures.get(name, 0) + 1

    def _before_notes(self, text: str, add: str) -> str:
        """`text` + `add`, but with the strategy lines the last _render ended with kept last (after the facts)."""
        notes = self._strat_tail
        if notes and text.endswith(notes):
            return text[: -len(notes)] + add + notes
        return text + add

    @staticmethod
    def _strategy_slot(v: dict):
        """The round card's slot for this view: round 1 has two (the game's first prompt, setup or deploy, and the
        seat's first decision of round 1's activation phase); every later round one, at its first decision."""
        rnd = v.get("round")
        if rnd == 1:
            # before the activation phase (setup, deploy) one slot; the activation phase and after it the other
            return (1, "setup" if v.get("phase") in ("setup", "deploy") else "action")
        return rnd

    def _strategy_lines(self, d: dict, v: dict) -> list[str]:
        """The strategy layer's round card: the seat's Seeker's card in the first decision reply of each card slot
        (_strategy_slot). The Seeker is this seat's own (the view's `me`, Core.my_seeker), never the other seat's.
        (The situational lines are hints: _hint_lines.)"""
        if d.get("status") != "decision" or not isinstance(v, dict) or v.get("phase") == "game_over":
            return []
        st = strategy_of(self.my_seeker)
        if not st or not isinstance(v.get("round"), int):
            return []
        slot = self._strategy_slot(v)
        if st.get("card") and self.strat_round != slot:
            self.strat_round = slot
            return [STRATEGY_CARD + str(st["card"])]
        return []

    def _hints_active(self) -> list[str]:
        """The hint names that run for this seat now (HINTS order): the GENERAL group always, the PER-SEEKER group
        only with the strategy switch on and when the seat's Seeker's STRATEGY entry lists the hint; minus the
        run-time switch AGENT_BRIDGE_HINTS_OFF (names, or the words "general" / "seeker")."""
        off = hints_off()
        st = strategy_of(self.my_seeker) if self.strategy else None
        listed = set((st or {}).get("when") or []) | set((st or {}).get("plays") or [])
        out = []
        for name, h in ALL_HINTS.items():
            if name in off or h.group in off:
                continue
            if h.group == "seeker" and name not in listed:
                continue
            if name in LOOKUP_HINTS and not self.lookups:
                continue  # the pointer is part of the lookups: never run while they are off
            out.append(name)
        return out

    def _orientation_lines(self, d: dict, v: dict) -> list[str]:
        """The orientation hints (ORIENTATION_HINT_ROWS): each once in round 1 and once in round 2, at the first
        decision reply of that round where it can be judged. The mark (hint_round_counts[(name, round)]) is set when it
        is judged, shown or not; it rides with the hints' state, so a reconnect or a re-paired connector of the same
        game does not repeat it, and a new game (Core._new_game) starts it again. Runs after _hint_lines (the reply's
        record of the hints shown, _hint_last, gets its name)."""
        if d.get("status") != "decision" or not isinstance(v, dict) or v.get("phase") == "game_over":
            return []
        rnd = v.get("round")
        if rnd not in ORIENTATION_ROUNDS:
            return []
        if str(d.get("type")) in DEFER_AT and self._out_of_turn(d):
            return []  # fix round (review nit): never first at a reaction prompt in the enemy's activation
        off = hints_off()
        out = []
        for name, h in ORIENTATION_HINT_ROWS.items():
            if name in off or h.group in off or (name, rnd) in self.hint_round_counts:
                continue
            if self._hint_failed.get(name) == rnd:
                continue
            try:
                fire = getattr(self, "_orient_" + name)(d, v)
            except Exception:  # a hint never breaks a reply: counted, shown nowhere, not run again this round
                self._trigger_failed(name)
                self._hint_failed[name] = rnd
                continue
            if fire is None:
                continue  # not judged yet: the next reply of the round tries again
            self.hint_round_counts[(name, rnd)] = 1 if fire else 0
            if fire:
                out.append(MELEE_VS_RANGED if name == "melee_vs_ranged" else "")
                self.hint_counts[name] = self.hint_counts.get(name, 0) + 1
                self._hint_last = [*self._hint_last, name]
                self._hint_shown_since.append(name)
        return [x for x in out if x]

    def _enemy_deck_list(self, v: dict) -> dict | None:
        """The enemy's printed deck list {card: copies} with no query of its own: a `deck enemy` answer another reader
        already holds (Core._enemy_piles / _no_roll_deck), else, when the view's standard-list fact (kept in std_list:
        the Lua side sends it only for a standard deck) says it plays a standard deck, that Seeker's printed list (its
        face-up Legacy or its Seeker's row names it); None when it cannot be known (an imported deck's list is
        hidden)."""
        for cache in (self._low_deck, getattr(self, "_quiet_deck", None)):
            got = answer_deck(cache[1]) if isinstance(cache, tuple) and len(cache) > 1 else None
            if got:
                return got
        if not self.std_list:
            return None
        op = v.get("opp") or {}
        names = [(op.get("legacy") or {}).get("card") if isinstance(op.get("legacy"), dict) else None]
        names += [u.get("card") for u in self._enemy_units(v) if u.get("seeker")]
        for n in names:
            lst = standard_deck(seeker_key(n))
            if lst:
                return lst
        return None

    def _note_own_deck(self, cards: list) -> None:
        """The seat's own deck as far as it is seen, when the seat reads its own `deck` answer (Core.deck: the cards
        still in its deck), with the hand and its own non-Seeker units of the last view read: its ranged share
        (ranged_share, from the card data: an imported deck is read the same way) kept for the game once
        OWN_DECK_SEEN_MIN cards are seen (fix round, review S3: the Seeker's printed list is not the seat's deck when
        it imported one; the view says nothing of the seat's own list)."""
        seen: dict = {}

        def add(name, n=1) -> None:
            if name and _number(n):
                seen[str(name)] = seen.get(str(name), 0) + int(n)

        for c in cards:
            if isinstance(c, dict):
                add(c.get("card") or c.get("name"), c.get("n") if c.get("n") is not None else 1)
        self._own_deck_seen = dict(seen)
        v = self.view_now if isinstance(self.view_now, dict) else {}
        for name, n in self._own_cards_in_view(v).items():
            add(name, n)
        if sum(seen.values()) >= OWN_DECK_SEEN_MIN:
            share = ranged_share(seen)
            if share is not None:
                self._own_share = share

    def _own_cards_in_view(self, v: dict) -> dict:
        """The seat's own cards a view shows: its hand and its own non-Seeker units on the table {card: copies}."""
        seen: dict = {}
        for h in ((v or {}).get("me") or {}).get("hand") or []:
            name = h.get("card") if isinstance(h, dict) else h
            if name:
                seen[str(name)] = seen.get(str(name), 0) + 1
        for u in self._own_units(v or {}):
            if not u.get("seeker") and self._owned(u) and u.get("card"):
                seen[str(u["card"])] = seen.get(str(u["card"]), 0) + 1
        return seen

    def _own_share_now(self, v: dict) -> float | None:
        """The seat's own ranged share (follow-up to review S3), in this order: (1) from its own cards once
        OWN_DECK_SEEN_MIN are seen (its `deck` answer with its hand and units: Core._note_own_deck); (2) else from its
        Seeker's printed standard list, when every own card seen now (hand, own units, a smaller `deck` answer), at
        least OWN_DECK_FIT_MIN of them, fits that list (the name in it, its copies not exceeded) and no card seen
        earlier this game failed it; (3) else None (a foreign card or an exceeded count marks the deck not standard for
        the game: an imported deck that passed round 1 is caught at round 2 once one shows)."""
        if self._own_share is not None:
            return self._own_share
        if self._own_foreign:
            return None
        me = v.get("me") or {}
        lst = standard_deck(me.get("seeker_key") or seeker_key(me.get("seeker")) or self.my_seeker)
        if not lst:
            return None
        # each set of cards seen at one moment apart (the deck answer was read earlier: a card drawn since is in both)
        sets = [s for s in (dict(self._own_deck_seen or {}), self._own_cards_in_view(v)) if s]
        if any(lst.get(name, 0) < n for s in sets for name, n in s.items()):
            self._own_foreign = True
            return None
        if max((sum(s.values()) for s in sets), default=0) < OWN_DECK_FIT_MIN:
            return None
        return ranged_share(lst)

    def _orient_melee_vs_ranged(self, d: dict, v: dict) -> bool | None:
        """The seat's deck has almost no ranged units and the enemy's mostly shoots (RANGED_SHARE_*): the shares from
        the card data (ranged_share) over the seat's own deck as its `deck` answer showed it (_note_own_deck) and the
        enemy's printed list (_enemy_deck_list). None when either is not known now (the seat never read its deck)."""
        mine = self._own_share_now(v)
        if mine is None:
            return None
        if mine >= RANGED_SHARE_MINE_BELOW:
            return False
        theirs = ranged_share(self._enemy_deck_list(v))
        if theirs is None:
            return None
        return theirs >= RANGED_SHARE_THEIRS_FROM

    def _lookup_start_lines(self, d: dict, v: dict) -> list[str]:
        """The lookups' start line (switch on): ONE line, once a game at the first decision reply, naming `threats
        deck` and `threats <your unit>`, then combos.start_line's sentence when the seat's Seeker has a sheet."""
        if not self.lookups or self.lookups_started or d.get("status") != "decision":
            return []
        if not isinstance(v, dict) or v.get("phase") == "game_over":
            return []
        self.lookups_started = True
        line = THREATS_START
        mod = _combos_module()
        if mod is not None and self.my_seeker:
            try:
                extra = mod.start_line(self.my_seeker)
            except Exception:  # the sheet's module never breaks a reply: counted, shown nowhere
                self._trigger_failed("combos")
                extra = None
            if extra:
                line += " " + str(extra).strip()
        return [line]

    def _sheet_lines(self, d: dict, v: dict) -> list[str]:
        """(2026-12-24) the Seeker's sheet (combos.py) in the seat's first decision reply of a game, for every agent
        seat whatever its switches (the game plan, the lessons, the lookups): SHEET_HEAD, then the sheet; once a game
        (carried with a re-paired connector of the same game: PLAN_STATE). Nothing for a Seeker with no sheet."""
        if self.sheet_said or d.get("status") != "decision" or not isinstance(v, dict) or v.get("phase") == "game_over":
            return []
        if not getattr(self, "sheet_on", True):
            return []  # S322: a seat whose lookups switch is off (--lookups-seat) gets no sheet
        if not self.my_seeker:
            return []
        self.sheet_said = True
        mod = _combos_module()
        try:
            text = mod.sheet(self.my_seeker) if mod is not None else None
        except Exception:  # the sheet never breaks a reply: counted, shown nowhere
            self._trigger_failed("combos")
            return []
        return [SHEET_HEAD, *str(text).split("\n")] if text else []

    def _plan_lines(self, d: dict, v: dict) -> list[str]:
        """The game plan's and the lessons' lines (docs/dev/agent_game_plan.md; [] while both switches are off):
        - the setup plan's start line once a game at the seat's first decision while the game is in setup (its own
          starting list read then), or the table's planning step's line each time it is shown;
        - the game plan's start line at the seat's first decision of R1 deploy (deploy_order / deploy_select);
        - from R2 (S296), the plan shown again (game_plan.PlanBook.reshow) at a seat's decision that is not a reaction
          inside the enemy's activation (DEFER_AT), only on a big change (S318: no timer); never a stop;
        - a Core made later in the game: one line while no game plan is written, no stop;
        - the lessons' start line once, and their end line once in the game-over reply."""
        self._reshown_now = False
        if not (self.plan_switch or self.lessons_switch):
            return []
        gp = _game_plan_module()
        if gp is None:
            return []
        if d.get("status") == "over":
            if self.lessons_switch and not self.lessons_said:
                self.lessons_said = True
                return [gp.LESSONS_END_LINE]
            return []
        if d.get("status") != "decision" or not isinstance(v, dict) or v.get("phase") == "game_over":
            return []
        rnd = v.get("round")
        book = self._book()
        parts = self.plan_parts
        if book is not None and prompt_key(d) == gp.STEP_TYPE:
            # (2026-12-23) the table's planning step: its line each time it is shown (the setup plan's start line's
            # place); the step is the setup plan's one stop
            book.stops_said.add("setup")
            out = [gp.SETUP_STEP_DONE_LINE if book.complete() else gp.setup_step_line(self.lessons_switch)]
            if not self.plan_started:
                self.plan_started = True
                self.plan_start_round = rnd
                self._capture_own_list(v)
                self._plan_start_row(rnd)
            return out
        out: list = []
        if not self.plan_started:
            self.plan_started = True
            self.plan_start_round = rnd
            self._capture_own_list(v)
            if book is not None:
                self._plan_start_row(rnd)
                if self._in_setup(v) and self._past_first_decision(d, v):
                    # fix round (review lifecycle #6): a Core first made after the seat's first decision of R1 setup
                    # or deploy (a connector started again, nothing carried) cannot know a plan was not written: the
                    # start lines as due, no first-act stop
                    book.stops_said |= {"setup", "game"}
                if rnd == 1 and v.get("phase") == "setup":
                    if "setup" in parts and not book.written("setup"):
                        out.append(gp.SETUP_START_LINE)
                    else:
                        book.stops_said.add("setup")
                elif self._in_setup(v):
                    book.stops_said.add("setup")  # first seen at deploy: the setup is over, the game plan comes
                else:
                    # a Core made later in the game (a connector restart): no stop; one line while nothing is written
                    self.plan_late = True
                    self.plan_stop_said = True
                    book.stops_said |= {"setup", "game"}
                    if "game" in parts and not book.written("game"):
                        out.append(gp.GAME_LATE_LINE)
            # S298: the old pointer to the shared lessons file (START_LESSONS) is gone; the notes are shown by
            # _notes_lines
        if book is None:
            return out
        if (
            "game" in parts
            and not self.plan_game_said
            and not self.plan_late
            and rnd == 1
            and str(d.get("type")) in gp.GAME_DECISIONS
        ):
            self.plan_game_said = True
            if not book.written("game"):
                out.append(gp.GAME_START_LINE)
        if "setup" in parts and str(d.get("type")) == "setup_bid" and "bid" not in book.stops_said:
            # S313 (why6): once a game, a neutral line at the setup bid: the bid is decided now, from the hand
            book.stops_said.add("bid")
            out.append(gp.BID_STEP_LINE)
        if "check" in parts and not (str(d.get("type")) in DEFER_AT and self._out_of_turn(d)):
            # S296: no round check waits for an answer; the plan is shown again (one short block) only on a big
            # change (game_plan.PlanBook.reshow; S318: the two-round timer is off)
            try:
                text = book.reshow(gp.snapshot(v), rnd, self._plan_where()["decision"])
                if text:
                    self._reshown_now = True
                    out += text.split("\n")
            except Exception:  # the plan never breaks a reply: counted, shown nowhere
                self._trigger_failed("game_plan")
            self._plan_flush()
        return out

    # ------------------------------------------------------------------------------------- S298: the mined notes
    AT_OF_TYPE = {"setup_bid": "bid", "relic_claim": "claim"}

    def _notes_lines(self, d: dict, v: dict) -> list[str]:
        """S298 (docs: notes_view.py): never a stop, never raises into a reply.
        - the enemy threat list once, at the seat's first R1 deploy decision (the game plan's moment; a Core made later:
          its first decision past setup), for a seat with the game plan or the lessons, when the enemy list is known;
        - with the lessons and a notes file: the plan-time pick at the seat's first decision (both Seekers known);
          later, at a decision that is not a reaction inside the enemy's activation, a `when` note that became true
          (one line) and a shown `when` note that stopped holding (one line; with the plan's check part it waits for
          the next GAME PLAN CHECK); the one note keyed to this decision (the setup bid, a relic claim, an R1 deploy
          decision), once a game per note."""
        if not (self.plan_switch or self.lessons_switch):
            return []
        if d.get("status") != "decision" or not isinstance(v, dict) or v.get("phase") == "game_over":
            return []
        nv = _notes_module()
        if nv is None:
            return []
        try:
            return self._notes_lines_now(nv, d, v)
        except Exception:  # the notes never break a reply: counted, shown nowhere
            self._trigger_failed("notes")
            return []

    def _notes_effects(self, nv) -> list:
        """Both decks' effect tags (notes_view.effects_for over the lists read), kept once the enemy's list is read."""
        st = self.notes_state
        if st.get("effects") is not None:
            return st["effects"]
        L = self._plan_lists()
        eff = nv.effects_for(
            L["own"], L["enemy"], (L["own_seeker"], L["own_legacy"]), (L["enemy_seeker"], L["enemy_legacy"])
        )
        if self._plan_lists_cache is not None:
            st["effects"] = eff
        return eff

    def _notes_lines_now(self, nv, d: dict, v: dict) -> list[str]:
        st = self.notes_state
        gp = _game_plan_module()
        rnd = v.get("round")
        ty = str(d.get("type") or "")
        deploy_r1 = rnd == 1 and gp is not None and ty in gp.GAME_DECISIONS
        threats = not st["threats"] and (deploy_r1 or not self._in_setup(v))
        out = self._notes_lessons_lines(nv, d, v, ty, deploy_r1)
        if threats:
            # S306: built after the notes of this decision, so it leaves out what any note shown so far names (the
            # plan-time pick and the decision notes); still said first
            st["threats"] = True
            L = self._plan_lists()
            text = nv.threat_list(L["enemy"], L["enemy_seeker"], L["enemy_legacy"], shown=self._notes_shown_so_far(nv))
            if text:
                out = text.split("\n") + out
            self.trail("notes", {"event": "threats", **self._plan_where(), "shown": bool(text)}, "")
        return out

    def _notes_shown_so_far(self, nv) -> list:
        """S306: the notes this seat was shown (the plan-time pick, `when` notes, the decision notes), from the store."""
        st = self.notes_state
        ids = [*st["shown"], *[i for i in st["at"] if i not in st["shown"]]]
        ids += [i for i in st.get("timed") or {} if i not in ids]  # S318: the timed notes
        if not ids:
            return []
        snap = nv.snapshot()
        notes = {n.get("id"): n for n in ((snap or {}).get("store") or {}).get("notes") or []}
        return [notes[i] for i in ids if i in notes]

    @staticmethod
    def _claim_offer(d: dict) -> list:
        """S306: the relics a relic_claim decision offers (its options' `card`), for notes_view.pick's `offered`."""
        out: list = []
        for o in d.get("options") or []:
            c = o.get("card") if isinstance(o, dict) else None
            if isinstance(c, str) and c and c not in out:
                out.append(c)
        return out

    def _notes_lessons_lines(self, nv, d: dict, v: dict, ty: str, deploy_r1: bool) -> list[str]:
        st = self.notes_state
        out: list = []
        if not self.lessons_switch:
            return out
        snap = nv.snapshot()
        if not snap or not snap["store"].get("notes"):
            return out
        own, enemy = self._my_key(), self._enemy_key()
        if not own or not enemy:
            return out
        # S322 (merge8.md B1): the decision (prompt_card) and the enemy's piles (enemy_left, enemy_discard) too
        live = nv.live_tags(v, d, self._notes_piles(v))
        eff = self._notes_effects(nv)
        notes = {n.get("id"): n for n in snap["store"]["notes"]}
        where = self._plan_where()
        if not st["block"]:
            st["block"] = True
            r = nv.pick(snap, own, enemy, eff, live)
            st["shown"] += [n["id"] for n in r["picked"] if n["id"] not in st["shown"]]
            st["when_live"] = [n["id"] for n in r["picked"] if nv.cond_key(n)]
            st["live"] = sorted(live)
            out += nv.block_lines(r["picked"])
            self.trail(
                "notes",
                {
                    "event": "shown",
                    **where,
                    "ids": [n["id"] for n in r["picked"]],
                    "file": snap.get("sha"),
                    "effects": eff,
                    "live": sorted(live),
                    "more": r["more"],
                },
                "",
            )
        elif not (ty in DEFER_AT and self._out_of_turn(d)):
            before = set(st["live"] or [])
            for i in list(st["when_live"]):
                if not nv.cond_true(notes.get(i) or {}, live):
                    st["when_live"].remove(i)
                    st["withdrawn"].append(i)
            r = nv.pick(snap, own, enemy, eff, live)
            for n in r["picked"]:
                # S318: a plan-time note's cond tags (the older string `when` is one); a timed note is not here
                w = nv.cond_key(n)
                if w and not nv.cond_true(n, before) and n["id"] not in st["when_live"]:
                    st["when_live"].append(n["id"])
                    if n["id"] not in st["shown"]:
                        st["shown"].append(n["id"])
                    st["withdrawn"] = [x for x in st["withdrawn"] if x != n["id"]]
                    out.append(nv.now_true_line(n))
                    self.trail("notes", {"event": "now_true", **where, "id": n["id"], "when": w}, "")
            st["live"] = sorted(live)
            waits = self._book() is not None and "check" in self.plan_parts
            if st["withdrawn"] and (self._reshown_now or not waits):
                for i in st["withdrawn"]:
                    if i in notes:
                        out.append(nv.withdrawn_line(notes[i]))
                        self.trail("notes", {"event": "withdrawn", **where, "id": i}, "")
                st["withdrawn"] = []
        n_before = len(out)  # S318: the `at` note said here counts against the timed notes' room
        at = self.AT_OF_TYPE.get(ty) or ("deploy" if deploy_r1 else None)
        if at:
            skip = list(st["at"])
            offered = self._claim_offer(d) if at == "claim" else None
            for _try in range(5):
                r = nv.pick(snap, own, enemy, eff, live, at=at, skip=skip, limit=1, offered=offered)
                if not r["picked"]:
                    break
                n = r["picked"][0]
                if at == "claim" and not self._claim_note_offered(n, d):
                    # S303 (M11): a claim note about a relic shows only when an option of this claim offers it
                    skip.append(n["id"])
                    continue
                st["at"].append(n["id"])
                out.append(nv.at_line(n))
                self.trail("notes", {"event": "at", **where, "id": n["id"], "at": at}, "")
                break
        out += self._notes_timed_lines(nv, snap, d, v, ty, own, enemy, eff, live, where, len(out) - n_before)
        return out

    def _notes_timed_lines(self, nv, snap, d, v, ty, own, enemy, eff, live, where, said_here) -> list[str]:
        """S318 (fix round 7, why7: every note was shown at R1 decision 1): the notes timed to this decision's kind
        (notes_view.decision_kind; `when` decision, rounds and cond tags): at most notes_view.PER_DECISION a decision
        (an `at` note said here counts), PER_ROUND a round, each note at most PER_GAME times a game and once a round.
        A fact, never a stop. Trail: a `timed` notes row per note (its `favours`, for the uptake measure)."""
        kind = nv.decision_kind(ty) if hasattr(nv, "decision_kind") else None
        if not kind:
            return []
        st = self.notes_state
        rnd = v.get("round")
        times = st.setdefault("timed", {})  # id -> [the rounds it was shown in]
        per_round = st.setdefault("timed_rounds", {})  # round -> timed notes shown in it
        room = min(nv.PER_DECISION - said_here, nv.PER_ROUND - per_round.get(str(rnd), 0))
        if room <= 0:
            return []
        skip = [i for i, rs in times.items() if len(rs) >= nv.PER_GAME or rnd in rs]
        offered = self._claim_offer(d) if kind == "relic_claim" else None
        out: list = []
        for _try in range(5):
            r = nv.pick(snap, own, enemy, eff, live, skip=skip, limit=room, offered=offered, decision=kind, rnd=rnd)
            fresh = [n for n in r["picked"] if n["id"] not in skip]
            if not fresh:
                break
            for n in fresh:
                skip.append(n["id"])
                if kind == "relic_claim" and not self._claim_note_offered(n, d):
                    continue  # S303 (M11): a claim note about a relic shows only when this claim offers it
                if room <= 0:
                    break
                room -= 1
                times.setdefault(n["id"], []).append(rnd)
                per_round[str(rnd)] = per_round.get(str(rnd), 0) + 1
                out.append(nv.timed_line(n, kind))
                row = {"event": "timed", **where, "id": n["id"], "kind": kind, "type": ty}
                if n.get("favours"):
                    row["favours"] = n["favours"]
                self.trail("notes", row, "")
            if room <= 0:
                break
        return out

    @staticmethod
    def _claim_note_offered(n: dict, d: dict) -> bool:
        """S303 (M11): does relic_claim decision d offer a relic the note names (its option labels and cards)? A note
        that names no relic is about the claim itself: True."""
        gp = _game_plan_module()
        if gp is None:
            return True
        db = gp.db()
        relics = [
            x for x in gp.card_names_in(str(n.get("text") or "")) if (db.get(x) or {}).get("card_type") == "relic"
        ]
        if not relics:
            return True
        offered = " ".join(
            f"{o.get('label') or ''} {o.get('card') or ''} {o.get('relic') or ''}"
            for o in d.get("options") or []
            if isinstance(o, dict)
        )
        found = set(gp.card_names_in(offered))
        return any(x in found for x in relics)

    def _notes_summary(self) -> dict:
        """summary.notes (S298): the notes file read (its hash), the notes shown, the decision notes, the threat list."""
        nv = _notes_module()
        snap = nv.snapshot() if nv is not None else None
        st = self.notes_state
        return {
            "file": (snap or {}).get("sha"),
            "notes_in_file": (snap or {}).get("n", 0),
            "shown": list(st["shown"]),
            "at": list(st["at"]),
            "timed": {k: list(v) for k, v in (st.get("timed") or {}).items()},  # S318: id -> rounds shown
            "threats_said": st["threats"],
        }

    def _plan_start_row(self, rnd) -> None:
        """The trail's plan `start` row: the parts on (AGENT_BRIDGE_PLAN_PARTS) and the round, once a game."""
        self.trail("plan", {"event": "start", "round": rnd, "decision": None, "parts": sorted(self.plan_parts)}, "")

    @staticmethod
    def _past_first_decision(d: dict, v: dict) -> bool:
        """Is decision d (R1 setup or deploy) later than the seat's first decision of the game? Every seat's first is
        the table's planning step or its first terrain placement (piece 1 for the seat that won the terrain roll,
        piece 2 for the other); any later prompt, and every deploy prompt, is past it."""
        if v.get("phase") != "setup":
            return True
        k = str(prompt_key(d) or d.get("type") or "")
        if k == "agent_plan":
            return False
        m = re.match(r"^turn:placement:terrain_(\d+)$", k)
        return not (m and int(m.group(1)) <= 2)

    @staticmethod
    def _in_setup(v: dict) -> bool:
        """Round 1 is still in setup (nothing played yet): the start block, the first act's stop, the own list."""
        return v.get("round") == 1 and v.get("phase") in ("setup", "deploy")

    def _capture_own_list(self, v: dict) -> None:
        """The seat's own starting list {card: copies}: its `deck` answer (the game side's, for this seat only) plus
        its hand, read at its first decision while round 1 is still in setup (nothing has been played yet), with
        either switch on (the lessons' card check reads it too). A Core made later in a game reads nothing here (the
        material then shows the standard list of its Seeker)."""
        if not self._in_setup(v):
            return
        try:
            q = self.adapter.query("deck")
        except Exception:  # the plan never breaks a reply: counted, shown nowhere
            self._trigger_failed("game_plan")
            return
        cards = q.get("cards") if isinstance(q, dict) else None
        if not isinstance(cards, list) or not cards:
            return
        own: dict = {}
        for c in cards:
            if isinstance(c, dict) and c.get("card") and _number(c.get("n")):
                own[str(c["card"])] = own.get(str(c["card"]), 0) + int(c["n"])
        for h in (v.get("me") or {}).get("hand") or []:
            name = h.get("card") if isinstance(h, dict) else h
            if name:
                own[str(name)] = own.get(str(name), 0) + 1
        self.plan_own = own
        # the whole starting list only while no card has left the deck and hand: the setup stage (placement, the
        # mulligans, the bid), or deploy before this seat has deployed a unit (a deployed unit left the hand)
        deployed = [u for u in self._own_units(v) if not u.get("seeker") and self._owned(u)]
        self.plan_own_full = v.get("phase") == "setup" or (v.get("phase") == "deploy" and not deployed)

    def _plan_where(self) -> dict:
        """The round and the decision number (as the seat reads it, `DECISION #N`) a plan event belongs to."""
        v = self.view_now if isinstance(self.view_now, dict) else {}
        sn = self.shown_no
        return {"round": v.get("round", self.round_now), "decision": sn[1] if sn is not None else None}

    def _plan_lists(self) -> dict:
        """The two deck lists and the four Seeker and Legacy cards the material and the refusals read: the seat's own
        starting list (Core._capture_own_list; else its Seeker's standard list, Seeker and Legacy left out); the
        enemy's STARTING list, the printed copies `n` of the game side's `deck enemy` answer and nothing else of it
        (never `left`, its piles, its hand or its deck order); None for an imported deck, whose list is not known. Read
        once a game when the answer holds a list."""
        if self._plan_lists_cache is not None:
            return self._plan_lists_cache
        gp = _game_plan_module()
        db = gp.db() if gp is not None else {}
        v = self.view_now if isinstance(self.view_now, dict) else {}
        me, op = v.get("me") or {}, v.get("opp") or {}
        mk = self.my_seeker or me.get("seeker_key") or seeker_key(me.get("seeker"))
        own_seeker = me.get("seeker") or next(
            (c for c, k in SEEKER_CARDS.items() if k == mk and c not in SEEKER_LEGACIES), None
        )
        own_legacy = (me.get("legacy") or {}).get("card") if isinstance(me.get("legacy"), dict) else None
        own, note = self.plan_own, "your starting list"
        if not own and mk:
            std = standard_deck(mk) or {}
            own = {k: n for k, n in std.items() if (db.get(k) or {}).get("card_type") not in ("seeker", "legacy")}
            note = f"the standard {mk} list: your own starting list was not read"
        try:
            q = self.adapter.query("deck", name="enemy")
        except Exception:  # the plan never breaks a reply: counted
            self._trigger_failed("game_plan")
            q = {}
        enemy = answer_deck(q)
        why = None
        if enemy is None:
            why = str(q.get("why") or "an imported deck's list is hidden") if isinstance(q, dict) else None
        out = {
            "own": own or None,
            "own_note": note,
            "own_seeker": own_seeker,
            "own_legacy": own_legacy,
            "enemy": enemy,
            "enemy_why": why,
            "enemy_seeker": q.get("seeker") if isinstance(q, dict) else None,
            "enemy_legacy": (op.get("legacy") or {}).get("card") if isinstance(op.get("legacy"), dict) else None,
        }
        if v and out["own"] and (enemy is not None or (isinstance(q, dict) and q.get("piles"))):
            # a list, or an answer saying there is none: it does not change. Kept only once the seat's view and its
            # own list are known (two seats: a call before the seat's first decision caches nothing)
            self._plan_lists_cache = out
        return out

    def _plan_allowed(self) -> set | None:
        """The cards a plan part or a lesson may name (both lists, both Seekers and Legacies; relics and terrain are
        added by game_plan.foreign_cards); None when a list is not known (nothing is refused then)."""
        gp = _game_plan_module()
        L = self._plan_lists()
        extra = (L["own_seeker"], L["own_legacy"], L["enemy_seeker"], L["enemy_legacy"])
        return gp.allowed_cards(L["own"], L["enemy"], extra) if gp is not None else None

    def _enemy_key(self) -> str | None:
        """The enemy's Seeker key: its Legacy card in the view, else its Seeker card from the lists read, else the
        Seeker the host started the game with."""
        v = self.view_now if isinstance(self.view_now, dict) else {}
        leg = (v.get("opp") or {}).get("legacy")
        k = seeker_key(leg.get("card")) if isinstance(leg, dict) else None
        if not k and self._plan_lists_cache:
            k = seeker_key(self._plan_lists_cache.get("enemy_seeker"))
        if not k and self.host_seekers:
            k = self.host_seekers[1]
        return k

    def _my_key(self) -> str | None:
        """The seat's Seeker key: as the view named it, else as the host started the game."""
        return self.my_seeker or (self.host_seekers[0] if self.host_seekers else None)

    def _hint_lines(self, d: dict, v: dict) -> list[str]:
        """The hints for this reply (docs/dev/agent_hints.md). Each hint function returns the facts it sees now as
        [(key, metric, text)], or None when it cannot judge at this decision (a phase or prompt it does not read): its
        facts are then neither true nor false. A fact FIRES when it becomes true (a key not seen before, or one judged
        false at the last judgement: a fact that went away and comes back is a new fact) or gets worse (a larger
        metric than when it was last said). Fired facts wait in `hint_pending`; each reply shows at most
        HINTS_PER_REPLY of them, highest priority first, within HINTS_PER_ROUND / HINTS_PER_GAME and the hint's own
        caps; one not shown by the end of its round is dropped (it fires again only when it becomes true again or
        worse). A hint that raises is counted (trigger_failures), shown nowhere and not run again that round."""
        if d.get("status") != "decision" or not isinstance(v, dict) or v.get("phase") == "game_over":
            return []
        rnd = v.get("round")
        if not isinstance(rnd, int):
            return []
        # the pending facts of an earlier round are dropped (marked said, so they need to become true again or worse)
        for k, p in list(self.hint_pending.items()):
            if p["round"] != rnd:
                self.hint_state[k] = {"m": p["m"], "round": p["round"], "present": True}
                del self.hint_pending[k]
        names = self._hints_active()
        judged: set = set()
        present: dict = {}
        for name in names:
            h = ALL_HINTS[name]
            # a hint past its game cap is still judged when one of its facts can end the game (ENDS_THE_GAME)
            spent = self.hint_counts.get(name, 0) >= h.cap_game and not any(e[0] == name for e in ENDS_THE_GAME)
            if spent or self._hint_failed.get(name) == rnd:
                continue
            try:
                items = getattr(self, ("_pointer_" if name in LOOKUP_HINTS else "_hint_") + name)(d, v)
            except Exception:  # a hint never breaks a reply: counted, shown nowhere, not run again this round
                self._trigger_failed(name)
                self._hint_failed[name] = rnd
                continue
            if items is None:
                continue  # not judged here: its facts keep their last state
            judged.add(name)
            for key, metric, text in items:
                present[(name, *key)] = (metric, text)
        for k, (m, text) in present.items():
            st = self.hint_state.get(k)
            new = st is None or not st.get("present", True)
            worse = st is not None and m is not None and st.get("m") is not None and m > st["m"]
            if new or worse or k in self.hint_pending:
                self.hint_pending[k] = {
                    "m": m,
                    "round": rnd,
                    "text": text,
                    "seq": self.hint_pending.get(k, {}).get("seq", self._hint_seq),
                }
                self._hint_seq += 1
        # the judged hints' facts: true now or not (read by the next judgement's "new")
        for k, st in self.hint_state.items():
            if k[0] in judged:
                st["present"] = k in present
        # a pending fact that is no longer true now is not shown
        for k in [k for k in self.hint_pending if k[0] in judged and k not in present]:
            del self.hint_pending[k]

        def ends(k) -> bool:
            # every own unit's defeat ends the game (ENDS_THE_GAME: the fact's metric's first part)
            m = self.hint_pending[k]["m"] if k in self.hint_pending else None
            return k in ENDS_THE_GAME and isinstance(m, tuple) and bool(m) and m[0] is True

        order = sorted(self.hint_pending, key=lambda k: (-ALL_HINTS[k[0]].priority, self.hint_pending[k]["seq"]))

        def can(k) -> bool:
            h = ALL_HINTS[k[0]]
            kind = h.kind
            if ends(k):
                # outside every cap, once a round
                return self.hint_round_counts.get((f"{h.name} (ends)", rnd), 0) < 1
            # a fact that loses the game at the next End Phase (DECISIVE_HINTS) is exempt from the round caps (the
            # kind's and its own); the reply's two lines and the game caps still hold
            # (a GAME_CAP_FREE fact is counted apart below: it never spends these game caps)
            decisive = k[:2] in DECISIVE_HINTS
            return (
                (decisive or self.hints_round.get((kind, rnd), 0) < HINTS_PER_ROUND[kind])
                and self.hint_kind_counts.get(kind, 0) < HINTS_PER_GAME[kind]
                and (decisive or self.hint_round_counts.get((h.name, rnd), 0) < h.cap_round)
                and self.hint_counts.get(h.name, 0) < h.cap_game
            )

        ready = [k for k in order if can(k)]
        # the two lines of a reply: the top two by priority; when both kinds wait, the top of each (a risk never
        # crowds out every play, nor a play every risk)
        tops = {kind: next((k for k in ready if ALL_HINTS[k[0]].kind == kind), None) for kind in HINT_KINDS}
        if all(tops.values()):
            pick = sorted(tops.values(), key=lambda k: (-ALL_HINTS[k[0]].priority, self.hint_pending[k]["seq"]))
        else:
            pick = ready
        out = []
        shown = []
        for k in pick:
            if len(shown) >= HINTS_PER_REPLY:
                break
            if not can(k):
                continue  # a line already shown in this reply spent a budget this one needs: the next in order
            if k[0] in LOOKUP_HINTS and ("low_health", *k[1:]) in shown:
                # the lookups' pointer never beside a LOW HEALTH line about the same unit: dropped, not shown
                self.hint_pending.pop(k, None)
                continue
            shown.append(k)
            name = k[0]
            kind = ALL_HINTS[name].kind
            if ends(k):
                self.hint_round_counts[(f"{name} (ends)", rnd)] = 1
            p = self.hint_pending.pop(k)
            out.append(p["text"])
            self.hint_state[k] = {"m": p["m"], "round": rnd, "present": True}
            if k[:3] in GAME_CAP_FREE:
                # counted apart (the summary's `hints` shows "<name> (deploy)"), spending no game cap
                self.hint_counts[f"{name} (deploy)"] = self.hint_counts.get(f"{name} (deploy)", 0) + 1
            else:
                self.hint_counts[name] = self.hint_counts.get(name, 0) + 1
                self.hint_kind_counts[kind] = self.hint_kind_counts.get(kind, 0) + 1
            self.hint_round_counts[(name, rnd)] = self.hint_round_counts.get((name, rnd), 0) + 1
            self.hints_round[(kind, rnd)] = self.hints_round.get((kind, rnd), 0) + 1
        self._hint_last = [k[0] for k in shown]  # the hints this reply showed (the audit, the record)
        self._hint_shown_since += self._hint_last
        return out

    @staticmethod
    def _own_units(v: dict) -> list:
        return [
            u
            for u in v.get("units") or []
            if isinstance(u, dict) and (u.get("mine") or str(u.get("id", "")).startswith("M"))
        ]

    @classmethod
    def _owned(cls, u: dict) -> bool:
        """The unit's TRUE owner is this seat: its defeat feeds the enemy ("enemy +N"; a unit under Entrap the Mind
        shows mine=true but keeps its owner's words, "you +N"). A row with no defeat words counts as its side's."""
        w = cls._worth(u)
        return w is None or w[0] == "enemy"

    @staticmethod
    def _enemy_units(v: dict) -> list:
        return [
            u
            for u in v.get("units") or []
            if isinstance(u, dict) and not (u.get("mine") or str(u.get("id", "")).startswith("M"))
        ]

    @staticmethod
    def _carrier_loss(u: dict) -> int:
        """What a relic carrier's defeat costs its owner, as its row's `defeat` words say it (AB.defeat_words: "you -3
        (10, never below 0)", the engine floors mastery at 0); 10 when the words do not say it."""
        m = re.search(r"\b(?:you|enemy) -(\d+)", str(u.get("defeat") or ""))
        return int(m.group(1)) if m else 10

    @staticmethod
    def _carrier_penalty(u: dict) -> int:
        """The relic carrier's penalty before the floor at 0: the "(10, never below 0)" of its row's words when the
        floor cut it, else the loss the words say, else 10."""
        w = str(u.get("defeat") or "")
        m = re.search(r"\((\d+), never below 0\)", w) or re.search(r"\b(?:you|enemy) -(\d+)", w)
        return int(m.group(1)) if m else 10

    @staticmethod
    def _worth(u: dict) -> tuple[str, int] | None:
        """Who a unit's defeat feeds and by how much, from its row's `defeat` words (AB.defeat_words, keyed on the
        unit's TRUE owner: "defeat: you +7" feeds this seat, "defeat: enemy +10, you -10" the enemy; a unit under
        Entrap the Mind keeps its owner's words): ("you" | "enemy", N), or None."""
        m = re.search(r"\b(you|enemy) \+(\d+)", str(u.get("defeat") or ""))
        return (m.group(1), int(m.group(2))) if m else None

    def _enemy_piles(self, v: dict) -> dict:
        """The `deck enemy` answer (the Lua AB.enemy_deck_list), read once per enemy public state and round; {} when
        the game side cannot answer. A query that raises raises (the hint that asked is counted as failed)."""
        op = v.get("opp") or {}
        key = (v.get("round"), op.get("hand_size"), op.get("deck"), op.get("discard_reuse"))
        if self._low_deck is None or self._low_deck[0] != key:
            if self._quiet_deck is not None and self._quiet_deck[0] == key and self._quiet_deck[1].get("piles"):
                # S275: the no-roll reads' own answer for the same public state (Core._no_roll_deck): not asked again
                self._low_deck = self._quiet_deck
                return self._low_deck[1]
            if self._deck_raised is not None and self._deck_raised[0] == key:
                # S275: the no-roll reads' query for this public state raised: not sent again, the hint fails as if
                # its own query had raised
                raise self._deck_raised[1]
            try:
                q = self.adapter.query("deck", name="enemy")
            except Exception as e:  # noqa: BLE001 (remembered so Core._no_roll_deck does not send it again)
                self._deck_raised = (key, e)
                raise
            self._low_deck = (key, q if isinstance(q, dict) else {})
        return self._low_deck[1]

    def _notes_piles(self, v: dict) -> dict | None:
        """S322 (merge8.md B1): the enemy's piles for the notes' conditions, {"enemy_left": {card: copies still to
        come}, "enemy_discard": [card, ...]}, from a `deck enemy` answer another reader already holds for this public
        state (_enemy_piles / _no_roll_deck); None when there is none. Never a query of its own."""
        if not isinstance(v, dict):
            return None
        op = v.get("opp") or {}
        key = (v.get("round"), op.get("hand_size"), op.get("deck"), op.get("discard_reuse"))
        for cache in (self._low_deck, getattr(self, "_quiet_deck", None)):
            if not (isinstance(cache, tuple) and len(cache) > 1 and cache[0] == key and isinstance(cache[1], dict)):
                continue
            q = cache[1]
            if not q.get("piles"):
                continue
            left = {
                str(c["card"]): int(c.get("left") or 0)
                for c in q.get("cards") or []
                if isinstance(c, dict) and c.get("card") and (c.get("left") or 0) > 0
            }
            discard = [str(c["card"]) for c in q.get("discard") or [] if isinstance(c, dict) and c.get("card")]
            return {"enemy_left": left, "enemy_discard": discard}
        return None

    def _no_roll_damage(self, v: dict) -> dict:
        """The enemy's damage without an attack roll (cards tagged damage_direct, direct_damage_cards; the
        classification covers the twelve standard decks' cards only): {piles, standard, untagged, left {card: n},
        reach {(pile, card): n}, table [codes], count, smallest (the least damage one such card's tag text names, or
        None)}."""
        q = self._enemy_piles(v)
        dd, tagged = direct_damage_cards(), tagged_cards()
        amount_of = direct_damage_amount
        T = _lookup_module("threats") if self.lookups else None
        if T is not None and T.data_ok():
            # the lookups on (fix round, decision D): the printed-text class threats.py uses, so this line and
            # `threats <unit>` never name different cards; every card of the database is read, a unit row by its
            # skills and attachments now (an equipped relic is read on its carrier)
            dd, tagged, amount_of = T.no_roll_cards(), set(T._db()), T.damage_amount
            table = sorted(
                f"{u.get('id')} ({u.get('card')})" for u in self._enemy_units(v) if "no_roll" in T.row_classes(u)
            )
        else:
            table = sorted(f"{u.get('id')} ({u.get('card')})" for u in self._enemy_units(v) if u.get("card") in dd)
        left: dict = {}
        reach: dict = {}
        untagged = False
        piles = bool(q.get("piles"))
        if piles and q.get("standard"):
            for c in q.get("cards") or []:
                if not isinstance(c, dict):
                    continue
                untagged = untagged or c.get("card") not in tagged
                if c.get("card") in dd and (c.get("left") or 0) > 0:
                    left[str(c["card"])] = int(c["left"])
        if piles:
            for e in q.get("reuse") or []:
                if not isinstance(e, dict):
                    continue
                for c in e.get("cards") or []:
                    if not isinstance(c, dict):
                        continue
                    untagged = untagged or c.get("card") not in tagged
                    if c.get("card") in dd:
                        k = (str(e.get("pile") or "its"), str(c["card"]))
                        reach[k] = max(reach.get(k, 0), int(c.get("n") or 1))
        names = set(left) | {c for _, c in reach} | {re.sub(r"^\S+ \((.*)\)$", r"\1", t) for t in table}
        amounts = [a for a in (amount_of(n) for n in names) if a]
        return {
            "piles": piles,
            "standard": bool(q.get("standard")),
            "untagged": untagged,
            "left": left,
            "reach": reach,
            "table": table,
            "count": sum(left.values()) + sum(reach.values()) + len(table),
            "smallest": min(amounts) if amounts else None,
            # (ties by name: the same card whatever the set's order)
            "smallest_card": min(sorted(names), key=lambda n: amount_of(n) or 99) if amounts else None,
        }

    @staticmethod
    def _no_roll_parts(nr: dict) -> list[str]:
        def names(m: dict) -> str:
            return ", ".join(f"{n} x{k}" if k > 1 else n for n, k in sorted(m.items()))

        parts = []
        if nr["left"]:
            # S317 (triage7 C21): the count is the printed list's copies less those seen, not a known card
            parts.append(
                f"{sum(nr['left'].values())} still to come (its printed list less the copies seen): {names(nr['left'])}"
            )
        for pile in ("its", "yours"):
            m = {c: k for (pp, c), k in nr["reach"].items() if pp == pile}
            if m:
                parts.append(f"{sum(m.values())} reachable in {'its' if pile == 'its' else 'your'} discard: {names(m)}")
        if nr["table"]:
            parts.append(f"on the table: {', '.join(nr['table'])}")
        return parts

    # ------------------------------------------------------------------ the hints (HINTS registry, one each)
    # Each returns [(key, metric, text)] (the facts true now; [] = judged, none true) or None (cannot judge here).
    def _hint_low_health(self, d: dict, v: dict) -> list | None:
        """low_health: a relic carrier of this seat, or its Seeker, at half its health or less (alive), while the
        enemy has damage that needs no attack roll still to come, reachable in a discard by a live reuse effect, or on
        the table. Only what is known is stated, never "none"; nothing known: not judged. Key: the unit; metric: how
        far below half it is plus the damage count (its health dropping or more damage reaching it is worse)."""
        if v.get("phase") == "setup":
            return None
        low = []
        for u in self._own_units(v):
            hp, mx = u.get("hp"), u.get("max_hp")
            if not (_number(hp) and _number(mx)) or hp <= 0 or mx <= 0 or hp * 2 > mx or u.get("wail"):
                continue
            if u.get("carrier") or u.get("seeker"):
                who = "carrier" if u.get("carrier") else "your Seeker"
                tag = " (your Seeker)" if u.get("carrier") and u.get("seeker") else ""
                low.append((str(u.get("id")), f"{who} {u.get('id')}{tag} at {_num(hp)}/{_num(mx)}", hp, mx))
        if not low:
            return []
        nr = self._no_roll_damage(v)
        if not nr["piles"] and not nr["table"]:
            return None  # nothing known about such damage (the piles could not be read)
        parts = self._no_roll_parts(nr)
        if not parts and nr["piles"] and nr["standard"] and not nr["untagged"]:
            return []
        if not nr["piles"]:
            cover = "its piles are not available now"
        elif not nr["standard"]:
            cover = "its deck list is unknown, so what is still to come cannot be counted"
        elif nr["untagged"]:
            cover = "some of its cards are outside the classification"
        else:
            cover = None
        out = []
        # S292 (C9, 034_p2: "1 still to come: Retribution" with the enemy's hand 0): where "still to come" can be
        hs = (v.get("opp") or {}).get("hand_size", (v.get("opp") or {}).get("hand"))
        where = ""
        if any("still to come" in str(p) for p in parts) and _number(hs) and hs == 0:
            # (said where it misleads: an empty hand; "still to come" is the deck and hand together)
            where = "; still to come = in its deck or hand (enemy hand 0: none before its next draw)"
        for uid, who, hp, mx in low:
            if cover is None:
                text = (
                    f"LOW HEALTH: {who}; the enemy can still deal damage without an attack roll ({'; '.join(parts)})"
                    + where
                )
            else:
                counted = f"; counted: {'; '.join(parts)}" if parts else ""
                text = (
                    f"LOW HEALTH: {who}; the enemy may deal damage without an attack roll ({cover}; the count covers "
                    f"the printed standard decks' cards only{counted})"
                )
            out.append(((uid,), (mx - hp) * 100 + nr["count"], text))
        return out

    def _hint_one_defeat_to_40(self, d: dict, v: dict) -> list | None:
        """one_defeat_to_40 (early): the enemy's mastery plus what one defeat of a unit gives it (the cheapest of the
        rows whose `defeat` words say "enemy +N": units of this seat, never one it only controls, such as a unit under
        Entrap the Mind) reaches the win total; the same for this seat on the rows that say "you +N" (a gain).
        Fix round 4 (triage faults3 #9, h3p_s8): ANY unit whose defeat reaches it (not only the cheapest: the line names
        the cheapest that does, and which units do when not all of them do); and at a deploy_place prompt, the unit
        being placed when its option text says its defeat takes the enemy to the win total ("its defeat gives the
        enemy 3: 38 -> 41; (40 or more)", AB.deploy_point_facts). The "risk" facts lose the game: they are exempt from
        the round's risk cap (DECISIVE_HINTS); when every own unit's defeat reaches it, the line is outside every cap,
        once a round (ENDS_THE_GAME, fix round 6)."""
        if v.get("phase") in ("setup", "game_over"):
            return None
        win = v.get("win_at") or WIN_AT
        m, o = (v.get("me") or {}).get("mastery"), (v.get("opp") or {}).get("mastery")
        if not (_number(m) and _number(o)):
            return None
        out = []
        for side, total, gainer, who in (("risk", o, "enemy", "the enemy"), ("gain", m, "you", "you")):
            rows = sorted(
                (w[1], str(u.get("id")), str(u.get("card")), bool(u.get("carrier")), self._carrier_loss(u))
                for u in v.get("units") or []
                if isinstance(u, dict) and (u.get("hp") or 0) > 0 and (w := self._worth(u)) and w[0] == gainer
            )
            reach = [r for r in rows if total + r[0] >= win]
            if not reach:
                continue
            w, uid, card = reach[0][:3]
            cars = [f"{r[1]} (+{r[0]}, carrier: its owner -{r[4]})" for r in rows if r[3]]
            whose = "your" if side == "risk" else "the enemy's"
            of = "of yours" if side == "risk" else "of the enemy's"
            only = (
                f"; not every unit: only {', '.join(r[1] for r in reach)} {of} "
                + ("reaches it" if len(reach) == 1 else "reach it")
                if len(reach) < len(rows)
                else ""
            )
            text = (
                f"NOTE: {who} {_num(total)}/{_num(win)}: one defeat of {whose} {uid} ({card}, +{w}) gives {who} "
                f"{_num(total + w)}, {_num(win)} or more at the next End Phase if ahead then"
                + only
                + (f"; carriers: {', '.join(cars)}" if cars else "")
            )
            # fix round 5 (review s4 F1): worse = every unit's defeat reaches it now where some did not, or a cheaper
            # unit's does (the enemy 30 -> 38 with a +3 unit and Griza's +10: said again at 38, not every round at 30)
            out.append(((side,), (len(reach) == len(rows), -w), text))
        if d.get("type") == "deploy_place":
            # the unit being placed: its option text's own worth against the enemy's total (the Lua side's
            # AB.deploy_point_facts), once per card staged
            seen = set()
            for opt in d.get("options") or []:
                mt = re.search(
                    r"its defeat gives the enemy (\d+): (\d+) -> (\d+); \((\d+) or more\)", str(opt.get("text") or "")
                )
                card = str(opt.get("card") or "")
                if not mt or not card or card in seen:
                    continue
                seen.add(card)
                w_, a, b = int(mt.group(1)), int(mt.group(2)), int(mt.group(3))
                out.append(
                    (
                        ("risk", "deploy", card),
                        None,
                        f"NOTE: the enemy {a}/{_num(win)}: the {card} you are placing: its defeat gives the enemy "
                        f"{w_} ({a} -> {b}), {_num(win)} or more at the next End Phase if ahead then",
                    )
                )
        return out

    @staticmethod
    def _claims(cands: dict) -> int:
        """How many of `cands` (husk -> the units that can claim it) can be claimed at one End Phase: one claim per
        unit (Endgame.can_claim_relic step 6: a unit with a relic claims no other), one per husk; a matching, as the
        Lua race's AB.claim_match counts them."""
        holder: dict = {}

        def take(h: str, seen: set) -> bool:
            for u in cands[h]:
                if u not in seen:
                    seen.add(u)
                    if u not in holder or take(holder[u], seen):
                        holder[u] = h
                        return True
            return False

        return sum(1 for h in sorted(cands) if take(h, set()))

    def _hint_last_round_claims(self, d: dict, v: dict) -> list | None:
        """last_round_claims (decision): by the deck clock this is the last round before the Refresh that ends the
        game, and the husk claims in reach (RACE claims now, HUSKS claimers after moves) would change the result there
        (Core._deck_end_result). Claims are counted as the engine allows them: one per unit and one per husk
        (_claims); each side's claims alone (a husk both sides list is claimed by one side at most: a claim there
        needs no enemy within 1", Endgame.can_claim_relic step 5)."""
        ck = v.get("clock") if isinstance(v.get("clock"), dict) else None
        rnd = v.get("round")
        if not ck or v.get("phase") in ("setup", "game_over") or not isinstance(rnd, int):
            return None
        first, end = self._clock_end(ck)
        if first is None or rnd != end - 1:
            return []
        rc = v.get("race") if isinstance(v.get("race"), dict) else {}
        reach: dict = {"me": {}, "opp": {}}
        units: dict = {"me": {}, "opp": {}}
        for side in ("me", "opp"):
            for c in (rc.get(side) or {}).get("claims") or []:
                if isinstance(c, dict) and c.get("husk") and not c.get("denied_by"):
                    h = str(c["husk"])
                    by = [str(x) for x in (c.get("by") if isinstance(c.get("by"), list) else [c.get("by")]) if x]
                    reach[side].setdefault(h, []).append(f"{', '.join(by)} now")
                    units[side].setdefault(h, []).extend(by)
        for h in v.get("husks") or []:
            if not isinstance(h, dict) or h.get("used") or not h.get("id"):
                continue
            for side, pre, key in (("me", "M", "could_mine"), ("opp", "E", "could_theirs")):
                # 2026-12-23 fix round (item 3: "the enemy: 1" beside RACE's "up to 41"): the units in claim range
                # after moves count at a husk that has a claimer now too, as the RACE after-moves figure counts them;
                # the Lua side's own-side list (`could_mine` / `could_theirs`) when the view carries it
                src = (
                    h.get(key)
                    if isinstance(h.get(key), list)
                    else [x for x in h.get("could") or [] if str(x)[:1] == pre]
                )
                could = [str(x) for x in src]
                if could:
                    reach[side].setdefault(str(h["id"]), []).append(f"{', '.join(could)} after moves")
                    units[side].setdefault(str(h["id"]), []).extend(could)
        me, op = v.get("me") or {}, v.get("opp") or {}
        m, o = me.get("mastery"), op.get("mastery")
        win = v.get("win_at") or WIN_AT
        if not (_number(m) and _number(o)) or not (reach["me"] or reach["opp"]):
            return []
        # each side's own claims (a husk both sides list counts for each side alone: a claim there needs no enemy
        # within 1", so the two exclude each other, and either alone is what can change the result)
        a, b = 10 * self._claims(units["me"]), 10 * self._claims(units["opp"])
        now = self._deck_end_result(first, m, o, win)
        if all(self._deck_end_result(first, m + x, o + y, win) == now for x, y in ((a, 0), (0, b))):
            return []

        def side_text(who: str, r: dict) -> str:
            return f"{who} " + ("; ".join(f"{h} ({', '.join(bb)})" for h, bb in sorted(r.items())) or "none")

        return [
            (
                ("last", rnd),
                None,
                f"NOTE: last round by the deck clock (no extra draws counted; the R{end} Refresh ends the game; "
                f"{self._clock_first_text(ck, m, o, hint=True)}): mastery you {_num(m)}, enemy {_num(o)}, as things "
                f"stand {now}; husk claims in reach (+10 each, one claim per unit): "
                + "; ".join((side_text("you", reach["me"]), side_text("the enemy", reach["opp"])))
                + f"; the most you can claim: {a // 10}, the enemy: {b // 10}",
            )
        ]

    def _hint_lone_engager(self, d: dict, v: dict) -> list | None:
        """lone_engager (decision): a non-Seeker unit of this seat (its defeat feeds the enemy: its row's "enemy +N";
        a unit it only controls is not one) is engaged (unit rows' `engaged`) and two or more enemy units can attack it
        (its EXPOSURE text, AB.exposure); states what its defeat gives the enemy and the enemy's mastery after it, and
        the seat's other units not yet activated. Key: the unit; metric: the attackers' count."""
        if v.get("phase") != "action":
            return None
        o = (v.get("opp") or {}).get("mastery")
        out = []
        fresh = [u for u in self._own_units(v) if not u.get("exhausted") and (u.get("hp") or 0) > 0]
        for u in self._own_units(v):
            if not u.get("engaged") or u.get("seeker") or (u.get("hp") or 0) <= 0 or u.get("wail"):
                continue
            w = self._worth(u)
            if w is not None and w[0] != "enemy":
                continue  # a unit of the enemy's under this seat's control: its defeat scores for this seat
            by = self._attackers_of(u)
            if len(by) < 2:
                continue
            car = " and it carries a relic: you -10, a husk where it falls" if u.get("carrier") else ""
            gain = (
                f"its defeat gives the enemy +{w[1]} ({_num(o)} -> {_num(o + w[1])}){car}"
                if w is not None and _number(o)
                else f"its defeat scores for the enemy{car}"
            )
            others = [x.get("id") for x in fresh if x.get("id") != u.get("id")]
            out.append(
                (
                    (str(u.get("id")),),
                    len(by),
                    f"NOTE: {u.get('id')} ({u.get('card')}, hp {_num(u.get('hp'))}) is engaged and {len(by)} enemy units "
                    f"can attack it ({', '.join(by)}); {gain}; your units not yet activated besides it: "
                    + (", ".join(others) if others else "none"),
                )
            )
        return out

    def _pointer_threats_lookup(self, d: dict, v: dict) -> list | None:
        """threats_lookup (the lookups' pointer, switch on): at the activation menu of an own relic carrier or the
        seat's Seeker, a class the enemy can use THIS ROUND bites where it stands (threats.pointer_units: its echo
        covers the card, the unit's own defences and the card's own limits do not stop it), and `threats <unit>` was
        not called for it this round. It names the command and the unit, never the answer. Key: the unit; metric: the
        number of classes that bite. Judged at every decision while on: away from such a menu nothing holds, so a fact
        left waiting is dropped (no line at an unrelated prompt). `deck enemy` is asked only after the cheap checks
        (the unit is a carrier or the Seeker at its own menu)."""
        if not self.lookups:
            return None
        if v.get("phase") != "action" or d.get("type") != "action_choose_action" or not d.get("own_activation"):
            return []
        threats = _lookup_module("threats")
        if threats is None:
            return None
        out = []
        for uid, why in threats.pointer_units(d, v, lambda: self._lookup_deck(v, d)):
            if (v.get("round"), uid) in self.lookup_seen:
                continue
            u = self.units_now.get(uid) or {}
            tag = ", ".join(t for k, t in (("carrier", "relic carrier"), ("seeker", "your Seeker")) if u.get(k))
            out.append(
                (
                    (uid,),
                    len(why),
                    f"{POINTER_PREFIX}`threats {uid}` lists what the enemy's cards could do to {uid} ({tag}) this round",
                )
            )
        return out

    def _quiet_no_roll(self, d: dict) -> tuple | None:
        """Griza run 4 (item 12): at a quiet point the standing orders would pass, the seat's Seeker or relic carriers
        (at half health or less, alive, not in a Last Wail) that damage with no attack roll can defeat this round by
        the public facts (threats.unit_facts' no_roll class: the enemy's echo covers the card, the unit's own defences
        and the card's limits do not stop it, the damage reaches its health; Persist not ready): ((codes), text), or
        None. Read from the last view and the enemy's public piles (`deck enemy`, read here only after the cheap checks
        and kept apart from the hints' read, so every other line stays as it was). Whatever the lookups' switch says;
        it names no lookup."""
        codes, parts = [], []
        for u, named in self._no_roll_risks(self.view_now):
            tag = ", ".join(t for k, t in (("seeker", "your Seeker"), ("carrier", "RELIC carrier")) if u.get(k))
            codes.append(str(u.get("id")))
            parts.append(
                f"{u.get('id')} ({tag}, hp {_num(u.get('hp'))}) can be defeated this round by damage with no attack "
                f"roll: {', '.join(n + (' ' + c if c else '') for n, c in named[:4])}"
            )
        return (tuple(codes), "; ".join(parts)) if codes else None

    def _no_roll_deck(self, v: dict) -> dict:
        """The enemy's public piles (`deck enemy`) for the reads that judge damage with no roll and forced movement
        (the quiet-point wake, EXPOSURE's no-roll tail, the lone denier's forced-movement tail): the hints' read when it
        is for the same public state, else this one's own (one query per round, enemy hand size, deck and discard
        reuse; the hints' `_low_deck` is not touched). {} when the game is busy."""
        op = v.get("opp") or {}
        key = (v.get("round"), op.get("hand_size"), op.get("deck"), op.get("discard_reuse"))
        if self._low_deck is not None and self._low_deck[0] == key:
            return self._low_deck[1]
        if self._quiet_deck is None or self._quiet_deck[0] != key:
            if self._deck_raised is not None and self._deck_raised[0] == key:
                q = {}  # the hints' query for this public state raised: not sent again
            else:
                try:
                    q = self.adapter.query("deck", name="enemy")
                except Exception as e:  # noqa: BLE001 (a busy game: nothing judged)
                    self._deck_raised = (key, e)
                    q = {}
            self._quiet_deck = (key, q if isinstance(q, dict) else {})
        return self._quiet_deck[1]

    def _no_roll_risks(self, v) -> list:
        """Griza run 4 (item 12; S275): the seat's Seeker and relic carriers (alive at half health or less, not in a
        Last Wail) that damage with no attack roll can defeat this round by the public facts (threats.unit_facts'
        no_roll class: lethal sources with a known amount; Persist not ready): [(unit row, [(name, condition)])], the
        sources nothing saves it from first. The condition (Core._nr_cond) is the save threats.py works out and the view
        does not measure: an ally's absorb or area Resistance in range, Shielded refreshed; "" for none. The piles are
        read (Core._no_roll_deck) only when such a unit stands, whatever the lookups' switch says."""
        if not isinstance(v, dict) or v.get("phase") != "action":
            return []
        own = [
            u
            for u in v.get("units") or []
            if isinstance(u, dict)
            and u.get("mine")
            and (u.get("carrier") or u.get("seeker"))
            and not u.get("wail")
            and _number(u.get("hp"))
            and _number(u.get("max_hp"))
            and u["hp"] > 0
            and u["hp"] * 2 <= u["max_hp"]
        ]
        if not own:
            return []
        threats = _lookup_module("threats")
        if threats is None or not threats.data_ok():
            return []
        deck = self._no_roll_deck(v)
        if not deck.get("piles"):
            return []
        if not v.get("terrain") and self.terrain_rows:
            v = dict(v, terrain=self.terrain_rows)  # faults8 F3b: a partial view carries no terrain
        out = []
        for u in own:
            f = threats.unit_facts(str(u.get("id")), deck, v)
            nr = ((f or {}).get("facts") or {}).get("no_roll")
            if not f or not nr or f["defences"].get("persist"):
                continue
            srcs = [s for s in nr.get("lethal") or [] if s.get("amount") is not None]
            sm = nr.get("sum") if isinstance(nr.get("sum"), dict) else None
            if not srcs and sm:
                # faults8 gap 3a: no source alone, but what its discard reaches within its echo and activations left
                parts = ", ".join(f"{c}{f' x{n}' if n > 1 else ''}" for c, n in sm["parts"])
                out.append(
                    (
                        u,
                        [
                            (
                                f"up to {_num(sm['total'])} damage ({parts} from its discard, its echo {_num(sm['echo'])})",
                                "",
                            )
                        ],
                    )
                )
                continue
            if not srcs:
                continue
            named: dict = {}
            for s in sorted(srcs, key=lambda s: bool(self._nr_cond(s))):
                n = f"{s['card']} ({_num(s['effective'])})" if _number(s.get("effective")) else str(s["card"])
                named.setdefault(n, self._nr_cond(s))
            out.append((u, list(named.items())))
        return out

    @staticmethod
    def _nr_cond(s: dict) -> str:
        """S275 (review finding 4): the save threats.unit_facts works out for a lethal no-roll source, in a few words:
        "unless M5 stays within 1\"" (an ally's absorb: `saved_by`), "unless it stays within 1\" of M5" (an area
        Resistance: `area_saves`), "unless its Shielded 2 holds" (`shield_only`), "(or another save)" when there are
        more; "" when nothing saves it."""

        def inch(r) -> str:
            return re.sub(r"(\d+) inch(?:es)?", r'\1"', str(r))

        sb, ar = list(s.get("saved_by") or []), list(s.get("area_saves") or [])
        more = " (or another save)" if len(sb) + len(ar) > 1 else ""
        ac = s.get("arcane_only") if isinstance(s.get("arcane_only"), dict) else None
        if ac and not (sb or ar or s.get("shield_only")):
            # faults8 F3b: payable only with the Arcane channel discount
            return f"if cast on Arcane terrain ({ac.get('unit')} can reach {ac.get('terrain')})"
        if sb:
            return f"unless {sb[0].get('unit')} stays within {inch(sb[0].get('range'))}{more}"
        if ar:
            return f"unless it stays within {inch(ar[0].get('range'))} of {ar[0].get('unit')}{more}"
        if s.get("shield_only"):
            return f"unless its Shielded {_num(s['shield_only'])} holds"
        return ""

    def _no_roll_tails(self, v: dict) -> dict:
        """S275 (Griza run 4: "the shown kill chance counts attacks only"): per own unit at risk (Core._no_roll_risks),
        the tail its EXPOSURE line gets: "; not in the kill %: Twin Flames (3) could finish it with no roll (+1 more)"
        (one source named, the one nothing saves it from first, with its save's condition: "... with no roll unless M5
        stays within 1\""; the rest counted), or for a unit no attack reaches, a whole entry "M1: no attack reaches it,
        but Twin Flames (3) could finish it with no roll". Once per unit per round unless the fact changes
        (`_nr_said`, set when the line is printed: Core._nr_mark). {uid: (text, is_entry, said)}: a said entry's
        text is NR_GONE's "M1: no attack reaches it" (its view key stays, unchanged: Core._xp_changed), a said tail's
        "" (nothing added)."""
        out: dict = {}
        self._nr_pending = {}
        for u, named in self._no_roll_risks(v):
            uid = str(u.get("id"))
            name, cond = named[0]
            fact = (
                f"{name} could finish it with no roll"
                + (f" {cond}" if cond else "")
                + (f" (+{len(named) - 1} more)" if len(named) > 1 else "")
            )
            entry = not self._exposure_text(u)
            # faults8 F2 (b7p_s6 R5: the tail said on M1's attack line silenced the ", but ..." of the bare "no attack
            # reaches it" entry that replaced that line): said per form, the tail and the entry apart
            key = (v.get("round"), fact, entry)
            self._nr_pending[uid] = key
            said = self._nr_said.get(uid) == key
            if not entry:
                out[uid] = ("" if said else NR_TAIL + fact, False, said)
            else:
                out[uid] = (f"{uid}: {NR_GONE}" if said else f"{uid}: {NR_GONE}, but {fact}", True, said)
        return out

    def _nr_mark(self, texts) -> None:
        """S275: the units whose no-roll tail was just printed (Core._no_roll_tails): said for this round and fact."""
        for t in texts:
            if isinstance(t, str) and NR_SAY in t:
                uid = t.split(":", 1)[0].split()[0]
                if uid in self._nr_pending:
                    self._nr_said[uid] = self._nr_pending[uid]

    @staticmethod
    def _xp_changed(old, new) -> bool:
        """An EXPOSURE unit line is printed again when it changed (its no-roll tail aside: Core._no_roll_tails adds it
        only while it is unsaid, and then it counts as a change; a said tail's line, and a said "no attack reaches it"
        entry, is the line as before)."""
        if isinstance(new, str) and NR_SAY in new:
            return True
        return NR_STRIP.sub("", str(old)) != NR_STRIP.sub("", str(new)) if old is not None else True

    def _forced_tail(self, u: dict, v: dict) -> str:
        """S275 (Griza run 4, b4p_s24 / l4p_s19: Knockback took a lone denier off its husk): the tail of an own unit's
        "only denier" trait (AB.sole_denier) when the enemy can move it by force this round, by threats.unit_facts'
        forced class (its public reading: in play, its Legacy, its deck less what is seen; Heavy and an exhausted holder
        judged there): "; forced movement can take it off: E4 Knockback 5" when a unit that pushes or pulls on a hit
        can attack it this round (its EXPOSURE "this round" part names that enemy, a ranged attacker for a pull on a
        ranged hit), else "may" for a source the view cannot place (a card it may hold, a position condition). One
        source named, the rest counted; "" when none, or the enemy's piles cannot be read."""
        threats = _lookup_module("threats")
        if threats is None or not threats.data_ok():
            return ""
        deck = self._no_roll_deck(v)
        if not deck.get("piles"):
            return ""
        f = threats.unit_facts(str(u.get("id")), deck, v)
        fo = ((f or {}).get("facts") or {}).get("forced")
        if not fo:
            return ""
        att = self._now_attack_kinds(u)
        sure, maybe = [], []
        for s in list(fo.get("now") or []) + list(fo.get("depends") or []):
            m = re.search(r"\bscores a (ranged )?hit\b", str(s.get("text") or ""))
            if m:
                # a push or pull on a hit: only from a unit on the table that can attack it this round (a unit card
                # still in its deck does not attack this round)
                kinds = att.get(str(s.get("unit"))) if s.get("kind") == "table" else None
                if kinds and (not m.group(1) or "ranged" in kinds):
                    sure.append(s)
                continue
            maybe.append(s)

        def name(s: dict) -> str:
            if s.get("kind") == "table":
                return f"{s.get('unit')} {s.get('where') if s.get('where') not in (None, 'text') else s.get('card')}"
            return str(s.get("card"))

        group = sure or maybe
        if not group:
            return ""
        names = list(dict.fromkeys(name(s) for s in group))
        return f"; forced movement {'can' if sure else 'may'} take it off: {names[0]}" + (
            f" (+{len(names) - 1} more)" if len(names) > 1 else ""
        )

    @staticmethod
    def _now_attack_kinds(u: dict) -> dict:
        """The enemies the unit row's EXPOSURE says can attack it THIS round, with their attack words: {"E4":
        {"melee"}} (the Lua text's "rest of this round: ..." or "each of this round and their next activations: ..."
        part, up to its " = "); {} without one."""
        ex = u.get("exposure")
        t = ex.get("text") if isinstance(ex, dict) else ex
        if not isinstance(t, str):
            return {}
        m = re.search(r"(?:rest of this round|each of this round and their next activations(?: there)?): ([^=]*) = ", t)
        out: dict = {}
        for code, kind in re.findall(r"\b(E\d+) (\S+) x\d+", m.group(1) if m else ""):
            out.setdefault(code, set()).add(kind)
        return out

    def _lookup_deck(self, v: dict, d: dict | None = None) -> dict:
        """The `deck enemy` answer the lookups read (Core._enemy_piles: one query per enemy public state and round),
        with a spell resolving now taken out of "still to come" (threats.adjust_resolving, from public facts)."""
        threats = _lookup_module("threats")
        q = self._enemy_piles(v)
        return threats.adjust_resolving(q, v, d) if threats is not None else q

    @staticmethod
    def _attackers_of(u: dict) -> list[str]:
        """The enemy codes the unit row's exposure names as able to attack it (AB.exposure: `now` / `next` parts with
        `by` entries "E2 melee x1 ..."), else its `attackers` list when the view sends one; [] without either."""
        out: list = []
        if isinstance(u.get("attackers"), list):
            out = [str(x) for x in u["attackers"]]
        ex = u.get("exposure")
        if isinstance(ex, dict) and isinstance(ex.get("text"), str):
            # the view's form: {"text": "EXPOSURE M3: rest of this round: E1 ranged x1, E2 melee x2 = ...; their next
            # activations there: ..."} (AB.exposure_text)
            out += re.findall(r"\b(E\d+) [^,;=()]*?x\d+", ex["text"])
        return list(dict.fromkeys(out))

    def _hint_husk_lands(self, d: dict, v: dict) -> list | None:
        """husk_lands (decision, per Seeker): at a Last Wail prompt of an own relic carrier (its unit row: carrier,
        wail), at an own carrier's action menu with a move or charge while its CARRIERS entry names enemies that can
        attack it this round (race.opp carriers `by`), and at a Pact of Demise target prompt while an enemy carrier is
        on the table (race.me carriers): where its husk would lie (the entry's own spot, AB.carrier_spot_text; for the
        Pact only the spot: its reclaim reading counts the ally the Pact defeats, the prompt's own rows carry it; for a
        unit in its Last Wail, which has no entry, the units within 3" of where it stands now, centre to centre). Not
        judged at any other prompt."""
        ty = str(d.get("type") or "")
        rc = v.get("race") if isinstance(v.get("race"), dict) else {}
        own = {str(c.get("target")): c for c in (rc.get("opp") or {}).get("carriers") or [] if isinstance(c, dict)}
        theirs = {str(c.get("target")): c for c in (rc.get("me") or {}).get("carriers") or [] if isinstance(c, dict)}
        rows = {str(u.get("id")): u for u in v.get("units") or [] if isinstance(u, dict)}

        def spot_words(c: dict, full: bool = True) -> str:
            t = str(c.get("text") or "")
            if not full:
                m = re.search(r"a husk at \([^)]*\)", t)
                return m.group(0) if m else "a husk where it stands when it is removed"
            m = re.search(r"if it falls, (a husk at \([^)]*\)[^|]*?)(?:; (?:not )?attackable|; a Seeker|; hp |$)", t)
            return m.group(1).strip() if m else "a husk where it stands when it is removed"

        if ty == "last_wail" or "Last Wail" in str(d.get("prompt") or ""):
            out = []
            uid = str(d.get("unit") or "")
            u = rows.get(uid)
            if u and u.get("carrier") and (u.get("mine") or uid.startswith("M")):
                try:
                    x, z = float(u["x"]), float(u["z"])
                    near = sorted(
                        (math.hypot(float(w["x"]) - x, float(w["z"]) - z), i)
                        for i, w in rows.items()
                        if i != uid and (w.get("hp") or 0) > 0 and "x" in w
                    )
                    mine = [f'{i} {dd:.1f}"' for dd, i in near if dd <= 3 and i.startswith("M")]
                    them = [f'{i} {dd:.1f}"' for dd, i in near if dd <= 3 and i.startswith("E")]
                    where = (
                        f"it stands at ({_num(x)},{_num(z)}) now; within 3\" of that spot (centre to centre): yours "
                        f"{', '.join(mine) or 'none'}, the enemy's {', '.join(them) or 'none'}"
                    )
                except (KeyError, TypeError, ValueError):
                    where = "its position is not in the view"
                out.append(
                    (
                        (uid, "wail"),
                        None,
                        f"NOTE: {uid} carries a relic and is in its Last Wail: its husk lies where its one action ends "
                        f"(you -10 then); {where}",
                    )
                )
            return out
        if ty == "action_choose_action" and d.get("unit_mine", True):
            uid = str(d.get("unit") or "")
            c = own.get(uid)
            if c is None or not any(o.get("kind") in ("move", "charge") for o in d.get("options") or []):
                return None
            if not c.get("by"):
                return []
            return [
                (
                    (uid, "menu"),
                    len(c.get("by") or []),
                    f"NOTE: {uid} carries a relic and {_join(c.get('by'))} can attack it this round: if it falls, "
                    f"{spot_words(c)}",
                )
            ]
        if "Pact of Demise" in json.dumps(d) and ty.startswith("action_select_spell"):
            return [
                (
                    (uid, "pact"),
                    None,
                    f"NOTE: the enemy's {uid} carries a relic: if it falls, {spot_words(c, full=False)} (who can "
                    "claim it then: the target rows)",
                )
                for uid, c in sorted(theirs.items())
            ]
        return None

    def _hint_self_damage_reach(self, d: dict, v: dict) -> list | None:
        """self_damage_reach (decision, per Seeker): a prompt asks how much damage to deal to an own unit "up to its
        health" (the prompt's card text, `about_text`: Somber Surrender's amount slot, options "amount N" from 1 up to
        that unit's health, so the largest amount IS its health), and the enemy has damage without an attack roll
        (_no_roll_damage): the amounts that leave the unit at or below the smallest such damage. The unit: the own
        units at that health (the decision's `unit` is the active unit, not the damaged one). Not judged elsewhere."""
        if "how much damage" not in str(d.get("prompt") or "") or "up to its health" not in str(
            d.get("about_text") or ""
        ):
            return None
        nums = [
            int(x) for o in d.get("options") or [] for x in re.findall(r"^amount (\d+)$", str(o.get("label") or ""))
        ]
        if not nums:
            return None
        nr = self._no_roll_damage(v)
        small = nr["smallest"]
        if small is None:
            return []
        hp = max(nums)
        who = [str(u.get("id")) for u in self._own_units(v) if u.get("hp") == hp]
        unit = f"{who[0]} " if len(who) == 1 else ""
        cut = max(1, hp - small)
        return [
            (
                (str(d.get("id")),),
                None,
                f"NOTE: the unit you damage {unit}is at {hp}: amounts of {cut} or more leave it at {small} or less; the "
                f"smallest enemy damage without an attack roll counted is {small} ({nr['smallest_card']}; "
                f"{nr['count']} such cards or units counted)",
            )
        ]

    # ------------------------------------------------------------------ the play hints (kind "play")
    RANKS = {"basic": 1, "elite": 2, "unique": 3, "legendary": 4}

    @classmethod
    def _rank(cls, u: dict) -> int | None:
        for t in u.get("traits") or []:
            r = cls.RANKS.get(str(t).lower())
            if r:
                return r
        return None

    def _engaged_pairs(self, v: dict) -> tuple[dict, bool]:
        """Own unit id -> the enemy rows engaged with it: the rows' `engaged_with` (codes) when the view sends it;
        else (approx True) the engaged enemies whose centre is within 2" of the engaged own unit's centre."""
        rows = {str(u.get("id")): u for u in v.get("units") or [] if isinstance(u, dict)}
        own = [u for u in self._own_units(v) if u.get("engaged") and (u.get("hp") or 0) > 0 and not u.get("wail")]
        out: dict = {}
        if any("engaged_with" in u for u in rows.values()):
            for u in own:
                out[str(u.get("id"))] = [rows[c] for c in u.get("engaged_with") or [] if c in rows]
            return out, False
        for u in own:
            near = []
            for e in self._enemy_units(v):
                if not e.get("engaged") or (e.get("hp") or 0) <= 0:
                    continue
                try:
                    dd = math.hypot(float(e["x"]) - float(u["x"]), float(e["z"]) - float(u["z"]))
                except (KeyError, TypeError, ValueError):
                    continue
                if dd <= 2.0:
                    near.append(e)
            out[str(u.get("id"))] = near
        return out, True

    def _own_menu(self, d: dict) -> bool:
        return d.get("type") == "action_choose_action" and bool(d.get("unit_mine", True))

    def _hint_proxy_attack(self, d: dict, v: dict) -> list | None:
        """proxy_attack (play): BEST SHOTS / GAINS name an attack made through another own unit (a proxy-attack
        skill: Spirit Master, rows with `skill` and `through`, AB.shot_rows) for the active unit or one that has not
        activated: the target, the attacks, the kill chance and worth with the attacker's profile; the proxy makes the
        attack, so a retaliation answers it, not the attacker (FAQ July 2026 p31, Spirit Master)."""
        if v.get("phase") != "action" or not self._own_menu(d):
            return None
        me = v.get("me") or {}
        rows = list((me.get("best_shots") or {}).get("shots") or []) + list(me.get("gains") or [])
        units = {str(u.get("id")): u for u in self._own_units(v)}
        out, seen = [], set()
        for g in rows:
            if not (isinstance(g, dict) and g.get("skill") and g.get("through") and g.get("target")):
                continue
            if g.get("doomed"):
                continue  # S273: the Pact of Demise defeats that target anyway
            uid, via, tgt = str(g.get("unit")), str(g.get("through")), str(g.get("target"))
            u = units.get(uid)
            if not u or (u.get("exhausted") and not u.get("active")) or (uid, via, tgt) in seen:
                continue
            seen.add((uid, via, tgt))
            n = g.get("n") or 1
            how = {"now": "now", "move": "after a move", "charge": "after a charge"}.get(str(g.get("via")), "now")
            how += _move_to_words(g)
            out.append(
                (
                    (uid, via, tgt),
                    None,
                    f"NOTE (play): {uid} can attack {tgt} through {via} with {g['skill']} ({how}): {_num(n)} attack"
                    f"{'s' if n != 1 else ''} with {uid}'s profile, {_kill_words(g)}, mean {_num(g.get('mean') or 0)} "
                    f"dmg, worth {_num(g.get('worth'))}"
                    + (
                        f" (carrier: swing {_num(g['swing'])})"
                        if g.get("carrier") and g.get("swing") is not None
                        else ""
                    )
                    + f"; {via} makes the attack, so a retaliation answers {via}, not {uid}",
                )
            )
        # one step away: the Lua side's me.spirit_master rows (AB.proxy_skill_rows: the engine's own within-6"-with-
        # line-of-effect verdict, APSkills.spirit_proxy_ok, and whether one move of the master makes it, with 1 AP
        # left), for an engaged Spirit the master is not yet in reach of (a row BEST SHOTS cannot list yet)
        for f in me.get("spirit_master") or []:
            if not isinstance(f, dict) or f.get("within") or not f.get("one_move"):
                continue
            mid, sid = str(f.get("master")), str(f.get("spirit"))
            m_, sp = units.get(mid), units.get(sid)
            if not m_ or not sp or (m_.get("exhausted") and not m_.get("active")) or not sp.get("engaged"):
                continue
            foes = sp.get("engaged_with")
            out.append(
                (
                    (mid, sid, "move"),
                    None,
                    f'NOTE (play): one move of {mid} brings {sid} ({sp.get("card")}, engaged'
                    + (f" with {_join(foes)}" if foes else "")
                    + f') within Spirit Master\'s 6" with line of effect ({_num(f.get("rim"))}" rim to rim now), with 1 '
                    f"AP left: one attack through {sid} with {mid}'s profile; {sid} makes the attack, so a retaliation "
                    f"answers {sid}, not {mid}",
                )
            )
        return out

    def _hint_heal_burst(self, d: dict, v: dict) -> list | None:
        """heal_burst (play): the seat's Legacy has Essence Burst (me.legacy skills), a heal spell in hand
        (heals_on_cast: tagged `heal` and its text heals, a channel or swift, not one the opponent chooses) is payable
        now (echo, or Soul Sacrifice health in the Seeker's own activation), and a wounded own unit is engaged with enemies: the
        engaged enemies the burst (the spell's printed cost) would defeat (their health at or below it, before their
        reductions); a spell that hurts another ally first ("Another ally recovers") names the ally it can take 1
        from. At the seat's own unit menu or a quiet-point swift window."""
        if v.get("phase") != "action" or not (self._own_menu(d) or d.get("type") == "proactive_swift_window"):
            return None
        me = v.get("me") or {}
        lg = me.get("legacy") or {}
        if not any((x.get("name") if isinstance(x, dict) else x) == "Essence Burst" for x in lg.get("skills") or []):
            return None
        echo = me.get("echo") or 0
        own = self._own_units(v)
        sk = next((u for u in own if u.get("seeker")), None)
        soul = bool(sk and sk.get("active") and "Soul Sacrifice" in str(sk.get("skills") or ""))
        spells = []
        for c in me.get("hand") or []:
            name, cost = str(c.get("card")), c.get("cost")
            # a spell that heals (its text, not the `heal` tag alone: heals_on_cast)
            if c.get("type") not in ("channel", "swift") or not heals_on_cast(name) or not _number(cost):
                continue
            if c.get("type") == "channel" and not self._own_menu(d):
                continue
            if cost <= echo or (soul and (sk.get("hp") or 0) > cost):
                spells.append((name, cost))
        if not spells:
            return []
        pairs, approx = self._engaged_pairs(v)
        rows = {str(u.get("id")): u for u in own}
        out = []
        for name, cost in sorted(set(spells)):
            needs_other = "Another ally recovers" in card_text_of(name)
            for uid, enemies in sorted(pairs.items()):
                u = rows.get(uid)
                if not u or not self._owned(u) or not enemies or not (0 < (u.get("hp") or 0) < (u.get("max_hp") or 0)):
                    continue
                dead = [e for e in enemies if 0 < (e.get("hp") or 0) <= cost]
                if not dead:
                    continue
                src = ""
                if needs_other:
                    others = sorted(
                        (x for x in own if str(x.get("id")) != uid and (x.get("hp") or 0) > 1 and self._owned(x)),
                        key=lambda x: -(x.get("hp") or 0),
                    )
                    if not others:
                        continue
                    o = others[0]
                    src = f"; it takes the damage from another ally first: 1 from {o.get('id')} ({_num(o['hp'])} -> {_num(o['hp'] - 1)})"
                kills = ", ".join(
                    f"{e.get('id')} (hp {_num(e.get('hp'))}"
                    + (f", +{w[1]}" if (w := self._worth(e)) and w[0] == "you" else "")
                    + (", relic carrier" if e.get("carrier") else "")
                    + ")"
                    for e in dead
                )
                out.append(
                    (
                        (name, uid),
                        None,
                        f"NOTE (play): {name} ({_num(cost)}) heals {uid} (hp {_num(u['hp'])}/{_num(u['max_hp'])}), "
                        f"engaged with {', '.join(str(e.get('id')) for e in enemies)}"
                        + (" (engaged by distance: the view names no pairs)" if approx else "")
                        + f": Essence Burst then deals {_num(cost)} to one of them, which defeats {kills} (before its "
                        f"reductions){src}",
                    )
                )
        return out

    def _hint_pact_line(self, d: dict, v: dict) -> list | None:
        """pact_line (play): a payable channel in hand that defeats a non-Seeker ally you own and an enemy of its rank or
        lower engaged with it (its card text: "Defeat a non-Seeker ally you own and an enemy", Pact of Demise), at the
        seat's own unit menu, where the pair is worth it: the enemy carries a relic (its owner -10, the husk where it
        stood), or the ally is a Spirit and the seat's Legacy has Last Wail (a defeated Spirit takes one action of up to
        2 AP first, docs/decisions.md: every defeat, Pact included). States both defeats' mastery and the Spirit's best
        shot now (BEST SHOTS / GAINS). Fix round 4 (h3p_s6): an own ally that carries a relic costs this seat 10 too
        (and leaves a husk either side may claim), counted in the net."""
        if v.get("phase") != "action" or not self._own_menu(d):
            return None
        me = v.get("me") or {}
        echo = me.get("echo") or 0
        cards = [
            (str(c.get("card")), c.get("cost"))
            for c in me.get("hand") or []
            if c.get("type") == "channel"
            and _number(c.get("cost"))
            and c["cost"] <= echo
            and re.match(r"Defeat a non-Seeker ally you own and an enemy", card_text_of(str(c.get("card"))))
        ]
        if not cards:
            return []
        wail = any(
            (x.get("name") if isinstance(x, dict) else x) == "Last Wail"
            for x in (me.get("legacy") or {}).get("skills") or []
        )
        shots = list((me.get("best_shots") or {}).get("shots") or []) + list(me.get("gains") or [])
        rc = v.get("race") if isinstance(v.get("race"), dict) else {}
        theirs = {str(c.get("target")): c for c in (rc.get("me") or {}).get("carriers") or [] if isinstance(c, dict)}
        ours = {str(c.get("target")): c for c in (rc.get("opp") or {}).get("carriers") or [] if isinstance(c, dict)}
        pairs, approx = self._engaged_pairs(v)
        rows = {str(u.get("id")): u for u in self._own_units(v)}
        out = []
        name, cost = cards[0]
        for uid, enemies in sorted(pairs.items()):
            x = rows.get(uid)
            if not x or x.get("seeker") or not self._owned(x):  # an ally the seat OWNS (not one it only controls)
                continue
            spirit = "Spirit" in (x.get("traits") or []) and wail
            for e in enemies:
                if (w_ := self._worth(e)) and w_[0] == "enemy":
                    continue  # a unit of this seat's under the enemy's control is no enemy of it
                rx, re_ = self._rank(x), self._rank(e)
                if rx is None or re_ is None or re_ > rx:
                    continue
                if not (e.get("carrier") or spirit):
                    continue
                wx, we = self._worth(x), self._worth(e)
                give = wx[1] if wx and wx[0] == "enemy" else 0
                get = we[1] if we and we[0] == "you" else 0
                parts = [f"you +{get}, the enemy +{give}"]
                net = get - give
                # fix round 5 (review s4 F2): a carrier's loss is floored at 0 (combat.lua: mastery never below 0),
                # in the engine's order (spells.lua pact_of_demise: the ally's defeat first, then the enemy's): this
                # seat loses at most its mastery now; the enemy at most its mastery after the ally's defeat gave it
                # `give`. Without both totals in the view: the loss the row's own words say.
                mine_m, opp_m = (v.get("me") or {}).get("mastery"), (v.get("opp") or {}).get("mastery")
                if e.get("carrier"):
                    pen = self._carrier_penalty(e)
                    lost = min(pen, max(0, opp_m + give)) if _number(opp_m) else self._carrier_loss(e)
                    net += lost
                    c = theirs.get(str(e.get("id")))
                    m = re.search(r"a husk at \([^)]*\)", str((c or {}).get("text") or ""))
                    parts.append(
                        f"{e.get('id')} carries a relic: the enemy -{lost}"
                        + (f" ({pen}, never below 0)" if lost < pen else "")
                        + f", {m.group(0) if m else 'a husk'} where it stood"
                    )
                if x.get("carrier"):
                    # fix round 4 (h3p_s6): the own carrier's defeat costs this seat 10 too, and its husk is the
                    # enemy's to claim as much as yours
                    pen = self._carrier_penalty(x)
                    lost = min(pen, max(0, mine_m)) if _number(mine_m) else self._carrier_loss(x)
                    net -= lost
                    c = ours.get(uid)
                    m = re.search(r"a husk at \([^)]*\)", str((c or {}).get("text") or ""))
                    # fix round 5 (review s4 D7): a Spirit's Last Wail action comes first, so its husk lies where
                    # that action ends
                    if spirit:
                        at = re.search(r"\([^)]*\)", m.group(0)) if m else None
                        husk = "a husk where its Last Wail action ends" + (
                            f" (it stands at {at.group(0)} now)" if at else ""
                        )
                    else:
                        husk = f"{m.group(0) if m else 'a husk'} where it stood"
                    parts.append(
                        f"{uid} carries a relic: you -{lost}"
                        + (f" ({pen}, never below 0)" if lost < pen else "")
                        + f", {husk}, for the enemy to claim too"
                    )
                parts.append(f"net {'+' if net >= 0 else ''}{net} for you")
                if spirit:
                    # (fix round, view_verify A3: never the pair's own enemy, which the Pact defeats anyway)
                    best = sorted(
                        (
                            s
                            for s in shots
                            if isinstance(s, dict)
                            and str(s.get("unit")) == uid
                            and s.get("target")
                            and str(s.get("target")) != str(e.get("id"))
                        ),
                        key=lambda s: -(s.get("ev") or 0),
                    )
                    act = (
                        f"; {uid} acts once first (Last Wail, up to 2 AP): attack {best[0]['target']}, "
                        f"{_kill_words(best[0])}"
                        if best
                        else f"; {uid} acts once first (Last Wail, up to 2 AP)"
                    )
                else:
                    act = ""
                out.append(
                    (
                        (uid, str(e.get("id"))),
                        None,
                        f"NOTE (play): {name} ({_num(cost)}) on {uid} and {e.get('id')} (engaged"
                        + (" by distance" if approx else "")
                        + f"): both defeated; {'; '.join(parts)}{act}",
                    )
                )
        return out

    @staticmethod
    def _clock_end(ck: dict) -> tuple[str | None, int | None]:
        """(first_short, the round of the Refresh that ends the game) as the clock line reads them: the seat short
        first (`me` / `opp`) at its own short Refresh, both at `both_short_round`; (None, None) without one."""
        first = ck.get("first_short")
        r = (
            (ck.get("me") or {}).get("short_round")
            if first == "me"
            else (ck.get("opp") or {}).get("short_round")
            if first == "opp"
            else ck.get("both_short_round")
            if first == "both"
            else None
        )
        return (first, r) if isinstance(r, int) else (None, None)

    @staticmethod
    def _clock_first_text(ck: dict, m, o, hint: bool = False) -> str | None:
        """Who comes up short first, the clock line's own words (Core._clock_line). `hint`: the hints' form, which
        stands alone (no DECK CLOCK header beside it): a Refresh lost by the seat short first is lost unless an End
        Phase before it ends the game (40 or more and ahead), the rule _deck_end_result applies."""
        first = ck.get("first_short")
        if first == "me":
            return f"you come up short first, {ck.get('margin_rounds')} Refresh(es) before the enemy: that Refresh " + (
                "loses unless an End Phase before it ends the game (40 or more and ahead)"
                if hint
                else "loses, whatever the mastery"
            )
        if first == "opp":
            return f"the enemy comes up short first, {ck.get('margin_rounds')} Refresh(es) before you"
        if first == "both" and ck.get("both_short_round"):
            return (
                f"BOTH short at the R{ck['both_short_round']} Refresh: {BOTH_SHORT_RULE} (mastery now: you {_num(m)}, "
                f"enemy {_num(o)})"
            )
        return None

    @staticmethod
    def _deck_end_result(first: str, m, o, win) -> str:
        """This seat's result at the end of the last round's End Phase, then that Refresh: 40 or more and ahead wins
        at the End Phase (Relic victory is checked there); else the seat short first loses at the Refresh (the clock
        line's rule), and both short: more mastery wins, equal is a draw (BOTH_SHORT_RULE)."""
        if max(m, o) >= win and m != o:
            return "you win" if m > o else "you lose"
        if first == "me":
            return "you lose"
        if first == "opp":
            return "you win"
        return "you win" if m > o else "a draw" if m == o else "you lose"

    def _play_line(self, d: dict, v: dict, lines: dict) -> str | None:
        """S174: PLAY_LINE (a) in the first reply of a round that is not setup or a reaction prompt, (b) at the seat's
        unit action menu while it has not attacked this round (the Lua side's `me.last_attack_round`) and GAINS lists
        an attack or a claim, once per activation.
        S175 (anti-passivity round 2): (b) whenever a legal attack exists (BEST SHOTS lists one; GAINS listing a claim
        still counts), and the line carries a second sentence by the deck-end standing (PLAY_BEHIND / PLAY_AHEAD)."""
        if d.get("status") != "decision" or str(v.get("phase") or "") == "setup":
            return None
        ty = str(d.get("type") or "")
        if ty.startswith("turn:placement") or ty in DEFER_AT or self._out_of_turn(d):
            return None
        rnd = v.get("round")
        if rnd is not None and rnd != self.play_round:
            self.play_round = rnd
            if ty == "action_choose_action":
                self.play_key = (rnd, d.get("unit"))
            return self._play_text(v)
        if (
            ty == "action_choose_action"
            and d.get("unit_mine", True)
            and (("gains" in lines and self.gains_live) or self._shot_texts(self.best_shots, live=True))
        ):
            key = (rnd, d.get("unit"))
            if not self._attacked_this_round(rnd) and key != self.play_key:
                self.play_key = key
                return self._play_text(v)
        return None

    @staticmethod
    def _clock_favours(v: dict | None) -> bool:
        """S292 (G22, owner's ruling 2026-12-24): outside setup, the deck clock has the opponent come up short first
        and this seat is not behind on mastery."""
        if not isinstance(v, dict) or v.get("phase") == "setup":
            return False
        ck = v.get("clock") if isinstance(v.get("clock"), dict) else {}
        m, o = (v.get("me") or {}).get("mastery"), (v.get("opp") or {}).get("mastery")
        return ck.get("first_short") == "opp" and _number(m) and _number(o) and m >= o

    @staticmethod
    def _enemy_reach_now(v: dict | None) -> float | None:
        """S310 (triage5, g008p1: the hold line went on while the enemy shot the seat's units down): the enemy's
        mastery this round on what the race shows, an upper bound: its total with every claim it can make after moves
        (the Lua `after_moves` / `after_claims`), plus the worth of each of the seat's units (its carriers and the
        defeats the race lists) that an enemy unit can attack this round. None with no race in the view."""
        rc = v.get("race") if isinstance(v, dict) else None
        if not (isinstance(rc, dict) and isinstance(rc.get("opp"), dict)):
            return None
        r = rc["opp"]
        m = r.get("mastery", (v.get("opp") or {}).get("mastery"))
        base = m if _number(m) else 0
        for k in ("after_claims", "after_moves"):
            x = r.get(k)
            if isinstance(x, dict) and _number(x.get("mastery")):
                base = max(base, x["mastery"])
        worth: dict = {}
        for k in ("carriers", "defeats"):
            for e in r.get(k) or []:
                if isinstance(e, dict) and e.get("by") and _number(e.get("worth")):
                    t = str(e.get("target"))
                    worth[t] = max(worth.get(t, 0), e["worth"])
        return base + sum(worth.values())

    @classmethod
    def _clock_holds(cls, v: dict | None) -> bool:
        """S292 (G22, owner's ruling 2026-12-24): the deck clock has the opponent come up short first and this seat is
        not behind on mastery (holding and denying wins at that Refresh); S310 (triage5): and the enemy cannot reach
        the win total this round on what the race shows (Core._enemy_reach_now): an End Phase at 40 or more and ahead
        comes before that Refresh (the RACE line's "the enemy's loss unless it reaches 40 and leads ... before it")."""
        if not cls._clock_favours(v):
            return False
        reach = cls._enemy_reach_now(v)
        return not (reach is not None and reach >= ((v or {}).get("win_at") or WIN_AT))

    def _play_text(self, v: dict) -> str:
        """S175: PLAY_LINE and the sentence of the deck-end standing: PLAY_AHEAD when the seat wins there as things
        stand (the Lua side's me.standing; without it, the mastery totals now), else PLAY_BEHIND."""
        me, op = v.get("me") or {}, v.get("opp") or {}
        m, o = me.get("mastery"), op.get("mastery")
        if self._clock_favours(v):
            r = (v["clock"].get("opp") or {}).get("short_round")
            at = f"the R{r} Refresh" if r else "the Refresh it comes up short at"
            if self._clock_holds(v):
                # S292 (G22, owner's ruling 2026-12-24): the deck clock runs the OPPONENT out first and the seat is not
                # behind: it is not told to take risks or never to wait; holding and denying wins at that Refresh
                return PLAY_HOLD.format(at=at)
            # S310 (triage5, g008p1): the clock favours the seat, but the enemy can reach the win total this round
            return f"{PLAY_LINE}. " + PLAY_HOLD_NOT.format(
                at=at, win=_num(v.get("win_at") or WIN_AT), n=_num(self._enemy_reach_now(v))
            )
        res = self.standing
        if res is None and isinstance(m, int | float) and isinstance(o, int | float):
            res = "you win" if m > o else "a draw" if m == o else "you lose"
        if res == "you win" and _number(m) and _number(o) and m < o:
            # S313 (P2): PLAY_AHEAD assumes a mastery lead
            ck = v.get("clock") if isinstance(v.get("clock"), dict) else {}
            r = (ck.get("opp") or {}).get("short_round")
            return f"{PLAY_LINE}. " + PLAY_CLOCK_BEHIND.format(
                at=f" (R{r})" if r else "", win=_num(v.get("win_at") or WIN_AT)
            )
        return f"{PLAY_LINE}. {PLAY_AHEAD if res == 'you win' else PLAY_BEHIND}"

    def _attacked_this_round(self, rnd=None) -> bool:
        """S175: the seat's units attacked this round: the last view's attack record (me.last_attack_round), or an
        attack or a charge this seat sent since that view (`attack_sent_round`)."""
        rnd = self.round_now if rnd is None else rnd
        return rnd is not None and (self.last_attack_round == rnd or self.attack_sent_round == rnd)

    def _last_unit(self, d: dict) -> bool:
        """S175: the menu's unit is the seat's last unit not yet activated this round (the last view: every other own
        unit exhausted)."""
        uid = str(d.get("unit") or "")
        if not uid or not self.units_now:
            return False
        return not any(
            str(k).startswith("M") and k != uid and not u.get("exhausted") and not u.get("active")
            for k, u in self.units_now.items()
        )

    def _passive_stop(self, d: dict, units: list | None = None) -> str | None:
        """S175 (anti-passivity round 2; the owner: "The bot is supposed to play, even if its highly likely it will
        loose"): the stop of a plain 'end all', or of a plain 'end' of the seat's last unit not yet activated, once a
        round, while the seat has made no attack this round and BEST SHOTS lists a legal attack (`units`: the units
        it may name; None: every unit not ended). The facts: the BEST SHOTS entries. '!' sends the step."""
        rnd = d.get("round", self.round_now)
        if rnd is None or self.passive_stop_round == rnd or self._attacked_this_round(rnd) or self._won_now():
            return None
        if self._clock_holds(getattr(self, "view_now", None)):
            return None  # S292 (G22): "waiting turns nothing" is not said to a seat the deck clock favours
        if self.facts_dec != d.get("id"):
            # S178 round 6 (LIVE05 D43: after a plan's move, its 'end' quoted the BEST SHOTS of the view shown before
            # the move): the shots are facts of the decision they were read for; a later decision of the plan has not
            # been read, so they are not stated for it
            return None
        skip = set(self._ended)
        for uid, u in self.units_now.items():
            if str(uid).startswith("M") and u.get("exhausted") and not u.get("active") and uid != d.get("unit"):
                skip.add(str(uid))
        # S313 (P11, g004p1: a 0% charge pushed while its own option said it gave up the deny of the enemy's winning
        # claim): a shot whose menu option says the unit no longer denies or claims a husk from there is left out
        deny = {
            (str(d.get("unit")), str(o.get("target")), str(o.get("kind")))
            for o in d.get("options") or []
            if isinstance(o, dict) and "no longer denies" in f"{o.get('label') or ''} {o.get('text') or ''}"
        }
        bs = self.best_shots
        if deny and isinstance(bs, dict) and isinstance(bs.get("shots"), list):
            bs = dict(
                bs,
                shots=[
                    g
                    for g in bs["shots"]
                    if not (
                        isinstance(g, dict)
                        and (
                            str(g.get("unit")),
                            str(g.get("target")),
                            "charge" if g.get("via") == "charge" else "attack",
                        )
                        in deny
                    )
                ],
            )
        shots = [s for s in self._shot_texts(bs, skip, live=True) if units is None or s.split(" ", 1)[0] in units]
        if not shots:
            return None
        self.passive_stop_round = rnd
        return (
            "no attack by your units this round, and attacks are legal: BEST SHOTS: "
            + " | ".join(shots)
            + ". Low odds are not a reason to pass: dice, a new card or an enemy mistake can turn an attack; waiting "
            "turns nothing. This stop comes once a round"
        )

    def _reach_leg_ap(self, d: dict, unit, tgt_id: str, force: bool, step: dict) -> tuple[str, str | None]:
        """Faults of runs 10-11 (item 14, b11p_s27 row 94: ['activate M1', 'move to reach E5 melee', 'skill Onslaught on
        E5'] spent the free Dash leg and a paid second leg, then Onslaught (2 AP) was not legal with 1 AP left): the AP
        of a 'move to reach' with two legs (the free Dash leg 0, the second a move: Config.AP_COST_MOVE) and the AP left
        after it, said before it is sent; with a later step of this plan (before its 'end') whose cost is known (the
        menu's own AP for a skill; Config's for an attack, charge, move or shift) and the sum over the AP the unit has,
        the step is stopped with nothing sent ('!' sends it). (" ...", None) or ("", the stop)."""
        ap = d.get("ap")
        if not _number(ap):
            return "", None
        move = AP_COSTS["move"]
        left = ap - move
        txt = f"; the free (Dash) leg 0 AP, then a move {_num(move)} AP: {_num(ap)} AP -> {_num(left)} left"
        need = []
        for s in self._plan_after or []:
            if not isinstance(s, str):
                break
            t = s.strip().rstrip("!").strip()
            low = t.lower()
            if re.match(r"^(?:end|done|activate)\b", low):
                break
            cost = None
            ms = re.match(r"^skill\s+(.+?)(?:\s+(?:on\s+)?(?:[me]\d+|\d+(?:\.\d+)?\s*,).*)?$", low)
            if ms:
                o = next(
                    (
                        o
                        for o in d.get("options") or []
                        if o.get("kind") == "skill" and str(o.get("skill") or "").lower() == ms.group(1).strip()
                    ),
                    None,
                )
                cost = o.get("ap") if o else None
            else:
                mk = re.match(r"^(attack|charge|move|shift)\b", low)
                cost = AP_COSTS.get(mk.group(1)) if mk else None
            if _number(cost) and cost > 0:
                need.append((t, cost))
        total = move + sum(c for _, c in need)
        if force or not need or total <= ap:
            return txt, None
        again = f"move to reach {tgt_id}" + (f" {step['kind']}" if step.get("kind") else "")
        steps = "; ".join(f"'{t}' needs {_num(c)} AP" for t, c in need)
        return "", (
            f"'{again}' takes the free (Dash) leg (0 AP) and then a move ({_num(move)} AP): {unit} would have "
            f"{_num(left)} AP left of {_num(ap)}; {steps}: {_num(total)} AP in all (nothing was sent: {unit} keeps its "
            f"AP and its free move; '{again}!' sends it)"
        )

    EVENT_CAP = 25
    # faults of runs 10-11 (5a, 13) and its fix round (review: every key line was kept, so 70 lines, 60 of them naming
    # M1, showed 61): past EVENT_CAP lines, the lines kept first, by rank (Core._event_rank)
    KEY_EVENT = re.compile(r"\bdefeat|\bremoved\b|\bclaim|\brelic\b|\bmastery\b|\bLast Wail\b|\bhusk_\d", re.I)
    OWN_UNIT = re.compile(r"\b[Mm]\d+\b")
    EVENT_RANKS = (
        "defeats, claims, relics and mastery",
        "your bridge notes '(...)'",
        "your units' and your own lines",
        "the others",
    )

    def _event_rank(self, s: str) -> int:
        """Faults of runs 10-11 (5a, 13) and its fix round: the rank of an event line when they are cut (0 kept first):
        0 a defeat, a claim, a relic or a mastery change (an enemy answer line "[OPP] ..." only for those: its attack
        and move lines repeat the roll lines); 1 this seat's own bridge note "(...)" ("(place at 3,4)", "(move to reach
        ...: ... AP)"); 2 a line about this seat's own units (by id, or by card in a roll or cast line) or this seat's
        own action; 3 any other."""
        if s.startswith("[OPP]"):
            return 0 if re.search(r"\b(?:claim|relic|defeat)", s, re.I) else 3
        if s.startswith("("):
            return 1
        if self.KEY_EVENT.search(s):
            return 0
        if self.OWN_UNIT.search(s):
            return 2
        if self.seat in SEAT_WORDS and re.match(rf"^(?:\[\w+\] )?{SEAT_WORDS[self.seat][0]}\b", s):
            return 2
        if any(
            f"vs {c} " in s or f"vs {c}." in s or f" on {c}." in s or f"free-hits {c} " in s
            for c in self.own_cards_seen
        ):
            return 2
        return 3

    def _event_lines(self, d: dict | None = None) -> list:
        """The events of this reply; a bridge fact line "(...)" said twice in one reply is said once (round 16,
        review13b F16: "(place at ...)" twice, the place check and the step both made it). Faults of runs 10-11 (5a,
        13: the last 25 only, the answered attack's roll and two defeats cut with no mark) and its fix round (the cap
        was no cap: every key line was kept): past EVENT_CAP lines, EVENT_CAP are kept, by rank (Core._event_rank) and
        within a rank the latest first, shown in their order; what is left out is counted on a first line, and 'state
        events' lists them all (Core.events_all). `d`: the decision shown below, for the terrain skip line (A3)."""
        out, seen = [], set()
        for e in self.events:
            s = str(e)
            if s.startswith("(") and s in seen:
                continue
            seen.add(s)
            out.append(self._skip_terrain_line(e, d))
        self.events_all = list(out)
        if len(out) <= self.EVENT_CAP:
            return out
        ranks = [self._event_rank(str(e)) for e in out]
        keep: set = set()
        for rank in range(len(self.EVENT_RANKS)):
            for i in range(len(out) - 1, -1, -1):
                if len(keep) >= self.EVENT_CAP:
                    break
                if ranks[i] == rank:
                    keep.add(i)
        cut = len(out) - len(keep)
        return [
            f"({cut} of these {len(out)} event lines not shown ({len(keep)} kept, chosen in this order, the latest "
            f"first within each: {'; '.join(self.EVENT_RANKS)}): 'state events' lists them all)"
        ] + [e for i, e in enumerate(out) if i in keep]

    SKIP_ASK = "answer 'skip terrain' to confirm, or place a piece to continue"

    @classmethod
    def _skip_terrain_line(cls, e, d: dict | None):
        """Faults of runs 10-11 (8, l11p_s30 row 18: "answer 'skip terrain' to confirm" while the option was not
        listed: a piece of the seat's fits, lua AB placement options): the answer is invited only when the decision
        below lists it."""
        if not isinstance(e, str) or cls.SKIP_ASK not in e:
            return e
        labels = [str(o.get("label")) for o in (d or {}).get("options") or [] if isinstance(o, dict)]
        if "skip terrain" in labels:
            return e
        if d is None:
            return e.replace(
                cls.SKIP_ASK,
                "answer 'skip terrain' to confirm when it is listed (only when no piece of yours fits), or place a "
                "piece to continue",
            )
        return e.replace(
            cls.SKIP_ASK,
            "'skip terrain' is not listed: a piece of yours still fits, so place a piece to continue (the skip is "
            "listed only when none fits)",
        )

    def _round_turn(self, v: dict) -> str | None:
        """Round 16 (review13c G9: 'end all!' crossed into R5 and the R4 end phase passed with no line): the first view
        of a new round, when this seat's last view was in an earlier one, says so in one line: the mastery then and now,
        the husks used up since, the cards in hand now that were not then (own hand only). Facts of the two views."""
        rnd = v.get("round")
        me, op = v.get("me") or {}, v.get("opp") or {}
        hand = [str(c.get("card")) for c in me.get("hand") or []] if "hand" in me else None
        prev, ps, ph, pu = self.render_round, self.render_score, self.render_hand, self.render_used
        self.render_round, self.render_score = rnd, (me.get("mastery"), op.get("mastery"))
        self.render_hand, self.render_used = hand, dict(self.husks_used)
        if not (isinstance(rnd, int) and isinstance(prev, int) and rnd > prev):
            return None
        bits = []
        if ps and None not in ps and None not in self.render_score:
            bits.append(
                f"mastery you {_num(ps[0])} -> {_num(self.render_score[0])}, enemy {_num(ps[1])} -> "
                f"{_num(self.render_score[1])}"
            )
        new_used = [f"{h}" + (f" ({b})" if b else "") for h, b in self.husks_used.items() if h not in pu]
        bits.append("relics claimed since: " + ", ".join(new_used) if new_used else "no relic claimed since")
        if hand is not None and ph is not None:
            left = list(ph)
            drawn = []
            for c in hand:
                if c in left:
                    left.remove(c)
                else:
                    drawn.append(c)
            bits.append("in your hand now, not at your last view: " + (", ".join(drawn) if drawn else "none"))
        span = f"R{prev}'s end phase" if rnd == prev + 1 else f"rounds {prev} to {rnd - 1}"
        return f"=== ROUND {rnd} (since your last view {span} passed: " + "; ".join(bits) + ") ==="

    def _deck_end_delta(self, line: str) -> str | None:
        """Round 15 (review12b-d: DECK END the largest line kind, reprinted with one part changed): the whole line
        at a round's first view, then only the parts that changed (the bracket with its rounds left stays); nothing
        when nothing changed. A full state has it whole."""
        head, _, body = line.partition(": ")
        parts = body.split(" | ")
        was = self.deck_end_parts
        key = self.deck_end_key
        if key is not None and was and was[0] == self.round_now and len(was) > 3 and was[3] == key:
            return None  # the Lua side's deck_end_key: the block's facts are unchanged
        self.deck_end_parts = [self.round_now, head, parts, key]
        if not was or was[0] != self.round_now or was[1] != head:
            return line
        new = [p for p in parts if p not in was[2]]
        if not new:
            return None
        if len(new) == len(parts):
            return line
        return f"{head}: " + " | ".join(new) + f" (the other {len(parts) - len(new)} parts: as before)"

    def _roster_delta(self, lines: dict) -> str | None:
        """Round 14 (review11d section 10: ENEMIES / YOURS a third exact repeats): the whole roster at a round's first
        view, later only the units whose hp, position or flags changed (a full state has them all)."""
        if self.roster_round != self.round_now or not any(k.startswith("ro:") for k in self.last):
            self.roster_round = self.round_now
            return lines["roster"]
        ch = [k for k in lines if k.startswith("ro:") and self.last.get(k) != lines[k]]
        if not ch:
            return None
        en = [lines[k] for k in ch if k[3:].startswith("E")]
        my = [lines[k] for k in ch if k[3:].startswith("M")]
        return (
            "ENEMIES: "
            + ("; ".join(en) or "as before")
            + " | YOURS: "
            + ("; ".join(my) or "as before")
            + " (units not named: as in your last reply)"
        )

    def _husks_delta(self, lines: dict) -> str | None:
        """Round 14: the husks whose facts changed (or the used-up list), the others said to be as before."""
        ids = [k[3:] for k in lines if k.startswith("hh:")]
        ch = [i for i in ids if self.last.get("hk:" + i) != lines["hk:" + i]]
        used_now = lines["husks"].split("claimed, used up: ", 1)[1] if "claimed, used up: " in lines["husks"] else ""
        used_was = str(self.last.get("husks") or "")
        used_was = used_was.split("claimed, used up: ", 1)[1] if "claimed, used up: " in used_was else ""
        if not ch and used_now == used_was:
            return None
        if "husks" not in self.last or (len(ch) == len(ids) and used_now == used_was):
            return lines["husks"]
        parts = [lines["hh:" + i] for i in ch]
        if used_now and used_now != used_was:
            parts.append("claimed, used up: " + used_now)
        rest = len(ids) - len(ch)
        return "HUSKS: " + " | ".join(parts) + (f" (the other {rest} open: as before)" if rest else "")

    def _carriers_delta(self, lines: dict) -> str:
        """Round 14: the carriers whose facts changed; one whose only change is who can attack it this round shows that
        clause alone."""
        ids = [k[3:] for k in lines if k.startswith("cc:")]
        if not any(k.startswith("ck:") for k in self.last):
            return lines["carriers"]
        tail = re.compile(r";\s*((?:not )?attackable this round[^;|]*)$")
        parts = []
        for i in ids:
            if self.last.get("ck:" + i) == lines["ck:" + i]:
                continue
            new, old = lines["cc:" + i], str(self.last.get("cc:" + i) or "")
            mt, mo = tail.search(new), tail.search(old)
            same_spot = CARRIER_SPOT.findall(new) == CARRIER_SPOT.findall(old)
            if (
                mt
                and mo
                and same_spot
                and CARRIER_SHAPE.sub("", new[: mt.start()]) == CARRIER_SHAPE.sub("", old[: mo.start()])
            ):
                parts.append(f"{i} carrier: {mt.group(1)}")
            else:
                parts.append(new)
        gone = [k[3:] for k in self.last if k.startswith("cc:") and k not in lines]
        if gone:
            parts.append("no longer carriers: " + ", ".join(gone))
        rest = len(ids) - sum(1 for i in ids if self.last.get("ck:" + i) != lines["ck:" + i])
        return "CARRIERS: " + " | ".join(parts) + (f" (the other {rest}: as before)" if rest and parts else "")

    def _hand_line(self, full: bool) -> str:
        """Round 13 (review10a/b efficiency: the same card texts in every HAND line): each card's text the first time
        a HAND line shows it this game (and in a full state); later only its name, type and cost ('rules <card>'
        gives the text again)."""
        hand = self.hand_now or []
        if not hand:
            return "HAND: empty"
        parts, cut = [], False
        for c in hand:
            name = str(c.get("card"))
            s = f"{name} ({c.get('type')}, {_num(c.get('cost'))})"
            if c.get("text") and (full or name not in self.text_seen):
                s += f": {c['text']}"
                self.text_seen.add(name)
            elif c.get("text"):
                cut = True
            parts.append(s)
        out = "HAND: " + "; ".join(parts)
        if cut and not self.texts_noted:
            self.texts_noted = True
            out += " (a card's text is shown the first time it is in your hand; 'rules <card>' repeats it)"
        return out

    def _quiet_line(self) -> str | None:
        """Round 12c: the swifts a silent quiet-point pass left uncast. Round 14 (review11c V1: named once a GAME hid
        three of four passes): every pass that involved a card not yet named this round."""
        new = self.orders.quiet_passed - self.quiet_shown
        if not new:
            return None
        self.quiet_shown |= new
        names = sorted({c for _, c in new}, key=str.lower)
        return (
            f"QUIET POINTS: castable then and passed for you: {', '.join(names)} ('swift <card> at quiet points' to be "
            "asked)"
        )

    def _changes(self) -> str:
        """Round 9 (review6 c18, c19): when a plan ends with the turn passed, the units whose stats changed (an item
        just equipped), the units gone, and the events of the plan (a reaction's result) in the same reply; the rest
        of the view comes with the next decision."""
        try:
            v = self._view(None)
        except Exception:  # noqa: BLE001 (a busy game: the next reply has it)
            v = {}
        out = []
        if v.get("units") is not None:
            lines = self._view_lines(v)
            self.facts_dec = None  # (round 6, D43) a view between decisions: no decision's facts
            gone = [k for k in self.last if k.startswith("u:") and k not in lines]
            if gone:
                out.append("GONE (defeated or removed): " + ", ".join(k[2:] for k in gone))
                for k in gone:
                    self.last.pop(k, None)
                    self.last.pop("s:" + k[2:], None)
            for k in lines:
                if k.startswith("u:") and self.last.get("s:" + k[2:]) != lines["s:" + k[2:]]:
                    out.append("STATS " + lines[k])
                    self.last[k], self.last["s:" + k[2:]] = lines[k], lines["s:" + k[2:]]
        if self.events:
            out.append("EVENTS:")
            out += ["  " + you_words(str(e), self.seat) for e in self._event_lines()]
            if getattr(self, "_ev_tap", None) is not None:
                self._ev_tap += list(self.events)  # S292 (D2): a folded wait's events, for the AFTER line
            self.events = []
        return "".join(x + "\n" for x in out)

    def _decides_text(self, st: dict) -> str:
        """A lethal hit, as facts (round 9, review6: no finality label): the mastery the defeat gives the other side
        (its total before and after) and the other total, and a relic carrier's 10 lost; never "decides the game"
        (nothing about a decision mid-round is exact: the game is decided by both totals at the end of the End Phase,
        and decisions remain before it)."""
        if not stake_lethal(st):
            return ""
        w = st.get("worth")
        if w is None or not self.score:
            return ""
        mine_m, opp_m, _ = self.score
        af = st.get("after") or {}
        if st.get("mine", True):
            opp_a = af.get("opp", opp_m + w)
            mine_a = af.get("me", mine_m - (10 if st.get("carrier") else 0))
            out = f", this defeat gives the enemy {_num(w)}: {_num(opp_m)} -> {_num(opp_a)}; you are on {_num(mine_m)}"
            if st.get("carrier"):
                out += f" and lose 10 with the relic: {_num(mine_m)} -> {_num(mine_a)}"
        else:
            mine_a = af.get("me", mine_m + w)
            opp_a = af.get("opp", opp_m - (10 if st.get("carrier") else 0))
            out = f", this defeat gives you {_num(w)}: {_num(mine_m)} -> {_num(mine_a)}; the enemy is on {_num(opp_m)}"
            if st.get("carrier"):
                out += f" and loses 10 with the relic: {_num(opp_m)} -> {_num(opp_a)}"
        return out

    @staticmethod
    def _after_reaction_text(st: dict) -> str:
        """Round 10 (review7 c4): the damage after the reaction this prompt offers, when the bridge computes it
        (Distract: the hit becomes a critical graze, 1 damage), as a fact."""
        ar = st.get("after_reaction")
        if not isinstance(ar, dict) or ar.get("damage") is None:
            return ""
        hp = ar.get("hp", st.get("hp"))
        out = f"; after {ar.get('name')}: {_num(ar['damage'])} damage (a critical graze) on hp {_num(hp)}"
        df = ar.get("damage_fist")
        # fix round 5 (the view builder's stakes.after_reaction.damage_fist / lethal_by_fist): Caldera's Fist resolves
        # after the reaction, on the damage left; the figure is the Lua's (the destroyed item's share off, then +2)
        fist = f"; with Caldera's Fist used then: {_num(df)} damage" if _number(df) else ""
        if ar.get("lethal_by_fist"):
            # the lethal is the Fist's: the reaction alone leaves the unit standing
            return out + f", it survives at {_num((hp or 0) - ar['damage'])}" + fist + ", LETHAL with Caldera's Fist"
        if ar.get("lethal"):
            return out + ", still LETHAL"
        tail = f", it survives at {_num((hp or 0) - ar['damage'])}"
        if fist:
            tail += fist + f", it survives at {_num((hp or 0) - df)}"
        return out + tail

    def _bid_card_note(self, o: dict, ty: str) -> str:
        """Round 10 (review7 d5 item 2): staging (or equipping) the card that is the seat's only highest-cost card in
        hand lowers its highest bid card: the new highest, as a fact."""
        if ty not in ("deploy_select", "deploy_equip_select") or not o.get("card") or not self.hand_costs:
            return ""
        card = str(o["card"])
        costs = [c for _, c in self.hand_costs]
        top = max(costs)
        mine = [c for n, c in self.hand_costs if n.lower() == card.lower()]
        if not mine or mine[0] < top or costs.count(top) > 1:
            return ""
        rest = list(self.hand_costs)
        rest.remove(next(x for x in rest if x[0].lower() == card.lower()))
        verb = "staging" if ty == "deploy_select" else "playing"
        if not rest:
            return f" [{verb} this leaves you no bid card (it is your last card)]"
        new = max(c for _, c in rest)
        return f" [{verb} this lowers your highest bid card from {_num(top)} to {_num(new)}]"

    FREE_PICK = re.compile(r"\bcast free\b|\bwithout spending echo\b", re.I)

    def _free_pick_decline_note(self, d: dict) -> str | None:
        """S310 (triage5, g009p1 lines 178-179: "3=decline" at "Rippling Potential -- which revealed spell is cast
        free?" undid the whole cast, echo 24 -> 24 and the card back on the menu, with no word): a target-walk pick of
        the spell a card casts free (its prompt says so) is asked before the cast is paid, and a decline there is no
        "cast nothing free": the walk aborts (phases.lua, a slot without decline_skips), so nothing is paid or resolves
        and the card stays in hand. Said at that prompt; a pick whose own words say what Cancel does is left alone."""
        if not prompt_key(d).startswith("action_select_spell_slot"):
            return None
        ask = str(d.get("prompt") or "")
        if not self.FREE_PICK.search(ask) or re.search(r"\bCancel\s*=", ask):
            return None
        if not any(str(o.get("label")).strip().lower() == "decline" for o in d.get("options") or []):
            return None
        card = d.get("about") or ask.split(" -- ")[0].strip()
        return (
            f"DECLINE: decline cancels the whole cast of {card}, not only the free spell: nothing is paid, nothing of "
            f"{card} resolves (nothing is searched or added to your hand), and {card} stays in your hand"
        )

    def _decision_text(self, d: dict, full_steps: bool = False) -> str:
        if d.get("status") == "over":
            w = d.get("winner")
            if d.get("switched"):
                # S-D: the player switched this TTS seat to the built-in bot (or ended the agent game in TTS): the
                # game may go on, but not for the agent, and no result is claimed
                return f"GAME OVER FOR YOU, no result claimed: {d.get('reason')}"
            if not w and not d.get("reason"):
                return f"GAME OVER: the result was not reported (round {d.get('round')})"
            if not w or w == "draw":
                won, who = "DRAW", "no winner"
            else:
                won = "?" if not self.seat else ("YOU WON" if w == self.seat else "YOU LOST")
                who = f"winner {w}"
            when = ""
            if d.get("reason") == "mastery" and d.get("round") is not None:
                # S256: docs/reference/game_rules.md 10, "Victory Conditions (checked at end of End Phase): ...
                # Mastery threshold: If any player has 40+ mastery -> game ends. Player with most mastery wins."
                when = f"; the totals were checked at the end of round {d.get('round')}'s End Phase"
            elif d.get("reason") == "relic_dominance":
                # S267 (J): endgame.lua's check 2, before the mastery check
                when = "; relic dominance: no husk was left and every equipped relic was on one side's units"
            return (
                f"GAME OVER: {won} ({who}, {d.get('reason')}, round {d.get('round')}, mastery {d.get('mastery')}"
                f"{when})"
            )
        if d.get("status") != "decision":
            if self._turn_passed:
                # round 18 (review15b R4: 12 second acts a game after the first act's 'end' passed the turn): what to
                # call next, said once in the reply that passed it
                return (
                    "STATUS: the turn passed (the opponent decides now): NEXT call wait_for_turn (CLI: wait); an act "
                    "before it is refused"
                )
            return self._waiting_status()
        opts = []
        all_opts = d.get("options") or []
        dup = self._dup_labels(d)
        for o in all_opts:
            if PLANNED.search(str(o.get("label"))):
                o["label"] = PLANNED.sub("target ", str(o["label"]))  # round 16 (E8): the bot's plan marker
            if len(all_opts) > 1 and str(o.get("label")).strip().lower() in DEAD_LABELS:
                continue  # round 14 (review11a Y9, review11c V16): the bot's dead fallback is no choice of the seat
            lab = str(o.get("label"))
            s = f"{o['code']}={lab}"
            if str(o.get("label")) in dup:
                # round 15 (review12b B3: "claim Boots of Celerity for M6" twice, husk_1 and husk_5): the option's
                # husk, else its place among the same labels
                hk = o.get("husk") or o.get("husk_id")
                s += f" at {hk}" if hk else f" (#{dup[str(o.get('label'))].index(o['code']) + 1} of that label)"
            if o.get("x") is not None:
                s += f"@({_num(o['x'])},{_num(o['z'])})"
            if o.get("ap") is not None:
                s += f" [{o['ap']}AP]"
            pr = o.get("price")
            if isinstance(pr, int | float) and not isinstance(pr, bool):
                # round 16 (review13b F8): a cast row's echo price as the engine will charge it, with its parts
                s += f" [{_num(pr)} echo" + (f": {o['price_why']}" if o.get("price_why") else "") + "]"
            if o.get("on_activation"):
                # round 16 (G1 / E5): the Lua row's fact; round 17 (review14d M12: "(on activation: on activation:
                # Hazardous 3 ...)"): its own "on activation:" is not said twice
                oa = re.sub(r"^\s*on activation:\s*", "", str(o["on_activation"]))
                s += f" (on activation: {oa})"
            s += self._bid_card_note(o, str(d.get("type")))
            s += self._runefold_channel_note(o, d)
            opts.append(s)
        head = f"DECISION #{self._shown_no(d)} {prompt_key(d)}" + (f" unit {d['unit']}" if d.get("unit") else "")
        head += f" ap left {d['ap']}" if d.get("ap") is not None else ""
        ty0 = prompt_key(d)
        help_line = PROMPT_HELP.get(ty0) or PROMPT_HELP.get(":".join(ty0.split(":")[:2]))
        if PROMPT_HELP_MORE.get(ty0) and PROMPT_HELP_MORE[ty0] not in self.help_seen:
            # S292 (H1): the syntax block moved out of the handbook, the first time its prompt appears
            self.help_seen.add(PROMPT_HELP_MORE[ty0])
            if help_line:
                # S292 fix round (C6: the plain help line came back at the next prompt of the type): it is said here
                self.help_seen.add(help_line)
            help_line = ((help_line + ". ") if help_line else "") + PROMPT_HELP_MORE[ty0]
        if d.get("prompt") and ty0 in LUA_WORDED:
            help_line = None  # round 15: the Lua side's PROMPT_WORDS say it (one ASKED text, not two)
        if help_line and not full_steps and help_line in self.help_seen:
            # efficiency pass (v43 player2: the same help sentence 57 times at the action menu, 34 at the unit choice):
            # a prompt type's fixed help once a game (a full state repeats it); the engine's own prompt words stay
            help_line = None
        elif help_line:
            self.help_seen.add(help_line)
        lines = [head]
        if help_line or d.get("prompt"):
            lines.append("ASKED: " + "; ".join(x for x in (help_line, d.get("prompt")) if x))
        if d.get("about") and d.get("type") != "action_choose_action":
            lines.append(f"ABOUT {d['about']}: {d.get('about_text') or ''}")
        dn = self._free_pick_decline_note(d)
        if dn:
            lines.append(dn)
        if d.get("context"):
            lines.append(f"CONTEXT: {d['context']}")
        st = d.get("stakes")
        if st and st.get("damage_prevented"):
            # round 12e: a window reopened for a hit already prevented (its note is in attacks_note): not lethal
            st = dict(st, lethal=False)
        if st:
            lines.append(
                "AT STAKE: "
                + f"{st.get('unit')} hp {_num(st.get('hp'))}, worth {_num(st.get('worth'))}"
                + (" RELIC carrier" if st.get("carrier") else "")
                + (" SEEKER" if st.get("seeker") else "")
                + (f", damage {_num(stake_damage(st))}" if stake_damage(st) is not None else "")
                # round 18b (review15c S12): the Lua `pending` is the damage before its reductions
                + (
                    f" ({_num(st['pending'])} before its reductions)"
                    if _number(st.get("pending")) and stake_damage(st) is not None and st["pending"] != stake_damage(st)
                    else ""
                )
                + (" (LETHAL)" if stake_lethal(st) else "")
                + rend_text(st)
                # fix round 4 (S272 stakes): Caldera's Fist (the attacker's side) may add 2 after any absorb
                + (" (LETHAL if Caldera's Fist is used)" if st.get("fist_lethal") and not stake_lethal(st) else "")
                + (f", attacker {st['attacker']}" if st.get("attacker") else "")
                + (
                    f", absorber {st['absorber']} hp {_num(st.get('absorber_hp'))}"
                    # round 17 (review14c L2): the absorber's hp after the absorb as the engine applies it
                    + (f" -> {_num(st['absorber_hp_after'])}" if _number(st.get("absorber_hp_after")) else "")
                    + self._protected_text(st)
                    if st.get("absorber")
                    else ""
                )
                + self._decides_text(st)
                + (f"; {st['attacks_note']}" if st.get("attacks_note") else "")
                + self._after_reaction_text(st)
            )
        if d.get("info"):
            lines.append(self._info_line(d, full_steps))
        if str(d.get("type")) == "proactive_swift_window":
            # round 14 (review11c V1): the event that made a card castable now (the Lua `trigger`, or the fallback)
            trig = [
                f"{o.get('card')}: {t}"
                for o in d.get("options") or []
                if o.get("kind") == "swift" and (t := swift_trigger(o, d)) and "NOW: " + t not in str(o.get("text"))
            ]
            names = [
                str(o.get("card")) for o in d.get("options") or [] if o.get("kind") == "swift" and swift_trigger(o, d)
            ]
            if names:
                lines.append(
                    "TRIGGERED (castable now because of an event of this activation; this window is its moment): "
                    + ("; ".join(trig) if trig else ", ".join(names))
                )
        if str(d.get("type")) == "swift_reaction":
            # round 16 (review13a E7: Somber Surrender, castable, absent from the lethal window with no word why):
            # the seat's own hand swifts it can pay for that this window does not offer, once a round per card
            offered = {str(o.get("card") or "").lower() for o in d.get("options") or []}
            echo = self.echo_now if isinstance(self.echo_now, int | float) else None
            rnd = d.get("round", self.round_now)
            miss = [
                str(c.get("card"))
                for c in self.hand_now or []
                if str(c.get("type")) == "swift"
                and str(c.get("card")).lower() not in offered
                and (echo is None or not isinstance(c.get("cost"), int | float) or c["cost"] <= echo)
                and (rnd, str(c.get("card"))) not in self.notwin_said
            ]
            if miss:
                self.notwin_said |= {(rnd, m) for m in miss}
                lines.append(
                    f"NOT IN THIS WINDOW: {', '.join(dict.fromkeys(miss))} (in hand and affordable; the engine offers "
                    "a swift only in windows its trigger matches; one with no trigger in the enemy's activation only "
                    "at quiet points ('swift <card> at quiet points' asks you there), in yours on your unit's menu)"
                )
        held = self.orders.held.get(d.get("id")) if d.get("id") is not None else None
        if held:
            lines.append(held)
        if d.get("no_target"):
            # faults7 #42 (Auric p2p_s1: eleven bare "NOT OFFERED (no valid target now): Rebounding Throw"): the card's
            # first printed sentence (what it targets), once a game per card
            parts = []
            for c in dict.fromkeys(str(c) for c in d["no_target"]):  # a card held twice is named once
                txt = card_text_of(c) if c not in self.no_target_said else ""
                first = re.split(r"(?<=[.!?])\s|\n", txt.strip(), maxsplit=1)[0].rstrip(".") if txt else ""
                if first:
                    self.no_target_said.add(c)
                parts.append(f"{c} ({first})" if first else c)
            lines.append("NOT OFFERED (no valid target now): " + ", ".join(parts))
        if d.get("speak_no_evil"):
            # S208 fix round (F1): the Speak no Evil ban in force: why the menu has no cast or skill rows
            lines.append(f"BANNED: {d['speak_no_evil']}")
        if d.get("type") == "action_choose_action":
            # round 16 (review13c G5: the "one more move" fact was gone from the view after a cast): at every menu of
            # the unit while it holds
            hs = self._husk_short_texts(d) if (d.get("ap") or 0) > 0 else []
            if hs:
                lines.append("CLAIM RANGE: " + "; ".join(hs) + " (a plain 'end' stops on it; 'end!' ends anyway)")
        # round 12c: a DECK fact (AB.deck_take_fact) said once: in the INFO line or the first option that carries it
        seen_deck = set(DECK_FACT.findall(str(d.get("info") or "")))
        # round 13b: options of one name with the same text (a staged unit's deploy points with the same Frenzied or
        # Death Throes fact) share one line: "  1/2/5 place Fleshripper: ..."
        same: dict = {}
        cut_swift: list = []
        for o in d.get("options") or []:
            t = str(o.get("text") or "")
            if o.get("on_activation") and str(o["on_activation"]) in t:
                # round 17 (M12): the label already says it
                t = t.replace(str(o["on_activation"]), "").strip(" ;")
            for f in DECK_FACT.findall(t):
                if f in seen_deck:
                    t = t.replace(f, "").replace("; ;", ";").strip(" ;")
                seen_deck.add(f)
            if t and o.get("kind") == "swift" and str(d.get("type")) in ("swift_reaction", "proactive_swift_window"):
                # round 16 (review13a/13c efficiency: Echo of Sarstan's and Arcane Mirroring's text at each of 9 and
                # 14 windows): a swift's text once a game at these windows ('rules <card>' repeats it)
                key = (str(o.get("card")), t)
                if key in self.opt_text_seen and not full_steps:
                    cut_swift.append(str(o.get("card")))
                    continue
                self.opt_text_seen.add(key)
            if t:
                same.setdefault((str(o.get("card") or o.get("label")), t), []).append(str(o["code"]))
        texts = [f"  {'/'.join(codes)} {name}: {t}" for (name, t), codes in same.items()]
        if cut_swift:
            texts.append(f"  ({', '.join(cut_swift)}: its text as at your earlier window; 'rules <card>' repeats it)")
        lines.append("OPTIONS: " + " | ".join(opts))
        nt = not_together_line(all_opts)
        if nt:
            lines.append(nt)
        mv = [o for o in all_opts if o.get("kind") == "move"]
        rnd = d.get("round", self.round_now)
        # (live_setup_g1, fault 4c) once a round per unit and per kind of move: a free move's samples (Dash's [0AP])
        # and the paid moves after it are two menus (the paid one showed one sample and no 'move X,Z' line)
        mkey = (rnd, str(d.get("unit")), all(o.get("ap") == 0 for o in mv))
        if (
            d.get("type") == "action_choose_action"
            and mv
            and all(o.get("x") is not None for o in mv)
            and (full_steps or self.moves_noted != mkey)
        ):
            # round 15 (review12c C10: sample points read as the only legal moves)
            self.moves_noted = mkey
            spd = (self.units_now.get(str(d.get("unit"))) or {}).get("spd")
            lines.append(
                "MOVES: the listed points are samples; 'move X,Z' goes to any point"
                + (f' within {_num(spd)}"' if isinstance(spd, int | float) else "")
                + " by a legal path; 'move to reach <enemy>' to a spot to attack it from"
            )
        if texts:
            lines.append("OPTION TEXT:")
            lines += texts
        # round 16 (review13a section 9: the STEPS line 4-5 times a game): the first action menu and full states only
        if d.get("type") == "action_choose_action" and (self.steps_shown < 1 or full_steps):
            # the step grammar on the first action menus and in every full state (the handbook has it too)
            self.steps_shown += 1
            lines.append(STEPS_LINE)
        return "\n".join(lines)

    def _runefold_channel_note(self, o: dict, d: dict) -> str:
        """S320 (triage8 (c) / M2, 008p2 and 010p1: Dual Spell lost after a runefold cast): the runefold row of an
        action menu says, at the point of choice, that its cast is this activation's channel when the same menu offers
        a channel from hand (decisions.md, Runefold Acquisition then Dual Spell; July 2026 FAQ, RUNEFOLD GAUNTLET).
        '' otherwise (the hand must say which cast rows are channels)."""
        if d.get("type") not in ("action_choose_action", "action_granted_ap_choose"):
            return ""
        if not str(o.get("label") or "").lower().startswith("runefold"):
            return ""
        chan = {str(c.get("card")).lower() for c in self.hand_now or [] if str(c.get("type")) == "channel"}
        rows = [
            str(x.get("card"))
            for x in d.get("options") or []
            if x.get("kind") in ("spell", "channel") and str(x.get("card") or "").lower() in chan
        ]
        if not rows:
            return ""
        return (
            f" (uses this activation's channel: no channel from hand after it ({', '.join(dict.fromkeys(rows))}), "
            "nor Dual Spell's second cast)"
        )

    @staticmethod
    def _dup_labels(d: dict) -> dict:
        """Round 15 (B3): label -> the codes of the options that print it, for labels printed more than once."""
        by: dict = {}
        if str(d.get("type")) in ACTION_TYPES:
            return by  # an action menu's two copies of one card are the same choice
        rows: dict = {}
        for o in d.get("options") or []:
            if o.get("x") is None:
                by.setdefault(str(o.get("label")), []).append(o["code"])
                rows.setdefault(str(o.get("label")), []).append(o)

        def copies(group: list) -> bool:
            # round 17 (review14d M6, review14a J-(5): two Neutralizing Ward / Disembody rows, refused by label and by
            # number): rows that differ only by which copy of one card is spent are the same answer
            keys = {
                (
                    str(o.get("card") or ""),
                    str(o.get("kind") or ""),
                    str(o.get("target") or ""),
                    str(o.get("text") or ""),
                )
                for o in group
            }
            return (
                len(keys) == 1
                and bool(next(iter(keys))[0])
                and not any(o.get("husk") or o.get("husk_id") or o.get("unit") for o in group)
            )

        return {k: v for k, v in by.items() if len(v) > 1 and not copies(rows[k])}

    def _info_line(self, d: dict, full: bool = False) -> str:
        """Round 14 (review11a section 9: the setup INFO block at every placement, bid and zone prompt): a prompt's
        INFO line identical to the one the last prompt of its type showed this round is one short line (a full
        state shows it whole)."""
        ty, info = str(d.get("type") or ""), str(d.get("info"))
        # round 16 (review13a / 13b section 9: the setup DEPLOYMENT block, about 1K, in 7-8 prompts a seat, and at the
        # zone choice once more as its options): said again only when it changed; at the zone choice the options
        # carry the corners
        mb = DEPLOY_BLOCK.search(info)
        if mb and not full:
            blk = mb.group(0)
            if any(str(o.get("label")).startswith("corner ") for o in d.get("options") or []):
                cut = blk.split(" corner 1 at ", 1)[0].rstrip(". ") + ". (each corner: its option below)"
                info = info.replace(blk, cut)
            elif blk == self.deploy_block:
                info = info.replace(blk, "DEPLOYMENT: as at your last prompt (unchanged)")
            self.deploy_block = blk
        ms = re.search(r"AT STAKE \(initiative.*$", info)
        if ms:
            # round 18 (review15b section 3 (8): the first-strike line, 600-900 characters, twice per bid prompt): once
            # per prompt, a 'state full' of the same prompt included
            if self.first_strike_seen == (d.get("id"), ms.group(0)):
                info = info[: ms.start()] + "AT STAKE (initiative): as shown for this prompt"
            else:
                self.first_strike_seen = (d.get("id"), ms.group(0))
        key = (d.get("round", self.round_now), info)
        if not full and len(info) > 160 and self.PHASE_PROMPT.match(ty) and self.info_seen.get(ty) == key:
            return f"INFO: as at your last {ty} prompt this round (unchanged; 'state full' shows it)"
        self.info_seen[ty] = key
        return f"INFO: {info}"

    # ------------------------------------------------------------------ the agent's functions
    def wait_for_turn(self, timeout_s: float = MAX_WAIT) -> str:
        """Round 17 (J1): wait_for_turn, with no Lua table address in the reply (scrub)."""
        return scrub(self._wait_for_turn(timeout_s))

    def _wait_for_turn(self, timeout_s: float = MAX_WAIT, fold: bool = False) -> str | None:
        """`fold` (efficiency pass: an act that passed the turn waits on in the same call): a wait that ends with no
        decision and nothing to say returns None (the act keeps its own STATUS line)."""
        passed = self._turn_passed
        self._turn_passed = False
        timeout_s = max(0.5, min(self.max_wait, float(timeout_s)))
        t0 = time.monotonic()
        d = self._pull(timeout_s)
        lead = ""
        lead_lines: list = []
        paused_stop = None
        while self.end_all_round is not None and d.get("status") == "decision":
            # round 10 (review7 c6): an 'end all' that paused on the opponent's activations goes on at this seat's
            # next unit of the same round, with the same stops (the enemy's acts against the seat since the pause, a
            # legal attack, any other prompt)
            unit_turn = d.get("type") == "action_select_unit" or (
                d.get("type") == "action_choose_action" and d.get("unit_mine", True)
            )
            if not (unit_turn and d.get("round") == self.end_all_round):
                self.end_all_round = None
                break
            log: list = []
            # efficiency pass: the run's own wait for the opponent stays inside this call's timeout
            budget0 = self.end_all_budget_s
            self.end_all_budget_s = max(0.5, min(budget0, timeout_s - (time.monotonic() - t0)))
            try:
                d, stop = self._end_all(
                    d, log, force=self.end_all_force, snap=self.end_all_snap, except_=self.end_all_except
                )
            finally:
                self.end_all_budget_s = budget0
            left = timeout_s - (time.monotonic() - t0)
            if not lead_lines:
                lead_lines.append("('end all' from your last act goes on)")
            lead_lines += log
            if d.get("status") == "waiting" and self.end_all_round is not None and left > 1.0 and not self._released():
                # efficiency pass (trails v41-v44: 9 to 21 back-to-back "'end all' goes on ... waiting" replies a
                # seat): paused again on the opponent's activations, it waits on within this call
                paused_stop = stop
                d = self._pull(left)
                continue
            paused_stop = None
            lead_lines += [stop] if stop else []
            break
        if paused_stop and d.get("status") == "waiting":
            lead_lines.append(paused_stop)  # still paused when this call's time ran out
        if lead_lines:
            lead = "".join(x + "\n" for x in lead_lines)
            if d.get("status") == "waiting":
                self.cur = None
                return lead + "STATUS: waiting (the opponent is playing); call wait_for_turn again (CLI: wait)"
        if d.get("status") == "waiting" and fold:
            self._turn_passed = passed
            return None
        if d.get("status") == "waiting" and (self.paused_plan is not None or self._answer_pending()):
            # (live_g3, fault 1) this seat's own answer is still out: never "the opponent is playing"
            return self._waiting_status()
        if d.get("status") != "decision" and self.paused_plan is not None:
            self.paused_plan = None  # the game ended: nothing goes on
        if d.get("status") == "decision" and self.paused_plan is not None and not fold:
            res = self._resume(d)
            if res is not None:
                return lead + res
        if d.get("status") == "waiting":
            if self.two_seat:
                # the events seen meanwhile stay for the next reply that renders the view; round 17 (review14b
                # K13(4), review14a / 14c: 13 and 9 raw JSON replies a game): the same plain line as any wait
                self.waits_said += 1
                if self.waits_said > 1:
                    return "STATUS: waiting (again)"
                return "STATUS: waiting (the opponent is deciding); call wait_for_turn again (CLI: wait)"
            # round 16 (review13c section 9: 44 of 45 waits identical): the full sentence once a game
            self.waits_said += 1
            if self.waits_said > 1:
                return "STATUS: waiting (again)"
            return "STATUS: waiting (the opponent is playing); call wait_for_turn again (CLI: wait)"
        if (
            not lead
            and self.last
            and self.shown == (d.get("id"), d.get("type"))
            and not (self.events or self.order_notes or self.reconnect_note)
            and not (self.orders.quiet_passed - self.quiet_shown)
        ):
            # round 13 (review10a/b: 16 and 15 waits re-printed a decision already shown): nothing changed since
            self.cur = d
            gp = _game_plan_module()
            if self.plan is not None and gp is not None and prompt_key(d) == gp.STEP_TYPE:
                # (2026-12-23 fix round) the table's planning step is answered by planning, never by an act
                return gp.SETUP_STEP_DONE_LINE if self._book().complete() else gp.setup_step_line(self.lessons_switch)
            return (
                f"DECISION #{self._shown_no(d)} {d.get('type')} is the one your last reply showed, unchanged ('state brief' "
                "shows it again); answer it with act"
            )
        self.cur = d
        self._woke(d)
        full = not self.last
        text = lead + self._render(d, full)
        if full and not self.deck_enemy_said:
            # round 18 (review15a P4: no pilot called it; the Unmake and Telekinesis that decided v37 were on it): the
            # first view of the game names it once
            self.deck_enemy_said = True
            dl = (
                # S267 (K): since S265 `deck enemy` counts what is still to come (its public piles)
                "\nDECK LISTS: `deck enemy` gives the enemy Seeker's standard deck list (public by ruling), what is "
                "still to come and its piles"
            )
            text = self._before_notes(text, dl)
        self.sizes["full" if full else "update"].append(tokens(text))
        return text

    def _step_query(self, op: str, strict: bool = False, **kw) -> dict:
        """S178 round 5 (L6): a query a plan step is worked out from. A bridge that cannot answer it now (the mirror
        holds no decision: `unavailable`) stops the step with that fact, never read as the game's answer ("no legal
        move")."""
        q = self.adapter.query(op, **kw)
        bridge = strict and isinstance(q, dict) and str(q.get("error") or "").startswith(BRIDGE_ERRORS)
        if isinstance(q, dict) and (q.get("unavailable") or bridge):
            # S181 item 6 (L6 checked everywhere), fix round T-A: `strict` only at the sites whose failure used to
            # print "no legal move: <the adapter's own failure>" and sent nothing (the 'move toward' / 'move to
            # reach' queries); every other caller keeps its old behaviour (a check that fails lets the step go, the
            # engine judges it)
            raise StepUnavailable(str(q.get("error") or "the bridge cannot answer this query right now"))
        return q

    @staticmethod
    def _unsent(err: str, sent: bool) -> str:
        """S181 item 5 (LIVE05 D43: "nothing was sent" after the plan's earlier step was sent): a stop of a later
        step says that step was not sent."""
        return str(err).replace("nothing was sent", "this step was not sent") if sent else str(err)

    def _match(self, step, d: dict, first: bool, gate: bool = True) -> tuple[str | None, object | None, str | None]:
        """_match_rules, and (2026-12-25, a game of the paired run) nothing of a step that is not sent stays queued:
        the later legs 'move toward X all' or a 'move to reach' Dash leg queue while matching are dropped when the
        step comes back with a stop (a landing warning, an illegal point, a plan rule). Before, the next act's own
        step was followed by that leg, a move nobody ordered."""
        code, value, err = self._match_rules(step, d, first, gate)
        if err:
            self._extra_steps = []
            if "None keeps its AP" in str(err):
                # S313 (L28, g012p1: "nothing was sent: None keeps its AP" at deploy_place): no unit is active there
                staged = str(d.get("type") or "").startswith("deploy")
                err = str(err).replace("None keeps its AP", "the unit stays staged" if staged else "nothing changes")
        return code, value, err

    def _match_rules(
        self, step, d: dict, first: bool, gate: bool = True
    ) -> tuple[str | None, object | None, str | None]:
        """_match_core, then the game plan's rules (docs/dev/agent_game_plan.md "Plan rules"). S296 (2026-12-25, the
        owner: the plan is to improve how the agent plays, never to hinder it): the rules are ADVISORY. A step that
        breaks one is matched and sent exactly as without the rule; the reply carries one reminder line (once per rule
        per round) and the trail an advisory rule_nudge row. A step the matching refuses (a landing stop) is judged
        when it is sent ('!'). A seat with no rule written matches exactly as before. `gate` False (a probe of a step
        that is not about to be sent: the look-ahead at a new prompt, the paused plan's resume check): the matching
        only; the rules are judged once, when the step is matched to be sent."""
        if getattr(self, "_rule_busy", False) or self.plan is None:
            return self._match_core(step, d, first)
        if not gate:
            self._rule_busy = True
            try:
                return self._match_core(step, d, first)
            finally:
                self._rule_busy = False
        self._rule_busy = True
        self._rule_land = None
        self._rule_cost = 0
        try:
            code, value, err = self._match_core(step, d, first)
            if not err:
                try:
                    self._rule_gate(step, d, code)
                except StepUnavailable:
                    pass
                except Exception:  # a rule check never breaks a step: counted, the step goes on as matched
                    self._trigger_failed("plan_rules")
        finally:
            self._rule_busy = False
            self._rule_land = None
        return code, value, err

    # ---------------------------------------------------------------------------------- the plan rules' facts
    def _rule_list(self) -> list:
        """[(n, plan_rules.Rule)] in force (the setup plan's bid rule is n 0), [] while the rules part is off."""
        book = self._book()
        if book is None or "rules" not in self.plan_parts:
            return []
        return [(r["n"], r["rule"]) for r in book.rules() if r.get("rule") is not None]

    def _rule_hits(self, facts: dict, rules: list | None = None) -> list:
        """plan_rules.check_all over `rules` (default: the rules in force): [(n, rule, violation)]."""
        pr = _plan_rules_module()
        rules = self._rule_list() if rules is None else rules
        if pr is None or not rules or not facts:
            return []
        return pr.check_all(rules, facts, self.view_now if isinstance(self.view_now, dict) else {})

    def _rule_remind(self, hits: list, facts: dict, step: str, step_no) -> None:
        """S296: the reminder, once per rule per round (plan_rules.Nudges, kept as PLAN_STATE's plan_nudges; keyed on
        the rule's own text, so a rule renumbered by `plan rule <n> off` or a new rule in its place is a rule of its
        own): the rules this step breaks for the first time this round each add one line to the reply and an advisory
        rule_nudge row; a later breach says nothing. The step is sent either way."""
        pr = _plan_rules_module()
        book = self._book()
        nd = pr.Nudges.from_dict(self.plan_nudges)
        rnd = facts.get("round") if isinstance(facts.get("round"), int) else (self.round_now or 0)
        dno = self._plan_where()["decision"]
        for n, r, viol in hits:
            if not nd.remind(self._nudge_round(r, rnd), n, step=step, decision=dno, step_no=step_no, key=r.text):
                continue
            book.note_nudge(
                rnd,
                n,
                form=r.form,
                step=step,
                decision=dno,
                step_no=step_no,
                text=r.text,
                unit=viol.unit,
                kind=facts.get("kind"),
                facts=viol.facts,
                advisory=True,
            )
            self.events.append(pr.reminder_text(n, r, viol))
        self.plan_nudges = nd.to_dict()
        self._plan_flush()

    def _nudge_round(self, rule, rnd) -> int:
        """S303 (M9): the round a rule's reminder is counted in: 0 (once a game) for a Seeker kept out of reach
        (plan_rules.once_a_game), else the round."""
        pr = _plan_rules_module()
        seekers = [c for c in SEEKER_CARDS if c not in SEEKER_LEGACIES]
        if pr is not None and hasattr(pr, "once_a_game") and pr.once_a_game(rule, seekers):
            return 0
        return rnd

    def _rules_not_reminded(self, rules: list, rnd) -> list:
        """S303 (the verdict's minor 3): the rules not yet reminded of in this round (once a game: in this game), so
        a step builds no facts (no rule_facts / check_place query) for rules that could say nothing."""
        pr = _plan_rules_module()
        if pr is None or not rules:
            return rules
        nd = pr.Nudges.from_dict(self.plan_nudges)
        r0 = rnd if isinstance(rnd, int) else (self.round_now or 0)
        return [(n, r) for n, r in rules if nd.stopped(self._nudge_round(r, r0), n, key=r.text) is None]

    @staticmethod
    def _rule_step_words(step) -> str:
        if isinstance(step, str):
            return step.strip()
        if isinstance(step, dict):
            return ", ".join(f"{k} {v}" for k, v in step.items())
        return str(step)

    # S296: a step after which the same unit moves on in this act (the next step a move or shift) does not land
    _MOVE_ON = re.compile(r"^\s*(?:move|shift)\b", re.I)

    def _moves_on(self) -> bool:
        """S296 (the report's g065: the first leg of a two-move retreat was judged at its own landing): does the unit
        move again after this step in the act: the later legs of 'move toward X all' or a 'move to reach' Dash leg
        queued by the matching, or a move / shift as the plan's next step? The landing rules then judge the last."""
        if getattr(self, "_extra_steps", None):
            return True
        nx = self._plan_after[0] if getattr(self, "_plan_after", None) else None
        return isinstance(nx, str) and self._MOVE_ON.match(nx) is not None

    def _rule_gate(self, step, d: dict, code) -> None:
        """The plan rules on this matched step (to be sent): each rule it breaks for the first time this round is
        reminded of (_rule_remind); nothing is stopped. A move after which the unit moves on in the act is judged at
        its last landing only (_moves_on)."""
        rules = self._rule_list()
        if str(d.get("type") or "") != "setup_bid":
            # the setup plan's `bid: max N` (rule 0) is the setup bid's ceiling, not the initiative bids'
            rules = [(n, r) for n, r in rules if n != 0]
        rules = self._rules_not_reminded(rules, d.get("round") or self.round_now)
        if not rules:
            return
        land = self._rule_land
        if land is not None and land.get("kind") == "move" and self._moves_on():
            rules = [(n, r) for n, r in rules if r.form not in (3, 4, 5, 6)]
            if not rules:
                return
        facts = self._step_facts(step, d, code, land, rules)
        if facts:
            ff = facts.pop("_focus", None)
            hits = self._rule_hits(facts, rules)
            if isinstance(ff, dict):
                # a step that spends the unit's last AP also ends its activation: form 7 judges that end
                seen = {h[0] for h in hits}
                hits += [h for h in self._rule_hits(ff, rules) if h[1].form == 7 and h[0] not in seen]
            if hits:
                self._rule_remind(hits, facts, self._rule_step_words(step), getattr(self, "_step_no", None))
            if facts.get("kind") in ("stage", "cast", "item") and isinstance(facts.get("cost"), int | float):
                # counted once the step is sent (_act_run): a step matched and then not sent spends no echo
                self._rule_cost = facts["cost"]

    def _step_facts(self, step, d: dict, code, land, rules: list) -> dict | None:
        """The step's facts for plan_rules.check (plan_rules' StepFacts): from the landing a check reply gave (a typed
        move, a toward, a reach, a typed place), else from the option the step resolved to (a stage, a cast, an
        item, a payment with health, a bid, a relic claim, a charge or move row, an 'end')."""
        pr = _plan_rules_module()
        if pr is None:
            return None
        ty = str(d.get("type") or "")
        rnd = d.get("round") or self.round_now
        words = self._rule_step_words(step)
        no = getattr(self, "_step_no", None)
        unit = d.get("unit")
        o = next((x for x in d.get("options") or [] if code is not None and x.get("code") == code), None)
        f = None
        if land is not None:
            q = land["q"]
            if land["kind"] == "place":
                card = land.get("card")
                f = {
                    "kind": "place",
                    "step": words,
                    "x": land.get("x"),
                    "z": land.get("z"),
                    "card": card,
                    "seeker": bool(card) and card in SEEKER_CARDS and card not in SEEKER_LEGACIES,
                }
                for k in ("exposed", "exposure", "stops", "kill_now", "kill_next"):
                    if q.get(k) is not None:
                        f[k] = q[k]
            elif land["kind"] == "charge":
                f = pr.charge_facts(q, land.get("unit"), step=words, step_no=no, round_no=rnd)
            else:
                f = pr.move_facts(q, land.get("unit"), step=words, step_no=no, round_no=rnd)
                if getattr(self, "_melee_next", None) and self._melee_after_move(land.get("unit")):
                    f["melee_landing"] = True
                if q.get("rerouted"):
                    f["rerouted"] = True
        elif o is not None:
            kind = str(o.get("kind") or "")
            lab = str(o.get("label") or "")
            low = lab.lower()
            echo = (self.echo_now or 0) - getattr(self, "_act_spent", 0) if _number(self.echo_now) else None
            if ty == "soul_sacrifice":
                f = pr.sacrifice_facts(lab, step=words, step_no=no, round_no=rnd)
            elif ty in ("setup_bid", "initiative_bid_challenger", "initiative_bid_holder"):
                f = pr.bid_facts(o, step=words, step_no=no, round_no=rnd)
            elif ty == "relic_claim":
                f = pr.claim_facts(o, d.get("options") or [], step=words, step_no=no, round_no=rnd)
            elif ty == "deploy_select" and low.startswith("stage"):
                f = pr.stage_facts(o, echo, step=words, step_no=no, round_no=rnd)
            elif kind == "charge" and o.get("x") is not None:
                f = pr.charge_facts(o, unit, step=words, step_no=no, round_no=rnd)
            elif kind == "move" and o.get("x") is not None:
                f = pr.move_facts(o, unit, step=words, step_no=no, round_no=rnd)
            elif kind in ("spell", "swift", "cast") or low.startswith("cast "):
                f = {
                    "kind": "cast",
                    "step": words,
                    "step_no": no,
                    "round": rnd,
                    "card": o.get("card"),
                    "echo": echo,
                    "cost": pr.label_cost(lab),
                    "what": lab,
                    # S296: a swift cast (a reaction window, in turn or not) spends the reserve it was kept for
                    "swift": kind == "swift" or "swift" in ty,
                }
                refund = self._echo_refund(o.get("card"))
                if refund:
                    f["refund"] = refund
            elif kind in ("item", "equip") or ty == "deploy_equip_select":
                f = {
                    "kind": "item",
                    "step": words,
                    "step_no": no,
                    "round": rnd,
                    "card": o.get("card"),
                    "echo": echo,
                    "cost": pr.label_cost(lab),
                    "what": lab,
                }
            elif (kind == "end" or low.startswith("end")) and ty == "action_choose_action" and unit:
                f = pr.end_facts(
                    [str(unit)], self._focus_offers(d, str(unit)), step=words, step_no=no, round_no=rnd,
                    focus_done=self._focus_done(d),
                )  # fmt: skip
            elif ty == "deploy_place" and o.get("x") is not None and any(r.form in (4, 5, 6) for _, r in rules):
                card = self._place_card(o) if hasattr(self, "_place_card") else o.get("card")
                q = self._step_query("check_place", target=[o["x"], o["z"]], **({"name": card} if card else {}))
                q = q if isinstance(q, dict) else {}
                f = {
                    "kind": "place",
                    "step": words,
                    "x": o["x"],
                    "z": o["z"],
                    "card": card,
                    "seeker": bool(card) and card in SEEKER_CARDS and card not in SEEKER_LEGACIES,
                }
                for k in ("exposed", "exposure", "stops"):
                    if q.get(k) is not None:
                        f[k] = q[k]
        if ty == "action_choose_action" and unit and any(r.form == 7 for _, r in rules):
            f = self._focus_facts(f, step, d, o, land, words, no, rnd)
        if f is None:
            return None
        f.setdefault("round", rnd)
        f.setdefault("step", words)
        if no is not None:
            f.setdefault("step_no", no)
        f["out_of_turn"] = self._out_of_turn(d)
        if any(r.form == 1 for _, r in rules) and f.get("card"):
            f["echo_cards"] = self._echo_cards(f.get("card"))
        self._rule_landing_facts(f, rules)
        return f

    def _echo_cards(self, card) -> list:
        """S296: the cards the game plan's `echo:` field keeps echo for (its card names; `card`, the step's own, also
        when its name or the part before its comma is written in any case): form 1 spares them."""
        book = self._book()
        text = str(((book.game.fields if book is not None and book.game is not None else {}) or {}).get("echo") or "")
        if not text:
            return []
        gp = _game_plan_module()
        out = list(gp.card_names_in(text)) if gp is not None else []
        head = str(card or "").split(",")[0].strip().lower()
        if head and re.search(rf"(?<![\w']){re.escape(head)}(?![\w'])", text.lower()):
            out.append(str(card))
        return out

    @staticmethod
    def _echo_refund(card):
        """S296: the echo a card gives back as its printed text says: a number ("Gain 5 echo"), True when it gives
        some of a size not known here ("You gain echo equal to that amount": Resonant Guard), None otherwise."""
        gp = _game_plan_module()
        text = str(((gp.db() if gp is not None else {}).get(str(card or "")) or {}).get("ability_text") or "")
        m = re.search(r"\bgain (\d+) echo\b", text, re.I)
        if m:
            return int(m.group(1))
        return True if re.search(r"\bgains? echo\b", text, re.I) else None

    # fix round (review rules #5): a focus rule (form 7) is judged when the activation ENDS ('end', or a step that
    # spends the unit's last AP) or when it goes for another enemy, never at the activation's start: an act often
    # holds only part of the activation, and the menu (not the unit choice) has the codes of its attacks
    _FOCUS_KINDS = ("attack", "charge", "skill", "spell", "swift", "cast")
    _FOCUS_STEP = re.compile(r"^\s*(?:attack|charge|skill|cast|spell|shoot)\b", re.I)

    def _focus_targets(self, step, o) -> list:
        """The enemies a step attacks: its option's E-code `target` (an attack / charge / skill / cast), else the
        E-codes a typed 'attack | charge | skill | cast ... E2' names."""
        tgt = str((o or {}).get("target") or "")
        if (o or {}).get("kind") in self._FOCUS_KINDS and re.match(r"^E\d+$", tgt, re.I):
            return [tgt.upper()]
        if isinstance(step, str) and self._FOCUS_STEP.match(step):
            return [c.upper() for c in re.findall(r"\b(E\d+)\b", step, re.I)]
        return []

    def _focus_done(self, d: dict) -> list:
        """The enemies the unit of menu d attacked in this activation (kept across acts: _note_focus)."""
        fa = getattr(self, "_focus_act", None) or {}
        key = (d.get("round") or self.round_now, str(d.get("unit")))
        return sorted(fa.get("hit") or []) if fa.get("key") == key else []

    def _note_focus(self, d: dict, step, o) -> None:
        """After a step sent at the unit's menu: the enemies it attacked, for form 7 (one activation per unit and
        round; a new one starts empty)."""
        if d.get("type") != "action_choose_action" or not d.get("unit"):
            return
        key = (d.get("round") or self.round_now, str(d.get("unit")))
        fa = getattr(self, "_focus_act", None)
        if not isinstance(fa, dict) or fa.get("key") != key:
            fa = self._focus_act = {"key": key, "hit": set()}
        fa["hit"].update(self._focus_targets(step, o))

    def _focus_offers(self, d: dict, unit: str) -> list:
        """Form 7's offers at menu d: the menu's own attacks (always current), and the BEST SHOTS rows of this unit
        while d is the act's first decision (the view they were read from) and the unit has the AP for them (one
        for a shot now, two for a move and a shot or a charge)."""
        pr = _plan_rules_module()
        shots = []
        if d is self.cur:
            ap = d.get("ap")
            for s in (self.best_shots or {}).get("shots") or []:
                if not isinstance(s, dict) or str(s.get("unit")) != unit:
                    continue
                need = 1 if str(s.get("via") or "now") == "now" else 2
                if not _number(ap) or ap >= need:
                    shots.append(s)
        out = pr.offers_from(d.get("options") or [], shots, unit)
        if d is not self.cur:
            # S315 (triage6 P9, g012p1: "(option 1: attack E1)" on step 2 of an expanded walk): a later menu of the act
            # was never shown, so its option codes are no codes the seat knows
            out = [dict(o, unseen=True) if not o.get("shot") else o for o in out]
        return out

    def _focus_facts(self, f, step, d: dict, o, land, words, no, rnd):
        """The form-7 facts of a step at the unit's menu: `attacks` on a step that goes for an enemy, or the 'end'
        facts of a step that spends the unit's last AP (put under `_focus` beside the step's own facts)."""
        pr = _plan_rules_module()
        unit = str(d.get("unit"))
        if f is not None and f.get("kind") == "end":
            return f
        tg = self._focus_targets(step, o)
        offers = self._focus_offers(d, unit)
        done = self._focus_done(d)
        if tg:
            f = dict(f) if f is not None else {"kind": "attack", "step": words, "unit": unit}
            f.setdefault("unit", unit)
            f.update(attacks=tg[-1], offers=offers, focus_done=done)
            return f
        cost = (o or {}).get("ap") if o is not None else (1 if land is not None else None)
        ap = d.get("ap")
        if _number(ap) and _number(cost) and cost > 0 and cost >= ap:
            ff = pr.end_facts([unit], offers, step=words, step_no=no, round_no=rnd, focus_done=done, last_ap=True)
            ff["out_of_turn"] = self._out_of_turn(d)
            if f is None:
                return ff
            f = dict(f)
            f["_focus"] = ff
        return f

    def _melee_after_move(self, unit) -> bool:
        """(fix round, review rules #4) is the plan's next step, after this move, a melee attack? A skill that is the
        unit's own melee attack and a 'move to reach E2 melee' leg are; a plain 'attack E2' is the unit's own attack,
        a shot when the unit has a range (the view's `rng` above 0: a ranged unit that moves and shoots lands where
        it shoots from, not as a charge). A unit the view does not show keeps the melee reading."""
        nx = self._plan_after[0] if getattr(self, "_plan_after", None) else ""
        if not (isinstance(nx, str) and re.match(r"^\s*attack\s+[me]\d+\b", nx, re.I)):
            return True
        u = (self.units_now or {}).get(str(unit)) if unit else None
        rng = u.get("rng") if isinstance(u, dict) else None
        return not (_number(rng) and rng > 0)

    def _rule_landing_facts(self, f: dict, rules: list) -> None:
        """The Lua rule_facts at a landing (the other own units' rim distances, those within the rule's N inches,
        `exposed`, the kill figures), asked only while a rule of forms 3 to 6 is written and the facts lack them."""
        if f.get("kind") not in ("move", "charge") or not f.get("unit") or f.get("x") is None:
            return
        pr = _plan_rules_module()
        view = self.view_now if isinstance(self.view_now, dict) else {}
        # fix round (review rules #8): only the rules whose subject is this unit (the spec: the rule's subject only)
        forms = [r for _, r in rules if r.form in (3, 4, 5, 6) and pr._subject_hits(r.subject, f, view)]
        if not forms:
            return
        # S296: forms 4 and 5 need the landing's own figures (form 4 says a reach only with a kill figure): asked for
        # every landing that lacks them, a plain move's too (the report: a plain move with no `exposed` in its check
        # reply was never judged)
        kn, kx, _nnr = pr._kills(f)
        need = any(r.form in (3, 6) for r in forms) or (
            any(r.form in (4, 5) for r in forms)
            and (f.get("exposed") is None or (kn is None and kx is None) or f.get("rerouted"))
        )
        if not need:
            return
        within = next((r.n for r in forms if r.form == 3), None)
        if within is None:
            within = next((r.n for r in forms if r.form == 6 and r.n is not None), 3)
        q = self._step_query("rule_facts", unit=str(f["unit"]), target=[f["x"], f["z"]], max=float(within or 3))
        if not isinstance(q, dict) or q.get("error"):
            return
        al, aw = q.get("allies") or {}, q.get("allies_within") or {}
        f["allies"] = al if isinstance(al, dict) else {}
        f["allies_within"] = aw if isinstance(aw, dict) else {}
        f["within"] = q.get("within", within)
        # fix round (review lua #1): `no_next_round` with the kill figures (form 5 never stops on a next round that is
        # not played); a figure the Lua side could not read is missing, and a missing figure stops nothing
        for k in ("exposed", "kill_now", "kill_next", "no_next_round"):
            if f.get(k) is None and q.get(k) is not None:
                f[k] = q[k]

    def _match_core(self, step, d: dict, first: bool) -> tuple[str | None, object | None, str | None]:
        """(option code, raw value, error) for one plan step at decision d (_match_step), then round 9's stop on a
        listed option the bridge flagged (a charge or move option's `stops`: the landing's Overwatch, Hazardous
        terrain), whatever named it (its code, its label, a 'charge E2' step); '!' overrides."""
        self._leg_hit = None
        try:
            code, value, err = self._match_step(step, d, first)
        except StepUnavailable as e:
            return None, None, f"the bridge could not work this step out ({e}); nothing was sent"
        leg_hit, self._leg_hit = self._leg_hit, None
        if code is not None and not err:
            o = next((x for x in d.get("options") or [] if x.get("code") == code), None)
            force = (isinstance(step, str) and step.strip().endswith("!")) or (
                isinstance(step, dict) and bool(step.get("force"))
            )
            mel = (
                self._melee_for(d, 0 if str(d.get("type") or "").startswith("action_granted") else o.get("ap", 1))
                if o and o.get("stops") and o.get("kind") == "move"
                else None
            )
            if mel:
                # faults7 #17 (Auric p1v_s8: option '5', "move toward E5 (gets there)", then 'skill Wild Strike on E5',
                # stopped "M4 ends engaged with E5: it gets a free hit when M4 later moves away"): a listed move's
                # engagement with the one enemy the plan's next step attacks is the point of the move, as for a typed
                # move (the check_move `name`); engaged with others too, it still stops
                st0 = o["stops"] if isinstance(o["stops"], list) else [o["stops"]]
                keep = [
                    x
                    for x in st0
                    if not re.search(
                        rf"\bends engaged with {re.escape(mel)}: it gets a free hit",
                        str(x.get("text") if isinstance(x, dict) else x),
                    )
                ]
                if len(keep) != len(st0):
                    o = dict(o, stops=keep)
            flagged = o and (o.get("stops") or o.get("overwatch") or self._leaves(o))
            if flagged and leg_hit:
                # S320 (triage8 M13, 005p1 l24-25: 'move toward husk_4 all!' after the leg-2 Hazardous stop was shown:
                # leg 2's typed move passed its own check, the shown stop answered, then matched the menu's own move
                # row at that point, whose `stops` stopped it again): a queued later leg was judged at this point by
                # its own check (_hazard_check with the leg's shown stops; a stop not shown still stops there)
                flagged = False
            if flagged and self._end_no_choice(o, d):
                flagged = False
            if flagged and d.get("type") == "action_select_unit" and len(d.get("options") or []) < 2:
                flagged = False  # a unit choice with one answer is no choice (it activates whatever is said)
            if flagged and d.get("type") == "action_select_unit":
                # round 16 (review13c G1 / review13a E5: a unit activated into Dire / Decaying damage that defeated
                # it): the Lua row's `stops` (the activation damage's facts) stop 'activate M5' before it is sent
                u = self._unit_of(o) or "the unit"
                stop = self._stops(
                    o,
                    u,
                    force,
                    tail=f" (nothing was sent: {u} is not activated; end the step with " "'!' to send it as written)",
                )
                if stop:
                    return None, None, stop
                flagged = False
            if o and not force and d.get("type") == "action_select_unit" and len(d.get("options") or []) >= 2:
                # S292 (B13, 025_p1 / 016_p1 / 134_p2: a CLOSED IN unit activated from a several-replies-old fact): the
                # fact again before the activation commits it, once a round per unit
                u_ = str(self._unit_of(o) or "")
                ci_ = (getattr(self, "closed_now", None) or {}).get(u_)
                key_ = (self.round_now, u_, "closed_in")
                # S292 fix round (C4: 'activate M2', 'attack E3' stopped although a closed-in unit can still attack or
                # cast): the stop is for a plan whose next step moves the unit (or that has no next step)
                nx_ = (getattr(self, "_plan_rest", None) or [None])[0]
                nx_s = " ".join(str(nx_).strip().lower().split()) if isinstance(nx_, str) else ""
                moves_ = (
                    nx_ is None
                    or not isinstance(nx_, str)
                    or bool(re.match(r"^(?:move|shift|charge|dash|at\s)|^-?[\d.]+\s*,\s*-?[\d.]+$|^\d+!?$", nx_s))
                )
                if ci_ and moves_ and key_ not in self.stops_said:
                    self.stops_said.add(key_)
                    return (
                        None,
                        None,
                        f"{u_} is CLOSED IN: {ci_} (nothing was sent: {u_} is not activated; an activation commits it, "
                        f"no undo; 'activate {u_}!' activates it anyway)",
                    )
            is_end = bool(o) and (o.get("kind") == "end" or str(o.get("label") or "").lower().startswith("end"))
            # round 18: an 'end' stopped says the exact step that ends anyway ('end!'), not "end the step with '!'"
            tail = f" (nothing was sent: {d.get('unit')} keeps its AP; 'end!' ends it anyway)" if is_end else None
            stop = self._stops(o, d.get("unit"), force, tail=tail) if flagged else None
            if stop:
                return None, None, stop
            if o and not force and o.get("kind") == "attack":
                # S292 (C11, 097_p2: ['attack E3', 'attack E3'] both sent; a Tempest Scepter path hit struck the seat's
                # own Seeker): the option's own Tempest line names a unit of yours on the shot's line
                mt = re.search(r"TEMPEST SCEPTER: .*?(?=; |\. |$)", str(o.get("text") or ""))
                if mt and "(YOURS" in mt.group(0):
                    t_ = str(o.get("target") or "")
                    return (
                        None,
                        None,
                        f"{o.get('label')}: {mt.group(0)} (nothing was sent; '{('attack ' + t_) if t_ else o['code']}!' "
                        "attacks anyway)",
                    )
            # round 12c: a spell or a target the bridge marks as doing nothing now (`useful = false`, `why_not`:
            # Duplicate with no copy in the deck) stops once with the fact; '!' sends it (skills: _skill_step_check)
            if o and not force and o.get("useful") is False and o.get("why_not") and o.get("kind") != "skill":
                return None, None, self._useless_text(o)
            if o and not force and o.get("ends_activation") and self._ends_due(o, d):
                return None, None, self._ends_text(o)
            if o and not force and d.get("type") == "deploy_place":
                lab = str(o.get("label") or "").strip().lower()
                if o.get("kind") == "done" or lab == "done" or lab.startswith("done "):
                    left = sorted(
                        {
                            m.group(1).strip()
                            for x in d.get("options") or []
                            if (m := re.match(r"^place (.+?)\s*@", str(x.get("label") or "")))
                        }
                    )
                    key = (d.get("round", self.round_now), tuple(left))
                    if left and key not in self.done_said:
                        # round 18 (review15a P1, review15c S6: 'done' sent a staged Gateway Guardian back to hand,
                        # said only after): said before it is sent, once
                        self.done_said.add(key)
                        return (
                            None,
                            None,
                            f"'done' now leaves {', '.join(left)} unplaced: it goes back to your hand and its echo is "
                            "refunded (nothing was sent; 'done!' sends it)",
                        )
        return code, value, err

    @staticmethod
    def _end_no_choice(o: dict, d: dict) -> bool:
        """Round 15 (a console game looped 267 times: an 'end' flagged "M1 (worth 10) stays in reach ..." at 0 AP,
        the menu's only option): an end with no AP left, or the menu's only option, leaves no other choice, so no
        stop is made on it."""
        is_end = o.get("kind") == "end" or str(o.get("label") or "").lower().startswith("end")
        return is_end and ((d.get("ap") or 0) <= 0 or len(d.get("options") or []) <= 1)

    @staticmethod
    def _useless_text(o: dict) -> str:
        what = o.get("label") or o.get("card") or "this option"
        return f"{what} would do nothing now: {o['why_not']} (nothing was sent; end the step with '!' to send it as written)"

    def _ends_due(self, o: dict, d: dict) -> bool:
        """Round 15 (review12a A11): the own-defeat stop once a round per card (a deliberate sacrifice named twice
        in a round needed '!' twice)."""
        key = (d.get("round", self.round_now), str(o.get("card") or d.get("card") or o.get("label")))
        if key in self.ends_said:
            return False
        self.ends_said.add(key)
        return True

    @staticmethod
    def _ends_text(o: dict) -> str:
        """Round 12e: a spell target the Lua side marks `ends_activation` (it defeats the active unit). Round 15
        (review12a A11): the stop states the cost itself: the Lua `ends_text` when sent, else the option's own
        facts (its text, then its label less the target)."""
        t = o.get("target") or "this target"
        cost = str(o.get("ends_text") or o.get("text") or "").strip()
        if not cost:
            lab = str(o.get("label") or "")
            m = re.search(r"\((.*)\)\s*$", lab)
            cost = m.group(1) if m else ""
        return (
            f"{t} ends this activation"
            + (f": {cost}" if cost else " (its option says how)")
            + "; nothing was sent; end the step with '!' to send it as written"
        )

    def _learn_labels(self, d: dict) -> None:
        """Round 12b: remember the answer labels of every prompt that is not a menu of actions (for 'not needed')."""
        ty = str(d.get("type") or "")
        if d.get("status") != "decision" or ty in ACTION_TYPES or not ty:
            return
        for o in d.get("options") or []:
            lab = str(o.get("label") or "").strip().lower()
            if lab:
                self.labels_seen[lab] = ty

    def _table_view_text(self) -> str:
        """`plan material table`: the table now. S313 (P6, g002p1: "terrain placed: none" with 8 pieces down): a
        partial view carries no terrain, so the last full view's rows are used (terrain does not move)."""
        gp = _game_plan_module()
        v = self.view_now if isinstance(self.view_now, dict) else {}
        if not v.get("terrain") and self.terrain_rows:
            v = dict(v, terrain=self.terrain_rows)
        return gp.table_text(v)

    def _is_active_unit(self, d: dict) -> bool:
        """S313 (L25f, g008p2 / g016p1: 'activate M2' refused at a relentless_surge prompt of the auto-activated M2):
        the decision's unit is the seat's active unit (the last view's `active`, or the unit the unit choice's only
        answer activated), at a prompt that is not a unit choice or a deploy step."""
        ty = str(d.get("type") or "")
        if ty == "action_select_unit" or ty.startswith(("deploy", "turn:")):
            return False
        u = str(d.get("unit") or "").upper()
        if not u:
            return False
        if ((getattr(self, "units_now", None) or {}).get(u) or {}).get("active"):
            return True
        auto = getattr(self, "_auto_activated", None)
        return bool(auto) and str(auto).upper() == u

    @staticmethod
    def _open_prompt_hint(d: dict) -> str:
        """S313 (L22, g018p2: "answer it first ('ignore')" at Spell Immunity on the seat's own Stride, where 'ignore'
        throws the spell away): the open prompt's answers, not only its first; Spell Immunity's two said apart."""
        labs = [str(o.get("label")) for o in d.get("options") or [] if isinstance(o, dict) and o.get("label")]
        if str(d.get("type") or "") == "spell_immunity":
            return "'do not ignore' lets the spell work, as you want for your own; 'ignore' throws it away"
        return " | ".join(f"'{x}'" for x in labs[:4]) + (" | ..." if len(labs) > 4 else "")

    def _not_needed(self, step, d: dict) -> str | None:
        """Round 12b (review9 B16(2), B16(13)): a step that names an answer of a prompt that is not open now (it
        auto-resolved, or an optional prompt did not open): the prompt it belongs to, else None. Never an action
        step, a bare number or a step the open prompt itself answers."""
        if not isinstance(step, str):
            return None
        low = step.strip().rstrip("!").strip().lower()
        if not low or ACTION_VERB.match(low):
            return None
        ty = str(d.get("type") or "")
        if ty in SWIFT_WINDOWS:
            # S313 (P10, g003p1: "'decline' not needed: necrophage did not open" while the activation-start swift step
            # had opened first): a swift window comes before the named prompt; it proves nothing
            return None
        known = dict(OPTIONAL_LABELS, **self.labels_seen)
        hits = {t for lab, t in known.items() if lab == low or re.match(re.escape(low) + r"(?![\w])", lab)}
        hits.discard(ty)
        if not hits:
            if low in ("decline", "pass"):
                return f"a prompt with {low!r}"
            return None
        return ", ".join(sorted(hits))

    @staticmethod
    def _asked(d: dict) -> str:
        """What a prompt asks, in one line (its help line and its own prompt text)."""
        ty0 = prompt_key(d)
        help_line = PROMPT_HELP.get(ty0) or PROMPT_HELP.get(":".join(ty0.split(":")[:2]))
        return "; ".join(x for x in (d.get("prompt"), help_line) if x) or ty0

    @staticmethod
    def _generic(step) -> bool:
        """Round 14 (Q4): a step that names no prompt: a bare number, 'decline', 'pass', 'do not ...', 'skip'."""
        if not isinstance(step, str | int | float):
            return False
        low = str(step).strip().rstrip("!").strip().lower()
        return bool(re.match(r"^(?:\d+|decline|pass|no|skip|do not\b.*|don't\b.*)$", low))

    @staticmethod
    def _own_label(step, d: dict) -> bool:
        """Fix round 4 (h3a_s5 L77): a 'do not ...' step that is word for word one of this prompt's option labels
        ('do not ignore' at spell_immunity) names the prompt; it is not a generic step. A plain 'decline' / 'pass' /
        number stays generic whatever the labels say."""
        low = str(step).strip().rstrip("!").strip().lower()
        if not re.match(r"^(?:do not|don't)\b", low):
            return False
        return any(low == str(o.get("label") or "").strip().lower() for o in d.get("options") or [])

    @staticmethod
    def _bare(step) -> bool:
        return isinstance(step, int | float) or (isinstance(step, str) and bool(re.match(r"^\s*\d+\s*!?$", step)))

    def _chain_ok(self, plan: list, i: int, d: dict, prev_type: str | None) -> bool:
        """A bare number at a prompt the agent was not shown. S320 (triage8 (e) / M1, 013p2 l135: ['3', '1', '3']
        healed Griza, as the heal list had dropped the ally just damaged; 000p2 l213: ['2', '1'] healed M7 at a
        Salvage the Flesh choice never shown): a number is a position in the menu the seat was SHOWN, so an unseen
        menu stops the plan and is shown (round 12b's chain after a bare number is gone). The one exception is a
        number that is its own value: an amount prompt whose option N is 'amount N'. `plan`, `i`, `prev_type`: kept
        for the callers."""
        del prev_type
        step = plan[i] if 0 <= i < len(plan) else None
        if i <= 0 or not self._bare(step):
            return False
        n = str(int(step)) if isinstance(step, int | float) else str(int(str(step).strip().rstrip("!").strip()))
        o = next((x for x in d.get("options") or [] if str(x.get("code")) == n), None)
        return bool(o) and str(o.get("label") or "").strip().lower() == f"amount {n}"

    @staticmethod
    def _staged_named(name: str, d: dict) -> tuple[str | None, int | None]:
        """(card, staged index) of the staged entry a place step names (lower case): the whole name first, then the
        start of one ("place Muq'Tovor near M3"); 'Knight (staged 2)' for a card staged twice. (None, None): none."""
        want = None
        ms = re.match(r"^(.+?)\s*\(staged\s+(\d+)\)$", name)
        if ms:
            name, want = ms.group(1).strip(), int(ms.group(2))
        for exact in (True, False):
            for k, st in enumerate(d.get("staged") or [], 1):
                # round 11b: the shown number is the entry's own (`no`, kept until it is placed); the answer sends
                # its index
                idx, cn = int(st.get("idx") or k), str(st.get("card")).lower()
                no = int(st.get("no") or idx)
                hit = cn == name if exact else re.match(re.escape(name) + r"(?![\w'])", cn)
                if name and hit and (want is None or no == want):
                    return st["card"], idx
        # round 17 (M14): words inside exactly one staged card's name ('place Bahig near M3')
        rx = re.compile(r"(?<![\w'])" + re.escape(name) + r"(?![\w])") if name else None
        sub = [
            (st["card"], int(st.get("idx") or k), int(st.get("no") or st.get("idx") or k))
            for k, st in enumerate(d.get("staged") or [], 1)
            if rx and rx.search(str(st.get("card")).lower())
        ]
        sub = [x for x in sub if want is None or x[2] == want]
        if sub and len({c for c, _, _ in sub}) == 1:
            return sub[0][0], sub[0][1]
        return None, None

    @staticmethod
    def _grant_reach_row(low: str, d: dict) -> tuple | None:
        """Faults7 review P11 (the Lua grant reach rows, "move to reach E1 melee" / "... ranged"; an older side's
        "move to reach E1 (melee)"): at a granted-move prompt, 'move to reach E1 [melee|ranged]' (either form) is the
        grant's row for that enemy, never the ordinary move's reach spot. (code, None, None), an error triple when
        the rows for that enemy do not settle it, or None when the prompt lists no grant row for it."""
        m = re.match(r"^move\s+to\s+reach\s+([me]\d+)(?:\s+\(?(melee|ranged)\)?)?$", low)
        if not m or not str(d.get("type") or "").startswith("action_granted"):
            return None

        # verifier item 5: the row's own fields (agent_view reach_target / reach_kind) name its enemy and kind; the
        # label is read only for an older game side that sends neither
        def target(o):
            if o.get("reach_target"):
                return str(o["reach_target"]).upper()
            t = re.match(r"^move to reach ([me]\d+)(?![\w])", str(o.get("label") or ""), re.I)
            return t.group(1).upper() if t else None

        rows = [o for o in d.get("options") or [] if target(o) == m.group(1).upper()]
        if not rows:
            return None

        def kind(o):
            rk = str(o.get("reach_kind") or "").lower()
            if rk in ("melee", "ranged"):
                return rk
            if o.get("reach_target"):
                return None
            k = re.search(r"\b(melee|ranged)\b", str(o.get("label") or ""), re.I)
            return k.group(1).lower() if k else None

        hit = [o for o in rows if not m.group(2) or kind(o) == m.group(2)]
        if len(hit) == 1:
            return hit[0]["code"], None, None
        forms = " or ".join(f"'move to reach {m.group(1).upper()} {kind(o)}'" for o in rows if kind(o))
        return (
            None,
            None,
            f"the grant lists {forms or 'its own rows'} for {m.group(1).upper()}: name one (nothing was sent)",
        )

    def _match_step(self, step, d: dict, first: bool) -> tuple[str | None, object | None, str | None]:
        """(option code, raw value, error) for one plan step at decision d. A bare option code is accepted only
        for the decision the agent was shown (`first`): codes are positions in that one menu."""
        opts = d.get("options") or []
        self._learn_labels(d)
        # 'N!' is option N with the round-9 stops overridden (_match reads the '!')
        bang = isinstance(step, str) and bool(re.match(r"^\s*\d+\s*!$", step))
        if bang:
            step = step.strip().rstrip("!").strip()
        if isinstance(step, int | float) or (isinstance(step, str) and step.strip().isdigit()):
            if not first:
                # round 14 (review11a Y15(4)): the form that names an option of THIS prompt (shown below)
                ty = str(d.get("type") or "")
                if ty == "deploy_place":
                    form = "'place <card> X,Z' or 'place <card> near M1'"
                elif ty in ("action_choose_action", "action_select_unit"):
                    form = "'attack E2', 'activate M3', 'end'"
                else:
                    lab = next((str(o.get("label")) for o in opts if o.get("label")), "")
                    form = f"its label, e.g. '{lab}'" if lab else "its label"
                return (
                    None,
                    None,
                    # S292 (A14): the plan reached a prompt the last reply did not show
                    f"option code {step} names a position in a menu you have not seen: a bare number answers only the "
                    f"prompt your last reply showed, and the plan reached a new one (this {ty} prompt, shown below); "
                    f"name its option: {form}",
                )
            code = str(int(step))
            o = next((x for x in opts if x["code"] == code), None)
            if o:
                same = self._dup_labels(d).get(str(o.get("label")))
                if same and not bang and not (o.get("husk") or o.get("husk_id")):
                    # round 15 (review12b B3): a bare number never chooses between rows printing the same words
                    return (
                        None,
                        None,
                        f"options {', '.join(same)} print the same label ({o.get('label')}) and nothing in the "
                        f"prompt tells them apart: nothing was sent ('{code}!' sends it as it is)",
                    )
                return code, None, None
            return None, None, f"no option {code}"
        if isinstance(step, str):
            s = step.strip()
            low = s.lower()
            force = low.endswith("!")
            if low.startswith("runefold ") and d.get("type") in ("action_choose_action", "action_granted_ap_choose"):
                self._pick_card = low[9:].rstrip("!").strip()  # round 15 (C5): its runefold_pick takes that card
            # a grant the cast's target cannot use: say so before the cast (the bridge's grant_warning)
            gw = dict(d.get("grant_warning") or {})
            mt = re.match(r"^cast\s+(.+?)\s+(?:on\s+)?([me]\d+)(?:\s*\([^)]*\))?\s*!?$", low)
            if mt:
                per = d.get("grant_warning_targets") or {}
                for card, by in per.items():
                    if str(card).lower() == mt.group(1).strip() and isinstance(by, dict):
                        why = by.get(mt.group(2).upper())
                        if why:
                            gw[card] = str(why)
            mc = CAST_STEP.match(low)
            mc = mc if mc and mc.group(1) == "cast" else None
            after = list(getattr(self, "_plan_after", None) or [])
            nx = (after or [None])[0]
            # S317 (triage7 H1, g006p1 l79 and six more: 'cast Adrenaline Rush on M1' stopped because M2 and M4 had no
            # target): the note lists only the allies WITHOUT an attack target (agent_view.lua AB.grant_use), so the
            # stop needs the named ally ('on M1', or a plan step naming one unit right after the cast) to be listed
            named = None
            if mc:
                one = re.fullmatch(r"\s*([me]\d+)\s*(?:\([^)]*\))?\s*", str(mc.group(3) or mc.group(4) or ""))
                named = one.group(1).upper() if one else None
            if mc and named is None and isinstance(nx, str) and re.fullmatch(r"\s*[mM]\d+\s*!?\s*", nx):
                named = nx.strip().rstrip("!").strip().upper()
                nx = after[1] if len(after) > 1 else None
            for card, note in (d.get("grant_notes") or {}).items():
                if mc and str(card).lower() == mc.group(2).strip():
                    row = re.search(rf"(?:^|;)\s*{named}:\s*(no attack target[^;]*)", str(note)) if named else None
                    nk = re.match(r"^\s*(attack|charge)\b", nx, re.I) if isinstance(nx, str) else None
                    # S320 (triage8 H8, g013p1 l42: 'charge E2' stopped while the note said "M2: ... only a charge or a
                    # move or a shift"): the note's "no attack target" counts attacks from where the unit stands; a
                    # 2-AP grant's charge is its own use, listed in the row ("a charge"), so a charge step stops only
                    # when the named ally's row has no charge
                    if (
                        not force
                        and row
                        and nk
                        and not (nk.group(1).lower() == "charge" and re.search(r"\ba charge\b", row.group(1)))
                    ):
                        # S313 (E21, g010p1: Unstoppable Rush cast for 4 echo, then the plan's 'charge E5' refused):
                        # the grant cannot attack, and the plan's next step is an attack
                        needs = (
                            "an attack target or a charge (its row lists no charge)"
                            if nk.group(1).lower() == "charge"
                            else "an attack target"
                        )
                        return (
                            None,
                            None,
                            (
                                f"{card}: {note}; {named} has none, and your next step '{nx}' needs {needs} "
                                "(nothing was sent; end the "
                                "step with '!' to send it as written)"
                            ),
                        )
                    self.events.append(f"(note: {card}: {note})")
            for card, why in (d.get("cast_warning") or {}).items():
                gw[card] = (gw[card] + "; " + str(why)) if card in gw else str(why)
            if mc and isinstance(gw, dict) and not force:
                for card, why in gw.items():
                    if str(card).lower() == mc.group(2).strip():
                        return None, None, f"{card}: {why} (end the step with '!' to send it as written)"
            # an option whose whole label is the step ('done', 'decline', 'I go first') wins over a keyword
            low = low.rstrip("!").strip()
            # S181 item 7 (LIVE08: 'move toward E2 (Stitched Corpse)', the menu's label, refused once the menu
            # changed): the menu's own label is the same step as 'move toward E2': the unit's own card name and the
            # label's other tails (MENU_TAILS, fix round T-D) are dropped; another card's name in brackets is
            # refused (which unit was meant is not known)
            gr = self._grant_reach_row(low, d)
            if gr:
                return gr
            mb = re.match(r"^(move\s+(?:toward|to\s+reach)\s+)([me]\d+|husk_\d+)(\s*[(\[@].*)$", low)
            if mb:
                gid = mb.group(2).upper() if mb.group(2)[0] in "me" else mb.group(2)
                card = str((self.units_now.get(gid) or {}).get("card") or "")
                rest = MENU_TAILS.sub(" ", mb.group(3))
                for b in re.findall(r"\(([^()]*)\)", rest):
                    b = b.strip()
                    if (not card or b != card.lower()) and not re.match(
                        r'^(?:[\d.]+" left|gets there|ends in claim range: [\d.]+" rim to rim|ends [\d.]+" short of claim '
                        r'range(?: in a straight line)?|ends [\d.]+" from [me]\d+, rim to rim)$',
                        b,
                    ):
                        named = next((m for m in re.findall(r"\(([^()]*)\)", s) if m.strip().lower() == b), b)
                        what = "a husk" if gid.startswith("husk_") else (card or "not on the board now")
                        return None, None, f"{gid} is {what}, not {named}: nothing was sent"
                low = (mb.group(1) + mb.group(2) + " " + re.sub(r"\([^()]*\)", " ", rest)).strip()
                low = re.sub(r"\s+", " ", low)
            # round 14 (review11c V9): a step is consumed only by the prompt type it was written for: 'I go first' /
            # 'defer' answer the first-activator prompt, never deploy_order (who deploys first)
            if (
                low in ("i go first", "go first", "defer")
                and d.get("type") not in ("deploy_order", "action_first_activator")
                and not any(str(o.get("label")).lower() == low for o in opts)
            ):
                # round 15 (review12c C15): the prompt the step belongs to, and when it was answered
                fa = self.first_answer
                return (
                    None,
                    None,
                    f"{s!r} answers the first-activator prompt (action_first_activator); this is a {d.get('type')} "
                    "prompt"
                    + (
                        (
                            f" (the first-activator prompt was answered at #{fa[0]}: {fa[1]})"
                            if fa[0] is not None
                            else f" (the first-activator prompt was answered: {fa[1]})"
                        )
                        if fa and fa[2] == d.get("round", self.round_now)
                        else ""
                    ),
                )
            if d.get("type") == "deploy_order":
                if low in ("i go first", "go first", "defer") and first:
                    # S181 item 1 (LIVE08: 'I go first' refused here): at the deploy-order prompt the agent was SHOWN
                    # the words can only mean who deploys first; a later step of a plan written before it may mean
                    # the first activator, so there it is still refused (below)
                    low = "opponent deploys first" if low == "defer" else "i deploy first"
                if low in ("i go first", "go first", "defer"):
                    labs = " / ".join(f"'{o.get('label')}'" for o in opts)
                    return (
                        None,
                        None,
                        f"{s!r} answers the first-activator prompt; this deploy_order prompt asks who DEPLOYS first "
                        f"({labs}): send 'I deploy first' or 'opponent deploys first' (or the number)",
                    )
                # round 17 (review14a J11: 'the opponent deploys second' refused): the "second" forms say the same
                low_d = re.sub(r"^the\s+", "", low)
                alias = {
                    "i deploy second": "opponent deploys first",
                    "deploy second": "opponent deploys first",
                    "me second": "opponent deploys first",
                    "opponent deploys second": "i deploy first",
                    "opponent second": "i deploy first",
                    "enemy deploys second": "i deploy first",
                    "enemy deploys first": "opponent deploys first",
                    "the opponent deploys first": "opponent deploys first",
                }
                low_d = alias.get(low_d, low_d)
                if low_d in ("i deploy first", "deploy first", "opponent deploys first", "opponent first"):
                    want = "opponent" in low_d
                    o = next(
                        (x for x in opts if ("opponent" in str(x.get("label")).lower()) == want and "first" in
                         str(x.get("label")).lower()),
                        None,
                    )  # fmt: skip
                    if o:
                        return o["code"], None, None
            if (
                low in ("end_granted", "end granted", "end the grant", "end the grant (end_granted)")
                and d.get("type") == "action_granted_ap_choose"
            ):
                # S181 fix round T-G D1: the give-up option by its label ("end the grant (end_granted)") or the
                # engine's word, as before the relabel (a recorded payload's label is "end_granted")
                o = next(
                    (x for x in opts if x.get("kind") == "end_granted" or "end_granted" in str(x.get("label"))), None
                )
                if o:
                    return o["code"], None, None
            if low in ("pass", "forfeit", "pass the bid") and d.get("type") in (
                "initiative_bid_holder",
                "initiative_bid_challenger",
            ):
                o = next((x for x in opts if str(x.get("label")).lower() in ("pass the bid", "pass", "forfeit")), None)
                if o:
                    return o["code"], None, None
            # round 15 (review12d D3): a 'move toward X' / 'move to reach X' step always takes the bridge's route
            # (its progress, NO CLOSER, own-blocker, tiny-move and Hazardous checks), never the engine menu's option
            # of the same label ("move toward husk_2 (12.5" left)"), which skipped every one of them
            routed = d.get("type") == "action_choose_action" and bool(re.match(r"^move\s+(?:toward|to\s+reach)\b", low))
            if d.get("type") == "spell_immunity" and low in ("immune", "ignore", "ignore it"):
                # S292 (A7, 020_p1: the label flips between 'immune' and 'ignore'; the earlier word was refused): either
                # word names the ignore row
                o_im = next((o for o in opts if str(o.get("label")).strip().lower() in ("immune", "ignore")), None)
                if o_im:
                    return o_im["code"], None, None
            exact = [] if routed else [o for o in opts if str(o.get("label")).lower() == low]
            # the label as the menu prints it, with its point: 'place Umberland Shade@(9.9,-4.2)'; round 15
            # (review12b B10): the label less its bracket ("(its base overlaps option 1, 2: not both)") too
            low_pt = low.replace(" @", "@")
            exact = exact or [
                o
                for o in opts
                if o.get("x") is not None
                and low_pt
                in (
                    f"{str(o.get('label')).lower()}@({_num(o['x'])},{_num(o['z'])})",
                    re.sub(r"\s*\([^()]*\)\s*$", "", str(o.get("label"))).strip().lower()
                    + f"@({_num(o['x'])},{_num(o['z'])})",
                )
            ]
            # round 13 (review10a T5, T12(4)): a listed option first, everywhere: its label without the card name
            # in brackets ('target M9' for "target M9 (Rogarth, the Breaker)", 'skill Reforge Horned Helmet M6')
            exact = exact or [
                o
                for o in opts
                if not routed and re.sub(r"\s*\([^()]*\)\s*$", "", str(o.get("label"))).strip().lower() == low
            ]
            # round 17 (review14d M14: 'claim Reaper's Edge for M2 at husk_1' refused against "claim Reaper's Edge for
            # M2 (Spellbound Bahig'udjin) at husk_1 (0,-1)"): the label with every bracket left out
            exact = exact or [
                o
                for o in opts
                if not routed
                and "(" in str(o.get("label"))
                and " ".join(re.sub(r"\([^()]*\)", " ", str(o.get("label"))).lower().split()) == " ".join(low.split())
            ]

            # round 18 (review15c S8: 'discard Consume Carcass for a move of up to 3' against "discard Consume Carcass
            # (2) for a move of up to 3\""): brackets and inch marks left out on BOTH sides
            def _bare(t: str) -> str:
                return " ".join(re.sub(r"\([^()]*\)|[\"”″]", " ", t).lower().split())

            exact = exact or [o for o in opts if not routed and _bare(str(o.get("label"))) == _bare(low)]
            # round 15 (B3): a duplicated label named with its husk, as the OPTIONS line prints it ('... at husk_5')
            exact = exact or [
                o
                for o in opts
                if (o.get("husk") or o.get("husk_id"))
                and f"{str(o.get('label')).lower()} at {str(o.get('husk') or o.get('husk_id')).lower()}" == low
            ]
            if len(exact) > 1 and self._dup_labels(d).get(str(exact[0].get("label"))):
                return (
                    None,
                    None,
                    f"{len(exact)} options print {exact[0].get('label')!r}: "
                    + (
                        "name one with its husk as the OPTIONS line prints it ('... at husk_N')"
                        if any(o.get("husk") or o.get("husk_id") for o in exact)
                        # round 17 (M6): the husk words only for rows that carry a husk
                        else f"name one by its number ({', '.join(str(o['code']) for o in exact)}) with '!' ('N!')"
                    )
                    + "; nothing was sent",
                )
            if exact:
                o = exact[0]
                if o.get("kind") == "skill":
                    err = self._skill_step_check(o, str(o.get("target") or ""), force)
                    if err:
                        return None, None, err
                return o["code"], None, None
            mp = re.match(r"^place\s+(?:at\s+)?\(?\s*(-?[\d.]+)\s*,\s*(-?[\d.]+)\s*\)?$", low)
            mpn = re.match(r"^place\s+(?:(.+?)\s+)?near\s+([me]\d+)$", low)
            # round 11 (review8 B10): a staged card by name at a point, 'place Knight 3,4' / 'place Knight at 3,4'
            mpc = (
                None
                if mp or mpn
                # round 15 (review12b B10): 'place <card>@(X,Z)', the menu's own form, too
                else re.match(r"^place\s+(.+?)(?:\s+at\s+|\s*@\s*|\s+)\(?\s*(-?[\d.]+)\s*,\s*(-?[\d.]+)\s*\)?$", low)
            )
            if (mp or mpn or mpc) and not str(d.get("type")).startswith("turn:placement"):
                if d.get("type") != "deploy_place":
                    return None, None, "'place' answers the deploy_place prompt only"
                idx = None  # the staged entry the step names ('place Muq'Tovor near M3', 'place Knight (staged 2) ..')
                if mpc:
                    raw = re.match(r"^place\s+(.+?)(?:\s+at\s+|\s*@\s*|\s+)\(?\s*-?[\d.]+\s*,", s, re.I)
                    card, idx = self._staged_named(mpc.group(1).strip(), d)
                    if not card:
                        return None, None, f"{(raw.group(1) if raw else mpc.group(1))!r} is not staged now"
                    x, z = float(mpc.group(2)), float(mpc.group(3))
                    for o in opts:
                        if (
                            o.get("kind") == "place"
                            and o.get("x") is not None
                            and abs(o["x"] - x) < 0.15
                            and abs(o["z"] - z) < 0.15
                            and int(o.get("staged_idx") or d.get("staged_idx") or 1) == idx
                        ):
                            return o["code"], None, None
                    err = self._place_check(x, z, card, force)
                    if err:
                        return None, None, err
                    return None, {"staged_idx": idx, "position": [x, z]}, None
                if mpn:
                    near = mpn.group(2).upper()
                    name = (mpn.group(1) or "").strip()
                    card = None
                    if name:
                        card, idx = self._staged_named(name, d)
                    if name and not card:
                        return None, None, f"{mpn.group(1)!r} is not staged now"
                    q = self._step_query("place_near", unit=near, name=card)
                    if q.get("x") is None:
                        # round 17 (review14c L10: "... does not answer it: no place near M3: ..." read as a wrong
                        # prompt): the fact, and the units of yours that have a free point next to them now
                        return None, None, self._near_failed(near, card, q)
                    ci = q.get("closes_in")
                    ci = ci if isinstance(ci, list) else []
                    if (ci or q.get("closes_self")) and not force:
                        # round 17 (review14b K2, review14c K2 / L13: 'place near M8' closed in M1, M2, then
                        # Muq'Tovor, with no word): the Lua side's closes-in fact on the chosen point
                        txt = q.get("closes_text") or (
                            f"closes in your {', '.join(str(u) for u in ci)} (no legal move while this unit stands there; activate this unit first to free them)"
                        )
                        return (
                            None,
                            None,
                            f"place near {near} at ({_num(q['x'])},{_num(q['z'])}): {txt} (nothing was sent; end the "
                            "step with '!' to send it as written)",
                        )
                    # round 13b: the point's facts (the Lua side's `note`: the nearest enemy, a Frenzied unit's charge
                    # duty, Death Throes there) beside its warning
                    said = "; ".join(str(q[k]) for k in ("warning", "note") if q.get(k))
                    if said:
                        self.events.append(f"(place near {near} at ({_num(q['x'])},{_num(q['z'])}): {said})")
                    if idx is None and q.get("staged_idx"):
                        idx = int(q["staged_idx"])
                    if idx is not None:
                        # the named entry, never a listed point of another staged unit
                        return None, {"staged_idx": idx, "position": [q["x"], q["z"]]}, None
                    x, z = q["x"], q["z"]
                else:
                    x, z = float(mp.group(1)), float(mp.group(2))
                # round 13 (review10d X1): a bare point places the staged unit the prompt names, never another
                # staged unit's listed point there
                want = int(d.get("staged_idx") or 1)
                for o in opts:
                    if (
                        o.get("kind") == "place"
                        and o.get("x") is not None
                        and abs(o["x"] - x) < 0.15
                        and abs(o["z"] - z) < 0.15
                        and int(o.get("staged_idx") or want) == want
                    ):
                        return o["code"], None, None
                if mp:
                    # round 9 (review6 c13): a custom point in Hazardous terrain stops (the listed points say it)
                    want_i = int(d.get("staged_idx") or 1)
                    card = next(
                        (
                            st.get("card")
                            for k, st in enumerate(d.get("staged") or [], 1)
                            if int(st.get("idx") or k) == want_i
                        ),
                        None,
                    )
                    err = self._place_check(x, z, card, force)
                    if err:
                        return None, None, err
                return None, {"staged_idx": int(d.get("staged_idx") or 1), "position": [x, z]}, None
            # a point answers a position prompt: 'at X,Z' or a bare 'X,Z'
            # round 12b (review9 B16(1)): also '@(X,Z)' (the option's own point) and at a granted move's prompt; at
            # any prompt a point names the listed option at that point
            mpt = re.match(r"^(?:at\s+)?@?\(?\s*(-?[\d.]+)\s*,\s*(-?[\d.]+)\s*\)?$", low)
            if mpt:
                x, z = float(mpt.group(1)), float(mpt.group(2))
                for o in opts:
                    if o.get("x") is not None and abs(o["x"] - x) < 0.15 and abs(o["z"] - z) < 0.15:
                        return o["code"], None, None
                if str(d.get("type")) == "action_granted_choose":
                    # S292 (A20, 027_p2: 'at 0.5,14' at Dreadful Command's grant -> "no option named"): at a grant's
                    # choice a point is the granted move there (the 'move X,Z' step below)
                    low = f"move {mpt.group(1)},{mpt.group(2)}"
                    mpt = None
                elif str(d.get("type")) == "action_choose_action":
                    # S292 fix round (C5: a point written for a position prompt that never opened, after a cancelled
                    # cast, became a paid move): at the action menu a bare point is not sent
                    return (
                        None,
                        None,
                        f"'{s}' is a point, and this is {d.get('unit')}'s action menu, not a position prompt (nothing "
                        f"was sent; 'move {mpt.group(1)},{mpt.group(2)}' moves there and pays the move's AP)",
                    )
            if mpt:
                x, z = float(mpt.group(1)), float(mpt.group(2))
                if re.search(r"(position|point|granted_move)", str(d.get("type"))):
                    if str(d.get("type")).startswith("action_granted") and d.get("unit"):
                        # round 15 (review12c C2 / C12): a granted destination the move check judges not legal;
                        # faults7 #21 (Londriel b1i_s1 #102: a typed point at the Liastrum Stride grant entered
                        # Hazardous 3 unstopped): the typed move's stops too (_hazard_check: Hazardous, the Lua
                        # `stops` with Overwatch and engagement, a husk left)
                        bad = self._hazard_check(d, x, z, s.endswith("!"))
                        if isinstance(bad, tuple):
                            x, z = bad
                        elif bad:
                            return None, None, bad
                    return None, {"destination": [x, z]}, None
            # review9b N19: terrain and husk placement at any point ('X,Z', 'terrain at X,Z yaw N', 'husk X,Z'); a
            # listed option at that point (and yaw) first, else the point is sent for the engine's own check
            if str(d.get("type")).startswith("turn:placement"):
                mpl = re.match(
                    r"^(?:(?:terrain|husk|place)\s+)?(?:at\s+)?@?\(?\s*(-?[\d.]+)\s*,\s*(-?[\d.]+)\s*\)?"
                    r"(?:\s+yaw\s+(-?[\d.]+))?$",
                    low,
                )
                if mpl:
                    x, z = float(mpl.group(1)), float(mpl.group(2))
                    yaw = float(mpl.group(3)) if mpl.group(3) is not None else None
                    for o in opts:
                        nums = re.findall(r"-?[\d.]+", str(o.get("label")))
                        at = len(nums) >= 2 and abs(float(nums[0]) - x) < 0.15 and abs(float(nums[1]) - z) < 0.15
                        if at and (yaw is None or (len(nums) >= 3 and abs(float(nums[2]) - yaw) < 0.5)):
                            return o["code"], None, None
                    return None, {"destination": [x, z], **({"yaw": yaw} if yaw is not None else {})}, None
            # round 12c: an equip picker's bearer (kind "equip", label "equip X on M2 (card)") by the usual forms:
            # 'M2', 'target M2', 'on M2', 'equip M2', 'equip X on M2', 'X on M2' (an item named must be the option's)
            eqs = [o for o in opts if o.get("kind") == "equip" and o.get("target")]
            meq = re.match(
                r"^(?:target\s+|on\s+|equip\s+(?:(.+?)\s+)?on\s+|equip\s+|(.+?)\s+on\s+)?([me]\d+)(?:\s*\([^)]*\))?$",
                low,
            )
            if eqs and meq:
                item = (meq.group(1) or meq.group(2) or "").strip()
                hits = [
                    o
                    for o in eqs
                    if str(o["target"]).lower() == meq.group(3)
                    and (not item or str(o.get("card") or "").lower().startswith(item))
                ]
                if len({str(o.get("card")).lower() for o in hits}) == 1:
                    return hits[0]["code"], None, None
                if hits:
                    return None, None, f"several items can go on {meq.group(3).upper()}: name one ('equip X on M2')"
                return (
                    None,
                    None,
                    f"no equip on {meq.group(3).upper()} at this prompt" + (f" of {item!r}" if item else ""),
                )
            # round 12c: a bare unit id at a prompt whose one option names that unit (Essence Burst's enemy, Triumvirate
            # Liturgy's ally, a trigger of that unit): that option's code (the engine's own answer goes with it)
            mid = re.match(r"^([me]\d+)(?:\s*\([^)]*\))?$", low)
            if mid and str(d.get("type")) not in ACTION_TYPES:
                hits = [o for o in opts if str(o.get("target") or "").lower() == mid.group(1)]
                if len(hits) == 1:
                    return hits[0]["code"], None, None
            # several targets at once: 'targets E1, E2'
            mtg = re.match(r"^targets?\s+([me]\d+(?:\s*,\s*[me]\d+)*)$", low)
            if mtg:
                ts = [t.strip().upper() for t in mtg.group(1).split(",")]
                # round 13 (review10a T5): one unit named at a prompt that lists it is that option (Reforge's target
                # sends {target_id, confirmed}); a raw list only for a multi-target picker or several units
                one = [o for o in opts if str(o.get("target") or "").upper() == ts[0]]
                if len(ts) == 1 and len(one) == 1 and not isinstance(d.get("multi"), dict):
                    return one[0]["code"], None, None
                return None, {"targets": ts}, None
            mea = END_ALL.match(low)
            if mea:
                # round 14 (review11d / v22 p1): 'end all except M1[, M4]' leaves those units to activate
                self._ea_except = set(step_targets(mea.group(1))) if mea.group(1) else set()
                step = {"end_all": True, "force": force}
            me_ = re.match(r"^equip\s+(.+?)\s+on\s+([me]\d+)$", low)
            if me_:
                for o in opts:
                    if (
                        o.get("kind") == "equip"
                        and str(o.get("card") or "").lower() == me_.group(1).strip()
                        and str(o.get("target") or "").lower() == me_.group(2)
                    ):
                        return o["code"], None, None
                return None, None, f"no equip of {me_.group(1)!r} on {me_.group(2).upper()} at this prompt"
            m = re.match(r"^(move|shift)\s+(?:to\s+)?\(?\s*(-?[\d.]+)\s*,\s*(-?[\d.]+)\s*\)?$", low)
            m2 = re.match(r"^move\s+toward\s+(\S+?)(?:\s*,\s*(-?[\d.]+))?(?:\s+max\s+([\d.]+))?(\s+all)?$", low)
            m3 = re.match(r"^move\s+to\s+reach\s+(\S+?)(?:\s+(ranged|melee))?$", low)
            if isinstance(step, dict):
                pass
            elif m:
                step = {m.group(1): [float(m.group(2)), float(m.group(3))], "force": force}
            elif m3:
                step = {"move_reach": m3.group(1).upper(), "force": force, "kind": m3.group(2)}
            elif m2:
                tgt = (
                    [float(m2.group(1)), float(m2.group(2))]
                    if m2.group(2) is not None
                    else (m2.group(1).upper() if re.match(r"^[me]\d+$", m2.group(1)) else m2.group(1))
                )
                step = {
                    "move_toward": tgt,
                    "max": float(m2.group(3)) if m2.group(3) else None,
                    "all": bool(m2.group(4)),
                    "force": force,
                }
            elif low in ("end", "end activation", "done"):
                step = {"end": True, "force": force, "word": low}
            else:
                m = re.match(r"^(attack|charge)\s+(\S+?)\s*!?$", s, re.I)
                if m:
                    step = {m.group(1).lower(): m.group(2).upper(), "force": force}
                else:
                    m = CAST_STEP.match(s.strip())
                    if m:
                        step = {m.group(1).lower(): m.group(2).strip(), "force": force}
                        if m.group(3) or m.group(4):
                            step["target"] = step_target(m)
                    else:
                        # an option by its name: the whole label, or its start up to a word end ('activate M3'
                        # names M3, never M31; 'I go first', 'pass')
                        hits = [o for o in opts if str(o.get("label")).lower() == low]
                        hits = hits or [
                            o for o in opts if re.match(re.escape(low) + r"(?![\w])", str(o.get("label")).lower())
                        ]
                        mw = re.match(r"^(\w+)\s+(.+)$", low)
                        if not hits and mw:
                            # round 17 (review14d M14: 'stage Bahig' for "stage Spellbound Bahig'udjin"): the verb, then
                            # words found inside exactly one option's label of that verb
                            rx = re.compile(r"(?<![\w'])" + re.escape(mw.group(2).strip()) + r"(?![\w])")
                            sub = [
                                o
                                for o in opts
                                if str(o.get("label")).lower().startswith(mw.group(1) + " ")
                                and rx.search(str(o.get("label")).lower()[len(mw.group(1)) + 1 :])
                            ]
                            if len({str(o.get("label")) for o in sub}) == 1:
                                hits = sub
                        if len(hits) >= 1:
                            return hits[0]["code"], None, None
                        # round 15 (review12c C5: 'runefold Liastrum Discharge' refused while the action, labelled
                        # with another card, opened exactly that pick): the runefold action with the card named, its
                        # runefold_pick answered with that card
                        mrf = re.match(r"^runefold\s+(.+)$", low)
                        rf = [o for o in opts if str(o.get("label")).lower().startswith("runefold")]
                        if mrf and rf:
                            want = mrf.group(1).strip()
                            cards = [str(c) for c in rf[0].get("cards") or [] if c]
                            if cards and not any(c.lower().startswith(want) for c in cards):
                                return None, None, f"runefold offers {', '.join(cards)} now, not {want!r}"
                            self._pick_card = want
                            return rf[0]["code"], None, None
                        # round 13 (review10b U13): the two steering cases the pilots looped on
                        mh = re.match(
                            r"^(reach|threats|odds|combos|husks|kill[-_ ]plan|deck|rules|state|orders)\b", low
                        )
                        if mh:
                            return None, None, f"{mh.group(1)!r} is its own command (a helper), not a plan step"
                        if ORDER_FORM.match(low):
                            # S292 (A16, 048_p1: 'decline everkeep_reliquary always' inside an act -> "no option
                            # named ..."): an order form is a standing order, sent with its own command
                            return (
                                None,
                                None,
                                f"{s.rstrip('!').strip()!r} is a standing order, not a plan step: send it with "
                                f"'orders {s.rstrip('!').strip()}' (nothing was sent)",
                            )
                        ma = re.match(r"^activate\s+([me]\d+)$", low)
                        if ma and d.get("type") == "action_choose_action" and d.get("unit"):
                            return (
                                None,
                                None,
                                f"{d['unit']} is the active unit ({_num(d.get('ap'))} AP): 'end' it first; activations "
                                f"alternate, so 'activate {ma.group(1).upper()}' goes in a later act",
                            )
                        # S267 (B): a verb the Lua side left out with the engine's reason (`gated`: Spirit Master
                        # with no legal pair): that reason, in one clause
                        for g in d.get("gated") or []:
                            gl = str(g.get("label") or "").lower() if isinstance(g, dict) else ""
                            if gl and (low == gl or low.startswith(gl + " ")):
                                return (
                                    None,
                                    None,
                                    f"{g['label']} is not offered now: {g.get('reason')} (nothing was sent)",
                                )
                        if low in ("pass", "skip", "wait", "pass turn") and d.get("type") in (
                            "action_choose_action",
                            "action_select_unit",
                        ):
                            # S292 (A18): every unit activates once a round; an activation ends with 'end'
                            return (
                                None,
                                None,
                                f"no option named {s!r} at this prompt: there is no pass in this game (every unit "
                                "activates once a round); 'end' ends the activation",
                            )
                        return None, None, f"no option named {s!r} at this prompt"
        if not isinstance(step, dict):
            return None, None, f"cannot read step {step!r}"
        if "code" in step:
            return self._match(str(step["code"]), d, first)
        if "value" in step:
            return None, step["value"], None
        if step.get("end_all"):
            if prompt_key(d) in NEVER_AUTO:
                # S205 fix round (review F1): a decline here is the enemy attack's extra damage, never 'end all's
                return (
                    None,
                    None,
                    "'end all' does not answer a Demand Spell prompt (a decline lets the enemy attack deal its extra "
                    "damage): send a listed spell or 'decline', then 'end all'",
                )
            if d.get("type") not in ("action_choose_action", "action_select_unit"):
                dec = self._decline_opt(d)
                if dec:
                    # round 13 (review10b U4): an optional prompt (Necrophage): declined, then 'end all' goes on
                    return ("__decline_end_all!__" if step.get("force") else "__decline_end_all__"), dec["code"], None
                return (
                    None,
                    None,
                    (
                        f"'end all' answers an action menu or the unit choice; this {d.get('type')} prompt has no decline: "
                        "answer it first"
                    ),
                )
            return ("__end_all!__" if step.get("force") else "__end_all__"), None, None
        if step.get("end"):
            why = self._end_refused(d)
            if why:
                # round 12c (review9 S1): a Frenzied (or Single Minded) unit's menu leaves out the end the engine
                # refuses: never sent (the engine would refuse it), said once (the INFO line has the NOT OFFERED list)
                return (
                    None,
                    None,
                    f"the engine refuses 'end' for {d.get('unit')} now ({why}); 'end!' does not change it",
                )
            es = d.get("end_stop")
            if (
                es
                and not step.get("force")
                and d.get("type") == "action_choose_action"
                and not self._end_no_choice({"kind": "end"}, d)
            ):
                # round 15 (review12d D7, review12c C7: Rogarth (worth 9) ended in reach while one defeat gave the
                # enemy 40+): the Lua side's fact that ending now leaves a game-deciding unit in reach of an enemy
                # that can defeat it this round stops the 'end' ('end!' ends it)
                es = "; ".join(str(x) for x in es) if isinstance(es, list) else str(es)
                key = (self.round_now, str(d.get("unit")), "end_stop")
                if "summed attacks reach its hp" in es and self._exposure_seen_here(d.get("unit")):
                    # S317 (triage7 A10, g003p2 l82-83: the move's stop showed this EXPOSURE, '!' sent the move, then
                    # the 'end' at that spot stopped on the same figures): said once, a line now
                    self.stops_said.add(key)
                if key in self.stops_said:
                    # round 18 (review15c S11, review15a P7, review15d: the same end stop twice in a row, then 'end!'):
                    # once per unit per round, then a one-line fact
                    self.events.append(f"({es}: stopped once this round already, so ended)")
                    for o in opts:
                        if o.get("kind") == "end" or str(o.get("label")).startswith("end"):
                            return o["code"], None, None
                    return None, "end", None
                self.stops_said.add(key)
                return (
                    None,
                    None,
                    f"{es} (nothing was sent: {d.get('unit')} keeps its AP; 'end!' / 'end all!' ends it anyway)",
                )
            if not step.get("force") and d.get("type") == "action_choose_action" and self._last_unit(d):
                # S175 (anti-passivity round 2): a plain 'end' of the seat's last unit not yet activated, in a round
                # with no attack by the seat while BEST SHOTS lists one of this unit's attacks: stopped once a round
                ps = self._passive_stop(d, [str(d.get("unit"))])
                if ps:
                    return (
                        None,
                        None,
                        f"{ps} (nothing was sent: {d.get('unit')} keeps its AP, the last of your units this round; "
                        "'end!' ends it anyway)",
                    )
            # round 17 (review14d M13, 14a / 14b / 14c: "WARNING: M2 ends with 2 AP while legal: ..." came AFTER the
            # end, so it could change nothing, 53 lines a game): dropped; the stops before an end (a claim in reach,
            # a newly legal action, the end_stop facts) stand
            for o in opts:
                if o.get("kind") == "end" or str(o.get("label")).startswith("end"):
                    return o["code"], None, None
            if step.get("word") == "done":
                # S294 (info faults, group 18, g028p2 row 38: 'done' refused at a deploy_select whose only option was
                # "done staging"): the word matches a done / finish option too
                for o in opts:
                    if o.get("kind") in ("done", "finish") or str(o.get("label")).lower().startswith("done"):
                        return o["code"], None, None
            if d.get("type") == "action_choose_action":
                return None, "end", None
            # faults7 #39 (Auric p2p_s10 #74: 'done' refused as "no 'end' at this prompt"): the step as written
            return None, None, f"no '{step.get('word') or 'end'}' at this prompt"
        for k in ("move", "shift"):
            if k in step:
                ty_ = str(d.get("type") or "")
                if ty_ != "action_choose_action" and not re.search(r"granted|position|point", ty_):
                    # round 16 (review13d H4: 'move -6,1.6' was sent as the answer to a concurrent_trigger_order
                    # prompt and printed as a move): a move or a shift answers only an action menu, a grant or a
                    # position prompt
                    return (
                        None,
                        None,
                        f"a {ty_} prompt is open: answer it first ({self._open_prompt_hint(d)}); nothing was sent",
                    )
                x, z = step[k][0], step[k][1]
                # S294 pass 2 (group 1): a later leg of 'move toward X all' queued as this typed move
                leg = (
                    self.legs_queued.pop(
                        (self.round_now, str(d.get("unit")), round(float(x), 4), round(float(z), 4)), None
                    )
                    if k == "move"
                    else None
                )
                self._leg_hit = leg  # S320 (triage8 M13): _match_core reads it
                # S292 (B7a, 133_p1: 'shift 8.4,-5.3', the menu's own "shift@(8.4,-5.3)", stopped "exceeds speed" as the
                # rounded point): a typed point equal to a listed option is checked at the option's exact point
                for o in opts:
                    if (
                        o.get("kind") == k
                        and o.get("x") is not None
                        and abs(o["x"] - x) < 0.051
                        and abs(o["z"] - z) < 0.051
                    ):
                        x, z = float(o["x"]), float(o["z"])
                        break
                err = self._hazard_check(d, x, z, bool(step.get("force")), shift=(k == "shift"), leg=leg)
                if isinstance(err, tuple):
                    x, z = err
                elif err:
                    return None, None, err
                for o in opts:
                    if (
                        o.get("kind") == k
                        and o.get("x") is not None
                        and abs(o["x"] - x) < 0.15
                        and abs(o["z"] - z) < 0.15
                    ):
                        return o["code"], None, None
                if str(d.get("type")).startswith("action_granted"):
                    # a granted prompt reads a bare destination as a MOVE; a granted shift (Unstoppable Rush,
                    # Last Wail, Entrap the Mind) says so, or it would be moved and provoke the free hits
                    if k == "shift":
                        return None, {"action": "shift", "destination": [x, z]}, None
                    return None, {"destination": [x, z]}, None
                return None, {"action": k, "destination": [x, 1.1, z]}, None
        if "move_toward" in step or "move_reach" in step:
            ty_ = str(d.get("type") or "")
            if ty_ != "action_choose_action" and not re.search(r"granted|position|point", ty_):
                # S178 round 6 (LIVE05 D135: 'cast Liastrum Stride' then 'move toward husk_5!' sent the move to the
                # spell's ally picker, whose cancel teardown undid the cast, while the reply said "move to (x,z)"):
                # the 'move' / 'shift' branch's prompt guard, for a path move too
                return (
                    None,
                    None,
                    f"a {ty_} prompt is open: answer it first ({self._open_prompt_hint(d)}); nothing was sent",
                )
            unit = d.get("unit")
            goal = step.get("move_toward")
            if (
                isinstance(goal, str)
                and not step.get("force")
                and str(unit).upper() in [u.upper() for u in self.own_claim.get(goal.lower(), [])]
            ):
                # round 14 (review11d Q12: a second 'move toward husk_3' spent 1 AP for 0.1" inside claim range)
                return (
                    None,
                    None,
                    (
                        f"{unit} can already claim {goal} from where it stands (the HUSKS line: YOU CAN CLAIM); nothing was "
                        f"sent: {unit} keeps its AP (end the step with '!' to send it as written)"
                    ),
                )
            if (
                "move_reach" in step
                and not step.get("force")
                and "single minded" in str((self.units_now.get(str(unit)) or {}).get("skills") or "").lower()
            ):
                # S292 (FAQ, Single Minded): its unit performs only moves or only attacks in an activation: never a
                # move and then an attack (no charge, no shift either)
                return (
                    None,
                    None,
                    # S320 (triage8 L-P5, 004p1 R3 / 005p1 R4: read as a refusal of the move, which is legal): '!'
                    f"'move to reach {str(step['move_reach']).upper()}' is a move and then an attack: {unit} has Single "
                    "Minded (only moves or only attacks in one activation; no charge, no shift), so no attack follows "
                    "this move; nothing was sent (end the step with '!' to make the move alone)",
                )
            if "move_reach" in step:
                q = self._step_query(
                    "reach_point",
                    strict=True,
                    unit=unit,
                    target=step["move_reach"],
                    **({"kind": step["kind"]} if step.get("kind") else {}),
                )
                tgt_id = str(step["move_reach"]).upper()
                force_r = bool(step.get("force"))
                eng = q.get("engaged") if isinstance(q.get("engaged"), list) else []
                rq = q.get("ranged") if isinstance(q.get("ranged"), dict) else None
                rq_eng = rq.get("engaged") if rq and isinstance(rq.get("engaged"), list) else []
                if (
                    not force_r
                    and eng
                    and q.get("x") is not None
                    and str(q.get("kind") or "melee") != "ranged"
                    and step.get("kind") != "melee"
                    and rq
                    and rq.get("x") is not None
                    and not rq_eng
                ):
                    # round 17 (review14c L3: a melee+ranged carrier sent to a melee landing engaged with E2 and five
                    # more, while a shot needed none): the Lua landing kind; an unengaged ranged spot exists
                    return (
                        None,
                        None,
                        f"'move to reach {tgt_id}' would land at ({_num(q['x'])},{_num(q['z'])}) for a melee attack, "
                        f"ENGAGED with {', '.join(str(x) for x in eng)} there; an unengaged spot for a ranged attack "
                        f"exists: 'move {_num(rq['x'])},{_num(rq['z'])}' then 'attack {tgt_id}' (nothing was sent: "
                        f"{unit} keeps its AP; 'move to reach {tgt_id}!' takes the melee spot)",
                    )
                dq = q.get("dash") if isinstance(q.get("dash"), dict) else None
                if dq and dq.get("x") is not None and q.get("x") is not None:
                    # round 17 (review14b K1: the Dash leg was sent unchecked and refused, "path blocked by M4"; the
                    # pilot then spent the free move by hand): the free leg goes through the engine's move check first
                    try:
                        cm = self._step_query("check_move", unit=unit, target=[dq["x"], dq["z"]]) or {}
                    except (BadValue, ValueError):
                        cm = {}
                    bad = self._invalid_stop(cm, unit, float(dq["x"]), float(dq["z"]), force_r, "move", False)
                    if bad:
                        pl = q.get("plain") if isinstance(q.get("plain"), dict) else None
                        alt = (
                            f"; a one-move spot from the as-if-activated search: 'move {_num(pl['x'])},{_num(pl['z'])}'"
                            if pl and pl.get("x") is not None
                            else ""
                        )
                        return None, None, f"'move to reach {tgt_id}': its free (Dash) leg: {bad}{alt}"
                    # faults7 #5 (Griza n6p_s3 #69, Auric p2p_s9 #82: the free leg was sent, then the second leg
                    # stopped on the landing's EXPOSURE / on leaving the engagement the free leg made): both legs'
                    # stops are judged BEFORE the free leg is sent: the Lua reach_point reply's own `stops` (both
                    # legs merged, the free leg's first, each prefixed "the free move (Dash) to (x,z): "; `dash_stops`
                    # / `final_stops` beside them) and `overwatch`; an older game side's `dash` entry's own `stops`
                    # are read too; with none of them, as before
                    again = f"move to reach {tgt_id}" + (f" {step['kind']}" if step.get("kind") else "")
                    keep = f" (nothing was sent: {unit} keeps its AP and its free move; '{again}!' sends it)"
                    # faults7 review P6: judged ONCE over both legs (an older game side's `dash` stops merged here the
                    # way the round-7 Lua reply merges them), so a repeat danger or an Overwatch line is said once
                    s_both = self._stops(self._two_leg_q(q, dq), unit, force_r, tail=" ", extra=self._husk_leave(q))
                    if s_both:
                        return (
                            None,
                            None,
                            f"'move to reach {tgt_id}' (the free (Dash) leg to ({_num(dq['x'])},{_num(dq['z'])}), then "
                            f"a move to ({_num(q['x'])},{_num(q['z'])})): {s_both.strip()}" + keep,
                        )
                    # round 16 (review13c G4, the Lua reach_point's own two-leg route): the free (Dash) leg first,
                    # then this point
                    # (PR #35 board, seed 3) the step's '!' holds for its second leg too: a plain leg stopped on the
                    # EXPOSURE stop the agent had overridden
                    # S292 (B9, 099_p1 / 111_p2: the second leg rounded to a tenth ended out of melee reach): the point
                    # to the hundredth, as the Lua side checked it
                    leg = ReachLeg(f"move {_pt(float(q['x']))},{_pt(float(q['z']))}" + ("!" if force_r else ""))
                    if str(q.get("attack_type") or q.get("kind") or "") == "melee":
                        # faults7 review P2 (['move to reach E4', 'end']: the free leg sent, then "STOPPED at step 2:
                        # M1 ends engaged with E4"): the landing's engagement with the melee target was judged with
                        # both legs above (the Lua reach_point's own `target`); the second leg's check names it too
                        leg.reach_melee = tgt_id
                    ap_txt, ap_stop = self._reach_leg_ap(d, unit, tgt_id, force_r, step)
                    if ap_stop:
                        return None, None, ap_stop
                    self._extra_steps = [leg]
                    self.events.append(
                        f"(move to reach {str(step['move_reach']).upper()}: {q.get('text') or 'Dash first'}{ap_txt})"
                    )
                    q = {"x": dq["x"], "z": dq["z"], "via_dash": True}
            else:
                cap = step.get("max")
                if cap is None and str(d.get("type") or "").startswith("action_granted"):
                    # S317 (triage7 B7a, g016p2 l32: a Relentless Surge move of up to 3" planned at full SPD, clamped
                    # by the engine, then refused "destination overlaps obstacle"): the grant's own cap (its INFO line:
                    # "a move of at most 3\"") bounds the planned walk
                    mc_ = re.search(r'a move of at most ([\d.]+)"', str(d.get("info") or ""))
                    cap = float(mc_.group(1)) if mc_ else None
                q = self._step_query(
                    "toward",
                    strict=True,
                    unit=unit,
                    target=step["move_toward"],
                    max=cap,
                    all=step.get("all"),
                )
            if q.get("no_closer"):
                # never spend AP on a point no nearer the goal (the bridge found none); S292 (B2, 023_p1: "no route
                # reaches it from here" with no cause): the route search's own reason (`route`: "none (no path |
                # search limit ...)") beside it
                rr = str(q.get("route") or "")
                rr = f" (route search: {rr})" if rr and rr not in str(q.get("error") or "") else ""
                return None, None, f"no closer point: {q.get('error')}{rr} (nothing was spent)"
            pf = q.get("plan_first") if "move_toward" in step and not step.get("force") else None
            if isinstance(pf, dict) and pf.get("x") is not None and pf.get("z") is not None and not q.get("legs"):
                # S292 (B1a / B2, 031_p2 / 098_p2: 'move toward husk_4' walked one move its own way, ended short, and the
                # note on the husks line's other route came only after the AP was spent): the husks line's own first
                # move (agent_view.lua `plan_first`) is this step's landing, judged by the typed move's checks
                px, pz = float(pf["x"]), float(pf["z"])
                # S292 fix round (V6): the planned point's OWN stops (agent_view.lua `plan_first.stops`, `.overwatch`,
                # `.denier_stop`, `.warning` with a husk left, `.exposure`), never the straight-line landing's (the
                # toward reply's own); then the typed move's check at that point (legality, Hazardous, its stops)
                pq = {k: pf[k] for k in ("stops", "overwatch", "denier_stop", "warning", "exposure") if pf.get(k)}
                bad = (
                    self._stops(pq, unit, bool(step.get("force")), extra=self._husk_leave(pq)) if pq else None
                ) or self._hazard_check(d, px, pz, bool(step.get("force")))
                if isinstance(bad, tuple):
                    px, pz = bad
                elif bad:
                    return (
                        None,
                        None,
                        f"'move toward {goal}' by the husks line's route (first move to ({_pt(px)},{_pt(pz)})): {bad}",
                    )
                self.events.append(
                    f"(move plan: to ({_pt(px)},{_pt(pz)}), the husks line's route to {goal}"
                    + (f" (first of {_num(pf['moves'])} moves)" if _number(pf.get("moves")) else "")
                    + "; the one-move walk's landing "
                    + (f"({_pt(q['x'])},{_pt(q['z'])}) " if q.get("x") is not None else "")
                    + "takes another way)"
                )
                return None, {"action": "move", "destination": [px, 1.1, pz]}, None
            if (
                "move_toward" in step
                and not step.get("force")
                and "this landing takes another way" in str(q.get("warning") or "")
                and q.get("x") is not None
            ):
                # S292 (B2): an older game side's note on the other route (no `plan_first`): a stop before the AP
                return (
                    None,
                    None,
                    f"this step would land at ({_pt(q['x'])},{_pt(q['z'])}): {clean_nudge(q['warning'])} (nothing was "
                    f"sent: {unit} keeps its AP; end the step with '!' to send this landing)",
                )
            legs = q.get("legs") or []
            if len(legs) > 1:
                # 'move toward X all': this step goes to the first leg, the rest follow as their own moves
                q = dict(q, x=legs[0]["x"], z=legs[0]["z"], moved=legs[0].get("moved"), left=legs[0].get("left"))
                force_all = bool(isinstance(step, dict) and step.get("force"))
                bang = "!" if force_all else ""
                # S294 (info faults, group 1): the later legs are judged BEFORE the first is sent (the Lua reply's
                # per-leg `check`, the typed move's own check from the leg before), and sent at the point that check
                # judged (to the ten-thousandth: a tenth pushed the farthest legal point past the speed limit or into
                # an obstacle)
                lkey = (self.round_now, str(unit), str(goal).lower())
                if not force_all:
                    bad = self._later_legs_stop(legs, unit, goal, q)
                    if bad:
                        at = getattr(self, "_legs_stop_at", None)
                        if at:
                            self.legs_shown.setdefault(lkey, {})[at[0]] = at[1]
                        if "move_toward" in step:
                            # S320 (triage8 M14): a stop was shown for this 'move toward' (_bang_farther reads it)
                            self.move_stop_shown.add((self.round_now, str(unit), str(step["move_toward"])))
                        return None, None, f"'move toward {goal} all': {bad}"
                # S294 pass 2 (group 1): once a stop was shown for this move, '!' answers what was shown: each later
                # leg goes as a typed move that skips only its own shown stops (and a middle leg's exposure), so a
                # fact nobody saw still stops it. With no stop shown, the later legs keep the first judgement too;
                # an '!' written with no stop shown sends every move as written (as before).
                shown = self.legs_shown.get(lkey)
                if force_all and shown is None:
                    self._extra_steps = [f"move {_p4(g['x'])},{_p4(g['z'])}{bang}" for g in legs[1:]]
                else:
                    self._extra_steps = [f"move {_p4(g['x'])},{_p4(g['z'])}" for g in legs[1:]]
                    for i in range(1, len(legs)):
                        self.legs_queued[
                            (self.round_now, str(unit), round(float(legs[i]["x"]), 4), round(float(legs[i]["z"]), 4))
                        ] = {"mid": i < len(legs) - 1, "shown": (shown or {}).get(i) or []}
                ends = (
                    self._left_words({"left": legs[-1].get("left"), "claim_rim": q.get("final_claim_rim")}, goal)
                    .lstrip(",; ")
                    .replace("it ends ", "", 1)
                    if isinstance(goal, str) and re.match(r"^husk_\w+$", goal, re.I)
                    else f"{_num(legs[-1].get('left'))}\" short"
                )
                self.events.append(
                    f"(move toward all: {len(legs)} moves"
                    + (", the husks line's route" if q.get("husk_route") else "")
                    + f", ends {ends}"
                    + (f"; still available: {q['moves_left']} move(s)" if q.get("moves_left") else "")
                    + ")"
                )
            if q.get("x") is None:
                if "move_reach" in step and "cannot move" not in str(q.get("error") or ""):
                    # S317 (triage7 B15d, g023p1 l70: "no legal move: melee attack on E4: it is 10.9\" away" while the
                    # unit had legal moves): the moves exist; none reaches a spot to attack from
                    return None, None, f"no move reaches a spot to attack from (nothing was sent): {q.get('error')}"
                return None, None, f"no legal move: {q.get('error')}"
            # S256: a planned move out of a husk's 1" stops before it is sent ('!' sends it; the WARNING stays)
            stop = self._stops(q, unit, bool(step.get("force")), extra=self._husk_leave(q))
            far = self._bang_farther(q, unit, step) if not stop else None
            if far:
                return None, None, far
            if stop and "move_toward" in step:
                self.move_stop_shown.add((self.round_now, str(unit), str(step["move_toward"])))
                if len(legs) > 1:
                    # S294 pass 2 (group 1): the first leg's stop was shown: an '!' resend answers it (_extra_steps)
                    self.legs_shown.setdefault((self.round_now, str(unit), str(goal).lower()), {})[0] = []
            if stop:
                # round 14 (review11a Y8): the stop is about this step's landing, not where the unit stands now
                # review11d Q1: the game side's progress facts (nearer the goal or not; a shift instead), when sent
                prog = "; ".join(str(q[k]) for k in ("progress", "shift_alt") if isinstance(q.get(k), str) and q[k])
                if isinstance(goal, str) and re.match(r"^husk_\w+$", goal, re.I) and prog:
                    # fix round 4 (b3p_s8 L34: "2.3\" from the goal in a straight line" read as a failed claim; the
                    # landing was 0.6" rim to rim, in claim range): the distance is centre to centre, and where the
                    # landing stands against the claim range is said
                    prog = prog.replace(
                        '" from the goal in a straight line', "\" from the goal's centre in a straight line"
                    )
                    prog += self._left_words(q, goal)
                if not prog and q.get("closer") is False:
                    prog = "it ends no nearer the goal" + (
                        f' ({_num(q["goal_after"])}" there, {_num(q["goal_now"])}" now)'
                        if q.get("goal_after") is not None and q.get("goal_now") is not None
                        else ""
                    )
                via = self._via_text(q)
                if via and "via (" not in stop:
                    # round 18 (review15b R12: seven guessed points against the Halls): the route's first waypoint
                    stop = (
                        re.sub(r"(?= \(nothing was sent)", f"; {via}", stop, count=1)
                        if "(nothing was sent" in stop
                        else stop + f"; {via}"
                    )
                land = f"this step would land at ({_pt(q['x'])},{_pt(q['z'])})"  # S292 (B7c): to the hundredth
                if prog and prog in stop:
                    prog = ""  # faults8 F17b (b7p_s10 s10:1854): the Lua stop already says it
                if f"ends at ({_num(q['x'])},{_num(q['z'])})" in stop and not prog:
                    # round 18 (R6(d)): the Lua stop already names the landing
                    return None, None, stop
                return (
                    None,
                    None,
                    (land + (f" ({prog})" if prog else "") + f": {stop}"),
                )
            moved = q.get("moved") if q.get("moved") is not None else q.get("move")
            if moved is None and isinstance(q.get("legs"), list) and q["legs"] and isinstance(q["legs"][0], dict):
                moved = q["legs"][0].get("moved")  # S313 (H19, g011p2 "only ?\""): a toward-all reply's first leg
            paid = d.get("type") == "action_choose_action" and not any(
                o.get("kind") == "move" and o.get("ap") == 0 for o in d.get("options") or []
            )  # a free move (Dash's [0AP] options, a granted move) costs no AP
            # round 15 (review12d D8, v25: 0.55" moved, 0.2" nearer, 1 AP, not stopped): the Lua side rounds `moved`
            # to a tenth, so a half inch is "0.5" and a strict '<' let it through; the progress toward the goal
            # (goal_now - goal_after, centre to centre) counts too: under 1" (or a quarter of the unit's SPD, when
            # less) while the goal is still out of reach stops the same way
            gn, ga = q.get("goal_now"), q.get("goal_after")
            gain = gn - ga if isinstance(gn, int | float) and isinstance(ga, int | float) else None
            if isinstance(q.get("gain"), int | float) and not isinstance(q.get("gain"), bool):
                gain = float(q["gain"])  # the Lua side's own figure (round 15)
            spd = (self.units_now.get(str(unit)) or {}).get("spd")
            bar = min(1.0, spd / 4) if isinstance(spd, int | float) and spd > 0 else 1.0
            left_far = not isinstance(q.get("left"), int | float) or q["left"] > TINY_MOVE
            tiny = isinstance(moved, int | float) and moved <= TINY_MOVE
            # round 17 (review14a J7, review14c L15: a 1" / 0.9" 'move to reach' stopped, and the attack from where it
            # stood had no line of effect): a 'move to reach' point is chosen for the attack, not for distance, so
            # only the half-inch rule stops it
            slow = gain is not None and gain < bar and left_far and "move_reach" not in step
            # S292 (B3, 121_p2 / 035_p2: a 0.5" move that entered claim range, and a 0.4" 'move to reach' whose attack
            # was the point, both stopped): a landing in claim range, at the goal, or a 'move to reach' spot is no tiny move
            reaches = (
                "move_reach" in step
                or (_number(q.get("claim_rim")) and q["claim_rim"] <= 1.001)
                or (_number(q.get("left")) and q["left"] <= 0.05)
            )
            if paid and (tiny or slow) and not step.get("force") and not reaches:
                # round 14 (review11d / v22 p2: 0.1" for 1 AP): a 'move toward' that barely advances stops like the
                # bridge's other tiny moves
                goal = step.get("move_reach") or step.get("move_toward")
                if "move_toward" in step:
                    # S320 (triage8 M14, 016p2 l180-181: after this stop, the '!' resend was stopped again "no stop
                    # was shown for this 'move toward' this round"): this stop is one, for _bang_farther
                    self.move_stop_shown.add((self.round_now, str(unit), str(step["move_toward"])))
                goal = f"{_num(goal[0])},{_num(goal[1])}" if isinstance(goal, list) else goal
                return (
                    None,
                    None,
                    f"this step moves {unit} "
                    + (f'only {_num(moved)}" ' if _number(moved) else "")
                    + f"for 1 AP (to ({_pt(q['x'])},{_pt(q['z'])})"
                    + (f', {_num(q["left"])}" short of {goal}' if q.get("left") else f", toward {goal}")
                    + (f'; it ends {_num(round(gain, 1))}" nearer the goal' if gain is not None else "")
                    + (f"; your own {', '.join(q['own_blockers'])} close the way" if q.get("own_blockers") else "")
                    + f") (nothing was sent: {unit} keeps its AP; end the step with '!' to send it as written)",
                )
            ml = re.search(r'make the way ([\d.]+)" longer[^;]*?: move ([ME]\d+) first', str(q.get("stopped") or ""))
            # round 18 (review15d T9: "your own M2, M3 close the way (...): move M2 first" said after 1.5" for 1 AP):
            # own units that CLOSE the way stop the step too
            closed = re.search(r"close the way\b[^;]*?: move ([ME]\d+) first", str(q.get("stopped") or ""))
            if closed and _number(q.get("left")) and _number(spd) and q["left"] <= spd:
                closed = None  # (ends within one more move of the goal: no stop)
            if paid and (closed or (ml and float(ml.group(1)) >= 2)) and not step.get("force"):
                # round 15 (review12c C9: "your own M3, M8 make the way 3.4" longer ...: move M3 first" was printed
                # after the AP was spent): own units that have not activated lengthen the route by 2" or more
                if "move_toward" in step:
                    self.move_stop_shown.add((self.round_now, str(unit), str(step["move_toward"])))  # S320 (M14)
                return (
                    None,
                    None,
                    f"this step would land at ({_pt(q['x'])},{_pt(q['z'])}): {q['stopped']} (nothing was sent: "
                    f"{unit} keeps its AP; end the step with '!' to send it as written)",
                )
            if q.get("hazard") or q.get("hazard_route"):
                # S313 (H6b, g008p2: the walk took the husks line's wet route and its first leg carried no `hazard`):
                # the Lua `hazard_route` asks for the same once-a-round check (it reads the first leg's own hazard)
                err = self._hazard_check(d, q["x"], q["z"], bool(step.get("force")))
                if isinstance(err, tuple):
                    q["x"], q["z"] = err
                elif err:
                    return None, None, err
            ha = q.get("hazard_alt")
            if clean_nudge(q.get("warning")):
                self.events.append(f"WARNING: {clean_nudge(q['warning'])}")
            lw = self._left_words(q, step.get("move_toward"))
            # faults7 #49 (Londriel b1i_s10 #24: 'move toward husk_1 max 6' stopped by speed, then 'end' with 1 AP): a
            # 'move toward' the unit's speed stopped short says the AP the unit keeps for the same step again
            sp = re.search(r"\bspeed ([\d.]+)", str(q.get("stopped") or ""))
            ap_after = (d.get("ap") - (1 if paid else 0)) if _number(d.get("ap")) else None
            again = (
                f"; {unit} has {_num(ap_after)} AP after this move: the same step again goes up to "
                f'{_num(float(sp.group(1)))}" more'
                if sp and "move_toward" in step and "short" in lw and _number(ap_after) and ap_after >= 1
                else ""
            )
            self.events.append(
                # S315 (triage6 H3e, g019p1: leg 1's "ends 2.1\" short" beside the walk's "ends in claim range"): the
                # first leg of a multi-leg walk says it is one
                "(move plan: "
                + (f"move 1 of {len(legs)}, " if len(legs) > 1 else "")
                + f"to ({_num(q['x'])},{_num(q['z'])})"
                + (f', {_num(q.get("moved") or q.get("move"))}"' if (q.get("moved") or q.get("move")) else "")
                + lw
                + (f", stopped by: {q['stopped']}" if q.get("stopped") else "")
                + again
                # round 18 (review15b R10(1)): a 'move to reach' point is chosen for the attack, not for distance
                + (
                    "; NO CLOSER: it ends no nearer the goal"
                    if q.get("closer") is False and "move_reach" not in step
                    else ""
                )
                + (f'; route {_num(q["path_left"])}" by path' if q.get("path_left") else "")
                + (
                    f"; your own {', '.join(q['own_blockers'])} lengthen the way: move {q['own_blockers'][0]} first"
                    if q.get("own_blockers") and "your own" not in str(q.get("stopped") or "")
                    else ""
                )
                + (
                    f"; a nearer point through Hazardous {_num(ha.get('hazard'))}: 'move {_num(ha['x'])},{_num(ha['z'])}!'"
                    if isinstance(ha, dict) and ha.get("x") is not None
                    else ""
                )
                + (f", then {q['attack_type']} attack" if q.get("attack_type") else "")
                # round 13 (review10d X14): the kill plan's "exposed there to", when the game side sends it
                + (f"; exposed there to: {_join(q['exposed'])}" if q.get("exposed") else "")
                # round 17 (review14d M3 / M4, review14a J6): the Lua side's summed exposure of the unit there
                + (f"; {self._exposure_text(q)}" if self._exposure_text(q) else "")
                + ")"
            )
            return None, {"action": "move", "destination": [q["x"], 1.1, q["z"]]}, None
        for k in ("attack", "charge"):
            if k in step:
                t = str(step[k]).upper()
                for o in opts:
                    if o.get("kind") == k and str(o.get("target") or "").upper() == t:
                        # round 9: a charge is a move too (it triggers Overwatch, ruled): _match stops on its stops
                        return o["code"], None, None
                ty = str(d.get("type") or "")
                if ty != "action_choose_action" and not any(o.get("kind") == k for o in opts):
                    # S190 (live11 #55: "no charge on E3 at this menu (out of range ...; a charge reaches it)" at an
                    # open spell-target prompt): the prompt is the reason, not the menu's reach. Fix round (review
                    # M2): a prompt that is itself where this kind is chosen (a grant's, a charge pick: agent_view.lua
                    # granted_options / action_charge_pick_target) lists none; any other prompt is answered first
                    if ty in CHOOSES_ATTACK:
                        return (
                            None,
                            None,
                            f"this prompt ({ty}) offers no {k} on {t}: none of its options is {_a(k)} (nothing was sent)",
                        )
                    # S320 (triage8 L-P6, 003p1 R7: "answer it first ('cast Lobotomy (3)')" with no word of 'decline'):
                    # the prompt's answers (_open_prompt_hint), not only its first
                    return (
                        None,
                        None,
                        f"{_a(ty)} prompt is open and offers no {k}: answer it first ({self._open_prompt_hint(d)}); "
                        "nothing was sent",
                    )
                why = ""
                rl = (self._step_query("reach", unit=d.get("unit")) or {}).get("reach") or []
                for r in rl:
                    if r.get("id") == t:
                        if k == "charge":
                            # S190: a charge step's reason is the charge check's, never an attack's (range, "engaged":
                            # fix round, review m6)
                            why = r.get("charge_why") or (
                                "the reach check finds a charge; this menu does not offer it" if r.get("charge") else ""
                            )
                        else:
                            why = r.get("why") or (
                                "in reach after a move: 'move to reach " + t + "'" if r.get("after_move") else ""
                            )
                if rl and t.startswith("E") and not any(r.get("id") == t for r in rl):
                    # review9b N20(7): the target died earlier in the plan (the reach reply lists every enemy)
                    why = f"{t} is not on the board now (defeated or removed)"
                return None, None, f"no {k} on {t} at this menu" + (f" ({why})" if why else "")
        for k, field in (("cast", "card"), ("skill", "skill")):
            if k in step:
                name = str(step[k]).lower()
                kind = "spell" if k == "cast" else "skill"
                if k == "skill" and not any(str(o.get(field) or "").lower().startswith(name) for o in opts):
                    # faults7 #3 (Auric p1v_s3: 'skill Pray 3', the guide's own name, refused against "skill Pray"):
                    # a skill's level after its name is no part of the name
                    name = re.sub(r"\s+\d+$", "", name)
                same = [o for o in opts if o.get("kind") == kind and str(o.get(field) or "").lower() == name]
                tgt = str(step.get("target") or "").upper()
                force = bool(step.get("force"))
                if tgt and same:
                    # the bridge lists one option per target ('skill Heal on M9 (...)') beside the plain one: the
                    # option for the step's target, else the plain one (its target prompt is answered after it)
                    mine = [o for o in same if str(o.get("target") or "").upper() == tgt]
                    plain = [o for o in same if not o.get("target")]
                    rows = [str(o.get("target")).upper() for o in same if o.get("target")]
                    if not mine and not plain and rows and len(step_targets(tgt)) == 1:
                        # round 16 (review13a E9): only per-target rows, none for the named unit: never another
                        # target's row in its place
                        return (
                            None,
                            None,
                            f"{tgt} is not among the targets this menu offers for {k} {step[k]}: {', '.join(rows)} "
                            "(nothing was sent)",
                        )
                    if not mine and plain and len(step_targets(tgt)) == 1:
                        # its target prompt must offer the named unit; else that prompt stops the plan (E9)
                        self._want_target = tgt
                    if mine or plain:
                        o = (mine or plain)[0]
                        err = self._skill_step_check(o, tgt, force) if k == "skill" else None
                        return (None, None, err) if err else (o["code"], None, None)
                for o in opts:
                    if (
                        o.get("kind") == ("spell" if k == "cast" else "skill")
                        and str(o.get(field) or "").lower() == name
                    ):
                        err = self._skill_step_check(o, tgt, force) if k == "skill" else None
                        return (None, None, err) if err else (o["code"], None, None)
                # S292 (A17, 120_p2: 'cast Warana on M2' answered the Harvest discard "discard Warana (2)" that paid an
                # earlier cast): the start of a name matches only an option of the step's own kind (a cast: a spell,
                # swift, legacy, relic or channel row; a skill: a skill row), never a discard / equip / relic-claim row
                kinds_ok = CAST_KINDS if k == "cast" else ("skill",)
                for o in opts:
                    if (not o.get("kind") or o.get("kind") in kinds_ok) and str(o.get(field) or "").lower().startswith(
                        name
                    ):
                        err = self._skill_step_check(o, tgt, force) if k == "skill" else None
                        return (None, None, err) if err else (o["code"], None, None)
                if str(d.get("type") or "") in PAYMENT_PROMPTS:
                    # S292 (A17): an earlier cast's payment prompt is open: the next cast waits for it
                    lab0 = next((str(o.get("label")) for o in opts if not self._is_no_row(o)), "")
                    no0 = next((str(o.get("label")) for o in opts if self._is_no_row(o)), "")
                    return (
                        None,
                        None,
                        f"{d.get('about') or 'the earlier cast'}'s payment prompt is open ({d.get('type')}): answer it "
                        f"first ('{lab0}'" + (f" or '{no0}'" if no0 else "") + "); nothing was sent",
                    )
                ty_t = str(d.get("type") or "")
                about = str(d.get("about") or "").lower()
                asked = str(d.get("prompt") or "").lower()
                if (
                    k == "cast"
                    and tgt
                    and len(step_targets(tgt)) == 1
                    and TARGET_PROMPTS.search(ty_t)
                    and "slot" not in ty_t
                    and (about == name or asked.startswith(name))
                ):
                    # S320 (triage8 L-P1, 001p2 l186 / 010p2 l96: 'cast <card> on M6' at that card's own target
                    # prompt, the cast already sent, refused "not in hand"): the step names this prompt's target
                    t1 = step_targets(tgt)[0]
                    hit = [
                        o
                        for o in opts
                        if str(o.get("target") or o.get("unit") or "").upper() == t1
                        or re.match(rf"^target {t1}(?![\w])", str(o.get("label") or ""), re.I)
                    ]
                    if len(hit) == 1:
                        return hit[0]["code"], None, None
                    return None, None, f"{t1} is not among this {step[k]} target prompt's options (nothing was sent)"
                if k == "skill":
                    # S292 (A19, 134_p2: 'skill Rushdown on E6' refused while the menu offered "charge E6 (...)
                    # [Rushdown]"): a charge skill is offered on the charge rows it tags (agent_view.lua S201)
                    tagged = [
                        o
                        for o in opts
                        if o.get("kind") == "charge" and f"[{name}]" in str(o.get("label") or "").lower()
                    ]
                    if tagged:
                        hit = [o for o in tagged if not tgt or str(o.get("target") or "").upper() == tgt]
                        if len(hit) == 1 or (tgt and hit):
                            return hit[0]["code"], None, None
                        rows = ", ".join(f"'charge {o.get('target')}'" for o in tagged)
                        return (
                            None,
                            None,
                            f"{step[k]} is a charge: "
                            + (f"no charge on {tgt} is offered now; " if tgt else "name its target: ")
                            + f"the charges with it: {rows} (nothing was sent)",
                        )
                    if name in CHARGE_SKILLS:
                        return (
                            None,
                            None,
                            f"{step[k]} is a charge: this menu offers no charge now (nothing was sent; 'reach "
                            f"{d.get('unit') or 'M1'}' says why for each enemy)",
                        )
                if k == "skill" and name == "dash":
                    # round 14 (review11a Y13): Dash is no skill action: it is the free move
                    free = [str(o.get("code")) for o in opts if o.get("kind") == "move" and o.get("ap") == 0]
                    return (
                        None,
                        None,
                        (
                            "Dash is the free move, not a skill to use: "
                            + (
                                f"the [0AP] move options ({', '.join(free)})"
                                if free
                                else "no [0AP] move is offered now"
                            )
                            + "; a 'move X,Z' or 'move toward' step uses it first"
                        ),
                    )
                for g in d.get("gated") or []:
                    # S267 (B): a verb the Lua side left out with the engine's reason (Spirit Master with no legal
                    # pair): that reason, in one clause
                    if isinstance(g, dict) and str(g.get("label") or "").lower() == f"{k} {name}":
                        return None, None, f"{g['label']} is not offered now: {g.get('reason')} (nothing was sent)"
                unit = str(d.get("unit") or "")
                sk, ap0 = self.skills_used.get((unit, name), (None, None)) if k == "skill" else (None, None)
                if sk and not (_number(ap0) and _number(d.get("ap")) and d["ap"] <= ap0):
                    sk = None  # more AP than before the use: not the same activation, or it cannot be told
                if sk:
                    # faults7 #41 (Auric p1v_s1: a second 'skill Pray' refused with no reason): the use this activation
                    # an earlier step already made
                    return (
                        None,
                        None,
                        f"{unit} used {sk} earlier this activation and this menu does not offer it again now (nothing "
                        "was sent)",
                    )
                if k == "cast" and d.get("type") == "action_choose_action" and self.hand_now is not None:
                    # faults7 #48 (Londriel b1i_s10: 'cast Rites of Healing' refused at echo 3 with no price): the
                    # card in hand, its printed cost (a discount the engine gives shows on the menu) and the echo
                    held = next((c for c in self.hand_now or [] if str(c.get("card") or "").lower() == name), None)
                    if held is None:
                        return None, None, f"no cast {step[k]!r} at this menu ({step[k]} is not in your hand)"
                    cost, echo = held.get("cost"), self.echo_now
                    if self._plan_sent or not (_number(cost) and _number(echo)):
                        # faults7 review P4 (['cast Fireball', 'cast Fireball']: "your echo 5" read before step 1 paid
                        # 3): the figures are the last view's, said only when no step of this plan was sent
                        price = ""
                    elif echo < cost:
                        price = f": printed cost {_num(cost)}, your echo {_num(echo)}"
                    else:
                        # the menu shows a discount; a raised price or a rule may still keep it off: not "affordable"
                        price = f": printed cost {_num(cost)}, your echo {_num(echo)}, yet a raised price or a rule keeps it off"
                    return (
                        None,
                        None,
                        f"no cast {step[k]!r} at this menu ({held.get('card')} is in your hand{price}; not offered now)",
                    )
                return None, None, f"no {k} {step[k]!r} at this menu (not in hand, not affordable or not legal now)"
        return None, None, f"cannot read step {step!r}"

    # the bridge's 'move toward husk_N' stops this far (rim to rim) from the husk (agent_view.lua AB.goal_stop: the two
    # radii + 0.6); `left` is the route still to go to that point
    HUSK_GOAL_RIM = 0.6

    @staticmethod
    def _leg_hazard_words(cm: dict, unit) -> str:
        """S317 (triage7 H3 / H4): a leg's Hazardous crossing as words ('' when it takes none or goes round it)."""
        h = cm.get("hazard") if isinstance(cm, dict) else None
        if not h or cm.get("around"):
            return ""
        hp = cm.get("hp")
        lethal = _number(hp) and _number(h) and h >= hp
        return f"the path takes Hazardous {_num(h)} ({unit} at {_num(hp)} hp)" + (
            ": LETHAL, it would be defeated" if lethal else ""
        )

    def _later_legs_stop(self, legs: list, unit, goal, q: dict) -> str | None:
        """S317 (triage7 H4, g004p2 l152-153: only move 2's Overwatch was shown; '!' then sent move 1 into Hazardous 3
        under E6's Overwatch, 12 -> 3 hp): when a later leg (or the walk's shortfall) stops the step, the first leg's
        own stops (the toward reply's top-level ones: Hazardous, Overwatch, a husk left, leaving an engagement; not its
        EXPOSURE, the unit moves on) are said in the same text, since the '!' that answers it sends the first leg
        unjudged. With no later stop the first leg is judged where it always was (_match_core, after this)."""
        out = self._later_legs_stop_core(legs, unit, goal, q)
        if not out or not legs:
            return out
        q0 = {k: v for k, v in q.items() if k not in ("exposed", "exposure", "legs")}
        if isinstance(q0.get("stops"), list):
            q0["stops"] = [e for e in q0["stops"] if self._stop_kind(e) != "exposure"]
        rule_land = getattr(self, "_rule_land", None)
        mark = " (leg 1 marker)"
        said0 = self._stops(q0, unit, False, tail=mark, extra=self._husk_leave(q0))
        self._rule_land = rule_land
        hz0 = self._leg_hazard_words(q0, unit)
        parts = [said0[: -len(mark)]] if said0 and said0.endswith(mark) else []
        if hz0 and not any("hazardous" in p.lower() for p in parts):
            parts.append(hz0)
        if not parts:
            return out
        l0 = legs[0] if isinstance(legs[0], dict) else {}
        return f"move 1 of {len(legs)} (to ({_pt(l0.get('x'))},{_pt(l0.get('z'))})): {'; '.join(parts)} | {out}"

    def _later_legs_stop_core(self, legs: list, unit, goal, q: dict) -> str | None:
        """S294 (info faults, group 1: 'move toward X all' sent its first leg, then the queued later leg was stopped or
        refused -- exposure, Hazardous, a blocked path, a tiny move, a husk left -- with that AP already spent): every
        later leg's own check (the Lua reply's per-leg `check`: check_move from the leg before it) judged before the
        first leg is sent, as the typed move would be; the landing's EXPOSURE only for the last leg (the unit moves on
        from the others); a husk goal whose last landing stays out of claim range stops too (once a round). None: go
        on. An older game side (no `check`) is not judged here."""
        n = len(legs)
        keep = f" (nothing was sent: {unit} keeps its AP; end the step with '!' to send every move as written)"
        self._legs_stop_at = None
        rim = q.get("final_claim_rim")
        hk = goal if isinstance(goal, str) and re.match(r"^husk_\w+$", goal, re.I) else None
        short = None
        if hk and isinstance(rim, int | float) and not isinstance(rim, bool) and rim > 1.001:
            others = [u for u in (getattr(self, "own_claim", None) or {}).get(hk.lower(), []) if str(u) != str(unit)]
            if not others:  # S313 (H12, g006p1): another unit of yours claims it already: no shortfall words
                short = self._left_words({"left": legs[-1].get("left"), "claim_rim": rim}, hk).lstrip(",; ")
        # S313 (H3b, g016p2: a leg's Hazardous stop hid that the walk ended 0.4" short; '!' then sent it all): a leg
        # stop says the walk's shortfall too
        tail = (f"; after {n} moves " + short.replace("it ends", f"{unit} ends", 1) if short else "") + keep
        for i in range(1, n):
            lg = legs[i]
            cm = lg.get("check")
            if not isinstance(cm, dict):
                continue
            where = f"move {i + 1} of {n} (to ({_pt(lg.get('x'))},{_pt(lg.get('z'))}))"
            if cm.get("valid") is False or cm.get("error"):
                return f"{where} would be refused: {cm.get('reason') or cm.get('error')}{tail}"
            cq = {k: v for k, v in cm.items() if k != "overwatch"}
            if i < n - 1:
                cq = {k: v for k, v in cq.items() if k not in ("exposed", "exposure")}
                if isinstance(cq.get("stops"), list):
                    cq["stops"] = [e for e in cq["stops"] if self._stop_kind(e) != "exposure"]
            said = self._stops(cq, unit, False, tail=tail, extra=self._husk_leave(cq))
            if said:
                # pass 2: every stop of this leg was in the text shown (_stops joins them): an '!' answers them all
                # S317 (triage7 H3): the leg's own Hazardous crossing is said in that text too (it was recorded as
                # shown, then passed by '!', with its words never printed)
                hz = self._leg_hazard_words(cm, unit)
                if hz and said.endswith(tail):
                    said = said[: -len(tail)] + f"; {hz}" + tail
                    self.stops_said.add((self.round_now, str(unit), "hazard_path"))
                keys = [k for k in self._leg_stop_keys(cq) if k != "hazard" or hz]
                self._legs_stop_at = (i, keys)
                return f"{where}: {said}"
            h = cm.get("hazard")
            if h and not cm.get("around"):
                key = (self.round_now, str(unit), "hazard_path")
                if key not in self.stops_said:
                    self.stops_said.add(key)
                    cause = (
                        "it ends in Hazardous terrain" if cm.get("hazard_ends") else "no route round it fits that move"
                    )
                    self._legs_stop_at = (i, ["hazard"])
                    return f"{where}: the path takes Hazardous {h} ({unit} at {_num(cm.get('hp'))} hp): {cause}{tail}"
        if short:
            # S313 (H3a, g013p2: the once-a-round key was spent by the first stop, so the walk from a new start that
            # ended 0.05" short went unsaid): the key holds the first landing too
            l0 = legs[0] if legs and isinstance(legs[0], dict) else {}
            start = (round(float(l0.get("x") or 0), 1), round(float(l0.get("z") or 0), 1))
            key = (self.round_now, str(unit), f"all_short:{hk.lower()}", start)
            if key not in self.stops_said:
                self.stops_said.add(key)
                self._legs_stop_at = (n - 1, [])
                # S317 (triage7 B8b, g001p2 l94): what stops the walk short, as the reply gives it
                why = (f"; the walk is stopped by: {q['stopped']}" if q.get("stopped") else "") + (
                    f"; your own {', '.join(q['own_blockers'])} lengthen the way"
                    if q.get("own_blockers") and "your own" not in str(q.get("stopped") or "")
                    else ""
                )
                return (
                    f"after {n} moves {short.replace('it ends', str(unit) + ' ends', 1)}: it neither claims nor denies "
                    f"{hk} there{why}{keep}"
                )
        return None

    def _leg_stop_keys(self, q: dict) -> list:
        """S294 pass 2 (group 1): the keys of the stops a move check `q` makes (_stops' sources: each Lua stop by its
        kind or its words, leaving an engagement, the last denier, a husk left; Hazardous on the path)."""
        keys = [
            self._stop_kind(e) or str(e.get("text") if isinstance(e, dict) else e)[:48] for e in q.get("stops") or []
        ]
        keys += ["leaves"] if Core._leaves(q) else []
        keys += ["denier"] if q.get("denier_stop") else []
        keys += ["husk_leave"] if self._husk_leave(q) else []
        keys += ["hazard"] if q.get("hazard") and not q.get("around") else []
        return keys

    def _leg_filter(self, q: dict, leg: dict) -> tuple[dict, bool]:
        """S294 pass 2 (group 1): a queued later leg's typed-move check without what was already judged before the
        first leg went: a middle leg's EXPOSURE (the unit moves on from there) and the stops shown for this leg and
        answered with '!'. A stop not shown before is kept. Returns (q, whether Hazardous on the path was answered)."""
        drop = set(leg.get("shown") or ())
        q = dict(q)
        if leg.get("mid"):
            q.pop("exposed", None)
            q.pop("exposure", None)
            drop.add("exposure")
        if isinstance(q.get("stops"), list):
            q["stops"] = [
                e
                for e in q["stops"]
                if (self._stop_kind(e) or str(e.get("text") if isinstance(e, dict) else e)[:48]) not in drop
            ]
        for k, src in (
            ("leaves", ("leaves", "leaves_engagement", "disengage", "leaves_text")),
            ("denier", ("denier_stop",)),
        ):
            if k in drop:
                for s in src:
                    q.pop(s, None)
        if "husk_leave" in drop and q.get("warning"):
            q["warning"] = re.sub(r"leaves husk_\w+'s 1\"[^;]*;?\s*", "", str(q["warning"])).strip() or None
        return q, "hazard" in drop

    @classmethod
    def _left_words(cls, q: dict, goal) -> str:
        """The move plan's "left" clause. Round 16 (review13a E11: "0.1" short of the goal" read as short of claim
        range for a move that ended 0.7" from the husk): for a husk goal, where the landing stands against the claim
        range (1" rim to rim): the Lua side's `claim_rim` when sent, else the goal point's 0.6" plus the route left
        (an upper bound: a route is never shorter than the straight line)."""
        left = q.get("left")
        hk = goal if isinstance(goal, str) and re.match(r"^husk_\w+$", goal, re.I) else None
        if not hk:
            return f', {_num(left)}" short of the goal' if left else ""
        rim = q.get("claim_rim")
        exact = isinstance(rim, int | float) and not isinstance(rim, bool)
        if not exact:
            rim = cls.HUSK_GOAL_RIM + (left if isinstance(left, int | float) else 0)
        rim = float(rim)
        # faults7 #10 (Griza n6p_s10: a 1.04" landing rounded to 1.0 and said in claim range): the unrounded figure
        # against the engine's own bound (lua/endgame.lua: HUSK_CLAIM_RANGE + 0.001), near 1" to the hundredth
        if rim <= 1.001:
            return f'; it ends in claim range of {hk} ({_rim(rim)}" rim to rim{"" if exact else " or less"})'
        short = rim - 1.0
        # (review P7: 1.004 printed "0\" short") the thousandth below 0.01: never a 0 shortfall past the 1.001 bound
        short_s = (
            f"{short:.{3 if short < 0.01 else 2}f}".rstrip("0").rstrip(".") if short < 0.1 else _num(round(short, 1))
        )
        return f"; it ends {'' if exact else 'at most '}{short_s}\" short of {hk}'s claim range"

    @staticmethod
    def _end_refused(d: dict) -> str | None:
        """Round 12c: the engine's reason when this action menu leaves out its end because the engine refuses it now
        (the Lua side's NOT OFFERED line, `gated` entries when it sends them), else None."""
        if d.get("type") != "action_choose_action":
            return None
        if any(o.get("kind") == "end" or str(o.get("label")).lower().startswith("end") for o in d.get("options") or []):
            return None
        for g in d.get("gated") or []:
            if isinstance(g, dict) and (g.get("kind") == "end" or str(g.get("label")).lower().startswith("end")):
                return str(g.get("reason") or "not offered")
        info = str(d.get("info") or "")
        k = info.find("NOT OFFERED (the engine refuses them now):")
        if k >= 0:
            m = re.search(r"\bend(?: activation)? \(([^()]*)\)", info[k:])
            if m:
                return m.group(1)
        return None

    @staticmethod
    def _skill_step_check(o: dict, tgt: str, force: bool) -> str | None:
        """Round 10: why a skill step is not sent (nothing is spent; '!' sends it anyway): the bridge marked the
        skill useless now (review7 c7: a Heal with every ally in reach at full health), its named target is at full
        health, or a multi-target skill was named with a number of targets its picker refuses (review7 c12: Spirit
        Master and Sweep take exactly two DIFFERENT units)."""
        if force:
            return None
        name = o.get("skill") or o.get("label")
        ts = step_targets(tgt)
        if o.get("useful") is False and o.get("why_not"):
            return (
                f"skill {name} would do nothing now: {o['why_not']} (nothing was sent; end the step with '!' to send it "
                "as written)"
            )
        full = {str(x).upper() for x in o.get("full_hp") or []}
        if ts and all(t in full for t in ts):
            return (
                f"{', '.join(ts)} {'is' if len(ts) == 1 else 'are'} at full health: skill {name} would heal nothing "
                "there (nothing was sent; end the step with '!' to send it as written)"
            )
        mt = o.get("multi")
        if isinstance(mt, dict) and ts:
            lo, hi = int(mt.get("min") or 1), int(mt.get("max") or 1)
            if len(ts) < lo or len(ts) > hi or (mt.get("distinct") and len(set(ts)) < len(ts)):
                n = str(hi) if lo == hi else f"{lo} to {hi}"
                form = "skill " + str(name) + " on " + ", ".join(f"E{i + 1}" for i in range(max(lo, 2)))
                extra = (
                    " (your Spirit ally and the enemy it strikes through, either order)"
                    if name == "Spirit Master"
                    else ""
                )
                return (
                    f"skill {name} takes {n} {'different ' if mt.get('distinct') else ''}targets in one answer, the "
                    f"step names {len(ts)}: send them together, e.g. '{form}'{extra} (nothing was sent)"
                )
        return None

    @staticmethod
    def _said(r: dict, value) -> str:
        """What a delivered step did: the option label, or for a raw value its action and where the unit ended."""
        mw = r.get("move_waiting")
        if isinstance(mw, dict):
            # round 12c (review9 B7): delivered, and held on a prompt the engine raised first: never "moved to"
            return str(mw.get("text") or f"{mw.get('unit') or 'unit'} has not moved yet (its move waits on a prompt)")
        mv = r.get("moved_to")
        if isinstance(mv, dict) and mv.get("x") is not None:
            return f"{mv.get('unit') or 'unit'} moved to ({_num(mv['x'])},{_num(mv['z'])})"
        if isinstance(value, dict) and isinstance(value.get("targets"), list):
            return "targets " + ", ".join(str(t) for t in value["targets"])
        if isinstance(value, dict):
            dest = value.get("destination") or value.get("position")
            act = value.get("action") or ("place" if "position" in value else "answer")
            if isinstance(dest, list) and len(dest) >= 2:
                return f"{act} to ({_num(float(dest[0]))},{_num(float(dest[-1]))})"
            return str(act)
        return str(r.get("delivered"))

    def _free_move_note(self, d: dict, code, value, r: dict, nxt: dict) -> str:
        """Faults7 #33 (Auric p1v_s2 / p1v_s5: a Dash move read as a 1-AP move): a move step at the action menu after
        which the same unit's menu shows the AP it had (the move was free), said on the step line; else ""."""
        if d.get("type") != "action_choose_action" or r.get("move_waiting") or r.get("refused"):
            return ""
        so = next((x for x in d.get("options") or [] if code is not None and x.get("code") == code), {})
        moved = (isinstance(value, dict) and value.get("action") == "move") or so.get("kind") == "move"
        if not moved or nxt.get("status") != "decision" or nxt.get("type") != "action_choose_action":
            return ""
        unit = d.get("unit")
        ap0, ap1 = d.get("ap"), nxt.get("ap")
        if nxt.get("unit") != unit or not (_number(ap0) and _number(ap1)) or ap1 < ap0:
            return ""
        # (review P10) which free move it was (Hit and Run's grant goes before Dash; Single Minded's too) is not in the
        # view: never named
        return f" (a free move, {_num(ap1)} AP left)"

    def _move_settled(self, mw: dict, own, evs: list) -> str:
        """Round 15 (A13(2), C12): a move the engine held on a prompt, said from where the unit stands after the
        plan: moved there (after the prompt), refused by the engine (its line), or still waiting on that prompt."""
        uid = str(mw.get("unit") or "")
        u = self.units_now.get(uid) or {}
        x0, z0, tx, tz = mw.get("x"), mw.get("z"), mw.get("to_x"), mw.get("to_z")
        ux, uz = u.get("x"), u.get("z")
        what = f"the {own} prompt" if own else "a prompt the engine raised first"
        moved = (
            isinstance(ux, int | float)
            and isinstance(x0, int | float)
            and isinstance(uz, int | float)
            and isinstance(z0, int | float)
            and (abs(ux - x0) > 0.1 or abs(uz - z0) > 0.1)
        )
        if moved:
            return f"{uid} moved to ({_num(ux)},{_num(uz)}) (after {what})"
        bad = [str(e) for e in evs if re.match(r"^Invalid (?:granted )?(?:move|shift|charge)", str(e))]
        if bad:
            return f"{uid} did not move: the engine refused it ({bad[-1]}) REFUSED"
        to = f" to ({_num(tx)},{_num(tz)})" if tx is not None else ""
        base = str(
            mw.get("text")
            or f"{uid} has not moved yet (still at ({_num(x0)},{_num(z0)})): its move{to} waits on a prompt the "
            "engine raised first"
        )
        if own:
            base = base.replace("a prompt the engine raised first", what)
        return base + "; it goes on after that answer"

    def _bang_farther(self, q: dict, unit, step: dict) -> str | None:
        """Faults8 gap 1 (b7p_s6 CMD 101: 'move toward -11.5,13.5!' written before any stop was shown walked a 1-hp
        carrier round a 26.4" detour to 16.3" from the goal, 12.4" before): a 'move toward' step with '!' whose landing
        ends farther from the goal in a straight line (centre to centre: the Lua `goal_now` / `goal_after`) than where
        the unit stands stops ONCE when no stop was shown for that move this round, with the stops the '!' overrode;
        the same step sent again goes. None otherwise."""
        if not (step.get("force") and "move_toward" in step):
            return None
        gn, ga = q.get("goal_now"), q.get("goal_after")
        if not (_number(gn) and _number(ga) and ga > gn + 0.05):
            return None
        key = (self.round_now, str(unit), str(step["move_toward"]))
        if key in self.move_stop_shown:
            return None
        self.move_stop_shown.add(key)
        said = [str(e.get("text") if isinstance(e, dict) else e) for e in q.get("stops") or [] if e]
        said += [f"{unit} {x}" for x in self._husk_leave(q)]
        far = f'{_num(ga)}" from the goal in a straight line (now {_num(gn)}")'
        if not any(far in t for t in said):
            said.insert(0, f"it ends {far}")
        return (
            f"this step would land at ({_num(q['x'])},{_num(q['z'])}): "
            + "; ".join(said)
            # fix round (review nit): a stop shown for another form of the same goal (a plain 'move X,Z') does not
            # count, so the text says what is checked: no stop for THIS 'move toward' this round
            + " (nothing was sent: no stop was shown for this 'move toward' this round and this move ends farther from"
            " the goal in a straight line; the same step again sends it)"
        )

    @staticmethod
    def _husk_leave(q: dict) -> list:
        """S256: the 'leaves husk_N's 1"' parts of the Lua landing warning (agent_view.lua, the move facts), as stop
        texts; skipped when the last-denier stop already names that husk."""
        ds = q.get("denier_stop")
        ds = str(ds.get("text") if isinstance(ds, dict) else ds or "")
        out = []
        for m in re.finditer(r"leaves (husk_\w+)'s 1\"[^;]*", str(q.get("warning") or "")):
            # (fix round) the husk by its whole name: the stop naming husk_12 does not name husk_1
            if not re.search(rf"\b{re.escape(m.group(1))}\b", ds):
                out.append(m.group(0).strip())
        return out

    def _stops(self, q: dict, unit, force: bool, tail: str | None = None, extra: list | None = None) -> str | None:
        """Round 9 (review6 items 7, 8): the bridge's move stops (AB.move_stops: a detour, Overwatch at the landing, a
        landing engaged with an enemy that then gets a free hit, a paid move under half an inch, Hazardous terrain
        where it ends) stop the plan BEFORE the step is sent, with the facts; '!' at the end of the step overrides.
        The Overwatch reactions at the landing are shown either way. `extra`: more stop texts of the caller's."""
        ow = q.get("overwatch") or []
        if (self.units_now.get(str(unit)) or {}).get("wail"):
            # faults8 F7 (b7p_s2 CMD 107: Griza's Last Wail move stopped on leaving husk_5's 1", with the landing's
            # exposure): a unit acting through its Last Wail is removed right after that action: it denies and claims
            # nothing at the End Phase and is not there to be attacked, so neither stops it (nor is shown as a risk)
            extra = None
            q = {k: x for k, x in q.items() if k not in ("exposed", "exposure")}
            if isinstance(q.get("stops"), list):
                q["stops"] = [e for e in q["stops"] if self._stop_kind(e) != "exposure"]
        ex_ = q.get("exposure") if isinstance(q.get("exposure"), dict) else {}
        if ex_.get("no_next_round") and isinstance(q.get("stops"), list):
            # S292 (E3a): the landing's EXPOSURE says no next round is played (the deciding Refresh comes first): an
            # exposure stop that only the next round's part makes is dropped
            q = dict(q)
            q["stops"] = [
                e
                for e in q["stops"]
                if not (
                    self._stop_kind(e) == "exposure"
                    and _max_kill(e.get("text") if isinstance(e, dict) else e) < EXPOSURE_STOP_KILL
                )
            ]
        self._repeat_stops = []
        st = self._stop_texts(q.get("stops"), unit, force)
        rep, self._repeat_stops = self._repeat_stops, []
        st = self._stops_rest(q, unit, st, extra)
        for txt in rep:
            # faults7 #8: a repeat danger stop is "sent" only when no other stop keeps the step unsent
            # S320 (triage8 L-P13, 022p1 #63: "not a stop this time" beside "nothing was sent"): which stop held it
            self.events.append(
                f"({txt}: stopped once this round already, so by itself no stop now; the step stopped on the flag "
                "shown above)"
                if st and not force
                else f"({txt}: stopped once this round already, so sent)"
            )
        said = self._stops_said_text(q, unit, force, tail, st, ow)
        self._note_landing(q, unit, bool(said))
        return said

    def _note_landing(self, q: dict, unit, stopped: bool) -> None:
        """(2026-12-24) the landing a move / toward / reach check (or a listed charge or move row) judged: the plan
        rules read it after the step is matched (_rule_gate). Only while a plan book is kept."""
        if self.plan is None or not isinstance(q, dict):
            return
        if q.get("code") is not None and q.get("label") is not None:
            kind = q.get("kind")
            if kind not in ("charge", "move"):
                return
        else:
            kind = "move"
        self._rule_land = {"q": q, "unit": unit, "kind": kind, "stopped": stopped}

    def _stops_rest(self, q: dict, unit, st: list, extra: list | None) -> list:
        """The stops of a landing beside the Lua `stops` (_stops): leaving an engagement, the last denier, `extra`."""
        lv = Core._leaves(q)
        if lv and not any("leav" in str(s).lower() for s in st):
            # review9b N18: a move that LEAVES an engagement: each enemy it leaves gets a free hit first (rules 6.6)
            st.append(lv)
        ds = q.get("denier_stop")
        if isinstance(ds, dict):
            ds = ds.get("text")
        if isinstance(ds, str) and ds and ds not in st:
            # round 17 (review14c L4: the only denier of husk_2 walked out of deny reach, +10 to the enemy, and the
            # 'end' stop no longer saw it): the Lua move check's last-denier fact stops the move itself
            st.append(ds)
        st += [f"{unit} {x}" for x in extra or [] if x not in " ".join(st)]
        if st and clean_nudge(q.get("nudged")):
            # round 13b: the engine moves the point (a nudge, the SPD clamp, the edge pull) and the stops are judged
            # where it lands: the moved point is said first
            st.insert(0, clean_nudge(q["nudged"]))
        return st

    def _stops_said_text(self, q: dict, unit, force: bool, tail: str | None, st: list, ow: list) -> str | None:
        """_stops' result: the stop's text (with the landing's facts and the Overwatch lines), or None to go on."""
        if st and not force:
            # S260 (fault 8: a move stopped for leaving a husk showed the landing's exposure only once resent with
            # '!'): the stop carries the landing's facts the sent step would have shown, when no stop already says them
            land = []
            joined = " ".join(st)
            if q.get("exposed") and "exposed there to" not in joined:
                land.append(f"exposed there to: {_join(q['exposed'])}")
            ex = self._exposure_text(q)
            if ex and ex not in joined and "EXPOSURE " not in joined:
                land.append(ex)
            if (ex or "EXPOSURE " in joined) and _number(q.get("x")) and _number(q.get("z")):
                # S317 (triage7 A10): the landing's EXPOSURE was shown in this stop (the 'end' there reads it)
                self.exposure_shown_at.add((self.round_now, str(unit), float(q["x"]), float(q["z"])))
            return (
                "; ".join(st)
                + ("" if not land else " | AT THE LANDING: " + "; ".join(land))
                + ("" if not ow else " | OVERWATCH at the landing: " + "; ".join(ow))
                + (tail or f" (nothing was sent: {unit} keeps its AP; end the step with '!' to send it as written)")
            )
        if ow:
            self.events.append("(OVERWATCH at the landing: " + "; ".join(ow) + ")")
        return None

    # round 18 (R2 / T1): the Lua stops for a landing's or an action's danger (summed exposure reaching the unit's
    # hp; a provoked free hit that can be lethal): `kind` when the entry is {text, kind}, else read from its words
    # S315 (triage6 H6c): "hazard_path", the Lua view's stop on a charge across Hazardous terrain that the unit
    # survives (HANDBOOK: "take Hazardous damage on the way (once per unit per round, later a line)"); its key is the
    # moves' own Hazardous key (_hazard_check, _later_legs_stop), so moves and charges share the one stop a round
    DANGER_KINDS = ("exposure", "free_hit", "provoke", "lethal_hit", "hazard_path")
    CHARGE_HAZARD = re.compile(r"'s charge crosses hazardous terrain\b")

    @classmethod
    def _stop_kind(cls, e) -> str | None:
        if isinstance(e, dict):
            k = e.get("kind")
            return str(k) if k else None
        t = str(e).lower()
        if cls.CHARGE_HAZARD.search(t):
            # a crossing that defeats the unit ("DEFEATED before it attacks") stops every time, as a move's does
            return None if "defeated" in t else "hazard_path"
        if re.search(r"summed|together kill|attacks?, mean", t):
            return "exposure"
        if re.search(r"provokes?\b.*free hit|free hit.*(?:lethal|defeat)", t):
            return "free_hit"
        return None

    def _stop_texts(self, raw, unit, force: bool) -> list:
        """Round 18 (R2, T1; the owner's 'keep the count of stops down'): the Lua `stops` of a row or a check reply
        as texts ({text, kind} entries or texts). A danger stop (DANGER_KINDS) is made once per unit per round per
        kind: a later one is said as a one-line fact and does not stop. '!' never records one."""
        if isinstance(raw, str):
            raw = [raw]
        if isinstance(raw, dict):
            raw = [raw] if raw.get("text") else []
        out = []
        for e in raw if isinstance(raw, list) else []:
            txt = str(e.get("text") or "") if isinstance(e, dict) else str(e)
            if not txt:
                continue
            k = self._stop_kind(e)
            if (
                isinstance(e, dict)
                and k == "exposure"
                and e.get("no_next_round")
                and _max_kill(txt) < EXPOSURE_STOP_KILL
            ):
                # S292 (E3a, 001_p1: "next round" kill chances in the last round before the deciding Refresh): with
                # no next round, a stop that only the next round's part makes is no stop
                continue
            if k == "deck":
                # S292 (E1, 034_p1: a second Hunter's Sense moved the short Refresh): each card off the deck moves the
                # clock again, so a DECK stop is never "stopped once this round already"
                out.append(txt)
                continue
            if k and k in self.DANGER_KINDS or (k and isinstance(e, dict)):
                # (live_setup_g2 R5: 'charge E1' sent as "stopped once this round already" after a stop of 'move to
                # reach E3' at another landing) once per unit, round, kind AND landing (the stop's own "at (x,z)"):
                # the same landing sent again goes, another one is judged on its own
                at = re.search(r"\bat \((-?[\d.]+),(-?[\d.]+)\)", txt)
                key = (self.round_now, str(unit), k, at.groups() if at else None)
                if k == "hazard_path":
                    key = (self.round_now, str(unit), "hazard_path")  # S315 (H6c): the moves' key, any landing
                if key in self.stops_said:
                    # faults7 #8 (Griza n6p_s2 #152: "so sent" beside a NO CLOSER stop that kept the step unsent):
                    # worded by the caller once every stop is known (_stops)
                    self._repeat_stops.append(txt)
                    continue
                if not force:
                    self.stops_said.add(key)
            out.append(txt)
        return out

    @staticmethod
    def _leaves(q: dict) -> str | None:
        """Round 12c (review9b N18): the game side's flag for a move that leaves an engagement and draws free hits,
        read defensively: `leaves` (or `leaves_engagement` / `disengage`) as unit ids, {id, text} entries or a text;
        `leaves_text` beside it. The stop's line, or None."""
        lv = next((q[k] for k in ("leaves", "leaves_engagement", "disengage") if q.get(k)), None)
        if not lv:
            return None
        if q.get("leaves_text"):
            return str(q["leaves_text"])
        if isinstance(lv, str):
            return lv
        if isinstance(lv, dict):
            lv = [lv]
        ids, texts = [], []
        for e in lv if isinstance(lv, list) else []:
            if isinstance(e, dict):
                (texts if e.get("text") else ids).append(str(e.get("text") or e.get("id") or "?"))
            else:
                ids.append(str(e))
        if ids:
            texts.insert(
                0,
                f"the move leaves its engagement with {', '.join(ids)}: "
                + ("it gets" if len(ids) == 1 else "each gets")
                + " a free hit before the move (rules 6.6)",
            )
        return "; ".join(texts) or None

    @staticmethod
    def _two_leg_q(q: dict, dq: dict) -> dict:
        """A 'move to reach' reply with its free (Dash) leg `dq`, as one check reply for _stops: the round-7 Lua shape
        (`dash_stops` / `final_stops` beside a merged `stops`) as it is; an older one's `dash` stops, leaves and
        Overwatch merged in first, each named "the free (Dash) leg: ", the landing's named "at the landing: "."""
        if "dash_stops" in q or "final_stops" in q:
            return q

        def items(raw, head):
            raw = [raw] if isinstance(raw, str | dict) else raw if isinstance(raw, list) else []
            return [
                dict(e, text=head + str(e.get("text"))) if isinstance(e, dict) and e.get("text") else head + str(e)
                for e in raw
                if e
            ]

        dash = items(dq.get("stops"), "the free (Dash) leg: ")
        lv = Core._leaves(dq)
        if lv:
            dash.append("the free (Dash) leg: " + lv)
        if not dash and not dq.get("overwatch"):
            return q
        ow = list(dq.get("overwatch") or []) + [
            w for w in q.get("overwatch") or [] if w not in (dq.get("overwatch") or [])
        ]
        return dict(q, stops=dash + items(q.get("stops"), "at the landing: "), overwatch=ow)

    @staticmethod
    def _melee_intent(nx: str) -> tuple[str | None, int | None]:
        """(enemy, the AP it costs) when the plan step `nx` (after a move) is the moving unit's own melee attack on
        one enemy: 'attack E5' (1 AP) or a skill whose printed text is its own unit's melee attack (own_melee_skill_cost;
        its last named enemy); else (None, None): Spirit Master, a ranged skill, one that cannot be told keep the stop."""
        m = re.match(r"^\s*attack\s+([me]\d+)\b", nx, re.I)
        if m:
            return m.group(1).upper(), 1
        m = re.match(r"^\s*skill\s+(.+?)\s+(?:on\s+)?([me]\d+(?:\s*(?:,|and)?\s*[me]\d+)*)(?:\s*\([^()]*\))?\s*!?\s*$",
                     nx, re.I)  # fmt: skip
        if not m:
            return None, None
        ts = step_targets(m.group(2))
        cost = own_melee_skill_cost(re.sub(r"\s+\d+$", "", m.group(1).strip()))
        if cost is None or not ts or not all(t.startswith("E") for t in ts):
            return None, None
        return ts[-1], cost

    def _melee_for(self, d: dict, move_cost) -> str | None:
        """The plan's melee target for a move at decision d costing `move_cost` AP, when the unit still has the AP
        for that attack after the move (faults7 review P3: a move spending the last AP attacks nobody); else None."""
        if not self._melee_next or self._melee_cost is None:
            return None
        if self._melee_cost == 0:
            return self._melee_next
        ap = d.get("ap")
        mc = move_cost if _number(move_cost) else 1
        return self._melee_next if _number(ap) and ap - mc >= self._melee_cost else None

    def _hazard_check(self, d: dict, x: float, z: float, force: bool, shift: bool = False, leg: dict | None = None):
        """Before a move: Hazardous damage on its path is said; a way around it ending as close is taken instead
        (returns its (x, z)); a move whose Hazardous damage would defeat the unit stops the plan unless the step
        ends with '!'. Returns None to go on, (x, z) to go there instead, or the reason to stop."""
        unit = d.get("unit")
        if not unit:
            return None
        granted = str(d.get("type") or "").startswith("action_granted")
        # the enemy the plan's next step attacks: engaging it is the point of the move (a granted move costs no AP)
        melee = self._melee_for(d, 0 if granted else 1)
        extra = {"granted": True} if granted else {}
        if shift:
            # a shift is checked by its own rule (the straight clear line within SPD) and never rerouted: a move's
            # path-search detour ('around') is not a shift
            q = self._step_query("check_move", unit=unit, target=[x, z], shift=True, name=melee, **extra)
            bad = self._invalid_stop(q, unit, x, z, force, "shift", granted)
            if bad:
                return bad
            if q.get("valid") is False and q.get("reason") and not self._near_target(q, x, z):
                self.events.append(f"(shift to ({_num(x)},{_num(z)}): {q['reason']})")
            # S256 fix round: a typed shift out of a husk's 1" stops as a planned one does ('!' sends it)
            stop = self._stops(q, unit, force, extra=self._husk_leave(q))
            if not stop and q.get("valid") is not False and clean_nudge(q.get("nudged")):
                self.events.append(
                    f"({clean_nudge(q['nudged'])})"
                )  # round 13b: where the engine will put the shifted unit
            return stop
        q = self._step_query("check_move", unit=unit, target=[x, z], name=melee, **extra)
        bad = self._invalid_stop(q, unit, x, z, force, "move", granted)
        if bad:
            return bad
        hz_answered = False
        if leg:
            q, hz_answered = self._leg_filter(q, leg)
        # S317 (triage7 B6b, g017p1 l60-61: the stop and its WARNING described the typed point in Hazardous terrain,
        # then the dry 'around' point was sent): with a way round, the stops and facts are the point actually sent
        q_at, x_at, z_at = q, x, z
        a0 = q.get("around") if q.get("valid") is not False and q.get("hazard") else None
        if isinstance(a0, dict) and a0.get("x") is not None and a0.get("z") is not None:
            try:
                q2 = self._step_query("check_move", unit=unit, target=[a0["x"], a0["z"]], name=melee, **extra) or {}
            except (BadValue, ValueError):
                q2 = {}
            if isinstance(q2, dict) and q2 and q2.get("valid") is not False and not q2.get("error"):
                q_at = {k: v for k, v in q2.items() if k not in ("around", "hazard", "hazard_ends")}
                if leg:
                    q_at, _ = self._leg_filter(q_at, leg)
                x_at, z_at = float(a0["x"]), float(a0["z"])
        # S256 fix round: a typed move out of a husk's 1" stops as a planned one does ('!' sends it, the WARNING stays)
        stop = self._stops(q_at, unit, force, extra=self._husk_leave(q_at))
        if stop:
            if "EXPOSURE " in stop or "exposed there to" in stop:
                self.exposure_shown_at.add((self.round_now, str(unit), float(x_at), float(z_at)))  # (A10)
            if q_at is not q:
                stop = (
                    f"the path to ({_num(x)},{_num(z)}) crosses Hazardous {q.get('hazard')}; the move goes round it to "
                    f"({_num(x_at)},{_num(z_at)}), judged there: {stop}"
                )
            return stop
        if clean_nudge(q_at.get("warning")):
            self.events.append(f"WARNING: {clean_nudge(q_at['warning'])}")
        if q_at.get("exposed"):
            # round 16 (review13b F7): the Lua side's attackers of the landing, on a typed move too
            self.events.append(f"(at ({_num(x_at)},{_num(z_at)}): exposed there to: {_join(q_at['exposed'])})")
        ex = self._exposure_text(q_at)
        if ex:
            self.events.append(f"(at ({_num(x_at)},{_num(z_at)}): {ex})")
        h = q.get("hazard")
        if not q.get("valid") or not h:
            return None
        if q.get("around"):
            a = q["around"]
            land = getattr(self, "_rule_land", None)
            if isinstance(land, dict) and isinstance(land.get("q"), dict):
                # fix round (review rules #8): the plan rules judge the route taken: the way round, which takes no
                # Hazardous damage and lands at its own point (its facts are read there: rule_facts)
                drop = ("hazard", "hp", "exposed", "exposure", "kill_now", "kill_next", "no_next_round", "stops")
                q2 = {k: v for k, v in land["q"].items() if k not in drop}
                q2.update(x=a["x"], z=a["z"], rerouted=True)
                self._rule_land = dict(land, q=q2)
            self.events.append(
                f"(the path to ({_num(x)},{_num(z)}) crosses Hazardous {h}; going around to ({_num(a['x'])},"
                f"{_num(a['z'])}) instead)"
            )
            return a["x"], a["z"]
        hp = q.get("hp")
        force = force or hz_answered  # S294 pass 2: Hazardous on this queued leg was shown and answered with '!'
        if hp is not None and h >= hp and not force:
            return (
                f"the path to ({_num(x)},{_num(z)}) crosses Hazardous {h} and {unit} has {_num(hp)} hp: it would be "
                "defeated (end the step with '!' to send it as written)"
            )
        # S185 (an Opus game: "move toward" took Hazardous 3 twice, the warning arriving only after the move was sent):
        # the engine walks round Hazardous terrain whenever a route within this move fits, so the checked path's
        # damage is the walked route's. Fix round (review m2 / m3): the cause is said as it is (the landing, or a
        # crossing no route round fits), the warning line comes every time, and the stop is a danger stop: once per
        # unit per round (round 18's "keep the count of stops down"), '!' never records one.
        cause = (
            "it ends in Hazardous terrain"
            if q.get("hazard_ends")
            else "no route round it fits this one move (a route over two moves is not checked)"
        )
        warn = f"the path to ({_num(x)},{_num(z)}) takes Hazardous {h} ({unit} at {_num(hp)} hp): {cause}"
        key = (self.round_now, str(unit), "hazard_path")
        if not force and key not in self.stops_said:
            self.stops_said.add(key)
            return f"{warn} (nothing was sent: {unit} keeps its AP; end the step with '!' to send it as written)"
        if force:
            self.events.append(f"(WARNING: {warn}; sent as written)")
        else:
            self.events.append(f"(WARNING: {warn}; stopped once this round already, so sent)")
        return None

    def _place_check(self, x: float, z: float, card, force: bool) -> str | None:
        """_place_check_core, then (2026-12-24) the point's facts kept for the plan rules (_rule_gate)."""
        self._place_q = None
        out = self._place_check_core(x, z, card, force)
        if self.plan is not None:
            self._rule_land = {
                "q": self._place_q or {},
                "kind": "place",
                "x": x,
                "z": z,
                "card": card,
                "unit": None,
                "stopped": bool(out),
            }
        return out

    def _place_check_core(self, x: float, z: float, card, force: bool) -> str | None:
        """A hand-typed deploy point (round 9: Hazardous terrain stops). Round 15 (review12a A5, the losing deploy:
        no fact at an explicit 'place X,Z'): the Lua check_place (asked with the staged card's `name`) facts there
        (`facts`: engaged on landing, the enemy units that can attack it before it acts, what its defeat gives the
        enemy) are said for every point; a point the Lua side flags (`stops`, or `stop`) stops before it is sent, and
        so does one the engine's placement check refuses (`refused`, its reason; `valid` false with `reason` /
        `nearest` read too). '!' places it anyway."""
        try:
            q = self._step_query("check_place", target=[x, z], **({"name": card} if card else {})) or {}
        except (BadValue, ValueError):
            q = {}
        self._place_q = q if isinstance(q, dict) else {}
        f = q.get("facts")
        facts = "; ".join(str(x0) for x0 in f) if isinstance(f, list) else str(f or "")
        why = q.get("refused") if isinstance(q.get("refused"), str) else None
        if q.get("valid") is False:
            why = str(q.get("reason") or why or "refused")
        if facts and not force and not why:
            # round 17 (review14b K13(5)): no facts for a point the placement check refuses
            self.events.append(f"(place at ({_num(x)},{_num(z)}): {facts})")
        if force:
            return None
        tail = " (nothing was sent; end the step with '!' to send it as written)"
        if why:
            n = q.get("nearest")
            way = (
                f"; 'place {_num(n['x'])},{_num(n.get('z'))}' is the nearest point that fits"
                if isinstance(n, dict) and n.get("x") is not None
                else ""
            )
            return f"({_num(x)},{_num(z)}) cannot take the unit: {why}{way}{tail}"
        st = q.get("stops") or q.get("stop")
        if isinstance(st, dict) and not st:
            st = None  # an empty Lua table
        pocket = q.get("pocket")
        if isinstance(pocket, str) and pocket:
            # S320 (triage8 M12, 023p1 R6: a typed 'place X,Z' boxed M7 in a closed pocket, while the listed points
            # carry the CLOSED POCKET check and say "a typed 'place X,Z' checks them"): the Lua check_place `pocket`
            # (AB.pocket_words) stops the point as the listed ones are flagged
            st = ([str(s) for s in st] if isinstance(st, list) else [str(st)] if st else []) + [pocket]
        ci = q.get("closes_in")
        if not st and ((isinstance(ci, list) and ci) or q.get("closes_self")):
            # round 17 (K2): a typed point that closes in own units (the Lua check_place `closes_in`)
            st = [
                str(
                    q.get("closes_text")
                    or f"closes in your {', '.join(str(u) for u in ci or [])} (no legal move while this unit stands here; activate this unit first to free them)"
                )
            ]
        if st:
            txt = "; ".join(str(s) for s in st) if isinstance(st, list) else st if isinstance(st, str) else facts
            return f"({_num(x)},{_num(z)}): {txt or 'the point is flagged'}{tail}"
        hz = q.get("hazard")
        if hz:
            return (
                f"({_num(x)},{_num(z)}) is in Hazardous terrain: {hz} damage at the unit's first activation start"
                + tail
            )
        return None

    @staticmethod
    def _via_text(q: dict) -> str:
        """Round 18 (R12): the Lua toward reply's route waypoint (`via` {x, z[, text]} or a list of them: the first)."""
        v = q.get("via")
        if isinstance(v, list):
            v = v[0] if v else None
        if not isinstance(v, dict) or not _number(v.get("x")) or not _number(v.get("z")):
            return ""
        return f"the way runs via ({_num(v['x'])},{_num(v['z'])})" + (f" ({v['text']})" if v.get("text") else "")

    @staticmethod
    def _protected_text(st: dict) -> str:
        """Round 18 (review15b R3: "damage 4 (LETHAL) ... absorber M2 hp 1 -> 0" did not say whether absorbing saves
        M7): the Lua `protected_hp_after` (the unit at stake's hp if the absorb is taken), or its text."""
        if st.get("protected_text"):
            # (the Lua side also puts it in attacks_note, printed on the same line: said once)
            if str(st["protected_text"]) in str(st.get("attacks_note") or ""):
                return ""
            return f"; {st['protected_text']}"
        ph = st.get("protected_hp_after")
        if not _number(ph):
            return ""
        pf = st.get("protected_hp_after_fist")
        return (
            f"; if absorbed: {st.get('unit')} hp {_num(st.get('hp'))} -> {_num(ph)}"
            + (" (DEFEATED)" if ph <= 0 else " (survives)")
            + (
                f"; with Caldera's Fist used on the rest: -> {_num(pf)}" + (" (DEFEATED)" if pf <= 0 else "")
                if _number(pf) and pf != ph
                else ""
            )
        )

    @staticmethod
    def _exposure_text(q: dict) -> str:
        """Round 17 (M3 / M4 / J6): the Lua side's `exposure` ({text} or a text) of a unit at a point, else ""."""
        ex = q.get("exposure") if isinstance(q, dict) else None
        if isinstance(ex, dict):
            ex = ex.get("text")
        return re.sub(r"^EXPOSURE\s+", "", str(ex)) if isinstance(ex, str) and ex else ""

    NEAR_FAILED = "no free legal point next to"

    def _near_failed(self, near: str, card, q: dict) -> str:
        """Round 17 (L10): a 'place near X' with no point: the fact, then the units of the seat that have a free legal
        point next to them now (the same place_near check, at most 4 named)."""
        why = str(q.get("error") or "")
        why = re.sub(r"^no free legal point next to [ME]\d+:?\s*", "", why).strip()
        ok = []
        for uid in sorted(self.units_now, key=lambda u: (len(u), u)):
            if not str(uid).startswith("M") or uid == near or len(ok) >= 4:
                continue
            try:
                q2 = self._step_query("place_near", unit=uid, name=card) or {}
            except (BadValue, ValueError):
                continue
            if q2.get("x") is not None:
                ok.append(uid)
        return (
            f"{self.NEAR_FAILED} {near}"
            + (f" ({why})" if why else "")
            + (f"; units of yours with one now: {', '.join(ok)} ('place near {ok[0]}')" if ok else "")
        )

    @staticmethod
    def _near_target(q: dict, x: float, z: float) -> bool:
        """Round 15 (review12b B18: a shift of exactly its SPD read as refused, "nearest legal point toward it: (-7,1)
        (0" short)", and the engine took it): the check's nearest legal point is the asked point itself."""
        n = q.get("nearest")
        try:
            return isinstance(n, dict) and abs(float(n["x"]) - x) <= 0.1 and abs(float(n["z"]) - z) <= 0.1
        except (KeyError, TypeError, ValueError):
            return False

    def _invalid_stop(self, q: dict, unit, x: float, z: float, force: bool, verb: str, granted: bool) -> str | None:
        """Round 15 (review12a A3, review12c C2: W13 / X13 / Q11 still broken, 0 of 9 refusals reached a seat): the
        Lua move check already says a move is NOT legal (`valid` false, its `reason` with the speed, the distances
        and the nearest legal point, `nearest` {x, z}); the step stops BEFORE it is sent, with that reason, and spends
        nothing. '!' sends it to the engine as written. A granted move is judged so only when the check says it judged
        the grant (`granted` in the reply: a grant's distance is not the unit's SPD). The nearest point equal to the
        asked one is no refusal (B18)."""
        if q.get("valid") is not False or force or self._near_target(q, x, z):
            return None
        if granted and not q.get("granted"):
            return None
        why = str(q.get("reason") or "the engine's move check says this point is not reachable now")
        n = q.get("nearest")
        tail = ""
        if isinstance(n, dict) and n.get("x") is not None:
            # S190 (live11 #28 / #29: the Lua side's (7.45,2.73), checked by the engine's move check, sent back as
            # 'move 7.5,2.7', which the engine refused): the point as the check gave it, to the hundredth
            tail = f"; '{verb} {_pt(n['x'])},{_pt(n.get('z'))}' goes to the nearest legal point"
        return (
            f"{verb} to ({_num(x)},{_num(z)}) is not legal: {why}{tail} (nothing was sent: {unit} keeps its AP; end the "
            "step with '!' to send it to the engine as written)"
        )

    def _subprompt(
        self, step, d: dict, point_ok: bool = True, used: list | None = None
    ) -> tuple[str | None, object | None]:
        """Answer a target / slot prompt that follows a step, from the step's own target; else (None, None). A point
        answers a position / point prompt only, and once (`point_ok`; round 13, review10c W3: Cataclysmic Blast's
        point was sent again to its damage-order picker, which refused it, and the reply said NOT CARRIED OUT).
        `used`: the (unit, label) this step's earlier target prompts took."""
        if not isinstance(step, dict):
            if isinstance(step, str):
                # the step's own target: 'cast X on M3!' (the '!' is not part of it), 'skill Heal M9 (Herald)'
                m = CAST_STEP.match(step.strip())
                t = step_target(m) if m else None
                if not m:
                    m2 = re.match(r"^(?:charge|attack)\s+([me]\d+)\b", step.strip(), re.I)
                    t = m2.group(1) if m2 else None
                step = {"target": t.strip()} if t else {}
            else:
                step = {}
        t = step.get("target") or step.get("charge") or step.get("attack")
        if t is None:
            return None, None
        opts = d.get("options") or []
        m = re.match(r"^\(?\s*(-?[\d.]+)\s*,\s*(-?[\d.]+)\s*\)?$", str(t))
        if m:
            if not point_ok or not re.search(r"(position|point|granted_move)", str(d.get("type"))):
                return None, None
            x, z = float(m.group(1)), float(m.group(2))
            for o in opts:
                if o.get("x") is not None and abs(o["x"] - x) < 0.15 and abs(o["z"] - z) < 0.15:
                    return o["code"], None
            return None, {"destination": [x, 1.1, z]}
        # round 10 (review7 c1, c12): a multi-target picker gets the step's targets in ONE answer: a repeat-allowed
        # skill named with one target (Onslaught 'skill Onslaught on E6') takes it for every attack, as the seat's
        # picker does when that target is clicked max times; a list is sent as written; a different-targets picker
        # (Spirit Master, Sweep) named with too few is left to the agent (its prompt says the form)
        ts = step_targets(t)
        mt = d.get("multi")
        if isinstance(mt, dict) and ts and (mt.get("skill") or len(ts) > 1):
            lo, hi = int(mt.get("min") or 1), int(mt.get("max") or 1)
            if len(ts) == 1 and not mt.get("distinct") and mt.get("skill"):
                ts = ts * hi
            if lo <= len(ts) <= hi and not (mt.get("distinct") and len(set(ts)) < len(ts)):
                return None, {"targets": ts}
            return None, None
        if len(ts) > 1:
            rows = [o for o in opts if o.get("target")]
            if not rows and SLOT_PROMPT.search(str(d.get("type") or "")):
                # S292 (A1, 000_p2: 'cast Rebounding Throw on M1, E7' sent {"targets": [M1, E7]} to the item slot; the
                # engine read no card_name and cancelled the cast, "plan done"): a slot (item, mode, number, card name)
                # never takes the step's units: its one answer is taken, else the plan stops there and asks
                pick = [o for o in opts if not self._is_no_row(o)]
                if len(pick) == 1:
                    return pick[0]["code"], None
                ask = str(d.get("prompt") or "").strip()
                self._sub_stop = (
                    f"the cast now asks {ask or 'its ' + str(d.get('type'))} and the step's units ({', '.join(ts)}) do "
                    "not answer it (nothing was sent to it; the prompt is open: answer one of its options, or cancel)"
                )
                return None, None
            if not rows:
                return None, {"targets": ts}
            # faults7 review P13 ('cast Rebounding Throw on M2, E1' sent {"targets": ["M2", "E1"]} to each of its two
            # one-target prompts, refused): a one-target prompt takes the step's next unit not yet taken, in order
            taken = {u for u, _ in used or []}
            nxt_t = next((t1 for t1 in ts if t1 not in taken), None)
            o = next((o for o in rows if str(o["target"]).upper() == nxt_t), None)
            if o is None and nxt_t is not None:
                # S292 (A1 second path, 002_p1 / 011_p1: "M1, E5 does not answer it" while E5 was simply not offered)
                self._sub_stop = (
                    f"{nxt_t} is not among this prompt's targets: {' | '.join(str(x.get('label')) for x in rows)} "
                    "(the target prompt is open: answer one of them, or cancel)"
                )
            return (o["code"], None) if o else (None, None)
        for o in opts:
            if str(o.get("target") or "").upper() == str(t).upper():
                return o["code"], None
        return None, None

    def _exposure_seen_here(self, unit) -> bool:
        """S317 (triage7 A10): did a move stop show the EXPOSURE of where `unit`'s last move (this round) was sent?"""
        lm = (getattr(self, "last_move_to", None) or {}).get(str(unit))
        if not lm or lm[0] != self.round_now:
            return False
        return any(
            r == self.round_now and u == str(unit) and abs(x - lm[1]) <= 0.3 and abs(z - lm[2]) <= 0.3
            for r, u, x, z in getattr(self, "exposure_shown_at", set())
        )

    @staticmethod
    def _own_splash(d: dict, code) -> str | None:
        """S317 (triage7 C17, g001p1 l137: 'skill Bombardment on E8' answered the target prompt inside the plan; the
        prompt's BOMBARDMENT line, never shown, said the splash hit the attacker M9 for 3): a skill target chosen inside
        a plan whose splash (the prompt's own BOMBARDMENT line, agent_view.lua) hits one of your units stops with the
        target prompt open. Returns the stop's text or None."""
        if "skill_target" not in str(d.get("type") or ""):
            return None
        m = re.search(r"BOMBARDMENT:.*?your own units included: (.*?)(?:\n|$)", str(d.get("info") or ""))
        o = next((x for x in d.get("options") or [] if str(x.get("code")) == str(code)), None)
        tgt = str((o or {}).get("target") or "").upper()
        if not m or not tgt:
            return None
        seg = next((s for s in m.group(1).split("; ") if s.strip().upper().startswith(tgt + ":")), "")
        own = re.findall(r"\b([ME]\d+) \(YOURS\) (\d+)( LETHAL)?", seg)
        if not own:
            return None
        hits = ", ".join(f"{u} {n}{' LETHAL' if lt else ''}" for u, n, lt in own)
        return (
            f'Bombardment on {tgt}: on a hit its splash (3 to each other unit within 3" of {tgt}) also hits your own '
            f"{hits} (the target prompt is open, nothing more was sent: answer '{tgt}' to go on, another target, or "
            "cancel)"
        )

    @staticmethod
    def _is_no_row(o: dict) -> bool:
        """S292: a decline / cancel / pass row (the way out of a prompt, not one of its answers)."""
        lab = str(o.get("label") or "").strip().lower()
        return o.get("kind") in ("decline", "cancel", "pass") or lab in ("decline", "cancel", "pass")

    # S303 (the verdict's minor 2): a plan rule's reminder of a step that was not carried out goes with it
    PLAN_LINES = ("(move plan:", "(move toward all:", "(move to reach ", "(plan rule ")

    @staticmethod
    def _is_skill_name(name: str, d: dict) -> bool:
        """S267 (B): is `name` a skill of decision d's menu (an option of kind skill, offered or gated), not a card?"""
        low = str(name).strip().lower()
        for o in list(d.get("options") or []) + list(d.get("gated") or []):
            if not isinstance(o, dict):
                continue
            if str(o.get("skill") or "").lower() == low or str(o.get("label") or "").lower() == "skill " + low:
                return True
        return False

    def _drop_plan_lines(self, a: int, b: int) -> None:
        """(round 5, L4) the plan lines a step's matching added (events a..b-1) of a step that was not carried out."""
        self.events[a:b] = [e for e in self.events[a:b] if not str(e).startswith(self.PLAN_LINES)]

    @staticmethod
    def _card_key(name) -> str:
        """S267 (E): a card's name as a prompt type reads it ("Everkeep Reliquary" -> "everkeep_reliquary")."""
        return re.sub(r"[^a-z0-9]+", "_", str(name or "").lower().replace("'", "")).strip("_")

    def _step_prompt(self, d: dict) -> bool:
        """S267 (E): is d the prompt the agent's own explicit step of this act opened (the step's card names it: 'relic
        Everkeep Reliquary' opens everkeep_reliquary)? A standing order does not answer it; it answers the rest."""
        key = getattr(self, "_step_card", None)
        if not key or d.get("status") != "decision":
            return False
        dec = getattr(self, "_step_dec", None)
        if dec is not None:
            # S269: the act is over: only the prompt it stopped at (the step's own) is still the agent's
            return self._dkey(d) == dec
        about = self._card_key(d.get("about"))
        return key in (self._card_key(d.get("type")), prompt_key(d), about)

    def _deliver(self, d: dict, code, value) -> dict:
        # S267 (E): the card this explicit step acts with (a relic, a legacy, a cast): the prompt it opens is the
        # agent's to answer, never a standing order's
        so = next((x for x in d.get("options") or [] if code is not None and x.get("code") == code), {})
        card_ = so.get("card")
        if not card_ and so.get("kind") in ("relic", "legacy"):
            # S317 (triage7 A7a, g004p1 #79: the relic row {"kind": "relic", "label": "relic Everkeep Reliquary"} has no
            # `card`, so the standing order 'decline everkeep_reliquary always' answered the step's own prompt): the
            # card's name from the row's label
            card_ = re.sub(r"^\s*(?:relic|legacy)\s+", "", str(so.get("label") or ""), flags=re.I).strip() or None
        self._step_card = (
            self._card_key(card_)
            # S269: an item step's option kind is "equip" (agent_view.lua), never "item"
            if card_ and so.get("kind") in ("relic", "legacy", "spell", "swift", "equip")
            else None
        )
        self._step_dec = None  # S269: a new step: its own prompt is not known yet
        dest = value.get("destination") if isinstance(value, dict) and value.get("action") == "move" else None
        if isinstance(dest, list | tuple) and len(dest) >= 3 and d.get("unit"):
            # S317 (triage7 A10): where this unit's last move was sent (the 'end' stop reads it)
            self.last_move_to = {str(d["unit"]): (self.round_now, float(dest[0]), float(dest[2]))}
        elif so.get("kind") == "move" and _number(so.get("x")) and _number(so.get("z")) and d.get("unit"):
            self.last_move_to = {str(d["unit"]): (self.round_now, float(so["x"]), float(so["z"]))}
        r = self.adapter.answer(d["id"], code=code, value=value)
        self._answered(d, r)
        self.stats["steps"] += 1
        if d.get("type") == "action_first_activator":
            lab = next((str(o.get("label")) for o in d.get("options") or [] if o.get("code") == code), str(code))
            # S180: by the number the seat was shown it under (None: a plan answered it unshown)
            self.first_answer = (self._shown_no_of(d), lab, d.get("round", self.round_now))
        got = self._seat_lines(r.get("events"), d, own=d.get("type"))
        self.events += got
        for e in got:
            mv = NO_VALID_TARGETS.match(re.sub(r"^\[private \w+\]\s*", "", str(e)))
            if mv and self._is_skill_name(mv.group(1), d):
                # S267 (B): a skill (Spirit Master) has no card: the AP is not spent
                self.events.append(f"(skill {mv.group(1)} was refused: no valid target for it; nothing was spent)")
            elif mv:
                # round 18 (review15d T5: "No valid targets for Price of Devotion" read as the card lost): the walk
                # aborted before anything was paid
                self.events.append(
                    f"(the cast of {mv.group(1)} was refused: no valid target for it; {mv.group(1)} stays in your hand "
                    "and nothing was spent)"
                )
        self._private(r)
        self.alarms += r.get("alarm") or []
        for s in r.get("landed") or []:
            self.events.append(f"landed: {s}")
        if r.get("error"):
            r["refused"], r["reason"] = True, self._shown_ids(str(r["error"]))
        nxt = r.get("next") or {}
        if nxt.get("status") == "waiting" and nxt.get("who") != "opponent":
            r["next"] = self._pull(self.act_wait_s)
            nxt = r["next"] or {}
        o = next((x for x in d.get("options") or [] if code is not None and x.get("code") == code), {})
        if o.get("kind") in ("attack", "charge") and not r.get("error") and d.get("type") == "action_choose_action":
            # S175: an attack or a charge sent this round (the passive-round stop and the PLAY line read it until the
            # next view's attack record has it)
            self.attack_sent_round = d.get("round", self.round_now)
        if (
            d.get("type") == "deploy_swap_target"
            and not r.get("error")
            and (o.get("kind") == "cancel" or str(o.get("label")).strip().lower() == "cancel")
            and nxt.get("status") == "decision"
            and nxt.get("type") == "deploy_swap_source"
        ):
            # round 17 (review14a J10: one 'cancel' at the second picker went back to the first, and the plan's next
            # step stopped there): a cancel leaves the swap
            c2 = next(
                (
                    x
                    for x in nxt.get("options") or []
                    if x.get("kind") == "cancel" or str(x.get("label")).strip().lower() == "cancel"
                ),
                None,
            )
            if c2:
                self.events.append("(cancel: the swap is left; its first picker was cancelled too)")
                r2 = self.adapter.answer(nxt["id"], code=c2["code"])
                self._answered(nxt, r2)
                self.stats["steps"] += 1
                self.events += self._seat_lines(r2.get("events"), nxt, own=nxt.get("type"))
                nx2 = r2.get("next") or {}
                if nx2.get("status") == "waiting" and nx2.get("who") != "opponent":
                    nx2 = self._pull(self.act_wait_s)
                r["next"] = nx2
        return r

    @staticmethod
    def _place_card(o: dict | None) -> str | None:
        """Faults7 #19: the unit a deploy option places (its `card`, else its label's "place <card>"), lower case."""
        if not isinstance(o, dict):
            return None
        if o.get("card"):
            return str(o["card"]).lower()
        m = re.match(r"^place\s+(.+?)\s*(?:[@(]|$)", str(o.get("label") or ""), re.I)
        return m.group(1).strip().lower() if m else None

    @staticmethod
    def _excluded(step, d: dict, code, value, excl: list) -> str | None:
        """Round 12e (the Lua side's `excludes`): a deploy point this plan's earlier placement listed as 'not both'
        (their bases overlap) stops before it is sent; '!' sends it."""
        if not excl or (isinstance(step, str) and step.strip().endswith("!")):
            return None
        o = next((x for x in d.get("options") or [] if code is not None and x.get("code") == code), None)
        pos = (o.get("x"), o.get("z")) if o else (value.get("position") if isinstance(value, dict) else None)
        if not pos or pos[0] is None:
            return None
        card = Core._place_card(o) if o else None
        if not o and isinstance(value, dict) and value.get("staged_idx") is not None:
            want = int(value["staged_idx"])
            card = next(
                (
                    str(st.get("card")).lower()
                    for n, st in enumerate(d.get("staged") or [], 1)
                    if int(st.get("idx") or n) == want and st.get("card")
                ),
                None,
            )
        for x, z, k, *ex in excl:
            # faults7 #19 (Auric p2p_s8 #17: Twinblades@(-13.9,-12.7) stopped by Auric's exclusion of Cabra Mauler's
            # point there): an excluded point is another unit's option only when both units are known to differ; a
            # TYPED position (review P9: the bases may differ in size) only when this menu lists its unit there
            listed = o is not None or any(
                Core._place_card(y) == card and abs(y.get("x") - x) < 0.15 and abs(y.get("z") - z) < 0.15
                for y in d.get("options") or []
                if _number(y.get("x")) and _number(y.get("z"))
            )
            if ex and ex[0] and card and ex[0] != card and listed:
                continue
            if abs(pos[0] - x) < 0.15 and abs(pos[1] - z) < 0.15:
                return (
                    f"({_num(pos[0])},{_num(pos[1])}) and step {k}'s point cannot both be used (their bases overlap); "
                    "nothing was sent (end the step with '!' to send it as written)"
                )
        return None

    @staticmethod
    def _ends_activation(d: dict, code, value) -> bool:
        """Does this answer end the unit's activation (an 'end' option, or the raw 'end')?"""
        if value == "end":
            return True
        for o in d.get("options") or []:
            if code is not None and o.get("code") == code:
                return o.get("kind") == "end" or str(o.get("label")).lower().startswith("end")
        return False

    def _enemy_cast(self, line: str) -> bool:
        """A public swift cast line (SWIFT_CAST) of the other seat (a seat's own cast is not the enemy's reaction)."""
        m = SWIFT_CAST.match(line)
        if not m:
            return False
        return (m.group(1) or m.group(2)) not in SEAT_WORDS.get(self.seat or "", ())

    def _opp_verdict(self, n0: int, a0: int, log: list) -> str | None:
        """What the opponent did since event n0 / alarm a0, from what this seat may read: None when nothing it can
        see happened (round 12: an answer to a hand-gated window has no line, so a pass there reads as nothing at
        all, the same as no window) or when every line is a public decline (a note in the log); else why the plan
        stops: its public lines (an answer, a swift cast) and the alarms."""
        new = [str(e) for e in self.events[n0:]]
        opp = [e for e in new if e.startswith("[OPP]") or self._enemy_cast(e)]
        alarms = self.alarms[a0:]
        if not opp and not alarms:
            return None
        if opp and all(OPP_DECLINED.match(e) for e in opp) and not alarms:
            # round 13 (review10c W17): "window", not "reaction window" (a Chaotic Impulse decline is not a reaction);
            # only public answers reach here (seat_events drops the hand-gated ones)
            # round 14 (review11c V15(5)): the public prompt it declined is named (an absorb, Andravon's Protection)
            tys = sorted({m.group(1) for e in opp if (m := re.match(r"^\[OPP\] ([\w:]+) ->", e))})
            what = f" ({', '.join(tys)})" if tys else ""
            log.append(f"  (the enemy's window passed: it declined{what}; the plan goes on)")
            return None
        what = "; ".join(you_words(e, self.seat) for e in opp[-4:]) if opp else "it acted against you"
        return f"the enemy reacted: {what}" + (f"; {'; '.join(alarms)}" if alarms else "")

    def _own_act(self, d: dict) -> bool:
        """Round 13 (review10b U1): this seat's own activation runs while it answers `d` (public: its unit is the
        active one): its action menu or unit choice, the game side's `own_activation` when it sends it, else the last
        view's active unit being the seat's."""
        ty = str(d.get("type") or "")
        if ty == "action_choose_action":
            return bool(d.get("unit_mine", True))
        if ty == "action_select_unit":
            return True
        if d.get("own_activation") is not None:
            return bool(d["own_activation"])
        return any(u.get("active") and str(k).startswith("M") for k, u in self.units_now.items())

    TURN_START = ("action_select_unit", "action_choose_action", "action_first_activator")
    # the prompts of a phase step (setup, deployment, initiative, the end phase), never a reaction inside an activation
    PHASE_PROMPT = re.compile(r"^(?:deploy_|deployment_|initiative_|setup_|end_phase|relic_claim|mulligan|turn:)", re.I)

    @classmethod
    def _turn_start(cls, x: dict, round0) -> bool:
        """Round 13b: `x` is a decision that starts this seat's turn or a phase step (its unit choice or menu, the
        first activator, a new round's or the end phase's prompts), not a reaction inside an activation."""
        if x.get("status") != "decision":
            return False
        ty = str(x.get("type") or "")
        if ty in cls.TURN_START or cls.PHASE_PROMPT.match(ty):
            return True
        return round0 is not None and x.get("round") not in (None, round0)

    def _out_of_turn(self, d: dict) -> bool:
        """Round 13b: `d` is this seat's prompt inside the ENEMY's activation, by public facts: not a turn start, and
        the game side's `own_activation` is false (else the last view's active unit is the enemy's)."""
        if self._turn_start(d, d.get("round")):
            return False
        if d.get("own_activation") is not None:
            return not d["own_activation"]
        return any(u.get("active") and str(k).startswith("E") for k, u in self.units_now.items())

    def _units_left(self, side: str, but=None) -> bool:
        """A unit of `side` ("M" / "E") not yet activated this round in the last view (other than `but`)."""
        return any(
            str(k).startswith(side) and k != but and not u.get("exhausted") and not u.get("active")
            for k, u in self.units_now.items()
        )

    def _next_is_mine(self, d: dict, code, value, start_unit=None) -> bool:
        """Round 13 (review10b U1): after this answer the next mover is this seat by public facts alone: its own
        activation goes on (the answer does not end it: any prompt type, Ark's Vision, Soul Sacrifice, a target), it
        chose to activate first, or it ended an activation while the enemy has no unit left this round and it has.
        Then any decision the opponent holds is a window and is waited through, whatever kind it is."""
        ty = str(d.get("type") or "")
        if ty == "action_first_activator":
            o = next((x for x in d.get("options") or [] if code is not None and x.get("code") == code), None)
            lab = str((o or {}).get("label") or value or "").lower()
            return "first" in lab and "defer" not in lab
        if ty == "action_choose_action" and self._ends_activation(d, code, value):
            # (an 'end_granted' at a grant's prompt ends the grant, not the activation)
            return not self._units_left("E") and self._units_left("M", but=d.get("unit"))
        return bool(start_unit) or self._own_act(d)

    def _through_window(
        self,
        d: dict,
        code,
        value,
        nxt: dict,
        more: bool,
        log: list,
        n0: int | None = None,
        a0: int | None = None,
        in_activation: bool | None = None,
        start_unit: str | None = None,
    ) -> tuple[dict, str | None]:
        """Two seats: a step mid-activation handed the decision to the opponent (its reaction window: a swift, a
        retaliation, an absorb). With steps left, wait for its answer: a decline (or its standing order's decline)
        changed nothing, so the plan goes on at the decision that follows; anything else (a cast, a retaliation) or
        an alarm stops the plan and shows it. Returns (the next decision, why the plan stops or None).
        `n0` / `a0`: count the opponent's lines from there (a pull before this one); `in_activation`: known by the
        caller (a routine follow-up of the activation's own step)."""
        if not (self.two_seat and nxt.get("status") == "waiting" and nxt.get("who") == "opponent"):
            return nxt, None
        if in_activation is None:
            # round 13 (review10b U1): from what this seat knows only (its own activation still runs after this
            # answer, whatever the prompt's type; the first activation is its own; the enemy has no unit left), never
            # from what the opponent was asked: every opponent decision then is a window, waited through alike, after
            # the plan's last step too (`more` is no longer read)
            in_activation = self._next_is_mine(d, code, value, start_unit)
        if not in_activation:
            return nxt, None  # the turn passes for real: the opponent's activation is never waited on
        n0 = len(self.events) if n0 is None else n0
        a0 = len(self.alarms) if a0 is None else a0
        got = self._pull(self.window_wait_s)
        if got.get("status") == "over":
            return got, None
        if got.get("status") != "decision":
            # round 12: worded as any other wait (the decision the opponent owes is not named: it may be a window
            # only a held card opens)
            return got, (
                f"the opponent is playing (no decision of yours within {self.window_wait_s:g} s); call "
                "wait_for_turn, then send the rest"
            )
        return got, self._opp_verdict(n0, a0, log)

    def act(self, plan) -> str:
        """Round 17 (J1): act, with no Lua table address in the reply (scrub)."""
        try:
            steps = plan if isinstance(plan, list) else [plan]
            steps = self._mode_target_steps(steps)
            out = self._act(steps)
            note = self._note_mode_target(steps, out)
            return scrub(out + (f"\n{note}" if note else ""))
        finally:
            self._end_step_card()

    # S320 (triage8 L-P2, 005p1 l65-67: 'cast Choice of Brutality on E1' stopped at the card slot ("keep which
    # card?"), and "on E1" was gone at the target prompt after it, with no word): a card slot too
    MODE_PROMPT = re.compile(r"slot_(?:mode|card_name)", re.I)

    def _note_mode_target(self, steps: list, out: str = "") -> str | None:
        """S315 (triage6 L25c, g023p2: 'cast Rites of Healing on M3' stopped at the spell's mode prompt, and "on M3" was
        gone at the target prompt after it): an act that ends at a cast's mode prompt keeps the unit its cast step
        named, for the target prompt after the mode (the seat's own answer, sent by _mode_target_steps). Returns the
        reply's line saying so, or None. S317 (triage7 A9): not when the act already sent that unit to the cast's
        target prompt (`out`, the act's reply: Chimer Improvement asks the target, then the mode); a kept unit carried
        past a card prompt (KeptTarget) says it is still kept."""
        cur = self.cur if isinstance(self.cur, dict) else {}
        mt = getattr(self, "_mode_target", None)
        if mt and mt.get("key") == self._dkey(cur):
            if mt.pop("carried", False):
                return (
                    f"(your 'on {mt['target']}' is still kept: this prompt is not the target prompt; answer it alone and "
                    f"{mt['target']} goes to the cast's target prompt after it)"
                )
            return None  # an act that sent nothing at that prompt keeps it
        self._mode_target = None
        if cur.get("status") != "decision" or not self.MODE_PROMPT.search(str(cur.get("type") or "")):
            return None
        for s in reversed(steps):
            m = CAST_STEP.match(s.strip()) if isinstance(s, str) else None
            ts = step_targets(step_target(m)) if m and m.group(1).lower() == "cast" else []
            if len(ts) == 1 and re.search(rf"-> \S*target\S*: target {re.escape(ts[0])}\b", str(out or ""), re.I):
                return None  # the target was already sent: the mode is the cast's last question
            if len(ts) == 1:
                self._mode_target = {"key": self._dkey(cur), "target": ts[0]}
                what = "card" if "card_name" in str(cur.get("type") or "") else "mode"
                return (
                    f"(the cast's {what} is asked first: your 'on {ts[0]}' is kept; send the {what} alone and {ts[0]} "
                    "goes to the target prompt after it, or name the target yourself as the next step)"
                )
        return None

    def _mode_target_steps(self, steps: list) -> list:
        """S315 (L25c): at the mode prompt kept by _note_mode_target, a one-step plan that picks a mode (not a decline
        or cancel) gets the kept unit as its next step; any other plan is sent as written."""
        mt = getattr(self, "_mode_target", None)
        cur = self.cur if isinstance(self.cur, dict) else {}
        if not mt or mt.get("key") != self._dkey(cur) or len(steps) != 1 or not isinstance(steps[0], str):
            return steps
        s = steps[0].strip().rstrip("!").strip().lower()
        o = next((x for x in cur.get("options") or [] if str(x.get("code")) == s), None)
        o = o or next((x for x in cur.get("options") or [] if str(x.get("label") or "").lower() == s), None)
        if o is None or self._is_no_row(o):
            return steps
        return [steps[0], KeptTarget(mt["target"])]

    def _end_step_card(self) -> None:
        """S269 (E): the explicit step's card outlives neither its act nor its walk: kept only for the prompt the act
        stopped at when that prompt is the step's own (the agent answers it next); any later prompt about the same
        card (an Everkeep trade during an enemy attack, the enemy casting that card) is the standing orders' again."""
        if getattr(self, "_step_dec", None) is not None:
            return  # an act that sent nothing keeps the stop it was given
        cur = self.cur
        if isinstance(cur, dict) and self._step_prompt(cur):
            self._step_dec = self._dkey(cur)
        else:
            self._step_card = None

    def _act(self, plan) -> str:
        """Run `plan` (a list of steps, or one step) on the current decision; see the module doc. With the game plan
        on (docs/dev/agent_game_plan.md): the act's plan forms ("plan amend <field>: <text>", "plan rule <n>: <rule>",
        "plan rule <n> off", "plan setup ...", "plan game ...", the no-op "plan keep") wherever they stand in it
        (S303, B1) are applied first, each with its reply line; then the game steps, in their order. S296 (the owner,
        2026-12-25: the plan never hinders a game action): a refused plan step never drops the act's game steps (they
        are sent, one line says the plan step was refused), and no plan line stops an act; only the table's planning
        step (no game action is open there) answers an act with its line (_plan_act_stop)."""
        if not isinstance(plan, list):
            plan = [plan]
        # S310 (triage5, g005p2 / g021p2: `lessons write ...` inside act after GAME OVER answered "No decision is
        # pending"): a `lessons ...` item is the lessons command wherever it stands, game over or not, as the plain
        # command (no game step starts with that word); the act's other steps run as before
        ls = [isinstance(s, str) and re.match(r"^\s*lessons\b", s, re.I) is not None for s in plan]
        if any(ls):
            said = [
                self.lessons_cmd(re.sub(r"^\s*lessons\b\s*", "", s, flags=re.I))
                for s, k in zip(plan, ls, strict=True)
                if k
            ]
            rest = [s for s, k in zip(plan, ls, strict=True) if not k]
            return "\n".join([*said, self._act(rest)] if rest else said)
        self._act_spent = 0
        book = self._book()
        gp = _game_plan_module()
        if book is None or gp is None or self.cur is None or self.cur.get("status") != "decision":
            return self._act_run(plan)
        pre, rest = gp.split_plan_steps(plan)
        done = [self._plan_apply_ok(str(s), in_act=True) for s in pre]
        lines = [r for _ok, r in done]
        if pre and not rest:
            return "\n".join(lines)
        if not all(ok for ok, _r in done):
            lines.append(gp.PLAN_STEP_REFUSED)
        stop = self._plan_act_stop()
        if stop:
            return "\n".join([*lines, stop])
        out = self._act_run(rest)
        return "\n".join([*lines, out]) if lines else out

    def _plan_act_stop(self) -> str | None:
        """The table's planning step (2026-12-23): no act answers it (the game starts once the setup plan is stored, or
        on `plan skip`); its line, nothing sent. None anywhere else: since S296 no plan line stops a game action (the
        first act's stop per plan kind and the round check's stop are gone; the start lines still invite a plan)."""
        gp = _game_plan_module()
        book = self._book()
        d = self.cur
        if prompt_key(d) == gp.STEP_TYPE and not getattr(self, "_plan_skip", False):
            self.trail("plan", {"event": "step_act_stop", **self._plan_where()}, "")
            return gp.SETUP_STEP_DONE_LINE if book.complete() else gp.SETUP_STEP_ACT_STOP
        v = self.view_now if isinstance(self.view_now, dict) else {}
        rnd = d.get("round") or v.get("round") or self.round_now
        if not self.plan_late and rnd == 1:
            # the start line per plan kind is said once; an act past it marks it said (no stop)
            if v.get("phase") == "setup" and "setup" in self.plan_parts:
                self.plan_stop_said = True
                book.stops_said.add("setup")
            elif str(d.get("type")) in gp.GAME_DECISIONS and "game" in self.plan_parts:
                book.stops_said.add("game")
        return None

    def _act_run(self, plan: list) -> str:
        """The act's steps on the current decision (_act did the game plan's part)."""
        if self.cur is None or self.cur.get("status") != "decision":
            pp = self.paused_plan
            if pp is not None and self.cur is not None and self.cur.get("status") == "waiting":
                # (live_g3, fault 1) never "the opponent decides": the seat's own answer is still being confirmed
                what = (
                    f"the game has not confirmed step {pp['no']} ({pp['step']!r}) of your last plan yet"
                    if self._answer_pending()
                    else f"step {pp['no']} ({pp['step']!r}) of your last plan went through and your next decision has "
                    "not come yet"
                )
                return (
                    f"Nothing was sent: {what} (TTS is slow or busy). Its remaining steps are kept "
                    f"({self._steps_text(pp['rest'])}): call wait_for_turn (CLI: wait); it carries them out at your "
                    "next decision, or says why not."
                )
            if self.cur is not None and self.cur.get("status") == "waiting":
                # round 18 (review15b R4): a decision IS pending, the opponent's; this plan waits for this seat's
                return (
                    "Nothing was sent: your last reply passed the turn and the opponent decides now. Call "
                    "wait_for_turn (CLI: wait), then send this plan."
                )
            return "No decision is pending: call wait_for_turn first (CLI: wait)."
        if not isinstance(plan, list):
            plan = [plan]
        t_act = time.monotonic()
        self.stats["acts"] += 1
        self._pick_card = None
        self._auto_activated = None
        self.end_all_round = None  # the agent plays on: a paused 'end all' is over (a new one sets it again)
        d = self.cur
        react = self._reaction_before(d)
        d_react = d  # the reaction prompt the plan's first step answers (its option labels)
        start_unit = d.get("unit") if d.get("type") == "action_choose_action" else None
        log, stop = [], None
        self.alarms = []
        # round 12b: the echo and the unit positions before the plan (a cancel's refund, a push, read after it)
        echo0, units0 = self.echo_now, {k: (u.get("x"), u.get("z")) for k, u in self.units_now.items()}
        # S320 (triage8 L-P16): card -> (price, its parts) of the cast rows this plan sent (the ECHO line's items)
        self._menu_price = {}
        view0 = self.view_no
        # round 13b: two seats, a plan answering a prompt during the ENEMY's activation (its own retaliation, a free
        # hit, an absorb, a swift): the opponent may then hold a window only a held swift opens (the attack window of
        # that retaliation, the quiet point after its activation) before this seat's turn comes back. A decision that
        # starts this seat's turn is never shown in that reply ("waiting", as when such a window opened): the next
        # wait_for_turn shows it either way
        oot = self.two_seat and self._out_of_turn(d)
        hide = False
        round0 = d.get("round")
        round_start = self.round_now  # fix round 4: a Refresh between this plan's start and its end (the ECHO line)
        prev_type: str | None = None  # the prompt type the last delivered step answered
        state_note = False  # a step was refused or not read at the unit's own menu: say what 'end' does
        base: dict = {}  # round 12c (review9b N9): unit -> what its first menu in this plan offered
        excl: list = []  # round 12e: (x, z, step) of deploy points an earlier placement of this plan excludes
        ap_known = None  # round 14: the active unit's AP at its last menu in this plan (an enemy swift may cut it)
        activated = False
        sent = False  # S181 item 5: a step of this plan was sent (a later stop says "this step was not sent")
        self.skills_used = {}
        pend_moves: list = []  # round 15: (log index, move_waiting, the seat's own next prompt, events index, step, no)
        # S260 fix round: (card, events index when sent, sent in this plan) of the plan's last cast step, or the cast
        # an earlier reply left open and unpaid (its "[spell] ... casts" line, read from index 0, says it paid)
        cast_mark = (self.cast_unpaid, 0, False) if self.cast_unpaid else None
        i = 0
        while i < len(plan):
            step = plan[i]
            if d.get("type") == "action_select_unit":
                self.skills_used = {}  # a new activation (faults7 review P5)
            if d.get("type") == "action_choose_action" and start_unit and d.get("unit") == start_unit:
                ap_known = d.get("ap")
            carried = False  # the step was carried out although the plan stops in its follow-up prompts
            if d.get("type") == "action_choose_action" and d.get("unit") not in base:
                base[d.get("unit")] = self._legal_now(d)
            nl = self._newly_legal(plan, i, d, base)
            if nl:
                stop = (
                    f"STOPPED before step {i + 1} ({plan[i]!r}): {d.get('unit')} has {_num(d.get('ap'))} AP and an "
                    f"earlier step made legal: {nl} (not offered when this plan began; 'end!' ends anyway)"
                )
                break
            am = re.match(r"^\s*activate\s+([me]\d+)\s*(!?)\s*$", step, re.I) if isinstance(step, str) else None
            if (
                am
                and str(d.get("unit")).upper() == am.group(1).upper()
                and (d.get("type") == "action_choose_action" or self._is_active_unit(d))
            ):
                # the unit was activated for the plan already (it was the only one left)
                start_unit = d.get("unit")
                # S181 item 2 (LIVE07: "already active" read like an error after an auto-activation)
                log.append(
                    f"step {i + 1} {step!r}: {am.group(1).upper()} is already active (nothing to send; the plan goes on)"
                )
                i += 1
                continue
            if am and d.get("type") == "action_select_unit":
                activated = am.group(1).upper()
            if am and not am.group(2) and d.get("type") == "action_select_unit":
                # round 13 (review10a T11, review10b U9): a later step the activation could not carry out, when that
                # is known before activating (an activation exhausts the unit at its start: no way back)
                pre = self._pre_activate(plan, i, am.group(1).upper(), stale=sent)
                if pre:
                    # S181 fix round T-C: after a sent step, "this step was not sent"
                    stop = self._unsent(
                        f"STOPPED before step {i + 1}: {pre}; nothing was sent: {am.group(1).upper()} not activated",
                        sent,
                    )
                    break
            # round 11b (review8 B5): an 'end' / 'end all' right after 'move toward husk_N', at a menu where one more
            # move would reach that husk's claim range (the bridge's husk_short), stops; 'end!' ends anyway
            hs = self._husk_short_stop(plan, i, d)
            if hs:
                stop = f"STOPPED before step {i + 1}: {hs} ('end!' ends it anyway)"
                break
            # round 11 (review8): 'end' directly followed by 'end all[!]' is one 'end all[!]' (the plain 'end' would
            # pass the turn and drop the 'end all'); the 'end' names this unit, so its legal attack does not stop it
            ea = self._end_then_end_all(plan, i)
            if ea and d.get("type") == "action_choose_action":
                # round 12b: the two steps reported apart (one run: the plain 'end' ends this unit even with a legal
                # attack, the 'end all' every other unit of the round)
                this = d.get("unit")
                sub: list = []
                mx = END_ALL.match(ea)
                exc = set(step_targets(mx.group(1))) if mx and mx.group(1) else set()
                d, stop = self._end_all(d, sub, force=ea.endswith("!"), end_this=True, except_=exc)
                sent = sent or bool(self._ended)
                others = [u for u in self._ended if u != this]
                log.append(
                    f"step {i + 1} {plan[i]!r}: {this}'s activation "
                    + ("ended" if this in self._ended else "did not end")
                )
                log += sub
                log.append(
                    f"step {i + 2} {ea!r}: "
                    + (
                        f"every other unit of yours left this round ended: {', '.join(others)}"
                        if others
                        else "no other unit of yours ended"
                    )
                )
                i += 2
                if stop or d.get("status") != "decision":
                    break
                continue
            # a move step followed by 'attack E2': ending engaged with E2 is the point of the move (no stop for it)
            nx = plan[i + 1] if i + 1 < len(plan) and isinstance(plan[i + 1], str) else ""
            j_ = i + 1
            while (
                re.match(r"^\s*cast\b", nx, re.I)
                and j_ + 1 < len(plan)
                and isinstance(plan[j_ + 1], str)
                and self._melee_intent(plan[j_ + 1])[0]
            ):
                # S320 (triage8 L-P7, 016p1 R3: 'move ...', 'cast ...', 'attack E3' stopped "ends engaged with E3: free
                # hit"): a cast (no AP, no move) between the move and its melee attack keeps that attack the intent
                j_ += 1
                nx = plan[j_]
            # faults7 #17 (Auric p1v_s8: ['5', 'skill Wild Strike on E5'] stopped "M4 ends engaged with E5"): a skill
            # step too, when it is the moving unit's own melee attack (review P3); the inserted second leg of a
            # 'move to reach E4' carries its melee target (review P2)
            self._melee_next, self._melee_cost = self._melee_intent(nx)
            if getattr(step, "reach_melee", None):
                self._melee_next, self._melee_cost = step.reach_melee, 0
            chain = self._chain_ok(plan, i, d, prev_type)
            self._want_target = None
            n_m = len(self.events)  # (round 5, L4) the step's own plan lines start here
            self._plan_sent = sent  # faults7 review P4: the last view's echo and hand may be stale after a sent step
            self._step_no = i + 1  # (2026-12-24) a plan rule's stop names the step
            self._plan_after = [x for x in plan[i + 1 :]]  # faults of runs 10-11 (item 14): the steps after this one
            self._plan_rest = self._plan_after  # S292 fix round (C4): read by the CLOSED IN stop only
            code, value, err = self._match(step, d, first=(i == 0 and d is self.cur) or chain)
            self._plan_after = []
            self._plan_rest = None
            self._melee_next, self._melee_cost = None, None
            if not err and d.get("type") == "deploy_place":
                err = self._excluded(step, d, code, value, excl)
            if err and i > 0:
                nn = self._not_needed(step, d)
                if nn:
                    # round 12b: an optional or auto-resolved prompt did not open; the next steps go on here
                    log.append(f"step {i + 1} {step!r} not needed: {nn} did not open")
                    i += 1
                    continue
                if str(d.get("type") or "") in SWIFT_WINDOWS and d is not self.cur:
                    # S313 (P10): the step belongs to a prompt after this swift window
                    err = f"{err}; a swift step opened first: answer it ('pass'), then send the rest"
            if (
                not err
                and i > 0
                and d is not self.cur
                and self._generic(step)
                and not self._own_label(step, d)
                and d.get("type") not in ACTION_TYPES
            ):
                # round 14 (review11d Q4: a pre-written 'decline' refused a Protection absorb on the carrier): a
                # generic answer never answers an unseen prompt where the seat's carrier, Seeker or a lethal hit is
                # at stake (the guard's facts); the step must name it
                why = self.orders._stake_facts(d, d.get("stakes") or {})
                if why:
                    lab = next((str(o.get("label")) for o in d.get("options") or []), "")
                    err = (
                        # round 16 (review13a E15(4): "a andravons_protection prompt")
                        f"{'an' if str(d.get('type'))[:1] in 'aeiou' else 'a'} {d.get('type')} prompt this plan has not "
                        f"seen opened, and {why}: answer it by name "
                        f"(e.g. '{lab}'), not with a generic step"
                    )
            if (
                err
                and err.startswith("no legal move: already there")
                and isinstance(step, str)
                and re.match(r"^\s*move\s+toward\b", step, re.I)
            ):
                # round 17 (review14a J12: a second 'move toward X' stopped "already there" and dropped the plan's
                # 'end'): the unit stands at the goal, so the step has nothing to do; the plan goes on
                log.append(f"step {i + 1} {step!r}: already there (nothing sent; the plan goes on)")
                i += 1
                if i >= len(plan):
                    break
                continue
            if err:
                stop = f"STOPPED at step {i + 1} ({step!r}): {self._unsent(err, sent)}"
                state_note = "keeps its AP" not in err
                break
            if code in ("__end_all__", "__end_all!__"):
                d, stop = self._end_all(d, log, force=code == "__end_all!__", except_=self._ea_except)
                sent = sent or bool(self._ended)
                i += 1
                if stop or d.get("status") != "decision":
                    break
                continue
            if code in ("__decline_end_all__", "__decline_end_all!__"):
                # round 13 (review10b U4): 'end all' at an optional prompt (Necrophage, raised by the activation an
                # 'end all' made): its decline, then the 'end all' goes on
                lab = next((str(o.get("label")) for o in d.get("options") or [] if o.get("code") == value), "decline")
                # round 14 (review11d Q6): the run remembers it: that prompt type is declined at every later unit of
                # this round's 'end all'
                self.end_all_declined.setdefault(d.get("round", self.round_now), set()).add(prompt_key(d))
                r = self._deliver(d, value, None)
                sent = True
                log.append(f"step {i + 1} {step!r}: {d.get('type')}: {lab}" + (" REFUSED" if r.get("refused") else ""))
                nxt = r.get("next") or {}
                nxt, wstop = self._through_window(d, value, None, nxt, True, log, start_unit=start_unit)
                while nxt.get("status") == "decision" and self._answers(nxt):
                    nxt = self._pull(self.act_wait_s)
                d = nxt
                i += 1
                if r.get("refused"):
                    stop = f"REFUSED at step {i} ({step!r}): {r.get('reason')}"
                    break
                if wstop:
                    stop = f"STOPPED in 'end all': {wstop}"
                    break
                if d.get("status") == "decision" and d.get("type") in ("action_choose_action", "action_select_unit"):
                    d, stop = self._end_all(d, log, force=code == "__decline_end_all!__", except_=self._ea_except)
                    sent = sent or bool(self._ended)
                if stop or d.get("status") != "decision":
                    break
                continue
            n_ev = len(self.events)
            sent0 = sent  # a step of this plan was sent before this one
            self._note_menu_price(d, code)
            try:
                r = self._deliver(d, code, value)
            except BadValue as e:
                self._drop_plan_lines(n_m, n_ev)
                stop = f"REFUSED at step {i + 1} ({step!r}): {self._unsent(f'{e}; nothing was sent', sent)}"
                break
            sent = True
            if not r.get("refused"):
                # (fix round, review rules #2) the echo a sent stage / cast / item spends, for the next step's form 1
                self._act_spent = getattr(self, "_act_spent", 0) + (getattr(self, "_rule_cost", 0) or 0)
                if self.plan_nudges:
                    # a step went: a stop made before it is no longer the one a resend overrides
                    pr = _plan_rules_module()
                    nd = pr.Nudges.from_dict(self.plan_nudges)
                    nd.sent()
                    self.plan_nudges = nd.to_dict()
            self._rule_cost = 0
            nx0 = r.get("next") or {}
            if (
                value is not None
                and str(d.get("type")).startswith("turn:placement")
                and not r.get("refused")
                and nx0.get("status") == "decision"
                and nx0.get("id") == d.get("id")
                and nx0.get("type") == d.get("type")
            ):
                # review9b N19: a free placement point the game did not take leaves the same prompt open
                r["refused"] = True
                r["reason"] = "the piece was not placed there (the same placement prompt is still open)"
            inv = [
                str(e) for e in self.events[n_ev:] if re.match(r"^Invalid (?:granted )?(?:move|shift|charge)", str(e))
            ]
            if (
                inv
                and not r.get("refused")
                and not r.get("move_waiting")
                and nx0.get("status") == "decision"
                and nx0.get("type") == "action_choose_action"
                and nx0.get("unit") == (d.get("unit") or start_unit)
                and (d.get("type") != "action_choose_action" or nx0.get("ap") == d.get("ap"))
            ):
                # round 15 (a scripted two-seat game looped 650 times on a charge pick the engine refused: "Invalid
                # charge: the landing leaves the traced line of sight ..."): the engine's own refusal line, the
                # unit back at its menu with its AP, is a refused step
                r["refused"], r["reason"] = True, inv[-1]
            said = self._said(r, value)
            if self._bare(step) and code is not None:
                # round 12b: a bare number names the prompt it answered (Deadly Bargain's menus both start at 1)
                said += f" (at {d.get('type')}: {self._asked(d)})"
            elif d.get("type") not in ACTION_TYPES:
                said += f" (at {d.get('type')})"  # round 14 (review11d Q4): every step line names its prompt
            prev_type = str(d.get("type"))
            if r.get("refused"):
                mv = r.get("moved_to") or r.get("refused_at")
                said = (
                    f"{mv.get('unit') or 'unit'} stayed at ({_num(mv.get('x'))},{_num(mv.get('z'))})"
                    if isinstance(mv, dict) and mv.get("x") is not None
                    else str(r.get("delivered") or "not sent")
                )
            else:
                said += self._free_move_note(d, code, value, r, nx0)
                so = next((x for x in d.get("options") or [] if code is not None and x.get("code") == code), {})
                if self.plan is not None:
                    self._note_focus(d, step, so)  # form 7: the enemies this activation attacked
                if d.get("type") == "action_choose_action" and so.get("kind") == "skill" and so.get("skill"):
                    # faults7 #41: the skill this unit used this activation (a later step naming it again is told so)
                    sk = str(so["skill"])
                    self.skills_used[(str(d.get("unit") or ""), sk.lower())] = (sk, d.get("ap"))
                elif so.get("kind") == "end":
                    self.skills_used = {}  # the activation ended (a refreshed unit's next one is another)
            log.append(f"step {i + 1} {step!r}: {said}" + (" REFUSED" if r.get("refused") else ""))
            if d.get("type") == "swift_reaction" and not r.get("refused"):
                nt = self._decline_note(d, code)
                if nt:
                    log.append(nt)
            mw = r.get("move_waiting")
            if isinstance(mw, dict) and not r.get("refused"):
                # round 15 (review12a A13(2), review12c C12): a move held on a prompt the engine raised first; the
                # line is settled after the plan from where the unit stands then (moved, or refused by the engine)
                own = (
                    nx0.get("type")
                    if nx0.get("status") == "decision"
                    and nx0.get("seat", self.seat) == self.seat
                    and nx0.get("type") not in ACTION_TYPES
                    else None
                )
                pend_moves.append((len(log) - 1, mw, own, n_ev, step, i + 1))
            if d.get("type") == "deploy_place" and code is not None and not r.get("refused"):
                o = next((x for x in d.get("options") or [] if x.get("code") == code), {})
                for c in o.get("excludes") or []:
                    e = next((x for x in d.get("options") or [] if x.get("code") == str(c)), None)
                    if e and e.get("x") is not None:
                        # faults7 #19: with the unit the excluded point is for (another unit's base there may fit)
                        excl.append((e["x"], e["z"], i + 1, self._place_card(e)))
            if self._extra_steps and not r.get("refused"):
                plan = list(plan[: i + 1]) + self._extra_steps + list(plan[i + 1 :])
            self._extra_steps = []
            nxt = r.get("next") or {}
            if r.get("refused"):
                self.stats["refusals"] += 1
                # (round 5, L4; live04 #19, #28) the step was not carried out: its plan line never reaches the events
                self._drop_plan_lines(n_m, n_ev)
                why = str(r.get("reason") or "the engine did not accept it")
                if r.get("not_confirmed") is not None:
                    # S181 fix round T-G D6 (LIVE07: 'end' read as refused because the line named 'end activation'):
                    # the agent's own step first, then the option it was sent as
                    lab = str(r["not_confirmed"])
                    why = why.replace(f"your answer ({lab})", f"your answer {step!r} (sent as {lab!r})", 1)
                # review9 S1 (#161): a generic refusal lifts the engine's own line from this step's events
                said_lines = [
                    str(e)
                    for e in self.events[n_ev:]
                    if not str(e).startswith(("[", "(", "WARNING", "PRIVATE", "landed:"))
                ]
                if said_lines and ("did not carry it out" in why or "did not accept" in why):
                    why += "; the engine said: " + "; ".join(said_lines[-2:])
                # S181 fix round (the grep of T-E): the mod's own "nothing was sent" in a refusal is this step's
                stop = f"REFUSED at step {i + 1} ({step!r}): {self._unsent(why, sent0)}"
                state_note = True
                d = nxt if nxt.get("status") == "decision" else d
                break
            if isinstance(step, str):
                mcs = CAST_STEP.match(step.strip())
                if mcs and mcs.group(1).lower() == "cast":
                    cast_mark = (mcs.group(2).strip().lower(), n_ev, True)
                elif cast_mark and "cancel" in step.lower():
                    cast_mark = None  # the open cast is cancelled: it never pays
            # round 9 (review6 c18): the LAST step's reaction window is waited for too, so what the enemy's reaction
            # did (a unit dying to Overwatch) is in this reply, not the next wait
            last = i + 1 >= len(plan)
            nxt, wstop = self._through_window(d, code, value, nxt, True, log, start_unit=start_unit)
            if wstop and last:
                log.append(f"  (after step {i + 1}: {wstop})")
                wstop = None
            if wstop:
                stop = f"STOPPED before step {i + 2}: {wstop}"
                d = nxt
                i += 1
                break
            pushed = None if last else self._pushed_on_move(d, code, value, n_ev)
            if pushed:
                # PR #35 board (seed 11): a free hit drawn by leaving an engagement pushed the mover (Knockback); the
                # engine ends the move at the push spot (phases.lua `was_force_moved`), so the next step's reach,
                # worked out for the planned landing, no longer holds: the plan stops there, as any enemy act
                stop = f"STOPPED before step {i + 2}: the enemy acted against you: " + "; ".join([*self.alarms, pushed])
                d = nxt if nxt.get("status") == "decision" else d
                i += 1
                break
            # a plan may start by choosing the unit to activate: its steps then play that unit's activation
            picked = d.get("type") != "action_choose_action"
            if nxt.get("type") == "action_choose_action" and picked:
                start_unit = nxt.get("unit")
                # round 11b: the menu right after 'activate X' must be X's (the engine may have moved on to another
                # unit): the plan's steps are never played by another unit
                if am and str(nxt.get("unit")).upper() != am.group(1).upper():
                    d = nxt
                    i += 1
                    if i < len(plan):
                        stop = (
                            f"STOPPED before step {i + 1}: {am.group(1).upper()}'s activation ended; {nxt.get('unit')} "
                            "is up now (a step is never played by another unit)"
                        )
                    else:
                        log.append(f"  ({am.group(1).upper()} was not activated: {nxt.get('unit')} is up now)")
                    break
            # the step's own follow-up prompts: its target, routine prompts
            point_used = False  # round 13 (review10c W3): a step's point answers one position prompt only
            used_t: list = []  # faults7 #7: the units this step's target prompts already took ("target M2 (...)")
            while nxt.get("status") == "decision" and not (
                nxt.get("type") == "action_choose_action" and nxt.get("unit") == start_unit
            ):
                if picked and start_unit is None and nxt.get("type") == "action_choose_action":
                    # round 11 (review8 B2): the unit's own menu after prompts a standing order or a routine
                    # answered (Relentless Surge's at activation) is the plan going on, however many came between;
                    # an 'activate <unit>' step naming another unit is still never played by this one
                    named = am.group(1).upper() if am else None
                    start_unit = nxt.get("unit") if named is None or str(nxt.get("unit")).upper() == named else named
                    break
                # round 13 (review10c W8): a step answers its own prompt once: the same prompt type again (Entrap the
                # Mind's second grant prompt) is shown, not answered with the step a second time
                again = str(nxt.get("type")) == str(d.get("type"))
                if nxt.get("type") == "runefold_pick" and self._pick_card:
                    want, self._pick_card = self._pick_card, None
                    po = next(
                        (
                            x
                            for x in nxt.get("options") or []
                            if str(x.get("card") or x.get("label")).lower().startswith(want)
                        ),
                        None,
                    )
                    if po is None:
                        stop = (
                            f"STOPPED at step {i + 1}'s pick ({step!r}): {want!r} is not among the cards this runefold "
                            "offers (the pick is open: "
                            + " | ".join(f"{x.get('code')}={x.get('label')}" for x in nxt.get("options") or [])
                            + ")"
                        )
                        carried = True
                        break
                    r2 = self._deliver(nxt, po["code"], None)
                    log.append(f"  -> runefold_pick: {po.get('label')}" + (" REFUSED" if r2.get("refused") else ""))
                    if r2.get("refused"):
                        stop = f"REFUSED at step {i + 1}'s pick: {r2.get('reason')}"
                        nxt = r2.get("next") or nxt
                        break
                    prev, nxt = nxt, r2.get("next") or {}
                    nxt, wstop = self._through_window(prev, po["code"], None, nxt, True, log, start_unit=start_unit)
                    if wstop:
                        stop = f"STOPPED before step {i + 2}: {wstop}"
                        carried = True
                        break
                    continue
                if TARGET_PROMPTS.search(str(nxt.get("type"))) and not again:
                    self._sub_stop = None
                    c2, v2 = self._subprompt(step, nxt, point_ok=not point_used, used=used_t)
                    sub_stop, self._sub_stop = self._sub_stop, None
                    if sub_stop:
                        stop = f"STOPPED at step {i + 1}'s {nxt.get('type')} ({step!r}): {sub_stop}"
                        carried = True
                        break
                    own_sp = (
                        self._own_splash(nxt, c2)
                        if c2 is not None and not (isinstance(step, str) and step.strip().endswith("!"))
                        else None
                    )
                    if own_sp:
                        stop = f"STOPPED at step {i + 1}'s {nxt.get('type')} ({step!r}): {own_sp}"
                        carried = True
                        break
                    if isinstance(v2, dict) and "destination" in v2:
                        point_used = True
                    want = None
                    if self._want_target and any(x.get("target") for x in nxt.get("options") or []):
                        # (a unit-target prompt; a cast's mode or card slot before it keeps the named unit waiting)
                        want, self._want_target = self._want_target, None
                    if want and c2 is None and v2 is None:
                        # round 16 (review13a E9: 'skill Battle Cry on M4' went out as the plain skill and "on M4" was
                        # dropped silently): the named unit is not among this prompt's targets
                        offered = [str(x.get("label")) for x in nxt.get("options") or [] if x.get("target")]
                        stop = (
                            f"REFUSED at step {i + 1}'s target ({step!r}): {want} is not among the targets this "
                            f"prompt offers: {' | '.join(offered) or 'none'} (the target prompt is open: answer one of "
                            "them"
                            + (
                                ", or cancel"
                                if any(str(x.get("label")).lower() == "cancel" for x in nxt.get("options") or [])
                                else ""
                            )
                            + ")"
                        )
                        carried = True
                        break
                    named = CAST_STEP.match(step.strip()) if isinstance(step, str) else None
                    if (
                        named
                        and step_target(named)
                        and c2 is None
                        and v2 is None
                        and i + 1 >= len(plan)
                        and self._cast_open(nxt)
                        and any(x.get("target") for x in nxt.get("options") or [])
                    ):
                        # I (Griza n5p_s1 L204: 'skill Spirit Master on M1 E9' -> "plan done", the prompt open)
                        stop = (
                            f"STOPPED at step {i + 1}'s target ({step!r}): {step_target(named)} does not answer it "
                            "(the target prompt is open: answer it, or cancel)"
                        )
                        ts_ = [t.upper() for t in step_targets(step_target(named))]
                        if ts_ and all(t in [u for u, _ in used_t] for t in ts_):
                            # faults7 #7 (Auric p2p_s8 #63: 'cast Rebounding Throw on M2' -> "M2 does not answer it"
                            # though M2 was taken as the thrower): the named unit answered the cast's first target
                            # prompt; this one asks the next target
                            lab_ = next((lb for u, lb in used_t if u == ts_[0]), ts_[0])
                            ex_ = next(
                                (str(x.get("target")) for x in nxt.get("options") or [] if x.get("target")), "E1"
                            )
                            ask_ = str(nxt.get("prompt") or "").strip()
                            stop = (
                                f"STOPPED at step {i + 1}'s target ({step!r}): {', '.join(ts_)} was taken at its first "
                                f"target prompt ({lab_}); the cast now asks its next target"
                                + (f" ({ask_})" if ask_ else "")
                                + f": answer it ('target {ex_}'), or cancel (one step "
                                f"'{step.strip().rstrip('!').strip()}, {ex_}' names both)"
                            )
                        carried = True
                        break
                    o2 = next((x for x in nxt.get("options") or [] if c2 is not None and x.get("code") == c2), None)
                    forced = isinstance(step, str) and step.strip().endswith("!")
                    if o2 and not forced and o2.get("useful") is False and o2.get("why_not"):
                        # round 12c: the step's target does nothing now (Duplicate with no copy of it in the deck)
                        stop = f"STOPPED at step {i + 1}'s target ({step!r}): {self._useless_text(o2)}"
                        carried = True  # the step itself was delivered: its target prompt is open
                        break
                    own = self._own_hit(o2) if o2 and not forced else None
                    if own:
                        # round 14 (review11c V4): an area cast that hits the seat's own relic carrier or Seeker
                        stop = (
                            f"STOPPED at step {i + 1}'s target ({step!r}): {o2.get('label')}: it hits your own {own} "
                            "(the target prompt is open: answer it, cancel, or end the step with '!' to cast it there)"
                        )
                        carried = True
                        break
                    s2 = (
                        self._stops(o2, self._unit_of(o2) or o2.get("target"), False, tail=" ")
                        if o2 and not forced and o2.get("stops")
                        else None
                    )
                    if s2:
                        # faults7 review P19: a target row's own stops (S259: Rebounding Throw's engaged thrower whose
                        # free hits can defeat it) hold for a step's named target as for a 'target M2' step
                        stop = (
                            f"STOPPED at step {i + 1}'s target ({step!r}): {o2.get('label')}: {s2.strip()} (the target "
                            "prompt is open: answer it, cancel, or end the step with '!' to send it as written)"
                        )
                        carried = True
                        break
                    if o2 and not forced and o2.get("ends_activation") and self._ends_due(o2, nxt):
                        stop = f"STOPPED at step {i + 1}'s target ({step!r}): {self._ends_text(o2)}"
                        carried = True
                        break
                    if c2 is not None or v2 is not None:
                        try:
                            r2 = self._deliver(nxt, c2, v2)
                        except BadValue as e:
                            stop = f"REFUSED at step {i + 1}'s target: {e}"
                            break
                        said2 = self._said(r2, v2) if isinstance(v2, dict) and "targets" in v2 else r2.get("delivered")
                        log.append(f"  -> {nxt.get('type')}: {said2}" + (" REFUSED" if r2.get("refused") else ""))
                        if not r2.get("refused"):
                            if o2 and o2.get("target"):
                                used_t.append((str(o2["target"]).upper(), str(o2.get("label") or o2["target"])))
                            for t_ in (v2.get("targets") or []) if isinstance(v2, dict) else []:
                                used_t.append((str(t_).upper(), str(t_)))
                        if r2.get("refused"):
                            self.stats["refusals"] += 1
                            stop = f"REFUSED at step {i + 1}'s target: {r2.get('reason')}"
                            nxt = r2.get("next") or nxt
                            break
                        prev, nxt = nxt, r2.get("next") or {}
                        nxt, wstop = self._through_window(prev, c2, v2, nxt, True, log, start_unit=start_unit)
                        if wstop and i + 1 >= len(plan):
                            log.append(f"  (after step {i + 1}: {wstop})")
                            wstop = None
                        if wstop:
                            stop = f"STOPPED before step {i + 2}: {wstop}"
                            carried = True
                            break
                        continue
                if self._answers(nxt):
                    n0, a0 = len(self.events), len(self.alarms)
                    nxt = self._pull(self.act_wait_s)
                    # round 13 (review10b U1): the seat's own activation, known by public facts (not only a menu
                    # seen in this plan: a plan may start at Ark's Vision)
                    if self.two_seat and self._next_is_mine(d, code, value, start_unit):
                        # an attack's die roll, then the opponent's damage window: the same as a step's own window;
                        # and an opponent that answered within the short pull is read the same way
                        if nxt.get("status") == "waiting" and nxt.get("who") == "opponent":
                            nxt, wstop = self._through_window(nxt, None, None, nxt, True, log, n0, a0, True)
                        else:
                            wstop = self._opp_verdict(n0, a0, log)
                        if wstop and i + 1 >= len(plan):
                            log.append(f"  (after step {i + 1}: {wstop})")
                            wstop = None
                        if wstop:
                            stop = f"STOPPED before step {i + 2}: {wstop}"
                            carried = True
                            break
                    continue
                break
            d = nxt
            if stop:
                i += 1 if carried else 0
                break
            i += 1
            if oot and self._turn_start(d, round0):
                hide = True
                break
            if d.get("status") != "decision" or i >= len(plan):
                break
            nxt_act = re.match(r"^\s*activate\s+([me]\d+)\s*$", plan[i], re.I) if isinstance(plan[i], str) else None
            if (
                d.get("type") == "action_choose_action"
                and start_unit
                and d.get("unit") != start_unit
                and not (nxt_act and nxt_act.group(1).upper() == str(d.get("unit")).upper())
            ):
                stop = (
                    f"STOPPED before step {i + 1}: {start_unit}'s activation ended; {d.get('unit')} is up now (a "
                    "step is never played by another unit)"
                )
                break
            if self.alarms and not (d.get("type") == "action_choose_action" and d.get("unit") == start_unit):
                stop = f"STOPPED before step {i + 1}: the enemy acted against you: {'; '.join(self.alarms)}"
                break
            if nxt_act and d.get("type") == "action_choose_action":
                continue  # the next step is this unit's activation, already made
            if nxt_act and str(d.get("unit") or "").upper() == nxt_act.group(1).upper() and self._is_active_unit(d):
                # S320 (triage8 L-P4, 016p1 l70: ['end', 'activate M2', 'decline', ...] stopped at the Relentless
                # Surge prompt of the M2 the unit choice activated): the loop's top says it is already active
                continue
            ty_ = str(d.get("type") or "")
            if isinstance(plan[i], KeptTarget) and not ("target" in ty_ and "slot" not in ty_):
                # S317 (triage7 A9, g008p2 l60: Consume Carcass asks mode, then card, then target; the kept 'M3' was
                # sent to the card prompt and lost): the kept unit waits for the cast's target prompt
                # (any prompt outside the cast's slots: the cast asked no target; the kept unit is dropped unsent)
                self._mode_target = (
                    {"key": self._dkey(d), "target": str(plan[i]), "carried": True} if "slot" in ty_ else None
                )
                i = len(plan)
                break
            if not (d.get("type") == "action_choose_action" and d.get("unit") == start_unit):
                # a new prompt: go on only when the next step answers it by name
                w_ = plan[i].strip().lower() if isinstance(plan[i], str) else ""
                items_ = [
                    o
                    for o in d.get("options") or []
                    if o.get("kind") not in ("swap", "done")
                    and not self._is_no_row(o)
                    and not re.match(r"^\s*(?:done|swap attachments)\b", str(o.get("label") or ""), re.I)
                ]
                if (
                    d.get("type") == "deploy_equip_select"
                    and prev_type == "deploy_place"
                    and w_ in ("done", "end")
                    # S317 (triage7 A11, g019p1 l93: the step offered only "swap attachments" and "done"): no item
                    # stays in hand by a 'done' there
                    and items_
                ):
                    # S292 (F22, 020_p1: ['1', 'done'] placed the last staged unit, which raised the item step, and the
                    # 'done' written ahead answered it: Ring of Vitality stayed in hand): a 'done' never answers an item
                    # step the plan has not seen ('done!' does)
                    stop = (
                        f"STOPPED before step {i + 1} ({plan[i]!r}): the deploy step before it opened the item step "
                        "(deploy_equip_select), which your plan had not seen; 'done' there ends your deploy with no "
                        "item: answer it (an item, or 'done!')"
                    )
                    break
                self._plan_rest = list(plan[i + 1 :])  # S292 fix round (C4): the steps after this one
                # fix round (review rules #2): a look-ahead, not the send (the step is matched again, gated, at the
                # loop's top): its matching side effects are dropped
                c3, v3, e3 = self._match(plan[i], d, first=self._chain_ok(plan, i, d, prev_type), gate=False)
                self._extra_steps, self._want_target = [], None
                self._plan_rest = None
                takes_value = d.get("type") == "deploy_place" or TARGET_PROMPTS.search(str(d.get("type")))
                if e3 or (c3 is None and not (v3 is not None and takes_value)):
                    nn = self._not_needed(plan[i], d) if e3 else None
                    if nn:
                        # round 12b: this step's optional prompt did not open: the plan goes on when nothing is left
                        # or the step after it answers this prompt by name
                        c4, v4, e4 = (
                            (None, None, "") if i + 1 >= len(plan) else self._match(plan[i + 1], d, False, gate=False)
                        )
                        self._extra_steps, self._want_target = [], None
                        if i + 1 >= len(plan) or not (e4 or (c4 is None and not (v4 is not None and takes_value))):
                            log.append(f"step {i + 1} {plan[i]!r} not needed: {nn} did not open")
                            i += 1
                            if i >= len(plan):
                                break
                            continue
                    # review9b N20(6): the matcher's reason for not answering it with the next step
                    if e3 and str(e3).startswith(self.NEAR_FAILED):
                        # round 17 (L10): the step names this prompt; the point is what is missing
                        stop = (
                            f"STOPPED before step {i + 1} ({plan[i]!r}, at {d.get('type')}): {self._unsent(e3, sent)}"
                        )
                        break
                    stop = f"STOPPED before step {i + 1}: a new prompt needs a choice ({d.get('type')})" + (
                        f"; step {i + 1} {plan[i]!r} does not answer it: {self._unsent(e3, sent)}" if e3 else ""
                    )
                    break
        if hide:
            d = {"status": "waiting", "who": "opponent"}
        self.cur = d
        self._turn_passed = (
            d.get("status") == "waiting"
            and not hide
            and any(
                isinstance(x, str) and (self._is_end(x.rstrip("!")) or x.strip().lower().startswith("end all"))
                for x in plan[: max(i, 1)]
            )
        )
        self._woke(d)
        if d.get("status") == "over":
            self.over = self._seat_result(d)
        # every step not carried out, and why, every time a plan is cut short
        left = plan[i:] if i < len(plan) else []
        # (live_g3, fault 1) the last step sent is not confirmed yet (a slow TTS: the bot's thinking froze it 78 s):
        # nothing says the opponent decides; the plan pauses and its remaining steps are kept for the next wait
        # (live_g3 #11: the step was confirmed 1 s before the act's wait was released and the next decision came 40 s
        # later; a single seat's act that gets no decision after a step that keeps the turn is the same slow game)
        idle = bool(left) and not stop and not hide and i > 0 and d.get("status") == "waiting"
        unconfirmed = idle and self._answer_pending()
        no_next = idle and not unconfirmed and not self.two_seat and not self._is_end(plan[i - 1])
        if unconfirmed or no_next:
            slow = (
                f"the game has not confirmed step {i} ({plan[i - 1]!r}) yet (TTS is slow or busy, e.g. the bot is "
                "thinking); nothing is lost"
                if unconfirmed
                else f"step {i} ({plan[i - 1]!r}) went through, and the game has not shown your next decision yet "
                "(TTS is slow or busy, or the enemy is reacting)"
            )
            if self._is_end(plan[i - 1]):
                stop = (
                    f"STOPPED before step {i + 1}: {slow}; steps after an 'end' are dropped (the turn passes there): "
                    "send them after wait_for_turn shows your next decision"
                )
            else:
                self.paused_plan = {
                    "rest": list(left),
                    "no": i,
                    "step": plan[i - 1],
                    "key": self._dno_ans[0] if self._dno_ans else None,
                    "round": self._ans_round,
                    "unit": start_unit or (activated or None),
                    "epoch": self.link_epoch,
                    "alarms": len(self.alarms),
                }
                stop = (
                    f"PAUSED before step {i + 1}: {slow}. The rest of this plan is kept: your next wait_for_turn "
                    "(CLI: wait) carries it out at your next decision (a step that does not answer that decision is "
                    "not sent, and the reply says so)"
                )
        if left and not stop:
            # round 14 (review11d Q16(3)): the same words whatever the opponent now decides (its activation, or a
            # window only a held card opens): never "the turn passed", which an out-of-turn answer made untrue
            why = "the game is over" if d.get("status") == "over" else "the decision is the opponent's now"
            if d.get("status") != "over" and i > 0 and self._is_end(plan[i - 1]):
                # round 11 (review8): a plan plays one activation; an 'end' passes the turn there. Round 16 (six plans
                # in v27-v30 sent 'end, activate M4, ...'): the long text once a game, then one clause
                if self.end_drop_said:
                    why += "; steps after an 'end' are dropped (the turn passed): send them after your next wait"
                else:
                    self.end_drop_said = True
                    why += (
                        f"; steps after an 'end' are dropped (the turn passes at {plan[i - 1]!r}): send them in your "
                        "next act, after wait_for_turn shows your next unit choice ('end all' in place of 'end' ends "
                        "every remaining unit this round)"
                    )
            stop = f"STOPPED before step {i + 1}: {why}"
        if (
            stop
            and "the enemy reacted" in stop
            and d.get("type") == "action_choose_action"
            and d.get("unit") in (start_unit, activated)
            and isinstance(d.get("ap"), int | float)
        ):
            # round 14 (review11d Q13, v22 p1): what the enemy's public swift did to this plan: the unit's AP
            was = ap_known if ap_known is not None else (2 if activated else None)
            if was is not None and d["ap"] < was:
                stop += f"; {d.get('unit')} AP {_num(was)} -> {_num(d['ap'])}" + (
                    "" if ap_known is not None else " (an activation gives 2)"
                )
        if left:
            kept = self.paused_plan is not None and self.paused_plan.get("rest") == list(left)
            stop += f"\nNOT CARRIED OUT{' YET' if kept else ''} ({len(left)}): " + self._steps_text(left)
        # round 11b (review8 B5): a prompt raised inside an attack (mid_attack): the attack is declared, not done
        done = "attack declared; it resolves after this answer" if d.get("mid_attack") else "plan done"
        if done == "plan done" and d.get("status") == "decision" and not hide and self.two_seat:
            # round 18 (review15b R11, review15c: 14 and 26 two-seat waits a game for a decision this reply already
            # showed; a single seat never waited so, and pays nothing)
            done = f"plan done; DECISION #{self._shown_no(d)} below is yours now: act on it (no wait needed)"
        if (
            stop
            and state_note
            and d.get("status") == "decision"
            and d.get("type") == "action_choose_action"
            and d.get("unit_mine", True)
            and not self._end_refused(d)  # round 12c: a Frenzied menu's end is refused: no "'end' ends it" note
        ):
            # round 12b (review9: 'end' after a refused step spent the unit): the unit's state and what 'end' does;
            # the rules give no way back (an activated unit is exhausted at the start of its activation)
            stop += (
                f"\n{d.get('unit')} is still active with {_num(d.get('ap'))} AP; 'end' ends its activation with that AP "
                "unused (it stays exhausted this round: no way back to the unit choice)"
            )
        nu = str(d.get("unit") or "")
        if (
            not stop
            and d.get("status") == "decision"
            and d.get("type") == "action_choose_action"
            and d.get("unit_mine", True)
            and nu
            and nu != str(start_unit)
            and not any(isinstance(x, str) and re.match(rf"^\s*activate\s+{re.escape(nu)}\b", x, re.I) for x in plan)
            and self._auto_activated != nu  # round 16: the auto-answer's own line says it (E5)
        ):
            # round 14 (review11a (a), the v22 p1 "left at the menu" reading): the menu below is another unit's,
            # activated for you (the unit choice had one answer)
            log.append(
                f"  ({nu}'s activation has started: the unit choice had one answer, so it was activated for you; its "
                "menu is below)"
            )
        evs = list(self.events)
        waiting = d.get("status") not in ("decision", "over")
        rendered = self._changes() if waiting else self._render(d, False)
        for k, mw, own, n_ev0, st0, no in pend_moves:
            log[k] = f"step {no} {st0!r}: " + self._move_settled(mw, own, evs[n_ev0:])
        # S260 (fault 2: "E5 hp 13 -> 13 (unchanged)" after a retaliation that hit for 5, read while the opponent's
        # pre-damage prompt held the damage): with the opponent deciding, the unit's hp now is not the outcome
        # S260 fix round: "not settled" only when the answer's own events show a hit on the stake unit that has not
        # landed yet; a decline, a pass or a miss is "unchanged so far"
        held = bool(react) and waiting and not self._declines(d_react, plan) and self._stake_hit(react, evs)
        after = self._reaction_after(
            react, d, opp_first=waiting, held=held, evs=evs, declined=self._declines(d_react, plan)
        )
        done_steps = plan[:i] if i < len(plan) else plan
        unpaid, new_cast = self._unpaid_cast(cast_mark, evs, d.get("seat"))
        outcome = (
            self._plan_outcome(
                done_steps, echo0, units0, start_unit, d, unpaid=unpaid, new_cast=new_cast, round0=round_start, evs=evs
            )
            if self.view_no > view0
            else ""
        )
        if waiting:
            # efficiency pass (trails v41-v44: 30 to 84 'act' replies a seat said "the turn passed" or "waiting", each
            # followed by a wait call): a two-seat act waits on for this seat's next decision in the same call (the
            # CLI's HTTP call allows 120 s); the plan's own lines come first, then the decision as a wait shows it
            folded = None
            budget = min(self.max_wait, self.act_fold_s, min(self.call_s, ACT_CALL_S) - (time.monotonic() - t_act))
            if self.two_seat and budget >= 1.0:
                # S292 (D2 / D15): the events the wait renders are kept for the AFTER line read again after it
                self._ev_tap = []
                try:
                    folded = self._wait_for_turn(budget, fold=True)
                finally:
                    waited_evs, self._ev_tap = list(self._ev_tap or []), None
            if folded is None:
                rendered += self._decision_text(d)
            else:
                cur = self.cur or {}
                if cur.get("status") in ("decision", "over"):
                    rendered = self._before_wait_stats(rendered, folded) + FOLD_LINE + "\n" + folded
                    stop = folded_words(stop) if stop else stop
                    log = [folded_words(x) for x in log]
                    if not stop and cur.get("status") == "decision":
                        done = (
                            f"plan done; DECISION #{self._shown_no(cur)} below is yours now: act on it (no wait needed)"
                        )
                    d = cur
                    if react:
                        # S260 (fault 2): the fold read the board again at this seat's next decision: the hp now.
                        # S292 (D2 / D15, 087_p2: "M7 hp 2 -> defeated" for a Persist that left it on 1 before the next
                        # attack; 007_p2: a declined absorb read "the absorber took the whole hit"): the answer's own
                        # events and those the wait saw, and the decline, as in the line before the wait
                        after = self._reaction_after(
                            react, cur, settled=True, evs=evs + waited_evs, declined=self._declines(d_react, plan)
                        )
                else:
                    # an 'end all' went on meanwhile and is waiting again: its lines, and the wait's own STATUS
                    rendered += "WAITED (this act waited through the opponent's play):\n" + folded
        text = "\n".join(log + ([stop] if stop else [done]))
        if stop and stop.startswith(("STOPPED", "REFUSED")):
            # round 15 (review12a A10: a pilot's `| tail` hid the stop on the reply's second line); efficiency pass
            # (trails: 'PLAN NOT FINISHED' then a wait call that read "unchanged"): the decision below is named
            rendered = self._before_notes(
                rendered,
                "\nPLAN NOT FINISHED: the reason is at the top of this reply"
                + (
                    f"; DECISION #{self._shown_no(d)} above is yours now (no wait needed)"
                    if d.get("status") == "decision"
                    else ""
                ),
            )
        text += ("\n" + after if after else "") + outcome + "\n" + rendered
        self.sizes["act"].append(tokens(text))
        return text

    @staticmethod
    def _before_wait_stats(rendered: str, folded: str) -> str:
        """S292 (D20, 000_p1 entry 116: one unit's STATS printed twice, read as a duplicate): a STATS line before the
        wait of a unit the waited part prints again is marked "(before the wait)"."""
        again = set(re.findall(r"(?m)^STATS ([ME]\d+)\b", folded or ""))
        if not again:
            return rendered
        return re.sub(
            r"(?m)^(STATS ([ME]\d+)\b.*)$",
            lambda m: m.group(1) + (" (before the wait)" if m.group(2) in again else ""),
            rendered,
        )

    # round 13 (review10a T10, review10b U10, review10c W14): a cast's or a skill's own prompts still open (its
    # echo is paid when it resolves)
    CAST_OPEN = re.compile(
        r"^action_select_(?:spell|skill)_|^(?:soul_sacrifice|catalyst|optional_discard|liastrum_transmuter)$"
    )
    prompt_key = staticmethod(prompt_key)

    @classmethod
    def _cast_open(cls, d: dict | None) -> bool:
        """A decision that is a cast's or a skill's own prompt still open (by its key: a Demand Spell prompt, the
        enemy attack's answer, is not the seat's cast even though it rides `optional_discard`)."""
        return bool(d and d.get("status") == "decision" and cls.CAST_OPEN.search(prompt_key(d)))

    # S260 fix round: a cast line with its seat word ("[spell] Red casts X", "[swift] Blue (you) casts X")
    OWN_CAST = re.compile(r"^\[(?:swift|spell)\] (\S+)(?: \((you|enemy)\))? casts ")
    # fix round 6: a reaction to a spell has only the engine's own line (spells_swift.lua _play_reactive_swift: "Blue
    # plays Neutralizing Ward in response to Dilemma of Fate.", " (<Disruptor's price note>)" before the stop);
    # AB.swift_cast_line then adds no "[swift] ... casts" line
    REACTION = re.compile(r"^(\S+)(?: \((you|enemy)\))? plays (.+?) in response to .+?(?: \(price (\d+)\b[^)]*\))?\.$")

    def _cast_lines(self, evs: list) -> list:
        """Every cast the events tell, in order: (index, seat word, "you" / "enemy" / None, card, price on the line or
        None): the "[spell] / [swift] <seat> casts <card>" lines and the reactions' "<seat> plays <card> in response to
        <spell>." lines. A "[swift]" line of the same seat and card within four lines after a reaction's line is that
        reaction's (AB.swift_cast_line looks back four log lines for it): one cast."""
        out: list = []
        reacted: list = []  # (index, word, tag, card) of the reaction lines not yet matched
        for i, e in enumerate(evs or []):
            line = WALK_MARK.sub("", str(e))
            w, m = self.OWN_CAST.match(line), CAST_DONE.match(line)
            if w and m:
                card = m.group(1).strip()
                same = next(
                    (r for r in reacted if i - r[0] <= 4 and r[1:3] == w.groups() and r[3].lower() == card.lower()),
                    None,
                )
                if same is not None:
                    reacted.remove(same)
                    continue
                out.append((i, w.group(1), w.group(2), card, None))
                continue
            r = self.REACTION.match(line)
            if r:
                card = r.group(3).strip()
                reacted.append((i, r.group(1), r.group(2), card))
                out.append((i, r.group(1), r.group(2), card, int(r.group(4)) if r.group(4) else None))
        return out

    def _unpaid_cast(self, cast_mark: tuple | None, evs: list, seat: str | None = None) -> tuple[str | None, bool]:
        """S260 fix round: (the card of the plan's last cast if no "[spell]/[swift] <this seat> casts <card>" line
        followed its step: it has not paid yet; whether that cast step was sent in this plan). Only this seat's own
        line counts: the other seat may cast the same card (a swift in response). Fix round 6: a reaction's own line
        ("<seat> plays <card> in response to <spell>.", _cast_lines) is its cast line."""
        if not cast_mark:
            return None, False
        card, k, new = cast_mark
        mine = SEAT_WORDS.get(seat or self.seat or "", (None,))[0]
        for _i, word, tag, c, _price in self._cast_lines(evs[k:]):
            c = c.lower()
            own = tag == "you" or (tag is None and (mine is None or word == mine))
            if own and (c == card or c.startswith(card + " ") or card.startswith(c + " ")):
                return None, new
        return card, new

    # fix round 5 (review s4 F7): a cast that spends no echo, as the events say it: a reveal by a card whose text plays
    # the revealed spell "without spending echo" ("[Echo of Sarstan] player1 reveals Somber Surrender."), or a line
    # "... plays <card> without spending echo" (Expropriate); the price Disruptor raised, on the cast's own line
    # ("Red casts X on ... (price 4: 2 + ...)."; spells.lua Spells.disruptor_note)
    REVEAL_FREE = re.compile(r"^\[([^\]]+)\] (\S+) reveals (.+?)\.?$")
    PLAYS_FREE = re.compile(r"^\[[^\]]+\] (\S+) plays (.+?) without spending echo\.?$")
    PRICE = re.compile(r"^(\S+) casts (.+?)(?: on .*?)? \(.*?\bprice (\d+)\b[^)]*\)\.?$")
    # S319: the engine's cut note (Spells.discount_note): "price P: N - 1 Arcane terrain [- 1 Spell Focus]" or
    # "price P, including - 1 ..."
    PRICE_CUT = re.compile(r"\((price \d+(?::|, including) [^()]*?- \d+ [^()]*)\)\.?$")

    def _note_menu_price(self, d: dict, code) -> None:
        """S320 (triage8 L-P16, 008p1 l160 / 011p2: "+1 not itemised (a refund, a cut price)" for an Arcane terrain
        cut): the price a cast row showed (the row's `price` and `price_why`, "1 - 1 Arcane (Starcast Halls under M7)")
        is kept for this plan's ECHO line, as the engine's own cut note comes only after a Spell Immunity prompt."""
        o = next((x for x in d.get("options") or [] if code is not None and str(x.get("code")) == str(code)), None)
        if not o or o.get("kind") not in CAST_KINDS or not o.get("card"):
            return
        pr = o.get("price")
        if isinstance(pr, int | float) and not isinstance(pr, bool) and o.get("price_why"):
            if not isinstance(getattr(self, "_menu_price", None), dict):
                self._menu_price = {}
            self._menu_price[str(o["card"]).strip().lower()] = (pr, str(o["price_why"]))

    def _cast_costs(self, evs: list | None) -> tuple[list, list]:
        """This seat's casts in `evs` and what each paid by the events (fix round 5, review s4 F7: none for a cost paid
        with health or a free cast, the raised price on its line, else the printed cost; None where not known), as
        (costs, labels). S292: shared by _echo_across_refresh and the plain ECHO line's items (D4)."""
        mine = SEAT_WORDS.get(self.seat or "", (None, None))
        words = {w for w in mine if w}
        cards = []
        free: set = set()
        price: dict = {}
        cut: dict = {}
        # fix round 6: a reaction's own line ("Blue plays X in response to Y.", _cast_lines) is a cast too, with its
        # price on it when Disruptor raised it
        casts = self._cast_lines(evs or [])
        at = {i for i, *_ in casts}
        for i, word, tag, card, p in casts:
            if tag == "you" or (tag is None and word in words):
                cards.append((card, p))
                mc = self.PRICE_CUT.search(WALK_MARK.sub("", str((evs or [])[i]))) if p is not None else None
                if mc:
                    cut[card.strip().lower()] = mc.group(1)
        for i, e in enumerate(evs or []):
            if i in at:
                continue
            line = WALK_MARK.sub("", str(e))
            r = self.REVEAL_FREE.match(line)
            if r and r.group(2) in words and "without spending echo" in card_text_of(r.group(1)):
                free.add(r.group(3).strip().lower())
            r = self.PLAYS_FREE.match(line)
            if r and r.group(1) in words:
                free.add(r.group(2).strip().lower())
            r = self.PRICE.match(line)
            if r and r.group(1) in words:
                price[r.group(2).strip().lower()] = int(r.group(3))
                # S319 (triage7 M29): a price CUT (Arcane terrain, Spell Focus; Spells.discount_note "price 0: 1 - 1
                # Arcane terrain") is named as the engine words it; a Disruptor rise keeps "(price N)"
                mc = self.PRICE_CUT.search(line)
                if mc:
                    cut[r.group(2).strip().lower()] = mc.group(1)
        if not cards:
            return [], []
        health = {
            mm.group(1).strip().lower()
            for e in evs or []
            if (mm := re.search(r"instead of \d+ echo for (.+?)\.?$", str(e)))
        }
        costs = []
        names = []
        for c, own_price in cards:
            lc = c.lower()
            if own_price is not None and lc not in health and lc not in free:
                costs.append(own_price)
                names.append(f"{c} ({cut[lc]})" if lc in cut else f"{c} (price {own_price})")
            elif lc in health:
                costs.append(0)
                names.append(f"{c} (paid with health)")
            elif lc in free:
                costs.append(0)
                names.append(f"{c} (free)")
            elif lc in price:
                costs.append(price[lc])
                names.append(f"{c} ({cut[lc]})" if lc in cut else f"{c} (price {price[lc]})")
            elif lc in (getattr(self, "_menu_price", None) or {}):
                # S320 (triage8 L-P16): no price in the events yet; the cast row's own price and its parts
                mp, why = self._menu_price[lc]
                costs.append(mp)
                names.append(f"{c} (price {_num(mp)}: {why})")
            else:
                costs.append(card_cost(c))
                names.append(c)
        return costs, names

    # S292 fix round (X4: Echoing, Cursed Resolve and Hammerhaft's Heritage print "gains N Echo"): any case of "echo"
    ECHO_GAIN = re.compile(r"\b(Red|Blue|player[12])(?: \((?:you|enemy)\))? gains (\d+) [Ee]cho\b")

    def _echo_gains(self, evs: list | None) -> list:
        """This seat's "<seat> gains N echo" lines in `evs` as (index, N, source): Essence Binder, Echoing, Resonant
        Guard, and Pray (S318: effects/skills.lua pray_aoe, "Pray: <card> -- Red gains N echo (...)")."""
        words = {w for w in SEAT_WORDS.get(self.seat or "", (None, None)) if w}
        out = []
        for i, e in enumerate(evs or []):
            line = WALK_MARK.sub("", str(e))
            mg = self.ECHO_GAIN.search(line)
            if mg and mg.group(1) in words:
                src = re.sub(r"\s*\([^()]*\)", "", line.split(":", 1)[0]).strip() if ":" in line else "a gain"
                out.append((i, int(mg.group(2)), src))
        return out

    def _echo_items(self, echo0, e1, evs: list | None, refresh: tuple | None = None) -> str | None:
        """S292 (D4, 019_p2 / 000_p2: "ECHO 11 -> 11 (net 0 ...)" with nothing itemised): the ECHO line's parts the events
        tell: each cast of this seat with what it paid (_cast_costs), each "<seat> gains N echo" line of this seat with
        its source (Essence Binder, Echoing), and the rest the events do not itemise (Pray, a refund, a cut price), as
        "-2 Rebounding Throw, +2 not itemised by the events". Only for a net 0 after a cast or a named gain line (a plain spend
        keeps "spent N"); None when a cast's cost is not known or nothing is told.
        S319 (triage7 M29): a cast the engine's cut note names reads "<card> (price 0: 1 - 1 Arcane terrain)" (no "-0");
        Pray's own line is a named gain; `refresh` = (round before, round now) when the plan crossed a round: the rest
        is that Refresh's echo, said so, never "not itemised"."""
        if not (_number(echo0) and _number(e1)):
            return None
        costs, names = self._cast_costs(evs)
        if any(x is None for x in costs):
            return None
        parts = [f"-{_num(c)} {n}" if c else n for c, n in zip(costs, names, strict=True)]
        gained = 0
        for _i, n, src in self._echo_gains(evs):
            parts.append(f"+{n} {src}")
            gained += n
        if not parts:
            return None
        rest = (e1 - echo0) - (gained - sum(costs))
        if not gained and e1 != echo0:
            return None  # a plain spend or gain: "spent N" / "gained N" as before; only a named gain or a net 0 is itemised
        if rest and refresh and rest > 0:
            parts.append(f"+{_num(rest)} the R{refresh[1]} Refresh (R{refresh[0]} ended in this plan)")
        elif rest:
            parts.append(f"{'+' if rest > 0 else ''}{_num(rest)} not itemised by the events (a refund, a cut price)")
        return ", ".join(parts)

    def _echo_across_refresh(self, echo0, e1, round0: int, evs: list | None) -> str | None:
        """Fix round 4 (h3a_s8 L87: "ECHO 4 -> 12 (gained 8)" after a Pact of Demise cast that ended the round: the
        R5 Refresh's echo was folded into the cast's line): the plan's own casts apart from the change after them,
        which the round change (its Refresh) is in. Fix round 5 (review s4 D1): this seat's cast lines as the game
        sends them ("[spell] Red casts Pact of Demise (channel) on ..."; "(you)" is added only when a reply is
        rendered); review s4 F7: each cast's cost is what the events say it paid: none for a cost paid with health
        ("[Soul Sacrifice] ... instead of N echo for <card>") or a free cast (REVEAL_FREE / PLAYS_FREE), the price on its
        line when Disruptor raised it, else the printed cost (a reduction the events do not show is not counted).
        None when a cost is not known or the figures cannot be (the echo before less the casts below 0)."""
        cc = self._cast_costs(evs)
        if not cc or not cc[0]:
            return None
        costs, names = cc
        if any(x is None for x in costs) or not (_number(echo0) and _number(e1)):
            return None
        paid = sum(costs)
        # S319 (triage7 M29: Pray's echo was lumped with the Refresh's): this seat's named gains (Pray, Essence Binder,
        # ...) by the events' order: one before the last cast line is part of the first figure, one after it is named
        # in the second, and only the rest is the Refresh's
        last = max((i for i, *_ in self._cast_lines(evs or [])), default=-1)
        gains = self._echo_gains(evs)
        before = [(n, s) for i, n, s in gains if i < last]
        after = [(n, s) for i, n, s in gains if i > last]
        mid = echo0 - paid + sum(n for n, _s in before)
        if mid < 0:
            return None
        rest = e1 - mid
        first = ", ".join(names) + ("; " + ", ".join(f"+{n} {s}" for n, s in before) + " before it" if before else "")
        tail = f"R{round0} ended and the R{self.round_now} Refresh came in this plan"
        if after:
            tail = ", ".join(f"+{n} {s}" for n, s in after) + f", +{_num(rest - sum(n for n, _s in after))} as " + tail
        return (
            f"ECHO {_num(echo0)} -> {_num(mid)} (spent {_num(paid)}: {first}), then {_num(mid)} -> "
            f"{_num(e1)} ({'+' if rest >= 0 else ''}{_num(rest)} after the cast: {tail})"
        )

    def _paid_before_line(
        self, plan: list, words: list, unpaid: str | None, echo0, e1, d: dict | None, evs: list | None
    ) -> str | None:
        """D: the open cast's card as the plan names it when it paid before its cast line (rulebook 7.3: "Declare spell
        and spend echo"). Since engine S276 every cast's line comes at payment, so this finds nothing there; it stays
        for an older game side, where a spell whose opponent chooses first (Dilemma of Fate) raised that choice
        before the line.
        Fix round (review S4: the drop alone could be a standing order's swift of the same cost): on evidence only,
        all of: the echo fell (by any amount: a reduced price is its real amount); no step before the cast step could
        spend (only 'activate' steps); the open decision is that cast's own (its `about` / `prompt` names the card);
        and no cast line of this seat in the window's events (any of them could explain the drop)."""
        at = max((i for i, w in enumerate(words) if w.startswith("cast ")), default=None)
        if at is None or not unpaid or not (_number(echo0) and _number(e1)) or echo0 - e1 <= 0:
            return None
        if any(not w.startswith("activate ") for w in words[:at]):
            return None
        about = str((d or {}).get("about") or (d or {}).get("prompt") or "").strip().lower()
        if not about.startswith(str(unpaid).lower()):
            return None
        mine = SEAT_WORDS.get((d or {}).get("seat") or self.seat or "", (None,))[0]
        for _i, word, tag, _c, _p in self._cast_lines(evs or []):
            if tag == "you" or (tag is None and (mine is None or word == mine)):
                return None
        name = str([s for s in plan if isinstance(s, str)][at]).strip()[5:].strip()
        return name[: len(unpaid)] if name.lower().startswith(str(unpaid)) else str(unpaid)

    def _plan_outcome(
        self,
        plan: list,
        echo0,
        units0: dict,
        start_unit,
        d: dict | None = None,
        unpaid: str | None = None,
        new_cast: bool = False,
        round0=None,
        evs: list | None = None,
    ) -> str:
        """Round 12b (review9 B14, pilot complaints): after a plan with a cast or a cancel, the seat's echo before and
        now (a cancelled cast's refund, as the view counts it), and the units whose position changed since the plan
        began other than the plan's own unit (a push, a pull, a teleport), with the rim distance from the active unit
        when the view gives it. Facts of the two views only; who moved a unit is not said. Round 13: while the cast's
        own prompts are still open the echo line waits (the plan that resolves or cancels it gives it, from the echo
        before the cast)."""
        words = [str(s).strip().lower() for s in plan if isinstance(s, str)]
        # round 14 (review11a Y15(3), review11b Z11): the steps carried out only (a cast an enemy swift stopped spent
        # nothing), and a skill-only plan says ECHO only when the echo changed
        cast = any(w.startswith("cast ") for w in words)
        skill = any(w.startswith("skill ") for w in words) and not cast
        cancel = any("cancel" in w for w in words)
        out = []
        e1 = self.echo_now
        # S260 fix round: the echo line waits only for a cast still open AND unpaid (no "[spell] ... casts" line for
        # it yet: the engine pays in play_spell before that line and before the resolver). A cast that paid and left
        # another prompt open (a skill's target, a resolver's own choice) is told now
        open_ = self._cast_open(d) and unpaid is not None
        self.cast_unpaid = unpaid if open_ else None
        if open_:
            if new_cast or self.echo_pending is None:
                # S260 (fault 5: "ECHO 3 -> 2 (spent 1)" for a 2-echo Call to Arms after a Pray's +1 in the same plan):
                # this plan's cast step opened the cast and it has not paid, so the echo now is its "before"; what
                # the steps before it changed (an earlier cast of this plan included) is said now, as its own line
                # (echo0 is the echo at this reply's start: a cast left open by an earlier reply paid in this one
                # when this plan's cast step was sent after it, so its spend is among "the steps before the cast")
                self.echo_pending = e1 if e1 is not None else echo0
                own = self._paid_before_line(plan, words, unpaid, echo0, e1, d, evs) if new_cast else None
                if own:
                    # D (Griza n5p_s6 #76): on an older game side a spell whose opponent chooses before its cast
                    # line (Dilemma of Fate, Mind Harvest; rulebook 7.3) paid first: the drop by its cost is its own
                    # spend, nothing pending (engine S276: the line now comes at payment for every cast)
                    self.echo_pending = None
                    out.append(f"ECHO {_num(echo0)} -> {_num(e1)} (spent {_num(echo0 - e1)}: {own})")
                elif echo0 is not None and e1 is not None and e1 != echo0:
                    ch = e1 - echo0
                    out.append(
                        f"ECHO {_num(echo0)} -> {_num(e1)} ("
                        + (f"gained {_num(ch)}" if ch > 0 else f"spent {_num(-ch)}")
                        + " by the steps before the cast; the cast pays when it resolves)"
                    )
            cast = cancel = False
        elif self.echo_pending is not None:
            echo0, self.echo_pending = self.echo_pending, None
            cast = True
        if (cast or cancel or skill) and echo0 is not None and e1 is not None and not (skill and echo0 == e1):
            spent = echo0 - e1
            # round 16 (review13c G13, review13b F8: "ECHO 9 -> 9 (nothing spent)" after a 2-echo cast and a +2
            # refund): after a cast an unchanged total is a net figure; the sources are the events' lines
            zero = (
                "net 0 (what it cost and what it gained cancel out, or it cost nothing)"
                if cast and not cancel
                else "nothing spent"
            )
            crossed = isinstance(round0, int) and isinstance(self.round_now, int) and self.round_now != round0
            items = self._echo_items(echo0, e1, evs, (round0, self.round_now) if crossed else None)
            line = (
                f"ECHO {_num(echo0)} -> {_num(e1)} ("
                + (
                    ("net 0" if items and cast and not cancel else zero)
                    if spent == 0
                    else f"spent {_num(spent)}"
                    if spent > 0
                    else f"gained {_num(-spent)}"
                )
                + (f": {items}" if items else "")
                + ")"
            )
            if isinstance(round0, int) and isinstance(self.round_now, int) and self.round_now != round0:
                line = self._echo_across_refresh(echo0, e1, round0, evs) or line
            out.append(line)
        if cast or skill:
            moved = []
            for uid, (x0, z0) in units0.items():
                u = self.units_now.get(uid)
                if uid == start_unit or u is None or x0 is None or u.get("x") is None:
                    continue
                if abs(u["x"] - x0) > 0.05 or abs((u.get("z") or 0) - (z0 or 0)) > 0.05:
                    s = f"{uid} ({_num(x0)},{_num(z0)}) -> ({_num(u['x'])},{_num(u.get('z'))})"
                    if self.active_rim.get(uid) is not None and self.active_id:
                        s += f', now {_num(self.active_rim[uid])}" from {self.active_id}'
                    moved.append(s)
            if moved:
                out.append(
                    f"MOVED since this plan began (other than {start_unit or 'the active unit'}): " + "; ".join(moved)
                )
        return "".join("\n" + x for x in out)

    REACTIONS = (
        "distract",
        "damage_absorb",
        "andravons_protection",
        "swift_reaction",
        "divine_retribution",
        "retaliation_offer",
        "persist",
        "calderas_fist",  # faults7 #44 (Auric p2p_s4 #97: no AFTER line after a Fist answer)
    )

    def _reaction_before(self, d: dict) -> tuple | None:
        """Round 10 (review7 c4): a reaction prompt being answered: (its type, the unit at stake, its hp then)."""
        st = d.get("stakes") or {}
        ty = str(d.get("type") or "")
        if ty in self.REACTIONS and st.get("unit") and st.get("hp") is not None:
            ab = (str(st["absorber"]), st.get("absorber_hp")) if st.get("absorber") else None
            # fix round 4: the stakes themselves (Caldera's Fist pending: `fist`), and the unit's card (it may be gone
            # from the board when the answer's result is read)
            self._react_card = str((self.units_now.get(str(st["unit"])) or {}).get("card") or "") or None
            return ty, str(st["unit"]), st["hp"], bool(st.get("pre_damage")), ab, st
        return None

    # S260 fix round: an attack line of the engine (combat.lua: "<seat> <card> vs <target> (<label>) — d20=..." and
    # "<seat> <card> retaliates vs / free-hits <target> — d20=..."): its target card, result and damage
    ATTACK_LINE = re.compile(
        r"(?:\bvs|\bfree-hits) (.+?)(?: \([^()]*\))? — d20=.*?(?:→|->) \w+, (?:damage=|rolled damage )(\d+)"
    )

    @staticmethod
    def _declines(d: dict | None, plan: list) -> bool:
        """S260 fix round: the plan's first step declines (or passes) the reaction prompt `d` (its option label)."""
        if not plan or not isinstance(plan[0], str):
            return False
        s = plan[0].strip().lower().rstrip("!").strip()
        lab = next(
            (str(o.get("label") or "").lower() for o in (d or {}).get("options") or [] if str(o.get("code")) == s),
            s,
        )
        return bool(re.match(r"^(?:decline|pass|no|skip|don't|do not)\b", lab))

    # S260 fix round: what took a pending hit after its attack line (the hit resolved, nothing waits to land):
    # agent_view's "[prevent] <ward> prevented N of M damage to E1 (Raider)"; legacies.lua's "Andravon's Protection
    # prevented N of M" (no unit: the damage pending then, the hit before it); an absorb, as the other seat's answer
    # "[OPP] damage_absorb -> E3 (X) absorbs N damage for E1 (Raider) (Protection Lv 2)" or the engine's "Red Herald
    # of Salvation absorbs N damage for Raider (Rush of Salvation)"
    PREVENT_TO = re.compile(r"^\[prevent\] .+? prevented \d+ of \d+ damage to (\S+) \(")
    ANDRAVON_PREVENTED = re.compile(r"^Andravon's Protection prevented \d+ of \d+")
    ABSORB_FOR = re.compile(r"\babsorbs \d+ damage(?: of [^()]+?)? for (?:([ME]\d+) \([^()]*\)|([^()]+?)) \(")

    def _stake_hit(self, react: tuple | None, evs: list) -> bool:
        """S260 fix round: an attack line among `evs` hits (damage above 0) the reaction's stake unit and nothing took
        that hit after it (a prevention, an absorb). The attack line names the target by card only: claimed only when
        no other unit in play has that card (else it may be another unit's hit)."""
        if not react:
            return False
        unit = react[1]
        card = str((self.units_now.get(unit) or {}).get("card") or "").lower()
        if not card or sum(1 for x in self.units_now.values() if str(x.get("card") or "").lower() == card) != 1:
            return False
        pending = False
        for e in evs:
            s = str(e)
            m = self.ATTACK_LINE.search(s)
            if m:
                if m.group(1).strip().lower() == card and int(m.group(2)) > 0:
                    pending = True
                continue
            if not pending:
                continue
            mp = self.PREVENT_TO.match(s)
            ma = self.ABSORB_FOR.search(s)
            if (
                (mp and mp.group(1) == unit)
                or self.ANDRAVON_PREVENTED.match(s)
                or (ma and (ma.group(1) == unit or (ma.group(2) or "").strip().lower() == card))
            ):
                pending = False
        return pending

    def _reaction_after(
        self,
        react: tuple | None,
        d_now: dict | None = None,
        opp_first: bool = False,
        settled: bool = False,
        held: bool = False,
        evs: list | None = None,
        declined: bool = False,
    ) -> str:
        """What the answered reaction left, as a fact of the board now: the unit at stake's health before and now.
        Round 18 (review15d T5: "M3 hp 4 -> 4 (unchanged)" printed while the swift's next slot was still to answer):
        while the seat's own cast still asks (a spell slot prompt), no result is claimed.
        S260 (fault 2): `opp_first`, the opponent decides now (a prompt of its own came before the answer's damage, as
        its Andravon's Protection before a retaliation's hit): an unchanged hp is not the outcome. `settled`, the hp
        read again at this seat's next decision (after the opponent's play): said so. S260 fix round: `held`, the
        answer's own events show a hit on the unit that has not landed (only then "not settled yet")."""
        if not react:
            return ""
        ty, unit, hp0, pre, ab = react[:5]
        st = react[5] if len(react) > 5 and isinstance(react[5], dict) else {}
        if (
            isinstance(d_now, dict)
            and d_now.get("status") == "decision"
            and str(d_now.get("type") or "").startswith("action_select_spell_")
        ):
            return f"AFTER YOUR {ty} ANSWER: the cast goes on (its next choice is below); {unit}'s result comes once it resolves"
        # review9 pilot complaint (Rush of Salvation): the absorber's health too, when the prompt named one
        tail = ""
        if ab and ab[1] is not None:
            ua = self.units_now.get(ab[0])
            tail = f"; absorber {ab[0]} hp {_num(ab[1])} -> " + (_num(ua.get("hp")) if ua else "defeated")
        u = self.units_now.get(unit)
        when = " (read at your next decision, after the opponent's play)" if settled else ""
        if u is None:
            # Griza run 4 (item 2, b4p s1 L93: "M3 hp 5 -> defeated" after a preview of "survives at 4"): a defeated
            # unit's later hits are said apart too
            # S292 (D2): settled too (the caller passes the answer's events and the wait's)
            split = self._after_split(ty, unit, hp0, None, evs, st, declined)
            return (
                f"AFTER YOUR {ty} ANSWER: {unit} hp {_num(hp0)} -> defeated (gone from the board"
                + (f"; {split}" if split else "")
                + ")"
                + when
                + tail
            )
        hp1 = u.get("hp")
        what = "unchanged" if hp1 == hp0 else f"lost {_num((hp0 or 0) - (hp1 or 0))}" if (hp1 or 0) < hp0 else ""
        if pre and hp1 == hp0:
            # round 11b: the pre-damage window (stakes.pre_damage): the hit lands after the window, not before
            what = "damage not applied yet: it lands after this window"
        elif opp_first and not settled and hp1 == hp0:
            # S260 fix round: "not settled" only for a hit on this unit the answer's events show, not landed yet (a
            # decline, a pass, a miss: nothing of the answer is waiting to land)
            what = (
                "not settled yet: the hit the events below show has not landed; the opponent answers a prompt first"
                if held
                else "unchanged so far; the opponent's play goes on"
            )
        own_pre = self._own_pre_damage(d_now, unit) if hp1 == hp0 and not settled else None
        if own_pre:
            # faults7 #6 (Auric p2p_s10 #76: "E1 hp 14 -> 14 (unchanged)" over this seat's own calderas_fist prompt on
            # the hit; p2p_s7 #59 a knockback_decision with pending_damage): the seat's next prompt holds the damage
            what = f"not landed yet: your {own_pre} choice below comes before the damage"
        # fix round 4 (b3a_s4 L99: "AFTER ...: M1 hp 6 -> 6 (unchanged); absorber M3 hp 2 -> 0", then the damage past
        # the absorber and the queued Caldera's Fist landed after M3's Last Wail and M1 died): a Last Wail of another
        # unit opened inside the attack's damage pipeline: the answered hit has not finished landing
        fist_ev = any("Caldera's Fist" in str(e) for e in evs or [])
        # fix round 5 (review s4 F8): an absorb that took the whole hit (the Lua stakes' protected_hp_after equals the
        # unit's hp: nothing goes past the absorber, and the Fist has nothing to add to) leaves no damage to land
        pa = st.get("protected_hp_after")
        all_absorbed = ty == "damage_absorb" and not declined and _number(pa) and _number(hp0) and pa >= hp0
        if (
            isinstance(d_now, dict)
            and d_now.get("status") == "decision"
            and d_now.get("type") == "last_wail"
            and str(d_now.get("unit") or "") != unit
            and ty != "distract"
            and hp1 == hp0
            and not all_absorbed
        ):
            if ab and not declined:
                what = (
                    "not settled yet: this attack's damage is still resolving (a Last Wail first; the damage past the "
                    "absorber lands after it"
                    + (", and Caldera's Fist may still be used on it" if st.get("fist") and not fist_ev else "")
                    + ")"
                )
            else:
                # no absorber: nothing says a hit on this unit is waiting; only that the Last Wail comes first
                what = (
                    f"unchanged so far: {d_now.get('unit')}'s Last Wail comes first; anything of this attack still to "
                    "land comes after it"
                )
        elif all_absorbed and hp1 == hp0:
            what = "unchanged: the absorber took the whole hit"
        elif (
            st.get("fist")
            and not fist_ev
            and hp1 == hp0
            and not pre
            and not (opp_first and not settled)
            and not own_pre
            and ty != "calderas_fist"  # faults7 #44: the Fist's own answer
        ):
            what = (what + "; " if what else "") + "Caldera's Fist may still be used on this attack's damage left"
        split = self._after_split(ty, unit, hp0, hp1, evs, st, declined, d_now)  # S292 (D2): settled too
        if split:
            what = split
        elif declined and u.get("wail") and _number(hp1) and hp1 <= 0:
            # S315 (triage6 L11, g010p1: "E2 hp 1 -> 0 (lost 1)" after a decline): a unit acting through its Last Wail
            # reads 0 health as its own bookkeeping, not as the declined answer's damage
            what = f"your decline dealt nothing; {unit} is defeated, acting through its Last Wail: its health reads 0"
        return (
            f"AFTER YOUR {ty} ANSWER: {unit} hp {_num(hp0)} -> {_num(hp1)}"
            + (f" ({what})" if what else "")
            + when
            + tail
        )

    # faults7 #6: this seat's own prompts that come before an attack's damage lands on its target
    OWN_PRE_DAMAGE = ("calderas_fist", "knockback_decision")

    def _own_pre_damage(self, d_now: dict | None, unit: str) -> str | None:
        """Faults7 #6: the type of this seat's next decision when it holds a pending damage on `unit` (Caldera's Fist,
        Knockback, any prompt whose context carries `pending_damage`) and names it as the target, else None."""
        if not isinstance(d_now, dict) or d_now.get("status") != "decision":
            return None
        ty = str(d_now.get("type") or "")
        ctx = str(d_now.get("context") or "")
        nst = d_now.get("stakes") if isinstance(d_now.get("stakes"), dict) else {}
        on_unit = str(nst.get("unit") or "") == unit or re.search(rf"\btarget {re.escape(unit)}\b", ctx)
        holds = ty in self.OWN_PRE_DAMAGE or re.search(r"\bpending_damage\b", ctx)
        return ty if on_unit and holds else None

    PATH_HIT = " (Tempest Scepter) — d20="  # the engine's line of a Tempest Scepter path hit (lua/actions.lua)
    DAMAGE_LINE = re.compile(r"^\[damage\] ([ME]\d+) \([^()]*\) lost (\d+) health to (.+)$")

    ROLL_RESULT = re.compile(r"(?:→|->) (\w+), (?:damage=|rolled damage )\d+")
    # the bridge's own tail on a roll line (Core._rolled_damage): "rolled damage 2, 0 after Phasing"
    AFTER_CUT = re.compile(r"^, (\d+) after (\w[\w' ]*?)(?=[;,.)]|$)")
    RESULT_WORDS = {"hit": "a hit", "crit_hit": "a critical hit", "graze": "a graze", "crit_graze": "a critical graze"}

    def _after_split(
        self,
        ty: str,
        unit: str,
        hp0,
        hp1,
        evs: list | None,
        st: dict | None = None,
        declined: bool = False,
        d_now: dict | None = None,
    ) -> str:
        """Fix round 4 (h3p_s8 L147: "AFTER YOUR distract ANSWER: M6 hp 5 -> 1 (lost 4)": the distracted hit dealt 1,
        then a Twin Flames cast 3): for a Distract answer, the events' later hits on the unit are said apart from the
        answered attack. Griza run 4 (item 2, b4p s6 L92: "M3 hp 3 -> 0 (lost 3)" after a preview of "survives at 2"):
        the answered attack's roll line came BEFORE the prompt, so EVERY attack line on the unit in the answer's events
        is a later attack, and the distracted hit's own figure is the stakes' (`after_reaction`: the critical graze's
        damage). An attack line names its target by card only: where another unit has that card too, the hit is said
        with that doubt. "" when the events hold no later hit."""
        st = st or {}
        # faults7 #37 (Londriel b1i_s3 #138: "AFTER YOUR damage_absorb ANSWER: M4 hp 8 -> 7 (lost 1)", the 1 from E8's
        # next attack): an absorb too, and a swift reaction whose hit was already rolled (its stakes carry the damage;
        # a swift at the declaration comes before the roll, whose line would read as a later hit)
        split_ok = ty in ("distract", "damage_absorb") or (ty == "swift_reaction" and bool(st.get("pre_damage")))
        if not split_ok or not evs or not (_number(hp0) and (hp1 is None or _number(hp1))):
            return ""
        card = str((self.units_now.get(unit) or {}).get("card") or self._react_card or "").lower()
        shared = bool(card) and sum(1 for x in self.units_now.values() if str(x.get("card") or "").lower() == card) > 1
        later = []
        for n, e in enumerate(evs):
            line = str(e)
            m = self.ATTACK_LINE.search(line)
            if m and card and m.group(1).strip().lower() == card:
                rolled, dealt, cut = int(m.group(2)), int(m.group(2)), None
                # faults of runs 10-11 (5b, l11p_s26 row 122: "2 from a later attack (a graze)" whose line read
                # "rolled damage 2, 0 after Phasing"): the damage dealt, with what reduced it, where the record has it
                # (the raw "[Phasing] ... (2 -> 0)" line is folded into the roll line by Core._rolled_damage first)
                ma = self.AFTER_CUT.search(line[m.end() :])
                if ma:
                    dealt, cut = int(ma.group(1)), ma.group(2)
                if dealt <= 0:
                    continue
                # faults7 #29 (Griza n6p_s9 #103: a later hit on M8, another Brighthold Custodian, said as M7's): the
                # opponent's own action line after the roll ("[OPP] action_choose_action -> attack M8 (...)") names
                # the target; another unit's hit is not this one's
                # (review P8) a Tempest Scepter path hit's line ("vs <card> (Tempest Scepter) — d20=") is not the
                # declared attack: that [OPP] line names the attack's target, not the path's; skipped by the scan
                tgt = None
                for e2 in [] if self.PATH_HIT in line else evs[n + 1 :]:
                    if self.PATH_HIT in str(e2):
                        continue
                    if self.ATTACK_LINE.search(str(e2)):
                        break
                    mt = re.search(r"^\[OPP\] \S+ -> (?:attack|charge) ([ME]\d+)\b", str(e2))
                    if mt:
                        tgt = mt.group(1)
                        break
                if tgt and tgt != unit:
                    continue
                mr = self.ROLL_RESULT.search(line)
                res = self.RESULT_WORDS.get(mr.group(1)) if mr else None
                on = f" on a {m.group(1).strip()} (another unit has that card too)" if shared and not tgt else ""
                how = f"; rolled {rolled}, {dealt} after {cut}" if cut and dealt != rolled else ""
                later.append(
                    f"{dealt} from a later attack"
                    + (f" ({res}{how})" if res else (f" ({how[2:]})" if how else ""))
                    + on
                )
                continue
            md = self.DAMAGE_LINE.match(line)
            if md and md.group(1) == unit:
                later.append(f"{md.group(2)} to {md.group(3)}")
        last_attack = max((i for i, t in enumerate(later) if " from a later attack" in t), default=None)
        if last_attack is not None and self._reaction_pending_on(d_now, unit):
            # faults8 F25 (b7p_s2 CMD 100: "4 from a later attack (a hit)" whose own distract prompt was open below):
            # the last attack on the unit is the one the open reaction prompt is about; its damage has not landed
            later.pop(last_attack)
        if not later:
            return ""
        ar = (st or {}).get("after_reaction") if isinstance((st or {}).get("after_reaction"), dict) else {}
        cg = ar.get("damage")
        dmg = (st or {}).get("damage")
        if declined:
            # F (Griza n5p_s1 L119): Distract declined: the hit was not distracted; its damage is the stakes'
            first = f"the answered hit: {_num(dmg)}" if _number(dmg) else "the answered hit"
            # fix round (review nit): the stakes' figure is the attack's damage before the target's reductions (lua
            # AB.window stakes: "before the target's reductions"); the unit's own reducing skills are named, never
            # computed (S269: the pipeline also applies auras and Protection this reply does not know)
            red = re.findall(
                r"\b(?:Resistance|Shielded) \d+", str((self.units_now.get(unit) or {}).get("skills") or "")
            )
            if _number(dmg) and red:
                first += f" before its reductions ({', '.join(red)})"
            return f"{first}; then, in these events: " + "; ".join(later)
        if ty == "damage_absorb":
            # faults7 #37: what the absorb left of the answered hit (the Lua stakes' protected_hp_after)
            pa = st.get("protected_hp_after")
            past = _number(pa) and _number(hp0) and pa < hp0
            first = f"the answered hit: {_num(hp0 - pa)} past the absorber" if past else "the answered hit: absorbed"
        elif ty == "swift_reaction":
            first = "the answered hit"
        else:
            first = (
                f"the distracted hit: {_num(cg)} (a critical graze)"
                if _number(cg)
                else "the distracted hit (a critical graze)"
            )
        return f"{first}; then, in these events: " + "; ".join(later)

    # faults8 F25: the reaction prompts raised on an attack before its damage lands; a swift reaction only at that
    # attack's own pre-damage windows (lua AB.prompt_stakes: `window`, and `attacker` for an attack's damage)
    PENDING_REACTIONS = ("distract", "damage_absorb")
    PENDING_SWIFT_WINDOWS = ("hit_scored", "damage_about_to_be_dealt")

    @classmethod
    def _reaction_pending_on(cls, d_now: dict | None, unit: str) -> bool:
        """Faults8 F25: the reply's open decision is a reaction prompt on an attack at `unit` (its stakes' unit, or its
        context's "target <unit>") raised before that attack's damage lands: a distract or damage_absorb prompt, or a
        swift reaction at the attack's hit_scored / damage_about_to_be_dealt window. Fix round (review): not a swift
        window after the damage (Retribution's damage_suffered), at a declaration (attack_declared: the NEXT attack,
        before its roll), nor any prompt on a damage that is no attack's (the stakes name its `source`: a spell)."""
        if not isinstance(d_now, dict) or d_now.get("status") != "decision":
            return False
        ty = str(d_now.get("type") or "")
        nst = d_now.get("stakes") if isinstance(d_now.get("stakes"), dict) else {}
        on = str(nst.get("unit") or "") == unit or bool(
            re.search(rf"\btarget {re.escape(unit)}\b", str(d_now.get("context") or ""))
        )
        if not on or nst.get("source"):
            return False
        if ty in cls.PENDING_REACTIONS:
            return True
        return (
            ty == "swift_reaction"
            and str(nst.get("window") or "") in cls.PENDING_SWIFT_WINDOWS
            and bool(nst.get("attacker"))
        )

    def _own_snapshot(self) -> dict | None:
        """The seat's units (hp, engaged) and the enemy's mastery now, to tell what the enemy did meanwhile."""
        try:
            v = self._view(None)
        except Exception:  # noqa: BLE001 (a busy game: nothing to compare)
            return None
        units = v.get("units")
        if units is None:
            return None
        own = {u["id"]: (u.get("hp"), bool(u.get("engaged"))) for u in units if u.get("mine") and u.get("id")}
        # round 17b: the hp each own unit lost to damage its own side caused (the Lua `self_lost`), left out below
        selfl = {u["id"]: u.get("self_lost") or 0 for u in units if u.get("mine") and u.get("id")}
        return {"own": own, "self": selfl, "opp_m": (v.get("opp") or {}).get("mastery") or 0}

    def _acted_against(self, snap: dict | None) -> list[str]:
        """What the enemy did to the seat since `snap` (the alarms answer() raises inside one request: a defeat,
        damage, a new engagement, a claim's mastery)."""
        now = self._own_snapshot() if snap else None
        if not (snap and now):
            return []
        out = []
        for uid, (hp, eng) in snap["own"].items():
            if uid not in now["own"]:
                out.append(f"{uid} defeated")
                continue
            hp1, eng1 = now["own"][uid]
            # round 17b: its own Hazardous move or tick, Decaying, Recoil, an own Death Throes are no enemy act
            own_part = (now.get("self") or {}).get(uid, 0) - (snap.get("self") or {}).get(uid, 0)
            if hp is not None and hp1 is not None and hp - hp1 - max(0, own_part) > 0:
                out.append(f"{uid} took {_num(hp - hp1 - max(0, own_part))} damage")
            if eng1 and not eng:
                out.append(f"{uid} engaged")
        if now["opp_m"] >= snap["opp_m"] + 10:
            # round 13 (review10a T12(2)): the total, no guess at its source (it was a Seeker's defeat, read "a claim?")
            out.append(f"the enemy gained {_num(now['opp_m'] - snap['opp_m'])} mastery")
        return out

    def _answer_pending(self) -> bool:
        """(live_g3, fault 1) the adapter says this seat's last answer is out and not confirmed by the game yet."""
        fn = getattr(self.adapter, "answer_pending", None)
        if not callable(fn):
            return False
        try:
            return bool(fn())
        except Exception:  # noqa: BLE001 (an adapter's own failure is never a pending answer)
            return False

    PUSHED_LINE = re.compile(r"^\[moved\] ([ME]\d+) \([^)]*\) (was pushed|was pulled)\b(.*)$")

    def _pushed_on_move(self, d: dict, code, value, n_ev: int) -> str | None:
        """(PR #35 board, seed 11) a move step whose mover was pushed or pulled while it moved (a free hit's Knockback
        when it left an engagement: the engine ends the move at the push spot): the words, else None."""
        if d.get("type") != "action_choose_action":
            return None
        o = next((x for x in d.get("options") or [] if code is not None and x.get("code") == code), {})
        if not (o.get("kind") == "move" or (isinstance(value, dict) and "destination" in value)):
            return None
        mover = str(d.get("unit") or "")
        for e in self.events[n_ev:]:
            m = self.PUSHED_LINE.match(str(e))
            if m and m.group(1) == mover:
                return (
                    f"{mover} {m.group(2)} during this move{m.group(3)}: the move ends where it was pushed, not at its "
                    "planned point, so the next steps (worked out for that point) were not sent"
                )
        return None

    @staticmethod
    def _steps_text(steps) -> str:
        return " | ".join(repr(x) for x in steps)

    def _waiting_status(self) -> str:
        """The STATUS line of a reply with no decision of this seat: the opponent plays, or (live_g3, fault 1) the
        game has not confirmed this seat's own answer yet (a slow TTS)."""
        pp = self.paused_plan
        rest = " and carries out the rest of your plan" if pp is not None else ""
        if self._answer_pending():
            return (
                "STATUS: waiting for the game to confirm your answer (TTS is slow or busy); call wait_for_turn (CLI: "
                f"wait): it brings the outcome{rest}"
            )
        if pp is not None:
            return (
                "STATUS: waiting for your next decision (TTS is slow or busy, or the enemy is reacting); call "
                f"wait_for_turn (CLI: wait): it shows it{rest}"
            )
        return "STATUS: waiting (the opponent is playing); call wait_for_turn again (CLI: wait)"

    def _resume_refusal(self, pp: dict, d: dict) -> str | None:
        """(live_g3, fault 1) why paused plan `pp` is not carried out at decision `d` (this seat's next decision after
        the pause), or None: it goes on exactly as it would have had the game confirmed in time (the same checks as a
        plan's own next step: the same unit's activation, no enemy act against the seat, a step naming this prompt)."""
        if pp.get("epoch") != self.link_epoch:
            return "the TTS mod reconnected meanwhile (unit codes may have changed)"
        if pp.get("key") is not None and self._dkey(d) == pp["key"]:
            return f"the game did not take step {pp['no']} ({pp['step']!r}): its decision is open again"
        if pp.get("round") is not None and d.get("round") is not None and d.get("round") != pp["round"]:
            return "a new round began meanwhile"
        unit = pp.get("unit")
        ty = str(d.get("type") or "")
        if unit and (ty == "action_select_unit" or (ty == "action_choose_action" and d.get("unit") != unit)):
            return f"{unit}'s activation ended (a step is never played by another unit)"
        if len(self.alarms) > int(pp.get("alarms") or 0):
            return "the enemy acted against you: " + "; ".join(self.alarms[int(pp.get("alarms") or 0) :])
        step = pp["rest"][0]
        am = re.match(r"^\s*activate\s+([me]\d+)\s*!?\s*$", step, re.I) if isinstance(step, str) else None
        if am and ty == "action_choose_action" and str(d.get("unit")).upper() == am.group(1).upper():
            return None
        try:
            c, v, e = self._match(step, d, False, gate=False)  # a check: the resumed act matches it again, gated
        except Exception as ex:  # noqa: BLE001 (a check that fails drops the plan; the decision is shown as usual)
            c, v, e = None, None, f"the bridge could not work it out ({type(ex).__name__})"
        self._extra_steps, self._want_target = [], None  # this check's own side effects (the act matches it again)
        takes_value = ty == "deploy_place" or bool(TARGET_PROMPTS.search(ty))
        if e or (c is None and not (v is not None and takes_value)):
            return f"its next step {step!r} does not answer this decision ({ty})" + (f": {e}" if e else "")
        return None

    def _resume(self, d: dict) -> str | None:
        """(live_g3, fault 1) the paused plan at this seat's next decision `d` (spent either way): its act's reply,
        or None with the reason it was dropped in `self.events` (the decision is then shown as usual)."""
        pp, self.paused_plan = self.paused_plan, None
        why = self._resume_refusal(pp, d)
        if why is not None:
            self.events.append(
                f"PAUSED PLAN DROPPED: {why}; NOT CARRIED OUT ({len(pp['rest'])}): {self._steps_text(pp['rest'])}; "
                "send them again if they still apply"
            )
            return None
        self.cur = d
        head = (
            f"RESUMED: step {pp['no']} ({pp['step']!r}) of your plan went through; its remaining steps go on at the "
            f"decision that followed ({d.get('type')}), numbered from 1 below:\n"
        )
        return head + self._act(pp["rest"])

    @staticmethod
    def _is_end(step) -> bool:
        return isinstance(step, str) and step.strip().lower() in ("end", "end activation", "done")

    def _legal_now(self, d: dict) -> dict:
        """Round 12c (review9b N9): an action menu's attacks, charges, skills and casts that would do something
        (`useful` not false; swifts left out), keyed by (kind, card or skill, target) -> the option's label."""
        out = {}
        for o in d.get("options") or []:
            k = o.get("kind")
            if k not in ("attack", "charge", "skill", "spell") or o.get("useful") is False:
                continue
            if o.get("only_own"):
                # round 15 (review12a A10): a spell whose every legal target hits only the seat's own units is no
                # new chance a stop should name (the Lua side's `only_own` on the menu option)
                continue
            name = str(o.get("skill") or o.get("card") or "")
            if k == "spell" and self.hand_types.get(name.lower()) == "swift":
                continue
            out[(k, name.lower(), str(o.get("target") or "").upper())] = str(o.get("label"))
        return out

    def _newly_legal(self, plan: list, i: int, d: dict, base: dict) -> str | None:
        """Round 12c (review9b N9): at a plain 'end' (no '!') after earlier steps of the same plan, the actions this
        menu offers that the unit's first menu in the plan did not (a move brought Battle Cry's target or an attack
        into reach): their labels, else None (nothing new: no stop)."""
        if i == 0 or not self._is_end(plan[i]) or d.get("type") != "action_choose_action":
            return None
        if (d.get("ap") or 0) <= 0 or d.get("unit") not in base:
            return None
        # round 14 (review11d Q15): a per-target option of a skill or spell the first menu offered plainly is not new
        b = base[d.get("unit")]
        new = [lab for key, lab in self._legal_now(d).items() if key not in b and (key[0], key[1], "") not in b]
        return "; ".join(new[:5]) + (f" (+{len(new) - 5} more)" if len(new) > 5 else "") if new else None

    def _husk_short_stop(self, plan: list, i: int, d: dict) -> str | None:
        """Round 11b (review8 B5): the husk_short entry's text when plan[i] is 'end' / 'end all' (no '!') and the
        menu `d` says one more move would reach a husk's claim range. Round 16 (review13c G5: a cast came between
        the move and the end, and the stop did not fire): read from the menu state, whatever steps came before (the
        first step of an act too); the unit must have AP left (the Lua side sends husk_short only then)."""
        if d.get("type") != "action_choose_action" or not isinstance(plan[i], str):
            return None
        s = plan[i].strip().lower()
        if s not in ("end", "end activation", "end all") or (d.get("ap") or 0) <= 0:
            return None
        hs = self._husk_short_texts(d, stop=True)
        return "; ".join(hs) if hs else None

    def _husk_short_texts(self, d: dict, stop: bool = False) -> list[str]:
        """The menu's husk_short texts for husks no other unit of the seat can claim already (round 13, review10c
        W25: that unit takes the husk's one claim, the view's "YOU CAN CLAIM with ...": no stop for it)."""
        out = []
        for e in d.get("husk_short") or []:
            if isinstance(e, dict) and e.get("husk") and e.get("text"):
                others = [
                    u for u in self.own_claim.get(str(e.get("husk")).lower(), []) if u.upper() != str(d.get("unit"))
                ]
                if others:
                    continue
                hk = str(e.get("husk")).lower()
                er = getattr(self, "husk_enemy_rim", {}).get(hk)
                # S292 (E5 cause A, 109_p2: an enemy at 1.04" rounded to 1.0 said "within 1"" against the husk line):
                # the engine's predicate when the view sends it; a rounded rim only when it is clearly inside (an older
                # view: 0.95" or less), never at the 1.0" edge the rounding blurs
                # S292 fix round (C1: an enemy at 0.9" with no line of effect does not stand nearby, and the rim
                # said it did): when the view sent the key (true or false) its answer is final
                known = hk in getattr(self, "husk_enemy_known", set())
                if hk in getattr(self, "husk_enemy_within", set()) or (not known and _number(er) and er <= 0.95):
                    # round 17 (review14b K9: the stop fired for a husk two enemies stood beside): an enemy within 1"
                    # stops the claim, so the fact is said with that, and no stop is made on it
                    if not stop:
                        out.append(f'{e["text"]} (an enemy is within 1" of {e["husk"]} now: a claim needs it gone)')
                    continue
                out.append(str(e["text"]))
        return out

    @classmethod
    def _end_then_end_all(cls, plan: list, i: int) -> str | None:
        """'end all' / 'end all!' when plan[i] is a plain 'end' and plan[i + 1] that step; else None."""
        # round 17 (review14a J13(4): 'end!' then 'end all!' dropped the 'end all!'): an 'end!' counts too
        first = plan[i].strip().rstrip("!").strip() if isinstance(plan[i], str) else plan[i]
        if not (cls._is_end(first) and i + 1 < len(plan) and isinstance(plan[i + 1], str)):
            return None
        nxt = " ".join(plan[i + 1].strip().lower().split())
        return nxt if END_ALL.match(nxt) else None

    def _end_all(
        self,
        d: dict,
        log: list,
        force: bool = False,
        snap: dict | None = None,
        end_this: bool = False,
        except_: set | None = None,
    ) -> tuple[dict, str | None]:
        """End this activation and every one of the seat's remaining activations this round: each next unit is
        activated and ended at once. Stops when the enemy acts against the seat (damage, engagement, a defeat, a
        claim) or at any other prompt. Two seats (round 10, review7 c6): the opponent's activations between the seat's
        own are waited out (no decision of this seat arises there; a reaction window of the seat's is a prompt and
        stops it), then checked for what the enemy did; past END_ALL_BUDGET_S the reply returns 'waiting' and the next
        wait_for_turn goes on with it in the same round (`end_all_round`). `snap`: a snapshot taken before the wait
        that this call continues."""
        round0 = d.get("round")
        self.end_all_round, self.end_all_snap, self._end_all_paused = None, None, False
        self.end_all_except = {str(u).upper() for u in except_ or ()}
        if snap is not None:
            hit = self._acted_against(snap)
            if hit and not (force and self._chip_only(hit)):
                return d, f"STOPPED in 'end all': the enemy acted against you: {'; '.join(hit)}"
            if hit:
                log.append(f"(meanwhile the enemy: {'; '.join(hit)}; 'end all!' goes on)")
        d2, stop = self._end_all_run(d, log, force, end_this)
        if stop and not getattr(self, "end_all_help_said", False):
            # S292 (H1): the 'end all' forms and stops, moved out of the handbook: with its first stop
            self.end_all_help_said = True
            stop += "\n'END ALL' (once a game): " + HELP_END_ALL
        if self._end_all_paused:
            # it goes on at this seat's next decision of the same round (wait_for_turn)
            self.end_all_round, self.end_all_force = round0, force
        return d2, stop

    def _chip_only(self, hit: list) -> bool:
        """Round 17 (K10): what the enemy did is only damage and engagements on units that are neither a relic carrier
        nor the Seeker (no defeat, no mastery): an 'end all!' says it and goes on."""
        for h in hit:
            mh = re.match(r"^([ME]\d+) (took .* damage|engaged)$", str(h))
            if not mh:
                return False
            u = self.units_now.get(mh.group(1)) or {}
            if u.get("carrier") or u.get("seeker"):
                return False
        return True

    def _decline_note(self, d: dict, code) -> str | None:
        """Round 16 (review13a / 13c efficiency: 9 Echo of Sarstan and 13 Arcane Mirroring windows declined by hand, no
        standing order set): at the third swift window declined by hand this game for the same cards, one line naming
        the orders that answer such windows (once per card set)."""
        o = next((x for x in d.get("options") or [] if x.get("code") == code), None)
        if not o or not (o.get("kind") == "decline" or str(o.get("label")).lower().startswith("decline")):
            return None
        cards = tuple(sorted({str(x.get("card")) for x in d.get("options") or [] if x.get("kind") == "swift"}))
        if not cards:
            return None
        n = self.declines_by_hand[cards] = self.declines_by_hand.get(cards, 0) + 1
        # S181 item 4 (live09: a Resonant Guard window that "prevents nothing" offered four times): a window whose own
        # text says every card offered prevents nothing there (AB.resonant_guard_fact's X = 0) gets the note at once
        info = str(d.get("info") or "").lower()
        spent = all(f"{c.lower()} here: x = 0 " in info for c in cards)
        if (n < 3 and not spent) or cards in self.decline_noted:
            return None
        self.decline_noted.add(cards)
        c0 = cards[0].lower()
        # fix round 4: a card whose window is the attack's declaration never knows the damage ('if lethal' never holds)
        cond = "vs carrier | seeker | any" if declared_window_card(c0) else "if lethal | carrier | seeker"
        return (
            f"  (you have declined {n} {', '.join(cards)} window{'s' if n != 1 else ''} by hand this game; the orders "
            f"'swift {c0} {cond}' or 'swift {c0} never' answer such windows, and the GUARD still wakes you when your "
            "carrier, Seeker or a lethal hit is at stake)"
        )

    def _won_now(self) -> bool:
        """Round 16 (review13b F19: 'end all' stopped on a legal attack while the seat stood at 43/40): the last view
        has the seat at the win total or more and strictly ahead, with no relic carrier of its own (whose defeat would
        take 10 off it): the legal-attack stop of 'end all' is not made."""
        if not self.score:
            return False
        m, o, win = self.score
        if not (isinstance(m, int | float) and isinstance(o, int | float)) or m < win or m <= o:
            return False
        return not any(str(k).startswith("M") and u.get("carrier") for k, u in self.units_now.items())

    def _deck_stop(self, d: dict, force: bool, round0) -> str | None:
        """Round 12b (review9 section 6, item 7): 'end all' stops once a round while the seat's own `!!! DECK` alarm
        is up and the unit about to be ended still has a legal attack, charge or cast: the alarm's facts and what is
        legal; 'end all!' passes (2026-12-25, the owner: it ends every unit regardless) with those facts as one note
        line, once a round."""
        al = self.deck_alarm
        if not al or (d.get("ap") or 0) <= 0:
            return None
        rnd = round0 if round0 is not None else self.round_now
        if self.deck_stop_round is not None and self.deck_stop_round == rnd:
            return None
        # round 13 (review10b U8, review10a T3 / T8): only what scores: an attack or a charge on the menu, or an
        # attack after a move (the reach check); a cast alone (Barter, Call to Arms) and a skill alone never stop it
        legal = self._scoring(d)
        if not legal:
            return None
        unit = str(d.get("unit"))
        # round 15 (review12a A7: the stop fired three rounds while DECK END said "no kill this round"): with the
        # Lua kill facts, the stop comes only when something can KILL this round (named); attacks that kill
        # nothing are one line once a round, no stop
        kills = self._kill_texts()
        if kills is not None and not kills:
            # round 16 (review13c G8: this line said "no stop" and the generic legal-attack stop fired in the same
            # reply): without '!' the generic stop speaks alone; 'end all!' gets the line
            if force and self.deck_stop_said != rnd:
                self.deck_stop_said = rnd
                self.events.append(
                    f"(end all!: the deck alarm is up; attacks are legal this round ({unit}: {'; '.join(legal[:3])}) "
                    "but no kill plan or spell defeats a unit this round, so the alarm's stop is not made)"
                )
            return None
        self.deck_stop_round = rnd
        rest = self._others_scoring(unit)
        facts = (
            f"{al['text']}; mastery you {_num(al['m'])}, enemy {_num(al['o'])}. "
            + (f"Kills this round: {'; '.join(kills[:4])}. " if kills else "")
            + f"Attacks legal this round: {unit}: "
            + "; ".join(legal[:6])
            + (f" (+{len(legal) - 6} more)" if len(legal) > 6 else "")
            + (" | " + " | ".join(rest) if rest else " | none for your other units left this round")
        )
        if force:
            # owner's ruling 2026-12-25: `end all!` ends every unit regardless (as the help text says): the deck
            # alarm is one note line, once a round, never a stop
            self.events.append(f"(end all!: {facts}; ended as written)")
            return None
        return (
            f"STOPPED in 'end all' at {unit} ({_num(d.get('ap'))} AP): {facts}. This stop comes once a round while "
            "the alarm is up: 'end all!' ends every unit regardless"
        )

    def _kill_texts(self) -> list | None:
        """Round 15 (A7): the kills possible this round by the last view's race.me.kills (a kill figure above 0) and
        race.me.spell_kills, as texts; None when the Lua side sent neither (the old stop then stands)."""
        if self.race_kills is None and self.race_spell_kills is None:
            return None
        out = []
        for k in self.race_kills or []:
            if isinstance(k, dict):
                kl = k.get("kill", k.get("kill_pct"))
                ok = kl is True or (isinstance(kl, int | float) and not isinstance(kl, bool) and kl > 0)
                if isinstance(kl, str):
                    ok = not re.search(r"\bno kill\b|\b0%", kl)
                if ok:
                    out.append(str(k.get("text") or f"{k.get('target')} {_num(kl)}%"))
            elif isinstance(k, str) and not re.search(r"\bno kill\b|:\s*0%", k):
                out.append(k)
        out += [str(x.get("text") or x) if isinstance(x, dict) else str(x) for x in self.race_spell_kills or []]
        return out

    def _reach_rows(self, unit) -> list:
        try:
            q = self.adapter.query("reach", unit=str(unit))
        except (BadValue, ValueError, KeyError):
            return []
        rows = q.get("reach") if isinstance(q, dict) else None
        return [r for r in rows if isinstance(r, dict) and r.get("id")] if isinstance(rows, list) else []

    def _after_move(self, d: dict) -> list[str]:
        """Round 13 (review10a T3): the active unit's attacks after a move (not a menu option: the reach check's
        `after_move`), from the decision's `after_move_attacks` when the game side sends it (ids or {target,
        attack_type}), else one `reach` query; none below 2 AP (a move and an attack)."""
        if (d.get("ap") or 0) < 2 or d.get("type") != "action_choose_action":
            return []
        am = d.get("after_move_attacks")
        if isinstance(am, dict) and not am:
            am = []  # an empty Lua table
        if isinstance(am, list):
            out = []
            for x in am:
                t = x.get("target") or x.get("id") if isinstance(x, dict) else x
                kind = x.get("attack_type") if isinstance(x, dict) else None
                if t:
                    out.append(f"attack {t} after a move" + (f" ({kind})" if kind else ""))
            return out
        return [
            f"attack {r['id']} after a move"
            + (
                f" ({r['after_move'].get('attack_type')})"
                if isinstance(r["after_move"], dict) and r["after_move"].get("attack_type")
                else ""
            )
            for r in self._reach_rows(d.get("unit"))
            if r.get("after_move") and not r.get("now") and not r.get("charge")
        ]

    def _scoring(self, d: dict) -> list[str]:
        """The attacks a unit's menu offers now (attack, charge), then its attacks after a move."""
        menu = [str(o.get("label")) for o in d.get("options") or [] if o.get("kind") in ("attack", "charge")]
        return menu + self._after_move(d)

    def _others_scoring(self, unit: str) -> list[str]:
        """The seat's other units left this round (the last view: not exhausted, not ended by this 'end all') with an
        attack now, a charge or an attack after a move by the reach check (as if activated), one entry each. Round
        13b: from the last view's race.me.attackable when the Lua side sent it (its `by` entries: "M3", "M10 charge",
        "M3 after a move"), else one reach query per unit."""
        by_unit: dict | None = None
        if isinstance(self.race_attackable, list):
            by_unit = {}
            for k in self.race_attackable:
                if not isinstance(k, dict) or not k.get("target"):
                    continue
                for b in k.get("by") or []:
                    mb = re.match(r"^([ME]\d+)(?:\s+(.*))?$", str(b).strip())
                    if not mb:
                        continue
                    via = (mb.group(2) or "").strip()
                    what = (
                        f"charge {k['target']}"
                        if via == "charge"
                        else f"attack {k['target']} after a move"
                        if via == "after a move"
                        else f"attack {k['target']}"
                    )
                    by_unit.setdefault(mb.group(1), []).append(what)
        out = []
        for uid, u in self.units_now.items():
            if not str(uid).startswith("M") or uid == unit or uid in self._ended or u.get("exhausted"):
                continue
            if u.get("active"):
                continue
            can = []
            if by_unit is not None:
                can = by_unit.get(str(uid), [])
            for r in self._reach_rows(uid) if by_unit is None else []:
                if r.get("now"):
                    can.append(f"attack {r['id']}")
                elif r.get("charge"):
                    can.append(f"charge {r['id']}")
                elif r.get("after_move"):
                    can.append(f"attack {r['id']} after a move")
            if can:
                out.append(f"{uid}: " + "; ".join(can[:4]) + (f" (+{len(can) - 4} more)" if len(can) > 4 else ""))
        return out

    # round 14 (review11d / v22 p2: Soul Tethering stopped 'end all!' at every unit): optional prompts that score
    # nothing, which 'end all!' declines (said once a round) unless the guard's stakes are on them
    END_ALL_DECLINES = (
        "soul_tethering",
        "everkeep_reliquary",
        "necrophage",
        "relentless_surge",
        "liastrum_transmuter",
        "call_the_fallen",
        "catalyst",
        "optional_discard",
        # S207: declining Bloodboil is free
        "bloodboil",
        # S222 fix round (R4): Lobotomy's pass on the seat's own activating unit (an 'end all' acts with none of them)
        "own_activation_swift",
    )

    @staticmethod
    def _unit_of(o: dict) -> str | None:
        """The unit an option names (its unit / target field, else the first unit code of its label)."""
        u = o.get("unit") or o.get("target")
        if u:
            return str(u).upper()
        m = re.search(r"\b([ME]\d+)\b", str(o.get("label") or ""))
        return m.group(1) if m else None

    def _end_all_run(self, d: dict, log: list, force: bool, end_this: bool = False) -> tuple[dict, str | None]:
        n = 0
        held = self.end_all_except
        round0 = d.get("round")
        t0 = time.monotonic()
        self._ended = []
        while d.get("status") == "decision" and n < 30:
            ty = d.get("type")
            opts = d.get("options") or []
            if ty == "action_choose_action":
                if str(d.get("unit")).upper() in held and not (end_this and n == 0):
                    return d, (
                        f"STOPPED in 'end all except {', '.join(sorted(held))}': {d.get('unit')} is up now (activated "
                        "for you: no other unit was left to choose); play it or 'end' it"
                    )
                if not (end_this and n == 0):
                    ds = self._deck_stop(d, force, round0)
                    if ds:
                        return d, ds
                # before ending a unit: an attack or a charge still legal stops 'end all' (ask, do not throw it away);
                # not the unit a plain 'end' step named (`end_this`, the first one)
                # round 13 (review10a T3): an attack after a move counts too (the reach check)
                first_named = end_this and n == 0
                if not force:
                    # S175 (anti-passivity round 2): a round with no attack by the seat while BEST SHOTS lists a legal
                    # attack stops a plain 'end all' once (low odds included); '!' ends every unit regardless
                    ps = self._passive_stop(d)
                    if ps:
                        return d, (
                            f"STOPPED in 'end all' at {d.get('unit')} ({_num(d.get('ap'))} AP): {ps}. Play an attack, "
                            "or 'end all!' ends every unit anyway ('end!' this one)"
                        )
                left = self._scoring(d) if not force and not first_named and not self._won_now() else []
                kills = self._kill_texts() if left else None
                if left and kills is not None and not kills:
                    # round 16 (review13d H15: six 'end all' stops on attacks at a 20-hp Auric, 0% each): with the
                    # Lua kill facts saying no kill plan or spell defeats a unit this round, one line, no stop.
                    # S175: only once the round's BEST SHOTS stop was made, or the seat attacked this round
                    rnd = d.get("round", round0)
                    if self.noattack_said != ("r", rnd):
                        self.noattack_said = ("r", rnd)
                        prnd = d.get("round", self.round_now)
                        why = (
                            "your units attacked this round"
                            if self._attacked_this_round(prnd)
                            else "the round's BEST SHOTS stop was made already"
                            if prnd is not None and self.passive_stop_round == prnd
                            else "the view lists no BEST SHOTS"
                        )
                        log.append(
                            f"(end all: attacks are legal ({d.get('unit')}: {'; '.join(left[:3])}); no kill plan or "
                            f"spell defeats a unit this round and {why}: no stop)"
                        )
                    left = []
                if left and not force and (d.get("ap") or 0) > 0 and not first_named:
                    return d, (
                        f"STOPPED in 'end all' at {d.get('unit')} ({d.get('ap')} AP): still legal "
                        + "; ".join(left[:5])
                        + ". Play it, 'end' it, or 'end all!' to end every unit regardless"
                    )
                code, value, err = self._match({"end": True, "force": force}, d, first=False)
                if err:
                    # round 12c: the engine refuses this unit's end (Frenzied): stop once with it, never loop
                    return d, f"STOPPED in 'end all' at {d.get('unit')}: {err}"
                if self._auto_activated and str(d.get("unit")).upper() == self._auto_activated and n > 0:
                    # (live_setup_g1, fault 4d) a unit the unit choice's only answer activated during this run: its
                    # end is said apart (it was never the agent's pick)
                    lab = self._auto_label or self._auto_activated
                    log.append(
                        f"end all{'!' if force else ''}: {lab} was activated for you (the unit choice had one answer); "
                        "its activation is ended too, unused"
                    )
                    self._auto_activated = None
                self._ended.append(str(d.get("unit")))
            elif ty == "action_select_unit":
                free = [o for o in opts if self._unit_of(o) not in held] if held else opts
                if opts and not free:
                    return d, (
                        f"STOPPED in 'end all except {', '.join(sorted(held))}': only those units are left this round "
                        "(every other one ended)"
                    )
                code, value = (free[0]["code"] if free else None), None
                if code is None:
                    break
            elif self._answers(d):
                # a prompt a standing order (or a routine) answers: answered, and 'end all' goes on
                d = self._pull(self.act_wait_s)
                continue
            else:
                # round 13 (review10b U4): a prompt 'end all' itself opened (Necrophage at the activation it made):
                # stop once with it named; 'end all' sent at it declines it and goes on
                # S205 fix round (review F1): by its key, so a Demand Spell prompt ("demand_spell": in neither
                # END_ALL_DECLINES nor any round's declined set) always stops here
                dec = None if prompt_key(d) in NEVER_AUTO else self._decline_opt(d)
                ty0 = prompt_key(d)
                st0 = d.get("stakes") or {}
                rnd0 = d.get("round", round0)
                again = ty0 in self.end_all_declined.get(rnd0, set())
                if dec and (again or (force and ty0 in self.END_ALL_DECLINES)) and not self.orders._stake_facts(d, st0):
                    # round 14: 'end all!' declines an optional prompt that scores nothing and goes on; the round's
                    # first such decline per prompt type is said ('decline <prompt> always' answers them everywhere)
                    rnd = d.get("round", round0)
                    seen = self.end_all_declined.setdefault(rnd, set())
                    if ty0 not in seen:
                        seen.add(ty0)
                        log.append(
                            f"end all!: declined {ty0}"
                            + (f" for {d['unit']}" if d.get("unit") else "")
                            + f" (and any more this round; the order 'decline {ty0} always' answers it everywhere)"
                        )
                    snap1 = self._own_snapshot() if self.two_seat else None
                    r = self._deliver(d, dec["code"], None)
                    nxt = r.get("next") or {}
                    if nxt.get("status") not in ("decision", "over") and not (
                        self.two_seat and nxt.get("who") == "opponent"
                    ):
                        # S313 (L26, g015p1: 'end all!' declined Relentless Surge and stopped silently at M1's menu):
                        # the engine had not raised the next decision yet; it is waited for, as the main path does
                        nxt = self._pull(self.act_wait_s)
                    elif self.two_seat and nxt.get("status") == "waiting" and nxt.get("who") == "opponent":
                        # S317 (triage7 A6, g006p1 l105: the decline opened the opponent's quiet-point swift window and
                        # 'end all!' stopped there silently; M4 stayed active): waited through as the main path does
                        left_s = self.end_all_budget_s - (time.monotonic() - t0)
                        got = (
                            self._pull(max(0.5, min(left_s, MAX_WAIT)))
                            if left_s > 0.5 and not self._released()
                            else nxt
                        )
                        if got.get("status") not in ("decision", "over"):
                            self.end_all_snap, self._end_all_paused = snap1, got.get("status") == "waiting"
                            return got, (
                                "'end all' is waiting for the enemy's decision (no decision of yours meanwhile); it "
                                "goes on by itself at your next unit this round: call wait_for_turn"
                                if got.get("status") == "waiting"
                                else None
                            )
                        hit = self._acted_against(snap1) if got.get("status") == "decision" else None
                        if hit and not (force and self._chip_only(hit)):
                            return got, f"STOPPED in 'end all': the enemy acted against you: {'; '.join(hit)}"
                        if hit:
                            log.append(f"(meanwhile the enemy: {'; '.join(hit)}; 'end all!' goes on)")
                        nxt = got
                    while nxt.get("status") == "decision" and self._answers(nxt):
                        nxt = self._pull(self.act_wait_s)
                    if r.get("refused"):
                        return nxt if nxt.get("status") == "decision" else d, f"STOPPED in 'end all': {r.get('reason')}"
                    d = nxt
                    continue
                return d, (
                    f"STOPPED in 'end all': a {ty0} prompt"
                    + (f" for {d['unit']}" if d.get("unit") else "")
                    + " needs a choice"
                    + (f" ('end all' at it answers '{dec['label']}' and goes on)" if dec else " (answer it first)")
                    + (
                        f"; 'end all!' declines a {ty0} prompt by itself (the order 'decline {ty0} always' everywhere)"
                        if dec and ty0 in self.END_ALL_DECLINES and not force
                        else ""
                    )
                )
            snap0 = self._own_snapshot() if self.two_seat else None
            r = self._deliver(d, code, value)
            n += 1
            log.append(f"end all: {r.get('delivered')}")
            nxt = r.get("next") or {}
            while nxt.get("status") == "decision" and self._answers(nxt):
                nxt = self._pull(self.act_wait_s)
            if self.two_seat and nxt.get("status") == "waiting" and nxt.get("who") == "opponent":
                # the opponent's activation: wait for this seat's next decision, then read what the enemy did
                left = self.end_all_budget_s - (time.monotonic() - t0)
                got = self._pull(max(0.5, min(left, MAX_WAIT))) if left > 0.5 and not self._released() else nxt
                if got.get("status") != "decision":
                    self.end_all_snap, self._end_all_paused = snap0, got.get("status") == "waiting"
                    return got, (
                        "'end all' is waiting for the enemy's activations (no decision of yours meanwhile); it goes on "
                        "by itself at your next unit this round: call wait_for_turn"
                        if got.get("status") == "waiting"
                        else None
                    )
                hit = self._acted_against(snap0)
                if hit and self._round_done(got, round0):
                    # round 12b (review9 item 8): no unit of this round is left to answer it: a line, not a stop
                    log.append(f"(meanwhile the enemy: {'; '.join(hit)})")
                elif hit and force and self._chip_only(hit):
                    # round 17 (review14b K10, review14c p1 #7): 'end all!' stops only for a defeat, mastery, or
                    # damage on a relic carrier / the Seeker; other damage and engagements are a line
                    log.append(f"(meanwhile the enemy: {'; '.join(hit)}; 'end all!' goes on)")
                elif hit:
                    return got, f"STOPPED in 'end all': the enemy acted against you: {'; '.join(hit)}"
                nxt = got
            d = nxt
            if r.get("refused"):
                return d, f"STOPPED in 'end all': {r.get('reason')}"
            if self.alarms and self._round_done(d, round0):
                log.append(f"(meanwhile the enemy: {'; '.join(self.alarms)})")
                self.alarms = []
            elif self.alarms:
                return d, f"STOPPED in 'end all': the enemy acted against you: {'; '.join(self.alarms)}"
            if d.get("round") != round0:
                return d, None
        return d, None

    def _pre_activate(self, plan: list, i: int, uid: str, stale: bool = False) -> str | None:
        """Round 13 (review10a T11, review10b U9): before 'activate X' is sent (it exhausts X at once): a later
        'cast <card>' step of this activation whose card is not in the hand (the last view's), or a first step
        'attack / charge / move to reach E4' the reach check (as if X were activated now) says is not legal: the fact,
        else None. A step or the 'activate' ending in '!' is not checked."""
        hand = self.hand_now
        k = i + 1
        while k < len(plan) and isinstance(plan[k], str) and not plan[k].strip().lower().startswith("end"):
            s = plan[k].strip()
            mc = CAST_STEP.match(s)
            if hand is not None and mc and mc.group(1).lower() == "cast" and not s.endswith("!"):
                name = mc.group(2).strip().lower()
                names = [str(c.get("card")) for c in hand]
                if not any(n.lower() == name or n.lower().startswith(name) for n in names):
                    return (
                        f"step {k + 1} {plan[k]!r}: {mc.group(2).strip()} is not in your hand (HAND: "
                        + (", ".join(names) or "empty")
                        + ")"
                    )
            k += 1
        s = plan[i + 1].strip() if i + 1 < len(plan) and isinstance(plan[i + 1], str) else ""
        sm = None if stale else self._pre_spirit_master(s, i, uid)
        if sm:
            return sm
        # S320 (triage8 M16, 005p2 l133: 'activate M5', 'move to reach E7 ranged' refused after the activation was
        # sent): the 'move to reach' kind ('melee' / 'ranged', bracketed or not) is the same step for this check
        m = re.match(r"^(attack|charge|move\s+to\s+reach)\s+([me]\d+)(?:\s+\(?(?:melee|ranged)\)?)?$", s, re.I)
        if not m or (m.group(1).lower() != "move to reach" and s.lower() != f"{m.group(1)} {m.group(2)}".lower()):
            return None
        verb, t = m.group(1).lower(), m.group(2).upper()
        verb = "move to reach" if verb.startswith("move") else verb
        rows = self._reach_rows(uid)
        if not rows:
            return None  # no reach data: nothing is known before the activation
        r = next((x for x in rows if str(x.get("id")).upper() == t), None)
        if r is None:
            if not t.startswith("E"):
                return None
            ok, why = False, f"{t} is not on the board now"
        elif verb == "attack":
            ok, why = bool(r.get("now")), r.get("why")
        elif verb == "charge":
            ok, why = bool(r.get("charge")), r.get("charge_why") or r.get("why")
        else:
            ok, why = bool(r.get("now") or r.get("after_move")), r.get("after_move_why") or r.get("why")
        if ok:
            return None
        return (
            f"step {i + 2} {s!r} would be refused: {why or 'not legal by the reach check'} (the reach check, as if "
            f"{uid} were activated now; '{s}!' or 'activate {uid}!' sends the plan anyway)"
        )

    def _pre_spirit_master(self, s: str, i: int, uid: str) -> str | None:
        """Fix round 4 (b3p_s5 L102: 'activate M2' went through, then 'skill Spirit Master on M4, E3' was refused and
        the activation was spent): the step right after 'activate X' is 'skill Spirit Master on <Spirit>, <target>'
        and the last view's unit rows say the Spirit is not engaged with the target (`engaged_with`: the Spirit makes
        a melee attack with X's abilities, so its own Reach does not count; skipped when X's row names a Reach of its
        own, or the view sends no `engaged_with`): the fact, else None. Fix round 5 (review s4 F3): not asked once an
        earlier step of the plan was sent (`_pre_activate(stale=True)`: a move or a charge may have engaged the Spirit
        since the last view; the step then goes to the engine, which knows)."""
        m = re.match(r"^skill\s+spirit\s+master\s+on\s+([me]\d+)\s*,?\s*([me]\d+)$", s, re.I)
        units = self.units_now or {}
        if not m or not any("engaged_with" in u for u in units.values() if isinstance(u, dict)):
            return None
        sp, t = m.group(1).upper(), m.group(2).upper()
        su, master = units.get(sp), units.get(uid) or {}
        if not isinstance(su, dict) or "Reach" in str(master.get("skills") or ""):
            return None
        if t in [str(x).upper() for x in su.get("engaged_with") or []]:
            return None
        return (
            f"step {i + 2} {s!r} would be refused: {sp} is not engaged with {t} (Spirit Master: the Spirit makes a "
            f"melee attack with {uid}'s abilities, so the Spirit itself must be in melee reach of the target; its own "
            f"Reach does not count) ('{s}!' or 'activate {uid}!' sends the plan anyway)"
        )

    @staticmethod
    def _decline_opt(d: dict) -> dict | None:
        """The option of an optional prompt that declines it (kind decline / pass, or a label 'decline ...', 'pass',
        'do not ...', 'skip ...'), else None."""
        for o in d.get("options") or []:
            lab = str(o.get("label") or "").lower()
            if o.get("kind") in ("decline", "pass") or re.match(r"^(decline|pass|do not|don't|skip)\b", lab):
                return o
        return None

    @staticmethod
    def _round_done(d: dict, round0) -> bool:
        """The decision `d` comes after the seat's last unit of round `round0` (a later round, or the game over).
        S320 (triage8 L-P8, 007p1 R1: "STOPPED in 'end all': the enemy acted against you: the enemy gained 10
        mastery" for the enemy's routine end-phase claim): an End Phase prompt of that round too (no unit is left to
        answer what the enemy did)."""
        if d.get("status") == "over":
            return True
        if d.get("status") == "decision" and str(d.get("type") or "") in END_PHASE_PROMPTS:
            return True
        return d.get("status") == "decision" and round0 is not None and d.get("round") not in (None, round0)

    def set_orders(self, text) -> str:
        out = self.orders.set(text)
        if not getattr(self, "orders_help_said", False) or "\nNOT UNDERSTOOD: " in out:
            # S292 (H1): every order form and the GUARD, moved out of the handbook: with the first `orders` reply
            self.orders_help_said = True
            out += "\nORDER FORMS (with your first `orders` reply and any order not understood): " + HELP_ORDERS
        self.adapter.query("orders", proactive=any(c == "proactive" for c, _, _ in self.orders.swift))
        return out

    def helper(self, name: str, *args: str) -> str:
        """Round 17 (J1): helper, with no Lua table address in the reply (scrub)."""
        return scrub(self._helper(name, *args))

    def _helper(self, name: str, *args: str) -> str:
        """threats [unit] | odds <attacker> <target> [with <card or skill> ...] | combos [unit] | husks."""
        if not self._lookup_bypass and name in ("threats", "combos"):
            return self._lookup(name, *args)
        unit = (args[0] if args else (self.cur or {}).get("unit") or "") or ""
        if name == "kill_plan":
            if not args:
                return "kill-plan <target>"
            q = self.adapter.query("kill_plan", target=args[0].upper())
            if q.get("error"):
                return f"kill_plan: {q['error']}"
            return self._kill_plan_text(q.get("text") or str(q))
        if name == "odds":
            if len(args) < 2:
                return "odds <attacker> <target> [with <card or skill> ...]"
            rest = " ".join(args[3:]) if len(args) > 3 and args[2].lower() == "with" else ""
            withs = [w.strip() for w in re.split(r"\s*(?:\+|,|\band\b)\s*", rest) if w.strip()]
            q = self.adapter.query("odds", unit=args[0].upper(), target=args[1].upper(), name=" + ".join(withs) or None)
        else:
            q = self.adapter.query(name, unit=unit.upper() or None)
        if q.get("error"):
            return f"{name}: {q['error']}"
        text = q.get("text") or str(q)
        rr = q.get("ranged_reach") if name == "threats" else None
        if isinstance(rr, list) and rr:
            # round 12b (review9 item 8): each enemy ranged unit's reach as the engine measures it (rim to rim), when
            # the game side sends it
            parts = []
            for e in rr:
                if not isinstance(e, dict) or not e.get("id"):
                    continue
                s = f'{e["id"]}' + (f" {e['card']}" if e.get("card") else "") + f' {_num(e.get("rng"))}"'
                if e.get("exhausted"):
                    # faults8 F6 (b7p_s7: "10\" (10\" after one move)" for an activated shooter): no move left
                    s += " (exhausted: no move this round)"
                elif e.get("move_reach") is not None and e.get("move_reach") == e.get("rng"):
                    s += " (no move before its attack this round)"
                elif e.get("move_reach") is not None:
                    s += f' ({_num(e["move_reach"])}" after one move)'
                parts.append(s)
            if parts:
                text += "\nENEMY RANGED REACH (rim to rim, the engine's range): " + "; ".join(parts)
        return text

    def _old_helper(self, name: str, *args: str) -> str:
        """The helper's answer as the switch off gives it (the game side's, unchanged)."""
        self._lookup_bypass = True
        try:
            return self._helper(name, *args)
        finally:
            self._lookup_bypass = False

    def _count_lookup(self, form: str, outcome: str) -> None:
        self.lookup_calls.setdefault(form, dict.fromkeys(LOOKUP_OUTCOMES, 0))
        self.lookup_calls[form][outcome] = self.lookup_calls[form].get(outcome, 0) + 1

    def _lookup(self, name: str, *args: str) -> str:
        """`threats` and `combos` by form (docs/dev/agent_lookups.md), every call counted per form and outcome. The
        old answers stay exactly as they were, switch on or off: bare `threats`, `threats <enemy unit>`, `combos
        <unit>`. With the switch on: `threats deck` the enemy's profile by class; `threats <own unit>` the class view
        of that unit this round, then its old answer; bare `threats` ends with one line naming `threats deck`.
        (2026-12-24) `combos sheet`, switch on or off: the seat's sheet (combos.py); bare `combos` the sheet while on
        (the old answer when there is none) and the game side's old answer (the active unit's verbs) while off, as
        before the plan rework (fix round, review drift #2: the 72 baseline games used it). The lookups read the last view the bridge rendered and the `deck enemy` answer: no other game query. An error is counted (trigger_failures, the
        form's `failed`) and answered as the switch off does."""
        old_err = re.compile(rf"^{re.escape(name)}: ")
        if name == "combos":
            sheet_form = bool(args) and str(args[0]).strip().lower() == "sheet" and len(args) == 1
            if args and not sheet_form:
                out = self._old_helper(name, *args)
                self._count_lookup("combos <unit>", "refused" if old_err.match(out) else "answered")
                return out
            form = "combos sheet" if sheet_form else "combos"
            if not sheet_form and not self.lookups:
                # bare `combos` with the lookups off: the game side's answer, exactly as before
                out = self._old_helper(name)
                self._count_lookup(form, "refused" if old_err.match(out) else "answered")
                return out
            # `combos sheet` (any seat), bare `combos` with the lookups on: the seat's sheet
            mod = _combos_module()
            try:
                text = mod.sheet(self.my_seeker) if mod is not None and self.my_seeker else None
            except Exception:  # the sheet's module never breaks a reply: counted, said plainly / the old answer
                self._trigger_failed("combos")
                self._count_lookup(form, "failed")
                return "combos sheet: the sheet could not be read here" if sheet_form else self._old_helper(name)
            if text:
                self._count_lookup(form, "answered")
                return str(text)
            if sheet_form:
                self._count_lookup(form, "refused")
                return "combos sheet: there is no sheet for your Seeker"
            out = self._old_helper(name)
            self._count_lookup(form, "refused" if old_err.match(out) else "answered")
            return out
        arg = str(args[0]).strip() if args else ""
        if not arg:
            out = self._old_helper(name, *args)
            self._count_lookup("threats", "refused" if old_err.match(out) else "answered")
            return out + ("\n" + THREATS_DECK_TAIL if self.lookups else "")
        uid = arg.upper()
        if arg.lower() == "deck":
            if not self.lookups:
                out = self._old_helper(name, *args)
                self._count_lookup("threats deck", "refused" if old_err.match(out) else "answered")
                return out
            return self._threats_deck()
        own = (self.units_now.get(uid) or {}).get("mine") or (uid.startswith("M") and uid in self.units_now)
        if not own:
            out = self._old_helper(name, *args)
            self._count_lookup("threats <enemy unit>", "refused" if old_err.match(out) else "answered")
            return out
        old = self._old_helper(name, uid)
        if not self.lookups:
            self._count_lookup("threats <own unit>", "refused" if old_err.match(old) else "answered")
            return old
        v = self.view_now
        threats = _lookup_module("threats")
        if threats is None or not isinstance(v, dict):
            self._count_lookup("threats <own unit>", "refused")
            return old
        self.lookup_seen.add((v.get("round"), uid))
        self.hint_pending.pop(("threats_lookup", uid), None)  # no pointer after the call (fix round, drift 2)
        try:
            text = threats.unit_text(uid, self._lookup_deck(v, self.cur), v)
        except Exception:  # the lookup never breaks a reply: counted, the old answer alone
            self._trigger_failed("threats")
            self._count_lookup("threats <own unit>", "failed")
            return old
        ok = text.startswith("THREATS to ") and "cannot be read" not in text
        self._count_lookup("threats <own unit>", "answered" if ok else "refused")
        return text + "\n" + old

    def _threats_deck(self) -> str:
        """`threats deck` (switch on): the enemy's profile by class from the last view and the `deck enemy` piles."""
        v = self.view_now
        threats = _lookup_module("threats")
        if threats is None:
            self._count_lookup("threats deck", "refused")
            return "threats deck: the lookup is not installed here; `deck enemy` lists the enemy's piles"
        if not isinstance(v, dict):
            self._count_lookup("threats deck", "refused")
            return "threats deck: no view has been read yet; call wait first"
        try:
            text = threats.profile_text(self._lookup_deck(v, self.cur), v)
        except Exception:  # the lookup never breaks a reply: counted
            self._trigger_failed("threats")
            self._count_lookup("threats deck", "failed")
            return "threats deck: the lookup failed here; `deck enemy` lists the enemy's piles"
        ok = text.startswith(threats.PROFILE_HEAD)
        self._count_lookup("threats deck", "answered" if ok else "refused")
        return text

    PLAN_USAGE = (
        "plan: `plan` (both plans) | `plan setup` + one field a line | `plan game` + one field a line | "
        "`plan amend <field>: <text>` | `plan rule <n>: <rule>` | `plan rule <n> off` | `plan help` | `plan material "
        "[mine|enemy|threats|table]` | `plan skip` (the table's planning step only)"
    )

    def plan_cmd(self, text: str = "") -> str:
        """`plan ...` (docs/dev/agent_game_plan.md): bare `plan` shows the book; `plan help` every form; `plan
        material [part]`; `plan skip` (the table's planning step); every other form (`plan setup ...`, `plan game ...`,
        `plan keep`, `plan amend <field>: <text>`, `plan rule <n>: <rule>`, `plan rule <n> off`) goes to the plan book
        (game_plan.PlanBook.apply), the same forms an act's leading steps take. Each event is a "plan" trail row."""
        if not self.plan_switch:
            return "plan: the game plan is off here"
        gp = _game_plan_module()
        if gp is None or self._book() is None:
            return "plan: the game plan is not installed here"
        t = str(text or "").strip()
        # the command's own word typed again ("plan setup ..." sent as the argument): read as the form
        t = re.sub(r"^plan\s+(?=(?:setup|game|keep|amend|rule|help|material|skip)\b)", "", t, flags=re.I)
        m = re.match(r"^(\S+)\s*(.*)$", t, re.S)
        verb, rest = (m.group(1).lower(), m.group(2)) if m else ("", "")
        where = self._plan_where()
        if not t:
            self.plan.reads += 1
            self.trail("plan", {"event": "read", **where}, "")
            return self.plan.text()
        if verb == "help" and not rest.strip():
            return gp.plan_help_full()
        if verb == "material":
            return self._plan_material(rest.strip().lower() or None)
        if verb == "skip" and not rest.strip():
            return self._plan_skip_step()
        if verb in ("write", "plan", "combos", "threats"):
            # the three parts of the plan before 2026-12-24
            return "plan: the three parts are gone; " + self.PLAN_USAGE[len("plan: ") :]
        return self._plan_apply(t)

    def _plan_ctx(self) -> dict:
        """What the plan book checks a write against (game_plan.PlanCtx): the deck lists (own, enemy, the four
        Seeker and Legacy cards; a list not known is None), the husks and the units on the table, and the copy
        check's sources (the handbook, the seat's DECKS.md section, its sheet)."""
        v = self.view_now if isinstance(self.view_now, dict) else {}
        lists = self._plan_lists() if v else {}
        units = v.get("units")
        husks = v.get("husks")
        key = self.my_seeker
        sheet = None
        mod = _combos_module()
        if mod is not None and key:
            try:
                sheet = mod.sheet(key)
            except Exception:  # counted, no sheet text for the copy check
                self._trigger_failed("combos")
        return {
            "lists": {
                k: lists.get(k)
                for k in ("own", "enemy", "own_seeker", "own_legacy", "enemy_seeker", "enemy_legacy")
                if lists
            },
            "husks": husks if isinstance(husks, list) and husks else None,
            "units": (
                {str(u["id"]): str(u.get("card")) for u in units if isinstance(u, dict) and u.get("id")}
                if isinstance(units, list)
                else None
            ),
            "handbook_text": _handbook_raw(),
            "guide_text": _deck_guide(key, self.guide_switch),
            "sheet_text": sheet,
        }

    def _plan_apply(self, text: str) -> str:
        """One plan form (the `plan` command's) on the plan book: its reply line (_plan_apply_ok)."""
        return self._plan_apply_ok(text)[1]

    def _plan_apply_ok(self, text: str, in_act: bool = False) -> tuple[bool, str]:
        """One plan form (the `plan` command's or, `in_act`, an act's leading step) on the plan book: (accepted, its
        reply line). A plan kind turned off (AGENT_BRIDGE_PLAN_PARTS) is refused; the round's facts go with a game plan
        (its snapshot). At the table's planning step a game plan waits for the setup plan or `plan skip` (fix round,
        review lua #3: the step's heading stays up until one of those ends it)."""
        gp = _game_plan_module()
        book = self._book()
        t = re.sub(r"^\s*plan\b\s*", "", str(text or ""), flags=re.I)
        where = self._plan_where()
        for kind, word in (("setup", "setup"), ("game", "game"), ("rules", "rule")):
            if kind not in self.plan_parts and re.match(rf"^\s*{word}\b", t, re.I):
                return False, f"plan {word}: not part of the game plan in this game"
        if (
            re.match(r"^\s*game\b", t, re.I)
            and isinstance(self.cur, dict)
            and self.cur.get("status") == "decision"
            and prompt_key(self.cur) == gp.STEP_TYPE
            and not book.complete()
        ):
            self.trail("plan", {"text": t[:2400], "stored": False, **where}, gp.SETUP_STEP_GAME)
            return False, gp.SETUP_STEP_GAME
        v = self.view_now if isinstance(self.view_now, dict) else None
        snap = gp.snapshot(v) if v and re.match(r"^\s*game\b", t, re.I) else None
        ctx = self._plan_ctx()
        if (
            isinstance(self.cur, dict)
            and self.cur.get("status") == "decision"
            and prompt_key(self.cur) == gp.STEP_TYPE
            and not book.complete()
        ):
            # S303 (M17): at the table's planning step a setup plan is never refused (what parses is stored, the rest
            # named); the table is held as before, until it is stored or skipped
            ctx["at_step"] = True
        try:
            ok, reply = book.apply(t, ctx, where["round"], where["decision"], snap=snap, in_act=in_act)
            if ok and v and book.game is not None and re.match(r"^\s*amend\s+win\b", t, re.I):
                # S303 (M1): a win amended to count on the deck end, with the live clock and lead not behind it
                line = gp.hold_line(book.game.fields.get("win"), gp.snapshot(v)) if hasattr(gp, "hold_line") else None
                if line:
                    reply += "\n" + line
        except Exception:  # the plan never breaks a call: counted, said plainly
            self._trigger_failed("game_plan")
            ok, reply = False, "plan: the plan could not be read here (nothing stored)"
        if ok and snap is not None and isinstance(where["round"], int) and book.check.get("round") != where["round"]:
            # a game plan written in this round: its first round check is the next round's
            book.check = {"round": where["round"], "shown_decision": None, "answered": "written"}
        self.trail("plan", {"text": t[:2400], "stored": bool(ok), **where}, reply)
        self._plan_flush()
        return ok, reply

    def _plan_skip_step(self) -> str:
        """(2026-12-23) `plan skip`: the table's planning step answered with its one option (the game starts without
        a setup plan); the reply is the act's (the next decision). The game plan is asked for at R1 deploy as ever."""
        gp = _game_plan_module()
        d = self.cur
        if not (isinstance(d, dict) and d.get("status") == "decision" and prompt_key(d) == gp.STEP_TYPE):
            return gp.STEP_NONE
        if self.plan.complete():
            return gp.SETUP_STEP_DONE_LINE  # the table was told: the step ends there
        opts = d.get("options") or []
        code = str(opts[0].get("code")) if opts and isinstance(opts[0], dict) else "1"
        self.trail("plan", {"event": "skip", **self._plan_where()}, "")
        # the game's first act is this answer: the setup plan's one stop is not said for it
        self.plan_stop_said = True
        self.plan.stops_said.add("setup")
        self._plan_skip = True
        try:
            return self.act([code])
        finally:
            self._plan_skip = False

    def _plan_material(self, part: str | None) -> str:
        """`plan material [part]`: both deck lists with card texts, the enemy's cards by effect (threats.py's classes
        over its whole starting list, printed copies), the table as the seat's view shows it now and, with the lessons
        on, a pointer to `lessons`. (2026-12-24) The Seeker's sheet is not in it: it is in the seat's first decision
        reply, and `combos` shows it. Before the seat's first decision nothing is read and nothing counted."""
        gp = _game_plan_module()
        if part not in (None, "mine", "enemy", "threats", "sheet", "table"):
            return self.PLAN_USAGE
        if not isinstance(self.view_now, dict) or not self.view_now:
            return "plan material: the game has not reached your first decision yet (call wait first)"
        if part == "sheet":
            return gp.SHEET_MOVED
        L = self._plan_lists()
        th = None
        if part in (None, "threats") and L["enemy"]:
            threats = _lookup_module("threats")
            if threats is not None:
                leg = (self.view_now.get("opp") or {}).get("legacy")
                try:
                    th = gp.cards_by_effect(threats, L["enemy"], leg, self.lookups)
                except Exception:  # the material never breaks: counted, the class lines left out
                    self._trigger_failed("game_plan")
        table = self._table_view_text() if part in (None, "table") else None
        self.plan.material_reads += 1
        self.trail("plan", {"event": "material", "part": part, **self._plan_where()}, "")
        return gp.material_text(
            own=L["own"],
            own_seeker=L["own_seeker"],
            own_legacy=L["own_legacy"],
            own_note=L["own_note"],
            enemy=L["enemy"],
            enemy_seeker=L["enemy_seeker"],
            enemy_legacy=L["enemy_legacy"],
            enemy_why=L["enemy_why"],
            threats_text=th,
            sheet=None,
            lessons=self.lessons_switch,
            part=part,
            table=table,
        )

    def _lesson_decks(self) -> tuple:
        """This game's two decks' fingerprints (game_plan.deck_fingerprint): the seat's own starting list only when it
        was read whole (Core._capture_own_list's plan_own_full; a list read after a card left, or the standard list a
        later connector falls back to, is not recorded); the enemy's public starting list (None when the game side
        gives none: an imported deck, a Seeker with no standard list). The game is asked through _plan_lists, which
        keeps the answer for the game; never before the seat's first decision, nor after a concede or stop when
        nothing was kept (the game side may be gone)."""
        gp = _game_plan_module()
        own = gp.deck_fingerprint(self.plan_own) if self.plan_own and self.plan_own_full else None
        if self._plan_lists_cache is None and (not self.view_now or self.ended is not None):
            return own, None
        return own, gp.deck_fingerprint(self._plan_lists()["enemy"])

    LESSONS_USAGE = (
        "lessons: `lessons` (the notes shown) | `lessons more [word]` (other notes) | `lessons write <text>` (a game "
        "report, optional) | `lessons help`"
    )

    def _game_over_for_lessons(self) -> dict | None:
        """{"outcome", "round"} once the game is over, conceded or stopped (its last reply or later), else None."""
        over = self.over if isinstance(self.over, dict) else None
        if over is None and (self.cur or {}).get("status") == "over":
            over = self._seat_result(self.cur)
        if over is None and isinstance(self.ended, dict):
            over = self.ended
        return over

    def lessons_cmd(self, text: str = "") -> str:
        """S298 (2026-12-25): the notes come from the mined store (notes_view.py), shown when the agent plans.
        `lessons` shows the notes shown so far again; `lessons more [word]` lists other notes (a lookup, never
        required); `lessons write <text>` stores a game report (any time, any length, kept in the game folder and
        beside the notes file, never shown to a playing agent); `lessons consolidate` is gone. Each call is a "lessons"
        trail row."""
        if not self.lessons_switch:
            return "lessons: the lessons are off here"
        nv = _notes_module()
        if nv is None:
            return "lessons: not installed here"
        t = str(text or "").strip()
        m = re.match(r"^(\S+)\s*(.*)$", t, re.S)
        verb, rest = (m.group(1).lower(), m.group(2).strip()) if m else ("", "")
        mine, enemy = self._my_key(), self._enemy_key()
        where = self._plan_where()
        snap = nv.snapshot()
        st = self.notes_state
        if not t or verb == "show":
            self.lessons_calls["read"] += 1
            self.trail("lessons", {"event": "read", **where, "shown": list(st["shown"])}, "")
            if snap is None:
                return "LESSONS: no notes file is set for this game (no notes)."
            notes = {n.get("id"): n for n in snap["store"].get("notes") or []}
            shown = [notes[i] for i in st["shown"] if i in notes]
            if not shown:
                return "LESSONS: no note was picked for this game yet; `lessons more` lists the others."
            return "\n".join(nv.block_lines(shown))
        if verb == "more":
            self.lessons_calls["read"] += 1
            live = nv.live_tags(self.view_now) if isinstance(self.view_now, dict) else set()
            eff = self._notes_effects(nv) if snap is not None else []
            out = nv.more_text(snap, mine, enemy, eff, live, rest or None, st["shown"])
            self.trail("lessons", {"event": "more", **where, "word": rest or None}, "")
            return out
        if verb == "help" and not rest:
            return _game_plan_module().LESSONS_HELP.strip()  # the whole text (the handbook has the short one)
        if verb == "consolidate":
            return (
                "lessons consolidate: no longer used: the notes are mined offline from the game records; nothing "
                "changed"
            )
        if verb != "write":
            return self.LESSONS_USAGE
        if not rest:
            self.lessons_calls["refused"] += 1
            return "lessons write: nothing to store (`lessons write <text>`)"
        over = self._game_over_for_lessons()
        meta = {
            "seat": self.seat,
            "seeker": mine,
            "enemy": enemy,
            "round": where.get("round"),
            "over": bool(over),
            "game": str(self.game_dir) if self.game_dir else None,
            "notes": (snap or {}).get("sha"),
        }
        paths = nv.write_report(rest, self.game_dir, meta, (snap or {}).get("path"))
        self.lessons_calls["written"] += 1
        self.trail("lessons", {"event": "report", **where, "text": rest, "stored": bool(paths)}, "")
        return "lessons write: report stored for the offline review (never shown to a playing agent)"

    KP_FOOTER = re.compile(r"^\s*(?:NOT COUNTED in the cumulative kill:|\(each step by reach's checks)")

    def _kill_plan_text(self, text: str) -> str:
        """Round 13 (review10a/b/d efficiency): the kill plan's two fixed footer lines (what the chance leaves out, how
        the steps are judged) the first time a game; a plan with no attacker never needs them (it has no chance)."""
        lines = str(text).splitlines()
        foot = [ln for ln in lines if self.KP_FOOTER.match(ln)]
        if not foot:
            return str(text)
        rest = "\n".join(ln for ln in lines if not self.KP_FOOTER.match(ln))
        if any("none of your units can attack it" in ln for ln in lines):
            return rest
        if not self.kp_footer:
            self.kp_footer = True
            return str(text)
        return rest + "\n  (NOT COUNTED and how steps are judged: as in your first kill plan this game)"

    def deck(self) -> str:
        """Round 12b (review9 B5): this seat's own remaining deck as a sorted multiset (the order is never shown),
        from the game side's `deck` query (built for the requesting seat only)."""
        try:
            q = self.adapter.query("deck")
        except (BadValue, ValueError, KeyError):
            q = {}
        cards = q.get("cards") if isinstance(q, dict) else None
        if not isinstance(cards, list) or (not cards and q.get("size") is None):
            why = q.get("error") if isinstance(q, dict) and q.get("error") else "the game side has no 'deck' query"
            return f"deck: not available ({why})"
        try:
            self._note_own_deck(cards)
        except Exception:  # the hint's reader never breaks the reply
            self._trigger_failed("melee_vs_ranged")
        count: dict = {}
        info: dict = {}
        for c in cards:
            if isinstance(c, dict):
                name = str(c.get("card") or c.get("name") or "?")
                count[name] = count.get(name, 0) + int(c.get("n") or 1)
                if c.get("type") is not None:
                    info[name] = (
                        f" ({c.get('type')}" + (f", {_num(c['cost'])}" if c.get("cost") is not None else "") + ")"
                    )
            else:
                count[str(c)] = count.get(str(c), 0) + 1
        total = sum(count.values())
        body = "; ".join(
            (f"{count[k]}x " if count[k] > 1 else "") + k + info.get(k, "") for k in sorted(count, key=str.lower)
        )
        return f"YOUR DECK ({total} cards; sorted by name, the order is hidden): " + (body or "empty")

    def enemy_deck(self) -> str:
        """Round 13 (ruling 24, 2026-11-21): the enemy Seeker's STANDARD deck list (a printed, public list: what the
        deck was built from, never what is left, its order or the hand), from the game side's `deck` query with
        name "enemy"; "not available" for a custom deck or when the game side does not answer it."""
        try:
            q = self.adapter.query("deck", name="enemy")
        except (BadValue, ValueError, KeyError):
            q = {}
        if isinstance(q, dict) and q.get("piles") and isinstance(q.get("text"), str) and q["text"]:
            # S265: the Lua side's pile-aware answer (still to come, its discard and banish piles, the discard reuse
            # notes), built from the enemy's public zones; one renderer, the Lua one (its structured fields ride along)
            return q["text"]
        cards = q.get("cards") if isinstance(q, dict) else None
        if not isinstance(cards, list) or not cards:
            why = q.get("error") if isinstance(q, dict) and q.get("error") else "the game side has no enemy deck list"
            return f"enemy deck: not available ({why})"
        count: dict = {}
        info: dict = {}
        for c in cards:
            name = str(c.get("card") or c.get("name") or "?") if isinstance(c, dict) else str(c)
            count[name] = count.get(name, 0) + (int(c.get("n") or 1) if isinstance(c, dict) else 1)
            if isinstance(c, dict) and c.get("type") is not None:
                info[name] = f" ({c.get('type')}" + (f", {_num(c['cost'])}" if c.get("cost") is not None else "") + ")"
        who = f" {q['seeker']}" if q.get("seeker") else ""
        body = "; ".join(
            (f"{count[k]}x " if count[k] > 1 else "") + k + info.get(k, "") for k in sorted(count, key=str.lower)
        )
        return (
            f"ENEMY DECK LIST (the standard{who} deck as printed, {sum(count.values())} cards: what it was built "
            f"from, not what is left, its order or its hand): {body}"
        )

    @staticmethod
    def _free_hits(codes) -> str:
        """Round 12e: an engaged unit's move or charge away draws a free hit from each of `codes` first (rules 6.6:
        the Lua side's AB.leave_hits, unit codes), as a short tail; "" when none."""
        cs = [str(c) for c in codes] if isinstance(codes, list) else []
        return f" [leaving draws free hits: {', '.join(cs)}]" if cs else ""

    def _own_hit(self, o: dict) -> str | None:
        """Round 14 (review11c V4): the seat's relic carriers and Seeker a target option hits (the option's `hits_own`
        ids or {id, hp, damage} when the game side sends them, else its label's "(hits your own units too: M3, M5)"),
        with their hp from the last view; None when it hits neither."""
        ids = []
        for x in o.get("hits_own") or []:
            ids.append(str(x.get("id") if isinstance(x, dict) else x).upper())
        if not ids:
            m = re.search(r"hits your own units too: ([^)]*)\)", str(o.get("label") or ""))
            ids = [x.strip().upper() for x in m.group(1).split(",")] if m else []
        t = str(o.get("target") or "").upper()
        if ids and t.startswith("M"):
            ids.append(t)  # an area cast centred on its own ally (Corpse Explosion): that ally too
        out = []
        for uid in dict.fromkeys(ids):
            u = self.units_now.get(uid) or {}
            tags = [w for k, w in (("carrier", "RELIC carrier"), ("seeker", "SEEKER")) if u.get(k)]
            if tags:
                out.append(f"{uid} ({', '.join(tags)}, hp {_num(u.get('hp'))})")
        return ", ".join(out) or None

    def _blocker_note(self, why) -> str:
        """Round 14 (review11d Q20): a path blocked by the seat's own unit that has activated this round says it stays
        there (the last view: exhausted, not active)."""
        txt = str(why)
        m = re.search(r"blocked by (M\d+)", txt)
        u = self.units_now.get(m.group(1)) if m else None
        if u and u.get("exhausted") and not u.get("active"):
            txt += f"; {m.group(1)} has activated: it stays there this round"
        return txt

    def reach(self, unit: str | None = None) -> str:
        """Round 17 (J1): reach, with no Lua table address in the reply (scrub)."""
        return scrub(self._reach(unit))

    def _reach(self, unit: str | None = None) -> str:
        unit = (unit or (self.cur or {}).get("unit") or "").upper()
        q = self.adapter.query("reach", unit=unit)
        if q.get("error"):
            return f"reach: {q['error']}"
        lines = [
            f"REACH {unit} ("
            + ("not active: as if activated now, 2 AP" if q.get("as_if") else f"ap left {_num(q.get('ap'))}")
            + "):"
        ]
        rows = [r for r in q.get("reach") or [] if isinstance(r, dict)]
        # S189 (item 3): an own unit's moves this activation, its attacks' damage and kill chance on each enemy (the
        # GAINS reading) and its AP skills with their costs (the Lua side's `look`)
        look = q.get("look") if isinstance(q.get("look"), dict) else None
        shots = (look or {}).get("shots") if isinstance((look or {}).get("shots"), dict) else {}
        if look:
            if look.get("stationary"):
                lines.append("  moves: none (no SPD: it never moves)")
            else:
                n = int(look.get("moves") or 0)
                sp = look.get("spd") or 0
                lines.append(f'  moves: {n} left, up to {_num(sp)}" each' + (" (1 AP each)" if n else ""))
        noatt = re.compile(r"no melee stats|no ranged capability|no attack")
        if rows and all(
            not r.get("now") and not r.get("after_move") and not r.get("charge") and noatt.search(str(r.get("why")))
            for r in rows
        ):
            # round 16 (review13a E15(7): seven rows of "cannot charge: unit has no melee stats"): one line, then
            # only what each enemy can do to it
            why = noatt.search(str(rows[0].get("why"))).group(0)
            lines.append(
                f"  no attack on any enemy ({why}); distances: "
                + ", ".join(f'{r["id"]} {_num(r.get("rim"))}"' for r in rows)
            )
            thr = [r["id"] for r in rows if r.get("threatens")]
            if thr:
                lines.append(f"  can reach it next activation: {', '.join(thr)}")
            for r in rows:
                if r.get("threatens_with"):
                    lines.append(f"  {r['id']}: COULD reach it with a public effect: {_join(r['threatens_with'])}")
            rows = []
        for r in rows:
            s = f'  {r["id"]} {_num(r.get("rim"))}": '
            if r.get("now"):
                s += f"attack now ({r['now']})"
            else:
                s += f"not now ({self._blocker_note(r.get('why'))})"
                if r.get("after_move"):
                    m = r["after_move"]
                    dl = m.get("dash") if isinstance(m.get("dash"), dict) else None
                    # (live_setup_g1, fault 4b) the free (Dash) leg first, then the paid move whose inches are shown:
                    # said, so the spot is not read as one move of those inches from where the unit stands
                    s += (
                        f"; after the free move (Dash) to ({_num(dl.get('x'))},{_num(dl.get('z'))}), then a move"
                        if dl and dl.get("x") is not None
                        else "; after a move"
                    )
                    s += f' to ({_num(m["x"])},{_num(m["z"])}) [{_num(m.get("move"))}"]: {m.get("attack_type")} attack'
                    s += Core._free_hits(m.get("free_hits"))
                    if m.get("hazard"):
                        s += f" (the path crosses Hazardous {m['hazard']})"
                    # round 9 (review6 items 7, 8): facts at that spot, the same checks a move step stops on
                    if m.get("engaged"):
                        s += f" (it would end engaged with {_join(m['engaged'])}: a free hit each when it leaves)"
                    if m.get("overwatch"):
                        s += " (OVERWATCH there: " + "; ".join(m["overwatch"]) + ")"
                elif r.get("after_move_why"):
                    s += f"; {r['after_move_why']}"
            if r.get("charge"):
                s += "; charge" + Core._free_hits(r.get("charge_free_hits"))
                if r.get("charge_overwatch"):
                    s += " (OVERWATCH at the landing: " + "; ".join(r["charge_overwatch"]) + ")"
            elif r.get("charge_why") and str(r["charge_why"]) not in s:
                # round 18 (review15c S5: read as the shot being blocked): the refusal is the charge's
                cw = str(r["charge_why"])
                s += f"; {cw}" if cw.lower().startswith("no charge") else f"; no charge: {cw}"
            sh = shots.get(r["id"]) if isinstance(shots.get(r["id"]), dict) else None
            if sh:
                via = {"charge": " by charge", "move": " after a move"}.get(str(sh.get("via")), "")
                s += (
                    f"; its attacks this activation{via}: {sh.get('kind')} x{_num(sh.get('n'))}, "
                    f"mean {_num(sh.get('mean'))} dmg, kill {_num(sh.get('kill'))}%"
                ) + _doomed_words(dict(sh, target=r["id"]))
            if r.get("threatens"):
                s += "; it can reach you next activation"
            if r.get("threatens_with"):
                s += f"; COULD reach you with a public effect: {_join(r['threatens_with'])}"
            lines.append(s)
        for h in q.get("husks") or []:
            s = f"  {h['id']} {_num(h.get('rim'))}\": "
            if h.get("now"):
                s += "you can claim it at the end phase from here"
            else:
                s += f"no claim from here ({h.get('why')})"
                m = h.get("after_move")
                if m:
                    s += f"; a move to ({_num(m['x'])},{_num(m['z'])}) leaves it {_num(m.get('rim'))}\" away" + (
                        " (in claim range)" if m.get("in_range") else ""
                    )
                    if (
                        not m.get("in_range")
                        and _number(m.get("rim"))
                        and _number(h.get("rim"))
                        and m["rim"] >= h["rim"]
                    ):
                        # S315 (triage6 H5b, g004p2: "leaves it 8.4\" away" from 5.3"): the route bends round what
                        # is in the way, so that move point is no nearer in a straight line
                        s += " (no nearer in a straight line: the route bends round what is in the way)"
                tr = h.get("this_round")
                if tr:
                    # Griza run 4 (item 10, l4p s22 L150: "(via (-2.1,1.9))", 6.5" from a unit of SPD 5): the point is
                    # where the LAST move ends (the Lua AB.reach_spot's last leg), on a route round what is in the
                    # way; a `first` point (the first leg's end) is said when the view sends one
                    end = f"({_num(tr.get('x'))},{_num(tr.get('z'))})"
                    f1 = tr.get("first") if isinstance(tr.get("first"), dict) else None
                    # faults7 #56 (Londriel b1i_s9 #32: the first leg ended in Hazardous 3, unsaid): the Lua `hazard`
                    hz = f1.get("hazard") if f1 else None
                    hz_s = f" [ends in Hazardous {_num(hz)}]" if _number(hz) and hz else ""
                    s += f"; in claim range this round with {tr.get('moves')} moves (" + (
                        f"first move to ({_num(f1.get('x'))},{_num(f1.get('z'))}){hz_s}, the last ends at {end})"
                        if f1
                        else f"the last move ends at {end}: not a point for the first move)"
                    )
                if h.get("could_with"):
                    s += f"; COULD with a public effect: {_join(h['could_with'])}"
            hk_ = str(h.get("id") or "").lower()
            er_ = getattr(self, "husk_enemy_rim", {}).get(hk_)
            known_ = hk_ in getattr(self, "husk_enemy_known", set())
            if hk_ in getattr(self, "husk_enemy_within", set()) or (not known_ and _number(er_) and er_ <= 0.95):
                # S317 (triage7 B13b, g013p1 l29): the CLAIM RANGE line's fact (_husk_short_lines' predicate) here too
                s += f'; an enemy is within 1" of {h["id"]} now: a claim needs it gone'
            lines.append(s)
        sk = [x for x in (look or {}).get("skills") or [] if isinstance(x, dict) and x.get("name")]
        if sk:
            lines.append(
                "  AP skills: "
                + ", ".join(
                    f"{x['name']} {_num(x.get('ap'))} AP" + (" (not usable now)" if x.get("now") is False else "")
                    for x in sk
                )
            )
        return "\n".join(lines)

    def state(self, detail: str = "full") -> str:
        """Round 17 (J1): state, with no Lua table address in the reply (scrub)."""
        return scrub(self._state(detail))

    def _state(self, detail: str = "full") -> str:
        if detail == "deck":
            # round 12b: `deck` (CLI) / the MCP `deck` tool come in as state detail "deck" (no new session function)
            return self.deck()
        if detail == "deck enemy":
            return self.enemy_deck()
        if detail == "events":
            # faults of runs 10-11 (5a): every line of the last EVENTS block, those it left out included
            if not self.events_all:
                return "EVENTS: none shown yet"
            return "EVENTS (the whole of the last EVENTS block shown):\n" + "\n".join(
                "  " + you_words(str(e), self.seat) for e in self.events_all
            )
        if self.cur is None:
            self.cur = self.adapter.decision(1.0)
        if str(detail).rstrip("!") == "terrain":
            # round 15 (review12b / 12d efficiency: the TERRAIN block, about 2K, in every 'state full'): on request
            tl = self._terrain_lines(self._view(None, full=True))
            self.terrain_game = self.terrain_game or bool(tl)
            return "\n".join(tl) if tl else "TERRAIN: none placed"
        force = str(detail).endswith("!")
        v_full = str(detail).rstrip("!") == "full"
        if v_full:
            self.last = {}
            self._nr_said = {}  # S275: a full view carries the no-roll tails again
            # round 15: the terrain never changes after setup: a full state lists it once a game ('state full!'
            # or 'state terrain' again)
            self.terrain_shown = bool(self.terrain_game and not force)
        text = self._render(self.cur, v_full, asked=True)
        if v_full:
            # round 13 (review10b: 7 back-to-back identical 'state full' pairs): the same text again is one line
            key = ((self.cur or {}).get("id"), text)
            if not force and self.last_full == key:
                return (
                    "STATE unchanged since your last 'state full'"
                    # round 16 (review13d H13(4): "(decision #None)" while waiting)
                    + (f" (decision #{self._shown_no(self.cur)})" if key[0] is not None else " (no decision pending)")
                    + ": nothing new to show "
                    "('state full!' sends it all again)"
                )
            self.last_full = key
            self.sizes["full"].append(tokens(text))
        return text

    def _card_text(self, name: str) -> str | None:
        try:
            c = self.adapter.query("card", name=name)
        except (BadValue, ValueError):
            c = {}
        if c.get("text") or c.get("stats"):
            # round 10 (review7 c8): a unit card's printed stats beside its text
            stats = f" [printed stats: {c['stats']}]" if c.get("stats") else ""
            rank = f", {c['rank']}" if c.get("rank") and c.get("stats") else ""
            return f"{c['name']} ({c.get('type')}{rank}, cost {c.get('cost')}){stats}: {c.get('text') or ''}"
        return None

    def _with_skills(self, got: str) -> str:
        """Round 14 (review11a Y14: 'rules Horned Helmet' named its skills only, then one call per skill): each skill a
        card text lists ("[skills: Knockback 4, Power]") with its own text, from the same card query."""
        m = re.search(r"\[skills: ([^\]]+)\]", got)
        # round 15 (item 6): the Lua card op already appends " | SKILLS: <name>: <text> | ..." (round 14 Y14, Lua
        # side): querying each skill again printed every text twice
        if not m or "SKILLS:" in got:
            return got
        extra = []
        for sk in [x.strip() for x in m.group(1).split(",") if x.strip()][:5]:
            name = re.sub(r"\s+\d+$", "", sk)
            if name.lower() == got.split(" (", 1)[0].strip().lower():
                continue
            try:
                c = self.adapter.query("card", name=name)
            except (BadValue, ValueError):
                c = {}
            t = str((c or {}).get("text") or "").strip()
            # round 15 (item 0, test_r10): a reply that is another card (the parent itself, or a lookup that fell
            # back to it) is not this skill's text: never print the parent's text again under a skill's name
            cname = str((c or {}).get("name") or "").strip().lower()
            if cname and cname != name.lower():
                continue
            if t and t not in got:
                extra.append(f"  {sk}: {t}")
        return got + ("\n" + "\n".join(extra) if extra else "")

    def rules(self, topic: str = "") -> str:
        if not topic:
            return rules_text(topic)
        got = self._card_text(topic)
        if got:
            return self._with_skills(got)
        # Griza run 4 (item 19): the name without its apostrophes ('rules Martyrs Vexillum') is the printed name
        bare = topic.strip().lower().replace("'", "")
        same = [n for n in known_names() if "'" in n and n.lower().replace("'", "") == bare]
        if len(same) == 1:
            got = self._card_text(same[0])
            if got:
                return self._with_skills(got)
        # round 11 (review8 B10): the start of a name ('rules Runefold'): one name gives its text, several are listed
        hits = [n for n in names_starting(topic) if n.lower() != topic.strip().lower()]
        if len(hits) == 1:
            got = self._card_text(hits[0])
            if got:
                return self._with_skills(got)
        text = rules_text(topic)
        if len(hits) > 1:
            shown = hits[:12]
            names = (
                f"{topic.strip()!r} is the start of several names: {', '.join(shown)}"
                + (f" (+{len(hits) - len(shown)} more)" if len(hits) > len(shown) else "")
                + "; call rules with one of them for its text"
            )
            return names if text.startswith("No rule section mentions") else names + "\n" + text
        return text

    def handbook(self, seeker: str | None = None) -> str:
        return handbook_text(seeker, **seat_handbook_kw(self))

    def summary(self) -> dict:
        def mean(xs):
            return round(sum(xs) / len(xs), 1) if xs else None

        return {
            **self.stats,
            # fix round 4 (b3p_s5: "about 45 act calls by my count; summary reports 86"; the trail holds 86 `act`
            # rows): what the counters count
            "counts": "acts = act calls (every plan sent, a one-step answer included); steps = answers those plans "
            "sent; wakeups = decisions shown to you; auto_answers = prompts answered without you (orders, one option)",
            "full_view_tokens_mean": mean(self.sizes["full"]),
            "full_view_tokens_max": max(self.sizes["full"], default=None),
            "update_tokens_mean": mean(self.sizes["update"]),
            "act_reply_tokens_mean": mean(self.sizes["act"]),
            "act_reply_tokens_max": max(self.sizes["act"], default=None),
            "wakeups_by_type": dict(sorted(self.by_type.items(), key=lambda t: -t[1])),
            "auto_by_type": self.auto_by_type,
            "over": self.over,
            # the strategy layer's and the LOW HEALTH fact's triggers that raised (name -> count): a broken trigger
            # shows here, never in a reply
            "trigger_failures": dict(self.trigger_failures),
            # per hint, the lines shown this game (docs/dev/agent_hints.md)
            "hints": dict(self.hint_counts),
            "hints_by_kind": {k: self.hint_kind_counts.get(k, 0) for k in HINT_KINDS},
            "hints_total": sum(self.hint_counts.values()),
            # which layers ran: the general hints (off only by AGENT_BRIDGE_HINTS_OFF=general) and the per-Seeker layer
            # (round card, handbook notes, per-Seeker hints: off unless AGENT_BRIDGE_STRATEGY=1 / `serve --strategy`)
            "layers": self._layers(),
            # the lookups (docs/dev/agent_lookups.md): the calls per form this game and the pointer lines shown
            "lookup_calls": {
                **{f: dict(c) for f, c in self.lookup_calls.items()},
                "pointer_shown": self.hint_counts.get("threats_lookup", 0),
            },
            # the game plan and the lessons (docs/dev/agent_game_plan.md): only while their switch is on
            **(
                {
                    "game_plan": {
                        **self._book().summary(),
                        "first_act_stopped": self.plan_first_stop,
                        "parts": sorted(self.plan_parts),
                    }
                }
                if self._book() is not None
                else {}
            ),
            **({"lessons": dict(self.lessons_calls)} if self.lessons_switch else {}),
            **({"notes": self._notes_summary()} if self.lessons_switch else {}),
        }

    def _layers(self) -> dict:
        """Fix round 5 (review s4 F9): which layers run, from what runs (not from the switches alone): the general
        hints (true while at least one runs; the ones turned off by name listed); the per-Seeker layer (the switch on
        AND this seat's Seeker has a STRATEGY entry: its round card, notes, hints) and, of it, the per-Seeker hints
        that run (AGENT_BRIDGE_HINTS_OFF may turn them off while the round card stays)."""
        active = self._hints_active()
        off = hints_off()
        on = bool(self.strategy) and strategy_of(self.my_seeker) is not None
        return {
            "general_hints": any(ALL_HINTS[n].group == "general" for n in active),
            # (the lookups' pointer is not "off" while the lookups are: it belongs to them)
            "general_hints_off": sorted(
                [
                    n
                    for n, h in ALL_HINTS.items()
                    if h.group == "general" and n not in active and not (n in LOOKUP_HINTS and not self.lookups)
                ]
                + [n for n, h in ORIENTATION_HINT_ROWS.items() if h.group == "general" and (n in off or h.group in off)]
            ),
            "seeker_layer": on,
            "seeker_hints": sorted(n for n in active if ALL_HINTS[n].group == "seeker") if on else [],
            "hints_off": sorted(off),
            "lookups": bool(self.lookups),
        }

    def stop(self) -> str:
        self.adapter.stop()
        return "stopped"
