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
UNIT_CLASSES = ("removal", "no_roll", "forced", "extra", "reach")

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
        r"\bchoose a non-Seeker enemy to control\b",
    ),
    # an attack outside the usual one per action: a free or granted attack, several attacks in one action, an attack
    # outside its activation, a refresh (it activates again)
    "extra": (
        r"\b[Rr]efresh an ally\b",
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
        r"\bchoose a non-Seeker enemy to control\b",
    ),
    # a unit of the agent's moved by the enemy: pushed, pulled, placed or swapped; or a husk moved from under it
    "forced": (
        r"\b[Pp]ush(?:es)? (?:the defender|those units|damaged units)\b",
        r"\bpull the defender\b",
        r"\bgain Knockback\b",
        r"\b[Pp]lace a unit anywhere within \d+ inches\b",
        r"\b[Ss]wap the positions of two units\b",
        r"\b[Pp]lace the chosen husk\b",
    ),
    # a unit of the agent's taken off the table with no damage: defeated outright or returned to its owner's hand
    "removal": (
        r"(?:^|[.:]\s+)Defeat\b[^.]*\band an enemy\b",
        r"\b[Rr]eturn a non-Seeker unit\b[^.]*\bto its owner's hand\b",
    ),
    # a spell of the agent's cancelled before it resolves
    "cancel": (r"\bcancel (?:it|that spell)\b",),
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
    "forced": r"\b(?:push|pull|place|swap)",
    "removal": r"\b(?:defeat|return|banish)",
    "cancel": r"\bcancel",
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
                    "phrase": ph,
                    "text": text,
                    "exhausted": bool(u.get("exhausted")),
                    "cost": 0,
                    "spell": False,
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
    return {
        "classes": out,
        "amp": amp,
        "known": known,
        "piles": bool(deck.get("piles")),
        "unread": unread,
        "echo": echo if isinstance(echo, int | float) else None,
        # the enemy's PUBLIC hand size (never its contents): with 0 in hand nothing is played from hand this round
        "hand": hand if isinstance(hand, int) else None,
    }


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
            parts.append("in play: " + _named(fixed, PER_CLASS, with_phrase=False))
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


# a damage text that says "is dealt" (Resistance, Shielded: "whenever it is dealt damage") is settled; "suffers N
# damage" (Dire, Death Throes, Hazardous) is not settled by printed text against those defences: stated, no verdict
_DEALT = re.compile(r"\b[Dd]eal\b")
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
    if key == "forced" and d["heavy"]:
        return {"now": False, "why": "Heavy: it may ignore a forced movement"}
    # "non-Seeker" limits the TARGET only as "a non-Seeker unit / enemy" (Demanifest, Entrap the Mind); Pact of Demise's
    # "a non-Seeker ally you own" is the caster's own ally, and its rank rule below decides for a Seeker
    if re.search(r"\bnon-Seeker (?:unit|enemy)\b", text) and row.get("seeker"):
        return {"now": False, "why": "a non-Seeker target only"}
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

    def payable(c) -> bool:
        return not (isinstance(c, int) and echo is not None and c > echo)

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
            ints = [c for _w, c in ways if isinstance(c, int)]
            return {"now": False, "why": f"costs {min(ints) if ints else '?'}, the enemy has {echo:g} echo"}
    if s["kind"] == "table" and s.get("exhausted") and key in ("forced", "extra", "reach"):
        return {"now": False, "why": "it has activated this round"}
    if s["kind"] == "table" and re.search(r"\bengaged with this unit activates\b", text):
        eng = {str(x) for x in row.get("engaged_with") or []}
        if str(s.get("unit")) not in eng:
            return {"now": False, "why": "only to a unit engaged with it"}
        return {"now": True, "why": "it is engaged with it"}
    if re.search(r"\bback to the attacker\b", text):
        return {"now": None, "why": "only if this unit attacks"}
    if re.search(r"\bengaged with one of those allies\b", text):
        return {"now": None, "why": "when its spell heals a unit engaged with this one"}
    m = _POSITION.search(text)
    if m:
        return {"now": None, "why": f"if: {m.group(0)}"}
    return {"now": True, "why": ""}


def amp_now(sr: dict) -> int:
    """The most a spell's damage is raised this round: an enemy unit on the table that has not activated (Empower
    Spell, Witchcraft: during its activation)."""
    return max([a.get("bonus") or 0 for a in sr["amp"] if a["kind"] == "table" and not a.get("exhausted")] + [0])


