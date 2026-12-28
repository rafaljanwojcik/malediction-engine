"""The community content of the `plan` community mode: what the Malediction Stats and Seekers of the Malediction
material teaches that the agent would otherwise miss, placed in the game plan, the lookups and the notes. Suggestions,
never orders. Rules authority is the printed card text (data/card_database.json).

Files (beside this module):
    COMMUNITY_PLAN.json      {"general": {"items": [{id, rounds [lo, hi], text, sources}]}, "<seeker>": {role, r1..r4,
                             seeker_round, seeker_timing, carriers, exclude?, ids, sources},
                             "plan_swaps": [{old, new, source}]}
    COMBOS_COMMUNITY.json    {"<seeker>": {plays: [{name, how, needs, fails, hold?, cards?, ids}], watch?, watch_ids?,
                             sources}}
    MATCHUPS_COMMUNITY.json  [{id, own, own_effects?, enemy, enemy_effects?, text, ids, sources}]
    notes_community.json     the notes-store shape (notes_view.validate_store), every note written and `community`
    HANDBOOK_COMMUNITY.md    its general block holds the setup block (S1-S4) between SETUP_OPEN and SETUP_CLOSE

    load_plan() / load_combos() / load_matchups() / load_notes()     the files as read
    problems(**kw) -> [str]                                            what is wrong ([] when sound)
    validate(**kw)                                                     raises ValueError naming every problem
    runtime_tags() -> (known_cond, note_effects, matchup_effects)      the tags the running connector makes
    setup_block(text=None) / strip_setup_markers(block)                the plan mode's starting text; the general block
    plan_swaps(plan=None) -> [(old, new)]                              plan mode's replacements of a swap's NEW text

This module renders nothing: the shown forms are game_plan.make_seed / seed_general (the plan), combos.community_block
(the plays) and threats.matchup_trailer (the matchups). It only loads and checks the files.

The tags are checked against the running connector (runtime_tags): a note's when.cond against notes_view.KNOWN_COND, a
note's keys.effects against the tags notes_view makes (effects_for: mine_lessons.EFFECT_TAGS; community_effects:
mine_lessons.COMMUNITY_EFFECT_TAGS), a matchup's own/enemy_effects against what threats.deck_tags makes. A tag nothing
computes is a problem, so an entry can never sit silently dead.

What the text checks cover (and nothing more): card, skill and Seeker names (every phrase of two or more capitalised
words); card_facts.check; `<Card> (SPD|DEF|RNG|ACC|POW N, N health, cost N)` and `<Card> (N)` (its echo cost);
`<Card>, cost N` / `<Card> costs N` / `<Card> costing N` / `an N-echo <Card>`; `<Skill> N` a level the skill has, and,
when the text names a card printing that skill, the level that card prints; `+N STAT` in a sentence naming a relic or
a skill whose printed text gives a bonus to that STAT: one of the bonuses printed. Other numbers ('12 health or less',
'up to 5 inches', '3 more damage') are not checked.
"""

from __future__ import annotations

import functools
import json
import re
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
PLAN_FILE = HERE / "COMMUNITY_PLAN.json"
COMBOS_FILE = HERE / "COMBOS_COMMUNITY.json"
MATCHUPS_FILE = HERE / "MATCHUPS_COMMUNITY.json"
NOTES_FILE = HERE / "notes_community.json"
HANDBOOK_COMMUNITY_FILE = HERE / "HANDBOOK_COMMUNITY.md"
CARD_DB_FILE = ROOT / "data" / "card_database.json"
SKILLS_FILE = ROOT / "data" / "skill_taxonomy.json"
BOX_DECKS_FILE = ROOT / "data" / "card_effect_tags.json"

SETUP_OPEN = "<!-- block setup -->"
SETUP_CLOSE = "<!-- /block setup -->"
_BLOCK_RX = re.compile(r"<!-- block -->\n(.*?)<!-- /block -->", re.S)
_SETUP_RX = re.compile(re.escape(SETUP_OPEN) + r"\n(.*?)" + re.escape(SETUP_CLOSE) + r"\n", re.S)
_SWAP_RX = re.compile(r"^### SWAP\nSOURCE: (.*?)\nOLD:\n~~~\n(.*?)\n~~~\nNEW:\n~~~\n(.*?)\n~~~$", re.S | re.M)

