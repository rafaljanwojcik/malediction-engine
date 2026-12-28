"""
gen_card_spawn_db.py
====================

Offline generator that produces lua/data/card_spawn_db.lua — a table mapping
card NAMES to the metadata needed to spawn a physical TTS card via
spawnObjectData (CardID, sprite-sheet URLs, sheet dimensions).

Scope: only cards whose CARD_DB card_type is in {attachment, channel,
swift, unit}. These are the cards a verification sweep needs to summon on
demand because they rarely (attachments) or never (spells) land in a precon
hand naturally; units are included so unit sweeps can pull a target on
demand without scrambling the natural draft.

Approach:
  1. Reuse collect_card_infos() from scripts/build_card_id_map.py to walk
     Mods/Workshop/3408533548.json. Re-walk locally to also capture BackURL
     (collect_card_infos only keeps FaceURL).
  2. Load lua/card_id_map.lua, then lua/card_id_map_overrides.lua on top of
     it (the order the build loads them: an override wins), + data/card_database.json
     to map CardID → name and filter by card_type. The Seeker decks of November
     2026 (Nar'Tak, Mad Jonru) are named ONLY in the overrides file: their bags
     ship their own sheets, which build_card_id_map.py does not map. A card still
     marked "unsupported" in card_database.json is left out (the engine does not
     know it, so a spawned copy would only be refused at the drop).
  3. When multiple CardIDs map to the same name (art variants), prefer the
     highest CardID (newer art bias).
  4. Emit lua/data/card_spawn_db.lua sorted by name.

Run from project root:
    python scripts/gen_card_spawn_db.py
Options:
    --dry-run     print stats only, do not write the Lua file
    --mod PATH    the Workshop mod JSON (default: Mods/Workshop/3408533548.json under the repository root, which
                  exists only in a checkout inside the Tabletop Simulator folder)
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

from build_card_id_map import _walk, collect_card_infos

PROJECT_ROOT = Path(__file__).resolve().parent.parent
MOD_JSON = PROJECT_ROOT / "Mods" / "Workshop" / "3408533548.json"
CARD_DB_JSON = PROJECT_ROOT / "data" / "card_database.json"
CARD_ID_MAP_LUA = PROJECT_ROOT / "lua" / "card_id_map.lua"
CARD_ID_MAP_OVERRIDES_LUA = PROJECT_ROOT / "lua" / "card_id_map_overrides.lua"
OUT_LUA = PROJECT_ROOT / "lua" / "data" / "card_spawn_db.lua"

SCOPE_TYPES = {"attachment", "channel", "swift", "unit"}


def load_card_id_map(path: Path) -> dict[int, str]:
    """Parse lua/card_id_map.lua's `[123] = "Name"` lines into {123: "Name"}.

    The capture allows `\\"` and `\\\\` escape pairs in the regex so the
    boundary detection is correct, but the only Lua escapes we have to
    invert here are those two — card names contain neither in practice.
    Doing the full `unicode_escape` decode would mangle multi-byte UTF-8
    chars like the curly apostrophe in "Sek'Takar".
    """
    txt = path.read_text(encoding="utf-8")
    out: dict[int, str] = {}
    for m in re.finditer(r'\[(\d+)\]\s*=\s*"((?:[^"\\]|\\.)*)"', txt):
        raw = m.group(2)
        out[int(m.group(1))] = raw.replace(r"\"", '"').replace(r"\\", "\\")
    return out


def load_card_types(path: Path) -> dict[str, str]:
    """Return {card_name: card_type} from data/card_database.json, supported cards only (a row marked
    "unsupported" is not in CARD_DB, docs/dev/adding_cards.md)."""
    db = json.loads(path.read_text(encoding="utf-8"))
    return {
        c["name"]: c.get("card_type", "") for c in db.get("cards", []) if c.get("name") and not c.get("unsupported")
    }


def load_id_to_name() -> dict[int, str]:
    """CardID -> name as the engine sees it: lua/card_id_map.lua, then the overrides file on top."""
    id_to_name = load_card_id_map(CARD_ID_MAP_LUA)
    if CARD_ID_MAP_OVERRIDES_LUA.exists():
        id_to_name.update(load_card_id_map(CARD_ID_MAP_OVERRIDES_LUA))
    return id_to_name


def collect_back_urls(mod_json_path: Path) -> dict[int, str]:
    """Walk mod JSON once more to collect BackURL per CardID. Same merge
    policy as collect_card_infos: first one wins unless empty.
    """
    with mod_json_path.open("r", encoding="utf-8") as f:
        data = json.load(f)
    out: dict[int, str] = {}
    for node in _walk(data):
        if node.get("Name") not in ("Card", "CardCustom"):
            continue
        cid = node.get("CardID")
        custom = node.get("CustomDeck")
        if not isinstance(cid, int) or not isinstance(custom, dict) or not custom:
            continue
        sheet_id = cid // 100
        entry = custom.get(str(sheet_id))
        if entry is None and len(custom) == 1:
            entry = next(iter(custom.values()))
        if entry is None:
            continue
        back = entry.get("BackURL") or ""
        existing = out.get(cid)
        if not existing and back:
            out[cid] = back
    return out


def build_entries(
    *,
    dry_run: bool = False,
) -> list[dict]:
    """Return a sorted list of spawn-db entry dicts for in-scope cards.

    Each entry: {name, card_id, sheet_id, face_url, back_url, num_width, num_height}.
    """
    infos = collect_card_infos(MOD_JSON)
    backs = collect_back_urls(MOD_JSON)
    id_to_name = load_id_to_name()
    name_to_type = load_card_types(CARD_DB_JSON)

    # Group candidates by name, then pick highest CardID per name.
    candidates_by_name: dict[str, list[tuple]] = {}
    for info in infos:
        name = id_to_name.get(info.card_id)
        if not name:
            continue
        card_type = name_to_type.get(name)
        if card_type not in SCOPE_TYPES:
            continue
        if not info.face_url:
            continue
        candidates_by_name.setdefault(name, []).append((info.card_id, info, backs.get(info.card_id, "")))

    entries: list[dict] = []
    for name in sorted(candidates_by_name):
        # Highest CardID wins (newer art bias)
        candidates_by_name[name].sort(key=lambda t: t[0], reverse=True)
        cid, info, back_url = candidates_by_name[name][0]
        entries.append(
            {
                "name": name,
                "card_type": name_to_type[name],
                "card_id": cid,
                "sheet_id": info.sheet_id,
                "face_url": info.face_url,
                "back_url": back_url,
                "num_width": info.num_width,
                "num_height": info.num_height,
            }
        )

    if dry_run:
        by_type: dict[str, int] = {}
        for e in entries:
            by_type[e["card_type"]] = by_type.get(e["card_type"], 0) + 1
        print(f"[spawn-db] in-scope cards: {len(entries)}")
        for t in sorted(by_type):
            print(f"  {t}: {by_type[t]}")
        # Show a sample
        for e in entries[:3]:
            print(f"    sample: {e['name']} (CardID {e['card_id']}, sheet {e['sheet_id']})")

    return entries


def _lua_quote(s: str) -> str:
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


def write_lua(entries: list[dict], out_path: Path) -> None:
    lines: list[str] = []
    lines.append("-- GENERATED by scripts/gen_card_spawn_db.py — do not edit by hand.")
    lines.append("-- Maps card names to TTS spawn metadata: deck building and the card wall (lua/deck_build.lua),")
    lines.append("-- and the debug !give helper. Ships in release builds.")
    lines.append("-- Scope: card_type ∈ {attachment, channel, swift, unit} only.")
    lines.append("-- Regenerate by running: python scripts/gen_card_spawn_db.py")
    lines.append("")
    lines.append("CARD_SPAWN_DB = CARD_SPAWN_DB or {}")
    lines.append("")
    for e in entries:
        sheet_key = str(e["sheet_id"])
        lines.append(f"CARD_SPAWN_DB[{_lua_quote(e['name'])}] = {{")
        lines.append(f"    card_id = {e['card_id']},")
        lines.append(f"    sheet_id = {e['sheet_id']},")
        lines.append(f"    sheet_key = {_lua_quote(sheet_key)},")
        lines.append(f"    face_url = {_lua_quote(e['face_url'])},")
        lines.append(f"    back_url = {_lua_quote(e['back_url'])},")
        lines.append(f"    num_width = {e['num_width']},")
        lines.append(f"    num_height = {e['num_height']},")
        lines.append("}")
    lines.append("")
    out_path.parent.mkdir(parents=True, exist_ok=True)
    # LF on every platform (Path.write_text would write CRLF on Windows).
    out_path.write_text("\n".join(lines), encoding="utf-8", newline="\n")


def main() -> int:
    ap = argparse.ArgumentParser(description="Build lua/data/card_spawn_db.lua")
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--mod", type=Path, default=None, help="the Workshop mod JSON")
    args = ap.parse_args()
    global MOD_JSON
    if args.mod is not None:
        MOD_JSON = args.mod

    if not MOD_JSON.exists():
        print(f"ERROR: mod JSON not found at {MOD_JSON}", file=sys.stderr)
        return 1
    if not CARD_DB_JSON.exists():
        print(f"ERROR: card database not found at {CARD_DB_JSON}", file=sys.stderr)
        return 1
    if not CARD_ID_MAP_LUA.exists():
        print(f"ERROR: card_id_map.lua not found at {CARD_ID_MAP_LUA}", file=sys.stderr)
        return 1

    print(f"[spawn-db] mod JSON      : {MOD_JSON}")
    print(f"[spawn-db] card DB       : {CARD_DB_JSON}")
    print(f"[spawn-db] card_id_map   : {CARD_ID_MAP_LUA}")
    print(f"[spawn-db] output        : {OUT_LUA}")

    entries = build_entries(dry_run=args.dry_run)
    print(f"[spawn-db] emitted {len(entries)} entries")

    if args.dry_run:
        print("[spawn-db] dry run — not writing file")
        return 0

    write_lua(entries, OUT_LUA)
    print(f"[spawn-db] wrote {OUT_LUA}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
