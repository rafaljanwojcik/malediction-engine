"""The `threats` lookup: what the enemy's deck and the units on the table can still do to the agent's seat, by effect
class (docs/dev/agent_lookups.md).

Every card gets its effect classes from its PRINTED text (data/card_database.json: the ability text, each skill's text
at its level from data/skill_taxonomy.json), through the phrase table PATTERNS and the segment rules SEGMENT_RULES (a
phrase that takes a class away from the text it sits in: "An opponent chooses an effect", "by being pulled by it").
Nothing is keyed on a Seeker or on a card's name, so an imported deck and a relic on any carrier are read the same way.

    card_classes(name)               {class: (where, phrase)} for a card of the database
    row_classes(row)                 the same for a unit row of the view (its skills, attachments and range now)
    profile_text(deck, view)         `threats deck`: the enemy's profile by class, copies still possible
    unit_text(uid, deck, view)       `threats <own unit>`: what could punish that unit this round, and what later
    pointer_units(d, view, deck_fn)  the view's pointer (core's hint `threats_lookup`): the unit it names and why

"Where it stands" means THIS ROUND: a card is a live threat only if public facts allow it now (the enemy's echo covers
its cost, the unit's own printed defences do not stop it, the card's own target limits and condition hold). Positions the
view does not measure are stated as conditions, never judged.

Public information only: `deck` is the game side's `deck enemy` answer (lua/agent_view.lua AB.enemy_deck_list: the
printed standard list less the table and the face-up discard and banish piles, the discard reuse notes; a custom deck's
list is unknown and only its public zones are given); `view` is the seat's own view; `decision` the prompt in front of
the seat. None holds the enemy's hand or deck order, and nothing here asks the game side for anything.
"""

from __future__ import annotations

import json
import re
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]

# (key, label), in the order every reply shows them: what decides games first
CLASSES = (
    ("removal", "removal without damage"),
    ("no_roll", "damage without a roll"),
    ("forced", "forced movement"),
    # an exhausted unit loses its activation this round (owner, 2026-12-20)
    ("exhaust", "exhausting a unit"),
    ("extra", "extra attacks and refreshes"),
    ("cancel", "cancels a spell"),
    ("reach", "reach after a move"),
    ("heal", "healing"),
    # played or returned from a discard pile, or a defeated unit returned to hand (Everlasting Heart): "coming back"
    ("recover", "cards coming back"),
)
LABEL = dict(CLASSES)
CLASSES_IDX = {k: i for i, (k, _) in enumerate(CLASSES)}
# the classes that can punish one of the agent's units where it stands (`threats <own unit>`)
UNIT_CLASSES = ("removal", "no_roll", "forced", "exhaust", "extra", "reach")

# "This unit " / "this unit " before a verb: the card's own attack or move, not an extra one (fixed width, 10 chars)
_NOT_SELF = r"(?<![Tt]his unit )"

# The phrase table. A card carries a class when one of its text segments (its ability text, each skill's text)
# matches one of the class's phrases; the phrase matched is the justification (its whole sentence is what a reply
# quotes). Read in the review file (scripts/agent_bridge/tests/test_threats.py writes it on request, THREATS_REVIEW) in
# both directions: every tagged card with its phrase, and every card whose text mentions a related word without it.
PATTERNS: dict[str, tuple[str, ...]] = {
    # damage dealt with no attack roll, to a unit that may be the agent's (never "to an ally you own", "to it" of a
    # unit's own text, or a unit's own attack's extra damage)
    "no_roll": (
        r"\b[Dd]eal (?:\d+|X) damage to (?:a unit|an enemy|each|all|any number of units|one enemy)\b",
        r"\b[Dd]eal damage to an enemy equal to\b",
        r"\bdeal damage equal to [^.]*? to one enemy\b",
        r"\bdeal that same amount of damage back to the attacker\b",
        r"\benemy [^.]*activates, deal \d+ damage to it\b",
        r"\bthat enemy suffers \d+ damage\b",
        r"\bunits within \d+ inches suffer \d+ damage\b",
        r"\bunits entering or starting their activation on this terrain suffer \d+ damage\b",
    ),
    # where a unit can strike beyond what the view's reach check (EXPOSURE) already shows: an extra or free move, more
    # SPD or RNG from a card, a placement or swap of its own unit, a charge outside the usual one, a melee reach, a deploy
    # anywhere or into contact, an extra action, an enemy unit taken over
    "reach": (
        r"\bmay perform a free move\b",
        _NOT_SELF + r"\b(?:may )?performs? (?:an attack or )?a move\b",
        r"\bperforms? a shift\b",
        r"\bmoves up to \d+ inches\b",
        r"\+\d+ SPD\b",
        r"\+\d+ RNG\b",
        r"\b[Pp]lace this unit anywhere\b",
        r"\b[Pp]lace a unit anywhere within \d+ inches\b",
        r"\b[Ss]wap the positions? of\b",
        r"\bmelee attacks can target enemies within \d+ inches\b",
        _NOT_SELF + r"\b(?:may )?performs? a charge\b",
        r"\bmay perform an attack or charge\b",
        r"\bperform a charge if able\b",
        r"\bdeploy it anywhere\b",
        r"\bdeploy it as a reinforcement to an engaged ally\b",
        r"\bdeploy it in the defeated enemy's place\b",
        r"\bfree action of that kind\b",
        r"\bperforms an action or uses an ability that costs\b",
        r"\bperforms? an action of up to \d ?AP\b",
        r"\bperform an action that costs up to \d ?AP\b",
        r"\bperforms that same action or ability\b",
        r"\b[Cc]hoose a non-Seeker enemy to control\b",  # S288: the errata text starts with it
    ),
    # an attack outside the usual one per action: a free or granted attack, several attacks in one action, an attack
    # outside its activation, a refresh (it activates again), a retaliation (Counterattack, Riposte: owner 2026-12-20)
    "extra": (
        r"\b[Rr]efresh an ally\b",
        r"\bit may retaliate after the damage resolves\b",
        _NOT_SELF + r"\b(?:may )?performs? (?:a |an )?(?:free )?(?:melee |ranged )?(?:attack|charge)\b",
        r"\bperforms? up to (?:two|three) separate melee attacks\b",
        r"\bperforms two separate melee attacks\b",
        r"\bto perform a free attack\b",
        r"\bresolves a free (?:ranged |melee )?attack\b",
        r"\bmay perform an attack or charge\b",
        r"\bfree action of that kind\b",
        r"\bperforms an action or uses an ability that costs\b",
        r"\bperforms? an action of up to \d ?AP\b",
        r"\bperform an action that costs up to \d ?AP\b",
        r"\bperforms that same action or ability\b",
        r"\b[Cc]hoose a non-Seeker enemy to control\b",  # S288: the errata text starts with it
    ),
    # a unit of the agent's moved by the enemy: pushed, pulled, placed or swapped; a husk moved from under it; or the
    # unit itself taken over and moved with its own actions (owner, 2026-12-20)
    "forced": (
        r"\b[Pp]ush(?:es)? (?:the defender|those units|damaged units)\b",
        r"\bpull the defender\b",
        r"\bgain Knockback\b",
        r"\b[Pp]lace a unit anywhere within \d+ inches\b",
        r"\b[Ss]wap the positions of two units\b",
        r"\b[Pp]lace the chosen husk\b",
        r"\b[Cc]hoose a non-Seeker enemy to control\b",  # S288: the errata text starts with it
    ),
    # a unit of the agent's exhausted by the enemy: it loses its activation this round (never "exhaust this unit", a
    # unit's own cost, and never "Its owner may exhaust", which the side it hits chooses)
    "exhaust": (
        r"(?:^|[.:]\s+)Exhaust an? (?:basic |elite |unique )?enemy\b",
        r"\bexhaust (?:that unit|the defender)\b",
    ),
    # a unit of the agent's taken off the table with no damage: defeated outright or returned to its owner's hand
    "removal": (
        r"(?:^|[.:]\s+)Defeat\b[^.]*\band an enemy\b",
        r"\b[Rr]eturn a non-Seeker unit\b[^.]*\bto its owner's hand\b",
    ),
    # a spell of the agent's cancelled before it resolves, ignored by the unit it would affect, or not playable at all
    # (owner, 2026-12-20: Spell Immunity, "spells cannot be played")
    "cancel": (
        r"\bcancel (?:it|that spell)\b",
        r"\bit may ignore that spell\b",
        r"\bspells cannot be played\b",
    ),
    # health recovered (a number, or "health equal to / until"); never "1 extra health" (it adds to another heal)
    "heal": (
        r"\brecovers? \d+ health\b",
        r"\brecovers? health (?:equal to|until)\b",
    ),
    # a card played or returned from a discard pile, or a defeated unit returned to its owner's hand
    "recover": (
        r"\b(?:[Pp]lay|[Rr]eturn)\b[^.]*\bfrom (?:your|a|any|an opponent's|its owner's) discard\b",
        r"\bfrom your discard pile\. Play\b",
        r"\bis defeated, [^.]*return it to its owner's hand\b",
    ),
}
_RX = {k: [re.compile(p) for p in ps] for k, ps in PATTERNS.items()}

# Phrases that take classes away from the text segment they sit in, wherever that text is (a card in a deck, a relic
# on any carrier, a Legacy): (phrase, classes or "*" for every class, why). They replace a table keyed on card names.
SEGMENT_RULES: tuple = (
    # Dilemma of Fate: "An opponent chooses an effect for you to resolve: ... It recovers 8 health. ... Deal 4 damage
    # to each of them." The side the damage would hit chooses, so no effect is the caster's to count on.
    (r"\bAn opponent chooses an effect\b", "*", "the opponent chooses the effect"),
    # Trapjaw Chain: "Whenever an enemy becomes engaged with this unit by being pulled by it, that enemy suffers 3
    # damage." The pull needs a ranged hit (Pull: "Whenever this unit scores a ranged hit"), so the damage follows a roll.
    (r"\bby being pulled by it\b", {"no_roll"}, "it follows a pull, which needs a ranged hit"),
    # Rush of Salvation, Disembody: a move made in answer to your attack on its ally, with no attack following.
    (
        r"^As (?:an opponent declares an attack against an ally|a hit is scored against an ally)\b",
        {"reach"},
        "a defensive move during your attack; no attack follows",
    ),
)
_RULES = [(re.compile(p), cl, why) for p, cl, why in SEGMENT_RULES]
# a unit row's own stat skill ("This unit gets +3 RNG", "+2 SPD"): already in the row's RNG and SPD, which the view's
# reach check reads; a card still in the deck that grants it is reach
_ROW_STAT = re.compile(r"^This unit gets \+\d+ (?:RNG|SPD)\b")

