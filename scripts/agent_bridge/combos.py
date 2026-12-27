"""The `combos` lookup: a short sheet per Seeker on how to play it, which the playing agent calls up (never pushed into
the view; one line at the start of a game says it exists). Data: COMBOS.json, one entry per Seeker key, validated on
load. Shape, writing rules and the steps to add a Seeker: docs/dev/agent_lookups_combos.md.

    sheet(seeker)       the rendered sheet, or None (no entry, unknown Seeker)
    start_line(seeker)  one line saying the sheet exists and that `combos` shows it, or None
"""

from __future__ import annotations

import json
import re
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
COMBOS_FILE = HERE / "COMBOS.json"
CARD_DB_FILE = ROOT / "data" / "card_database.json"
SKILLS_FILE = ROOT / "data" / "skill_taxonomy.json"

MAX_CHARS = 1800  # a rendered sheet, whole (tests/test_combos.py checks every entry)
PLAY_FIELDS = ("name", "how", "needs", "fails")
SOURCED_FIELDS = ("how", "needs", "fails")  # a play's name is a title, not a statement
TOP_FIELDS = {"wins", "plays", "watch", "sources"}
# abbreviations whose full stop does not end a sentence
ABBREVIATIONS = ("e.g.", "i.e.", "vs.", "cf.")
# words of a Seeker card's name too common to mean that Seeker
COMMON_WORDS = {"the", "who", "of", "prime", "mad", "dreams"}

_DATA: dict | None = None
_DB_NAMES: set | None = None
_SKILL_NAMES: list | None = None


def _core():
    import core  # late: core imports this module

    return core


def _seeker_key(name) -> str | None:
    """The connector's Seeker key for a key, a Seeker card's or a Legacy card's name, any case (core.seeker_key)."""
    if not isinstance(name, str) or not name.strip():
        return None
    return _core().seeker_key(name)


def _seeker_cards() -> dict:
    return _core().SEEKER_CARDS


def _db_names() -> set:
    global _DB_NAMES
    if _DB_NAMES is None:
        cards = json.loads(CARD_DB_FILE.read_text(encoding="utf-8")).get("cards") or []
        _DB_NAMES = {str(c.get("name")) for c in cards if isinstance(c, dict)}
    return _DB_NAMES


def _skill_names() -> list:
    """Skill names that are not card names, longest first: "Divine Retribution" holds the card name Retribution, and
    is removed before the bare-card-name check. A skill named exactly as a card stays checked."""
    global _SKILL_NAMES
    if _SKILL_NAMES is None:
        names = json.loads(SKILLS_FILE.read_text(encoding="utf-8"))
        _SKILL_NAMES = sorted((n for n in names if n not in _db_names()), key=len, reverse=True)
    return _SKILL_NAMES


def _sentences(text: str) -> int:
    """Sentences in `text`: a ".", "!" or "?" followed by a space or the end, except in an abbreviation."""
    t = text
    for a in ABBREVIATIONS:
        t = re.sub(r"(?<!\w)" + re.escape(a), a.replace(".", ""), t, flags=re.I)
    return len([s for s in re.split(r"[.!?](?:\s+|$)", t) if s.strip()])


def _open_paren_depth(text: str) -> int:
    depth = 0
    for ch in text:
        if ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
    return depth


def _check_cards(key: str, where: str, text: str) -> None:
    """Card names are written [Name]. Each must exist in the card database. A card that is not this Seeker's own
    (its Seeker or Legacy card) is an example only: "e.g. " directly before it, inside an open parenthesis, so that
    the sheet still reads right for a deck without it. Outside the brackets no card name may appear, in any case."""
    if text.count("[") != text.count("]") or re.search(r"\[[^\]]*\[|\][^\[]*\]", text):
        raise ValueError(f"combos {key}: {where}: unbalanced [ ] in {text!r}")
    own = {card for card, k in _seeker_cards().items() if k == key}
    for m in re.finditer(r"\[([^\]]*)\]", text):
        name = m.group(1)
        if name not in _db_names():
            raise ValueError(f"combos {key}: {where}: [{name}] is not a card in the card database")
        if name in own:
            continue
        before = text[: m.start()]
        if not before.endswith("e.g. ") or _open_paren_depth(before) < 1:
            raise ValueError(f"combos {key}: {where}: deck card [{name}] is only allowed as '(e.g. [{name}] ...)'")
    bare = re.sub(r"\[[^\]]*\]", " ", text)
    for s in _skill_names():
        bare = re.sub(re.escape(s), " ", bare, flags=re.I)
    for name in _db_names():
        if re.search(r"(?<!\w)" + re.escape(name) + r"(?!\w)", bare, re.I):
            raise ValueError(f"combos {key}: {where}: card name {name!r} must be written [{name}]")


