"""The agent mirror (S178 stage 3, phase I; docs/progress/phase_4l.md "Stage 3"): the bridge side of building the
agent's /decision body and query results OUTSIDE TTS.

The mod posts one snapshot per remote decision (lua/agent_snapshot.lua, after the decision's rows exist; lean and
redacted: the opponent's hand, deck and private looks are placeholders). A MirrorSession holds one lupa Lua 5.2
runtime per game with the SAME engine code (lua/_build_order.txt, in that order: scripts/agent_bridge/mirror_host.lua)
and loads each snapshot into it; `payload()` builds the body, `query()` answers a query for the open decision, each
with the write-back the mod applies (what the build changed in the view's and the bot's memory).

The engine code comes from the player's installed mod file when it holds the running game's code (SourceResolver,
below), else from this repository when its stamp is the game's; the host and the mock always come from here.

Privacy: a snapshot is the whole engine state of a seat-redacted game. This module never writes, logs or keeps the
text (the runtime holds the decoded state of the open decision only, and nothing reads it but the builds); error
texts are fixed words, never the engine's message.
"""

from __future__ import annotations

import contextlib
import json
import re
import threading
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
_STAMP_RE = re.compile(rb'^\{"v":(\d+),"code":"([0-9a-f]*)"')


def available() -> bool:
    """Is lupa (with its bundled Lua 5.2) importable? Without it the mod builds every decision itself."""
    try:
        from lupa import lua52  # noqa: F401
    except Exception:
        return False
    return True


def default_runtime() -> str:
    """(round 3, group 4) the mirror's Lua: LuaJIT 2.1 when lupa has it (the same game under the Lua 5.2 control and a
    LuaJIT mirror: 0 differences in 234 decisions / 1380 queries; rows+body 2.3x and queries 2x faster), else Lua
    5.2. AGENT_BRIDGE_MIRROR_LUA=52 (or jit21) chooses."""
    import os

    want = os.environ.get("AGENT_BRIDGE_MIRROR_LUA", "")
    if want in ("52", "jit21"):
        return want
    try:
        from lupa import luajit21  # noqa: F401
    except Exception:
        return "52"
    return "jit21"


_BL = None


def _build_lua():
    """scripts/build_lua.py's pure functions (its build-order parsing, DEV_MODULES and the stamp): one definition
    for the mod's build and the bridge (review B M2). Loaded once per process."""
    global _BL
    if _BL is None:
        import importlib.util

        spec = importlib.util.spec_from_file_location("_s178_build_lua", ROOT / "scripts" / "build_lua.py")
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        _BL = mod
    return _BL


def mirror_files(root: Path = ROOT) -> list[str]:
    """The modules the mirror boots, in order: the build order minus the dev modules (build_lua.mirror_files)."""
    bl = _build_lua()
    return bl.mirror_files(bl.read_build_order(str(root / "lua" / "_build_order.txt")))


_SOURCES: dict = {}


def sources(root: Path = ROOT) -> tuple[str, list]:
    """(round 3) the mirror's sources, read ONCE per process and root (build_lua.mirror_sources: the mirrored modules,
    the host, the mock), and their stamp: every MirrorSession of this root boots from these very bytes, so the code
    the bridge runs is the code its stamp names, whatever changes on disk later."""
    key = str(Path(root).resolve())
    if key not in _SOURCES:
        bl = _build_lua()
        src = bl.mirror_sources(
            str(Path(root) / "lua"), bl.read_build_order(str(Path(root) / "lua" / "_build_order.txt"))
        )
        _SOURCES[key] = (bl.stamp_of(src), src)
    return _SOURCES[key]


def code_stamp(root: Path = ROOT) -> str:
    """The stamp of the mirror's sources (build_lua.code_stamp): the mod's build embeds the same (AgentSnapshot.CODE,
    dev and release builds alike); the bridge mirrors only a mod whose stamp equals its own."""
    return sources(root)[0]


def snapshot_stamp(text: bytes | str) -> str | None:
    """The code stamp a snapshot text carries (read from its first bytes only)."""
    b = text.encode("utf-8") if isinstance(text, str) else text
    m = _STAMP_RE.match(b[:200])
    return m.group(2).decode() if m else None


