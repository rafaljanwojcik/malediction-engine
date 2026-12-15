#!/usr/bin/env python3
"""Build the release save: the pristine official mod + our mod-side patches + the release engine.

S95 (docs/progress/phase_3g.md R-8). The dev save (Saves/TS_Save_1.json) and the
Workshop mod file stay DEV builds -- the bridge and the in-TTS tests need the
harness. This writes a SEPARATE save a player (and the mod's author) can load:

1. copy the pristine author mod to the output and name it "Malediction + Rules
   Engine" -- the author's LuaScriptState (the menu state) is kept, and
   EngineMode decodes it as "engine off", so the table opens as the official mod;
2. run the mod-side patchers against the copy, each with --target, in the
   docs/dev/mod_patches.md order. sync_save_xmlui.py is not needed: the copy
   already has the author's XmlUI and the engine installs its own at runtime;
3. Hands=true on the Red / Blue hand zones and
4. the release Global script (build_lua.py --release: no dev modules, the
   author Global verbatim inside) -- both via build_lua.inject_into_save, with
   LuaScriptState NOT cleared;
5-6. the tags and the player count;
7. the loading overlay goes into the save's own XmlUI, declared active (TTS
   shows a save's XmlUI from the first frame; the engine's own document lands
   seconds later and replaces the block);
8. the game's mod-patch check (lua/mod_integrity.lua) runs on the result and a
   missing patch fails the build -- a release build does not run it in the game.

Idempotent: every run starts from the pristine file, so two runs write the same
bytes. Writes nothing but the output save (a failed run deletes its partial
output). Reads Mods/.

The result is what is uploaded as Workshop item 3850136294 (docs/dev/workshop_release.md).

Run: python scripts/make_release.py [--out PATH] [--pristine PATH]
"""

from __future__ import annotations

import argparse
import json
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile

SCRIPTS = pathlib.Path(__file__).resolve().parent
ROOT = SCRIPTS.parent
sys.path.insert(0, str(SCRIPTS))

import build_lua  # noqa: E402

PRISTINE = ROOT / "Mods" / "Workshop" / "3408533548.json.pristine.20261203"
DEFAULT_OUT = ROOT / "Saves" / "Malediction_Rules_Engine.json"
SAVE_NAME = "Malediction + Rules Engine"
# Workshop tags of the official mod that do not fit a fanmade add-on (owner, 2026-12-03).
DROP_TAGS = ("Original Games",)
# The Workshop page shows the save's player count. The official file says 2-4; with the engine a single player
# can play a whole game against a bot, so the release says 1-4 (owner, 2026-12-04).
PLAYER_COUNTS = [1, 4]
# docs/dev/mod_patches.md / CLAUDE.md "Mod-side patches" order. fix_pack_card_ids
# runs BEFORE build_card_id_map in the dev runbook; the release only ships the
# renumbered ids, the map itself is already in lua/card_id_map.lua.
PATCHERS = (
    "fix_max_health_bump.py",
    "disable_standee_hp_clicks.py",
    "fix_card_name_typos.py",
    "fix_pack_card_ids.py",
    "fix_stray_zero_scale_object.py",
    "fix_table_render_artifacts.py",
    "fix_aura_script_write.py",
)


def _same(a: pathlib.Path, b: pathlib.Path) -> bool:
    return os.path.normcase(os.path.abspath(a)) == os.path.normcase(os.path.abspath(b))


def _norm(text: str) -> str:
    return text.replace("\r\n", "\n")


def stale_extract_warning(author_lua: str, extract: pathlib.Path) -> str | None:
    """The warning to print when the tracked extract differs from the pristine
    file's own Global (line endings normalised), else None. S95 review F14."""
    try:
        tracked = extract.read_text(encoding="utf-8")
    except OSError:
        return f"WARNING: {extract} is missing; the release uses the pristine file's Global"
    if _norm(tracked) != _norm(author_lua):
        return (
            f"WARNING: {extract} is stale: it differs from the pristine mod's Global script. "
            "The release uses the pristine file's; re-extract it into mod_extracts/."
        )
    return None


def _lua_string(text: str) -> str:
    """A Lua string literal for `text` (control characters as decimal escapes)."""
    out = []
    for ch in text:
        code = ord(ch)
        if ch in ('"', "\\"):
            out.append("\\" + ch)
        elif code < 32 or code == 127:
            out.append(f"\\{code:03d}")
        else:
            out.append(ch)
    return '"' + "".join(out) + '"'


