#!/usr/bin/env python3
"""Concatenate Lua modules into a single script and inject into a TTS save JSON."""

import argparse
import hashlib
import json
import os
import re
import sys
import xml.etree.ElementTree as ET

PROJECT_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LUA_DIR = os.path.join(PROJECT_ROOT, "lua")
DEFAULT_BUILD_ORDER = os.path.join(LUA_DIR, "_build_order.txt")
DEFAULT_SAVE = os.path.join(PROJECT_ROOT, "Saves", "TS_Save_1.json")
DEFAULT_MOD = os.path.join(PROJECT_ROOT, "Mods", "Workshop", "3408533548.json")
# S95 (docs/progress/phase_3g.md R-1): the official mod's own Global script,
# shipped VERBATIM beside the engine. Never edited by this repo; a Workshop
# update is a file copy into mod_extracts/.
DEFAULT_AUTHOR_GLOBAL = os.path.join(PROJECT_ROOT, "mod_extracts", "global_script.lua")
# A checkout outside the Tabletop Simulator data folder has no save to inject into. It builds
# into this folder instead: global.lua (the script) and global.xml (the mod's UI, a file copy),
# which `tts_test_bridge.py push --script build/global.lua` sends to the running game.
DEFAULT_BUILD_DIR = os.path.join(PROJECT_ROOT, "build")
DEFAULT_UI = os.path.join(PROJECT_ROOT, "mod_extracts", "xml_ui.xml")
# The module the author block follows: it defines EngineMode.author_env(), and
# nothing else of the engine is lexically in scope there yet, so no engine
# top-level local can shadow a global the author reads or writes.
ENGINE_MODE_FILE = "engine_mode.lua"
AUTHOR_MARKER = "-- ===== author Global (mod_extracts/global_script.lua, verbatim) ====="
# `local _ENV` inside a do-block is the form measured live in TTS's MoonSharp
# (2026-11-08); `load` with an env is not available there.
AUTHOR_BLOCK_HEAD = "do local _ENV = EngineMode.author_env()\n"
AUTHOR_BLOCK_TAIL = "\nend"
INSTALL_MARKER = "-- ===== EngineMode.install ====="
INSTALL_CALL = "EngineMode.install()"
# S95 review F7: the author's names are bound in _G right after its block,
# before any engine module loads, so an engine load-time error cannot take the
# official mod's XmlUI handlers down with it. install() (last) does the rest.
EXPORT_MARKER = "-- ===== EngineMode.export_author ====="
EXPORT_CALL = "EngineMode.export_author()"
TOP_LEVEL_RETURN_RE = re.compile(r"^return\b", re.M)
# S95 (docs/progress/phase_3g.md R-8): developer tooling the release build
# leaves out. The list lives HERE, not as markers in _build_order.txt: a dozen
# specs read that file line by line and four of them (s35_prestage3, s59, s63,
# s92) do not skip comment lines, so any marker there is read as a module path.
# mod_integrity.lua stays in: it guards a release against a Workshop update.
# data/card_spawn_db.lua ships since the Decks screen (S350): lua/deck_build.lua builds a deck and paints the card
# wall from its card faces.
DEV_MODULES = (
    "debug_spawn.lua",  # the `!give` helper
    "debug_overlay.lua",  # the `!show` / `!hide` / `!give` chat commands, Show Regions
    "test_harness.lua",  # TestRunner: runTests / listTests / Run Tests
)
# The release flag goes FIRST, so every module (main.lua reads it) sees it.
RELEASE_MARKER = "-- ===== release build (build_lua.py --release) ====="
RELEASE_FLAG = "MALEDICTION_RELEASE = true"


def read_build_order(path):
    """Read _build_order.txt and return list of filenames."""
    with open(path, encoding="utf-8") as f:
        lines = f.readlines()
    filenames = []
    for line in lines:
        stripped = line.strip()
        if stripped and not stripped.startswith("#"):
            filenames.append(stripped)
    return filenames


