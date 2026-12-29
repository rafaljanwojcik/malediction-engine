"""Generate lua/data/workshop_data.lua: the facts the Deck Workshop reads (global WORKSHOP_DATA).

    sigils         {seeker key = {faction, ...}}: the sigils each Seeker bears (data/seeker_sigils.json)
    card_faction   {[deck card] = faction or false}: every supported deck card (unit, attachment, channel, swift); a
                   card that bears two sigils (data/seeker_sigils.json `_cards`) has the list of both
    card_rank      {[deck card] = "basic" | "elite" | "unique"}
    classes        {[card] = {class, ...}}: threats.card_classes from the printed text, in threats.CLASSES order, for
                   every supported deck card, Seeker and Legacy (a card with no class is left out)
    card_tags      {[card] = {tag, ...}}: the card's text tags (mine_lessons EFFECT_TAGS and COMMUNITY_EFFECT_TAGS),
                   the same cards (none left out)
    units          {[unit card] = {cost = n, rng = n}}: what threats.deck_tags reads for `swarm` / `ranged_units`
    tag_rules      threats.deck_tags' thresholds (swarm_copies, swarm_cost, ranged_copies, ranged_rng)
    matchups       {seeker = {vs seeker = {wins, games, read, source}}} (data/seeker_matchups.json)
    counter_rules  {{id, when, counter, weight, text, sources}, ...} (scripts/agent_bridge/COUNTER_RULES.json)
    list_scores    {seeker = {["community:<name>" | "ranked:<name>"] = {games, wins, win_rate}}}: a ranked list's
                   "73.3% over 15 games", a community list's record "(Veloma, 4-1)" in its source credit; a list with
                   neither is left out

The deck tags of a list are then, in Lua as in threats.deck_tags: the union of its cards' card_tags (the Seeker and
Legacy included); push_pull when a card (the Seeker and Legacy included) has the class `forced`; swarm when its unit
copies costing swarm_cost or less reach swarm_copies; ranged_units when its unit copies with rng >= ranged_rng reach
ranged_copies (frozen_deck_tags below is that computation, and the tests hold it equal to threats.deck_tags).

Every input is checked here and the run fails loudly: the sigil table names the twelve Seekers of lua/setup.lua's
SEEKER_LIST with factions the card data knows, a card bearing two sigils (`_cards`) is a deck card with known factions,
its data faction among them, and every shipped list (box, community, ranked) passes the faction rule with it (docs/reference/game_rules.md s18: a card with sigils only if the Seeker bears them all; a factionless card in
any deck); every counter rule names a known class, tag or card type, has bounds, a weight from 0 to 1, a text and
sources.

Run from the repository root:
    python scripts/gen_workshop_data.py           # write the file
    python scripts/gen_workshop_data.py --check   # exit 1 when the file differs from what its sources give
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
sys.path.insert(0, str(ROOT / "scripts" / "agent_bridge"))

import mine_lessons as ML  # noqa: E402
import threats as T  # noqa: E402
from gen_deck_lists import lua_str  # noqa: E402
from gen_seeker_decks import read_seeker_list  # noqa: E402

SIGILS_JSON = ROOT / "data" / "seeker_sigils.json"
MATCHUPS_JSON = ROOT / "data" / "seeker_matchups.json"
RULES_JSON = ROOT / "scripts" / "agent_bridge" / "COUNTER_RULES.json"
TAGS_JSON = ROOT / "data" / "card_effect_tags.json"
COMMUNITY_JSON = ROOT / "scripts" / "agent_bridge" / "community_decks.json"
RANKED_JSON = ROOT / "scripts" / "agent_bridge" / "ranked_decks.json"
CARD_DB_JSON = ROOT / "data" / "card_database.json"
SETUP_LUA = ROOT / "lua" / "setup.lua"
OUT_LUA = ROOT / "lua" / "data" / "workshop_data.lua"

DECK_CARD_TYPES = ("unit", "attachment", "channel", "swift")
TEXT_CARD_TYPES = DECK_CARD_TYPES + ("seeker", "legacy")
DECK_TAGS = ("swarm", "ranged_units", "push_pull")
INDENT = "    "
WIDTH = 120  # .stylua.toml column_width


class WorkshopDataError(Exception):
    """An input is malformed or disagrees with the card data."""


# ------------------------------------------------------------------------------------------------------------ inputs
def load_card_db(path: Path = CARD_DB_JSON) -> dict[str, dict]:
    """{name: row} for the supported cards (the engine's CARD_DB leaves out rows marked "unsupported")."""
    db = json.loads(path.read_text(encoding="utf-8"))
    return {c["name"]: c for c in db.get("cards", []) if c.get("name") and not c.get("unsupported")}


def _read(path: Path):
    return json.loads(path.read_text(encoding="utf-8"))


def load_sigils(path: Path = SIGILS_JSON) -> dict[str, list[str]]:
    return {k: list(v["sigils"]) for k, v in _read(path).items() if not k.startswith("_")}


def load_card_sigils(path: Path = SIGILS_JSON) -> dict[str, list[str]]:
    """{card: [faction, ...]}: data/seeker_sigils.json `_cards`, the cards that bear more sigils than the card data's
    one faction (the printed Jonru's Collector bears Conclave and Legion, docs/decisions.md)."""
    return {k: list(v) for k, v in (_read(path).get("_cards") or {}).items()}


def card_sigils_of(name: str, db: dict[str, dict], card_sigils: dict[str, list[str]] | None = None) -> list[str]:
    """The sigils a card bears: its `_cards` entry, else the card data's faction; [] for none."""
    over = load_card_sigils() if card_sigils is None else card_sigils
    if name in over:
        return list(over[name])
    f = (db.get(name) or {}).get("faction")
    return [f] if f else []


def check_card_sigils(card_sigils: dict, db: dict[str, dict]) -> None:
    """Every `_cards` entry: a supported deck card, two or more distinct known factions, the card data's own faction
    among them."""
    factions = {r.get("faction") for r in db.values() if r.get("faction")}
    for name, sig in card_sigils.items():
        row = db.get(name)
        if row is None or row.get("card_type") not in DECK_CARD_TYPES:
            raise WorkshopDataError(f"seeker_sigils.json _cards {name!r}: not a deck card of the card data")
        if not isinstance(sig, list) or len(sig) < 2 or len(set(sig)) != len(sig) or not set(sig) <= factions:
            raise WorkshopDataError(f"seeker_sigils.json _cards {name!r}: needs two or more distinct known factions")
        if row.get("faction") and row["faction"] not in sig:
            raise WorkshopDataError(f"seeker_sigils.json _cards {name!r}: the card data's {row['faction']} is missing")


def load_matchups(path: Path = MATCHUPS_JSON) -> dict[str, dict]:
    return {k: v for k, v in _read(path).items() if not k.startswith("_")}


def load_counter_rules(path: Path = RULES_JSON) -> list[dict]:
    return list(_read(path).get("rules") or [])


def sigil_violations(
    cards: dict, sigils: list[str], db: dict[str, dict], label: str, card_sigils: dict[str, list[str]] | None = None
) -> list[str]:
    """The cards of a list the faction rule refuses for a Seeker bearing `sigils`: a card's sigils (card_sigils_of)
    must all be the Seeker's; a factionless card goes in any deck."""
    over = load_card_sigils() if card_sigils is None else card_sigils
    out = []
    for name in sorted(cards):
        need = card_sigils_of(name, db, over)
        if need and not set(need) <= set(sigils):
            out.append(f"{label}: {name} is {' and '.join(need)}, the Seeker bears {', '.join(sigils)}")
    return out


def known_tags() -> set[str]:
    return set(ML.EFFECT_TAGS) | set(getattr(ML, "COMMUNITY_EFFECT_TAGS", {})) | {"swarm", "ranged_units"}


def _check_selector(sel, where: str) -> None:
    if not isinstance(sel, dict):
        raise WorkshopDataError(f"{where}: a selector must be an object")
    kinds = [k for k in ("class", "tag", "type") if k in sel]
    if len(kinds) != 1:
        raise WorkshopDataError(f"{where}: name exactly one of class, tag, type")
    kind, value = kinds[0], sel[kinds[0]]
    allowed = {"class": {k for k, _ in T.CLASSES}, "tag": known_tags(), "type": set(DECK_CARD_TYPES)}[kind]
    if value not in allowed:
        raise WorkshopDataError(f"{where}: unknown {kind} {value!r}")
    bounds = [b for b in ("min", "max") if b in sel]
    if not bounds:
        raise WorkshopDataError(f"{where}: needs a min or a max")
    for b in bounds:
        if not isinstance(sel[b], int) or isinstance(sel[b], bool) or sel[b] < 0:
            raise WorkshopDataError(f"{where}: {b} must be a whole number of 0 or more")
    extra = set(sel) - {kind, "min", "max"}
    if extra:
        raise WorkshopDataError(f"{where}: unknown fields {sorted(extra)}")


def check_rules(rules: list[dict]) -> None:
    seen = set()
    for r in rules:
        rid = r.get("id")
        if not isinstance(rid, str) or not rid or rid in seen:
            raise WorkshopDataError(f"counter rule {rid!r}: needs a unique id")
        seen.add(rid)
        _check_selector(r.get("when"), f"counter rule {rid} when")
        _check_selector(r.get("counter"), f"counter rule {rid} counter")
        w = r.get("weight")
        if not isinstance(w, int | float) or isinstance(w, bool) or not 0 <= w <= 1:
            raise WorkshopDataError(f"counter rule {rid}: weight must be from 0 to 1")
        if not isinstance(r.get("text"), str) or not r["text"].strip():
            raise WorkshopDataError(f"counter rule {rid}: needs a text")
        src = r.get("sources")
        if not isinstance(src, list) or not src or not all(isinstance(s, str) and s for s in src):
            raise WorkshopDataError(f"counter rule {rid}: needs sources")


RANKED_SCORE = re.compile(r"(\d+(?:\.\d+)?)% over (\d+) games?")
COMMUNITY_SCORE = re.compile(r"\((?:[^()]*?,\s*)?(\d+)-(\d+)\)")


def parse_score(kind: str, source: str) -> dict | None:
    """{games, wins, win_rate} from a list's source credit, or None: a ranked list's "73.3% over 15 games" (wins
    rounded from the rate), a community list's record "(Veloma, 4-1)" (wins-losses)."""
    if kind == "ranked":
        m = RANKED_SCORE.search(source)
        if not m:
            return None
        rate, games = float(m.group(1)) / 100, int(m.group(2))
        return {"games": games, "wins": round(rate * games), "win_rate": round(rate, 4)}
    m = COMMUNITY_SCORE.search(source)
    if not m:
        return None
    wins, losses = int(m.group(1)), int(m.group(2))
    if wins + losses == 0:
        return None
    return {"games": wins + losses, "wins": wins, "win_rate": round(wins / (wins + losses), 4)}


# ----------------------------------------------------------------------------------------------------------- build
def card_tags_of(name: str, db: dict, skills: dict) -> list[str]:
    return sorted(
        set(ML.deck_effect_tags([name], db, skills))
        | set(ML.deck_effect_tags([name], db, skills, getattr(ML, "COMMUNITY_EFFECT_TAGS", {})))
    )


def frozen_deck_tags(cards: dict, data: dict, extra=()) -> set:
    """threats.deck_tags computed from the frozen facts only (what lua/workshop_analysis.lua will do)."""
    names = [n for n, c in cards.items() if c] + [str(x) for x in extra or () if x]
    out = set()
    for n in names:
        out |= set(data["card_tags"].get(n, []))
        if "forced" in data["classes"].get(n, []):
            out.add("push_pull")
    rules = data["tag_rules"]
    swarm = ranged = 0
    for n, c in cards.items():
        u = data["units"].get(n)
        if u is None or not isinstance(c, int):
            continue
        if u.get("cost") is not None and u["cost"] <= rules["swarm_cost"]:
            swarm += c
        if u["rng"] >= rules["ranged_rng"]:
            ranged += c
    if swarm >= rules["swarm_copies"]:
        out.add("swarm")
    if ranged >= rules["ranged_copies"]:
        out.add("ranged_units")
    return out


def shipped(seeker_keys: list[str], db: dict) -> list[tuple[str, str, str, dict, str]]:
    """[(seeker, kind, list name, cards, source credit)]: the box decks (their deck cards), then the community and
    ranked lists."""
    boxes = _read(TAGS_JSON).get("decks") or {}
    out = []
    for key in seeker_keys:
        box = boxes.get(key) or {}
        deck = {n: c for n, c in box.items() if (db.get(n) or {}).get("card_type") not in ("seeker", "legacy")}
        out.append((key, "official", key, deck, ""))
    for kind, path in (("community", COMMUNITY_JSON), ("ranked", RANKED_JSON)):
        for key, lists in _read(path).items():
            if key.startswith("_"):
                continue
            for name, entry in lists.items():
                out.append((key, kind, name, dict(entry.get("cards") or {}), entry.get("source") or ""))
    return out


def build_data() -> dict:
    keys = [row["key"] for row in read_seeker_list(SETUP_LUA)]
    if not keys:
        raise WorkshopDataError(f"no SEEKER_LIST rows read from {SETUP_LUA}")
    db = load_card_db()
    if not T.data_ok():
        raise WorkshopDataError("threats.py cannot read the card data")
    skills = T._SKILLS or {}

    sigils = load_sigils()
    if sorted(sigils) != sorted(keys):
        raise WorkshopDataError(f"seeker_sigils.json: Seekers {sorted(sigils)} differ from SEEKER_LIST {sorted(keys)}")
    factions = {r.get("faction") for r in db.values() if r.get("faction")}
    for key, sig in sigils.items():
        if not sig or len(set(sig)) != len(sig) or not set(sig) <= factions:
            raise WorkshopDataError(f"seeker_sigils.json {key}: bad sigils {sig}")

    card_sigils = load_card_sigils()
    check_card_sigils(card_sigils, db)

    lists = shipped(keys, db)
    bad = []
    for row in lists:
        bad += sigil_violations(row[3], sigils[row[0]], db, f"{row[1]} {row[0]}/{row[2]}", card_sigils)
    if bad:
        raise WorkshopDataError("the faction rule refuses shipped lists: " + "; ".join(bad))

    matchups = load_matchups()
    for own, row in matchups.items():
        for vs, e in row.items():
            if own not in keys or vs not in keys or own == vs:
                raise WorkshopDataError(f"seeker_matchups.json {own}/{vs}: unknown or same Seeker")
            if not (
                isinstance(e.get("games"), int) and isinstance(e.get("wins"), int) and 0 <= e["wins"] <= e["games"]
            ):
                raise WorkshopDataError(f"seeker_matchups.json {own}/{vs}: wins and games must be 0 <= wins <= games")

    rules = load_counter_rules()
    check_rules(rules)

    card_faction, card_rank, classes, card_tags, units = {}, {}, {}, {}, {}
    for name, row in db.items():
        kind = row.get("card_type")
        if kind not in TEXT_CARD_TYPES:
            continue
        if kind in DECK_CARD_TYPES:
            card_faction[name] = list(card_sigils[name]) if name in card_sigils else (row.get("faction") or False)
            card_rank[name] = row.get("rank")
        cl = [k for k, _ in T.CLASSES if k in T.card_classes(name)]
        if cl:
            classes[name] = cl
        tg = card_tags_of(name, db, skills)
        if tg:
            card_tags[name] = tg
        if kind == "unit":
            cost = row.get("echo_cost")
            units[name] = {
                "cost": cost if isinstance(cost, int) else None,
                "rng": (row.get("stats") or {}).get("range") or 0,
            }

    scores: dict[str, dict] = {}
    for row in lists:
        if row[1] == "official":
            continue
        s = parse_score(row[1], row[4])
        if s:
            scores.setdefault(row[0], {})[f"{row[1]}:{row[2]}"] = s

    return {
        "sigils": {k: sigils[k] for k in keys},
        "card_faction": card_faction,
        "card_rank": card_rank,
        "classes": classes,
        "card_tags": card_tags,
        "units": units,
        "tag_rules": {
            "swarm_copies": T.SWARM_COPIES,
            "swarm_cost": T.SWARM_COST,
            "ranged_copies": T.RANGED_COPIES,
            "ranged_rng": T.RANGED_RNG,
        },
        "matchups": {
            own: {vs: {k: e[k] for k in ("wins", "games", "read", "source")} for vs, e in row.items()}
            for own, row in matchups.items()
        },
        "counter_rules": [{k: r[k] for k in ("id", "when", "counter", "weight", "text", "sources")} for r in rules],
        "list_scores": scores,
    }


# ---------------------------------------------------------------------------------------------------------- render
IDENT = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")
LUA_KEYWORDS = {
    "and", "break", "do", "else", "elseif", "end", "false", "for", "function", "goto", "if", "in", "local", "nil",
    "not", "or", "repeat", "return", "then", "true", "until", "while",
}  # fmt: skip


def lua_key(k: str) -> str:
    return k if IDENT.match(k) and k not in LUA_KEYWORDS else f"[{lua_str(k)}]"


def lua_scalar(v) -> str:
    if v is None or v is False:
        return "false" if v is False else "nil"
    if v is True:
        return "true"
    if isinstance(v, int):
        return str(v)
    if isinstance(v, float):
        return repr(v)
    return lua_str(str(v))


def is_scalar(v) -> bool:
    return not isinstance(v, dict | list)


def inline(v) -> str | None:
    """One-line form of a table of scalars, as StyLua writes it; None for a nested table."""
    if isinstance(v, list) and all(is_scalar(x) for x in v):
        return "{}" if not v else "{ " + ", ".join(lua_scalar(x) for x in v) + " }"
    if isinstance(v, dict) and all(is_scalar(x) for x in v.values()):
        items = [f"{lua_key(k)} = {lua_scalar(x)}" for k, x in v.items() if x is not None]
        return "{}" if not items else "{ " + ", ".join(items) + " }"
    return None


def render_value(v, depth: int, prefix: str, out: list[str]) -> None:
    """Append `prefix .. v ..","` at `depth`, inline when it fits the column width, else one entry per line."""
    pad = INDENT * depth
    if is_scalar(v):
        out.append(f"{pad}{prefix}{lua_scalar(v)},")
        return
    one = inline(v)
    if one is not None and len(pad) + len(prefix) + len(one) + 1 <= WIDTH:
        out.append(f"{pad}{prefix}{one},")
        return
    if not v:
        out.append(f"{pad}{prefix}{{}},")
        return
    out.append(f"{pad}{prefix}{{")
    if isinstance(v, dict):
        for k in v:
            if v[k] is not None:
                render_value(v[k], depth + 1, f"{lua_key(k)} = ", out)
    else:
        for x in v:
            render_value(x, depth + 1, "", out)
    out.append(f"{pad}}},")


def sort_keys(v, top: bool = False):
    """Sorted dict keys everywhere except where order is meaning (lists stay in order; the top level and a rule keep
    the order they are written in)."""
    if isinstance(v, dict):
        keys = list(v) if top else sorted(v)
        return {k: sort_keys(v[k]) for k in keys}
    if isinstance(v, list):
        return [sort_keys(x) for x in v]
    return v


def render(data: dict) -> str:
    lines = [
        "-- GENERATED by scripts/gen_workshop_data.py: do not edit by hand.",
        "-- The Deck Workshop's facts: the Seekers' sigils (data/seeker_sigils.json), every deck card's faction and rank",
        "-- (data/card_database.json), effect classes and card tags frozen from the printed text (threats.py,",
        "-- mine_lessons.py), the unit facts threats.deck_tags reads, Seeker matchups (data/seeker_matchups.json), the",
        "-- counter rules (scripts/agent_bridge/COUNTER_RULES.json) and the shipped lists' scores (their source credits).",
        "-- Regenerate: python scripts/gen_workshop_data.py (--check: exit 1 when this file is stale)",
        "",
        "WORKSHOP_DATA = {",
    ]
    body: list[str] = []
    ordered = sort_keys(data, top=True)
    rules = []
    for r in data["counter_rules"]:
        rules.append({k: sort_keys(r[k]) for k in ("id", "when", "counter", "weight", "text", "sources")})
    ordered["counter_rules"] = rules
    for k, v in ordered.items():
        render_value(v, 1, f"{lua_key(k)} = ", body)
    lines += body
    lines += ["}", ""]
    return "\n".join(lines)


def generate() -> str:
    return render(build_data())


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Build lua/data/workshop_data.lua")
    ap.add_argument("--check", action="store_true", help="compare with the file on disk; write nothing")
    args = ap.parse_args(argv)
    try:
        text = generate()
    except WorkshopDataError as e:
        print(f"ERROR: {e}", file=sys.stderr)
        return 2
    if args.check:
        current = OUT_LUA.read_text(encoding="utf-8").replace("\r\n", "\n") if OUT_LUA.exists() else None
        if current != text:
            print(f"STALE: {OUT_LUA.relative_to(ROOT)} differs from its sources; run scripts/gen_workshop_data.py")
            return 1
        print("workshop data up to date")
        return 0
    OUT_LUA.parent.mkdir(parents=True, exist_ok=True)
    OUT_LUA.write_text(text, encoding="utf-8", newline="\n")
    print(f"wrote {OUT_LUA.relative_to(ROOT)} ({len(text)} chars)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
