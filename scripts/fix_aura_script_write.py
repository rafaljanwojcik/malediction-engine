"""Remove the nested script write from the standee / husk aura (TTS 2.0).

Background (2026-12-15)
-----------------------
Tabletop Simulator 2.0 (v20.0) stops a script that "tried to install or copy
code that could edit other scripts in turn". Every RSS_Model script of the mod
(standees and husks) spawns its aura ring in `showAura()` and installs a small
follower script on it with `b.setLuaScript([[ ... ]])`. A script that clones
or spawns such an object (the game setup clones the husks) is therefore
copying code that can write scripts, and TTS 2.0 stops the Global script the
moment a game mode is chosen. Measured on the author's unmodified file: the
Lua environment is gone after `setupVeteran`; with the call removed it lives.

Target state
------------
- `showAura()`'s callback no longer calls `setLuaScript`. The aura object
  carries no script. Its collider is disabled from the parent, and it is
  marked (description "RSS_Aura", GM notes = the parent's GUID).
- The parent follows for it: `AuraFollowTick()` runs from the model's own
  `onUpdate` (every third frame, as the follower did), moving the ring to
  `AuraParent` (nil = the model itself).
- `AuraFollowObject` / `AuraResetFollow` set `AuraParent` instead of writing
  the follower's `parent` variable.
- `onLoad` removes a ring this model left in a save (the follower used to
  remove itself on load; a ring without a script cannot).

Idempotent: a script that already has `AuraFollowTick` is left alone.

Run: python scripts/fix_aura_script_write.py [--target PATH ...]
Without --target it patches Saves/TS_Save_1.json and
Mods/Workshop/3408533548.json.
"""

from __future__ import annotations

import argparse
import collections
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent

TARGETS = [
    ROOT / "Saves" / "TS_Save_1.json",
    ROOT / "Mods" / "Workshop" / "3408533548.json",
]

MARK = "AuraFollowTick"

# A ring the author left in the save keeps the old follower script. Its onLoad
# switches the collider off with no nil check; from the 2.0 build of 2026-12-18
# getComponent answers nil while the model loads, and each ring reports
# "could not get field 'set' of a nil value". The ring removes itself on its
# first onUpdate (it has no parent), so only the check is added.
RING_SET = "(self.getComponent('BoxCollider') or self.getComponent('MeshCollider')).set('enabled',false)"
RING_SET_NEW = (
    "local c = self.getComponent('BoxCollider') or self.getComponent('MeshCollider') "
    "if c ~= nil then c.set('enabled',false) end"
)

# The follower install inside showAura's callback, with the setVar before it.
SET_PARENT = re.compile(r"[\t ]*b\.setVar\('parent',[\t ]*self\);?[\t ]*\r?\n")
INSTALL = re.compile(r"b\.setLuaScript\(\[\[.*?\]\]\)", re.S)
INSTALL_NEW = (
    "b.setDescription('RSS_Aura')\n"
    "\t\t\t\tb.setGMNotes(self.getGUID())\n"
    "\t\t\t\tlocal function auraNoCollider()\n"
    "\t\t\t\t\tif b == nil or b.isDestroyed() then return end\n"
    "\t\t\t\t\tlocal c = b.getComponent('BoxCollider') or b.getComponent('MeshCollider')\n"
    "\t\t\t\t\tif c ~= nil then c.set('enabled',false) end\n"
    "\t\t\t\tend\n"
    "\t\t\t\tauraNoCollider()\n"
    "\t\t\t\tWait.condition(auraNoCollider, function() return b == nil or b.isDestroyed() or not(b.loading_custom) end)"
)

FOLLOW_OBJ = re.compile(r"ChildObjs\.aura_obj\.setVar\('parent',[\t ]*params\.obj\);?")
FOLLOW_SELF = re.compile(r"ChildObjs\.aura_obj\.setVar\('parent',[\t ]*self\);?")

ON_UPDATE = re.compile(r"(function onUpdate\(\)[\t ]*\r?\n)")
SHOW_AURA_CALL = re.compile(r"^([\t ]*)showAura\(\)[\t ]*(\r?\n)", re.M)
SHOW_AURA_DEF = re.compile(r"^([\t ]*)function showAura\(\)", re.M)