def release_build_order(filenames):
    """The build order minus DEV_MODULES. A dev module that is no longer in the
    build order is an error, so a rename can never silently ship it."""
    missing = [m for m in DEV_MODULES if m not in filenames]
    if missing:
        print(f"ERROR: dev module(s) not in the build order: {', '.join(missing)}", file=sys.stderr)
        sys.exit(1)
    return [f for f in filenames if f not in DEV_MODULES]


def read_author_global(path):
    """Read the author's Global script and refuse text that could escape the wrapper.

    A top-level `return` would end the WHOLE build chunk from inside the
    do-block, so the rest of the engine and EngineMode.install() would never
    run. The author text is never edited; a file that trips this is reported.
    """
    if not os.path.isfile(path):
        print(f"ERROR: author Global not found: {path}", file=sys.stderr)
        sys.exit(1)
    with open(path, encoding="utf-8") as f:
        text = f.read()
    match = TOP_LEVEL_RETURN_RE.search(text)
    if match:
        line = text[: match.start()].count("\n") + 1
        print(f"ERROR: {path}:{line}: a top-level `return` would end the build chunk early", file=sys.stderr)
        sys.exit(1)
    return text


def author_block(author_text):
    """The author's text, unchanged, inside its environment wrapper."""
    return f"{AUTHOR_MARKER}\n{AUTHOR_BLOCK_HEAD}{author_text}{AUTHOR_BLOCK_TAIL}"


SNAPSHOT_FILE = "agent_snapshot.lua"


def mirror_files(filenames):
    """S178 mirror: the modules the agent bridge's mirror runs -- the build order minus DEV_MODULES, so a dev build
    and a release build of the same code carry the same stamp (review B M2)."""
    return [f for f in filenames if f not in DEV_MODULES]


# S178 round 3: the bridge-side files the mirror runs besides the mirrored modules (its host and the TTS mock it
# boots on), relative to the repository root: the stamp covers them too, so a bridge whose host differs is another code
MIRROR_EXTRA = ("scripts/agent_bridge/mirror_host.lua", "spec/tts_mock.lua")

# The mirror protocol: what a mod's engine modules expect of the bridge-side files the mirror runs them on
# (MIRROR_EXTRA) and of the snapshot format. The bridge takes the engine modules from the player's installed mod
# (scripts/agent_bridge/mirror.py) and its host and mock from its own copy of the repository, so it mirrors a mod
# built by another commit only when both name the same protocol. Bump it when a change to mirror_host.lua,
# spec/tts_mock.lua or the snapshot means a mod built before the change can no longer be mirrored by the new host,
# or the reverse. scripts/agent_bridge/tests/test_mod_source.py pins mirror_host.lua's hash to it.
MIRROR_PROTOCOL = 1


def mirror_sources(lua_dir, filenames):
    """S178 round 3: the mirror's sources, read ONCE: [(name, bytes)] -- "lua/<module>" for each mirrored module in
    order, then MIRROR_EXTRA. The bridge boots from these very bytes (mirror.py), and the stamp is taken over them."""
    root = os.path.dirname(os.path.abspath(lua_dir))
    out = []
    for name in mirror_files(filenames):
        with open(os.path.join(lua_dir, name), "rb") as f:
            out.append(("lua/" + name, f.read()))
    for rel in MIRROR_EXTRA:
        with open(os.path.join(root, *rel.split("/")), "rb") as f:
            out.append((rel, f.read()))
    return out


def stamp_of(sources):
    """sha256 (first 16 hex) over [(name, bytes)], in order, line ends normalised."""
    h = hashlib.sha256()
    for name, data in sources:
        h.update(name.encode())
        h.update(b"\0")
        h.update(data.replace(b"\r\n", b"\n"))
        h.update(b"\0")
    return h.hexdigest()[:16]