# ---------------------------------------------------------------- where the mirror's engine code comes from
#
# The mirror must run the very engine code the game runs. The player's copy of this repository and the mod they
# loaded from the Steam Workshop are rarely the same commit, so the mirror takes the engine modules out of the
# player's installed mod file (its Global script, split on build_lua.py's section markers) and only its own host and
# TTS mock from the repository. The two halves agree when the mod names the bridge's MIRROR_PROTOCOL, or when the
# mod's modules with this repository's host and mock give the mod's own stamp exactly. Without a mod file that holds
# the running game's code, this repository's own code is used when its stamp is the game's (a build pushed by a
# developer). Otherwise the mirror stays off and the agent is told why, in words the player can act on.

MOD_FILE_ENV = "MALEDICTION_MOD_FILE"
# the release (Malediction + Rules Engine), then the official mod (a developer's build is written into its file)
WORKSHOP_IDS = ("3850136294", "3408533548")


def mirror_protocol() -> int:
    """The protocol this bridge's host and mock speak (build_lua.MIRROR_PROTOCOL)."""
    return int(_build_lua().MIRROR_PROTOCOL)


def tts_mods_dirs(env=None, platform=None, home=None) -> list[Path]:
    """The folders Tabletop Simulator may keep its downloaded mods in, likeliest first (existing or not)."""
    import os
    import sys

    env = os.environ if env is None else env
    platform = sys.platform if platform is None else platform
    home = Path.home() if home is None else Path(home)
    out: list[Path] = []
    if platform.startswith("win"):
        docs = [home / "Documents"]
        for key in ("USERPROFILE",):
            if env.get(key):
                docs.append(Path(env[key]) / "Documents")
        for key in ("OneDrive", "OneDriveConsumer", "OneDriveCommercial"):
            if env.get(key):
                docs.append(Path(env[key]) / "Documents")
        docs.append(home / "OneDrive" / "Documents")
        out.extend(d / "My Games" / "Tabletop Simulator" / "Mods" for d in docs)
        for key in ("ProgramFiles(x86)", "ProgramFiles"):
            if env.get(key):
                out.append(
                    Path(env[key])
                    / "Steam"
                    / "steamapps"
                    / "common"
                    / "Tabletop Simulator"
                    / "Tabletop Simulator_Data"
                    / "Mods"
                )
    elif platform == "darwin":
        out.append(home / "Library" / "Tabletop Simulator" / "Mods")
    else:
        out.append(home / ".local" / "share" / "Tabletop Simulator" / "Mods")
        for steam in (home / ".steam" / "steam", home / ".local" / "share" / "Steam"):
            out.append(steam / "steamapps" / "common" / "Tabletop Simulator" / "Tabletop Simulator_Data" / "Mods")
    seen: set[str] = set()
    unique = []
    for p in out:
        key = os.path.normcase(str(p))
        if key not in seen:
            seen.add(key)
            unique.append(p)
    return unique


def mod_file_candidates(env=None, platform=None, home=None) -> list[Path]:
    """The mod files to look in: the one MALEDICTION_MOD_FILE names (a mod or save .json, or a built global.lua: a
    developer's local save), then each Workshop mod of WORKSHOP_IDS that exists on this computer."""
    import os

    env = os.environ if env is None else env
    out: list[Path] = []
    named = (env.get(MOD_FILE_ENV) or "").strip()
    # (desktop extension) an optional setting the app left empty may reach us unexpanded: "${user_config.mod_file}"
    if named and not named.startswith("${"):
        out.append(Path(named).expanduser())
    for d in tts_mods_dirs(env, platform, home):
        for wid in WORKSHOP_IDS:
            p = d / "Workshop" / f"{wid}.json"
            if p.is_file():
                out.append(p)
    return out


class ModCode:
    """The engine code of one mod file: its modules in build order, its stamp and its mirror protocol."""

    def __init__(self, path: str, order: list, modules: dict, code: str | None, protocol: int | None):
        self.path = path
        self.order = order
        self.modules = modules
        self.code = code
        self.protocol = protocol


def parse_script(script: str, path: str = "") -> ModCode:
    """A built Global script -> its ModCode (build_lua.split_built_script)."""
    order, modules, code, protocol = _build_lua().split_built_script(script)
    return ModCode(path, order, modules, code, protocol)