PLAN_FIELDS = ("role", "r1", "r2", "r3", "r4", "seeker_timing", "carriers")
SEEKER_FIELDS = set(PLAN_FIELDS) | {"seeker_round", "exclude", "ids", "sources"}
ROLES = ("press", "make them come")
ROUND_TOP = 4  # a plan round: 1..4, 4 meaning round 4 and later
PLAY_FIELDS = ("name", "how", "needs", "fails", "ids")
PLAY_OPTIONAL = ("hold", "cards")
PLAY_TEXT = ("name", "how", "needs", "fails", "hold")
COMBO_ENTRY = {"plays", "watch", "watch_ids", "sources"}
MATCHUP_FIELDS = {"id", "own", "own_effects", "enemy", "enemy_effects", "text", "ids", "sources"}
DECK_TYPES = ("unit", "channel", "swift", "attachment")  # cards a deck may hold or lack (not Seeker, Legacy, relic)
SOURCE_RX = re.compile(r"^[A-Za-z0-9_.-]+\.(?:md|txt)$")
ADVICE_ID_RX = re.compile(r"^[A-Z][A-Za-z0-9]*(?:-[A-Za-z0-9]+)*$")
PATH_RX = re.compile(r"(?<![A-Za-z])[A-Za-z]:[\\/]|(?<![\w.])/(?:Users|home|mnt|tmp|var)/|\\\\|AppData|~/")
SEED_RX = re.compile(r"\bseeds? \d|\b[a-z0-9]+p_s\d+\b", re.I)
# phrases written in capitals that are not card, skill or Seeker names
NAME_ALLOW = {"Malediction Stats", "Seekers of the Malediction"}
STAT_KEYS = {"SPD": "speed", "DEF": "defense", "RNG": "range", "ACC": "accuracy", "POW": "power_hit"}
NOT_A_LEVEL = r"(?!\s*(?:in\b|inch|echo|damage|AP\b|health|%|or\b|and\b|cards?\b))"
_BONUS_RX = re.compile(r"\+(\d+) (SPD|DEF|RNG|ACC|POW)\b")

_DB: dict | None = None
_SKILLS: dict | None = None


def _ml():
    import mine_lessons  # noqa: PLC0415  (late: read only when checking)

    return mine_lessons


def _db() -> dict:
    global _DB
    if _DB is None:
        cards = json.loads(CARD_DB_FILE.read_text(encoding="utf-8")).get("cards") or []
        _DB = {str(c["name"]): c for c in cards if isinstance(c, dict) and c.get("name")}
    return _DB


def _skills() -> dict:
    global _SKILLS
    if _SKILLS is None:
        _SKILLS = json.loads(SKILLS_FILE.read_text(encoding="utf-8"))
    return _SKILLS


def _read(path: Path):
    return json.loads(Path(path).read_text(encoding="utf-8"))


def load_plan(path: Path = PLAN_FILE) -> dict:
    return _read(path)


def load_combos(path: Path = COMBOS_FILE) -> dict:
    return _read(path)


def load_matchups(path: Path = MATCHUPS_FILE) -> list:
    return _read(path)


def load_notes(path: Path = NOTES_FILE) -> dict:
    return _read(path)


def _seeker_keys() -> set:
    return set(_ml().SEEKER_CARD_KEYS.values())


def _own_cards(key: str) -> set:
    """A Seeker's own cards: its Seeker card and its Legacy (always in play, never a deck's to lack)."""
    return {card for card, k in _ml().SEEKER_CARD_KEYS.items() if k == key}


# ------------------------------------------------------------------------------------------- the running tags
def runtime_tags() -> tuple:
    """(known_cond, note_effects, matchup_effects) as the running connector makes them: notes_view.KNOWN_COND (a
    container: `tag in known_cond` is notes_view.cond_known(tag)); the bare effect tags a note's keys.effects can match
    (notes_view.effects_for makes mine_lessons.EFFECT_TAGS, community_effects mine_lessons.COMMUNITY_EFFECT_TAGS); the
    tags threats.deck_tags makes for a starting list (those two tables, plus what it counts on the box decks'
    starting lists: push_pull, swarm, ranged_units)."""
    import mine_lessons as ml  # noqa: PLC0415
    import notes_view as nv  # noqa: PLC0415
    import threats as th  # noqa: PLC0415

    note_effects = frozenset(ml.EFFECT_TAGS) | frozenset(ml.COMMUNITY_EFFECT_TAGS)
    matchup = set(note_effects)
    for key, deck in (json.loads(BOX_DECKS_FILE.read_text(encoding="utf-8")).get("decks") or {}).items():
        matchup |= set(th.deck_tags(dict(deck), sorted(_own_cards(key))))
    return nv.KNOWN_COND, note_effects, frozenset(matchup)


# ----------------------------------------------------------------------------------------------------- name checks
def _short_names() -> dict:
    """A Seeker as the content writes it ("Griza", "Nar'Tak", "Jonru", "Mad Jonru") -> its Seeker card."""
    out = {}
    for name, c in _db().items():
        if c.get("card_type") != "seeker":
            continue
        head = name.split(",")[0]
        out[head] = name
        for w in head.split():
            if len(w) >= 4:
                out.setdefault(w, name)
    return out