# what a reply says before a phrase that the printed words alone do not make plain (a phrase rule, never a card name)
NOTES: tuple = ((re.compile(r"^After an enemy resolves an action or ability"), "copies your own 1-AP action: "),)

# words that suggest a class without proving it (the review's second list: such cards are read by hand)
RELATED = {
    "no_roll": r"\bdamage\b",
    "reach": r"\b(?:move|SPD|RNG|charge|place|swap|teleport|deploy)\b",
    "extra": r"\b(?:attack|refresh|action)\b",
    "forced": r"\b(?:push|pull|place|swap|control)",
    "exhaust": r"\bexhaust",
    "removal": r"\b(?:defeat|return|banish)",
    "cancel": r"\b(?:cancel|ignore that spell|spells cannot)",
    "heal": r"\b(?:recover|health)\b",
    "recover": r"\bdiscard\b",
}

SPELL_TYPES = ("channel", "swift")
_DB: dict | None = None
_SKILLS: dict | None = None


def _db() -> dict:
    global _DB, _SKILLS
    if _DB is None:
        try:
            cards = json.loads((ROOT / "data" / "card_database.json").read_text(encoding="utf-8")).get("cards") or []
        except (OSError, ValueError, AttributeError):
            cards = []
        _DB = {str(c.get("name")): c for c in cards if isinstance(c, dict) and c.get("name")}
        try:
            _SKILLS = json.loads((ROOT / "data" / "skill_taxonomy.json").read_text(encoding="utf-8"))
        except (OSError, ValueError):
            _SKILLS = {}
        if not isinstance(_SKILLS, dict):
            _SKILLS = {}
    return _DB


def data_ok() -> bool:
    """The card data could be read (a missing or broken file makes every lookup say it is unavailable, never "none")."""
    return bool(_db()) and bool(_SKILLS)


UNAVAILABLE = "threats: the card data cannot be read here, so the lookup is unavailable"


def skill_text(name: str, level=None) -> str:
    """A skill's printed text at its level (data/skill_taxonomy.json); its lowest level's text when the level is not
    given or not listed; "" when unknown."""
    _db()
    lv = ((_SKILLS or {}).get(str(name)) or {}).get("levels") or {}
    if not isinstance(lv, dict) or not lv:
        return ""
    if level is not None and str(level) in lv:
        return str(lv[str(level)])
    return str(lv[sorted(lv, key=lambda k: int(k) if str(k).isdigit() else 99)[0]])


def card_segments(name: str) -> list:
    """The printed text of a card as [(where, text)]: its ability text, then each skill at its level."""
    c = _db().get(name)
    if not c:
        return []
    out = []
    if c.get("ability_text"):
        out.append(("text", str(c["ability_text"])))
    for s in c.get("skills") or []:
        if isinstance(s, dict) and s.get("name"):
            t = skill_text(s["name"], s.get("level"))
            if t:
                out.append((f"{s['name']} {s.get('level') or ''}".strip(), t))
    return out


def _dropped(text: str) -> set:
    """The classes the segment rules take away from this segment ("*": all)."""
    out: set = set()
    for rx, cl, _why in _RULES:
        if rx.search(text):
            out |= {k for k, _ in CLASSES} if cl == "*" else set(cl)
    return out


def sentence(text: str, m: re.Match) -> str:
    """The sentence of `text` holding match `m` (the whole segment when it is short): the deciding words stay."""
    t = re.sub(r"\s+", " ", text).strip()
    if len(t) <= 130:
        return t.rstrip(".")
    a = max(text.rfind(". ", 0, m.start()) + 2, text.rfind("\n", 0, m.start()) + 1, 0)
    if a == 1:
        a = 0
    b = text.find(".", m.end())
    return re.sub(r"\s+", " ", text[a : b if b >= 0 else len(text)]).strip().lstrip("-* ").rstrip(".")


def classify(segments: list, row: bool = False) -> dict:
    """{class: (where, phrase)} for a card's text segments: per class the first segment with a matching phrase that no
    segment rule takes the class from. `row`: a unit row's segments (its own stat skills are not reach)."""
    out: dict = {}
    for key, rxs in _RX.items():
        for where, text in segments:
            if key in _dropped(text) or (row and key == "reach" and _ROW_STAT.search(text)):
                continue
            m = next((r.search(text) for r in rxs if r.search(text)), None)
            if m:
                out[key] = (where, sentence(text, m))
                break
    return out


_CARD_CLASSES: dict = {}


def card_classes(name: str) -> dict:
    """{class: (where, phrase)} for a card of the database (cached); {} for a name it does not hold."""
    if name not in _CARD_CLASSES:
        _CARD_CLASSES[name] = classify(card_segments(name))
    return _CARD_CLASSES[name]


def row_segments(row: dict) -> list:
    """A unit row's printed text as it stands: its card's ability text, the skills the row lists now (its attachments'
    included; "Knockback 5" at level 5, "Onslaught" at its lowest level), every attachment's own ability text."""
    c = _db().get(str(row.get("card"))) or {}
    out = []
    if c.get("ability_text"):
        out.append(("text", str(c["ability_text"])))
    for part in [p.strip() for p in str(row.get("skills") or "").split(",") if p.strip()]:
        m = re.match(r"^(.*?)(?:\s+(\d+))?(?:\s+ready)?$", part)
        nm, lv = (m.group(1), m.group(2)) if m else (part, None)
        t = skill_text(nm, lv)
        if t:
            out.append((part, t))
    for a in row.get("att") or []:
        ac = _db().get(str(a)) or {}
        if ac.get("ability_text"):
            out.append((str(a), str(ac["ability_text"])))
    return out


def row_classes(row: dict) -> dict:
    return classify(row_segments(row), row=True)


_NO_ROLL: set | None = None


def no_roll_cards() -> set:
    """Every card of the database that deals damage without a roll by its printed text, Legacies left out (no Legacy
    is drawn or discarded): the set the LOW HEALTH hint reads while the lookups are on (decision D)."""
    global _NO_ROLL
    if _NO_ROLL is None:
        _NO_ROLL = {n for n, c in _db().items() if "no_roll" in card_classes(n) and c.get("card_type") != "legacy"}
    return _NO_ROLL


# ---------------------------------------------------------------------------------------------- amounts
_VARIES = re.compile(r"\bX damage\b|\bdamage (?:to an enemy )?equal to\b|\bsame amount of damage\b")


def damage_amount(name: str, segments: list | None = None) -> int | None:
    """The most damage one use of the card's no-roll effects deals, over every segment that carries the class ("Deal
    2 damage ... deal 4 damage instead": 4); None when its only such text makes the amount vary (X, "equal to", "that
    same amount")."""
    segs = segments if segments is not None else card_segments(name)
    best = None
    for _where, text in segs:
        if "no_roll" in _dropped(text) or not any(r.search(text) for r in _RX["no_roll"]):
            continue
        if _VARIES.search(text):
            continue
        nums = [int(n) for n in re.findall(r"\b(\d+) damage\b", text)]
        if nums:
            best = max(best or 0, max(nums))
    return best


_IF_INSTEAD = re.compile(r"(?:^|(?<=\. ))If ([^.,]*), deal (\d+) damage instead\b")


def damage_base(name: str, segments: list | None = None) -> tuple:
    """(the damage one use deals unconditionally, (the larger amount, its condition) or None): "Deal 2 damage to an
    enemy. If a hit was scored against it during this activation, deal 4 damage instead" -> (2, (4, "a hit was scored
    against it during this activation")). (None, None) when the amount varies or there is none."""
    segs = segments if segments is not None else card_segments(name)
    base, cond = None, None
    for _where, text in segs:
        if "no_roll" in _dropped(text) or not any(r.search(text) for r in _RX["no_roll"]) or _VARIES.search(text):
            continue
        m = _IF_INSTEAD.search(text)
        plain = _IF_INSTEAD.sub("", text)
        nums = [int(n) for n in re.findall(r"\b(\d+) damage\b", plain)]
        if nums:
            base = max(base or 0, max(nums))
        if m and (cond is None or int(m.group(2)) > cond[0]):
            cond = (int(m.group(2)), m.group(1).strip())
    return base, cond


def short(phrase: str, n: int = 100) -> str:
    """A phrase cut at a word end to at most n characters (from its start: the trigger and the number stay)."""
    p = re.sub(r"\s+", " ", phrase).strip().rstrip(".")
    for rx, pre in NOTES:
        if rx.search(p):
            p = pre + p
    if len(p) <= n:
        return p
    return p[: n - 3].rsplit(" ", 1)[0].rstrip(",;:") + "..."


# ---------------------------------------------------------------------------------------------- costs and the enemy
def _cost(name: str):
    c = (_db().get(name) or {}).get("echo_cost")
    return c if isinstance(c, int) else (None if c is None else str(c))


def is_spell(name: str) -> bool:
    return (_db().get(name) or {}).get("card_type") in SPELL_TYPES


def _effect_text(effect: str) -> str:
    """A reuse effect's printed text: a card of that name, else a skill of that name."""
    c = _db().get(effect)
    if c:
        return " ".join(t for _, t in card_segments(effect))
    return skill_text(effect)


def reuse_cost(card: str, effect: str):
    """What playing `card` through reuse effect `effect` costs (its printed words): "without spending echo" costs the
    effect's own card (Spell Plunder 3) or nothing (a skill); "spending N extra echo" the card's cost plus N."""
    t = _effect_text(effect)
    base = _cost(card)
    if re.search(r"\bwithout spending echo\b", t):
        own = _cost(effect) if effect in _db() else 0
        return own if isinstance(own, int) else 0
    m = re.search(r"\bspending (\d+) extra echo\b", t)
    if m and isinstance(base, int):
        return base + int(m.group(1))
    return base