def bound(s: dict, sr: dict, deck: dict | None):
    """(at most, the rule) for a varying amount, from its printed words and public facts; None when no bound is known.
    X damage paid in echo: the enemy's echo (+2 at 6 or more, Liastrum Decimation's words); the cost of a card from its
    deck: the dearest card on its known list; that spell's cost: its dearest healing spell."""
    text = s.get("text") or ""
    echo = sr.get("echo")
    if re.search(r"\bDeal X damage\b", text) and echo is not None:
        m = re.search(r"If X is (\d+) or greater, deal X\+(\d+)", text)
        e = int(echo)
        return (e + int(m.group(2)) if m and e >= int(m.group(1)) else e), "X is the echo it pays"
    if re.search(r"equal to the cost of the banished card", text) and sr.get("known"):
        costs = [_cost(c["card"]) for c in (deck or {}).get("cards") or [] if isinstance(c, dict)]
        costs = [c for c in costs if isinstance(c, int)]
        if costs:
            return max(costs), "the cost of a card from its deck"
    if re.search(r"equal to that spell's cost", text):
        heals = [x.get("cost") for x in sr["classes"]["heal"] if x["kind"] == "deck" and x.get("spell")]
        heals = [c for c in heals if isinstance(c, int)]
        if heals:
            return max(heals), "the cost of its healing spell"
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
        f = {"now": [], "later": [], "blocked": [], "depends": [], "lethal": [], "short": [], "varies": [], "open": []}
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
                text = s.get("text") or ""
                res = (d["resistance"] + d["shielded"]) if _DEALT.search(text) else 0
                unsettled = (d["resistance"] or d["shielded"]) and not _DEALT.search(text)
                if amt is None:
                    b = bound(s, sr, deck)
                    s["bound"] = b
                    if b and isinstance(hp, int | float) and b[0] + (amp if s.get("spell") else 0) - res >= hp:
                        f["lethal"].append(s)
                    else:
                        f["varies"].append(s)
                    continue
                base = s.get("base") if s.get("base") is not None else amt
                eff = base + (amp if s.get("spell") else 0) - res
                s["effective"] = eff
                cond = s.get("cond")
                if unsettled:
                    f["open"].append(s)
                elif isinstance(hp, int | float) and eff >= hp:
                    f["lethal"].append(s)
                elif cond and isinstance(hp, int | float) and cond[0] + (amp if s.get("spell") else 0) - res >= hp:
                    s["why"] = f"{cond[0]} if {cond[1]}"
                    f["depends"].append(s)
                else:
                    f["short"].append(s)
        out["facts"][key] = f
    return out


def _amt_text(s: dict, amp: int, d: dict) -> str:
    if s.get("bound"):
        b, why = s["bound"]
        return f" (the amount varies: at most {b}, {why})"
    if s.get("amount") is None:
        return " (the amount varies)"
    parts = [str(s.get("base") if s.get("base") is not None else s["amount"])]
    if s.get("spell") and amp:
        parts.append(f"+{amp} raised")
    res = (d["resistance"] + d["shielded"]) if _DEALT.search(s.get("text") or "") else 0
    if res:
        parts.append(f"-{res} its own reduction")
    tail = f" = {s.get('effective')}" if len(parts) > 1 and s.get("effective") is not None else ""
    cond = s.get("cond")
    more = f"; {cond[0]} if {cond[1]}" if cond else ""
    return " (" + " ".join(parts) + tail + more + ")"


def unit_text(uid: str, deck: dict | None, view: dict | None) -> str:
    if not data_ok():
        return UNAVAILABLE
    f = unit_facts(uid, deck, view)
    if f is None:
        return f"threats: {str(uid).upper()} is not one of your units on the table"
    row = f["row"]
    tags = [t for k, t in (("carrier", "relic carrier"), ("seeker", "your Seeker")) if row.get(k)]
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
                lead = "could defeat it alone this round" if not d["persist"] else "could deal its health this round"
                parts.append(f"{lead}: " + "; ".join(_src_text(s, False) + _amt_text(s, amp, d) for s in x["lethal"]))
            if x["short"]:
                parts.append(
                    "each less than its health: "
                    + "; ".join(_src_text(s, False) + _amt_text(s, amp, d) for s in x["short"])
                )
            if x["varies"]:
                parts.append("; ".join(_src_text(s, False) + _amt_text(s, amp, d) for s in x["varies"]))
            if x["open"]:
                parts.append(
                    "against its Resistance / Shielded, not settled by the text: "
                    + "; ".join(_src_text(s, True, 70) + f" ({s.get('amount')})" for s in x["open"])
                )
        elif key == "forced":
            if f["claims"]:
                parts.append(f"it is in claim range of {', '.join(f['claims'])}")
            if x["now"]:
                parts.append("now: " + _named(x["now"], PER_CLASS, n=70))
        else:
            if key == "removal" and row.get("engaged_with"):
                parts.append("it is engaged with " + ", ".join(str(e) for e in row["engaged_with"]))
            if x["now"]:
                parts.append("now: " + _named(x["now"], PER_CLASS, n=70))
        if x["depends"]:
            parts.append(
                "depends on what the view does not settle: "
                + "; ".join(_src_text(s, False) + f" ({s['why']})" for s in _merge(x["depends"])[:PER_CLASS])
            )
        if x["later"]:
            parts.append(
                "not this round"
                + (f" (enemy echo {echo:g})" if echo is not None else "")
                + ": "
                + "; ".join(
                    _src_text(s, False) + (f" ({s['why']})" if "draw" in s.get("why", "") else "")
                    for s in _merge(x["later"])[:PER_CLASS]
                )
                + (f"; +{len(x['later']) - PER_CLASS} more" if len(x["later"]) > PER_CLASS else "")
            )
        if x["blocked"]:
            parts.append(
                "cannot affect it: "
                + "; ".join(_src_text(s, False) + f" ({s['why']})" for s in _merge(x["blocked"])[:PER_CLASS])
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