_MOD_CACHE: dict = {}
_MOD_CACHE_LOCK = threading.Lock()


def read_mod_code(path) -> ModCode:
    """The ModCode of a mod or save file (.json: its LuaScript) or of a built script (.lua). Read again only when the
    file changed (its size or modified time). Raises OSError / ValueError for a file that cannot be read."""
    import os

    p = Path(path)
    st = os.stat(p)
    key = os.path.normcase(str(p.absolute()))
    sig = (st.st_mtime_ns, st.st_size)
    with _MOD_CACHE_LOCK:
        hit = _MOD_CACHE.get(key)
        if hit is not None and hit[0] == sig:
            return hit[1]
    raw = p.read_bytes()
    if p.suffix.lower() == ".lua":
        script = raw.decode("utf-8")
    else:
        data = json.loads(raw.decode("utf-8-sig"))
        if not isinstance(data, dict):
            raise ValueError("not a Tabletop Simulator save")
        script = data.get("LuaScript") or ""
        if not isinstance(script, str):
            raise ValueError("not a Tabletop Simulator save")
    raw = None
    mc = parse_script(script, str(p))
    with _MOD_CACHE_LOCK:
        _MOD_CACHE[key] = (sig, mc)
    return mc


class MirrorSource:
    """The code one MirrorSession boots: its stamp (the game's AgentSnapshot.CODE), the module list (relative to
    lua/), the [(name, bytes)] sources (the modules, then the host and the mock), and where the modules came from."""

    def __init__(self, stamp: str, files, sources_, origin: str, exact: bool = True):
        self.stamp = stamp
        self.files = tuple(files)
        self.sources = tuple(sources_)
        self.origin = origin
        self.exact = exact


def repo_source(root: Path = ROOT) -> MirrorSource:
    """This repository's own code (sources: the stamp a developer's pushed build carries)."""
    stamp, src = sources(root)
    return MirrorSource(stamp, mirror_files(root), src, "repo", True)


def mod_source(mc: ModCode, root: Path = ROOT) -> tuple[MirrorSource | None, str]:
    """A mod's engine modules with this repository's host and mock: (source, "ok"), or (None, why) -- "no_engine"
    (the file holds no connector code), "mod_newer" / "mod_older" (another mirror protocol than this bridge's)."""
    bl = _build_lua()
    if not mc.code or bl.SNAPSHOT_FILE not in mc.modules:
        return None, "no_engine"
    files = bl.mirror_files(mc.order)
    extras = [(name, data) for name, data in sources(root)[1] if name in bl.MIRROR_EXTRA]
    src = [("lua/" + n, mc.modules[n].encode("utf-8")) for n in files] + extras
    exact = bl.stamp_of(src) == mc.code
    want = mirror_protocol()
    if exact or mc.protocol == want:
        return MirrorSource(mc.code, files, src, mc.path, exact), "ok"
    if mc.protocol is not None and mc.protocol > want:
        return None, "mod_newer"
    return None, "mod_older"


class Resolution:
    """What SourceResolver.resolve found: the source to mirror (None: the mirror stays off), why ("repo", "mod",
    "no_stamp", "mod_newer", "mod_older", "no_mod_file", "other_code"), the words for the agent (None when the mirror
    is on or there is nothing to say) and the mod file it is about."""

    def __init__(self, source: MirrorSource | None, why: str, note: str | None = None, path: str | None = None):
        self.source = source
        self.why = why
        self.note = note
        self.path = path


def _py(platform: str) -> str:
    return "python" if platform.startswith("win") else "python3"


# (desktop extension) The connector installed as a Claude Desktop extension (packaging/mcpb, scripts/build_mcpb.py)
# has the extension's manifest.json beside scripts/: its player has no repository, no git and no installer, so the
# fixes name the extension file instead.
EXTENSION_MANIFEST = "manifest.json"
EXTENSION_FILE = "malediction.mcpb"
RELEASES_URL = "https://github.com/rafaljanwojcik/malediction-engine/releases"


def is_extension(root: Path | None = None) -> bool:
    """Is this connector the Claude Desktop extension (not a copy of the repository)?"""
    return (Path(ROOT if root is None else root) / EXTENSION_MANIFEST).is_file()