_NAME_WORDS: set | None = None


def _name_words() -> set:
    """Every word of a card's or a skill's name: a first word that is one is part of a name, not a sentence's start."""
    global _NAME_WORDS
    if _NAME_WORDS is None:
        _NAME_WORDS = {w for n in list(_db()) + list(_skills()) for w in re.split(r"[\s,]+", n) if w}
    return _NAME_WORDS


def _known_name(p: str) -> bool:
    db, sk, short = _db(), _skills(), _short_names()
    for q in (p, p[:-2] if p.endswith("'s") else p):
        if q in db or q in sk or q in short or q in NAME_ALLOW:
            return True
        if q.endswith("s") and q[:-1] in db:  # a plural ("Conclave Scholars")
            return True
    return False


_PHRASE_RX = re.compile(r"[A-Z][a-z'][\w'-]*(?:(?:\s+(?:of the|of|the|to))?\s+[A-Z][a-z'][\w'-]*)+")


def _name_problems(text: str) -> list:
    """Every phrase of two or more capitalised words must be a card (or its plural), a skill, a Seeker's name or an
    allowed phrase; a sentence-initial word before a name ("Bank Stone's Dominance") and a possessive split
    ("Brutal Charge's Knockback") are tried."""
    out = []
    for m in _PHRASE_RX.finditer(text):
        p = m.group(0)
        words = p.split()
        rest = " ".join(words[1:])
        if _known_name(p) or _known_name(rest) or (len(words) == 2 and words[0] not in _name_words()):
            continue  # a sentence-initial word before a name, or an ordinary word before one word ("Your Seeker")
        parts = [x for x in re.split(r"'s\s+", p) if x]
        if len(parts) > 1 and all(len(x.split()) == 1 or _known_name(x) for x in parts):
            continue
        out.append(f"{p!r} is no card, skill or Seeker name in the card data")
    return out


def _resolve(name: str) -> dict | None:
    db = _db()
    if name in db:
        return db[name]
    full = _short_names().get(name)
    return db.get(full) if full else None


@functools.cache
def _name_alt() -> str:
    names = sorted(set(_db()) | set(_short_names()), key=len, reverse=True)
    return "|".join(re.escape(n) for n in names)


@functools.cache
def _names_rx() -> re.Pattern:
    return re.compile(r"(?<![\w'])(" + _name_alt() + r")(?:\s+(?:herself|himself|itself))?\s+\(([^()]*)\)")


@functools.cache
def _bare_names_rx() -> re.Pattern:
    return re.compile(r"(?<![\w'])(" + _name_alt() + r")(?![\w])")


@functools.cache
def _cost_rx() -> tuple:
    alt = _name_alt()
    return (
        re.compile(r"(?<![\w'])(" + alt + r"),?\s+(?:costs?|costing)\s+(\d+)\b"),
        re.compile(r"\b(\d+)-echo\s+(" + alt + r")(?![\w])"),
    )


def _cost_problem(name: str, n: str) -> list:
    c = _resolve(name) or {}
    cost = c.get("echo_cost")
    if cost is not None and int(n) != cost:
        return [f"{name} cost {n}: its echo cost is {cost}"]
    return []


def _stat_problems(text: str) -> list:
    """`<Card or Seeker> (items)`: an item `SPD|DEF|RNG|ACC|POW N` or `N health` must be the printed stat, `cost N` or a
    bare `(N)` the card's echo cost; `<Card>, cost N` / `costs N` / `costing N` and `an N-echo <Card>` likewise."""
    out = []
    for m in _names_rx().finditer(text):
        c = _resolve(m.group(1))
        if not c:
            continue
        stats = c.get("stats") or {}
        items = [x.strip() for x in m.group(2).split(",")]
        for it in items:
            s = re.fullmatch(r"(SPD|DEF|RNG|ACC|POW) (\d+)", it)
            h = re.fullmatch(r"(\d+) health", it)
            k = re.fullmatch(r"cost (\d+)", it)
            if s and stats.get(STAT_KEYS[s.group(1)]) is not None and int(s.group(2)) != stats[STAT_KEYS[s.group(1)]]:
                out.append(f"{m.group(1)}: {it} (printed {s.group(1)} {stats[STAT_KEYS[s.group(1)]]})")
            elif h and stats.get("health") is not None and int(h.group(1)) != stats["health"]:
                out.append(f"{m.group(1)}: {it} (printed {stats['health']} health)")
            elif k:
                out += _cost_problem(m.group(1), k.group(1))
        cost = c.get("echo_cost")
        if len(items) == 1 and items[0].isdigit() and cost is not None and int(items[0]) != cost:
            out.append(f"{m.group(1)} ({items[0]}): its echo cost is {cost}")
    after, before = _cost_rx()
    for m in after.finditer(text):
        out += _cost_problem(m.group(1), m.group(2))
    for m in before.finditer(text):
        out += _cost_problem(m.group(2), m.group(1))
    return out