def _enemy_rows(view: dict) -> list:
    return [
        u
        for u in (view or {}).get("units") or []
        if isinstance(u, dict)
        and not (u.get("mine") or str(u.get("id", "")).startswith("M"))
        and (u.get("hp") or 0) > 0
    ]


_AMP = re.compile(r"\bwhenever a unit suffers damage from a spell you play, it suffers (\d+) extra damage\b")


def _amp_text(segments: list):
    """(phrase, bonus now, bonus at half health) of a spell-damage raiser's printed words (Empower Spell, Witchcraft:
    "increase that damage by 1" at half health), or None."""
    for _, t in segments:
        m = _AMP.search(t)
        if m:
            n = int(m.group(1))
            more = re.search(r"half its HP, increase that damage by (\d+)", t)
            k = n + int(more.group(1)) if more else n
            text = f"spell damage +{n} during its activation" + (f" (+{k} at half health)" if more else "")
            return text, n, k
    m = next((re.search(r"\bgains Frailty (\d+)\b", t) for _, t in segments if re.search(r"\bgains Frailty", t)), None)
    if m:
        return f"Frailty {m.group(1)} on a unit (+{m.group(1)} damage it suffers that activation)", 0, 0
    return None


def adjust_resolving(deck: dict | None, view: dict | None, decision: dict | None) -> dict | None:
    """A copy of the `deck enemy` answer with the spell resolving now taken out of "still to come" (fix round S4: the
    game side counts printed copies less the table and the piles, so a spell on its way, in no pile yet, reads as one
    still to come). Public facts only: the prompt's `stakes.source` ("Liastrum Discharge (spell, cast by E2)") names
    the card, and the enemy's counts (opp.deck + opp.hand_size, both public) show one copy fewer than the list says."""
    if not isinstance(deck, dict) or not deck.get("standard"):
        return deck
    st = (decision or {}).get("stakes") if isinstance(decision, dict) else None
    src = str((st or {}).get("source") or "") if isinstance(st, dict) else ""
    m = re.match(r"^(.+?) \(spell, cast by E\d+\)", src)
    if not m:
        return deck
    op = (view or {}).get("opp") or {}
    unseen = op.get("deck")
    hand = op.get("hand_size")
    if not isinstance(unseen, int) or not isinstance(hand, int):
        return deck
    cards = deck.get("cards") or []
    left = sum(int(c.get("left") or 0) for c in cards if isinstance(c, dict))
    if left <= unseen + hand:
        return deck
    out = dict(deck)
    out["cards"] = []
    done = False
    for c in cards:
        c = dict(c) if isinstance(c, dict) else c
        if not done and isinstance(c, dict) and c.get("card") == m.group(1) and int(c.get("left") or 0) > 0:
            c["left"] = int(c["left"]) - 1
            done = True
        out["cards"].append(c)
    return out


def sources(deck: dict | None, view: dict | None) -> dict:
    """The enemy's public sources of each class: {"classes": {class: [source]}, "amp": [source], "known", "piles",
    "unread", "echo"}. A source is {card, kind, phrase, text, ...}: kind "deck" (a card of its list: `left` printed copies
    not yet seen, in its deck or hand; `discard` / `yours` copies in its discard or in yours that a live reuse effect of
    its can take now, `by` those effects), "table" (a unit on the table, `unit` its code, `exhausted`), "legacy" (its
    Legacy's skill), "seeker" (its Seeker card while it is not on the table). `cost` what it costs to use now (a deck
    card's cheapest way, the Seeker's deploy), `amount` for damage without a roll (None: it varies), `spell`."""
    deck = deck if isinstance(deck, dict) else {}
    view = view if isinstance(view, dict) else {}
    out: dict = {k: [] for k, _ in CLASSES}
    amp: list = []
    unread: list = []
    known = bool(deck.get("piles")) and bool(deck.get("standard"))
    cards: dict = {}

    def entry(name: str) -> dict:
        return cards.setdefault(name, {"left": 0, "discard": 0, "yours": 0, "by": []})

    if known:
        for c in deck.get("cards") or []:
            if isinstance(c, dict) and c.get("card"):
                try:
                    n = int(c.get("left") or 0)
                except (TypeError, ValueError):
                    n = 0
                if n > 0:
                    entry(str(c["card"]))["left"] += n
    # a live reuse effect of the enemy's: the cards it can take now from its own discard ("its") or from the agent's
    # ("yours": Spell Plunder, Ring of Time, Reclaim Spell play a spell from an opponent's discard)
    for e in deck.get("reuse") or []:
        if not isinstance(e, dict) or e.get("pile") not in ("its", "yours"):
            continue
        pile = "discard" if e.get("pile") == "its" else "yours"
        for c in e.get("cards") or []:
            if isinstance(c, dict) and c.get("card"):
                x = entry(str(c["card"]))
                try:
                    x[pile] = max(x[pile], int(c.get("n") or 1))
                except (TypeError, ValueError):
                    x[pile] = max(x[pile], 1)
                x["by"].append(str(e.get("effect") or "a reuse effect"))
    for name in sorted(cards):
        x = cards[name]
        if name not in _db():
            unread.append(name)
            continue
        by = list(dict.fromkeys(x["by"]))
        reuse = [reuse_cost(name, b) for b in by if x["discard"] or x["yours"]]
        ways = ([_cost(name)] if x["left"] else []) + reuse
        ints = [w for w in ways if isinstance(w, int)]
        cost = min(ints) if ints else (ways[0] if ways else _cost(name))
        rints = [w for w in reuse if isinstance(w, int)]
        segs = card_segments(name)
        for key, (where, ph) in card_classes(name).items():
            src = {
                "card": name,
                "kind": "deck",
                "phrase": ph,
                "text": dict(segs).get(where, ph),
                **x,
                "by": by,
                "cost": cost,
                "printed": _cost(name),
                "reuse_cost": min(rints) if rints else None,
                "spell": is_spell(name),
            }
            if key == "no_roll":
                src["amount"] = damage_amount(name)
                src["base"], src["cond"] = damage_base(name)
            out[key].append(src)
        a = _amp_text(segs)
        if a:
            amp.append({"card": name, "kind": "deck", "phrase": a[0], "bonus": a[1], "half": a[2], **x, "cost": cost})
    rows = _enemy_rows(view)
    for u in rows:
        segs = row_segments(u)
        # one source per text segment that carries a class: a unit's skills are judged one by one (Cursehost Boar's
        # Death Throes needs a position, its Dire only an engagement: fix round 2)
        for where, text in segs:
            for key, (_w, ph) in classify([(where, text)], row=True).items():
                src = {
                    "card": str(u.get("card")),
                    "kind": "table",
                    "unit": u.get("id"),
                    # the text segment it comes from ("Knockback 5", an attachment's name, "text" for the card's own)
                    "where": where,
                    "phrase": ph,
                    "text": text,
                    "exhausted": bool(u.get("exhausted")),
                    "cost": 0,
                    "spell": False,
                    # its damage cannot be reduced, prevented or absorbed (lua/combat.lua Combat.is_relentless reads
                    # the dealing unit's skills: `dealt_by` for Dire, Noxious Fumes, Death Throes)
                    "relentless": _skill_level(u, "Relentless") is not None,
                }
                if key == "no_roll":
                    src["amount"] = damage_amount(str(u.get("card")), [(where, text)])
                    src["base"], src["cond"] = damage_base(str(u.get("card")), [(where, text)])
                out[key].append(src)
        a = _amp_text(segs)
        if a:
            half = isinstance(u.get("hp"), int | float) and isinstance(u.get("max_hp"), int | float)
            half = half and u["hp"] * 2 <= u["max_hp"]
            amp.append(
                {
                    "card": str(u.get("card")),
                    "kind": "table",
                    "unit": u.get("id"),
                    "phrase": a[0],
                    "bonus": a[2] if half else a[1],
                    "exhausted": bool(u.get("exhausted")),
                }
            )
    sk = deck.get("seeker")
    if sk and sk in _db() and not any(u.get("card") == sk for u in rows):
        segs = card_segments(sk)
        for key, (where, ph) in card_classes(sk).items():
            src = {
                "card": str(sk),
                "kind": "seeker",
                "phrase": ph,
                "text": dict(segs).get(where, ph),
                "cost": _cost(sk),
                "spell": False,
            }
            if key == "no_roll":
                src["amount"] = damage_amount(str(sk))
                src["base"], src["cond"] = damage_base(str(sk))
            out[key].append(src)
    leg = (view.get("opp") or {}).get("legacy") or {}
    for s in leg.get("skills") or [] if isinstance(leg, dict) else []:
        if isinstance(s, dict) and s.get("name") and s.get("text"):
            segs = [(str(s["name"]), str(s["text"]))]
            for key, (_where, ph) in classify(segs).items():
                src = {
                    "card": str(s["name"]),
                    "kind": "legacy",
                    "phrase": ph,
                    "text": str(s["text"]),
                    "cost": 0,
                    "spell": False,
                }
                if key == "no_roll":
                    src["amount"] = damage_amount(str(s["name"]), segs)
                    src["base"], src["cond"] = damage_base(str(s["name"]), segs)
                out[key].append(src)
    echo = (view.get("opp") or {}).get("echo")
    hand = (view.get("opp") or {}).get("hand_size")
    acts = (view.get("opp") or {}).get("to_activate")
    if not isinstance(acts, int):
        acts = len([u for u in rows if not u.get("exhausted") and not u.get("active")])
    # faults8 gap 3a fix round: the enemy unit active now still has its channel when the view says it played none this
    # activation (lua `channel_played` on the active unit's row; absent: not known, not counted)
    acts += sum(1 for u in rows if _channel_left(u))
    arc = arcane_units(view, rows)
    return {
        # faults8 F3b: an enemy unit still to activate that can stand on Arcane terrain this round (a channel costs 1
        # less for a caster there: effects/spells.lua Spells.get_echo_cost), or None
        "arcane": arc[0] if arc else None,
        # faults8 gap 3a fix round: how many such units (each discounts its own channel, in its own activation)
        "arcane_n": len(arc),
        # faults8 gap 3a: the enemy's channels left this round (one per activation, from hand or discard: rules 7.1)
        "acts": acts,
        "classes": out,
        "amp": amp,
        "known": known,
        "piles": bool(deck.get("piles")),
        "unread": unread,
        "echo": echo if isinstance(echo, int | float) else None,
        # the enemy's PUBLIC hand size (never its contents): with 0 in hand nothing is played from hand this round
        "hand": hand if isinstance(hand, int) else None,
    }


