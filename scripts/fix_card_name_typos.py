"""Rename mod-side card/standee Nicknames that are misspelled relative to the
canonical CARD_DB / card_database.json name.

Background (2026-06-04)
-----------------------
The Workshop mod ships a handful of physical cards and standees whose Nickname
doesn't match the canonical card name. Found via the CARD_ID_MAP integrity guard
(spec/card_data_integrity_spec.lua) while verifying Muq'Tovor for the unit-skills
walk:

    "Muq'Tovar, Bodybreaker"  -> "Muq'Tovor, Bodybreaker"   (8 objects)
    "Twinblade Skirmisher"    -> "Twinblades Skirmisher"     (3 objects)
    "Efigy of Chaos"          -> "Effigy of Chaos"           (1 object)
    "Fasrsight Ambusher"      -> "Farsight Ambusher"          (2 objects)

Why this matters
----------------
Deploy resolves a unit two ways, both of which keyed off the misspelled name:
  * CARD object  -> CardID -> CARD_ID_MAP -> CARD_DB  (fixed in the generator
    via NICKNAME_CORRECTIONS in scripts/build_card_id_map.py).
  * STANDEE drop -> getName() matched against the staged card name in
    Bridge.standee_name_matches (covered by Bridge.STANDEE_NAME_ALIASES in
    lua/bridge.lua).
Those two fixes make the engine resolve the typo'd names. This script is the
COSMETIC half: it rewrites the Nicknames in the save + mod JSON so the table
reads the correct spelling. Engine resolution does not depend on it.

Re-apply after every Workshop mod update (the update reverts local edits) — see
docs/dev/mod_patches.md. Idempotent: only the exact typo strings (with an
optional TTS " <digits>" duplicate suffix preserved) are rewritten, so a second
run makes zero substitutions.

Run: python scripts/fix_card_name_typos.py [--target PATH ...]
Without --target it patches Saves/TS_Save_1.json and
Mods/Workshop/3408533548.json.
"""

from __future__ import annotations

import argparse
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent

TARGETS = [
    ROOT / "Saves" / "TS_Save_1.json",
    ROOT / "Mods" / "Workshop" / "3408533548.json",
]

# Misspelled Nickname -> canonical name. Keep in sync with NICKNAME_CORRECTIONS
# in scripts/build_card_id_map.py and Bridge.STANDEE_NAME_ALIASES in
# lua/bridge.lua.
CORRECTIONS = {
    "Muq'Tovar, Bodybreaker": "Muq'Tovor, Bodybreaker",
    "Twinblade Skirmisher": "Twinblades Skirmisher",
    "Efigy of Chaos": "Effigy of Chaos",
    "Fasrsight Ambusher": "Farsight Ambusher",
}

# Match a base typo optionally followed by TTS's " <digits>" duplicate suffix.
_SUFFIX = re.compile(r"^(.*?)(\s+\d+)?$")


def _corrected(nickname: str) -> str | None:
    """Return the fixed Nickname (suffix preserved) or None if not a typo."""
    m = _SUFFIX.match(nickname)
    base = m.group(1)
    suffix = m.group(2) or ""
    fixed = CORRECTIONS.get(base)
    if fixed is None:
        return None
    return fixed + suffix


def walk(node) -> int:
    subs = 0
    if isinstance(node, dict):
        nick = node.get("Nickname")
        if isinstance(nick, str):
            fixed = _corrected(nick)
            if fixed is not None and fixed != nick:
                node["Nickname"] = fixed
                subs += 1
        for v in node.values():
            if isinstance(v, dict | list):
                subs += walk(v)
    elif isinstance(node, list):
        for item in node:
            subs += walk(item)
    return subs


def patch_file(path: pathlib.Path) -> bool:
    if not path.exists():
        print(f"  SKIP (not found): {path}")
        return False
    with path.open("r", encoding="utf-8") as f:
        data = json.load(f)
    subs = walk(data)
    if subs == 0:
        print(f"  {path.name}: already clean (0 renames)")
        return True
    with path.open("w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
    print(f"  {path.name}: renamed {subs} Nickname(s)")
    return True


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument(
        "--target",
        action="append",
        type=pathlib.Path,
        help="a save or mod JSON to patch (repeatable); default: the dev save and the Workshop mod",
    )
    args = parser.parse_args(argv)
    targets = args.target or TARGETS
    print("Renaming misspelled card/standee Nicknames to canonical spellings:")
    any_hit = False
    for path in targets:
        if patch_file(path):
            any_hit = True
    if not any_hit:
        print("No target files found.")
        return 1
    print("Done. Engine resolution is independent of this cosmetic patch.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
