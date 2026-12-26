"""Plan rules (spec 2.4 of the game plan rework): the short checkable lines of a game plan (`rule: carriers no lone
charge`), parsed into a `Rule` and checked against the facts of one step as it is sent.

S296 (2026-12-25, the owner: the plan is to improve how the agent plays, never to hinder it): the rules are
ADVISORY. A breach never stops a step: the step is sent and the reply carries one reminder line (`reminder_text`), at
most once per rule per round (`Nudges.remind`).

Pure: no import of core.py, no query of the game. core.py builds the facts of a step (a `StepFacts` dict, below) from
what it has at that step, calls `check(rule, facts, view)` for every rule of the plan, and asks a `Nudges` whether
the breach is the rule's first this round (the one reminded of).

THE NINE FORMS (case-insensitive; inches as `"`, `in` or `inches`):

    1 keep <N> echo [until R<n>] [while <enemy> stands]   echo now - cost + refund < N (off from round n on; off while
                                                           the enemy named is not on the board; never on a cast out of
                                                           turn or in a swift window, or of a card in `echo_cards`)
    2 <who> hp >= <N>                                      a step that takes an own unit's hp below N
    3 <who> no lone charge [<N>"]                          a charge (or a melee 'move to reach') landing with no other own
                                                           unit within N" (default 3")
    4 <who> out of reach of <enemy | any>                  a landing the enemy named can attack this round, its kill
                                                           figure REACH_KILL_MIN% or more (none: nothing said)
    5 <who> risk below <N>%                                a landing whose kill chance (this round, the next one too while
                                                           one is played) is N% or more
    6 <who> within <N>" of <M-code | own card | ally>      a landing farther than N" from the nearest such unit
    7 focus <enemy> [with <who>]                           RETIRED (S318): still parsed for a stored plan, never checked;
                                                           a new write refuses it (RETIRED_FORMS)
    8 bid at most <N>                                      a bid card costing more than N (setup and initiative bids)
    9 claim with <who>                                     a relic claimed by another unit while an option claims with <who>
                                                           at the same husk (a husk gives one claim)

<who> (own side): an M-code, `Seeker`, `carrier` / `carriers` (own units carrying a relic at the step), `all`, or an own
card name (every unit of that card). <enemy>: an E-code, an enemy card name (a part of it is enough: `Alekia`,
`Polinore`), `Seeker` (theirs), `any` (form 4 only). Card names resolve to codes at check time, so a rule can be
written before deployment; a subject or target with no unit on the board makes the rule inert (`describe` says so).

STEP FACTS (the `facts` dict core builds per step; every key optional unless a form needs it):

    kind         str    the step kind: "stage" (deploy_select), "place" (deploy_place), "item" (an item / equip),
                        "cast" (a spell or swift, any window), "paid_skill" (a skill that costs echo: NOT built by
                        core; the one such skill, Fervor, takes its echo at its own amount prompt after the skill
                        step, and the menu's skill option carries no cost, so form 1 cannot see it), "sacrifice"
                        (soul_sacrifice), "self_damage" (an own-target damage amount), "move" (move, move toward,
                        shift, move to reach), "charge" (a charge row or 'charge E?'), "attack" (an attack, charge,
                        skill or cast on an enemy: form 7's "another target"), "activation" (the first step of an
                        activation plan; core no longer builds it), "end" ('end' / 'end all', and a step that spends
                        the unit's last AP: form 7), "bid" (setup_bid,
                        initiative_bid_*), "claim" (relic_claim). Each form reads only the kinds in KINDS (form 2:
                        any kind with hp_change).
    step         str    the step as typed (for the texts).                                       all forms
    step_no      int    the step's number in the act.                                            the stop text
    round        int    the round now.                                                           form 1 (until)
    out_of_turn  bool   a window in the enemy's activation (a swift): only form 1 is checked, and
                        it spares a cast.                                                        all forms
    swift        bool   a cast in a swift (reaction) window, in turn or not: form 1 spares it.  form 1
    echo_cards   list   the cards the plan's `echo:` field keeps echo for: form 1 spares them.  form 1
    refund       int|True  the echo the step gives back (True: some, of unknown size: form 1 then
                        says nothing).                                                           form 1
    unit         str    the own unit acting / moving / claiming (an M-code); None for a unit
                        being placed.                                                            forms 2-7, 9
    card         str    the card staged / placed / cast / bid / claimed.                         forms 1, 4-6, 8, 9
    seeker       bool   the unit being placed is the Seeker (place only).                        forms 4-6
    carriers     list   the own relic carriers at the step, when the view's `carrier` flags are
                        not current (a claim this step).                                         <who> carriers
    what         str    the words for the step in a form 1 text ("stage Warden's Lancer").       form 1
    echo         int    the seat's echo now.                                                     form 1
    cost         int    the echo the step costs (its option label "(3)" or "cost 5", modifiers
                        in); for a bid, the bid card's cost (None for 'pass').                  forms 1, 8
    hp_change    dict   {M-code: [hp before, hp after]} for each own unit the step damages (a
                        soul_sacrifice label, a self-damage amount, Hazardous damage on a path). form 2
    x, z         float  the landing (move, charge, place).                                       forms 3-6
    target       str    the E-code a charge row or step names.                                   (texts)
    melee_landing bool  a 'move to reach' whose landing is for a melee attack (a charge always
                        is one).                                                                 form 3
    exposed      list   the enemies that can attack the landing this round, as the Lua
                        `exposed` gives them ("E2", "E4, E6 COULD with Graft (E4)", "E3/E5 with
                        X"); for a place, check_place `reach`. COULD entries count as "only with
                        a card" and do not break a rule.                                         form 4
    exposure     dict|str  the landing's EXPOSURE ({text, no_next_round, kill_now, kill_next}
                        or its text).                                                            form 5
    stops        list   a menu row's `stops` ({kind, text}); an exposure entry's text is read
                        when `exposure` is absent.                                               form 5
    kill_now, kill_next  number  whole percent (the Lua rule_facts / exposure figures); when
                        absent they are parsed from the exposure text (kill_figures).            form 5
    no_next_round bool  no next round is played (the deciding Refresh comes first).             form 5
    allies       dict   {M-code: inches rim to rim} from the landing to each other own unit (the
                        Lua op rule_facts `allies`). Absent: the view's positions, centre to
                        centre, are used and the text says so.                                   forms 3, 6
    allies_within dict  rule_facts `allies_within` (the engine's own is_within, line of effect
                        in) for `within` inches.                                                 form 3
    within       number the inches rule_facts was asked with.                                    form 3
    plan         list   the act's steps of this activation (form 7 reads up to its 'end').      form 7
    offers       list   attacks on enemies the acting / ending units have now: menu options
                        ({unit, target, code, label, kind}) and BEST SHOTS rows ({unit, target,
                        via, kind, hit, mean, kill, shot: True}); offers_from() builds them.     form 7
    ending       list   the units an 'end' / 'end all' ends.                                     form 7
    husk         str    the husk the claim is made at.                                           form 9
    claim_options list  the relic_claim options as {code, unit, card, husk}.                     form 9

The `view` is the Lua view (a dict with `units`: {id, card, mine, carrier, seeker, x, z, ...}) or core's `units_now`
({id: unit}).

The helpers stage_facts, sacrifice_facts, move_facts, charge_facts, activation_facts, end_facts, bid_facts and
claim_facts build these dicts from the recorded shapes (an option, a toward / check_move / rule_facts reply, a menu
row).
"""

