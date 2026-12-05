"""Hide the table-model parts under the battlefield mat that draw over it on macOS.

Background (2026-12-05)
-----------------------
The author's table is built from Unity asset bundles parked at y = -42 under the
battlefield mat and the black Board. On a Mac (Metal) some of their parts draw
over what is in front of them:

    The Kraken Table (0b2ed0), part "Legs":
        dark bands across the whole mat that flicker as the camera moves
    Board Cabinet, centre pair (3dcbdd and its mirrored half b1ab11):
        "Cabinet_Board_Mat": a light strip with a hard edge along the mat's edge
        "Metal" and "Cabinet_Board_In": dark bars and a thin line across the
        mat's corners, the Mastery tracker and terrain pieces, seen zoomed in

Measured live by switching single renderers off and comparing screenshots
(docs/dev/mod_patches.md has the numbers). Turning the parts' shadows off did
not help, so they are not shadows: the meshes themselves show through. Hiding
these parts clears the mat; the visible wooden frame of the table stays. The
cabinets in the side positions are left alone.

What this does
--------------
Adds one line to each of those objects' onLoad, right after the
`function onLoad()` line (the author's indent and line ending), that waits for
the bundle to load (up to 60 s) and switches the named parts' MeshRenderers off.
The author's own lines are kept byte for byte. The line is unconditional: it is
a rendering fix, not a rule change, and Lua cannot tell a Mac from Windows, so
Windows loses these parts as well (all of them sit under the mat and the Board).

Each object is matched by GUID, Name and Nickname. One that no longer matches,
or whose script has no `function onLoad()` line, is left alone with a warning.
Idempotent: a script that already has the line is skipped.

Re-apply after every Workshop mod update; see docs/dev/mod_patches.md.

Run: python scripts/fix_table_render_artifacts.py [--target PATH ...]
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

MARKER = "-- fix_table_render_artifacts"

CENTRE_CABINET_PARTS = ("Cabinet_Board_Mat", "Cabinet_Board_In", "Metal")

# GUID -> (Name, Nickname, the child parts to hide)
PARTS = {
    "0b2ed0": ("Custom_Assetbundle", "The Kraken Table", ("Legs",)),
    "3dcbdd": ("Custom_Assetbundle", "Board Cabinet", CENTRE_CABINET_PARTS),
    "b1ab11": ("Custom_Assetbundle", "Board Cabinet", CENTRE_CABINET_PARTS),
}

_ONLOAD = re.compile(r"^[ \t]*function onLoad\(\)[ \t]*(\r?\n)", re.MULTILINE)
_INDENT = re.compile(r"[ \t]*")


def hide_line(parts: tuple[str, ...]) -> str:
    """The Lua line that switches the parts' MeshRenderers off once the bundle has loaded."""
    names = ", ".join(f'["{p}"] = true' for p in parts)
    find = 'for _, r in ipairs(self.getComponentsInChildren("MeshRenderer") or {}) do if hide[r.game_object.name] then '
    return (
        f"local hide = {{{names}}} "
        f'Wait.condition(function() {find}r.set("enabled", false) end end end, '
        f"function() {find}return true end end return false end, 60) {MARKER}"
    )


def patch_script(script: str, parts: tuple[str, ...]) -> str | None:
    """The script with the hide line added, or None when it has no onLoad line."""
    m = _ONLOAD.search(script)
    if m is None:
        return None
    eol = m.group(1)
    rest = script[m.end() :]
    indent = _INDENT.match(rest).group(0) or "    "
    return script[: m.end()] + indent + hide_line(parts) + eol + rest


def patch_data(data: dict) -> tuple[int, int, list[str]]:
    """Returns (patched, already patched, warnings) over the top-level objects."""
    patched = already = 0
    warnings = []
    for obj in data.get("ObjectStates") or []:
        if not isinstance(obj, dict) or obj.get("GUID") not in PARTS:
            continue
        guid = obj["GUID"]
        name, nickname, parts = PARTS[guid]
        if obj.get("Name") != name or obj.get("Nickname") != nickname:
            warnings.append(f"{guid} is no longer {name} {nickname!r}; left in place")
            continue
        script = obj.get("LuaScript") or ""
        if MARKER in script:
            already += 1
            continue
        new = patch_script(script, parts)
        if new is None:
            warnings.append(f"{guid} {nickname!r} has no 'function onLoad()' line; left in place")
            continue
        obj["LuaScript"] = new
        patched += 1
    return patched, already, warnings


def patch_file(path: pathlib.Path) -> bool:
    if not path.exists():
        print(f"  SKIP (not found): {path}")
        return False
    with path.open("r", encoding="utf-8") as f:
        data = json.load(f)
    patched, already, warnings = patch_data(data)
    for warning in warnings:
        print(f"  WARNING {path.name}: {warning}")
    if patched == 0:
        print(f"  {path.name}: 0 changes ({already} already patched)")
        return True
    with path.open("w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
    print(f"  {path.name}: patched {patched} object script(s) ({already} already patched)")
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
    print("Hiding the table parts that show through the mat (Kraken Table legs, centre Board Cabinet):")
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
