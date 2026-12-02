"""Route every standee's HP-bar click through a wrapper that does nothing while
the rules engine is ON.

Each standee in the mod carries its own RSS_Model Lua script with an XML UI
containing, in both its compact and its full HUD:

    <Text id='..._HealthBar_Text' ... onClick='UI_ModifyHealth' ... />

Clicking the bar calls UI_ModifyHealth, which changes the standee's internal
state.health.current without going through the engine. With the engine ON that
is a permanent drift between the engine's HP and the bar. With it OFF it is the
author's way to track HP by hand, and must keep working (S95, ruling R-6).

Target state ("v2")
-------------------
- ``onClick='UI_ModifyHealth'`` becomes ``onClick='UI_ModifyHealthGuarded'``;
- right after the ``function UI_ModifyHealth(`` definition line, with that
  line's indent and line ending, the script gains

      function UI_ModifyHealthGuarded(p,alt) if Global.getVar("engineEnabled") then return end UI_ModifyHealth(p,alt) end

``engineEnabled`` is the Global mirror of ``EngineMode.enabled``.

Starting states, each handled idempotently
------------------------------------------
- v0, the author's text: the attribute is renamed, the wrapper added.
- v1, the pre-S95 patch, which deleted the attribute: the guarded attribute is
  re-inserted in the ``_HealthBar_Text`` element at the spot it was deleted
  from (just before `` text='``), the wrapper added. A v1 file and a v0 file
  converge on identical scripts.
- v2: nothing to do, 0 changes.

Only RSS_Model scripts are touched; ``ContainedObjects`` are walked recursively.

Run: python scripts/disable_standee_hp_clicks.py [--target PATH ...]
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

RSS_MODEL_MARKER = "RSS_Class = 'Model'"
ATTR_V0 = " onClick='UI_ModifyHealth'"
ATTR_V2 = " onClick='UI_ModifyHealthGuarded'"
WRAPPER = 'function UI_ModifyHealthGuarded(p,alt) if Global.getVar("engineEnabled") then return end UI_ModifyHealth(p,alt) end'
WRAPPER_DEF = "function UI_ModifyHealthGuarded("

# A v1 HP-bar element: `_HealthBar_Text'` then attributes with no onClick, up to ` text='`.
V1_ELEMENT = re.compile(r"(_HealthBar_Text'(?:(?!onClick=)[^>\n])*?)( text=')")
HANDLER_LINE = re.compile(r"^([\t ]*)function UI_ModifyHealth\([^\r\n]*(\r\n|\n|\r)", re.MULTILINE)


def handler_variant(script: str) -> str:
    """Name the author's handler by the sign it gives a left click."""
    m = HANDLER_LINE.search(script)
    if not m:
        return "no handler"
    line = m.group(0)
    if "alt == '-1' and -1" in line:
        return "left -1"
    if "alt == '-1' and 1" in line:
        return "left +1"
    return "other handler"


def patch_script(script: str) -> tuple[str, str, int]:
    """Return (new_script, starting_state, changes)."""
    v0 = script.count(ATTR_V0)
    new = script.replace(ATTR_V0, ATTR_V2)
    new, v1 = V1_ELEMENT.subn(lambda m: m.group(1) + ATTR_V2 + m.group(2), new)
    added_fn = 0
    if WRAPPER_DEF not in new:
        m = HANDLER_LINE.search(new)
        if m:
            indent, eol = m.group(1), m.group(2)
            new = new[: m.end()] + indent + WRAPPER + eol + new[m.end() :]
            added_fn = 1
    if v0 and not v1:
        state = "v0"
    elif v1 and not v0:
        state = "v1"
    elif not v0 and not v1 and not added_fn:
        state = "v2"
    else:
        state = "mixed"
    return new, state, v0 + v1 + added_fn


class Tally:
    def __init__(self) -> None:
        self.by_state: collections.Counter = collections.Counter()
        self.changes = 0
        self.objects = 0


def patch_object(obj: dict, tally: Tally) -> None:
    script = obj.get("LuaScript")
    if not isinstance(script, str) or RSS_MODEL_MARKER not in script or "_HealthBar_Text'" not in script:
        return
    new, state, changes = patch_script(script)
    tally.by_state[(handler_variant(script), state)] += 1
    if changes:
        obj["LuaScript"] = new
        tally.changes += changes
        tally.objects += 1


def walk(node, tally: Tally) -> None:
    if isinstance(node, dict):
        patch_object(node, tally)
        for v in node.values():
            if isinstance(v, dict | list):
                walk(v, tally)
    elif isinstance(node, list):
        for item in node:
            walk(item, tally)


def patch_file(path: pathlib.Path) -> bool:
    if not path.exists():
        print(f"  SKIP (not found): {path}")
        return False
    with path.open("r", encoding="utf-8") as f:
        data = json.load(f)
    tally = Tally()
    walk(data, tally)
    print(f"  {path}:")
    for (variant, state), n in sorted(tally.by_state.items()):
        print(f"    {variant:<14} {state:<6} {n} standees")
    if tally.changes == 0:
        print("    already v2 (0 patches)")
        return True
    with path.open("w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
    print(f"    patched {tally.objects} standees, {tally.changes} changes (attributes + wrappers)")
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
    print("Guarding the HP-bar click on every RSS_Model standee with engineEnabled:")
    any_hit = False
    for path in targets:
        if patch_file(path):
            any_hit = True
    if not any_hit:
        print("No target files found.")
        return 1
    print("Done. With the engine ON the bar ignores clicks; with it OFF it works as in the author's mod.")
    print("Rebuild via `python scripts/build_lua.py --mod` if you need to")
    print("refresh the Global script alongside this patch.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
