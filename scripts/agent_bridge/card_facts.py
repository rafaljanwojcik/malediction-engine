"""Card facts in a note: the claims a note makes next to an exact card name that the card data can settle, checked.

`check(text) -> (refusals, checked_n)`: the sentences naming each wrong claim and the true fact, and how many claims
were checked (passed or not). Used by the lessons (`check_lesson`, `check_consolidated`) and the game plan's note field
(game_plan.py imports this module lazily).

The claims read, each in the same clause as an exact card name (data/card_database.json; a Seeker also by its short
name: "In'Gor", "Vorendal", "Sigrith"; a unit also in the plural: "Deadeye Archers"):
- the echo cost: `<Card> (N)` (a spell or an item), `<Card> (N echo)`, `<Card> (N-echo)`, `<Card> costs N` (not
  "costs N VP / points / mastery / AP / cards / damage"), `<Card> is a N-echo ...`, `a N-echo <Card>`;
- a skill's AP cost: `<Skill> (N AP)` (data/skill_taxonomy.json `ap_cost`);
- a stat: `RNG|SPD|DEF|ACC N` (any case, or the word: "range 8"), `HP N`, `N HP`, `POW h` or `POW h/g` ("pow",
  "power"), right after the name, after `has`, or as an item in its brackets;
- health: a figure at or below the printed HP is the unit's current health ("Vorendal (6 HP) fled") and is not read,
  unless the wording claims the printed stat: `has HP N`, `HP N on the card` / `printed`, or a stat line (two or more
  stats together: "(12 HP, DEF 12)"). A figure above the printed HP is always wrong;
- a skill and its level: `<Card> (<Skill>[ N], ...)`, `<Card>'s <Skill>`, `<Card> has <Skill>`, `<Card> with <Skill>`
  (the card the subject); a skill any deck card, Legacy or other skill can give a unit passes on any unit, and its
  level is then not checked;
- a spell's damage: `<Spell> deals N`, `<Spell> (N damage)`: N must be a number of the card's text;
- a relic presented as a unit's or Seeker's own: `<Unit>'s <Relic>`, `<Unit> (<Relic>)`; S298 also `<Relic> <Unit>`
  ("Helm of Wrath Vorendal"), `<Unit>: <Relic>` ("Kar-Mamok: Tempest Scepter shooter"), `<Unit> has <Relic>`; a
  deck named by its Legacy's short name ("Liena: Tempest Scepter") is read as an owner too;
- a deck card credited to a Seeker: `<Seeker>'s <Card>` (a spell, an item or a unit) must be in a deck listed for that
  Seeker (data/card_effect_tags.json "decks").

Everything else passes unread: readings of rules, partial names ("Herald"), plans. Precision comes first (a false
refusal blocks a true note), so a claim with any qualifier ("+2", "with", "while", "left", "charging", a lower-case
skill) is not read. Without the card data nothing is checkable: `check` returns `([], 0)`.

Stated limits (false facts that pass, left so because reading them would refuse true notes):
- a unit's bare number in brackets (`Champion of Drav (7)`: its cost, its copies or its health);
- health written in lower case (`6 hp`) or below the printed HP without the printed wording;
- a wrong level of a skill some card can grant (`Thundersteps (Berserk 3)`): the level may be a granted one;
- a damage figure that matches any number in the card's text;
- the Seeker check knows only the listed decks: a card an imported deck adds is refused when credited to its Seeker
  (`<Seeker>'s <Card>`); written without the possessive it passes.
"""

from __future__ import annotations

import json
import re
from pathlib import Path

STATS = {"RNG": "range", "SPD": "speed", "DEF": "defense", "HP": "health", "ACC": "accuracy"}
# the words read as a stat: the printed keys in any case ("RNG", "rng") and the stat's name ("range", "Range"); health
# only as "HP" (a unit's current health is usually written "6 hp")
STAT_WORDS = {
    "RNG": ("rng", "range"),
    "SPD": ("spd", "speed"),
    "DEF": ("def", "defense", "defence"),
    "ACC": ("acc", "accuracy"),
    "POW": ("pow", "power"),
}
STAT_KEYS = (
    r"(?:"
    + "|".join(f"(?i:{w})" for ws in STAT_WORDS.values() for w in sorted(ws, key=len, reverse=True) if w != "pow")
    + "|HP)"
)
POW_KEY = r"(?i:power|pow)"
# after a stat or a health figure: the card as printed ("HP 16 on the card", "printed")
PRINTED = re.compile(r"\s*(?:on (?:the|its|his|her) card|as printed|printed)\b", re.I)