def _other_seeker_words(key: str) -> set:
    """The names and epithets of every other Seeker: its key, its Seeker card's name and each word of it (four
    letters or more, common words left out), and its Legacy card's full name."""
    core = _core()
    out = set()
    for card, k in _seeker_cards().items():
        if k == key:
            continue
        out.add(k)
        out.add(card.lower())
        if card in core.SEEKER_LEGACIES:
            continue
        out.add(card.split(",")[0].lower())
        for w in re.split(r"[\s,]+", card.lower()):
            if len(w) >= 4 and w not in COMMON_WORDS:
                out.add(w)
    return out


def _check_seekers(key: str, where: str, text: str) -> None:
    bare = re.sub(r"\[[^\]]*\]", " ", text).lower()
    for w in _other_seeker_words(key):
        if re.search(r"(?<!\w)" + re.escape(w) + r"(?!\w)", bare):
            raise ValueError(f"combos {key}: {where}: names another Seeker ({w!r}); matchups are the threats lookup's")


def _text(key: str, where: str, value) -> str:
    if not isinstance(value, str) or not value.strip():
        raise ValueError(f"combos {key}: {where} must be non-empty text")
    _check_cards(key, where, value)
    _check_seekers(key, where, value)
    return value


def _sourced(entry: dict) -> dict:
    """The statement fields of an entry by source path: "wins", "plays.N.how|needs|fails", "watch.N"."""
    out = {"wins": entry["wins"]}
    for i, p in enumerate(entry["plays"], 1):
        for f in SOURCED_FIELDS:
            out[f"plays.{i}.{f}"] = p[f]
    for i, t in enumerate(entry.get("watch") or [], 1):
        out[f"watch.{i}"] = t
    return out


def _check_sources(key: str, entry: dict) -> None:
    """`sources` (never rendered): for every statement field, one non-empty source per sentence, in order."""
    src = entry.get("sources")
    if not isinstance(src, dict):
        raise ValueError(f"combos {key}: sources must be an object: field path -> one source per sentence")
    fields = _sourced(entry)
    stale = set(src) - set(fields)
    if stale:
        raise ValueError(f"combos {key}: sources for fields that do not exist: {sorted(stale)}")
    for path, text in fields.items():
        s = src.get(path)
        n = _sentences(text)
        if not isinstance(s, list) or len(s) != n:
            raise ValueError(f"combos {key}: sources.{path} must list {n} source(s), one per sentence")
        if not all(isinstance(x, str) and x.strip() for x in s):
            raise ValueError(f"combos {key}: sources.{path} has an empty source")


def validate(key: str, entry) -> None:
    """Raise ValueError when `entry` is not a valid sheet for Seeker `key`."""
    if not isinstance(entry, dict):
        raise ValueError(f"combos {key}: the entry must be an object")
    extra = set(entry) - TOP_FIELDS
    if extra or "wins" not in entry or "plays" not in entry:
        raise ValueError(f"combos {key}: fields must be wins, plays, optional watch, sources (extra: {sorted(extra)})")
    n = _sentences(_text(key, "wins", entry["wins"]))
    if not 2 <= n <= 3:
        raise ValueError(f"combos {key}: wins must be two or three sentences, not {n}")
    plays = entry["plays"]
    if not isinstance(plays, list) or not 3 <= len(plays) <= 4:
        raise ValueError(f"combos {key}: plays must be a list of three or four entries")
    for i, p in enumerate(plays, 1):
        if not isinstance(p, dict) or set(p) != set(PLAY_FIELDS):
            raise ValueError(f"combos {key}: play {i} must have exactly {', '.join(PLAY_FIELDS)}")
        for f in PLAY_FIELDS:
            _text(key, f"play {i} {f}", p[f])
    if "watch" in entry:
        w = entry["watch"]
        if not isinstance(w, list) or not 1 <= len(w) <= 2:
            raise ValueError(f"combos {key}: watch must be a list of one or two entries")
        for i, t in enumerate(w, 1):
            _text(key, f"watch {i}", t)
    _check_sources(key, entry)
    size = len(render(key, entry))
    if size > MAX_CHARS:
        raise ValueError(f"combos {key}: the rendered sheet is {size} characters, over {MAX_CHARS}")


