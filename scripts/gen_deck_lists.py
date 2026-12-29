"""Generate lua/data/deck_lists.lua: the deck lists the Decks screen offers for each Seeker.

For every Seeker key of lua/setup.lua's SEEKER_LIST:

- ``official``: the box deck, from data/card_effect_tags.json "decks" (its 30 deck cards; the box's Seeker and Legacy
  are split out into ``seeker`` / ``legacy``);
- ``community``: the community lists of scripts/agent_bridge/community_decks.json, in the file's order (the first is
  the default), each with its name and its source credit;
- ``ranked``: the top-ranked lists of scripts/agent_bridge/ranked_decks.json (the malediction.gg Play Network deck
  listing, read 2026-12-28: win rate weighted by the number of games), in the file's order, each with its name (the
  file's key), its title (the list's own name on the listing) and its source credit. (S407: no longer a Decks-screen
  option; kept for the Deck Workshop's counter pick, lua/workshop_counter.lua and workshop.py.)
- ``malelab`` (S407, owner's decision 2026-12-29): the Male Lab pick, one list per Seeker, as
  scripts/agent_bridge/malelab_decks.json names it ({"source": "mstats" | "ranked", "list": key}): the list read from
  community_decks.json (mstats) or ranked_decks.json (ranked), with its name, its title (a ranked list's name on the
  listing, else the key), ``from`` (the file it came from) and the list's own source credit. Every Seeker must have
  one. The connector reads the same file for the deck its Strategist (Male Lab) style notes (core.malelab_entry).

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
import re
import sys
from pathlib import Path

from gen_seeker_decks import read_seeker_list

ROOT = Path(__file__).resolve().parent.parent
TAGS_JSON = ROOT / "data" / "card_effect_tags.json"
COMMUNITY_JSON = ROOT / "scripts" / "agent_bridge" / "community_decks.json"
RANKED_JSON = ROOT / "scripts" / "agent_bridge" / "ranked_decks.json"
MALELAB_JSON = ROOT / "scripts" / "agent_bridge" / "malelab_decks.json"
MALELAB_SOURCES = ("mstats", "ranked")
# S407 (owner, 2026-12-29: "if we credit authors in Male Lab pick, credit others too"): the community advice the Male
# Lab style reads (scripts/agent_bridge/COMMUNITY_PLAN.json: `sources` per Seeker and per general item) credits its
# public creators. THE ONE PLACE a source file's name becomes a creator's public name (never show a file name to a
# player); a file this table does not know fails the generator (its credit is never dropped).
PLAN_JSON = ROOT / "scripts" / "agent_bridge" / "COMMUNITY_PLAN.json"
MSTATS = "Malediction Stats"
SOTM = "Seekers of the Malediction"
# (round 5: each creator is also a badge key of the Decks screen, lua/decks_ui.lua D.BADGES "advice")
CREATORS = {"mstats": MSTATS, "sotm": SOTM}
SOURCE_CREATORS = {
    "article_8_lessons.txt": "mstats",
    "article_fastest_deck_karmamok.txt": "mstats",
    "article_jonru_guide.txt": "mstats",
    "article_meta_report_sept_2026.txt": "mstats",
    "article_nartak_guide.txt": "mstats",
    "article_polinore_upgrades.txt": "mstats",
    "article_thundersteps_guide.txt": "mstats",
    "video_jonru.md": "mstats",
    "video_nartak_deep_dive.md": "mstats",
    "video_polinore_ingor.md": "mstats",
    "video_positioning_mistakes.md": "mstats",
    "video_september_meta.md": "mstats",
    # the Seekers of the Malediction channel's videos
    "video_ponza_griza.md": "sotm",
    "video_tempo_morrida.md": "sotm",
    "video_whos_the_beatdown.md": "sotm",
}
# the creators' order in a credit line and the badge row
CREATOR_ORDER = ("mstats", "sotm")
# a Malediction Stats list's source naming its player: "... meta report Oct-Nov 2026 (Veloma, 4-1)"
_AUTHOR_RX = re.compile(r"\(([^,()]+), \d+-\d+\)")
# a ranked list's source: 'malediction.gg ranked decks: "MUIE" by Samuel Amparo, 73.3% over 15 games (...)'
_RANKED_BY_RX = re.compile(r'" by (.+?), [\d.]+% over')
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


def community_credit(source: str) -> str:
    """S407: a Malediction Stats list's credit as a player reads it: its player's list where the source names one
    ("Veloma's list, published by Malediction Stats"), a list we built from their guide, else their list."""
    m = _AUTHOR_RX.search(source or "")
    if m:
        return f"{m.group(1).strip()}'s list, published by {MSTATS}"
    if (source or "").startswith("Built from"):
        return f"a list built from the {MSTATS} guide"
    return f"the {MSTATS} list"


def ranked_credit(key: str, title: str, source: str) -> str:
    """S407: a top-ranked list's credit: its title and author as ranked_decks.json records them; DeckListError when
    the source names no author (a credit is never dropped)."""
    m = _RANKED_BY_RX.search(source or "")
    if not m:
        raise DeckListError(f"ranked {key}: its source names no author to credit ({source!r})")
    who = m.group(1).strip()
    if who == "anonymous ranked list":
        return f'an anonymous top-ranked malediction.gg list "{title}"'
    return f'the top-ranked malediction.gg list "{title}" by {who}'


def advice_keys(key: str, plan: dict) -> list[str]:
    """S407: the creator keys (CREATORS) of the community advice a Seeker's Male Lab style reads (COMMUNITY_PLAN.json:
    the general items' sources and the Seeker's own), in CREATOR_ORDER; DeckListError for a source SOURCE_CREATORS
    lacks (a credit is never dropped)."""
    files = set()
    for it in ((plan.get("general") or {}).get("items")) or []:
        files |= set((it or {}).get("sources") or [])
    files |= set((plan.get(key) or {}).get("sources") or [])
    unknown = sorted(f for f in files if f not in SOURCE_CREATORS)
    if unknown:
        raise DeckListError(
            f"COMMUNITY_PLAN.json: no public creator for the source file(s) {unknown} (SOURCE_CREATORS)"
        )
    who = {SOURCE_CREATORS[f] for f in files}
    bad = sorted(w for w in who if w not in CREATORS)
    if bad:
        raise DeckListError(f"SOURCE_CREATORS names creator keys CREATORS lacks: {bad}")
    return [c for c in CREATOR_ORDER if c in who] + sorted(who - set(CREATOR_ORDER))


def advice_creators(key: str, plan: dict) -> str:
    """S407: those creators' public names, "A and B"."""
    names = [CREATORS[k] for k in advice_keys(key, plan)]
    return " and ".join(names) if len(names) <= 2 else ", ".join(names[:-1]) + " and " + names[-1]