# split_built_script: a section marker as concatenate_lua writes it (at the start, or after the blank line that joins
# two sections), a module's name, and the lines written after agent_snapshot.lua
SECTION_MARKER_RE = re.compile(r"(?:\A|\n\n)-- ===== (.+?) =====\n")
MODULE_NAME_RE = re.compile(r"^[A-Za-z0-9_][A-Za-z0-9_./-]*\.lua$")
STAMP_TAIL_RE = re.compile(r'\n\nAgentSnapshot\.CODE = "([0-9a-f]*)"\n(?:AgentSnapshot\.MIRROR_PROTOCOL = (\d+)\n)?\Z')


def split_built_script(script):
    """The inverse of concatenate_lua, for the agent bridge's mirror: a built Global script (a mod's LuaScript, dev
    or release) -> (module names in build order, {name: text}, its AgentSnapshot.CODE stamp or None, its
    MIRROR_PROTOCOL or None). A module's text is its file's text with LF line ends (stamp_of normalises line ends the
    same way). The sections that are not modules (the release flag, the author's Global, the install calls) are left
    out. A module named twice is an error (ValueError)."""
    text = script.replace("\r\n", "\n")
    marks = list(SECTION_MARKER_RE.finditer(text))
    order, modules, code, protocol = [], {}, None, None
    for i, m in enumerate(marks):
        name = m.group(1)
        if not MODULE_NAME_RE.match(name):
            continue
        end = marks[i + 1].start() if i + 1 < len(marks) else len(text)
        body = text[m.end() : end]
        if name == SNAPSHOT_FILE:
            tail = STAMP_TAIL_RE.search(body)
            if tail:
                body = body[: tail.start()]
                code = tail.group(1) or None
                protocol = int(tail.group(2)) if tail.group(2) else None
        if name in modules:
            raise ValueError(f"module {name} appears twice in the script")
        order.append(name)
        modules[name] = body
    return order, modules, code, protocol


def code_stamp(lua_dir, filenames):
    """S178 mirror: the stamp of the mirror's sources (mirror_sources: the mirrored modules, mirror_files, then the
    mirror's host and mock) -- the same function scripts/agent_bridge/mirror.py code_stamp() calls on the bridge's
    own copy."""
    return stamp_of(mirror_sources(lua_dir, filenames))


def concatenate_lua(lua_dir, filenames, author_text=None, release=False):
    """Read and concatenate Lua files with section markers.

    With `author_text`, the wrapped author Global goes right after
    engine_mode.lua, then `EngineMode.export_author()`, and
    `EngineMode.install()` is appended last. With
    `release`, the release flag section comes first (the caller has already
    dropped DEV_MODULES from `filenames`).
    """
    if author_text is not None and ENGINE_MODE_FILE not in filenames:
        print(f"ERROR: {ENGINE_MODE_FILE} is not in the build order", file=sys.stderr)
        sys.exit(1)
    sections = []
    if release:
        sections.append(f"{RELEASE_MARKER}\n{RELEASE_FLAG}\n")
    stamp = code_stamp(lua_dir, filenames)
    for filename in filenames:
        filepath = os.path.join(lua_dir, filename)
        if not os.path.isfile(filepath):
            print(f"ERROR: File not found: {filepath}", file=sys.stderr)
            sys.exit(1)
        with open(filepath, encoding="utf-8") as f:
            content = f.read()
        marker = f"-- ===== {filename} ====="
        sections.append(f"{marker}\n{content}")
        if filename == SNAPSHOT_FILE:
            # S178 mirror: the engine code's stamp, and the mirror protocol this build speaks (MIRROR_PROTOCOL);
            # split_built_script reads both back
            sections.append(f'AgentSnapshot.CODE = "{stamp}"\nAgentSnapshot.MIRROR_PROTOCOL = {MIRROR_PROTOCOL}\n')
        if author_text is not None and filename == ENGINE_MODE_FILE:
            sections.append(author_block(author_text))
            sections.append(f"{EXPORT_MARKER}\n{EXPORT_CALL}\n")
    if author_text is not None:
        sections.append(f"{INSTALL_MARKER}\n{INSTALL_CALL}\n")
    combined = "\n\n".join(sections)
    # Normalize to CRLF (matching TTS save format)
    combined = combined.replace("\r\n", "\n").replace("\n", "\r\n")
    return combined


