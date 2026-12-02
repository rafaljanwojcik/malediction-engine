"""Copy the Workshop mod's top-level XmlUI into the save.

`build_lua.py` injects only ``LuaScript`` — it never touches ``XmlUI``. The
engine appends its own panels at runtime (``main.lua``: ``UI.setXml(base_xml ..
UI_Engine.get_xml() .. ...)``), so the *base* XML that ships in the file
determines the main menu, tooltip window, deck-spawner panel and play-again
dialog.

Before the 2026-08-02 Workshop update the save and the mod carried byte-
identical XmlUI. The update changed the mod's copy (renamed "Standard Game" to
"Clash (Standard Duel)" and added a "Dominion (Free-For-All)" button wired to
``setupDominion``) and left the save on the old version — so a bridge push of
the save would exercise a different UI than the one the player actually loads.

This script restores that invariant by copying the mod's XmlUI into the save.
It's idempotent: a second run reports "already in sync".

Run: python scripts/sync_save_xmlui.py
"""

from __future__ import annotations

import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent

MOD = ROOT / "Mods" / "Workshop" / "3408533548.json"
SAVE = ROOT / "Saves" / "TS_Save_1.json"


def load(path: pathlib.Path) -> dict:
    with path.open(encoding="utf-8") as f:
        return json.load(f)


def main() -> int:
    if not MOD.is_file():
        print(f"ERROR: mod file not found: {MOD}", file=sys.stderr)
        return 1
    if not SAVE.is_file():
        print(f"ERROR: save file not found: {SAVE}", file=sys.stderr)
        return 1

    mod = load(MOD)
    mod_xml = mod.get("XmlUI") or ""
    if not mod_xml:
        print(f"ERROR: {MOD.name} has an empty XmlUI — refusing to blank the save.", file=sys.stderr)
        return 1

    save = load(SAVE)
    save_xml = save.get("XmlUI") or ""

    print("Syncing save XmlUI from the Workshop mod:")
    if save_xml == mod_xml:
        print(f"  {SAVE.name}: already in sync ({len(mod_xml)} chars)")
        return 0

    save["XmlUI"] = mod_xml
    with SAVE.open("w", encoding="utf-8", newline="\r\n") as f:
        json.dump(save, f, indent=2, ensure_ascii=False)

    print(f"  {SAVE.name}: {len(save_xml)} -> {len(mod_xml)} chars")
    print("Done. Rebuild via `python scripts/build_lua.py --mod` to refresh the Global script.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