@functools.cache
def _levels_rx() -> re.Pattern:
    names = sorted(_skills(), key=len, reverse=True)
    return re.compile(r"(?<![\w'])(" + "|".join(re.escape(n) for n in names) + r") (\d+)\b" + NOT_A_LEVEL)


def _printed_levels(card: dict, skill: str) -> set:
    return {str(s.get("level")) for s in card.get("skills") or [] if isinstance(s, dict) and s.get("name") == skill}


def _named_cards(text: str) -> list:
    out = []
    for m in _bare_names_rx().finditer(text):
        c = _resolve(m.group(1))
        if c and c not in out:
            out.append(c)
    return out


def _level_problems(text: str) -> list:
    """`<Skill> N`: N must be a level the skill has; when the text names cards that print the skill, the level one of
    them prints."""
    out = []
    cards = _named_cards(text)
    for m in _levels_rx().finditer(text):
        name, n = m.group(1), m.group(2)
        levels = (_skills()[name] or {}).get("levels") or {}
        if levels and n not in levels:
            out.append(f"{name} {n}: {name} has levels {', '.join(sorted(levels))}")
            continue
        printed = set().union(*[_printed_levels(c, name) for c in cards]) if cards else set()
        if printed and n not in printed:
            who = ", ".join(c["name"] for c in cards if _printed_levels(c, name))
            out.append(f"{name} {n}: {who} prints {name} {', '.join(sorted(printed))}")
    return out


def _bonuses(texts) -> set:
    return {(int(a), b) for t in texts for a, b in _BONUS_RX.findall(str(t or ""))}


def _relic_bonuses(card: dict) -> set:
    texts = [card.get("ability_text")]
    for s in card.get("skills") or []:
        if isinstance(s, dict):
            texts.append(((_skills().get(s.get("name")) or {}).get("levels") or {}).get(str(s.get("level"))))
    return _bonuses(texts)


@functools.cache
def _skill_names_rx() -> re.Pattern:
    names = sorted(_skills(), key=len, reverse=True)
    return re.compile(r"(?<![\w'])(" + "|".join(re.escape(n) for n in names) + r")(?:'s)?(?: (\d+))?(?![\w])")


def _bonus_problems(text: str) -> list:
    """`+N STAT` in a sentence: for each relic the sentence names that prints a bonus to STAT, and for the skills it
    names (at the level written, else any level) that print one, N must be one of the printed bonuses."""
    out = []
    for sent in re.split(r"(?<=[.!?])\s+", text):
        claims = {(int(a), b) for a, b in _BONUS_RX.findall(sent)}
        if not claims:
            continue
        for c in _named_cards(sent):
            if c.get("card_type") != "relic":
                continue
            have = _relic_bonuses(c)
            for n, stat in sorted(claims):
                printed = {x for x, s in have if s == stat}
                if printed and n not in printed:
                    out.append(f"{c['name']} gives +{', +'.join(map(str, sorted(printed)))} {stat}, not +{n}")
        have = set()
        for m in _skill_names_rx().finditer(sent):
            levels = (_skills().get(m.group(1)) or {}).get("levels") or {}
            have |= _bonuses([levels.get(m.group(2))] if m.group(2) else levels.values())
        for n, stat in sorted(claims):
            printed = {x for x, s in have if s == stat}
            if printed and n not in printed:
                out.append(f"+{n} {stat}: the skills named give +{', +'.join(map(str, sorted(printed)))} {stat}")
    return out


def text_problems(text, where: str) -> list:
    """A shown text: non-empty; its card facts (card_facts.check), its names, stats, costs, skill levels and bonuses
    against the card data (the forms the module docstring lists); no local path; no seed, game or internal name
    (mine_lessons.wording_refusals)."""
    if not isinstance(text, str) or not text.strip():
        return [f"{where}: must be non-empty text"]
    import card_facts  # noqa: PLC0415

    plain = text.replace("[", "").replace("]", "")
    out = list(card_facts.check(plain)[0])
    out += _name_problems(plain) + _stat_problems(plain) + _level_problems(plain) + _bonus_problems(plain)
    if PATH_RX.search(plain):
        out.append(f"a local path in the text: {PATH_RX.search(plain).group(0)!r}")
    if SEED_RX.search(plain):
        out.append(f"a seed or game name in the text: {SEED_RX.search(plain).group(0)!r}")
    out += _ml().wording_refusals(plain)
    return [f"{where}: {x}" for x in out]