XML_COMMENT_RE = re.compile(r"<!--(.*?)-->", re.S)
LONG_STRING_RE = re.compile(r"\[\[(.*?)\]\]", re.S)
XML_MARKERS = ("<Panel", "<HorizontalLayout", "<VerticalLayout", "<TableLayout")


def validate_xml_fragments(lua_dir, filenames):
    """Reject XML that TTS's UI.setXml would silently discard.

    UI.setXml on a malformed document is a no-op that returns normally: no
    error, no warning, no partial apply. The engine UI simply never installs,
    and every Lua-side gate stays green because nothing Lua touches parses XML.
    S25 shipped exactly that -- a '--' inside an XML comment in ENGINE_XML --
    and it survived busted 3746/0, luacheck 0/0 and 111/111 in-TTS scenarios.

    Static analysis only: it sees long-bracket XML literals, not fragments the
    engine assembles by concatenation at runtime. The comment rule below is
    checked everywhere, since that is the defect that actually shipped.
    """
    errors = []
    for filename in filenames:
        path = os.path.join(lua_dir, filename)
        with open(path, encoding="utf-8") as f:
            text = f.read()

        for match in XML_COMMENT_RE.finditer(text):
            if "--" in match.group(1):
                line = text[: match.start()].count("\n") + 1
                errors.append(
                    f"{filename}:{line}: '--' inside an XML comment. This is illegal XML, "
                    f"and TTS drops the ENTIRE UI.setXml document without reporting anything."
                )

        for match in LONG_STRING_RE.finditer(text):
            literal = match.group(1)
            if not any(marker in literal for marker in XML_MARKERS):
                continue
            # Refuse DOCTYPE/ENTITY outright rather than pull in defusedxml:
            # TTS's XmlUI accepts neither, so their only effect here would be
            # to point the stdlib parser at entity expansion. Two lines close
            # both XXE and billion-laughs without a new dependency.
            if "<!DOCTYPE" in literal or "<!ENTITY" in literal:
                line = text[: match.start()].count("\n") + 1
                errors.append(f"{filename}:{line}: DOCTYPE/ENTITY is not permitted in a TTS XmlUI fragment")
                continue
            try:
                ET.fromstring("<root>" + literal + "</root>")
            except ET.ParseError as exc:
                base = text[: match.start()].count("\n") + 1
                errors.append(f"{filename}:{base + exc.position[0] - 1}: XML is not well-formed: {exc}")

    if errors:
        print("ERROR: malformed XML would silently disable the engine UI:", file=sys.stderr)
        for err in errors:
            print(f"  {err}", file=sys.stderr)
        sys.exit(1)


PLAYER_HAND_FOG_COLORS = {"Red", "Blue"}


def patch_player_hand_zones(data):
    """Force Hands=true on Red/Blue HandTrigger zones.

    The mod ships these zones with Hands=false, which prevents the hand bar at
    the bottom of the owner's screen from rendering card faces. Cards in the
    zone still count as "in hand" for the TTS API, but the UI treats them as
    hidden cards. Flipping Hands=true on the zones tied to Red and Blue
    restores the expected "owner sees faces, opponents see backs" behavior.

    Returns the number of zones patched.
    """
    patched = 0
    for obj in data.get("ObjectStates", []):
        if (
            obj.get("Name") == "HandTrigger"
            and obj.get("FogColor") in PLAYER_HAND_FOG_COLORS
            and obj.get("Hands") is not True
        ):
            obj["Hands"] = True
            patched += 1
    return patched