from __future__ import annotations

import math
import re
from dataclasses import dataclass, field

FORM_NAMES = {
    1: "keep_echo",
    2: "hp_floor",
    3: "no_lone_charge",
    4: "out_of_reach",
    5: "risk_below",
    6: "within",
    7: "focus",
    8: "bid_at_most",
    9: "claim_with",
}
SYNTAX = {
    1: "keep <N> echo [until R<n>] [while <enemy> stands]",
    2: "<who> hp >= <N>",
    3: '<who> no lone charge [<N>"]',
    4: "<who> out of reach of <enemy>",
    5: "<who> risk below <N>%",
    6: '<who> within <N>" of <ally>',
    7: "focus <enemy> [with <who>]",
    8: "bid at most <N>",
    9: "claim with <who>",
}
FORMS_LINE = (
    "keep <N> echo | <who> hp >= <N> | <who> no lone charge | <who> out of reach of <enemy> | <who> risk below <N>% | "
    '<who> within <N>" of <ally> | bid at most <N> | claim with <who>'
)
# S318 (fix round 7, why7: `focus <enemy>` reminders were ignored every time and pushed toward forced charges into
# losses): the forms no longer offered. A stored plan's rule of such a form still parses (parse) and is never checked
# (check: None, so it reminds of nothing); a new write refuses it (RETIRED_TEXT, game_plan.GamePlan.parse_rule)
RETIRED_FORMS = frozenset((7,))
RETIRED_TEXT = {7: "the focus <enemy> rule is retired (it reminds of nothing); name the enemy in targets: instead"}
MAX_RULES = 5
DEFAULT_LONE = 3
REACH_KILL_MIN = 30  # S296: form 4 says a reach only with a kill figure of this many % or more
STAGE_FREE_BEFORE = 3  # S303: form 1 with no `until` says nothing on a stage before this round


def once_a_game(rule, seekers=()) -> bool:
    """S303 (M9): a rule reminded at most once a game, not once a round: the Seeker kept out of reach (form 4 whose
    subject is `Seeker`, or a Seeker card of `seekers`). There is no reliable data on which Seekers are their deck's
    main attackers, so the help suggests no such rule; one the agent writes still reminds, once a game."""
    if not isinstance(rule, Rule) or rule.form != 4:
        return False
    s = str(rule.subject or "").strip()
    return s.lower() == "seeker" or any(card_matches(s, c) for c in seekers or ())


# the step kinds each form is checked at (form 2 reads any kind with hp_change)
KINDS = {
    1: frozenset(("stage", "cast", "item", "paid_skill")),
    3: frozenset(("charge", "move")),
    4: frozenset(("move", "charge", "place")),
    5: frozenset(("move", "charge", "place")),
    6: frozenset(("move", "charge", "place")),
    7: frozenset(("activation", "end")),
    8: frozenset(("bid",)),
    9: frozenset(("claim",)),
}

_IN = r'(?:"|in(?:ch(?:es)?)?\b)'
_NUM = r"(\d+(?:\.\d+)?)"
_RX = [
    (1, re.compile(r"^keep\s+(\d+)\s+echo(?:\s+until\s+r(\d+))?(?:\s+while\s+(.+?)\s+stands)?$", re.I)),
    (7, re.compile(r"^focus\s+(.+?)(?:\s+with\s+(.+))?$", re.I)),
    (8, re.compile(r"^bid\s+(?:at\s+most|max)\s+(\d+)$", re.I)),
    (9, re.compile(r"^claim\s+with\s+(.+)$", re.I)),
    (3, re.compile(rf"^(.+?)\s+no\s+lone\s+charges?(?:\s+{_NUM}\s*{_IN}?)?$", re.I)),
    (4, re.compile(r"^(.+?)\s+out\s+of\s+reach\s+of\s+(.+)$", re.I)),
    (5, re.compile(r"^(.+?)\s+risk\s+below\s+(\d+(?:\.\d+)?)\s*%$", re.I)),
    (6, re.compile(rf"^(.+?)\s+within\s+{_NUM}\s*{_IN}?\s*of\s+(.+)$", re.I)),
    (2, re.compile(r"^(.+?)\s+hp\s*(?:>=|at\s+least)\s*(\d+)$", re.I)),
]
_CODE_M = re.compile(r"^m\d+$", re.I)
_CODE_E = re.compile(r"^e\d+$", re.I)
_OWN_WORDS = {"seeker": "Seeker", "carrier": "carrier", "carriers": "carriers", "all": "all"}
_ALLY_WORDS = ("ally", "allies", "any ally")


@dataclass(frozen=True)
class Rule:
    """One parsed rule. `subject`: the own side (<who>; None for forms 1, 8 and a form 7 without 'with'); `target`:
    the enemy (forms 4, 7, form 1's 'while'), or the anchor (form 6: an M-code, an own card or 'ally'); `n`: the
    number; `until`: form 1's round."""

    form: int
    text: str
    subject: str | None = None
    target: str | None = None
    n: float | None = None
    until: int | None = None

    @property
    def form_name(self) -> str:
        return FORM_NAMES[self.form]


@dataclass
class Violation:
    """A rule a step would break: `text` is what the stop says after the rule; `unit` the own unit it names; `facts`
    the figures it was judged on (for the trail's rule_nudge)."""

    form: int
    text: str
    unit: str | None = None
    facts: dict = field(default_factory=dict)


# ---------------------------------------------------------------------------------------------------------------
# parsing


def _clean(text: str) -> str:
    t = str(text or "")
    for a, b in (("“", '"'), ("”", '"'), ("″", '"'), ("’", "'"), ("‘", "'"), ("≥", ">=")):
        t = t.replace(a, b)
    t = " ".join(t.split()).strip()
    if len(t) >= 2 and t[0] == t[-1] and t[0] in "\"'" and t.count(t[0]) == 2:
        t = t[1:-1].strip()
    return t.rstrip(".").strip()


def _nearest(t: str) -> int | None:
    lo = t.lower()
    for form, test in (
        (8, lo.startswith("bid")),
        (9, lo.startswith("claim")),
        (3, "lone" in lo),
        (4, "reach" in lo),
        (5, "risk" in lo or "%" in lo),
        (6, "within" in lo),
        (2, re.search(r"\bhp\b", lo) is not None),
        (1, "echo" in lo or lo.startswith("keep")),
    ):
        if test:
            return form
    return None