def load(path: Path = COMBOS_FILE) -> dict:
    """Read and validate a combos file: {seeker key: entry}."""
    data = json.loads(Path(path).read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError("combos: the file must hold an object keyed by Seeker")
    keys = set(_seeker_cards().values())
    for key, entry in data.items():
        if key not in keys:
            raise ValueError(f"combos: {key!r} is not a Seeker key")
        validate(key, entry)
    return data


def _data() -> dict:
    global _DATA
    if _DATA is None:
        _DATA = load()
    return _DATA


def _seeker_name(key: str) -> str:
    for card, k in _seeker_cards().items():
        if k == key and card not in _core().SEEKER_LEGACIES:
            return card.split(",")[0]
    return key.title()


def _plain(text: str) -> str:
    return text.replace("[", "").replace("]", "")


def render(key: str, entry: dict) -> str:
    """The sheet as the agent reads it (`sources` is never shown)."""
    lines = [f"COMBOS: {_seeker_name(key)} (to weigh, not orders)", "How it wins: " + _plain(entry["wins"])]
    for i, p in enumerate(entry["plays"], 1):
        lines.append(f"{i}. {_plain(p['name'])}")
        lines.append(" Do: " + _plain(p["how"]))
        lines.append(" Needs: " + _plain(p["needs"]))
        lines.append(" Fails: " + _plain(p["fails"]))
    if entry.get("watch"):
        lines.append("Watch: " + " ".join(_plain(t) for t in entry["watch"]))
    return "\n".join(lines)


def sheet(seeker_key: str | None) -> str | None:
    """The combos sheet of a Seeker (a key, a Seeker card's or a Legacy card's name), or None when it has none."""
    key = _seeker_key(seeker_key)
    entry = _data().get(key) if key else None
    return render(key, entry) if entry else None


# ---- Step 12 (the `plan` community mode): the community plays, a block of its own after the unchanged sheet
COMMUNITY_HEAD = "COMMUNITY PLAYS (from community guides; suggestions, not orders):"
DECK_TYPES = ("unit", "channel", "swift", "attachment")  # the cards a deck may hold or lack
_DB_TYPES: dict | None = None


def _db_types() -> dict:
    global _DB_TYPES
    if _DB_TYPES is None:
        cards = json.loads(CARD_DB_FILE.read_text(encoding="utf-8")).get("cards") or []
        _DB_TYPES = {str(c.get("name")): c.get("card_type") for c in cards if isinstance(c, dict)}
    return _DB_TYPES


def _holds(deck, names) -> bool:
    """Every card of `names` is in `deck` ({card: copies}, [card, ...]; None: not known, holds nothing)."""
    have = {k for k, v in deck.items() if v} if isinstance(deck, dict) else set(deck or ())
    return all(n in have for n in names)


def community_block(seeker_key: str | None, deck, community: dict | None) -> tuple[str | None, list]:
    """(the community plays of a Seeker that `deck` can make, their ids): COMBOS_COMMUNITY.json as loaded
    (`community`), a play only while the deck holds its `cards`, a watch line only while it holds the deck cards it
    brackets. Ids (fix round 3, R21): a shown play's own `ids` (the advice ids it carries) and a shown watch line's
    `watch_ids` entry, in order; a play or watch line with none keeps its place id, C-<key>-<n> / C-<key>-watch (or
    C-<key>-watch-<i>). No cap: a play is shown whole. (None, []) with no data, no entry or nothing the deck can make."""
    key = _seeker_key(seeker_key) if isinstance(community, dict) else None
    e = community.get(key) if key and key != "about" else None
    if not isinstance(e, dict):
        return None, []
    lines, ids = [], []
    shown = 0
    for i, p in enumerate(e.get("plays") or [], 1):
        if not isinstance(p, dict) or not _holds(deck, p.get("cards") or []):
            continue
        shown += 1
        own = [x for x in p.get("ids") or [] if isinstance(x, str)] if isinstance(p.get("ids"), list) else []
        ids += own or [f"C-{key}-{i}"]
        lines.append(f"C{shown}. {_plain(p['name'])}")
        lines.append(" Do: " + _plain(p["how"]))
        lines.append(" Needs: " + _plain(p["needs"]))
        lines.append(" Fails: " + _plain(p["fails"]))
        if p.get("hold"):
            lines.append(" Hold: " + _plain(p["hold"]))
    watch = e.get("watch") or []
    wids = e.get("watch_ids") if isinstance(e.get("watch_ids"), list) else []
    seen = []
    for i, t in enumerate(watch, 1):
        # its own Seeker and Legacy, relics and terrain are no deck cards: never needed
        need = [n for n in re.findall(r"\[([^\]]*)\]", t) if _db_types().get(n) in DECK_TYPES]
        if _holds(deck, need):
            seen.append(t)
            w = wids[i - 1] if i <= len(wids) and isinstance(wids[i - 1], list) else []
            w = [x for x in w if isinstance(x, str)]
            ids += w or [f"C-{key}-watch" if len(watch) == 1 else f"C-{key}-watch-{i}"]
    if seen:
        lines.append("Watch: " + " ".join(_plain(t) for t in seen))
    if not lines:
        return None, []
    return "\n".join([COMMUNITY_HEAD] + lines), ids


def sheet_with_community(seeker_key: str | None, deck, community: dict | None) -> tuple[str | None, list]:
    """(the sheet, then the community block when it has one; the block's ids). With no community data: (sheet(),
    []), byte for byte. The sheet is the unchanged prefix."""
    base = sheet(seeker_key)
    block, ids = community_block(seeker_key, deck, community) if community is not None else (None, [])
    if block is None:
        return base, []
    return (base + "\n" + block if base else block), ids


def start_line(seeker_key: str | None) -> str | None:
    """One line for the start of a game saying the sheet exists, or None when there is no sheet."""
    key = _seeker_key(seeker_key)
    if not key or key not in _data():
        return None
    return f"COMBOS: a short sheet on how to play {_seeker_name(key)} is available; send `combos` to read it."
