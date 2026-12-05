"""Remove the stray zero-scale model (GUID 655050) that breaks clicking on macOS.

Background (2026-12-05)
-----------------------
On a Mac, left-click picked up nothing in the official mod or in ours: no card,
husk, terrain piece or die. Windows was fine. The cause is one top-level object
in the author's mod file:

    GUID 655050, Custom_Model, no LuaScript, unlocked,
    scale (0, 1, 0), mesh components/arcs/round0.obj,
    collider utility/null_COL.obj, at (-47.18, 0.96, 8.20)

It is an RSS-library aura ring left behind on the table. The live auras carry a
script that switches their collider off and follows their model; this one has
no script, so nothing switches it off and nothing ever destroys it. Being
unlocked, the physics engine simulates it, and with zero width it cannot: on
the Mac its position turns into NaN. A NaN body in the physics scene makes every
ray cast miss, including the one under the mouse, so nothing can be picked up.

Measured in a live game on macOS (docs/dev/mod_patches.md has the numbers):
deleting it made Physics.cast hit husks, cards and dice again; a copy spawned
with the same data went NaN and broke them again; a locked copy did not. The
GUID appears nowhere else in the mod or in this repo.

What this does
--------------
Removes the top-level ObjectStates entry with GUID 655050, but only while it
still matches the description above (Name "Custom_Model", no LuaScript,
scaleX == 0 and scaleZ == 0). An entry with that GUID that no longer matches is
left alone with a warning. Idempotent: a second run reports "already removed".

Re-apply after every Workshop mod update (the update restores it); see
docs/dev/mod_patches.md.

Run: python scripts/fix_stray_zero_scale_object.py [--target PATH ...]
Without --target it patches Saves/TS_Save_1.json and
Mods/Workshop/3408533548.json.
"""

from __future__ import annotations

import argparse
import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent

TARGETS = [
    ROOT / "Saves" / "TS_Save_1.json",
    ROOT / "Mods" / "Workshop" / "3408533548.json",
]

STRAY_GUID = "655050"


def _is_zero(value) -> bool:
    return isinstance(value, int | float) and not isinstance(value, bool) and value == 0


def matches_stray(obj: dict) -> bool:
    """True when obj is still the scriptless zero-width model we found."""
    transform = obj.get("Transform")
    if not isinstance(transform, dict):
        return False
    script = obj.get("LuaScript")
    return (
        obj.get("Name") == "Custom_Model"
        and (script is None or (isinstance(script, str) and not script.strip()))
        and _is_zero(transform.get("scaleX"))
        and _is_zero(transform.get("scaleZ"))
    )


def remove_stray(data: dict) -> tuple[int, int]:
    """Drop matching top-level entries. Returns (removed, left because they no longer match)."""
    objects = data.get("ObjectStates")
    if not isinstance(objects, list):
        return 0, 0
    kept = []
    removed = mismatched = 0
    for obj in objects:
        if isinstance(obj, dict) and obj.get("GUID") == STRAY_GUID:
            if matches_stray(obj):
                removed += 1
                continue
            mismatched += 1
        kept.append(obj)
    if removed:
        data["ObjectStates"] = kept
    return removed, mismatched


def patch_file(path: pathlib.Path) -> bool:
    if not path.exists():
        print(f"  SKIP (not found): {path}")
        return False
    with path.open("r", encoding="utf-8") as f:
        data = json.load(f)
    removed, mismatched = remove_stray(data)
    if mismatched:
        print(
            f"  WARNING {path.name}: {mismatched} object(s) with GUID {STRAY_GUID} no longer match "
            "(Custom_Model, no script, scaleX = scaleZ = 0); left in place, check it by hand"
        )
    if removed == 0:
        if not mismatched:
            print(f"  {path.name}: already removed (0 changes)")
        return True
    with path.open("w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
    print(f"  {path.name}: removed {removed} stray object(s) {STRAY_GUID}")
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
    print(f"Removing the stray zero-scale object {STRAY_GUID}:")
    any_hit = False
    for path in targets:
        if patch_file(path):
            any_hit = True
    if not any_hit:
        print("No target files found.")
        return 1
    print("Done. Load the patched file from the TTS menu so the game re-reads it from disk.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