# The loading overlay in the save's own XmlUI (2026-12-07). The engine installs its panels with UI.setXml during
# onLoad, and TTS applies that document seconds later: an overlay that only lives in that document appears when the
# wait is over. TTS shows a save's stored XmlUI from the first frame and keeps that stored text in every later save
# of the table, so the release save carries the overlay itself, declared active, between the same two sentinels
# lua/main.lua strips before it appends the engine's block. The XML is Loading.get_xml's (lua/loading.lua), run
# with the `lua` on PATH, else lupa: one definition.
ENGINE_XML_START = '<Panel id="engineXmlBlockStart" active="false" />'
ENGINE_XML_END = '<Panel id="engineXmlBlockEnd" active="false" />'
_OVERLAY_LUA = "io.write(Loading.get_xml(true))"


def loading_overlay_xml(lua_dir=None):
    """Loading.get_xml(true): the overlay declared active, with the "engine" title and hint."""
    import shutil
    import subprocess

    path = os.path.join(lua_dir or LUA_DIR, "loading.lua")
    exe = shutil.which("lua") or shutil.which("lua5.4") or shutil.which("lua5.1") or shutil.which("luajit")
    if exe:
        res = subprocess.run(
            [exe, "-e", f"dofile([[{path}]]) {_OVERLAY_LUA}"], capture_output=True, text=True, encoding="utf-8"
        )
        if res.returncode == 0 and res.stdout.startswith("<Panel"):
            return res.stdout
    try:
        import lupa
    except ImportError:
        raise RuntimeError("the loading overlay needs `lua` on PATH or the lupa package") from None
    rt = lupa.LuaRuntime(unpack_returned_tuples=True)
    with open(path, encoding="utf-8") as fh:
        rt.execute(fh.read())
    return str(rt.eval("Loading.get_xml(true)"))


def add_loading_overlay(data, overlay_xml=None):
    """Append the overlay block to a save's XmlUI. False when the save already has one (nothing is changed)."""
    xml = data.get("XmlUI") or ""
    if 'id="engineXmlBlockStart"' in xml:
        return False
    data["XmlUI"] = xml + ENGINE_XML_START + (overlay_xml or loading_overlay_xml()) + ENGINE_XML_END
    return True


def faction_assets(setup_lua=None):
    """The seeker menu's art as (name, url) pairs, read from lua/setup.lua (PORTRAIT_ART and BADGE_ART): the
    same names and order as Setup.faction_assets()."""
    path = setup_lua or os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "lua", "setup.lua")
    with open(path, encoding="utf-8") as fh:
        text = fh.read()
    base = re.search(r'local STEAM_UGC = "([^"]+)"', text)
    out = []
    for table, prefix in (("PORTRAIT_ART", "engineSeekerPortrait_"), ("BADGE_ART", "engineSeekerBadge_")):
        block = re.search(r"local " + table + r" = \{(.*?)\n\}", text, re.S)
        rows = re.findall(r'(\w+) = "([^"]+)"', block.group(1)) if block else []
        if not base or not rows:
            raise RuntimeError(f"no {table} rows found in {path}")
        out += [(prefix + key, base.group(1) + tail) for key, tail in sorted(rows)]
    custom = re.search(r'local CUSTOM_DECK_ART = "([^"]+)"', text)
    if not custom:
        raise RuntimeError(f"no CUSTOM_DECK_ART found in {path}")
    out.append(("engineSeekerTile_custom", base.group(1) + custom.group(1)))
    block = re.search(r"local MENU_ART = \{(.*?)\n\}", text, re.S)
    rows = re.findall(r'(\w+) = "([^"]+)"', block.group(1)) if block else []
    if not rows:
        raise RuntimeError(f"no MENU_ART rows found in {path}")
    out += [("engineMenu_" + key, base.group(1) + tail) for key, tail in sorted(rows)]
    panel = re.search(r'local PANEL_ART = "([^"]+)"', text)
    if not panel:
        raise RuntimeError(f"no PANEL_ART found in {path}")
    out.append(("engineSeekerPanelArt", base.group(1) + panel.group(1)))
    # the Workshop's waiting shine (Setup.SHINE_URL: a full address, or a tail under the same base; empty = none)
    shine = re.search(r'^Setup\.SHINE_URL = "([^"]*)"', text, re.M)
    if shine and shine.group(1):
        tail = shine.group(1)
        out.append(("engineShine", tail if "://" in tail else base.group(1) + tail))
    # the Decks loading card's matchup pictures: one per Seeker per side (VS_ART), keys sorted like the portraits
    block = re.search(r"local VS_ART = \{(.*?)\n\}", text, re.S)
    for key, body in sorted(re.findall(r"(\w+) = \{(.*?)\}", block.group(1), re.S)) if block else []:
        sides = dict(re.findall(r'(red|blue) = "([^"]+)"', body))
        out += [
            (f"engineSeekerVs_{key}_{side}", base.group(1) + sides[side]) for side in ("red", "blue") if side in sides
        ]
    return out