def _lua_node(node: dict) -> str:
    """The fields ModIntegrity reads from a getData() node, as a Lua table."""
    parts = []
    if isinstance(node.get("Nickname"), str):
        parts.append("Nickname=" + _lua_string(node["Nickname"]))
    if isinstance(node.get("LuaScript"), str) and node["LuaScript"]:
        parts.append("LuaScript=" + _lua_string(node["LuaScript"]))
    decks = node.get("CustomDeck")
    if isinstance(decks, dict):
        sheets = [
            f"[{_lua_string(str(k))}]={{FaceURL={_lua_string(str(v.get('FaceURL') or ''))}}}"
            for k, v in decks.items()
            if isinstance(v, dict)
        ]
        parts.append("CustomDeck={" + ",".join(sheets) + "}")
    kids = node.get("ContainedObjects")
    if isinstance(kids, list) and kids:
        parts.append("ContainedObjects={" + ",".join(_lua_node(k) for k in kids if isinstance(k, dict)) + "}")
    return "{" + ",".join(parts) + "}"


_CHECK_DRIVER = """
getAllObjects = function()
    local out = {}
    for i, data in ipairs(OBJS) do
        out[i] = {
            getData = function() return data end,
            getName = function() return data.Nickname or "" end,
            getDescription = function() return "" end,
        }
    end
    return out
end
local r = ModIntegrity._scan_standees()
for _, key in ipairs({ "max_health", "hp_click", "pack_ids" }) do
    if r[key] then
        io.write(key, "\\t", tostring(r[key .. "_sample"] or "?"), "\\n")
    end
end
io.write("SCANNED\\t", #OBJS, "\\n")
"""


def missing_patches(data: dict) -> list[str]:
    """Run the game's own mod-patch check (lua/mod_integrity.lua) on a save. One line per missing patch.

    A release build does not run that check in the game: it reads every object's data (4.1 s measured on the
    release save, freezing the opening menu), so it runs here, once, on the save about to ship. Needs `lua` on
    PATH, else lupa. Each top-level object is built in its own function, so no chunk outgrows Lua's limits.
    """
    objects = [o for o in data.get("ObjectStates") or [] if isinstance(o, dict)]
    lines = ["OBJS = {}"]
    lines += [f"OBJS[#OBJS + 1] = (function() return {_lua_node(o)} end)()" for o in objects]
    check = (ROOT / "lua" / "mod_integrity.lua").read_text(encoding="utf-8")
    exe = shutil.which("lua") or shutil.which("lua5.4") or shutil.which("lua5.1") or shutil.which("luajit")
    output = None
    with tempfile.TemporaryDirectory() as tmp:
        source = pathlib.Path(tmp) / "patch_check.lua"
        source.write_text("\n".join(lines) + "\n" + check + "\n" + _CHECK_DRIVER, encoding="utf-8", newline="\n")
        if exe:
            res = subprocess.run([exe, str(source)], capture_output=True, text=True, encoding="utf-8")
            if res.returncode != 0:
                raise RuntimeError(f"the mod-patch check failed to run: {res.stderr.strip()[:500]}")
            output = res.stdout
        else:
            try:
                import lupa
            except ImportError:
                raise RuntimeError("the mod-patch check needs `lua` on PATH or the lupa package") from None
            rt = lupa.LuaRuntime(unpack_returned_tuples=True)
            written = []
            rt.globals().io.write = lambda *a: written.append("".join(str(x) for x in a))
            rt.execute(source.read_text(encoding="utf-8"))
            output = "".join(written)
    rows = [row for row in output.splitlines() if row]
    if not rows or rows[-1] != f"SCANNED\t{len(objects)}":
        raise RuntimeError(f"the mod-patch check did not finish: {output[-300:]!r}")
    return [f"{row.split(chr(9))[0]} (first seen on {row.split(chr(9))[1]!r})" for row in rows[:-1]]