def _no_form(t: str) -> str:
    near = _nearest(t)
    return f'"{t}" is no rule form; ' + (f"nearest: {SYNTAX[near]}; " if near else "") + f"forms: {FORMS_LINE}"


def _num_val(s: str) -> float | int:
    v = float(s)
    return int(v) if v.is_integer() else v


def _who(s: str, own_cards) -> tuple[str | None, str | None]:
    """(<who> as stored, None) or (None, the refusal)."""
    s = s.strip()
    lo = s.lower()
    if lo in _OWN_WORDS:
        return _OWN_WORDS[lo], None
    if _CODE_M.match(s):
        return s.upper(), None
    if _CODE_E.match(s):
        return (
            None,
            f"{s.upper()} is an enemy unit; <who> is one of yours (an M-code, Seeker, carriers, all, or a card)",
        )
    if own_cards is not None and not any(card_matches(s, c) for c in own_cards):
        return None, f'"{s}" names no card of your list (<who>: an M-code, Seeker, carriers, all, or an own card)'
    return s, None


def _enemy(s: str, enemy_cards, allow_any: bool) -> tuple[str | None, str | None]:
    s = s.strip()
    lo = s.lower()
    if lo == "any":
        return ("any", None) if allow_any else (None, "'any' is for 'out of reach of any' only; name the enemy")
    if lo in ("seeker", "their seeker", "the seeker"):
        return "Seeker", None
    if _CODE_E.match(s):
        return s.upper(), None
    if _CODE_M.match(s):
        return None, f"{s.upper()} is your own unit; <enemy> is an E-code or an enemy card"
    if enemy_cards is not None and not any(card_matches(s, c) for c in enemy_cards):
        return None, f'"{s}" names no card of the enemy list (<enemy>: an E-code or an enemy card)'
    return s, None


def _ally(s: str, own_cards) -> tuple[str | None, str | None]:
    s = s.strip()
    if s.lower() in _ALLY_WORDS:
        return "ally", None
    if _CODE_E.match(s):
        return None, f"{s.upper()} is an enemy unit; <ally> is an M-code, an own card or 'ally'"
    who, why = _who(s, own_cards)
    if who in ("all", "carrier", "carriers"):
        return "ally", None
    return who, why


def parse(text: str, own_cards=None, enemy_cards=None) -> Rule | str:
    """A rule line (without 'rule:') as a Rule, or the refusal text (str; core puts `plan rule <n>: REFUSED: ` before
    it). `own_cards` / `enemy_cards` (the deck lists), when given, refuse a card name that is not in its list;
    without them any name is taken and resolved at check time."""
    t = _clean(text)
    if not t:
        return f'"" is no rule form; forms: {FORMS_LINE}'
    for form, rx in _RX:
        m = rx.match(t)
        if not m:
            continue
        g = m.groups()
        if form == 1:
            n, until, cond = int(g[0]), g[1], g[2]
            if not 1 <= n <= 30:
                return f'"{t}": the echo to keep must be 1 to 30; {SYNTAX[1]}'
            if until is not None and not 2 <= int(until) <= 13:
                return f'"{t}": until R<n> must be R2 to R13; {SYNTAX[1]}'
            tgt = None
            if cond:
                tgt, why = _enemy(cond, enemy_cards, False)
                if why:
                    return f'"{t}": {why}; {SYNTAX[1]}'
            return Rule(1, t, None, tgt, n, int(until) if until else None)
        if form == 7:
            tgt, why = _enemy(g[0], enemy_cards, False)
            if why:
                return f'"{t}": {why}; {SYNTAX[7]}'
            who = None
            if g[1]:
                who, why = _who(g[1], own_cards)
                if why:
                    return f'"{t}": {why}; {SYNTAX[7]}'
            return Rule(7, t, who, tgt)
        if form == 8:
            return Rule(8, t, None, None, int(g[0]))
        if form == 9:
            who, why = _who(g[0], own_cards)
            if why:
                return f'"{t}": {why}; {SYNTAX[9]}'
            return Rule(9, t, who)
        who, why = _who(g[0], own_cards)
        if why:
            return f'"{t}": {why}; {SYNTAX[form]}'
        if form == 2:
            n = int(g[1])
            if not 1 <= n <= 40:
                return f'"{t}": the hp must be 1 to 40; {SYNTAX[2]}'
            return Rule(2, t, who, None, n)
        if form == 3:
            n = _num_val(g[1]) if g[1] else DEFAULT_LONE
            if not 0 < n <= 12:
                return f'"{t}": the inches must be above 0 and at most 12; {SYNTAX[3]}'
            return Rule(3, t, who, None, n)
        if form == 4:
            tgt, why = _enemy(g[1], enemy_cards, True)
            if why:
                return f'"{t}": {why}; {SYNTAX[4]}'
            return Rule(4, t, who, tgt)
        if form == 5:
            n = _num_val(g[1])
            if not 1 <= n <= 100:
                return f'"{t}": the % must be 1 to 100; {SYNTAX[5]}'
            return Rule(5, t, who, None, n)
        if form == 6:
            n = _num_val(g[1])
            if not 0 < n <= 30:
                return f'"{t}": the inches must be above 0 and at most 30; {SYNTAX[6]}'
            anc, why = _ally(g[2], own_cards)
            if why:
                return f'"{t}": {why}; {SYNTAX[6]}'
            return Rule(6, t, who, anc, n)
    return _no_form(t)


def unchecked_reason(rule: Rule, card_names) -> str | None:
    """(fix round, review rules #7) why a rule parsed without a deck list (an imported deck: any name is taken) can
    never fire: a name in it that matches no card of `card_names` (every card the game knows) can resolve to no unit;
    None when every name may match one (codes and the words Seeker, carrier(s), all, ally, any always may)."""
    if not isinstance(rule, Rule):
        return None
    keys = {"seeker", "carrier", "carriers", "all", "ally", "any"}
    names = list(card_names or [])
    for v in (rule.subject, rule.target):
        if not v or v.lower() in keys or _CODE_M.match(v) or _CODE_E.match(v):
            continue
        if not any(card_matches(v, c) for c in names):
            return f'"{v}" names no card (a card name, an E- or M-code, Seeker, carriers, all)'
    return None


# ---------------------------------------------------------------------------------------------------------------
# names and units


def _norm_name(s) -> str:
    return " ".join(str(s or "").replace("’", "'").replace("‘", "'").lower().split())


def card_matches(name, card) -> bool:
    """A rule's card name against a unit's card: the whole name, one of its comma parts ('Polinore' for 'Polinore,
    Prime Archivist'), or whole words inside it ('Jonru'); a trailing plural 's' is dropped when that is what fits."""
    n, c = _norm_name(name), _norm_name(card)
    if not n or not c:
        return False

    def fits(x: str) -> bool:
        return re.search(rf"(?<![\w']){re.escape(x)}(?![\w'])", c) is not None

    return fits(n) or (n.endswith("s") and len(n) > 3 and fits(n[:-1]))