def _channel_left(u: dict) -> bool:
    """Faults8 gap 3a fix round: the enemy unit active now, whose row says it has played no channel this activation."""
    return bool(u.get("active")) and u.get("channel_played") is False


def arcane_units(view: dict, rows: list) -> list:
    """Faults8 F3b (b7p_s4 R2: E4 cast Liastrum Discharge for 2 on Starcast Halls while the reads compared its printed 3
    with the enemy's echo 2): {unit, terrain} for each enemy unit still to activate (not exhausted; the unit active now
    only while it has its channel left, `_channel_left`) that stands on an Arcane terrain piece or reaches it with one
    move (its centre within the piece's radius plus its SPD: a straight-line bound; the view's `terrain` rows, x / z / r
    / skills), by id. A channel cast by a unit on Arcane terrain costs 1 less (game rules: Arcane;
    Spells.get_echo_cost): in that unit's own activation, so each such unit discounts at most its own one channel
    (gap 3a fix round)."""
    pieces = [
        t
        for t in (view or {}).get("terrain") or []
        if isinstance(t, dict)
        and "Arcane" in (t.get("skills") or [])
        and all(_isnum(t.get(k)) for k in ("x", "z", "r"))
    ]
    out: list = []
    if not pieces:
        return out
    for u in sorted(rows, key=lambda r: str(r.get("id"))):
        if u.get("exhausted") or not all(_isnum(u.get(k)) for k in ("x", "z")):
            continue
        if u.get("active") and not _channel_left(u):
            continue
        spd = u.get("spd") if _isnum(u.get("spd")) else 0
        for t in pieces:
            if ((u["x"] - t["x"]) ** 2 + (u["z"] - t["z"]) ** 2) ** 0.5 <= t["r"] + spd:
                out.append({"unit": str(u.get("id")), "terrain": str(t.get("name") or "Arcane terrain")})
                break
    return out


def arcane_reach(view: dict, rows: list) -> dict | None:
    """The first of `arcane_units`, else None."""
    a = arcane_units(view, rows)
    return a[0] if a else None


def _isnum(v) -> bool:
    return isinstance(v, int | float) and not isinstance(v, bool)


def copies(s: dict) -> int:
    """The copies a deck source can still bring: printed copies not yet seen plus those a reuse effect can take now;
    0 for a source in play (a unit, the Legacy, the Seeker)."""
    return sum(int(s.get(k) or 0) for k in ("left", "discard", "yours")) if s["kind"] == "deck" else 0


def _cost_text(s: dict) -> str:
    if s["kind"] not in ("deck", "seeker"):
        return ""
    c = s.get("cost")
    if c is None:
        return ""
    p, r = s.get("printed"), s.get("reuse_cost")
    if s["kind"] == "deck" and isinstance(r, int) and (s.get("discard") or s.get("yours")):
        if s.get("left") and isinstance(p, int):
            return f" [{p} echo]" if r == p else f" [{p} echo; {r} from the discard]"
        return f" [{r} echo from the discard]"
    return f" [{c} echo]"


def _src_text(s: dict, with_phrase: bool = True, n: int = 100, brief: bool = False) -> str:
    if s["kind"] == "more":
        return s["card"]
    if s["kind"] == "table":
        head = f"{s.get('unit')} {s['card']}"
    elif s["kind"] == "legacy":
        head = f"{s['card']} (its Legacy)"
    elif s["kind"] == "seeker":
        head = f"{s['card']} (its Seeker, off the table)"
    elif s.get("discard") or s.get("yours"):
        by = ", ".join(s.get("by") or []) or "a reuse effect"
        where = [f"{s['left']} to come"] if s.get("left") else []
        where += [f"{s['discard']} in its discard"] if s.get("discard") else []
        where += [f"{s['yours']} in your discard"] if s.get("yours") else []
        # the profile leaves out which effect takes it (the view's ENEMY DISCARD line names it)
        head = s["card"] + (f" ({', '.join(where)})" if brief else f" ({', '.join(where)} for {by})")
    else:
        head = s["card"] + (f" x{s['left']}" if (s.get("left") or 0) > 1 else "")
    head += _cost_text(s)
    if not (with_phrase and s.get("phrase")):
        return head
    ph = short(s["phrase"], n)
    # the most it deals, when the cut phrase does not show it ("If a hit was scored ..., deal 4 damage instead")
    tail = ""
    if s.get("amount") is not None and not re.search(rf"\b{s['amount']} damage\b", ph):
        tail = f" (up to {s['amount']})"
    return head + f": {ph}{tail}"


def _order(srcs: list) -> list:
    """In play first (units, the Seeker, the Legacy), then the deck's cards by copies; one entry per card and unit."""
    rank = {"table": 0, "seeker": 1, "legacy": 2, "deck": 3}
    return sorted(srcs, key=lambda s: (rank[s["kind"]], -copies(s), s["card"], str(s.get("unit"))))


def _merge(srcs: list) -> list:
    """Units on the table with the same phrase named together."""
    merged: list = []
    for s in srcs:
        prev = merged[-1] if merged else None
        if prev and s["kind"] == "table" == prev["kind"] and s["phrase"] == prev["phrase"]:
            prev["unit"] = f"{prev['unit']} {prev['card']}, {s['unit']}"
            prev["card"] = s["card"]
            continue
        merged.append(dict(s))
    return merged


def _named(srcs: list, k: int, with_phrase: bool = True, n: int = 100, brief: bool = False) -> str:
    """The first k sources as text, the rest counted."""
    srcs = _merge(srcs)
    parts = [_src_text(s, with_phrase, n, brief) for s in srcs[:k]]
    rest = srcs[k:]
    if rest:
        c = sum(copies(s) for s in rest)
        parts.append(f"+{len(rest)} more" + (f" ({c} cop{'ies' if c != 1 else 'y'})" if c else ""))
    return "; ".join(parts)


PROFILE_HEAD = "THREATS DECK (by effect; public only, never its hand):"
UNKNOWN_LIST = "its deck list is unknown (an imported deck): only what is in play and its discard reuse are counted"
PER_CLASS = 4  # sources named per class line in a unit's reply; the rest counted
PROFILE_PER_CLASS = 3  # the same in the profile (the reply's bound: 1800 characters)


def profile_text(deck: dict | None, view: dict | None) -> str:
    """`threats deck`: per class (what decides games first), the enemy's cards with copies still possible (most first,
    each with its echo cost and its sentence), then its units, Seeker and Legacy in play; the classes with nothing in
    one line."""
    if not data_ok():
        return UNAVAILABLE
    sr = sources(deck, view)
    if not sr["piles"]:
        return "threats: the enemy's piles cannot be read now; try again at your next decision"
    echo = sr["echo"]
    lines = [PROFILE_HEAD + (f" enemy echo {echo:g}" if echo is not None else "")]
    if not sr["known"]:
        lines.append("  " + UNKNOWN_LIST)
    if sr["unread"]:
        lines.append("  outside the card data, not read: " + ", ".join(sr["unread"]))
    cl = sr["classes"]
    empty = []
    for key, label in CLASSES:
        srcs = cl[key]
        if key == "recover":
            # the view's ENEMY DISCARD line already names its live reuse effects; a card to come is what is new
            srcs = [s for s in srcs if s["kind"] != "legacy"]
        if not srcs:
            empty.append(label)
            continue
        deck_srcs = sorted((s for s in srcs if s["kind"] == "deck"), key=lambda s: (-copies(s), s["card"]))
        fixed, named = [], set()
        for s in _order(srcs):  # in play: each unit, the Seeker and each Legacy skill once a class
            if s["kind"] != "deck" and (s["kind"], s.get("unit"), s["card"]) not in named:
                named.add((s["kind"], s.get("unit"), s["card"]))
                fixed.append(s)
        n = sum(copies(s) for s in srcs)
        parts = []
        if deck_srcs:
            parts.append(_named(deck_srcs, PROFILE_PER_CLASS, n=66, brief=True))
        if fixed:
            # the count already says "in play" when nothing of its deck is left (the reply's bound: 1800 characters)
            parts.append(("in play: " if deck_srcs else "") + _named(fixed, PER_CLASS, with_phrase=False))
        if sr["known"]:
            count = f"{n} left" if n else "in play only"
        else:
            count = f"at least {n} left" if n else "in play; its deck cannot be counted"
        lines.append(f"- {label} ({count}): " + "; ".join(parts))
    if empty:
        if sr["known"]:
            lead = "- none left or in play for: " if not sr["unread"] else "- none among the cards read, for: "
        else:
            lead = "- none in play (its deck cannot be counted) for: "
        lines.append(lead + ", ".join(empty))
    if sr["amp"]:
        lines.append("- spell damage raised by: " + _named(_order(sr["amp"]), PER_CLASS))
    return "\n".join(lines)


# ----------------------------------------------------------- Step 12 (the `plan` community mode): matchup trailer
MATCHUP_HEAD = "COMMUNITY MATCHUP NOTES (from community guides; suggestions, not orders):"
SWARM_COPIES = 10  # `swarm`: at least this many unit copies costing SWARM_COST echo or less in the starting list
SWARM_COST = 3
RANGED_COPIES = 6  # `ranged_units`: at least this many unit copies with RNG RANGED_RNG or more
RANGED_RNG = 6