def _key(word: str) -> str:
    """The printed key of a stat word ("range" -> "RNG")."""
    w = word.lower()
    for k, ws in STAT_WORDS.items():
        if w in ws:
            return k
    return "HP" if word == "HP" else word.upper()


# bracket contents that make the claims in them conditional or changed: none of them is read
QUALIFIERS = re.compile(
    r"\b(?:from|via|with|without|if|when|while|after|before|until|unless|gains?|gets?|grants?|gives?|equip\w*|carr\w*|"
    r"holding|bearer|left|now|at|on|vs|base|plus|minus|extra|up|total)\b|[+-]\s?\d|%",
    re.I,
)
ITEM_SPLIT = re.compile(r"\s*(?:,|;|&|\+(?!\d)|/(?!\d)|\band\b|\bor\b)\s*")
# the words before a card name that make it the subject of "with" ("Twinblades with Rend", not "kill X with Y")
SUBJECT_BEFORE = re.compile(
    r"(?:^|[.;:,(\n!?-]|\b(?:a|an|the|his|her|your|my|our|their|its|each|every|one|two|three))\s*$", re.I
)
TEXT_CAP = 110  # characters of a spell's text quoted in a refusal

_cache: dict = {}


def reset() -> None:
    """Forget the indexes (tests that swap the card data)."""
    _cache.clear()


def _norm(text: str) -> str:
    """Curly apostrophes read as straight ones (the same length: positions stay)."""
    return str(text or "").replace("’", "'").replace("‘", "'")


def _data():
    """(cards {name: card}, skills {name: taxonomy entry}) through game_plan's loader; ({}, {}) when unreadable."""
    try:
        import game_plan as G
    except ImportError:  # pragma: no cover - the bundle always holds game_plan.py
        return {}, {}
    try:
        cards = G.db() or {}
    except Exception:  # noqa: BLE001 - a broken data file is "nothing checkable", never an error
        cards = {}
    skills = getattr(G, "_SKILLS", None)
    if not isinstance(skills, dict):
        skills = {}
    return cards, skills


def _decks() -> dict:
    """The listed Seeker decks {key: {card: copies}} (data/card_effect_tags.json "decks", beside the card data); {}
    when unreadable (the Seeker check then reads nothing)."""
    try:
        import game_plan as G

        path = Path(G.CARD_DB_FILE).parent / "card_effect_tags.json"
        decks = json.loads(path.read_text(encoding="utf-8")).get("decks") or {}
    except (ImportError, AttributeError, OSError, ValueError):
        return {}
    return {str(k): dict(v) for k, v in decks.items() if isinstance(v, dict)} if isinstance(decks, dict) else {}


def _skill_names(card: dict) -> list[str]:
    return [str(s.get("name") if isinstance(s, dict) else s) for s in card.get("skills") or []]


def _skill_levels(card: dict) -> dict:
    out = {}
    for s in card.get("skills") or []:
        if isinstance(s, dict) and s.get("name"):
            out[str(s["name"])] = s.get("level")
    return out