def _units(view) -> list:
    if not isinstance(view, dict):
        return []
    us = view.get("units")
    if isinstance(us, list):
        return [u for u in us if isinstance(u, dict) and u.get("id")]
    return [u for u in view.values() if isinstance(u, dict) and u.get("id")]


def _mine(u: dict) -> bool:
    m = u.get("mine")
    return bool(m) if m is not None else str(u.get("id", "")).upper().startswith("M")


def _by_id(view) -> dict:
    return {str(u["id"]): u for u in _units(view)}


def resolve_own(who: str | None, view, facts: dict | None = None) -> list[str]:
    """The own unit codes <who> names on the board now (carriers: `facts['carriers']` when given, else the view's
    `carrier` flags)."""
    if not who:
        return []
    own = [u for u in _units(view) if _mine(u)]
    lo = who.lower()
    if lo == "all":
        return [str(u["id"]) for u in own]
    if lo == "seeker":
        return [str(u["id"]) for u in own if u.get("seeker")]
    if lo in ("carrier", "carriers"):
        if facts and isinstance(facts.get("carriers"), list):
            return [str(c) for c in facts["carriers"]]
        return [str(u["id"]) for u in own if u.get("carrier")]
    if _CODE_M.match(who):
        return [who.upper()] if any(str(u["id"]).upper() == who.upper() for u in own) else []
    return [str(u["id"]) for u in own if card_matches(who, u.get("card"))]


def resolve_enemy(target: str | None, view) -> list[str]:
    """The enemy unit codes <enemy> names on the board now ('any': all of them)."""
    if not target:
        return []
    foe = [u for u in _units(view) if not _mine(u)]
    lo = target.lower()
    if lo == "any":
        return [str(u["id"]) for u in foe]
    if lo == "seeker":
        return [str(u["id"]) for u in foe if u.get("seeker")]
    if _CODE_E.match(target):
        return [target.upper()] if any(str(u["id"]).upper() == target.upper() for u in foe) else []
    return [str(u["id"]) for u in foe if card_matches(target, u.get("card"))]


def _resolve_anchor(target: str | None, view, exclude) -> list[str]:
    if target == "ally":
        return [str(u["id"]) for u in _units(view) if _mine(u) and str(u["id"]) not in exclude]
    return [c for c in resolve_own(target, view) if c not in exclude]


def _subject_hits(who: str | None, facts: dict, view) -> bool:
    """Is the step's unit (or the card being placed) one <who> names?"""
    unit = facts.get("unit")
    if unit:
        return str(unit) in resolve_own(who, view, facts)
    card = facts.get("card")
    if not (who and card):
        return False
    lo = who.lower()
    if lo == "all":
        return True
    if lo == "seeker":
        return bool(facts.get("seeker"))
    if lo in ("carrier", "carriers") or _CODE_M.match(who):
        return False
    return card_matches(who, card)


def _num(v) -> str:
    try:
        f = round(float(v), 1)
    except (TypeError, ValueError):
        return str(v)
    if f == 0:
        f = 0.0
    return str(int(f)) if f.is_integer() else f"{f:.1f}"


def _own_name(code, view, facts: dict | None = None) -> str:
    if not code:
        return str((facts or {}).get("card") or "the unit")
    u = _by_id(view).get(str(code))
    if not u or not u.get("card"):
        return str(code)
    tag = ", carrier" if u.get("carrier") else ""
    return f"{code} ({u['card']}{tag})"


def _foe_name(code, view) -> str:
    u = _by_id(view).get(str(code))
    return f"{code} ({u['card']})" if u and u.get("card") else str(code)


def describe(rule: Rule, view) -> str:
    """The rule as the round check shows it, card names and codes resolved now: '(E1)', '(M4 gone)', '(not on the
    board)'."""
    notes = []

    def own(name):
        if not name or name.lower() in ("seeker", "carrier", "carriers", "all", "ally"):
            return
        codes = resolve_own(name, view)
        if _CODE_M.match(name):
            if not codes:
                notes.append((name, f"{name} gone"))
        else:
            notes.append((name, ", ".join(codes) if codes else "not on the board"))

    def foe(name):
        if not name or name.lower() in ("any", "seeker"):
            return
        codes = resolve_enemy(name, view)
        if _CODE_E.match(name):
            if not codes:
                notes.append((name, f"{name} gone"))
        else:
            notes.append((name, ", ".join(codes) if codes else "not on the board"))

    own(rule.subject)
    if rule.form == 6:
        own(rule.target)
    else:
        foe(rule.target)
    if not notes:
        return rule.text
    if len(notes) == 1:
        return f"{rule.text} ({notes[0][1]})"
    return f"{rule.text} (" + "; ".join(f"{a}: {b}" for a, b in notes) + ")"


# ---------------------------------------------------------------------------------------------------------------
# figures read from texts and records

_TOGETHER = re.compile(r"\btogether kill (\d+(?:\.\d+)?)%")
_BOTH = re.compile(r"each of this round and [^:]*?their next activations\)?(?: there)?:\s")
_NOW = re.compile(r"rest of this round:\s")
_NEXT = re.compile(r"(?:next round \()?their next activations\)?(?: there)?:\s")


def kill_figures(text) -> tuple[float | None, float | None]:
    """(this round, next round) kill % of an EXPOSURE text: the first plain "together kill N%" of each part (a
    "(where it stands now: kill N% ...)" or a GAIN figure is not it); None for a part the text does not have. The
    fallback for kill_now / kill_next when the structured figures are absent."""
    t = str(text or "")
    m = _BOTH.search(t)
    if m:
        k = _TOGETHER.search(t, m.end())
        v = float(k.group(1)) if k else None
        return v, v
    now = nxt = None
    mn = _NOW.search(t)
    mx = _NEXT.search(t, mn.end() if mn else 0)
    if mn:
        part = t[mn.end() : mx.start() if mx else len(t)]
        k = _TOGETHER.search(part)
        now = float(k.group(1)) if k else None
    if mx:
        k = _TOGETHER.search(t, mx.end())
        nxt = float(k.group(1)) if k else None
    return now, nxt


def parse_exposed(entries) -> tuple[list[str], list[str]]:
    """(sure, only with a card) enemy codes of a Lua `exposed` list (AB.exposed_at): 'E2' (with a leave tail or
    not) and 'E3/E5 with X' (a public grant) are sure; 'E4, E6 COULD with Graft (E4)' are only with a card."""
    if isinstance(entries, str):
        entries = [entries]
    sure, could = [], []
    for e in entries if isinstance(entries, list) else []:
        s = str(e.get("text") or e.get("id") or "") if isinstance(e, dict) else str(e)
        if " COULD " in s.upper():
            codes, into = re.findall(r"\bE\d+\b", re.split(r"\s+COULD\s+", s, flags=re.I)[0]), could
        elif re.search(r"\swith\s", s):
            codes, into = re.findall(r"\bE\d+\b", s.split(" with ")[0]), sure
        else:
            codes, into = re.findall(r"\bE\d+\b", s.split("(")[0])[:1], sure
        for c in codes:
            if c not in sure and c not in could:
                into.append(c)
    return sure, could