def add_faction_assets(data, assets=None):
    """Declare the seeker menu's art in a save's CustomUIAssets, keeping every asset already there. False when
    nothing changed."""
    have = data.get("CustomUIAssets")
    if not isinstance(have, list):
        have = []
    changed = False
    for name, url in assets or faction_assets():
        row = next((a for a in have if a.get("Name") == name), None)
        if row is None:
            have.append({"Type": 0, "Name": name, "URL": url})
            changed = True
        elif row.get("URL") != url:
            row["URL"] = url
            changed = True
    if changed:
        data["CustomUIAssets"] = have
    return changed


def inject_into_save(save_path, output_path, lua_script, clear_state, save_name=None):
    """Replace LuaScript in a TTS save JSON file (and SaveName, when given and present)."""
    with open(save_path, encoding="utf-8") as f:
        data = json.load(f)

    data["LuaScript"] = lua_script
    if clear_state:
        data["LuaScriptState"] = ""
    if save_name is not None and "SaveName" in data:
        data["SaveName"] = save_name

    hand_zones_patched = patch_player_hand_zones(data)

    with open(output_path, "w", encoding="utf-8", newline="\r\n") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)

    return hand_zones_patched


def build_script(build_order_path=DEFAULT_BUILD_ORDER, author_global_path=DEFAULT_AUTHOR_GLOBAL, release=False):
    """Build the whole Global script. Returns (module filenames, script)."""
    filenames = read_build_order(build_order_path)
    if not filenames:
        print("ERROR: No files listed in build order", file=sys.stderr)
        sys.exit(1)
    if release:
        filenames = release_build_order(filenames)
    validate_xml_fragments(LUA_DIR, filenames)
    author_text = read_author_global(author_global_path)
    return filenames, concatenate_lua(LUA_DIR, filenames, author_text, release=release)


def _is_dev_target(path):
    real = os.path.normcase(os.path.abspath(path))
    return real in (os.path.normcase(os.path.abspath(DEFAULT_SAVE)), os.path.normcase(os.path.abspath(DEFAULT_MOD)))


def write_build_dir(build_dir, lua_script, ui_path=DEFAULT_UI):
    """Write global.lua and global.xml into build_dir; returns the two paths."""
    os.makedirs(build_dir, exist_ok=True)
    lua_path = os.path.join(build_dir, "global.lua")
    xml_path = os.path.join(build_dir, "global.xml")
    # Raw bytes: the script is already CRLF-normalised.
    with open(lua_path, "w", encoding="utf-8", newline="") as f:
        f.write(lua_script)
    with open(ui_path, encoding="utf-8", newline="") as f:
        ui = f.read()
    with open(xml_path, "w", encoding="utf-8", newline="") as f:
        f.write(ui)
    return lua_path, xml_path