HELPERS = (
    "{i}function AuraFollowTick()\n"
    "{i}\tlocal a = ChildObjs.aura_obj\n"
    "{i}\tif a == nil or a.isDestroyed() then return end\n"
    "{i}\tAuraClock = (AuraClock or 2) - 1\n"
    "{i}\tif AuraClock >= 0 then return end\n"
    "{i}\tAuraClock = 2\n"
    "{i}\tlocal p = AuraParent\n"
    "{i}\tif p == nil or p.isDestroyed() then p = self end\n"
    "{i}\tif a.getPosition():distance(p.getPosition()) > 0.01 then\n"
    "{i}\t\ta.setPosition(p.getPosition())\n"
    "{i}\t\ta.setRotation(p.getRotation())\n"
    "{i}\tend\n"
    "{i}end\n"
    "\n"
    "{i}function AuraSweepOld()\n"
    "{i}\tlocal me = self.getGUID()\n"
    "{i}\tfor _, o in ipairs(getObjects()) do\n"
    "{i}\t\tif o ~= self and o.getDescription() == 'RSS_Aura' and o.getGMNotes() == me then o.destruct() end\n"
    "{i}\tend\n"
    "{i}end\n"
    "\n"
)


def patch_script(script: str) -> tuple[str, str]:
    """Return (new_script, state): 'patched', 'ring', 'already' or 'n/a'."""
    if "setLuaScript" not in script and RING_SET in script:
        return script.replace(RING_SET, RING_SET_NEW), "ring"
    if "setLuaScript" not in script:
        return script, ("already" if MARK in script else "n/a")
    if "function showAura()" not in script:
        return script, "n/a"
    out = script
    out, n_install = INSTALL.subn(lambda _m: INSTALL_NEW, out)
    out = SET_PARENT.sub("", out)
    out = FOLLOW_OBJ.sub("AuraParent = params.obj;", out)
    out = FOLLOW_SELF.sub("AuraParent = nil;", out)
    if MARK not in script:
        # the helpers, once, before the first showAura definition
        m = SHOW_AURA_DEF.search(out)
        out = out[: m.start()] + HELPERS.replace("{i}", m.group(1)) + out[m.start() :]
        # the tick, in the model's own onUpdate (first definition)
        out, n_upd = ON_UPDATE.subn(lambda mm: mm.group(1) + "\t\tAuraFollowTick()\n", out, count=1)
        if n_upd == 0:
            raise ValueError("no onUpdate to hook")
        # the sweep, before each showAura() CALL (onLoad)
        out = SHOW_AURA_CALL.sub(lambda mm: mm.group(1) + "AuraSweepOld()" + mm.group(2) + mm.group(0), out)
    if n_install == 0 or "setLuaScript" in out:
        raise ValueError("setLuaScript survived the patch")
    return out, "patched"


def walk(obj: dict, tally: collections.Counter) -> None:
    script = obj.get("LuaScript")
    if isinstance(script, str) and script:
        new, state = patch_script(script)
        tally[state] += 1
        if state in ("patched", "ring"):
            obj["LuaScript"] = new
    for child in obj.get("ContainedObjects") or []:
        walk(child, tally)
    for child in (obj.get("States") or {}).values():
        walk(child, tally)


def patch_file(path: pathlib.Path) -> bool:
    if not path.exists():
        print(f"  SKIP (not found): {path}")
        return False
    with path.open("r", encoding="utf-8") as f:
        data = json.load(f)
    tally: collections.Counter = collections.Counter()
    for obj in data.get("ObjectStates", []):
        walk(obj, tally)
    print(f"  {path}:")
    print(f"    patched {tally['patched']}, already patched {tally['already']}, other scripts {tally['n/a']}")
    print(f"    leftover rings given a nil check {tally['ring']}")
    if tally["patched"] == 0 and tally["ring"] == 0:
        return True
    with path.open("w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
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
    print("Removing the nested setLuaScript from every standee / husk aura (TTS 2.0 script guard):")
    any_hit = False
    for path in targets:
        if patch_file(path):
            any_hit = True
    if not any_hit:
        print("No target files found.")
        return 1
    print("Done. The aura ring carries no script; its model moves it.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