def _index():
    """The compiled names, short names and the skills a unit can be given; None without card data."""
    cards, skills = _data()
    if not cards:
        return None
    key = (id(cards), id(skills), len(cards), len(skills))
    if _cache.get("key") == key:
        return _cache["ix"]
    try:
        import game_plan as G

        common = set(getattr(G, "COMMON_WORDS", ()) or ())
    except ImportError:  # pragma: no cover
        common = set()
    names = {_norm(n): n for n in cards}
    # a Seeker's short name: before its comma ("In'Gor, the Spiritbound"), else its first word ("Sigrith Andravos")
    for n, c in cards.items():
        if c.get("card_type") != "seeker":
            continue
        n2 = _norm(n)
        shorts = {n2.split(",")[0].strip(), n2.split()[0].rstrip(",")}
        if n2.startswith("Mad Jonru"):
            shorts.add("Jonru")
        if n2.startswith("Countess Morrida"):
            shorts = {"Morrida"}
        for s in shorts:
            if len(s) >= 4 and s not in names:
                names[s] = n
    # S298: a Legacy's short name, before its comma ("Liena" of "Liena, Who Dreams"): a deck is often named so, and a
    # relic written as its own is the same error (a Legacy has no stats, skills or cost: nothing else reads it)
    for n, c in cards.items():
        if c.get("card_type") != "legacy" or "," not in n:
            continue
        s = _norm(n).split(",")[0].strip()
        if len(s) >= 4 and s not in names:
            names[s] = n
    alts = "|".join(re.escape(n) for n in sorted(names, key=len, reverse=True))
    name_rx = re.compile(rf"(?<![\w'-])(?:{alts})(?=$|'s\b|[^\w'-])")
    # a unit's name in the plural ("Deadeye Archers"): group 1 is the name
    plural_rx = re.compile(rf"(?<![\w'-])({alts})s(?=$|[^\w'-])")
    sk_norm = {_norm(s): s for s in skills}
    skill_rx = None
    if sk_norm:
        salts = "|".join(re.escape(s) for s in sorted(sk_norm, key=len, reverse=True))
        skill_rx = re.compile(rf"(?<![\w'-])(?:{salts})(?![\w-])")
    # the skills a unit can hold without printing them: deck items' skills, Legacy skills, skills a skill or a non-relic
    # card's text gives ("gain Persist"); a relic's skills are not among them (a relic is never a unit's own)
    grant: set = set()
    for c in cards.values():
        t = c.get("card_type")
        if t in ("attachment", "legacy"):
            grant |= set(_skill_names(c))
        if t not in ("relic",) and skill_rx is not None:
            grant |= {sk_norm[m.group(0)] for m in skill_rx.finditer(_norm(c.get("ability_text") or ""))}
    if skill_rx is not None:
        for s, e in skills.items():
            for txt in (e.get("levels") or {}).values() if isinstance(e, dict) else ():
                found = {sk_norm[m.group(0)] for m in skill_rx.finditer(_norm(txt))}
                grant |= found - {s}
    relics = {_norm(n): n for n, c in cards.items() if c.get("card_type") == "relic"}
    relic_rx = None
    if relics:
        ralts = "|".join(re.escape(r) for r in sorted(relics, key=len, reverse=True))
        relic_rx = re.compile(rf"(?<![\w'-])(?:{ralts})(?![\w'-])")
    # the leading words of a unit's or Seeker's name ("Woe-Caster" of Woe-Caster Shaman, "Rogarth"): read only as the
    # owner in `<part>'s <Relic>`
    parts: set = set()
    for n, c in cards.items():
        if c.get("card_type") not in ("unit", "seeker"):
            continue
        words = _norm(n).replace(",", "").split()
        for k in range(1, len(words)):
            p = " ".join(words[:k])
            if words[k - 1][:1].isupper() and len(p) >= 4 and p not in names:
                parts.add(p)
    partial_rx = None
    if parts:
        palts = "|".join(re.escape(p) for p in sorted(parts, key=len, reverse=True))
        partial_rx = re.compile(rf"(?<![\w'-])({palts})'s ")
    ix = {
        "plural_rx": plural_rx,
        "decks": _decks(),
        "partial_rx": partial_rx,
        "relic_rx": relic_rx,
        "cards": cards,
        "skills": skills,
        "names": names,
        "name_rx": name_rx,
        "sk_norm": sk_norm,
        "skill_rx": skill_rx,
        "grant": grant,
        "relics": relics,
        "common": common,
    }
    _cache["key"] = key
    _cache["ix"] = ix
    return ix