def main():
    parser = argparse.ArgumentParser(description="Build Lua engine into TTS save/mod")
    parser.add_argument("--save", default=None, help=f"Input TTS save JSON path (default: {DEFAULT_SAVE})")
    parser.add_argument(
        "--build-dir",
        default=None,
        nargs="?",
        const=DEFAULT_BUILD_DIR,
        help="Write global.lua and global.xml to this folder and stop (default folder: build/). This is "
        "also what a plain run does when the default save does not exist",
    )
    parser.add_argument("--output", default=None, help="Output path (default: same as --save)")
    parser.add_argument(
        "--mod",
        default=None,
        nargs="?",
        const=DEFAULT_MOD,
        help="Also inject into mod file (default: Malediction Workshop mod)",
    )
    parser.add_argument("--build-order", default=DEFAULT_BUILD_ORDER, help="Build order file path")
    parser.add_argument(
        "--author-global",
        default=DEFAULT_AUTHOR_GLOBAL,
        help="The official mod's Global script, shipped verbatim beside the engine",
    )
    parser.add_argument(
        "--out",
        default=None,
        help="Write the built Lua script to this path and stop (no save or mod is touched)",
    )
    parser.add_argument(
        "--release",
        action="store_true",
        help="Release build: leave out DEV_MODULES and set MALEDICTION_RELEASE. Writes to --out, or "
        "into --save/--output, never the dev save or the mod; LuaScriptState is always kept",
    )
    parser.add_argument(
        "--clear-state",
        action="store_true",
        default=True,
        help="Clear LuaScriptState (default)",
    )
    parser.add_argument(
        "--no-clear-state",
        action="store_false",
        dest="clear_state",
        help="Preserve existing LuaScriptState",
    )
    args = parser.parse_args()
    # No save named and none at the default place: a checkout outside the game's data folder.
    if (
        args.build_dir is None
        and args.save is None
        and not (args.out or args.output or args.mod or args.release)
        and not os.path.isfile(DEFAULT_SAVE)
    ):
        args.build_dir = DEFAULT_BUILD_DIR
    args.save = args.save or DEFAULT_SAVE
    output = args.output or args.save

    if args.release and args.mod:
        print("ERROR: --release never touches the Workshop mod (it stays a dev build)", file=sys.stderr)
        sys.exit(1)

    filenames, lua_script = build_script(args.build_order, args.author_global, release=args.release)
    line_count = lua_script.count("\n") + 1
    flavour = "release" if args.release else "dev"

    if args.build_dir:
        lua_path, xml_path = write_build_dir(args.build_dir, lua_script)
        print(
            f"Built {flavour}: {len(filenames)} file(s) + author Global, {line_count} lines, "
            f"{len(lua_script)} chars -> {lua_path} (UI: {xml_path})"
        )
        return

    if args.out:
        # Raw bytes: the script is already CRLF-normalised.
        with open(args.out, "w", encoding="utf-8", newline="") as f:
            f.write(lua_script)
        print(
            f"Built {flavour}: {len(filenames)} file(s) + author Global, {line_count} lines, "
            f"{len(lua_script)} chars -> {args.out}"
        )
        return

    if args.release:
        if _is_dev_target(args.save) or _is_dev_target(output):
            print(
                "ERROR: --release refuses the dev save and the mod; pass --out, or --save PATH",
                file=sys.stderr,
            )
            sys.exit(1)
        patched = inject_into_save(args.save, output, lua_script, clear_state=False)
        print(f"Built release: {len(filenames)} file(s), {len(lua_script)} chars -> {output} (LuaScriptState kept)")
        if patched:
            print(f"  Patched Hands=true on {patched} player hand zones")
        return

    patched = inject_into_save(args.save, output, lua_script, args.clear_state)
    print(f"Built {len(filenames)} file(s), {line_count} lines -> {output}")
    if patched:
        print(f"  Patched Hands=true on {patched} player hand zones in save")

    if args.mod:
        if not os.path.isfile(args.mod):
            print(f"WARNING: Mod file not found: {args.mod}", file=sys.stderr)
        else:
            patched_mod = inject_into_save(args.mod, args.mod, lua_script, args.clear_state)
            print(f"Also injected into mod -> {args.mod}")
            if patched_mod:
                print(f"  Patched Hands=true on {patched_mod} player hand zones in mod")


if __name__ == "__main__":
    main()