def starting_list(deck: dict | None) -> dict | None:
    """The enemy's printed starting list {card: copies} from the game side's `deck enemy` answer (each row's `n`, never
    `left`); None when it gives no public list (an imported deck) or cannot be read."""
    if not isinstance(deck, dict) or not deck.get("standard") or not isinstance(deck.get("cards"), list):
        return None
    out: dict = {}
    for c in deck["cards"]:
        if isinstance(c, dict) and c.get("card"):
            try:
                n = int(c.get("n") or 0)
            except (TypeError, ValueError):
                n = 0
            if n > 0:
                out[str(c["card"])] = out.get(str(c["card"]), 0) + n
    return out


def deck_tags(cards: dict | None, extra=()) -> set:
    """The effect tags of a starting list ({card: copies}; `extra`: its Seeker and Legacy names, read for text tags
    only): mine_lessons' EFFECT_TAGS and COMMUNITY_EFFECT_TAGS from the printed text; `push_pull` (this module's
    `forced` class: push, pull, place, swap, take over); `swarm` (SWARM_COPIES unit copies costing SWARM_COST or less);
    `ranged_units` (RANGED_COPIES unit copies with RNG RANGED_RNG or more). Empty with no list or no card data."""
    import mine_lessons as ML  # noqa: PLC0415 (late: the mining module is needed only here)

    if not isinstance(cards, dict) or not data_ok():
        return set()
    db = _db()
    names = [n for n, c in cards.items() if c] + [str(x) for x in extra or () if x]
    out = set(ML.deck_effect_tags(names, db, _SKILLS or {}))
    out |= set(ML.deck_effect_tags(names, db, _SKILLS or {}, getattr(ML, "COMMUNITY_EFFECT_TAGS", {})))
    if any("forced" in card_classes(n) for n in names):
        out.add("push_pull")
    swarm = ranged = 0
    for n, c in cards.items():
        u = db.get(n) or {}
        if u.get("card_type") != "unit" or not isinstance(c, int):
            continue
        cost = u.get("echo_cost")
        if isinstance(cost, int) and cost <= SWARM_COST:
            swarm += c
        if ((u.get("stats") or {}).get("range") or 0) >= RANGED_RNG:
            ranged += c
    if swarm >= SWARM_COPIES:
        out.add("swarm")
    if ranged >= RANGED_COPIES:
        out.add("ranged_units")
    return out


def matchup_trailer(
    own_key: str | None,
    enemy_key: str | None,
    enemy_list: dict | None,
    matchups: list | None,
    own_list: dict | None = None,
    enemy_extra=(),
    own_extra=(),
) -> tuple[str | None, list]:
    """(the community matchup notes for this game, their ids): MATCHUPS_COMMUNITY.json as loaded (`matchups`). An
    entry shows when its `own` / `enemy` is the Seeker's key or "any" and, for each of `own_effects` / `enemy_effects`
    it lists, the deck holds one of them (deck_tags of the starting list; a list not known holds none). File order; a
    text already shown once is not shown again. No cap: every entry whole. (None, []) when nothing shows."""
    if not isinstance(matchups, list):
        return None, []
    ee = deck_tags(enemy_list, enemy_extra) if enemy_list is not None else set()
    oe = deck_tags(own_list, own_extra) if own_list is not None else set()
    lines, ids, texts = [], [], set()
    for m in matchups:
        if not isinstance(m, dict) or m.get("own") not in ("any", own_key) or m.get("enemy") not in ("any", enemy_key):
            continue
        if m.get("own_effects") and not set(m["own_effects"]) & oe:
            continue
        if m.get("enemy_effects") and not set(m["enemy_effects"]) & ee:
            continue
        if m.get("text") in texts:
            continue
        texts.add(m.get("text"))
        lines.append("- " + str(m.get("text")))
        ids.append(m.get("id"))
    if not lines:
        return None, []
    return "\n".join([MATCHUP_HEAD] + lines), ids


def profile_with_matchups(
    deck: dict | None,
    view: dict | None,
    matchups: list | None,
    own_key: str | None,
    enemy_key: str | None,
    own_list: dict | None = None,
    own_extra=(),
    enemy_extra=(),
) -> tuple[str, list]:
    """`threats deck` in the `plan` community mode: profile_text, then the matchup trailer (matchup_trailer, the enemy
    list from `deck`'s printed copies). With no matchups (`None`), or when the profile cannot be read: (profile_text,
    []) byte for byte."""
    base = profile_text(deck, view)
    if matchups is None or not base.startswith(PROFILE_HEAD):
        return base, []
    trailer, ids = matchup_trailer(
        own_key,
        enemy_key,
        starting_list(deck),
        matchups,
        own_list=own_list,
        enemy_extra=enemy_extra,
        own_extra=own_extra,
    )
    return (base + "\n" + trailer, ids) if trailer else (base, [])


# ---------------------------------------------------------------------------------------------- one unit, this round
def _num(v) -> str:
    if isinstance(v, float) and v.is_integer():
        v = int(v)
    return str(v)


RANKS = {"basic": 1, "elite": 2, "unique": 3, "legendary": 4}


def _rank(u: dict) -> int | None:
    for t in u.get("traits") or []:
        if str(t).lower() in RANKS:
            return RANKS[str(t).lower()]
    return None


def _claims(uid: str, view: dict) -> list:
    """The husks the unit is in claim range of now (the view's husks: `mine` lists it; a used husk is gone)."""
    return [
        str(h.get("id"))
        for h in (view or {}).get("husks") or []
        if isinstance(h, dict) and not h.get("used") and uid in [str(x) for x in h.get("mine") or []]
    ]


def own_row(uid: str, view: dict | None) -> dict | None:
    uid = str(uid or "").upper()
    return next(
        (
            u
            for u in (view or {}).get("units") or []
            if isinstance(u, dict) and str(u.get("id")).upper() == uid and (u.get("mine") or uid.startswith("M"))
        ),
        None,
    )


def _skill_level(row: dict, name: str) -> int | None:
    """The level of a skill the row lists ("Resistance 2" -> 2, "Spell Immunity" -> 1), else None."""
    for part in [p.strip() for p in str(row.get("skills") or "").split(",")]:
        m = re.match(rf"^{re.escape(name)}(?:\s+(\d+))?(?:\s+ready)?$", part)
        if m:
            return int(m.group(1) or 1)
    return None


def defences(row: dict) -> dict:
    """The unit's own printed defences that the printed text makes apply now: Spell Immunity ("it may ignore that
    spell"), Heavy (forced movement), Resistance N ("whenever this unit is dealt damage, it suffers N fewer"; Helm of
    Wrath's only at half health or less), Shielded N (only while refreshed), Persist (it may exhaust to survive at 1;
    only while not exhausted)."""
    hp, mx = row.get("hp"), row.get("max_hp")
    half = isinstance(hp, int | float) and isinstance(mx, int | float) and hp * 2 <= mx
    out = {"spell_immunity": _skill_level(row, "Spell Immunity") is not None, "heavy": _skill_level(row, "Heavy")}
    res = _skill_level(row, "Resistance") or 0
    cond = re.search(r"Resistance (\d+) skill is active only when unit's health is lower than or equal than half HP",
                     str(row.get("relic_text") or "") + " " + " ".join(
                         str((_db().get(str(a)) or {}).get("ability_text") or "") for a in row.get("att") or []))  # fmt: skip
    if cond and not half:
        res = max(0, res - int(cond.group(1)))
    out["resistance"] = res
    sh = _skill_level(row, "Shielded") or 0
    out["shielded"] = sh if not row.get("exhausted") else 0
    out["persist"] = _skill_level(row, "Persist") is not None and not row.get("exhausted")
    return out


# Owner's ruling 2026-12-20, as the engine does it: Resistance and Shielded reduce "suffers N damage" (Dire, Death
# Throes, Hazardous) as they reduce "deal N" (every such damage goes through lua/combat.lua Combat.apply_damage, whose
# pipeline runs the reduction handlers of effects/templates.lua whatever the source), unless the effect's own text says
# the damage cannot be reduced, or the dealer has Relentless. Shielded holds only while the unit is refreshed, and a
# unit is exhausted the moment its activation starts (lua/actions.lua), so damage on its own activation start (Dire,
# Noxious Fumes, Hazardous) or as it enters terrain (its own move; a forced move is the only other way in) meets none.
_UNREDUCED = re.compile(r"\bcannot be\b[^.]*\b(?:reduced|prevented|ignored)\b")
_OWN_TURN = re.compile(r"\b(?:activates|starting their activation|entering)\b")


def reduction(s: dict, d: dict) -> int:
    """What the unit's own reductions (defences(): Resistance, Shielded while refreshed) take off one no-roll source."""
    text = s.get("text") or s.get("phrase") or ""
    if s.get("relentless") or _UNREDUCED.search(text):
        return 0
    return (d.get("resistance") or 0) + (0 if _OWN_TURN.search(text) else (d.get("shielded") or 0))


def hard_reduction(s: dict, d: dict) -> int:
    """The part of reduction() that holds all round: Resistance. Shielded holds only until the unit activates, and the
    enemy may play a spell after that (owner's ruling 2026-12-20 asks for Shielded only where the engine would apply
    it), so a verdict never rests on it: a source lethal but for Shielded is lethal, "survives only while refreshed"."""
    text = s.get("text") or s.get("phrase") or ""
    if s.get("relentless") or _UNREDUCED.search(text):
        return 0
    return d.get("resistance") or 0


# Allied absorbs (owner, 2026-12-20), by printed text: "may absorb damage that would be dealt to a nearby ally"
# (Protection, effects/templates.lua: an ally within 1 inch, N times per activation, overflow past its health to the
# target) or "... to an ally within N inches" (Martyr's Vexillum, effects/legacies.lua: no count); "Resistance N skill is
# active for this unit and all nearby allies" (Guardian's Aegis, templates.lua's area reduction: other allies within 1
# inch). The view carries no base sizes, line of effect or Protection uses, so each is stated with its condition.
_ABSORB = re.compile(r"\bmay absorb damage that would be dealt to (?:a nearby ally|an ally within (\d+) inches)")
_AREA_RES = re.compile(r"\bResistance (\d+) skill is active for this unit and all nearby allies\b")