def label_cost(text) -> int | None:
    """The echo cost in an option label or text: 'bid Arcane Mirroring (3)', 'cast Neutralizing Ward (3)', '...;
    cost 5'."""
    t = str(text or "")
    m = re.search(r"\((\d+)\)\s*$", t) or re.search(r"\bcost (\d+)\b", t)
    return int(m.group(1)) if m else None


def _exposure_text(facts: dict) -> str | None:
    ex = facts.get("exposure")
    if isinstance(ex, dict) and ex.get("text"):
        return str(ex["text"])
    if isinstance(ex, str) and ex:
        return ex
    for e in facts.get("stops") or []:
        if isinstance(e, dict) and (e.get("kind") == "exposure" or str(e.get("text", "")).startswith("EXPOSURE")):
            return str(e.get("text"))
        if isinstance(e, str) and e.startswith("EXPOSURE"):
            return e
    return None


def _kills(facts: dict) -> tuple[float | None, float | None, bool]:
    ex = facts.get("exposure") if isinstance(facts.get("exposure"), dict) else {}
    kn = facts.get("kill_now", ex.get("kill_now"))
    kx = facts.get("kill_next", ex.get("kill_next"))
    nnr = bool(facts.get("no_next_round") or ex.get("no_next_round"))
    if kn is None and kx is None:
        kn, kx = kill_figures(_exposure_text(facts))
    return kn, kx, nnr


# ---------------------------------------------------------------------------------------------------------------
# facts builders (core.py uses these on the shapes it has; the tests feed them the recorded ones)


def _base(kind, step, step_no, round_no, unit=None) -> dict:
    f = {"kind": kind}
    for k, v in (("step", step), ("step_no", step_no), ("round", round_no), ("unit", unit)):
        if v is not None:
            f[k] = v
    return f


def stage_facts(option: dict, echo, step=None, step_no=None, round_no=None) -> dict:
    """A deploy_select 'stage <card>' option ({card, label, text '...; cost 5'}) with the echo now."""
    card = option.get("card") or re.sub(r"^stage\s+", "", str(option.get("label") or ""))
    cost = label_cost(option.get("text"))
    if cost is None:
        cost = label_cost(option.get("label"))
    f = _base("stage", step, step_no, round_no)
    f.update(card=card, echo=echo, cost=cost, what=f"stage {card}")
    return f


def sacrifice_facts(label: str, step=None, step_no=None, round_no=None) -> dict:
    """A soul_sacrifice option label 'pay with health: M2 loses 3 health (5 -> 2)'."""
    f = _base("sacrifice", step, step_no, round_no)
    m = re.search(r"\b(M\d+) loses (\d+) health \((\d+) -> (\d+)\)", str(label or ""))
    if m:
        f["unit"] = m.group(1)
        f["hp_change"] = {m.group(1): [int(m.group(3)), int(m.group(4))]}
    return f


def move_facts(q: dict, unit, step=None, step_no=None, round_no=None, kind: str = "move") -> dict:
    """A check_move / toward / reach reply `q` (a rule_facts reply merged into it) for `unit`'s landing; Hazardous
    damage on the path (`hazard` with `hp`) becomes hp_change."""
    f = _base(kind, step, step_no, round_no, unit)
    for k in ("x", "z", "exposed", "exposure", "kill_now", "kill_next", "no_next_round", "allies", "allies_within",
              "within", "stops", "melee_landing"):  # fmt: skip
        if q.get(k) is not None:
            f[k] = q[k]
    h, hp = q.get("hazard"), q.get("hp")
    if isinstance(h, int | float) and isinstance(hp, int | float) and h > 0 and unit:
        f["hp_change"] = {str(unit): [hp, hp - h]}
    return f


def charge_facts(row: dict, unit, step=None, step_no=None, round_no=None) -> dict:
    """A menu charge row ({x, z, target, stops})."""
    f = _base("charge", step, step_no, round_no, unit)
    for k in ("x", "z", "target", "stops"):
        if row.get(k) is not None:
            f[k] = row[k]
    f["melee_landing"] = True
    return f


def offers_from(options=None, shots=None, unit=None) -> list[dict]:
    """Form 7's offers: a unit's menu options that attack an enemy (kind attack / charge / skill / spell with an
    E-code `target`; `unit` is their unit) and BEST SHOTS / GAINS rows ({unit, target, via, kind, hit, mean, kill})."""
    out = []
    for o in options or []:
        tgt = str(o.get("target") or "")
        if o.get("kind") in ("attack", "charge", "skill", "spell", "swift", "cast") and _CODE_E.match(tgt):
            out.append(
                {"unit": unit, "target": tgt.upper(), "code": o.get("code"), "label": o.get("label"), "kind": o["kind"]}
            )
    for s in shots or []:
        if isinstance(s, dict) and s.get("unit") and s.get("target"):
            out.append(
                {
                    "unit": str(s["unit"]),
                    "target": str(s["target"]),
                    "via": s.get("via"),
                    "kind": s.get("kind") or "melee",
                    "hit": s.get("hit"),
                    "mean": s.get("mean"),
                    "kill": s.get("kill"),
                    "shot": True,
                }
            )
    return out


def activation_facts(plan: list, unit, offers=None, step_no=None, round_no=None) -> dict:
    """An activation plan ('activate M5' and its steps) with the unit's offers."""
    f = _base("activation", plan[0] if plan else None, step_no, round_no, unit)
    f.update(plan=list(plan), offers=list(offers or []))
    return f


def end_facts(
    ending: list, offers=None, step=None, step_no=None, round_no=None, focus_done=None, last_ap: bool = False
) -> dict:
    """An 'end' / 'end all' step (or, `last_ap`, a step that spends the unit's last AP): the units it ends, their
    offers and the enemies the ending unit attacked this activation (`focus_done`)."""
    f = _base("end", step, step_no, round_no, ending[0] if len(ending) == 1 else None)
    f.update(ending=list(ending), offers=list(offers or []))
    if focus_done:
        f["focus_done"] = list(focus_done)
    if last_ap:
        f["last_ap"] = True
    return f


def bid_facts(option: dict, step=None, step_no=None, round_no=None) -> dict:
    """A setup_bid / initiative bid option ('bid Brighthold Custodian (5)', {card}); 'pass' has no cost."""
    f = _base("bid", step, step_no, round_no)
    f["card"] = option.get("card")
    f["cost"] = label_cost(option.get("label"))  # 'pass' has no "(N)"
    return f


