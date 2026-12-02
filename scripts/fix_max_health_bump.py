"""Make the `state.health.current` bump inside standee `ModifyMaxHealth`
bodies conditional on the rules engine being OFF.

Background (phase 2H-34, 2026-05-11; made conditional in S95, ruling R-6)
------------------------------------------------------------------------
The Workshop mod (v14.2.2) ships three shapes of `ModifyMaxHealth` across its
516 standee RSS_Model scripts:

- "one-line" (78 standees): bumps `state.health.max` only. Nothing to patch.
- "accumulator, LF" (298) and "accumulator, CRLF" (140): track a
  `maxHealthMod` counter and ALSO bump `state.health.current` by
  params.amount, once in each branch.

The engine's `EffectRegistry._sync_max_health` pairs `ModifyMaxHealth(+N)` with
`ModifyHealth(+N)` (rule: "Max Health +N raises both current and max"), so on
the accumulator shapes current is bumped twice: Everlasting Heart (+5 max)
lands a unit at 22/17 instead of 17/17. With the engine OFF the author's
behaviour is the right one.

Target state ("v2")
-------------------
Each bump line is wrapped, keeping the author's statement and indent verbatim:

    if not Global.getVar("engineEnabled") then state.health.current =math.max(0,  state.health.current + params.amount); end

`engineEnabled` is the Global mirror of `EngineMode.enabled`. Unset (nil) or
false means the author's behaviour.

Starting states, each handled idempotently
------------------------------------------
- v0, the author's text: the bump lines are wrapped in place.
- v1, the pre-S95 patch, which deleted both bump lines: a guarded bump is
  re-inserted right before each `maxHealthMod = maxHealthMod + params.amount`
  line that lacks one, indented as the author's (the accumulator's indent plus
  two tabs) and ending with the previous line's line ending, so a v1 file and a
  v0 file converge on identical scripts.
- v2: nothing to do, 0 changes.

Only the `ModifyMaxHealth` body is touched (from its definition to the next
`function ` in the script), so the identical bump inside `ModifyHealth` is never
matched. `ContainedObjects` are walked recursively.

Run: python scripts/fix_max_health_bump.py [--target PATH ...]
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

GUARD_OPEN = 'if not Global.getVar("engineEnabled") then '
GUARD_CLOSE = " end"
# The author's statement, byte for byte, re-inserted for v1 bodies.
AUTHOR_BUMP = "state.health.current =math.max(0,  state.health.current + params.amount);"

BUMP = (
    r"state\.health\.current[\t ]*=[\t ]*math\.max\(0,[\t ]*state\.health\.current" r"[\t ]*\+[\t ]*params\.amount\);?"
)
# A bare (v0) bump line: indent, statement, optional trailing blanks.
BARE_LINE = re.compile(r"^([\t ]*)(" + BUMP + r")([\t ]*)$")
GUARDED_LINE = re.compile(r"^[\t ]*" + re.escape(GUARD_OPEN) + BUMP)
ACCUMULATOR_LINE = re.compile(r"^([\t ]*)maxHealthMod[\t ]*=[\t ]*maxHealthMod[\t ]*\+[\t ]*params\.amount")


def split_eol(line: str) -> tuple[str, str]:
    for eol in ("\r\n", "\n", "\r"):
        if line.endswith(eol):
            return line[: -len(eol)], eol
    return line, ""


def variant_of(body: str) -> str:
    if "maxHealthMod" not in body:
        return "one-line"
    return "accumulator, CRLF" if "\r\n" in body and "\n" not in body.replace("\r\n", "") else "accumulator, LF"


def patch_body(body: str) -> tuple[str, int, int, int]:
    """Return (new_body, wrapped_v0, inserted_v1, already_v2)."""
    out: list[str] = []
    wrapped = inserted = already = 0
    prev_is_bump = False
    prev_eol = "\n"
    for line in body.splitlines(keepends=True):
        text, eol = split_eol(line)
        if GUARDED_LINE.match(text):
            already += 1
            out.append(line)
            prev_is_bump = True
        elif m := BARE_LINE.match(text):
            out.append(m.group(1) + GUARD_OPEN + m.group(2) + GUARD_CLOSE + m.group(3) + eol)
            wrapped += 1
            prev_is_bump = True
        elif m := ACCUMULATOR_LINE.match(text):
            if not prev_is_bump:
                out.append(m.group(1) + "\t\t" + GUARD_OPEN + AUTHOR_BUMP + GUARD_CLOSE + prev_eol)
                inserted += 1
            out.append(line)
            prev_is_bump = False
        else:
            out.append(line)
            prev_is_bump = False
        prev_eol = eol or prev_eol
    return "".join(out), wrapped, inserted, already


class Tally:
    def __init__(self) -> None:
        # (variant, starting state) -> standee count
        self.by_state: collections.Counter = collections.Counter()
        self.lines: collections.Counter = collections.Counter()

    def objects_changed(self) -> int:
        return sum(n for (_, state), n in self.by_state.items() if state not in ("v2", "n/a"))


def patch_object(obj: dict, tally: Tally) -> None:
    script = obj.get("LuaScript")
    if not isinstance(script, str):
        return
    start = script.find("function ModifyMaxHealth(")
    if start < 0:
        return
    stop = script.find("function ", start + 1)
    stop = len(script) if stop < 0 else stop
    body = script[start:stop]
    variant = variant_of(body)
    new_body, wrapped, inserted, already = patch_body(body)
    if variant == "one-line":
        state = "n/a"
    elif wrapped and not inserted and not already:
        state = "v0"
    elif inserted and not wrapped and not already:
        state = "v1"
    elif not wrapped and not inserted:
        state = "v2"
    else:
        state = "mixed"
    tally.by_state[(variant, state)] += 1
    tally.lines["wrapped (v0)"] += wrapped
    tally.lines["re-inserted (v1)"] += inserted
    tally.lines["already guarded (v2)"] += already
    if wrapped or inserted:
        obj["LuaScript"] = script[:start] + new_body + script[stop:]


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
        print(f"    {variant:<18} {state:<6} {n} standees")
    for kind, n in tally.lines.items():
        print(f"    lines {kind}: {n}")
    changed = tally.lines["wrapped (v0)"] + tally.lines["re-inserted (v1)"]
    if changed == 0:
        print("    already v2 (0 patches)")
        return True
    with path.open("w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
    print(f"    patched {tally.objects_changed()} standees, {changed} lines")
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
    print("Making the ModifyMaxHealth current-HP bump conditional on engineEnabled:")
    any_hit = False
    for path in targets:
        if patch_file(path):
            any_hit = True
    if not any_hit:
        print("No target files found.")
        return 1
    print("Done. With the engine ON the engine alone moves current HP; with it OFF the author's bump runs.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