def allied_absorbs(row: dict, view: dict) -> tuple:
    """([absorber], [area reduction]) among the unit's allies on the table: absorber {unit, what, range, hp, count}
    (count: Protection's absorbs per activation), area {unit, what, level, range}."""
    uid = str(row.get("id"))
    absorbers, areas = [], []
    for u in (view or {}).get("units") or []:
        if (
            not isinstance(u, dict)
            or str(u.get("id")) == uid
            or not (u.get("mine") or str(u.get("id")).startswith("M"))
        ):
            continue
        if not isinstance(u.get("hp"), int | float) or u["hp"] <= 0:
            continue
        for where, text in row_segments(u):
            m = _ABSORB.search(text)
            if m:
                rng = f"{m.group(1)} inches" if m.group(1) else "1 inch"
                count = _skill_level(u, "Protection") if not m.group(1) else None
                absorbers.append({"unit": str(u.get("id")), "what": where, "range": rng, "hp": u["hp"], "count": count})
            a = _AREA_RES.search(text)
            if a:
                areas.append({"unit": str(u.get("id")), "what": where, "level": int(a.group(1)), "range": "1 inch"})
    return absorbers, areas


# a condition on where units stand, which the view does not measure: stated, never judged
_POSITION = re.compile(
    r"\b(?:within \d+ inches(?! of that point)|nearby|on that terrain piece|on this terrain|it passes over|"
    r"units that are within \d+ inches from each other)\b"
)


def judge(s: dict, row: dict, view: dict, sr: dict, key: str) -> dict:
    """One source against one own unit this round: {"now": True | False | None, "why": text}. True: public facts allow
    it now; False: they do not (cost above the enemy's echo, an exhausted unit, a defence or a target limit that the
    printed text settles); None: it depends on something the view does not settle (a position, its own trigger)."""
    text = s.get("text") or s.get("phrase") or ""
    d = defences(row)
    if s.get("spell") and d["spell_immunity"]:
        return {"now": False, "why": "it may ignore spells (Spell Immunity)"}
    # Heavy: "Pushing, pulling, placing, and swapping are forced movement effects"; a unit taken over (Entrap the Mind)
    # moves by its own actions, which Heavy does not ignore
    if key == "forced" and d["heavy"] and not re.search(r"\bto control\b", text):
        return {"now": False, "why": "Heavy: it may ignore a forced movement"}
    if key == "exhaust" and row.get("exhausted"):
        return {"now": False, "why": "it is already exhausted"}
    # "non-Seeker" limits the TARGET only as "a non-Seeker unit / enemy" (Demanifest, Entrap the Mind, Twisted Charity's
    # "non-Seeker refreshed unit"); Pact of Demise's "a non-Seeker ally you own" is the caster's own ally, and its rank
    # rule below decides for a Seeker
    if re.search(r"\bnon-Seeker (?:refreshed )?(?:unit|enemy)\b", text) and row.get("seeker"):
        return {"now": False, "why": "a non-Seeker target only"}
    unsure = ""  # a target limit the row cannot settle: "depends" where it would be "now"
    if key == "exhaust":
        if re.search(r"\bExhaust a basic enemy\b", text):
            if _rank(row) is None:  # a row with no rank: never called safe (fix round 2026-12-20, F3)
                unsure = "only a basic unit, and its rank is not shown"
            elif _rank(row) != RANKS["basic"]:
                return {"now": False, "why": "a basic target only"}
        m = re.search(r"\bIf it recovered (\d+) or more health\b", text)
        hp, mx = row.get("hp"), row.get("max_hp")
        if m and isinstance(hp, int | float) and isinstance(mx, int | float) and mx - hp < int(m.group(1)):
            return {"now": False, "why": f"it would recover less than {m.group(1)} health"}
        if re.search(r"\bIf the defender is of this unit's rank or lower\b", text):
            src_row = next((u for u in _enemy_rows(view) if u.get("id") == s.get("unit")), None)
            # a unit not on the table: its card's printed rank (fix round 2026-12-20, F4)
            printed = RANKS.get(str((_db().get(s["card"]) or {}).get("rank") or "").lower())
            mine, theirs = _rank(row), (_rank(src_row) if src_row else printed)
            if mine is not None and theirs is not None and mine > theirs:
                return {"now": False, "why": "only a defender of its rank or lower"}
    if re.search(r"\bnon-Fallen\b", text) and any(str(t) == "Fallen" for t in row.get("traits") or []):
        return {"now": False, "why": "a non-Fallen target only"}
    if re.search(r"\ban enemy of the same rank or lower that are engaged with each other\b", text):
        # the enemy's own ally must be a non-Seeker of the target's rank or higher, engaged with it
        r = _rank(row)
        eng = {str(x) for x in row.get("engaged_with") or []}
        ok = [
            u
            for u in _enemy_rows(view)
            if str(u.get("id")) in eng and not u.get("seeker") and r is not None and (_rank(u) or 0) >= r
        ]
        if not ok:
            why = "it needs an engaged non-Seeker ally of theirs of its rank or higher"
            if r == RANKS["legendary"]:
                why += " (no non-Seeker unit is legendary)"
            return {"now": False, "why": why}
    echo = sr.get("echo")
    # faults8 F3b: a channel costs 1 less for a caster on Arcane terrain; an enemy unit still to activate can be there
    off = 1 if s.get("kind") == "deck" and _db().get(s.get("card"), {}).get("card_type") == "channel" else 0
    off = off if sr.get("arcane") else 0

    def payable(c, cut=off) -> bool:
        return not (isinstance(c, int) and echo is not None and max(0, c - cut) > echo)

    if s["kind"] == "seeker" and not payable(s.get("cost")):
        return {"now": False, "why": f"costs {s.get('cost')}, the enemy has {echo:g} echo"}
    if s["kind"] == "deck":
        # its ways to be played this round: from hand (a copy still to come, its printed cost, and a card in hand: the
        # public hand size, never its contents) or through a reuse effect from a discard (that effect's cost); the
        # enemy picks, so the cheapest way it can use decides (fix round 2, T03)
        hand = sr.get("hand")
        ways = []
        if s.get("left"):
            ways.append(("hand", s.get("printed", s.get("cost"))))
        if s.get("discard") or s.get("yours"):
            ways.append(("discard", s.get("reuse_cost", s.get("cost"))))
        if not any(payable(c) and not (w == "hand" and hand == 0) for w, c in ways):
            if any(w == "hand" and payable(c) for w, c in ways):
                return {"now": False, "why": "needs a draw: its hand is empty"}
            ints = [max(0, c - off) for _w, c in ways if isinstance(c, int)]
            return {"now": False, "why": f"costs {min(ints) if ints else '?'}, the enemy has {echo:g} echo"}
        if off and not any(payable(c, 0) and not (w == "hand" and hand == 0) for w, c in ways):
            s["arcane_only"] = sr["arcane"]  # payable only with the Arcane discount (said with the source)
    # a retaliation answers your attack whether the unit is refreshed or exhausted (rules 6.6)
    m = re.search(r"\bWhenever a (hit|graze) is scored against this unit, it may retaliate\b", text)
    if m:
        if s["kind"] != "table":  # not on the table yet (fix round 2026-12-20, F5)
            return {"now": None, "why": f"once that unit is in play: if this unit attacks it and scores a {m.group(1)}"}
        return {"now": None, "why": f"only if this unit attacks it and scores a {m.group(1)}"}
    if s["kind"] == "table" and s.get("exhausted") and key in ("forced", "exhaust", "extra", "reach"):
        return {"now": False, "why": "it has activated this round"}
    if re.search(r"\bperforms a ranged attack\b[^.]*\.[^.]*\bexhaust the defender\b", text):
        return {"now": None, "why": "if its ranged attack targets it"}
    if s["kind"] == "table" and re.search(r"\bengaged with this unit activates\b", text):
        eng = {str(x) for x in row.get("engaged_with") or []}
        if str(s.get("unit")) not in eng:
            return {"now": False, "why": "only to a unit engaged with it"}
        return {"now": True, "why": "it is engaged with it"}
    if re.search(r"\bback to the attacker\b", text):
        return {"now": None, "why": "only if this unit attacks"}
    if re.search(r"\bengaged with one of those allies\b", text):
        # S350 (step 13 M1, C1: Somber Surrender + Essence Burst on an engaged unit was never counted): Essence Burst
        # ("Whenever one or more allies you own recover health from a spell you play, deal damage equal to that
        # spell's cost to one enemy engaged with one of those allies") reaches this unit through a WOUNDED unit of
        # theirs engaged with it (a unit at full health recovers nothing); none such: not now
        eng = {str(x) for x in row.get("engaged_with") or []}
        hurt = [
            str(u.get("id"))
            for u in _enemy_rows(view)
            if str(u.get("id")) in eng
            and isinstance(u.get("hp"), int | float)
            and isinstance(u.get("max_hp"), int | float)
            and u["hp"] < u["max_hp"]
        ]
        if not hurt:
            return {"now": False, "why": "no wounded unit of theirs is engaged with it (its heal must heal one)"}
        return {"now": True, "why": f"a healing spell of theirs on {', '.join(hurt)} (wounded, engaged with it)"}
    m = _POSITION.search(text)
    if m:
        return {"now": None, "why": f"if: {m.group(0)}" + (f"; {unsure}" if unsure else "")}
    if unsure:
        return {"now": None, "why": unsure}
    return {"now": True, "why": ""}


def amp_now(sr: dict) -> int:
    """The most a spell's damage is raised this round: an enemy unit on the table that has not activated (Empower
    Spell, Witchcraft: during its activation)."""
    return max([a.get("bonus") or 0 for a in sr["amp"] if a["kind"] == "table" and not a.get("exhausted")] + [0])