def _claim_unit(o: dict) -> str | None:
    if o.get("target"):
        return str(o["target"])
    m = re.search(r"\bfor (M\d+)\b", str(o.get("label") or ""))
    return m.group(1) if m else None


def claim_facts(option: dict, options: list, step=None, step_no=None, round_no=None) -> dict:
    """A relic_claim option ('claim X for M3 (...) at husk_2', target M3) with all the options."""
    f = _base("claim", step, step_no, round_no, _claim_unit(option))
    f["card"] = option.get("card")
    f["husk"] = option.get("husk")
    f["claim_options"] = [
        {"code": o.get("code"), "unit": _claim_unit(o), "card": o.get("card"), "husk": o.get("husk")}
        for o in options or []
    ]
    return f


# ---------------------------------------------------------------------------------------------------------------
# the check


def _landing(facts: dict) -> tuple[float | None, float | None]:
    p = facts.get("landing") if isinstance(facts.get("landing"), dict) else facts
    x, z = p.get("x"), p.get("z")
    return (x, z) if isinstance(x, int | float) and isinstance(z, int | float) else (None, None)


def _dists(facts: dict, view, codes) -> tuple[dict, bool]:
    """{code: inches} from the landing to each of `codes` on the board, and whether they are centre to centre: the
    Lua `allies` (rim to rim, every other own unit) when the facts have them, else the view's positions."""
    al = facts.get("allies")
    if isinstance(al, dict):
        return {c: float(al[c]) for c in codes if isinstance(al.get(c), int | float)}, False
    x, z = _landing(facts)
    by = _by_id(view)
    out = {}
    for c in codes:
        u = by.get(c) or {}
        if x is not None and isinstance(u.get("x"), int | float) and isinstance(u.get("z"), int | float):
            out[c] = math.hypot(u["x"] - x, u["z"] - z)
    return out, True


def _check_echo(rule: Rule, facts: dict, view) -> Violation | None:
    """Form 1 (S296): a step that leaves less than N echo. Spared: a cast out of turn or in a swift window (spending
    the reserve there is why it is kept), a cast of a card the plan's `echo:` field keeps it for (`echo_cards`), and
    a step whose echo refund is of unknown size (`refund` True); a known refund (`refund` a number) counts."""
    if facts.get("kind") not in KINDS[1]:
        return None
    if facts.get("kind") == "cast" and (facts.get("out_of_turn") or facts.get("swift")):
        return None
    card = facts.get("card")
    if card and any(_norm_name(card) == _norm_name(c) for c in facts.get("echo_cards") or []):
        return None
    refund = facts.get("refund")
    if refund is True:
        return None
    if rule.until is not None and isinstance(facts.get("round"), int) and facts["round"] >= rule.until:
        return None
    if (
        rule.until is None
        and facts.get("kind") == "stage"
        and isinstance(facts.get("round"), int)
        and facts["round"] < STAGE_FREE_BEFORE
    ):
        # S303 (the verdict's minor 1; replay 5: 9 recorded stage reminders in R1-R2, 4 of them ending in fewer units
        # staged): staging in the first rounds is where echo goes; a rule that names no round says nothing there
        return None
    if rule.target and not resolve_enemy(rule.target, view):
        return None
    echo, cost = facts.get("echo"), facts.get("cost")
    if not (isinstance(echo, int | float) and isinstance(cost, int | float)):
        return None
    left = echo - cost + (refund if isinstance(refund, int | float) and not isinstance(refund, bool) else 0)
    if left >= rule.n:
        return None
    what = facts.get("what") or facts.get("step") or "this step"
    return Violation(
        1,
        f"this step leaves you {_num(left)} echo ({what}, {_num(cost)}; echo {_num(echo)} now)",
        None,
        {"echo": echo, "cost": cost},
    )


def _check_hp(rule: Rule, facts: dict, view) -> Violation | None:
    ch = facts.get("hp_change")
    if not isinstance(ch, dict):
        return None
    for c in resolve_own(rule.subject, view, facts):
        ba = ch.get(c)
        if isinstance(ba, list | tuple) and len(ba) == 2 and ba[1] < rule.n:
            return Violation(
                2,
                f"this step takes {_own_name(c, view)} to {_num(ba[1])} hp ({_num(ba[0])} -> {_num(ba[1])})",
                c,
                {"hp_before": ba[0], "hp_after": ba[1]},
            )
    return None


def _check_lone(rule: Rule, facts: dict, view) -> Violation | None:
    kind = facts.get("kind")
    if kind not in KINDS[3] or (kind == "move" and not facts.get("melee_landing")):
        return None
    if not _subject_hits(rule.subject, facts, view):
        return None
    unit = str(facts.get("unit") or "")
    x, z = _landing(facts)
    if x is None:
        return None
    aw = facts.get("allies_within")
    if (
        isinstance(aw, dict)
        and isinstance(facts.get("within"), int | float)
        and facts["within"] == rule.n
        and any(c != unit for c in aw)
    ):
        return None
    others = [str(u["id"]) for u in _units(view) if _mine(u) and str(u["id"]) != unit]
    if isinstance(facts.get("allies"), dict):
        others += [str(c) for c in facts["allies"] if str(c) not in others and str(c) != unit]
    d, centre = _dists(facts, view, others)
    if any(v <= rule.n for v in d.values()):
        return None
    near = min(d.items(), key=lambda kv: kv[1]) if d else None
    tail = (
        f' (nearest: {near[0]}, {_num(near[1])}"' + (", centre to centre" if centre else "") + ")"
        if near
        else " (no other unit of yours on the board)"
    )
    return Violation(
        3,
        f"{_own_name(unit, view, facts)} would land at ({_num(x)},{_num(z)}) with no unit of yours within "
        f'{_num(rule.n)}"' + tail,
        unit or None,
        {"x": x, "z": z, "nearest": list(near) if near else None},
    )


def _check_reach(rule: Rule, facts: dict, view) -> Violation | None:
    """Form 4 (S296): a landing the enemy named can attack this round AND the landing's kill figure (the EXPOSURE's
    own figure, as the view reports it: this round; for a place, before it acts) is REACH_KILL_MIN% or more. No
    figure, or a lower one: nothing is said (a 3-damage threat to a 21-hp unit is no reach worth a reminder)."""
    if facts.get("kind") not in KINDS[4] or not _subject_hits(rule.subject, facts, view):
        return None
    kn, kx, nnr = _kills(facts)
    kill = kn if isinstance(kn, int | float) else None
    if facts.get("kind") == "place" and not nnr and isinstance(kx, int | float):
        kill = max(kill or 0, kx)
    if kill is None or kill < REACH_KILL_MIN:
        return None
    sure, could = parse_exposed(facts.get("exposed"))
    if rule.target == "any":
        hit = sure
    else:
        want = resolve_enemy(rule.target, view)
        if not want:
            return None
        hit = [c for c in sure if c in want]
    if not hit:
        return None
    when = "before it acts" if facts.get("kind") == "place" else "this round"
    unit = facts.get("unit")
    ex = f"exposed: {', '.join(sure)}" + (f"; only with a card: {', '.join(could)}" if could else "")
    x, z = _landing(facts)
    at = f" at ({_num(x)},{_num(z)})" if x is not None else ""
    return Violation(
        4,
        f"{_own_name(unit, view, facts)} would land{at} where {', '.join(_foe_name(c, view) for c in hit)} can "
        f"attack it: kill {_num(kill)}% {when} ({ex})",
        unit,
        {"exposed": sure, "could": could, "kill": kill},
    )