def _fix_extension() -> str:
    return (
        f"download the newest Malediction extension ({EXTENSION_FILE}, from {RELEASES_URL}), open it to install it "
        "over the old one, then quit the Claude app completely and start it again"
    )


def _fix_repo(platform: str) -> str:
    if is_extension():
        return _fix_extension()
    return (
        f"in their malediction-engine folder run `git pull`, then `{_py(platform)} scripts/agent_bridge/install.py`, "
        "then quit the Claude app completely and start it again"
    )


def _mod_file_hint() -> str:
    if is_extension():
        return (
            "If Tabletop Simulator keeps its mods in another folder, choose the mod's .json file in the extension's "
            "settings (Claude app: Settings, Extensions, Malediction, Mod file) and restart the Claude app."
        )
    return (
        "If Tabletop Simulator keeps its mods in another folder, run the installer with `--mod-file <the mod's .json "
        "file>` and restart the Claude app."
    )


CANNOT = (
    "the connector cannot play this game until this is fixed (without its own copy of the game's code, Tabletop "
    "Simulator would freeze on every AI turn), so the pairing was refused"
)
HEAD = "TELL THE PLAYER (a setup problem): "


def mismatch_note(why: str, path: str | None = None, looked=None, platform: str | None = None) -> str | None:
    """The plain words the agent passes on to the player when the mirror cannot run for the game (the pairing is
    refused), with the fix. None: nothing to say."""
    import sys

    platform = sys.platform if platform is None else platform
    ext = is_extension()
    ours = "the Malediction extension in their Claude app" if ext else "their copy of the malediction-engine repository"
    if why == "mod_newer":
        return (
            HEAD + f"the Malediction mod in Tabletop Simulator is newer than {ours}: {CANNOT}. To fix it: "
            f"{_fix_repo(platform)}; then ask for a new pairing code."
        )
    if why == "mod_older":
        ahead = "extension" if ext else "repository"
        return (
            HEAD + f"{ours[0].upper() + ours[1:]} is newer than the Malediction mod in Tabletop "
            f"Simulator ({path}): {CANNOT}. To fix it: quit Tabletop Simulator and start it again so Steam downloads "
            f"the mod's update, load the mod from the Workshop list and start a new game. If no update comes, the "
            f"{ahead} is ahead of the published mod: wait for the mod's update."
        )
    if why == "no_mod_file":
        where = "; ".join(str(p) for p in (looked or [])) or "the usual folders"
        return (
            HEAD + "the connector found no Malediction + Rules Engine mod file on this computer (it looked in: "
            f"{where}), and the game runs other code than {ours}: {CANNOT}. "
            f"To fix it: {_fix_repo(platform)}. {_mod_file_hint()}"
        )
    if why == "other_code":
        on_disk = f"the mod file on disk ({path}) and " if path else ""
        return (
            HEAD + f"the game loaded in Tabletop Simulator runs other code than {on_disk}{ours} (a game saved with an "
            "older version, or a mod updated on disk but not "
            f"reloaded): {CANNOT}. To fix it: load the mod again from the Workshop list and start a new game; if that "
            f"does not help, {_fix_repo(platform)}."
        )
    if why == "no_stamp":
        return (
            HEAD + "the Malediction mod in Tabletop Simulator is too old for this connector (it does not name its "
            f"code version): {CANNOT}. To fix it: quit Tabletop Simulator and start it again so Steam downloads the "
            "mod's update, then load the mod from the Workshop list."
        )
    if why == "no_lupa":
        return lupa_missing_note(sys.executable, platform)
    return None


REFUSAL_LINES = {
    "mod_newer": "this mod is newer than the connector's copy of the malediction-engine repository. Update it "
    "(git pull, run the installer, restart the Claude app).",
    "mod_older": "the connector's copy of the repository is newer than this mod. Restart Tabletop Simulator so Steam "
    "updates the mod, then start a new game.",
    "no_mod_file": "it found no mod file with this game's code. Update the repository and run the installer (the "
    "AI's chat says how).",
    "other_code": "this game runs another code version. Load the mod again from the Workshop and start a new game.",
    "no_stamp": "this mod is too old for it. Restart Tabletop Simulator so Steam updates the mod.",
    "no_lupa": "it runs without lupa. Run the installer again and restart the Claude app.",
}