def _sources_problems(src, where: str, sources_dir: Path | None) -> list:
    if not isinstance(src, list) or not src:
        return [f"{where}: sources must be a non-empty list of file names"]
    out = []
    for s in src:
        if not isinstance(s, str) or not SOURCE_RX.match(s):
            out.append(f"{where}: source {s!r} is not a file name (no folders)")
        elif sources_dir is not None and not (Path(sources_dir) / s).is_file():
            out.append(f"{where}: source {s!r} is not in the community material")
    return out


def _ids_problems(ids, where: str) -> list:
    if not isinstance(ids, list) or not ids or not all(isinstance(x, str) and ADVICE_ID_RX.match(x) for x in ids):
        return [f"{where}: ids must be a non-empty list of advice ids (e.g. P-nartak-17)"]
    return []


def _seed_caps() -> dict:
    """game_plan.SEED_CAPS (the caps a seeded role / round field is held to), {} where it cannot be read."""
    try:
        import game_plan  # noqa: PLC0415

        return dict(getattr(game_plan, "SEED_CAPS", {}) or {})
    except Exception:  # noqa: BLE001 (a check, never a crash)
        return {}


# ---------------------------------------------------------------------------------------------------- the plan
def plan_problems(plan, handbook_community: str | None = None, sources_dir: Path | None = None) -> list:
    if not isinstance(plan, dict) or not isinstance(plan.get("general"), dict):
        return ["plan: an object with `general`"]
    out = []
    keys = _seeker_keys()
    seen = set()
    for i, it in enumerate(plan["general"].get("items") or []):
        w = f"plan general {it.get('id', i)!r}" if isinstance(it, dict) else f"plan general {i}"
        if not isinstance(it, dict) or set(it) != {"id", "rounds", "text", "sources"}:
            out.append(f"{w}: fields must be id, rounds, text, sources")
            continue
        if it["id"] in seen:
            out.append(f"{w}: duplicate id")
        seen.add(it["id"])
        r = it["rounds"]
        if not (
            isinstance(r, list)
            and len(r) == 2
            and all(isinstance(x, int) and not isinstance(x, bool) for x in r)
            and 1 <= r[0] <= r[1] <= ROUND_TOP
        ):
            out.append(f"{w}: rounds {r!r} is not [lo, hi] with 1 <= lo <= hi <= {ROUND_TOP}")
        out += text_problems(it["text"], w)
        out += _sources_problems(it["sources"], w, sources_dir)
    caps = _seed_caps()
    for key, e in plan.items():
        if key in ("about", "general"):
            continue
        if key == "plan_swaps":
            out += _swaps_problems(e, handbook_community)
            continue
        w = f"plan {key}"
        if key not in keys:
            out.append(f"{w}: {key!r} is not a Seeker key")
            continue
        if not isinstance(e, dict):
            out.append(f"{w}: not an object")
            continue
        extra = sorted(set(e) - SEEKER_FIELDS)
        if extra:
            out.append(f"{w}: unknown fields {extra}")
        role = e.get("role")
        if not isinstance(role, str) or not role.startswith(ROLES):
            out.append(f"{w}: role must start with one of {ROLES}")
        for f in PLAN_FIELDS:
            if e.get(f) is not None:
                out += text_problems(e[f], f"{w} {f}")
                if isinstance(e[f], str) and caps.get(f) and len(e[f]) > caps[f]:
                    out.append(f"{w} {f}: {len(e[f])} characters (the plan holds {caps[f]})")
        sr = e.get("seeker_round")
        if sr is not None and not (isinstance(sr, int) and not isinstance(sr, bool) and 1 <= sr <= ROUND_TOP):
            out.append(f"{w}: seeker_round {sr!r} is not a round 1..{ROUND_TOP} or null")
        ex = e.get("exclude", [])
        if not isinstance(ex, list) or not all(isinstance(x, str) and x in seen for x in ex):
            out.append(f"{w}: exclude must list ids of general items ({sorted(seen)})")
        ids = e.get("ids") or {}
        if not isinstance(ids, dict):
            out.append(f"{w}: ids must be an object")
        else:
            for f, xs in ids.items():
                if f not in PLAN_FIELDS or e.get(f) is None:
                    out.append(f"{w}: ids.{f} names a field with no text")
                else:
                    out += _ids_problems(xs, f"{w} ids.{f}")
        out += _sources_problems(e.get("sources"), w, sources_dir)
    return out