def _check_risk(rule: Rule, facts: dict, view) -> Violation | None:
    if facts.get("kind") not in KINDS[5] or not _subject_hits(rule.subject, facts, view):
        return None
    kn, kx, nnr = _kills(facts)
    parts = []
    if isinstance(kn, int | float) and kn >= rule.n:
        parts.append(f"{_num(kn)}% this round")
    if not nnr and isinstance(kx, int | float) and kx >= rule.n and kx != kn:
        parts.append(f"{_num(kx)}% next round")
    if not parts:
        return None
    x, z = _landing(facts)
    at = f" at ({_num(x)},{_num(z)})" if x is not None else ""
    unit = facts.get("unit")
    return Violation(
        5,
        f"{_own_name(unit, view, facts)}{at}: kill {', '.join(parts)} (rule: below {_num(rule.n)}%)",
        unit,
        {"kill_now": kn, "kill_next": kx},
    )


def _check_within(rule: Rule, facts: dict, view) -> Violation | None:
    if facts.get("kind") not in KINDS[6] or not _subject_hits(rule.subject, facts, view):
        return None
    unit = str(facts.get("unit") or "")
    anchors = _resolve_anchor(rule.target, view, {unit})
    if not anchors or _landing(facts)[0] is None:
        return None
    d, centre = _dists(facts, view, anchors)
    if not d:
        return None
    code, dist = min(d.items(), key=lambda kv: kv[1])
    if dist <= rule.n:
        return None
    what = "unit of yours" if rule.target == "ally" else rule.target
    how = "centre to centre; " if centre else ""
    return Violation(
        6,
        f'{_own_name(unit or None, view, facts)} would land {_num(dist)}" from the nearest {what} ({code}) '
        f'({how}rule: {_num(rule.n)}")',
        unit or None,
        {"nearest": [code, dist]},
    )


_ATTACK_STEP = re.compile(r"^\s*(?:attack|charge|skill|cast|spell|shoot)\b", re.I)
_END_STEP = re.compile(r"^\s*end(?:\s+activation)?\s*!?\s*$", re.I)


def _plan_hits(plan: list, targets: list, target_name: str, offers: list) -> bool:
    """Does the activation's plan (up to its 'end') attack, charge, use a skill or cast on one of `targets`? A bare
    option code counts when an offer on the target has that code."""
    codes_on = {str(o.get("code")) for o in offers if o.get("code") is not None and o.get("target") in targets}
    for i, s in enumerate(plan or []):
        s = str(s)
        if i > 0 and _END_STEP.match(s):
            break
        if s.strip().rstrip("!").strip() in codes_on:
            return True
        if _ATTACK_STEP.match(s) and (
            any(re.search(rf"\b{c}\b", s, re.I) for c in targets) or card_matches(target_name, s.split(" on ")[-1])
        ):
            return True
    return False


def _offer_words(o: dict, view) -> str:
    who = _foe_name(o["target"], view)
    if o.get("shot"):
        verb = "charge" if o.get("via") == "charge" else "attack"
        how = {"now": "", "move": " after a move", "charge": " charge"}.get(str(o.get("via")), "")
        fig = f"hit {_num(o.get('hit') or 0)}%, mean {_num(o.get('mean') or 0)}, kill {_num(o.get('kill') or 0)}%"
        return f"{o['unit']} can {verb} {who} this round ({o.get('kind') or 'melee'}{how}: {fig})"
    verb = {"charge": "charge", "attack": "attack", "skill": "use a skill on"}.get(str(o.get("kind")), "cast on")
    if o.get("unseen"):
        # S315 (triage6 P9): the offer is on a menu later in the act, never shown: its label, without the code
        return f"{o['unit']} can {verb} {who} this round (at a menu later in this act: {o.get('label')})"
    return f"{o['unit']} can {verb} {who} this round (option {o.get('code')}: {o.get('label')})"


def _check_focus(rule: Rule, facts: dict, view) -> Violation | None:
    """Form 7 (fix round, review rules #5: judged when the activation ENDS, or when it attacks another enemy, never
    at its start): an 'end' (or a step that spends the unit's last AP, `last_ap`) of a unit that could attack the
    focus target and has not this activation (`focus_done`: the enemies it attacked), or a step on another enemy
    (`attacks`: its E-code) while the target is offered."""
    kind = facts.get("kind")
    other = facts.get("attacks")
    if kind not in KINDS[7] and not other:
        return None
    targets = resolve_enemy(rule.target, view)
    if not targets:
        return None
    if any(str(t) in targets for t in facts.get("focus_done") or []):
        return None  # the target was attacked this activation
    offers = [o for o in facts.get("offers") or [] if isinstance(o, dict) and o.get("target") in targets]
    if other and kind != "end":
        if str(other).upper() in targets:
            return None
        unit = str(facts.get("unit") or "")
        if not unit or (rule.subject and not _subject_hits(rule.subject, facts, view)):
            return None
        mine = [o for o in offers if str(o.get("unit") or unit) == unit]
        if not mine:
            return None
        best = dict(next((o for o in mine if not o.get("shot")), mine[0]), unit=unit)
        return Violation(
            7,
            _offer_words(best, view) + f" and this step goes for {_foe_name(str(other).upper(), view)} instead",
            unit,
            {"offer": best, "attacks": str(other).upper()},
        )
    if kind == "activation":
        unit = str(facts.get("unit") or "")
        if rule.subject and not _subject_hits(rule.subject, facts, view):
            return None
        mine = [o for o in offers if str(o.get("unit") or unit) == unit]
        if not mine or _plan_hits(facts.get("plan") or [], targets, rule.target, mine):
            return None
        best = dict(next((o for o in mine if not o.get("shot")), mine[0]), unit=unit)
        return Violation(7, _offer_words(best, view) + " and this activation does not", unit, {"offer": best})
    step = str(facts.get("step") or "end")
    said = []
    for u in facts.get("ending") or []:
        u = str(u)
        if rule.subject and u not in resolve_own(rule.subject, view, facts):
            continue
        mine = [o for o in offers if str(o.get("unit") or u) == u]
        if mine:
            said.append(dict(next((o for o in mine if not o.get("shot")), mine[0]), unit=u))
    if not said:
        return None
    how = "spends its last AP" if facts.get("last_ap") else "ends it"
    text = "; ".join(_offer_words(b, view) for b in said) + f" and '{step}' {how} without that"
    return Violation(7, text, said[0]["unit"], {"offers": said})