# the same, for the Claude Desktop extension (is_extension)
REFUSAL_LINES_EXTENSION = dict(
    REFUSAL_LINES,
    mod_newer="this mod is newer than the Malediction extension in the Claude app. Install the newest extension "
    "and restart the Claude app.",
    mod_older="the Malediction extension is newer than this mod. Restart Tabletop Simulator so Steam updates the mod, "
    "then start a new game.",
    no_mod_file="it found no mod file with this game's code. Install the newest extension (the AI's chat says how).",
    no_lupa="the extension's lupa is missing. Install the extension again and restart the Claude app.",
)


def refusal_line(why: str) -> str:
    """The short sentence the mod shows on its pairing panel and in the chat when the pairing is refused."""
    lines = REFUSAL_LINES_EXTENSION if is_extension() else REFUSAL_LINES
    return "The AI connector cannot play: " + lines.get(why, lines["other_code"])


def paused_note(platform: str | None = None) -> str:
    """The plain words for a seat the mod paused after the mirror failed several builds in a row."""
    import sys

    platform = sys.platform if platform is None else platform
    if is_extension():
        check = "report it with the connector's log (the Claude app's MCP log for `malediction`)"
    else:
        check = (
            f"run `{_py(platform)} scripts/agent_bridge/install.py --check` in their malediction-engine folder and "
            "report the connector's log (the Claude app's MCP log for `malediction`)"
        )
    return (
        HEAD + "the connector could not build several of the AI's decisions in a row, so the game paused the AI's "
        "seat (rather than freeze on every AI turn) and the link was dropped. To fix it: quit the Claude app "
        f"completely and start it again, then ask for a new pairing code; if it happens again, {check}."
    )


def lupa_missing_note(python: str, platform: str | None = None) -> str:
    """The plain words for a connector that runs without lupa (it cannot play at all)."""
    import sys

    platform = sys.platform if platform is None else platform
    if is_extension():
        return (
            HEAD + f"the Malediction extension runs without the lupa package (its Python is {python}), so it cannot "
            "play: without lupa Tabletop Simulator would freeze on every AI turn. The Claude app installs lupa when "
            "it installs the extension, and that did not finish. To fix it: with the computer online, open the "
            "Claude app's Settings, Extensions, remove Malediction and install malediction.mcpb again (from "
            f"{RELEASES_URL}), then quit the Claude app completely, start it again and ask for the game again."
        )
    return (
        HEAD + f"the connector runs without the lupa package (its Python is {python}), so it cannot play: without "
        "lupa Tabletop Simulator would freeze on every AI turn. To fix it: in their malediction-engine folder run "
        f"`{_py(platform)} scripts/agent_bridge/install.py` (it installs lupa into the connector's own environment "
        "and registers that), then quit the Claude app completely, start it again and ask for the game again."
    )


class SourceResolver:
    """Finds the code to mirror for the stamp a mod's hello names (thread-safe; mod files are read once each)."""

    def __init__(self, root: Path = ROOT, env=None, platform=None, home=None):
        import sys

        self.root = Path(root)
        self.env = env
        self.platform = sys.platform if platform is None else platform
        self.home = home
        self.lock = threading.Lock()
        self._repo: MirrorSource | None = None

    def repo(self) -> MirrorSource:
        if self._repo is None:
            self._repo = repo_source(self.root)
        return self._repo

    def repo_stamp(self) -> str | None:
        try:
            return self.repo().stamp
        except Exception:
            return None

    def candidates(self) -> list[Path]:
        return mod_file_candidates(self.env, self.platform, self.home)

    def warm(self) -> None:
        """Read the repository's sources and every mod file now (a pairing then answers at once)."""
        with self.lock:
            self.repo_stamp()
            for p in self.candidates():
                with contextlib.suppress(Exception):
                    read_mod_code(p)

    def resolve(self, stamp) -> Resolution:
        if not isinstance(stamp, str) or not stamp:
            return Resolution(None, "no_stamp")
        with self.lock:
            if self.repo_stamp() == stamp:
                return Resolution(self.repo(), "repo")
            engine_files = []
            for p in self.candidates():
                try:
                    mc = read_mod_code(p)
                except Exception:
                    continue
                if not mc.code:
                    continue
                engine_files.append(mc)
                if mc.code == stamp:
                    src, why = mod_source(mc, self.root)
                    if src is not None:
                        return Resolution(src, "mod", None, mc.path)
                    return Resolution(None, why, mismatch_note(why, mc.path, platform=self.platform), mc.path)
            if not engine_files:
                dirs = tts_mods_dirs(self.env, self.platform, self.home)
                looked = [d / "Workshop" for d in dirs if d.is_dir()] or [dirs[0] / "Workshop"]
                return Resolution(
                    None, "no_mod_file", mismatch_note("no_mod_file", looked=looked, platform=self.platform)
                )
            paths = ", ".join(mc.path for mc in engine_files)
            return Resolution(None, "other_code", mismatch_note("other_code", paths, platform=self.platform), paths)