def bound(s: dict, sr: dict, deck: dict | None, view: dict | None = None):
    """(at most, the rule) for a varying amount, from its printed words and public facts; None when no bound is known.
    X damage paid in echo: the enemy's echo (+2 at 6 or more, Liastrum Decimation's words); the cost of a card from its
    deck: the dearest card on its known list; that spell's cost: its dearest healing spell."""
    text = s.get("text") or ""
    echo = sr.get("echo")
    if re.search(r"\bDeal X damage\b", text) and echo is not None:
        m = re.search(r"If X is (\d+) or greater, deal X\+(\d+)", text)
        e = int(echo)

        def dealt(x: int) -> int:
            return x + int(m.group(2)) if m and x >= int(m.group(1)) else x

        rule = "X is the echo it pays"
        # S350 (step 13 M1 / A15, 004 p1: X = 7 cost 11 beside Disruptor 4): the seat's Disruptor raises the price of
        # a cast in its bearer's activation or an enemy's within 3" of it; the most stays the echo (a caster farther
        # off pays none), the figure under it is said
        dis = [
            (lv, str(u.get("id")))
            for u in (view or {}).get("units") or []
            if isinstance(u, dict) and u.get("mine") and (lv := _skill_level(u, "Disruptor"))
        ]
        if dis:
            lv, uid = max(dis)
            rule += (
                f'; a caster within 3" of {uid} pays Disruptor {lv} more: X up to {max(0, e - lv)} there '
                f"({dealt(max(0, e - lv))} damage)"
            )
        return dealt(e), rule
    if re.search(r"equal to the cost of the banished card", text) and sr.get("known"):
        costs = [_cost(c["card"]) for c in (deck or {}).get("cards") or [] if isinstance(c, dict)]
        costs = [c for c in costs if isinstance(c, int)]
        if costs:
            return max(costs), "the cost of a card from its deck"
    if re.search(r"equal to that spell's cost", text):
        # S350 (step 13 M1): only a healing spell it can play from a pile you see (its discard or yours, through a
        # reuse effect, within its echo): a copy merely on its list gives no figure (owner question P1, open)
        echo = sr.get("echo")
        heals = [
            (x.get("printed"), x["card"])
            for x in sr["classes"]["heal"]
            if x["kind"] == "deck"
            and x.get("spell")
            and (x.get("discard") or x.get("yours"))
            and isinstance(x.get("printed"), int)
            and (echo is None or not isinstance(x.get("reuse_cost"), int) or x["reuse_cost"] <= echo)
        ]
        if heals:
            c, card = max(heals)
            return c, f"the cost of {card}, a healing spell it can play from a discard"
    return None


def unit_facts(uid: str, deck: dict | None, view: dict | None) -> dict | None:
    """What `threats <own unit>` and the pointer read for own unit `uid`: {row, known, piles, defences, echo, facts:
    {class: {now, later, blocked, depends, lethal, ...}}}; None when the view has no such unit of the seat."""
    view = view if isinstance(view, dict) else {}
    row = own_row(uid, view)
    if row is None:
        return None
    uid = str(row.get("id"))
    sr = sources(deck, view)
    out: dict = {
        "row": row,
        "known": sr["known"],
        "piles": sr["piles"],
        "echo": sr["echo"],
        "defences": defences(row),
        "facts": {},
        "claims": _claims(uid, view),
    }
    hp = row.get("hp")
    d = out["defences"]
    amp = amp_now(sr)
    for key in UNIT_CLASSES:
        srcs = _order(sr["classes"][key])
        if not srcs:
            continue
        f = {"now": [], "later": [], "blocked": [], "depends": [], "lethal": [], "short": [], "varies": []}
        for s in srcs:
            j = judge(s, row, view, sr, key)
            s = dict(s, why=j["why"])
            if j["now"] is True:
                f["now"].append(s)
            elif j["now"] is None:
                f["depends"].append(s)
            elif (
                s["kind"] in ("deck", "seeker")
                and ("costs" in j["why"] or "draw" in j["why"])
                or s["kind"] == "table"
                and "activated" in j["why"]
            ):
                f["later"].append(s)
            else:
                f["blocked"].append(s)
        if key == "no_roll":
            for s in f["now"]:
                amt = s.get("amount")
                # the verdict rests on Resistance only; Shielded (sh) is named where it alone keeps the unit alive
                res = hard_reduction(s, d)
                sh = reduction(s, d) - res
                if amt is None:
                    b = bound(s, sr, deck, view)
                    s["bound"] = b
                    if b and isinstance(hp, int | float) and b[0] + (amp if s.get("spell") else 0) - res >= hp:
                        f["lethal"].append(s)
                        s["raw"] = b[0] + (amp if s.get("spell") else 0)
                        if sh and s["raw"] - res - sh < hp:
                            s["shield_only"] = sh
                    else:
                        f["varies"].append(s)
                    continue
                base = s.get("base") if s.get("base") is not None else amt
                eff = base + (amp if s.get("spell") else 0) - res
                s["effective"] = eff
                cond = s.get("cond")
                if isinstance(hp, int | float) and eff >= hp:
                    f["lethal"].append(s)
                    s["raw"] = eff + res
                    if sh and eff - sh < hp:
                        s["shield_only"] = sh
                elif cond and isinstance(hp, int | float) and cond[0] + (amp if s.get("spell") else 0) - res >= hp:
                    s["why"] = f"{cond[0]} if {cond[1]}"
                    f["depends"].append(s)
                else:
                    f["short"].append(s)
            _absorbed(f["lethal"], row, view, d, hp)
            if not f["lethal"]:
                f["sum"] = no_roll_sum(f["now"], sr, amp, hp)
        out["facts"][key] = f
    return out


def no_roll_sum(now: list, sr: dict, amp: int, hp) -> dict | None:
    """Faults8 gap 3a (b7p_s4 R5, Griza at 5/14: three spell hits of 3 in the round, none lethal alone, no warning): the
    most damage with no roll the enemy can deal this round from the public sources it has shown and that its hand does
    not hide: the copies its discard reuse effects reach now (its Legacy's Runefold Acquisition), each at that way's
    cost, within its echo and one channel per activation it has left (rules 7.1: a channel from the discard spends that
    activation's channel; a swift has no such limit; the unit active now counts while it has played no channel, the
    view's `channel_played`). The Arcane discount (1 off a channel) is a caster's standing on the terrain in its own
    activation: at most one channel per enemy unit still to act that can reach Arcane terrain (`arcane_n`; gap 3a fix
    round: it was given to every channel once any one unit could). A spell-damage raiser of a unit still to activate
    (Empower Spell) counts once (it holds during that unit's own activation only). {"total", "parts": [(card, copies)],
    "echo"} when the total reaches `hp`, else None. An upper bound: the enemy may hold other plans; never a certainty.
    Its hand is hidden and never summed: damage cast from hand is not caught here."""
    echo, acts = sr.get("echo"), sr.get("acts")
    if not (_isnum(hp) and _isnum(echo)):
        return None
    arc_n = int(sr.get("arcane_n") or 0)
    items = []
    for s in now:
        if s.get("kind") != "deck" or not s.get("discard") or not _isnum(s.get("effective")):
            continue
        cost = s.get("reuse_cost")
        if not isinstance(cost, int):
            continue
        channel = _db().get(s["card"], {}).get("card_type") == "channel"
        dmg = s["effective"] - (amp if s.get("spell") else 0)
        if dmg <= 0:
            continue
        items += [(s["card"], dmg, cost, channel)] * int(s["discard"])
    items = items[:10]  # (a few copies: every subset is tried)
    best, pick = 0, ()
    for mask in range(1, 1 << len(items)):
        chosen = [items[i] for i in range(len(items)) if mask >> i & 1]
        off = min(arc_n, sum(1 for c in chosen if c[3] and c[2] > 0))
        if sum(c[2] for c in chosen) - off > echo or (isinstance(acts, int) and sum(c[3] for c in chosen) > acts):
            continue
        tot = sum(c[1] for c in chosen)
        if tot > best:
            best, pick = tot, tuple(chosen)
    if not pick:
        return None
    total = best + (amp if amp else 0)
    if total < hp:
        return None
    parts: dict = {}
    for c in pick:
        parts[c[0]] = parts.get(c[0], 0) + 1
    return {"total": total, "parts": list(parts.items()), "echo": echo}


def _absorbed(lethal: list, row: dict, view: dict, d: dict, hp) -> None:
    """For each lethal source, the allies whose absorb would save the unit (`saved_by`) and the area reductions that
    would (`area_saves`), as the engine applies them: an absorber takes the damage before the unit's own reductions, up
    to its health, and the rest goes on to the unit, still reduced (FAQ p34, effects/templates.lua); an area Resistance
    takes its level off like the unit's own. None for a Relentless dealer (its damage cannot be absorbed or reduced).
    The unit's own reduction is its Resistance only (hard_reduction): a save never rests on Shielded."""
    absorbers, areas = allied_absorbs(row, view)
    for s in lethal:
        s["saved_by"], s["area_saves"] = [], []
        if s.get("relentless") or not isinstance(hp, int | float) or not isinstance(s.get("raw"), int | float):
            continue
        raw, res = s["raw"], hard_reduction(s, d)
        for a in absorbers:
            if max(0, raw - min(raw, a["hp"]) - res) < hp:
                s["saved_by"].append(a)
        if not _UNREDUCED.search(s.get("text") or ""):
            for a in areas:
                if raw - res - a["level"] < hp:
                    s["area_saves"].append(a)


def _amt_text(s: dict, amp: int, d: dict) -> str:
    # Shielded, where it alone keeps the unit alive: the source stays lethal, with its own words (fix round, F2)
    sh = f"; survives only while refreshed (Shielded {s['shield_only']})" if s.get("shield_only") else ""
    if s.get("bound"):
        b, why = s["bound"]
        return f" (the amount varies: at most {b}, {why}{sh})"
    if s.get("amount") is None:
        return " (the amount varies)"
    parts = [str(s.get("base") if s.get("base") is not None else s["amount"])]
    if s.get("spell") and amp:
        parts.append(f"+{amp} raised")
    res = hard_reduction(s, d)
    if res:
        parts.append(f"-{res} its own reduction")
    tail = f" = {s.get('effective')}" if len(parts) > 1 and s.get("effective") is not None else ""
    cond = s.get("cond")
    more = f"; {cond[0]} if {cond[1]}" if cond else ""
    return " (" + " ".join(parts) + tail + more + sh + ")"


def _label(s: dict) -> str:
    return f"{s.get('unit')} {s['card']}" if s["kind"] == "table" else s["card"]