def _handbook_swaps(text: str | None) -> list:
    t = text if text is not None else HANDBOOK_COMMUNITY_FILE.read_text(encoding="utf-8")
    m = _BLOCK_RX.search(t)
    return _SWAP_RX.findall(t[m.end() :] if m else t)


def _swaps_problems(swaps, handbook_community: str | None) -> list:
    if not isinstance(swaps, list):
        return ["plan_swaps: a list of {old, new, source}"]
    olds = [o for _s, o, _n in _handbook_swaps(handbook_community)]
    out = []
    for i, s in enumerate(swaps, 1):
        w = f"plan_swaps {i}"
        if not isinstance(s, dict) or set(s) != {"old", "new", "source"}:
            out.append(f"{w}: fields must be old, new, source")
            continue
        if olds.count(s["old"]) != 1:
            out.append(f"{w}: old must be the OLD passage of exactly one swap of HANDBOOK_COMMUNITY.md")
        out += text_problems(s["new"], w)
        if not isinstance(s["source"], str) or not s["source"].strip():
            out.append(f"{w}: source must name what the change follows")
    return out


def plan_swaps(plan: dict | None = None) -> list:
    """[(old, new)]: in plan mode, the swap of HANDBOOK_COMMUNITY.md whose OLD passage is `old` gets `new` as its NEW
    text (the general and seeker modes keep the file's)."""
    p = plan if plan is not None else load_plan()
    return [(s["old"], s["new"]) for s in p.get("plan_swaps") or []]


# ------------------------------------------------------------------------------------------------ the setup block
def setup_block(text: str | None = None) -> str:
    """The plan mode's handbook block: the general block's heading line and the setup advice (S1-S4) between the
    setup markers; "" without them."""
    t = text if text is not None else HANDBOOK_COMMUNITY_FILE.read_text(encoding="utf-8")
    m = _BLOCK_RX.search(t)
    s = _SETUP_RX.search(m.group(1)) if m else None
    if not s:
        return ""
    return m.group(1).split("\n", 1)[0] + "\n" + s.group(1)


def strip_setup_markers(block: str) -> str:
    """The general block as the general and seeker modes read it: the setup markers' lines taken out."""
    return block.replace(SETUP_OPEN + "\n", "").replace(SETUP_CLOSE + "\n", "")


# ------------------------------------------------------------------------------------------------------ combos
def _bracketed(text: str) -> list:
    return re.findall(r"\[([^\]]*)\]", text or "")


def _deck_card(name: str) -> bool:
    return (_db().get(name) or {}).get("card_type") in DECK_TYPES


@functools.cache
def _skills_only_rx() -> re.Pattern:
    names = sorted((n for n in _skills() if n not in _db()), key=len, reverse=True)
    return re.compile(r"(?<!\w)(?:" + "|".join(re.escape(n) for n in names) + r")(?!\w)")


@functools.cache
def _deck_cards_rx() -> re.Pattern:
    names = sorted((n for n, c in _db().items() if c.get("card_type") in DECK_TYPES), key=len, reverse=True)
    return re.compile(r"(?<![\w'])(" + "|".join(re.escape(n) for n in names) + r")(?!\w)")


def _bare_deck_cards(text: str) -> list:
    """The deck cards a text names outside [brackets] (skill names that are no card taken out first)."""
    bare = _skills_only_rx().sub(" ", re.sub(r"\[[^\]]*\]", " ", text))
    return sorted({m.group(1) for m in _deck_cards_rx().finditer(bare)})


def _combo_text(key: str, where: str, text, title: bool = False) -> list:
    """A play's text: [Name] cards that exist, and (not in a play's title) no deck card left unbracketed."""
    out = text_problems(text, f"combos {key} {where}")
    if out or not isinstance(text, str):
        return out
    if text.count("[") != text.count("]"):
        return [f"combos {key} {where}: unbalanced [ ]"]
    for n in _bracketed(text):
        if n not in _db():
            out.append(f"combos {key} {where}: [{n}] is not a card in the card database")
    for n in [] if title else _bare_deck_cards(text):
        out.append(f"combos {key} {where}: deck card {n!r} must be written [{n}] (a play shows only with its cards)")
    return out