def _skill_at(ix, s: str):
    """(skill name, its length in `s`) when `s` starts with a skill name (case as printed), else None."""
    rx = ix["skill_rx"]
    if rx is None:
        return None
    m = rx.match(s)
    return (ix["sk_norm"][m.group(0)], m.end()) if m else None


def _relic_at(ix, s: str):
    for rn in sorted(ix["relics"], key=len, reverse=True):
        if s.startswith(rn) and not re.match(r"[\w'-]", s[len(rn) : len(rn) + 1]):
            return ix["relics"][rn]
    return None


def _stat_parse(item: str):
    """(key, n, graze or None) when a bracket item is a stat ("RNG 12", "12 HP", "range 8", "POW 7/3"), else None."""
    m = re.fullmatch(rf"({STAT_KEYS})\s?(\d+)", item)
    if m:
        return _key(m.group(1)), int(m.group(2)), None
    m = re.fullmatch(rf"(\d+)\s?({STAT_KEYS})", item)
    if m:
        return _key(m.group(2)), int(m.group(1)), None
    m = re.fullmatch(rf"{POW_KEY}\s?(\d+)(?:/(\d+))?", item)
    if m:
        return "POW", int(m.group(1)), int(m.group(2)) if m.group(2) is not None else None
    return None


LEVEL_RX = re.compile(r"\s?(\d+)(?![\w\"'%.]|\s*(?:in\b|inch|AP\b|ap\b))")


