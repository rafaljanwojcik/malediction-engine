"""Generate lua/data/deck_lists.lua: the deck lists the Decks screen offers for each Seeker.

For every Seeker key of lua/setup.lua's SEEKER_LIST:

- ``official``: the box deck, from data/card_effect_tags.json "decks" (its 30 deck cards; the box's Seeker and Legacy
  are split out into ``seeker`` / ``legacy``);
- ``community``: the community lists of scripts/agent_bridge/community_decks.json, in the file's order (the first is
  the default), each with its name and its source credit;
- ``ranked``: the top-ranked lists of scripts/agent_bridge/ranked_decks.json (the malediction.gg Play Network deck
  listing, read 2026-12-28: win rate weighted by the number of games), in the file's order (the first is the one the
  Decks screen's "Top ranked" option plays), each with its name (the file's key), its title (the list's own name on
  the listing) and its source credit.

Every list is checked here, and the run fails loudly on the first bad list: 30 to 50 cards, every name a supported
card of data/card_database.json, deck cards only (unit, attachment, channel, swift), copies by rank (basic 3, elite 2,
unique 1). These are the rules scripts/bot_match/game.lua Game.check_deck_list applies (docs/reference/game_rules.md
2.6 and 18).

Run from the repository root:
    python scripts/gen_deck_lists.py           # write the file
    python scripts/gen_deck_lists.py --check   # exit 1 when the file differs from what its sources give
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

from gen_seeker_decks import read_seeker_list

ROOT = Path(__file__).resolve().parent.parent
TAGS_JSON = ROOT / "data" / "card_effect_tags.json"
COMMUNITY_JSON = ROOT / "scripts" / "agent_bridge" / "community_decks.json"
RANKED_JSON = ROOT / "scripts" / "agent_bridge" / "ranked_decks.json"
CARD_DB_JSON = ROOT / "data" / "card_database.json"
SETUP_LUA = ROOT / "lua" / "setup.lua"
OUT_LUA = ROOT / "lua" / "data" / "deck_lists.lua"

DECK_SIZE_MIN, DECK_SIZE_MAX = 30, 50
COPY_LIMIT = {"basic": 3, "elite": 2, "unique": 1}
DECK_CARD_TYPES = {"unit", "attachment", "channel", "swift"}


class DeckListError(Exception):
    """A list breaks the deck-building rules or names a card the data does not know."""


def load_card_db(path: Path = CARD_DB_JSON) -> dict[str, dict]:
    """{name: row} for the supported cards (a row marked "unsupported" is not in the engine's CARD_DB)."""
    db = json.loads(path.read_text(encoding="utf-8"))
    return {c["name"]: c for c in db.get("cards", []) if c.get("name") and not c.get("unsupported")}


def check_list(cards: dict, label: str, card_db: dict[str, dict]) -> None:
    """Raise DeckListError naming every problem of one list."""
    if not isinstance(cards, dict) or not cards:
        raise DeckListError(f"{label}: no cards")
    bad: list[str] = []
    total = 0
    for name in sorted(cards):
        n = cards[name]
        row = card_db.get(name)
        if not isinstance(n, int) or isinstance(n, bool) or n < 1:
            bad.append(f"{name}: copies must be a whole number of 1 or more, not {n!r}")
            continue
        total += n
        if row is None:
            bad.append(f"unknown card {name!r} (not a supported card of data/card_database.json)")
        elif row.get("card_type") not in DECK_CARD_TYPES:
            bad.append(f"{name} is a {row.get('card_type')} card, not a deck card")
        else:
            cap = COPY_LIMIT.get(row.get("rank"))
            if cap is None:
                bad.append(f"{name} has no rank the copy limits know ({row.get('rank')})")
            elif n > cap:
                bad.append(f"{name}: {n} copies, a {row.get('rank')} card allows {cap}")
    if total < DECK_SIZE_MIN or total > DECK_SIZE_MAX:
        bad.append(f"the list holds {total} cards; a deck holds {DECK_SIZE_MIN} to {DECK_SIZE_MAX}")
    if bad:
        raise DeckListError(f"{label}: " + "; ".join(bad))


def split_box(key: str, box: dict, card_db: dict[str, dict]) -> tuple[str, str, dict]:
    """A box list holds its Seeker and its Legacy beside the deck: (seeker, legacy, deck cards)."""
    seekers, legacies, deck = [], [], {}
    for name, n in box.items():
        kind = (card_db.get(name) or {}).get("card_type")
        if kind == "seeker":
            seekers.append(name)
        elif kind == "legacy":
            legacies.append(name)
        else:
            deck[name] = n
    if len(seekers) != 1 or len(legacies) != 1:
        raise DeckListError(f"box {key}: needs one Seeker and one Legacy, has {seekers} and {legacies}")
    return seekers[0], legacies[0], deck


def build(
    seeker_keys: list[str], tags: dict, community: dict, card_db: dict[str, dict], ranked: dict | None = None
) -> list[tuple[str, dict]]:
    """[(key, {seeker, legacy, official, community, ranked})] in SEEKER_LIST order; raises DeckListError."""
    ranked = ranked or {}
    boxes = tags.get("decks") or {}
    unknown = sorted(k for k in boxes if k not in seeker_keys)
    if unknown:
        raise DeckListError(f"card_effect_tags.json decks: no SEEKER_LIST key for {unknown}")
    unknown = sorted(k for k in community if not k.startswith("_") and k not in seeker_keys)
    if unknown:
        raise DeckListError(f"community_decks.json: no SEEKER_LIST key for {unknown}")
    unknown = sorted(k for k in ranked if not k.startswith("_") and k not in seeker_keys)
    if unknown:
        raise DeckListError(f"ranked_decks.json: no SEEKER_LIST key for {unknown}")
    out = []
    for key in seeker_keys:
        if key not in boxes:
            raise DeckListError(f"card_effect_tags.json decks: no box list for {key}")
        seeker, legacy, deck = split_box(key, boxes[key], card_db)
        check_list(deck, f"box {key}", card_db)
        lists = []
        for name, entry in (community.get(key) or {}).items():
            if not isinstance(entry, dict) or not isinstance(entry.get("source"), str) or not entry["source"]:
                raise DeckListError(f"community {key}/{name}: needs a source credit")
            check_list(entry.get("cards"), f"community {key}/{name}", card_db)
            lists.append({"name": name, "source": entry["source"], "cards": entry["cards"]})
        top = []
        for name, entry in (ranked.get(key) or {}).items():
            if not isinstance(entry, dict) or not isinstance(entry.get("source"), str) or not entry["source"]:
                raise DeckListError(f"ranked {key}/{name}: needs a source credit")
            if not isinstance(entry.get("name"), str) or not entry["name"]:
                raise DeckListError(f"ranked {key}/{name}: needs its name on the listing")
            check_list(entry.get("cards"), f"ranked {key}/{name}", card_db)
            top.append({"name": name, "title": entry["name"], "source": entry["source"], "cards": entry["cards"]})
        out.append((key, {"seeker": seeker, "legacy": legacy, "official": deck, "community": lists, "ranked": top}))
    return out


def lua_str(s: str) -> str:
    """A Lua string literal as StyLua writes it (the file is formatted with lua/): double quotes, unless the text holds
    more double quotes than single ones."""
    body = s.replace("\\", "\\\\")
    if s.count('"') > s.count("'"):
        return "'" + body.replace("'", "\\'") + "'"
    return '"' + body.replace('"', '\\"') + '"'


def render_cards(cards: dict, indent: str) -> list[str]:
    lines = [indent + "cards = {"]
    for name in sorted(cards):
        lines.append(f"{indent}    [{lua_str(name)}] = {cards[name]},")
    lines.append(indent + "},")
    return lines


def render(entries: list[tuple[str, dict]]) -> str:
    lines = [
        "-- GENERATED by scripts/gen_deck_lists.py: do not edit by hand.",
        "-- The deck lists of the Decks screen, per Seeker key (lua/setup.lua SEEKER_LIST): the box deck",
        "-- (data/card_effect_tags.json), the community lists (scripts/agent_bridge/community_decks.json, the first",
        "-- the default) and the top-ranked lists (scripts/agent_bridge/ranked_decks.json, the first the one played),",
        "-- each checked against the deck-building rules when generated.",
        "-- Regenerate: python scripts/gen_deck_lists.py (--check: exit 1 when this file is stale)",
        "",
        "DECK_LISTS = {",
    ]
    for key, e in entries:
        lines.append(f"    {key} = {{")
        lines.append(f"        seeker = {lua_str(e['seeker'])},")
        lines.append(f"        legacy = {lua_str(e['legacy'])},")
        lines.append("        official = {")
        lines.extend(render_cards(e["official"], "            "))
        lines.append("        },")
        for cat in ("community", "ranked"):
            if not e.get(cat):
                lines.append(f"        {cat} = {{}},")
                continue
            lines.append(f"        {cat} = {{")
            for lst in e[cat]:
                lines.append("            {")
                lines.append(f"                name = {lua_str(lst['name'])},")
                if "title" in lst:
                    lines.append(f"                title = {lua_str(lst['title'])},")
                lines.append(f"                source = {lua_str(lst['source'])},")
                lines.extend(render_cards(lst["cards"], "                "))
                lines.append("            },")
            lines.append("        },")
        lines.append("    },")
    lines.append("}")
    lines.append("")
    return "\n".join(lines)


def generate() -> str:
    keys = [row["key"] for row in read_seeker_list(SETUP_LUA)]
    if not keys:
        raise DeckListError(f"no SEEKER_LIST rows read from {SETUP_LUA}")
    tags = json.loads(TAGS_JSON.read_text(encoding="utf-8"))
    community = json.loads(COMMUNITY_JSON.read_text(encoding="utf-8"))
    ranked = json.loads(RANKED_JSON.read_text(encoding="utf-8"))
    return render(build(keys, tags, community, load_card_db(), ranked))


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="Build lua/data/deck_lists.lua")
    ap.add_argument("--check", action="store_true", help="compare with the file on disk; write nothing")
    args = ap.parse_args(argv)
    try:
        text = generate()
    except DeckListError as e:
        print(f"ERROR: {e}", file=sys.stderr)
        return 2
    if args.check:
        current = OUT_LUA.read_text(encoding="utf-8").replace("\r\n", "\n") if OUT_LUA.exists() else None
        if current != text:
            print(f"STALE: {OUT_LUA.relative_to(ROOT)} differs from its sources; run scripts/gen_deck_lists.py")
            return 1
        print("deck lists up to date")
        return 0
    OUT_LUA.parent.mkdir(parents=True, exist_ok=True)
    OUT_LUA.write_text(text, encoding="utf-8", newline="\n")
    print(f"wrote {OUT_LUA.relative_to(ROOT)} ({len(text)} chars)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