# (connector setup, security review 2026-12-05) The engine modules may come from a mod file on disk (SourceResolver),
# so they run SANDBOXED: the global environment every module, the mock and every snapshot build sees is cut down to
# what TTS's MoonSharp sandbox offers the engine -- no io, no os but time / clock / date, no load / loadfile /
# dofile / require / package / debug / getfenv / setfenv / collectgarbage / string.dump, no lupa `python` table, a
# silent print (stdout is the MCP channel). Only the mirror's own host (scripts/agent_bridge/mirror_host.lua, from
# this repository) keeps the real functions, in its own environment table, which no global reaches. Every chunk is
# loaded as text (a binary chunk is refused). The runtime itself has no Python bridge (_new_runtime).
_BOOT = """
local root, world, det, p1, p2, files, srcs, budget_s = ...
local G = _G
local real = {
    load = load, dofile = dofile, io = io, os = os, debug = debug, package = package, jit = rawget(G, "jit"),
}
local real_os, real_debug, real_jit, real_gc = os, debug, rawget(G, "jit"), collectgarbage
local unpack_ = table.unpack or unpack
-- the sandbox
G.os = { time = real_os.time, clock = real_os.clock, date = real_os.date }
if real_jit then
    G.jit = { on = real_jit.on, off = real_jit.off, flush = real_jit.flush }
end
for _, k in ipairs({ "io", "dofile", "load", "loadstring", "require", "package", "debug", "getfenv", "setfenv",
    "collectgarbage", "module", "python", "newproxy", "gcinfo" }) do
    G[k] = nil
end
G.loadfile = function() return nil end -- (spec/tts_mock.lua asks for lua/card_id_map.lua; the build order has it)
G.print = function() end
string.dump = nil
-- the host: the real functions in its own environment (reads fall through to the sandbox, writes go there)
local hostenv = setmetatable({}, { __index = G, __newindex = G })
for k, v in pairs(real) do
    rawset(hostenv, k, v)
end
-- (round 3) the host from the stamped bytes, as every module it boots
local M = assert(real.load(srcs["scripts/agent_bridge/mirror_host.lua"], "@scripts/agent_bridge/mirror_host.lua", "t",
    hostenv))()
-- a build's CPU budget (a count hook; Mirror.query keeps its own, shorter one)
local function guarded(fn)
    return function(...)
        local deadline = real_os.clock() + budget_s
        real_debug.sethook(function()
            if real_os.clock() > deadline then
                error("the mirror's build budget", 0)
            end
        end, "", 100000)
        local r = (function(...) return { n = select("#", ...), ... } end)(pcall(fn, ...))
        real_debug.sethook()
        if not r[1] then
            error(r[2], 0)
        end
        return unpack_(r, 2, r.n)
    end
end
M.boot(root, { world = world, det = det, seekers = { player1 = p1, player2 = p2 }, files = files, sources = srcs })
return {
    load = guarded(function(t) return M.load(t) end),
    payload = guarded(function() return M.payload() end),
    query = function(r, s) return M.query(r, s) end,
    -- the fidelity harness's trusted file (MirrorSession.query_set) and the tests' memory reading, never reachable
    -- from the sandbox
    dofile = real.dofile,
    memory_kb = function()
        real_gc()
        real_gc()
        return (real_gc("count"))
    end,
}
"""