def combos_problems(combos, sources_dir: Path | None = None) -> list:
    if not isinstance(combos, dict):
        return ["combos: an object keyed by Seeker"]
    out = []
    keys = _seeker_keys()
    for key, e in combos.items():
        if key == "about":
            continue
        if key not in keys:
            out.append(f"combos: {key!r} is not a Seeker key")
            continue
        if not isinstance(e, dict) or not set(e) <= COMBO_ENTRY or not e.get("plays"):
            out.append(f"combos {key}: fields must be plays (one or more), optional watch and watch_ids, sources")
            continue
        own = _own_cards(key)
        for i, p in enumerate(e["plays"], 1):
            if not isinstance(p, dict) or not set(PLAY_FIELDS) <= set(p) <= set(PLAY_FIELDS + PLAY_OPTIONAL):
                have = set(p) if isinstance(p, dict) else set()
                out.append(
                    f"combos {key} play {i}: fields {', '.join(PLAY_FIELDS)}, optional hold, cards "
                    f"(missing {sorted(set(PLAY_FIELDS) - have)}, extra {sorted(have - set(PLAY_FIELDS + PLAY_OPTIONAL))})"
                )
                continue
            for f in PLAY_TEXT:
                if f in p:
                    out += _combo_text(key, f"play {i} {f}", p[f], title=f == "name")
            named = {n for f in PLAY_TEXT for n in _bracketed(p.get(f)) if _deck_card(n) and n not in own}
            cards = p.get("cards", [])
            if not isinstance(cards, list) or set(cards) != named:
                out.append(
                    f"combos {key} play {i}: cards must list the bracketed deck cards {sorted(named)}, not {cards}"
                )
            out += _ids_problems(p["ids"], f"combos {key} play {i}")
        watch = e.get("watch") or []
        for i, t in enumerate(watch, 1):
            out += _combo_text(key, f"watch {i}", t)
        wids = e.get("watch_ids")
        if watch or wids is not None:
            if not isinstance(wids, list) or len(wids) != len(watch):
                out.append(f"combos {key}: watch_ids must hold one ids list per watch line ({len(watch)})")
            else:
                for i, xs in enumerate(wids, 1):
                    out += _ids_problems(xs, f"combos {key} watch {i}")
        src = e.get("sources")
        want = {f"plays.{i}" for i in range(1, len(e["plays"]) + 1)} | {f"watch.{i}" for i in range(1, len(watch) + 1)}
        if not isinstance(src, dict) or set(src) != want:
            have = sorted(src) if isinstance(src, dict) else src
            out.append(f"combos {key}: sources must have exactly {sorted(want)} (has {have})")
        else:
            for k, v in src.items():
                out += _sources_problems(v, f"combos {key} sources.{k}", sources_dir)
    return out


# ---------------------------------------------------------------------------------------------------- matchups
def matchups_problems(matchups, effect_tags, sources_dir: Path | None = None) -> list:
    """`effect_tags`: the tags threats.deck_tags makes (runtime_tags' third)."""
    if not isinstance(matchups, list):
        return ["matchups: a list of entries"]
    out, seen = [], set()
    keys = _seeker_keys() | {"any"}
    tags = set(effect_tags)
    for i, m in enumerate(matchups):
        w = f"matchup {m.get('id', i)!r}" if isinstance(m, dict) else f"matchup {i}"
        if not isinstance(m, dict) or not {"id", "own", "enemy", "text", "ids", "sources"} <= set(m) <= MATCHUP_FIELDS:
            out.append(f"{w}: fields must be id, own, enemy, text, ids, sources, optional own_effects, enemy_effects")
            continue
        if m["id"] in seen:
            out.append(f"{w}: duplicate id")
        seen.add(m["id"])
        for f in ("own", "enemy"):
            if m[f] not in keys:
                out.append(f"{w}: {f} {m[f]!r} is not a Seeker key or 'any'")
        for f in ("own_effects", "enemy_effects"):
            xs = m.get(f, [])
            if not isinstance(xs, list):
                out.append(f"{w}: {f} must be a list")
                continue
            out += [f"{w}: {f} has an effect tag the connector does not make {t!r}" for t in xs if t not in tags]
        if m["own"] == "any" and m["enemy"] == "any" and not (m.get("own_effects") or m.get("enemy_effects")):
            out.append(f"{w}: an entry for any Seeker against any needs an effect key")
        out += text_problems(m["text"], w)
        out += _ids_problems(m["ids"], w)
        out += _sources_problems(m["sources"], w, sources_dir)
    return out