def malelab_list(key: str, pick, community: dict, ranked: dict) -> dict:
    """S407: a Seeker's Male Lab list from its malelab_decks.json row (`pick`): {name, title, from, source, cards};
    raises DeckListError when the row is not sound or names a list its file does not hold."""
    if not isinstance(pick, dict) or pick.get("source") not in MALELAB_SOURCES:
        raise DeckListError(f"malelab {key}: needs a source, one of {', '.join(MALELAB_SOURCES)}")
    name = pick.get("list")
    if not isinstance(name, str) or not name:
        raise DeckListError(f"malelab {key}: needs a list name")
    src = pick["source"]
    entry = ((community if src == "mstats" else ranked).get(key) or {}).get(name)
    if not isinstance(entry, dict):
        fname = "community_decks.json" if src == "mstats" else "ranked_decks.json"
        raise DeckListError(f"malelab {key}: {fname} has no list {name!r} for {key}")
    title = entry.get("name") if src == "ranked" else name
    title = title if isinstance(title, str) and title else name
    source = entry.get("source") or ""
    credit = ranked_credit(key, title, source) if src == "ranked" else community_credit(source)
    return {"name": name, "title": title, "from": src, "credit": credit, "source": source, "cards": entry.get("cards")}


def build(
    seeker_keys: list[str],
    tags: dict,
    community: dict,
    card_db: dict[str, dict],
    ranked: dict | None = None,
    malelab: dict | None = None,
    plan: dict | None = None,
) -> list[tuple[str, dict]]:
    """[(key, {seeker, legacy, official, community, ranked, malelab, malelab_advice})] in SEEKER_LIST order; raises
    DeckListError. `malelab` None: no Male Lab lists (an older caller); else every Seeker must have its pick. `plan`
    (COMMUNITY_PLAN.json; None: no advice credit) gives `malelab_advice`, the advice's public creators."""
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
    if malelab is not None:
        unknown = sorted(k for k in malelab if not k.startswith("_") and k not in seeker_keys)
        if unknown:
            raise DeckListError(f"malelab_decks.json: no SEEKER_LIST key for {unknown}")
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
            lists.append(
                {
                    "name": name,
                    "credit": community_credit(entry["source"]),
                    "source": entry["source"],
                    "cards": entry["cards"],
                }
            )
        top = []
        for name, entry in (ranked.get(key) or {}).items():
            if not isinstance(entry, dict) or not isinstance(entry.get("source"), str) or not entry["source"]:
                raise DeckListError(f"ranked {key}/{name}: needs a source credit")
            if not isinstance(entry.get("name"), str) or not entry["name"]:
                raise DeckListError(f"ranked {key}/{name}: needs its name on the listing")
            check_list(entry.get("cards"), f"ranked {key}/{name}", card_db)
            top.append({"name": name, "title": entry["name"], "source": entry["source"], "cards": entry["cards"]})
        pick = []
        if malelab is not None:
            if key not in malelab:
                raise DeckListError(f"malelab_decks.json: no Male Lab pick for {key}")
            m = malelab_list(key, malelab[key], community, ranked)
            if not m["source"]:
                raise DeckListError(f"malelab {key}: its list {m['name']!r} needs a source credit")
            check_list(m["cards"], f"malelab {key}/{m['name']}", card_db)
            pick.append(m)
        out.append(
            (
                key,
                {
                    "seeker": seeker,
                    "legacy": legacy,
                    "official": deck,
                    "community": lists,
                    "ranked": top,
                    "malelab": pick,
                    **(
                        {"malelab_advice": advice_creators(key, plan), "malelab_advice_keys": advice_keys(key, plan)}
                        if plan is not None
                        else {}
                    ),
                },
            )
        )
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
        "-- the default), the top-ranked lists (scripts/agent_bridge/ranked_decks.json: the Deck Workshop's counter",
        "-- pick) and the Male Lab pick (scripts/agent_bridge/malelab_decks.json), each checked against the",
        "-- deck-building rules when generated.",
        "-- Regenerate: python scripts/gen_deck_lists.py (--check: exit 1 when this file is stale)",
        "",
        "DECK_LISTS = {",
    ]
    for key, e in entries:
        lines.append(f"    {key} = {{")
        lines.append(f"        seeker = {lua_str(e['seeker'])},")
        lines.append(f"        legacy = {lua_str(e['legacy'])},")
        if e.get("malelab_advice"):
            lines.append(f"        malelab_advice = {lua_str(e['malelab_advice'])},")
        if e.get("malelab_advice_keys"):
            keys = ", ".join(lua_str(k) for k in e["malelab_advice_keys"])
            lines.append(f"        malelab_advice_keys = {{ {keys} }},")
        lines.append("        official = {")
        lines.extend(render_cards(e["official"], "            "))
        lines.append("        },")
        for cat in ("community", "ranked", "malelab"):
            if not e.get(cat):
                lines.append(f"        {cat} = {{}},")
                continue
            lines.append(f"        {cat} = {{")
            for lst in e[cat]:
                lines.append("            {")
                lines.append(f"                name = {lua_str(lst['name'])},")
                if "title" in lst:
                    lines.append(f"                title = {lua_str(lst['title'])},")
                if "from" in lst:
                    lines.append(f"                from = {lua_str(lst['from'])},")
                if "credit" in lst:
                    lines.append(f"                credit = {lua_str(lst['credit'])},")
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
    malelab = json.loads(MALELAB_JSON.read_text(encoding="utf-8"))
    plan = json.loads(PLAN_JSON.read_text(encoding="utf-8"))
    return render(build(keys, tags, community, load_card_db(), ranked, malelab, plan))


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