def _check_bid(rule: Rule, facts: dict, view) -> Violation | None:
    cost = facts.get("cost")
    if facts.get("kind") != "bid" or not isinstance(cost, int | float) or cost <= rule.n:
        return None
    card = facts.get("card") or facts.get("step") or "the bid card"
    return Violation(8, f"this bid is {card} ({_num(cost)}); your plan: at most {_num(rule.n)}", None, {"cost": cost})


def _check_claim(rule: Rule, facts: dict, view) -> Violation | None:
    if facts.get("kind") != "claim":
        return None
    unit = str(facts.get("unit") or "")
    codes = resolve_own(rule.subject, view, facts)
    if not unit or not codes or unit in codes:
        return None
    alts = [o for o in facts.get("claim_options") or [] if str(o.get("unit")) in codes]
    husk = facts.get("husk")
    if husk:
        # S296: a husk gives one claim; a claim at another husk than the named unit's takes nothing from it (040: M2
        # claimed at husk_1 while Cabra Mauler kept its own claim at husk_2)
        alts = [o for o in alts if not o.get("husk") or o.get("husk") == husk]
    if not alts:
        return None
    alt = next((o for o in alts if facts.get("card") and o.get("card") == facts.get("card")), alts[0])
    return Violation(
        9,
        f"{unit} claims; your plan: {rule.subject} carries ({unit} is not it; option {alt.get('code')} claims with "
        f"{alt.get('unit')})",
        unit,
        {"option": alt.get("code")},
    )


_CHECKS = {
    1: _check_echo,
    2: _check_hp,
    3: _check_lone,
    4: _check_reach,
    5: _check_risk,
    6: _check_within,
    7: _check_focus,
    8: _check_bid,
    9: _check_claim,
}


def check(rule: Rule, facts: dict, view: dict) -> Violation | None:
    """The Violation this step's `facts` make of `rule` with the board `view`, or None. Pure. A rule whose subject
    or target has no unit on the board is inert (None). Out of turn only form 1 is checked (and it spares a cast)."""
    if not isinstance(rule, Rule) or not isinstance(facts, dict):
        return None
    if rule.form in RETIRED_FORMS:
        return None  # S318: a retired form (a stored plan's) is quietly ignored
    if facts.get("out_of_turn") and rule.form != 1:
        return None
    return _CHECKS[rule.form](rule, facts, view if isinstance(view, dict) else {})


def check_all(rules, facts: dict, view: dict) -> list[tuple[int, Rule, Violation]]:
    """(n, rule, violation) for every rule the step breaks; `rules` as [(n, Rule)], {n: Rule} or [Rule] (numbered
    from 1)."""
    if isinstance(rules, dict):
        items = sorted(rules.items())
    else:
        items = [r if isinstance(r, tuple) else (i, r) for i, r in enumerate(rules or [], 1)]
    out = []
    for n, r in items:
        v = check(r, facts, view)
        if v:
            out.append((n, r, v))
    return out


# ---------------------------------------------------------------------------------------------------------------
# texts


def reminder_text(n: int, rule: Rule, viol: Violation) -> str:
    """S296: the one line a breach adds to the reply (the step was sent: plan rules never stop a step)."""
    return f'(plan rule {n} "{rule.text}": {viol.text}; sent)'


# ---------------------------------------------------------------------------------------------------------------
# the reminder, once per rule per round


def _norm_step(s) -> str:
    return " ".join(str(s or "").strip().rstrip("!").lower().split())


class Nudges:
    """Once per rule per round (S296: advisory): the first breach of a rule in a round is reminded of ("stop" from
    decide, `remind` True), any later one says nothing ("again"); every step is sent either way. A rule is keyed on
    `key` (core gives the rule's own text: `plan rule <n> off` renumbers the rules and `plan rule <n>: ...` replaces
    one, so a number names another rule after either), else on its number. `again_info`, `sent` and the `fresh` /
    `overridden` marks served the stops before S296 and are kept for a PLAN_STATE carried from then."""

    def __init__(self):
        self._stops: dict[tuple[int, str], dict] = {}

    @staticmethod
    def _key(round_no, n, key=None) -> tuple[int, str]:
        return int(round_no), (" ".join(str(key).lower().split()) if key is not None else f"#{int(n)}")

    def decide(self, round_no, n, step=None, decision=None, step_no=None, key=None) -> str:
        k = self._key(round_no, n, key)
        if k in self._stops:
            return "again"
        self._stops[k] = {"step": step, "decision": decision, "step_no": step_no, "n": int(n), "fresh": True}
        return "stop"

    def remind(self, round_no, n, step=None, decision=None, step_no=None, key=None) -> bool:
        """Is this the rule's first breach this round (the one the reply reminds of)?"""
        return self.decide(round_no, n, step, decision, step_no, key) == "stop"

    def sent(self) -> None:
        """A step was sent: every stop made so far is no longer "just stopped" (fix round: a later breach by the same
        words, a bare '1' at the next prompt, is a breach again, not the stopped step's override)."""
        for s in self._stops.values():
            s["fresh"] = False

    def stopped(self, round_no, n, key=None) -> dict | None:
        """The stop the rule made in that round ({step, decision, step_no, n}), or None."""
        s = self._stops.get(self._key(round_no, n, key))
        return dict(s) if s else None

    def again_info(self, round_no, n, step, decision=None, key=None) -> dict | None:
        """For a breach decide() called "again": {n, step, nudge_decision, same_step, override}; None when the rule
        made no stop that round. `override` True: the trail's rule_override, else rule_again."""
        s = self._stops.get(self._key(round_no, n, key))
        if not s:
            return None
        same = _norm_step(step) == _norm_step(s.get("step"))
        return {
            "n": int(n),
            "step": step,
            "nudge_decision": s.get("decision"),
            "same_step": same,
            "override": (same and s.get("fresh", True)) or (decision is not None and decision == s.get("decision")),
        }

    def count(self, round_no=None) -> int:
        """The stops made (in that round, or in all)."""
        return sum(1 for r, _k in self._stops if round_no is None or r == int(round_no))

    def to_dict(self) -> dict:
        return {"stops": [[r, k, s] for (r, k), s in sorted(self._stops.items())]}

    @classmethod
    def from_dict(cls, d) -> Nudges:
        nd = cls()
        for e in (d or {}).get("stops") or []:
            if isinstance(e, list) and len(e) == 3:
                k = e[1]
                # an older PLAN_STATE keyed the stop on the rule's number
                k = f"#{int(k)}" if isinstance(k, int) or (isinstance(k, str) and k.isdigit()) else str(k)
                nd._stops[(int(e[0]), k)] = dict(e[2] or {})
        return nd