# ------------------------------------------------------------------------------------------------------ notes
def notes_problems(store, known_cond, effect_tags, sources_dir: Path | None = None) -> list:
    """`known_cond`: a container answering `in` (notes_view.KNOWN_COND); `effect_tags`: the bare effect tags a note's
    keys.effects can match (runtime_tags' second)."""
    if not isinstance(store, dict) or not isinstance(store.get("notes"), list):
        return ["notes: a notes store (an object with a `notes` list)"]
    ml = _ml()
    out, seen = [], set()
    tags = set(effect_tags)
    import notes_view  # noqa: PLC0415  (the store as the runtime loads it: its shape and its community checks)

    out += [f"notes store: {p}" for p in notes_view.validate_store(store)]
    ids = [n.get("id") for n in store["notes"] if isinstance(n, dict)]
    for i, n in enumerate(store["notes"]):
        w = f"note {n.get('id', i)!r}" if isinstance(n, dict) else f"note {i}"
        if not isinstance(n, dict):
            out.append(f"{w}: not an object")
            continue
        if not isinstance(n.get("id"), str) or not n["id"]:
            out.append(f"{w}: no id")
        elif n["id"] in seen:
            out.append(f"{w}: duplicate id")
        seen.add(n.get("id"))
        marks = {"community": True, "source": "written", "origin": "written", "status": "live", "kind": "play"}
        for f, v in marks.items():
            if n.get(f) != v:
                out.append(f"{w}: {f} must be {v!r}")
        if n.get("evidence") is not None:
            out.append(f"{w}: a written note has no evidence")
        k = n.get("keys")
        if not isinstance(k, dict):
            out.append(f"{w}: keys must be an object")
        else:
            for f in ("own", "enemy"):
                if k.get(f, "any") not in _seeker_keys() | {"any"}:
                    out.append(f"{w}: keys.{f} {k.get(f)!r} is not a Seeker key or 'any'")
            for t in list(k.get("effects") or []) + list(k.get("effects_all") or []):
                side, _, bare = str(t).rpartition(":")
                if side not in ("own", "enemy") or bare not in tags:
                    out.append(f"{w}: keys effect {t!r} is not own:/enemy: and an effect tag the connector makes")
        ex = n.get("excludes", [])
        if not isinstance(ex, list) or not all(isinstance(x, str) and x != n.get("id") and x in ids for x in ex):
            out.append(f"{w}: excludes must list ids of other notes of this store")
        wh = n.get("when")
        out += [f"{w}: {p}" for p in ml.when_problems(wh, known_cond)]
        if not (isinstance(wh, dict) and wh.get("decision")):
            out.append(f"{w}: a written note needs when.decision (it is shown at its decision only)")
        text = n.get("text")
        out += text_problems(text, w)
        if isinstance(text, str) and len(text) > ml.TEXT_MAX:
            out.append(f"{w}: text is {len(text)} characters (max {ml.TEXT_MAX})")
        out += _sources_problems(n.get("sources"), w, sources_dir)
    return out


# ------------------------------------------------------------------------------------------------------- all
def problems(
    *,
    known_cond=None,
    effect_tags=None,
    note_effects=None,
    plan: dict | None = None,
    combos: dict | None = None,
    matchups: list | None = None,
    notes: dict | None = None,
    handbook_community: str | None = None,
    sources_dir: Path | None = None,
) -> list:
    """Everything wrong with the four files (each read from disk when not given). The tags default to runtime_tags():
    `known_cond` the condition tags a note's when.cond may name (a container), `note_effects` the bare effect tags a
    note's keys.effects may name, `effect_tags` those a matchup's own/enemy_effects may name. `sources_dir`: when
    given, every source must be a file there. A plan general item and a note never share an id (one place each)."""
    if known_cond is None or effect_tags is None or note_effects is None:
        rk, rn, rm = runtime_tags()
        known_cond = rk if known_cond is None else known_cond
        note_effects = rn if note_effects is None else note_effects
        effect_tags = rm if effect_tags is None else effect_tags
    hb = handbook_community if handbook_community is not None else HANDBOOK_COMMUNITY_FILE.read_text(encoding="utf-8")
    p = plan if plan is not None else load_plan()
    n = notes if notes is not None else load_notes()
    out = plan_problems(p, hb, sources_dir)
    out += combos_problems(combos if combos is not None else load_combos(), sources_dir)
    out += matchups_problems(matchups if matchups is not None else load_matchups(), effect_tags, sources_dir)
    out += notes_problems(n, known_cond, note_effects, sources_dir)
    general = {it.get("id") for it in ((p or {}).get("general") or {}).get("items") or [] if isinstance(it, dict)}
    noted = {x.get("id") for x in (n or {}).get("notes") or [] if isinstance(x, dict)}
    for i in sorted(general & noted - {None}):
        out.append(f"{i}: both a plan general item and a note (each advice item lives in one place)")
    if not setup_block(hb):
        out.append(f"HANDBOOK_COMMUNITY.md: no setup block ({SETUP_OPEN} ... {SETUP_CLOSE}) in its general block")
    return out


def validate(**kw) -> None:
    """problems(**kw), raised as one ValueError naming each problem on its own line."""
    out = problems(**kw)
    if out:
        raise ValueError("community content:\n" + "\n".join(out))