def build(pristine: pathlib.Path, out: pathlib.Path) -> int:
    for forbidden in (pristine, pathlib.Path(build_lua.DEFAULT_SAVE), pathlib.Path(build_lua.DEFAULT_MOD)):
        if _same(out, forbidden):
            print(f"ERROR: refusing to write the release over {forbidden}", file=sys.stderr)
            return 1
    if not pristine.is_file():
        print(f"ERROR: pristine mod not found: {pristine}", file=sys.stderr)
        return 1
    with pristine.open(encoding="utf-8") as f:
        pristine_data = json.load(f)
    author_state = pristine_data.get("LuaScriptState", "")
    # S95 review F14: the author Global comes from the pristine file itself,
    # never from the tracked extract, so a new --pristine can't ship an old Global.
    author_lua = pristine_data.get("LuaScript")
    if not isinstance(author_lua, str) or not author_lua.strip():
        print(f"ERROR: the pristine mod has no LuaScript: {pristine}", file=sys.stderr)
        return 1
    warning = stale_extract_warning(author_lua, pathlib.Path(build_lua.DEFAULT_AUTHOR_GLOBAL))
    if warning:
        print(warning)

    shutil.copyfile(pristine, out)
    try:
        print(f"1. copied {pristine.name} -> {out}")
        print("2. mod-side patches:")
        for name in PATCHERS:
            res = subprocess.run(
                [sys.executable, str(SCRIPTS / name), "--target", str(out)],
                capture_output=True,
                text=True,
                encoding="utf-8",
            )
            for line in (res.stdout + res.stderr).splitlines():
                print(f"   [{name}] {line}")
            if res.returncode != 0:
                print(f"ERROR: {name} exited {res.returncode}", file=sys.stderr)
                raise RuntimeError(name)

        with tempfile.TemporaryDirectory() as tmp:
            author_path = pathlib.Path(tmp) / "author_global.lua"
            author_path.write_text(author_lua, encoding="utf-8", newline="")
            filenames, script = build_lua.build_script(author_global_path=str(author_path), release=True)
        hands = build_lua.inject_into_save(str(out), str(out), script, clear_state=False, save_name=SAVE_NAME)
        print(f"3. Hands=true on {hands} player hand zone(s)")
        print(f"4. release Global script: {len(filenames)} module(s) + author Global, {len(script)} chars")

        with out.open(encoding="utf-8") as f:
            data = json.load(f)
        tags = data.get("Tags")
        changed = False
        if isinstance(tags, list) and any(t in DROP_TAGS for t in tags):
            data["Tags"] = [t for t in tags if t not in DROP_TAGS]
            changed = True
            print(f"5. dropped tag(s) {', '.join(DROP_TAGS)}; kept {len(data['Tags'])}")
        if data.get("PlayerCounts") != PLAYER_COUNTS:
            print(f"6. player count {data.get('PlayerCounts')} -> {PLAYER_COUNTS}")
            data["PlayerCounts"] = list(PLAYER_COUNTS)
            changed = True
        if build_lua.add_loading_overlay(data):
            changed = True
            print("7. the loading overlay is in the save's own XmlUI (up from the first frame)")
        if build_lua.add_faction_assets(data):
            changed = True
            print("7b. the seeker menu's portraits and badges are in the save's CustomUIAssets")
        if changed:
            with out.open("w", encoding="utf-8") as f:
                json.dump(data, f, indent=2, ensure_ascii=False)
        missing = missing_patches(data)
        for line in missing:
            print(f"ERROR: mod patch missing: {line}", file=sys.stderr)
        if missing:
            raise RuntimeError("mod patches")
        print(f"8. mod-patch check (lua/mod_integrity.lua, {len(data.get('ObjectStates') or [])} objects): clean")
        if data.get("LuaScriptState", "") != author_state:
            print("ERROR: the author's LuaScriptState did not survive", file=sys.stderr)
            raise RuntimeError("LuaScriptState")
        if data.get("LuaScript") != script:
            print("ERROR: the LuaScript in the output is not the release build", file=sys.stderr)
            raise RuntimeError("LuaScript")
    except BaseException:
        out.unlink(missing_ok=True)
        raise

    print(
        f"Release save: {out}\n"
        f"  SaveName {data.get('SaveName')!r}, LuaScript {len(script)} chars, "
        f"LuaScriptState {len(author_state)} chars (the author's, kept)"
    )
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--out", type=pathlib.Path, default=DEFAULT_OUT, help=f"output save (default: {DEFAULT_OUT})")
    parser.add_argument("--pristine", type=pathlib.Path, default=PRISTINE, help="the unmodified author mod JSON")
    args = parser.parse_args(argv)
    try:
        return build(args.pristine, args.out)
    except RuntimeError:
        return 1


if __name__ == "__main__":
    sys.exit(main())