def _first(names: list, k: int) -> str:
    """The first k names, the rest counted."""
    return ", ".join(names[:k]) + (f", +{len(names) - k} more" if len(names) > k else "")


def _enough_for(group: list, lethal: list, k: int) -> str:
    """The tail when the ally saves the unit from only some of the lethal sources: ', enough for: A, B' or, when that
    is shorter, ', not enough for: C' (the lethal list is never written again per ally; at most k names, the rest
    counted)."""
    if len(group) == len(lethal):
        return ""
    ids = {id(s) for s in group}
    yes = _first(list(dict.fromkeys(_label(s) for s in group)), k)
    no = _first(list(dict.fromkeys(_label(s) for s in lethal if id(s) not in ids)), k)
    return f", enough for: {yes}" if len(yes) <= len(no) else f", not enough for: {no}"


def _absorb_words(lethal: list, k_abs: int = 3, k: int = PER_CLASS) -> list:
    """The view's way for attacks ("kill X% while E4 absorbs"): the lethal verdict stands, and the allies whose absorb
    or area Resistance would save the unit are named, each with the range the view does not measure: at most k_abs of
    each kind (those that save it from the most first), the rest counted; an ally that saves it from the same sources
    as the one before it says so instead of naming them again."""
    out = []

    def grouped(field: str) -> list:
        by: dict = {}
        for s in lethal:
            for a in s.get(field) or []:
                by.setdefault((a["unit"], a["what"]), (a, []))[1].append(s)
        return sorted(by.values(), key=lambda x: -len(x[1]))

    def tails(groups: list) -> list:
        out, prev = [], None
        for _a, group in groups[:k_abs]:
            ids = {id(s) for s in group}
            out.append(", the same" if ids == prev and len(group) < len(lethal) else _enough_for(group, lethal, k))
            prev = ids
        return out

    groups = grouped("saved_by")
    if groups:
        words = []
        for (a, _group), tail in zip(groups, tails(groups), strict=False):
            cond = f"if within {a['range']} of it" + (", with an absorb left" if a.get("count") else "")
            words.append(f"{a['unit']} {a['what']} ({cond}{tail})")
        if len(groups) > k_abs:
            words.append(f"+{len(groups) - k_abs} more")
        out.append("unless absorbed: " + ", ".join(words))
    groups = grouped("area_saves")
    for (a, _group), tail in zip(groups, tails(groups), strict=False):
        out.append(
            f"{a['level']} less if within {a['range']} of {a['unit']} ({a['what']}: area Resistance {a['level']})"
            + tail
        )
    if len(groups) > k_abs:
        out.append(f"+{len(groups) - k_abs} more area Resistance")
    return out


UNIT_BOUND = 1800  # the reply's bound, in characters
# the detail of `threats <your unit>`, step by step until the reply is within UNIT_BOUND: per group the sources named
# (k, the rest counted), the allies named per kind of absorb, the phrase length in "now" (0: names only), and the groups
# given as a count alone. The last step names one source a group; every class line keeps its verdict first.
UNIT_STEPS = (
    {"k": PER_CLASS, "abs": 3, "n": 70, "counted": ()},
    {"k": 3, "abs": 2, "n": 0, "counted": ()},
    {"k": 2, "abs": 1, "n": 0, "counted": ("later", "blocked")},
    {"k": 1, "abs": 1, "n": 0, "counted": ("later", "blocked", "depends")},
)


def _some(texts: list, srcs: list, k: int) -> str:
    """The first k texts, the rest counted (with the copies a deck source can still bring)."""
    out = texts[:k]
    rest = srcs[k:]
    if rest:
        c = sum(copies(s) for s in rest)
        out.append(f"+{len(rest)} more" + (f" ({c} cop{'ies' if c != 1 else 'y'})" if c else ""))
    return "; ".join(out)


def unit_text(uid: str, deck: dict | None, view: dict | None) -> str:
    if not data_ok():
        return UNAVAILABLE
    f = unit_facts(uid, deck, view)
    if f is None:
        return f"threats: {str(uid).upper()} is not one of your units on the table"
    t = ""
    for step in UNIT_STEPS:
        t = _unit_render(f, deck, view, step)
        if len(t) <= UNIT_BOUND:
            break
    return t


def _unit_render(f: dict, deck: dict | None, view: dict | None, step: dict) -> str:
    k, n, counted = step["k"], step["n"], step["counted"]
    row = f["row"]
    tags = [t for key, t in (("carrier", "relic carrier"), ("seeker", "your Seeker")) if row.get(key)]
    echo = f["echo"]
    head = (
        f"THREATS to {row.get('id')} ({row.get('card')}, hp {_num(row.get('hp'))}/{_num(row.get('max_hp'))}"
        + (f"; {', '.join(tags)}" if tags else "")
        + ") this round"
        + (f", enemy echo {echo:g}" if echo is not None else "")
        + "; public only, facts not forecasts:"
    )
    if not f["piles"]:
        return head + "\n  the enemy's piles cannot be read now; try again at your next decision"
    lines = [head]
    if not f["known"]:
        lines.append("  " + UNKNOWN_LIST)
    d = f["defences"]
    own = []
    if d["spell_immunity"]:
        own.append("Spell Immunity (it may ignore spells)")
    if d["heavy"]:
        own.append("Heavy (it may ignore forced movement)")
    if d["resistance"]:
        own.append(f"Resistance {d['resistance']}")
    if d["shielded"]:
        own.append(f"Shielded {d['shielded']} (while refreshed)")
    if d["persist"]:
        own.append("Persist (it may exhaust to survive lethal damage at 1)")
    if own:
        lines.append("  its own defences now: " + "; ".join(own))
    sr = sources(deck, view)
    amp = amp_now(sr)

    none = []
    for key in UNIT_CLASSES:
        x = f["facts"].get(key)
        if not x:
            none.append(LABEL[key])
            continue
        parts = []
        if key == "no_roll":
            if x["lethal"]:
                # the verdict first: a cut list still says the unit can be defeated, and how many more could
                lead = "could defeat it alone this round" if not d["persist"] else "could deal its health this round"
                parts.append(
                    f"{lead}: "
                    + _some([_src_text(s, False) + _amt_text(s, amp, d) for s in x["lethal"]], x["lethal"], k)
                )
                parts += _absorb_words(x["lethal"], step["abs"], k)
            if x["short"]:
                parts.append(
                    "each less than its health: "
                    + _some([_src_text(s, False) + _amt_text(s, amp, d) for s in x["short"]], x["short"], k)
                )
            if x["varies"]:
                parts.append(_some([_src_text(s, False) + _amt_text(s, amp, d) for s in x["varies"]], x["varies"], k))
        elif key == "forced":
            if f["claims"]:
                parts.append(f"it is in claim range of {', '.join(f['claims'])}")
            if x["now"]:
                parts.append("now: " + _named(x["now"], k, with_phrase=bool(n), n=n or 70))
        else:
            if key == "removal" and row.get("engaged_with"):
                parts.append("it is engaged with " + ", ".join(str(e) for e in row["engaged_with"]))
            if x["now"]:
                parts.append("now: " + _named(x["now"], k, with_phrase=bool(n), n=n or 70))
        if x["depends"]:
            dep = _merge(x["depends"])
            if "depends" in counted:
                parts.append(f"depends on what the view does not settle: {len(dep)}, not named (the reply's limit)")
            else:
                parts.append(
                    "depends on what the view does not settle: "
                    + _some([_src_text(s, False) + f" ({s['why']})" for s in dep], dep, k)
                )
        if x["later"]:
            later = _merge(x["later"])
            lead = "not this round" + (f" (enemy echo {echo:g})" if echo is not None else "")
            if "later" in counted:
                parts.append(f"{lead}: {len(later)}, not named (the reply's limit)")
            else:
                parts.append(
                    f"{lead}: "
                    + _some(
                        [_src_text(s, False) + (f" ({s['why']})" if "draw" in s.get("why", "") else "") for s in later],
                        later,
                        k,
                    )
                )
        if x["blocked"]:
            blocked = _merge(x["blocked"])
            if "blocked" in counted:
                parts.append(f"cannot affect it: {len(blocked)}, not named (the reply's limit)")
            else:
                parts.append(
                    "cannot affect it: " + _some([_src_text(s, False) + f" ({s['why']})" for s in blocked], blocked, k)
                )
        if not parts:
            none.append(LABEL[key])
            continue
        lines.append(f"- {LABEL[key]}: " + "; ".join(parts))
    if none:
        lines.append(
            ("- none left or in play for: " if f["known"] else "- none in play (its deck cannot be counted) for: ")
            + ", ".join(none)
        )
    return "\n".join(lines)


# ---------------------------------------------------------------------------------------------- the pointer
def pointer_units(d: dict, view: dict | None, deck_fn) -> list:
    """The own unit the view's pointer names at decision `d`: [(uid, [classes])] or []. It holds at the activation
    menu of an own relic carrier or the seat's Seeker when, this round, a class the enemy can use now bites: a card or
    effect whose damage without a roll, after its own defences, reaches its health (Persist not ready), a forced
    movement while it is in claim range of a husk, or a removal. `deck_fn` gives the `deck enemy` answer (a dict, or a
    function called only after the cheap checks pass)."""
    if not isinstance(d, dict) or d.get("type") != "action_choose_action" or not d.get("own_activation"):
        return []
    row = own_row(str(d.get("unit") or ""), view)
    if row is None or not (row.get("carrier") or row.get("seeker")) or (row.get("hp") or 0) <= 0:
        return []
    if not data_ok():
        return []
    deck = deck_fn() if callable(deck_fn) else deck_fn
    f = unit_facts(str(row.get("id")), deck, view)
    if not f or not f["piles"]:
        return []
    why = []
    nr = f["facts"].get("no_roll")
    if nr and not f["defences"]["persist"] and any(s.get("amount") is not None for s in nr["lethal"]):
        why.append("no_roll")
    fo = f["facts"].get("forced")
    if fo and f["claims"] and fo["now"]:
        why.append("forced")
    rm = f["facts"].get("removal")
    if rm and rm["now"]:
        why.append("removal")
    return [(str(row.get("id")), why)] if why else []