# a snapshot load or a body build that runs this long is stopped (the mod's own timers make the built-in bot take the
# decision); a query has its own budget (mirror_host.lua Mirror.QUERY_BUDGET_S)
BUILD_BUDGET_S = 120.0
# the runtime's memory cap: a mod's code cannot take the machine's memory
MAX_MEMORY = 3 * 1024**3


def _no_python_attributes(obj, attr_name, is_setting):
    """lupa attribute_filter: Lua never reaches into a Python object (none is ever handed to it)."""
    raise AttributeError("not available in the mirror")


def _new_runtime(mod):
    """A lupa runtime without the Python bridge: no python.eval, no python.builtins, no attribute access."""
    return mod.LuaRuntime(
        unpack_returned_tuples=True,
        encoding=None,
        register_eval=False,
        register_builtins=False,
        attribute_filter=_no_python_attributes,
        max_memory=MAX_MEMORY,
    )


class MirrorError(Exception):
    """A mirror build failed (the words are fixed; the engine's message is never carried)."""


class MirrorSession:
    """One game's mirror: one runtime, a snapshot per decision. Thread-safe (one build at a time). `source`: the code
    to boot (a MirrorSource: the engine modules of the player's mod, SourceResolver); None boots this repository's."""

    def __init__(
        self,
        root: Path = ROOT,
        runtime: str = "52",
        world: str = "facts",
        seekers=None,
        det: str = "0",
        source: MirrorSource | None = None,
    ):
        self.root = Path(root)
        self.source = source
        self.stamp = source.stamp if source is not None else None
        self.runtime = runtime
        self.world = world
        self.det = det
        self.seekers = seekers or {"player1": "sigrith", "player2": "thundersteps"}
        self.lock = threading.Lock()
        self.L = None
        self.open = False  # a decision is loaded
        self.terrain = None
        self.stats = {
            "loads": 0,
            "payloads": 0,
            "queries": 0,
            "faults": 0,
            "stubbed": 0,
        }

    def _boot(self):
        if self.runtime == "52":
            from lupa import lua52 as mod
        elif self.runtime == "jit21":
            # E1 (S178): LuaJIT 2.1 as the mirror's runtime (5.1 with 5.2 extensions; the engine uses none of the
            # 5.2-only library: no goto, bit32, table.unpack / pack, rawlen, load with an env, __pairs)
            from lupa import luajit21 as mod
        else:
            from lupa import lua54 as mod
        L = _new_runtime(mod)
        f = L.eval(("function(...) " + _BOOT + " end").encode())
        # (round 3) the bytes the stamp was taken over, read once: the mirror never reads its sources again
        if self.source is not None:
            self.stamp, src, files = self.source.stamp, self.source.sources, list(self.source.files)
        else:
            self.stamp, src = sources(self.root)
            files = mirror_files(self.root)
        glue = f(
            str(self.root).replace("\\", "/").encode(),
            self.world.encode(),
            self.det.encode(),
            self.seekers["player1"].encode(),
            self.seekers["player2"].encode(),
            # the files the stamp covers, the same list (never the dev modules)
            "\n".join(files).encode(),
            L.table_from({name.encode(): data for name, data in src}),
            float(BUILD_BUDGET_S),
        )
        # (security review) the entry points the boot handed back, not globals a module could replace
        self._load = glue[b"load"]
        self._payload = glue[b"payload"]
        self._query = glue[b"query"]
        self._dofile = glue[b"dofile"]
        self._memory_kb = glue[b"memory_kb"]
        self.L = L

    @staticmethod
    def _b(x) -> bytes:
        return x.encode("utf-8") if isinstance(x, str) else x

    @staticmethod
    def _s(x) -> str | None:
        if x is None:
            return None
        return x.decode("utf-8") if isinstance(x, bytes) else str(x)

    def load(self, text: bytes | str, stamp: str | None) -> dict:
        """Load one snapshot. `stamp`: the bridge's own code stamp (None: not checked -- the harness only).
        Returns {ok, why, terrain, ms}. The text is not kept."""
        b = self._b(text)
        text = None
        if stamp is not None and snapshot_stamp(b) != stamp:
            return {"ok": False, "why": "stale code"}
        with self.lock:
            try:
                if self.L is None:
                    self._boot()
                r = self._load(b)
                b = None
                self.open = True
                self.terrain = self._s(r[3]) or None
                self.stats["loads"] += 1
                return {
                    "ok": True,
                    "terrain": self.terrain,
                    "ms": {"decode": r[0], "restore": r[1], "rehydrate": r[2]},
                }
            except Exception:
                self.open = False
                self.stats["faults"] += 1
                return {"ok": False, "why": "the mirror could not load the snapshot"}

    @staticmethod
    def _five(r) -> tuple:
        """Mirror.payload's values, padded (lupa drops trailing nils; an early return gives fewer)."""
        r = tuple(r) if isinstance(r, tuple) else (r,)
        return (r + (None,) * 5)[:5]

    def payload(self) -> tuple[str, str | None, int]:
        """The open decision's /decision body (JSON text), its write-back (JSON text or None), and how many
        closures of the live engine the build called (> 0: refuse the body, the mod builds it itself)."""
        with self.lock:
            if not self.open:
                raise MirrorError("no decision is loaded")
            try:
                body, wb, stubs, _ok, _rec = self._five(self._payload())
            except Exception:
                self.stats["faults"] += 1
                raise MirrorError("the mirror build failed") from None
            self.stats["payloads"] += 1
            if stubs:
                self.stats["stubbed"] += 1
            return self._s(body), self._s(wb), int(stubs)

    def payload_rows(self) -> tuple[str, str | None, int, str | None]:
        """Phase II: as payload, plus the recipes of the rows the mirror built (JSON text), or None when the rows
        were built in TTS (phase I) or could not travel (then the body is {"none": ...})."""
        with self.lock:
            if not self.open:
                raise MirrorError("no decision is loaded")
            try:
                body, wb, stubs, _ok, rec = self._five(self._payload())
            except Exception:
                self.stats["faults"] += 1
                raise MirrorError("the mirror build failed") from None
            self.stats["payloads"] += 1
            if stubs:
                self.stats["stubbed"] += 1
            return self._s(body), self._s(wb), int(stubs), self._s(rec)

    def query(self, req, seat: str) -> tuple[str, str | None, int]:
        """One query for the open decision: (result JSON text, write-back or None, stub calls)."""
        rj = req if isinstance(req, str | bytes) else json.dumps(req, separators=(",", ":"))
        with self.lock:
            if not self.open:
                raise MirrorError("no decision is loaded")
            try:
                res, wb, stubs = self._query(self._b(rj), seat.encode())
            except Exception:
                self.stats["faults"] += 1
                raise MirrorError("the mirror query failed") from None
            self.stats["queries"] += 1
            return self._s(res), self._s(wb), int(stubs)

    def close_decision(self) -> None:
        self.open = False

    def _call(self, fn: str) -> None:
        with self.lock:
            if self.L is None:
                return
            try:
                self.L.eval(("function() return Mirror." + fn + "() end").encode())()
            except Exception:
                self.stats["faults"] += 1

    def rollback_build(self) -> None:
        """(round 5, REVIEW5B H-D) the last build's changes to the mirror's own memory are taken back: the agent never
        saw that build (dropped as late, a stub, another decision, refused)."""
        self._call("rollback_build")

    def after_handover(self) -> None:
        """(round 5, REVIEW5B H-E) the mod's bot took one of the seat's decisions: the plan memories start again."""
        self._call("after_handover")

    def lua_memory_kb(self) -> float:
        """The runtime's memory in KB after a full collection (tests)."""
        with self.lock:
            return float(self._memory_kb())

    # --- the fidelity harness only (mirror/fid_common.lua is not shipped with the bridge) ---
    def query_set(self, seat: str) -> list[str]:
        with self.lock:
            f = self.L.eval(
                b"function(seat, dofile) local F = dofile(Mirror.root .. '/mirror/fid_common.lua') local out = {} "
                b"for i, q in ipairs(F.query_set(seat)) do out[i] = AgentView.json(q) end return out end"
            )
            t = f(seat.encode(), self._dofile)
            return [self._s(t[i]) for i in range(1, len(t) + 1)]
