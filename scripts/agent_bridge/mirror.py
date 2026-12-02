"""The agent mirror (S178 stage 3, phase I; docs/progress/phase_4l.md "Stage 3"): the bridge side of building the
agent's /decision body and query results OUTSIDE TTS.

The mod posts one snapshot per remote decision (lua/agent_snapshot.lua, after the decision's rows exist; lean and
redacted: the opponent's hand, deck and private looks are placeholders). A MirrorSession holds one lupa Lua 5.2
runtime per game with the SAME engine code (lua/_build_order.txt, in that order: scripts/agent_bridge/mirror_host.lua)
and loads each snapshot into it; `payload()` builds the body, `query()` answers a query for the open decision, each
with the write-back the mod applies (what the build changed in the view's and the bot's memory).

Privacy: a snapshot is the whole engine state of a seat-redacted game. This module never writes, logs or keeps the
text (the runtime holds the decoded state of the open decision only, and nothing reads it but the builds); error
texts are fixed words, never the engine's message.
"""

from __future__ import annotations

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


def _build_lua():
    """scripts/build_lua.py's pure functions (its build-order parsing, DEV_MODULES and the stamp): one definition
    for the mod's build and the bridge (review B M2)."""
    import importlib.util

    spec = importlib.util.spec_from_file_location("_s178_build_lua", ROOT / "scripts" / "build_lua.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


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


_BOOT = """
local root, world, det, p1, p2, files, srcs = ...
package.path = root .. "/scripts/agent_bridge/?.lua;" .. package.path
-- (round 3) the host from the stamped bytes, as every module it boots
local M = assert(load(srcs["scripts/agent_bridge/mirror_host.lua"], "@scripts/agent_bridge/mirror_host.lua"))()
return M.boot(root, { world = world, det = det, seekers = { player1 = p1, player2 = p2 }, files = files, sources = srcs })
"""


class MirrorError(Exception):
    """A mirror build failed (the words are fixed; the engine's message is never carried)."""


class MirrorSession:
    """One game's mirror: one runtime, a snapshot per decision. Thread-safe (one build at a time)."""

    def __init__(
        self,
        root: Path = ROOT,
        runtime: str = "52",
        world: str = "facts",
        seekers=None,
        det: str = "0",
    ):
        self.root = Path(root)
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
        L = mod.LuaRuntime(unpack_returned_tuples=True, encoding=None)
        f = L.eval(("function(...) " + _BOOT + " end").encode())
        # (round 3) the bytes the stamp was taken over, read once: the mirror never reads its sources again
        self.stamp, src = sources(self.root)
        f(
            str(self.root).replace("\\", "/").encode(),
            self.world.encode(),
            self.det.encode(),
            self.seekers["player1"].encode(),
            self.seekers["player2"].encode(),
            # the files the stamp covers, the same list (never the dev modules)
            "\n".join(mirror_files(self.root)).encode(),
            L.table_from({name.encode(): data for name, data in src}),
        )
        self._load = L.eval(b"function(t) return Mirror.load(t) end")
        self._payload = L.eval(b"function() return Mirror.payload() end")
        self._query = L.eval(b"function(r, s) return Mirror.query(r, s) end")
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

    # --- the fidelity harness only (mirror/fid_common.lua is not shipped with the bridge) ---
    def query_set(self, seat: str) -> list[str]:
        with self.lock:
            f = self.L.eval(
                b"function(seat) local F = dofile(Mirror.root .. '/mirror/fid_common.lua') local out = {} "
                b"for i, q in ipairs(F.query_set(seat)) do out[i] = AgentView.json(q) end return out end"
            )
            t = f(seat.encode())
            return [self._s(t[i]) for i in range(1, len(t) + 1)]