class _Checker:
    def __init__(self, ix):
        self.ix = ix
        self.refusals: list[str] = []
        self.n = 0
        self._seen: list[tuple[int, int]] = []  # the spans of the exact names read

    def fail(self, sentence: str) -> None:
        if sentence not in self.refusals:
            self.refusals.append(sentence)

    # ---------------------------------------------------------------- the single checks
    def cost(self, name: str, n: int) -> None:
        c = self.ix["cards"][name].get("echo_cost")
        if not isinstance(c, int):
            return
        self.n += 1
        if c != n:
            self.fail(f"{name} costs {c} echo, not {n}")

    def stat(self, name: str, key: str, n: int, g: int | None = None, printed: bool = False) -> None:
        """`printed`: the wording claims the printed stat ("has HP 16", "HP 16 on the card", a stat line). Without it a
        health figure below the printed HP is the unit's current health: not read; above it, still wrong."""
        st = self.ix["cards"][name].get("stats")
        if not isinstance(st, dict):
            return
        if key == "HP" and not printed:
            v = st.get("health")
            if isinstance(v, int) and n < v:
                return
        if key == "POW":
            h, gg = st.get("power_hit"), st.get("power_graze")
            if not isinstance(h, int):
                return
            self.n += 1
            if g is None:
                if n != h:
                    self.fail(f"{name} has POW {h}/{gg}, not POW {n}")
            elif (n, g) != (h, gg):
                self.fail(f"{name} has POW {h}/{gg}, not POW {n}/{g}")
            return
        v = st.get(STATS[key])
        if not isinstance(v, int):
            return
        self.n += 1
        if v != n:
            self.fail(f"{name} has {key} {v}, not {key} {n}")

    def skill(self, name: str, skill: str, level: int | None) -> None:
        card = self.ix["cards"][name]
        t = card.get("card_type")
        if t not in ("unit", "seeker", "attachment", "relic"):
            return
        own = _skill_levels(card)
        self.n += 1
        grantable = t in ("unit", "seeker") and skill in self.ix["grant"]
        if skill not in own:
            if grantable:
                return
            listed = ", ".join(_skill_names(card))
            self.fail(
                f"{name} has no {skill} (its skills: {listed})" if listed else f"{name} has no {skill} (no skills)"
            )
            return
        if level is not None and not grantable and isinstance(own[skill], int) and own[skill] != level:
            self.fail(f"{name} has {skill} {own[skill]}, not {skill} {level}")

    def damage(self, name: str, n: int) -> None:
        card = self.ix["cards"][name]
        if card.get("card_type") not in ("channel", "swift"):
            return
        text = str(card.get("ability_text") or "")
        if not text:
            return
        self.n += 1
        if str(n) not in re.findall(r"\d+", text):
            # the sentences of the text that hold a number, capped
            quoted = " ".join(s for s in re.split(r"(?<=[.!?])\s+", text) if re.search(r"\d", s)) or text
            quoted = quoted if len(quoted) <= TEXT_CAP else quoted[: TEXT_CAP - 3].rstrip() + "..."
            self.fail(f"{name} does not deal {n} (its text: {quoted})")

    def relic_own(self, owner_written: str, owner: str, relic: str) -> None:
        if self.ix["cards"][owner].get("card_type") not in ("unit", "seeker", "legacy"):
            return
        self.n += 1
        self.fail(f"{relic} is a relic, not {owner_written}'s: write it as a relic (only if claimed)")

    def ap(self, skill: str, n: int) -> None:
        e = self.ix["skills"].get(skill)
        c = e.get("ap_cost") if isinstance(e, dict) else None
        if not isinstance(c, int) or c < 1 or n < 1:
            # a skill without an AP cost ("Draining Presence (1 AP)" is the limit it sets), or "0 AP" (a card made it
            # free): not a claim on the cost
            return
        if any("AP" in str(v) for v in (e.get("levels") or {}).values()):
            return
        self.n += 1
        if c != n:
            self.fail(f"{skill} costs {c} AP, not {n} AP")

    # ---------------------------------------------------------------- the forms next to a card name
    def bracket(self, name: str, inner: str) -> None:
        card = self.ix["cards"][name]
        # skill and relic names are kept whole ("Hit and Run", "Vengeance and Retribution") while the items are split
        kept: list[str] = []

        def keep(m):
            kept.append(m.group(0))
            return f"\x00{len(kept) - 1}\x00"

        masked = inner.strip()
        relic_rx = self.ix.get("relic_rx")
        if relic_rx is not None:
            masked = relic_rx.sub(keep, masked)
        if self.ix["skill_rx"] is not None:
            masked = self.ix["skill_rx"].sub(keep, masked)
        printed = bool(PRINTED.search(masked))
        masked = PRINTED.sub("", masked)
        qualified = bool(QUALIFIERS.search(masked))

        def unmask(s: str) -> str:
            return re.sub(r"\x00(\d+)\x00", lambda m: kept[int(m.group(1))], s)

        items = [unmask(i.strip()) for i in ITEM_SPLIT.split(masked) if i.strip()]
        if not items:
            return
        first = items[0]
        t = card.get("card_type")
        m = re.fullmatch(r"(\d+)\s*-?\s*echo", first) or re.fullmatch(r"cost\s*(\d+)", first, re.I)
        if m:
            self.cost(name, int(m.group(1)))
        elif re.fullmatch(r"\d+", first) and len(items) == 1 and t in ("channel", "swift", "attachment"):
            self.cost(name, int(first))
        m = re.fullmatch(r"(\d+)\s*(?:dmg|damage)", first)
        if m:
            self.damage(name, int(m.group(1)))
        # two or more stats in one bracket are the printed stat line ("12 HP, DEF 12")
        line = printed or sum(1 for i in items if _stat_parse(i) is not None) >= 2
        for item in items:
            rel = _relic_at(self.ix, item)
            if rel is not None and len(item) == len(rel):
                self.relic_own(name, name, rel)
                continue
            if qualified:
                continue
            self.stat_item(name, item, line)
            sk = _skill_at(self.ix, item)
            if sk is not None:
                rest = item[sk[1] :]
                lv = re.fullmatch(r"\s?(\d+)", rest)
                if rest == "" or lv:
                    self.skill(name, sk[0], int(lv.group(1)) if lv else None)

    def stat_item(self, name: str, item: str, printed: bool = False) -> None:
        p = _stat_parse(item)
        if p is None:
            return
        key, n, g = p
        if key == "POW" and g is not None and g >= n:  # not hit/graze ("POW 7/9": 7, or 9 on a charge)
            return
        self.stat(name, key, n, g, printed)

    def after(self, name: str, written: str, t: str, start: int, end: int) -> None:
        rest = t[end:]
        # `<Card>'s ...`: a skill or a relic of its own (a skill whose own name starts so, "Andravon's Protection", was
        # taken as the skill in run)
        if rest.startswith("'s "):
            after = rest[3:]
            rel = _relic_at(self.ix, after)
            if rel is not None:
                self.relic_own(written, name, rel)
                return
            sk = _skill_at(self.ix, after)
            if sk is not None:
                lv = LEVEL_RX.match(after[sk[1] :])
                self.skill(name, sk[0], int(lv.group(1)) if lv else None)
                return
            self.seeker_card(name, after)
            return
        m = re.match(r"\s*\(([^()\n]*)\)", rest)
        if m:
            self.bracket(name, m.group(1))
            return
        # S298: `<Unit>: <Relic>` ("Kar-Mamok: Tempest Scepter shooter") and `<Unit> has <Relic>`
        m = re.match(r":[ \t]+|\s+(?:has|have)\s+", rest)
        if m:
            rel = _relic_at(self.ix, rest[m.end() :])
            if rel is not None:
                self.relic_own(written, name, rel)
                return
        m = re.match(
            r"\s+costs\s+(\d+)\b(?!\s*(?:AP|ap|cards?|damage|dmg|hp|HP|health|%|VP|vp|points?|pts|mastery|relic|claims?))",
            rest,
        )
        if m:
            self.cost(name, int(m.group(1)))
            return
        m = re.match(r"\s+(?:is|was)\s+an?\s+(\d+)[- ]echo\b", rest)
        if m:
            self.cost(name, int(m.group(1)))
            return
        m = re.match(r"\s+deals\s+(\d+)\b(?!\s*(?:more|less|fewer|extra|times|x\b|\+|-|%))", rest)
        if m:
            self.damage(name, int(m.group(1)))
            return
        m = re.match(r"\s+(?:has|have)\s+", rest)  # "has no Teleport": no skill follows "has", nothing read
        w = re.match(r"\s+with\s+", rest)
        if m or (w and SUBJECT_BEFORE.search(t[:start])):
            after = rest[(m or w).end() :]
            sk = _skill_at(self.ix, after)
            if sk is not None:
                tail = after[sk[1] :]
                lv = LEVEL_RX.match(tail)
                nxt = tail[lv.end() :] if lv else tail
                if not re.match(r"\s*(?:from|via|if|when|while|after|on|\+)", nxt):
                    self.skill(name, sk[0], int(lv.group(1)) if lv else None)
            elif m:
                # "has HP 16", "has range 12": the card's stat
                self.stat_chain(name, " " + after, has=True)
            return
        self.stat_chain(name, rest)

    def stat_chain(self, name: str, rest: str, has: bool = False) -> None:
        tok = re.compile(rf"[ \t]*,?[ \t]*(?:({STAT_KEYS})[ \t]?(\d+)|{POW_KEY}[ \t]?(\d+)(?:/(\d+))?)(?![\w/])")
        found = []
        pos = 0
        while True:
            m = tok.match(rest, pos)
            if not m:
                break
            found.append(m)
            pos = m.end()
        if not found:
            return
        printed = bool(PRINTED.match(rest, pos)) or len(found) >= 2 or has
        if not PRINTED.match(rest, pos) and re.match(
            r"\s*(?:with|\+|after|when|while|if|on|vs|in|at|on a|-|\(|x\d|(?:before|until|by|left|remaining|now|charging)\b)",
            rest[pos:],
            re.I,
        ):
            return
        for m in found:
            if m.group(1):
                self.stat(name, _key(m.group(1)), int(m.group(2)), printed=printed)
            else:
                h, g = int(m.group(3)), m.group(4)
                if g is not None and int(g) >= h:
                    continue
                self.stat(name, "POW", h, int(g) if g is not None else None)

    def seeker_card(self, seeker: str, after: str) -> None:
        """`<Seeker>'s <Card>`: a deck card credited to a Seeker whose listed decks (data/card_effect_tags.json) do not
        hold it."""
        if self.ix["cards"][seeker].get("card_type") != "seeker":
            return
        m = self.ix["name_rx"].match(after)
        if not m:
            return
        card = self.ix["names"].get(m.group(0))
        if card is None or self.ix["cards"][card].get("card_type") not in ("channel", "swift", "attachment", "unit"):
            return
        decks = self.ix["decks"]
        own = [d for d in decks.values() if seeker in d]
        if not own:
            return
        self.n += 1
        if any(card in d for d in own):
            return
        holders = sorted({s for d in decks.values() if card in d for s in d if self._is_seeker(s)})
        where = f" (it is in {' and '.join(h + chr(39) + 's' for h in holders)})" if holders else ""
        self.fail(f"{card} is not in {seeker}'s deck{where}")

    def _is_seeker(self, n: str) -> bool:
        c = self.ix["cards"].get(n)
        return isinstance(c, dict) and c.get("card_type") == "seeker"

    # ---------------------------------------------------------------- the whole text
    def run(self, text: str) -> None:
        t = _norm(text)
        ix = self.ix
        skills = []
        if ix["skill_rx"] is not None:
            skills = [(m.start(), m.end(), ix["sk_norm"][m.group(0)]) for m in ix["skill_rx"].finditer(t)]
        found = [(m.start(), m.end(), m.group(0)) for m in ix["name_rx"].finditer(t)]
        # a unit's name in the plural, where the singular is not read ("Deadeye Archers (RNG 12)")
        for m in ix["plural_rx"].finditer(t):
            nm = ix["names"].get(m.group(1))
            if nm is None or ix["cards"][nm].get("card_type") != "unit":
                continue
            if any(a < m.end() and m.start() < b for a, b, _ in found):
                continue
            found.append((m.start(), m.end(), m.group(1)))
        found.sort()
        for s, e, written in found:
            # a longer skill name over this card name is the skill ("Divine Retribution", not Retribution)
            if any(a <= s and e <= b and (b - a) > (e - s) for a, b, _ in skills):
                continue
            name = ix["names"][written]
            self._seen.append((s, e))
            if name in ix["common"]:
                before = t[:s]
                word = before.rstrip(" \t")
                if not word or len(word) == len(before) or not word[-1].isalpha():
                    continue
            # "the 3-echo Death's Call"
            pre = re.search(r"(?<![\w-])(\d+)-echo\s+$", t[:s])
            if pre:
                self.cost(name, int(pre.group(1)))
            self.after(name, written, t, s, e)
        # S298: `<Relic> <Unit>` ("Helm of Wrath Vorendal needs four attackers"): the relic as the unit's epithet
        starts = {a: (b, w) for a, b, w in found}
        for m in ix["relic_rx"].finditer(t) if ix.get("relic_rx") is not None else ():
            sp = re.match(r"[ \t]+", t[m.end() :])
            if not sp:
                continue
            hit = starts.get(m.end() + sp.end())
            if hit is not None:
                self.relic_own(hit[1], ix["names"][hit[1]], ix["relics"][m.group(0)])
        # a relic credited to a unit by part of its name ("Woe-Caster's Guardian's Aegis"): the relic's full name only
        for m in ix["partial_rx"].finditer(t) if ix["partial_rx"] is not None else ():
            rel = _relic_at(ix, t[m.end() :])
            if rel is not None and not any(a <= m.start() < b for a, b in self._seen):
                self.n += 1
                self.fail(f"{rel} is a relic, not {m.group(1)}'s: write it as a relic (only if claimed)")
        for _a, b, sk in skills:
            m = re.match(r"(?:\s?\d+)?\s*\(\s*(\d+)\s?AP\s*\)", t[b:])
            if m:
                self.ap(sk, int(m.group(1)))


def check(text: str) -> tuple[list[str], int]:
    """The refusals (one sentence per wrong card fact, naming the claim and the true fact) and the number of card
    facts checked. ([], 0) when the card data cannot be read."""
    ix = _index()
    if ix is None or not str(text or "").strip():
        return [], 0
    c = _Checker(ix)
    c.run(text)
    return c.refusals, c.n


def checked_line(n: int) -> str:
    """The reply's line on what was checked (spec 2.6)."""
    word = "card fact" if n == 1 else "card facts"
    return f"checked {n} {word}; the rest is not checkable here"
