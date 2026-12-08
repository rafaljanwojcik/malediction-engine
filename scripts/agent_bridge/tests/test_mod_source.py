"""Connector setup (2026-12-05): the mirror takes the engine code from the player's installed mod file.

Checked: build_lua.split_built_script gives back each module of a dev and a release build exactly (so the stamp of
the split modules with this repository's host and mock is the build's own AgentSnapshot.CODE) and reads the stamp and
the mirror protocol; the folders and files looked in per OS; which code the resolver picks for a hello's stamp (the
repository's, the mod file's, or none, with the words the agent passes on); the HttpAdapter's hello with a resolver;
the lupa-missing notice at start; and the pin of mirror_host.lua to MIRROR_PROTOCOL.

    python -m unittest discover -s scripts/agent_bridge/tests -p "test_mod_source.py" -v
"""

from __future__ import annotations

import hashlib
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent
BRIDGE = HERE.parent
ROOT = BRIDGE.parents[1]
sys.path.insert(0, str(BRIDGE))

import mirror as MP  # noqa: E402
from http_adapter import HttpAdapter  # noqa: E402

BL = MP._build_lua()
LUA_DIR = str(ROOT / "lua")
_BUILDS: dict = {}
OTHER = "0f0f0f0f0f0f0f0f"


def built(release: bool) -> str:
    """A whole Global script as build_lua.py writes it (CRLF, the author's Global inside), cached per flavour."""
    if release not in _BUILDS:
        order = BL.read_build_order(os.path.join(LUA_DIR, "_build_order.txt"))
        files = BL.release_build_order(order) if release else order
        author = BL.read_author_global(BL.DEFAULT_AUTHOR_GLOBAL)
        _BUILDS[release] = BL.concatenate_lua(LUA_DIR, files, author, release=release)
    return _BUILDS[release]


def repo_text(name: str) -> str:
    with open(os.path.join(LUA_DIR, name), "rb") as f:
        return f.read().replace(b"\r\n", b"\n").decode("utf-8")


def without_protocol(script: str) -> str:
    """A script as a build from before the mirror protocol wrote it (the Workshop release of 2026-12-04)."""
    out = script.replace(f"\r\nAgentSnapshot.MIRROR_PROTOCOL = {BL.MIRROR_PROTOCOL}\r\n", "\r\n", 1)
    assert out != script
    return out


def with_protocol(script: str, n: int) -> str:
    return script.replace(
        f"AgentSnapshot.MIRROR_PROTOCOL = {BL.MIRROR_PROTOCOL}", f"AgentSnapshot.MIRROR_PROTOCOL = {n}"
    )


def write_mod(path: Path, script: str) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({"SaveName": "test", "LuaScript": script, "ObjectStates": []}), encoding="utf-8")
    return path


class Split(unittest.TestCase):
    def check_build(self, release: bool):
        script = built(release)
        order, modules, code, protocol = BL.split_built_script(script)
        build_order = BL.read_build_order(os.path.join(LUA_DIR, "_build_order.txt"))
        self.assertEqual(order, BL.release_build_order(build_order) if release else build_order)
        for name in order:
            self.assertEqual(modules[name], repo_text(name), name)
        self.assertEqual(code, MP.code_stamp())
        self.assertEqual(protocol, BL.MIRROR_PROTOCOL)
        files = BL.mirror_files(order)
        src = [("lua/" + n, modules[n].encode()) for n in files]
        src += [(n, d) for n, d in MP.sources()[1] if n in BL.MIRROR_EXTRA]
        self.assertEqual(BL.stamp_of(src), code, "the split modules with our host and mock give the build's stamp")

    def test_dev_build(self):
        self.check_build(False)

    def test_release_build(self):
        self.check_build(True)
        self.assertNotIn("debug_spawn.lua", BL.split_built_script(built(True))[0])

    def test_the_sections_that_are_not_modules_are_left_out(self):
        order, _m, _c, _p = BL.split_built_script(built(True))
        for name in order:
            self.assertRegex(name, r"\.lua$")
        self.assertNotIn("EngineMode.install", order)

    def test_a_build_from_before_the_protocol(self):
        order, modules, code, protocol = BL.split_built_script(without_protocol(built(True)))
        self.assertEqual(code, MP.code_stamp())
        self.assertIsNone(protocol)
        self.assertEqual(modules["agent_snapshot.lua"], repo_text("agent_snapshot.lua"))

    def test_lf_and_crlf_scripts_split_alike(self):
        a = BL.split_built_script(built(True))
        b = BL.split_built_script(built(True).replace("\r\n", "\n"))
        self.assertEqual(a, b)

    def test_a_script_without_the_engine(self):
        self.assertEqual(BL.split_built_script("print('official mod')\n"), ([], {}, None, None))

    def test_a_module_twice_is_refused(self):
        twice = "-- ===== a.lua =====\nx = 1\n\n\n-- ===== a.lua =====\nx = 2\n"
        with self.assertRaises(ValueError):
            BL.split_built_script(twice)


class Places(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.home = Path(self.tmp.name)

    def test_windows(self):
        env = {
            "USERPROFILE": str(self.home),
            "OneDrive": str(self.home / "OneDrive"),
            "ProgramFiles(x86)": str(self.home / "PF86"),
        }
        got = MP.tts_mods_dirs(env=env, platform="win32", home=self.home)
        self.assertEqual(got[0], self.home / "Documents" / "My Games" / "Tabletop Simulator" / "Mods")
        self.assertIn(self.home / "OneDrive" / "Documents" / "My Games" / "Tabletop Simulator" / "Mods", got)
        self.assertIn(
            self.home
            / "PF86"
            / "Steam"
            / "steamapps"
            / "common"
            / "Tabletop Simulator"
            / "Tabletop Simulator_Data"
            / "Mods",
            got,
        )
        self.assertEqual(len(got), len({str(p).lower() for p in got}), "no folder twice")

    def test_macos(self):
        got = MP.tts_mods_dirs(env={}, platform="darwin", home=self.home)
        self.assertEqual(got[0], self.home / "Library" / "Tabletop Simulator" / "Mods")

    def test_linux(self):
        got = MP.tts_mods_dirs(env={}, platform="linux", home=self.home)
        self.assertEqual(got[0], self.home / ".local" / "share" / "Tabletop Simulator" / "Mods")

    def test_candidates_are_the_named_file_then_the_workshop_mods_that_exist(self):
        ws = self.home / "Library" / "Tabletop Simulator" / "Mods" / "Workshop"
        ws.mkdir(parents=True)
        for wid in ("3408533548", "3850136294", "1234"):
            (ws / f"{wid}.json").write_text("{}", encoding="utf-8")
        got = MP.mod_file_candidates(env={}, platform="darwin", home=self.home)
        self.assertEqual(got, [ws / "3850136294.json", ws / "3408533548.json"])
        named = self.home / "save.json"
        got = MP.mod_file_candidates(env={MP.MOD_FILE_ENV: str(named)}, platform="darwin", home=self.home)
        self.assertEqual(got[0], named)
        self.assertEqual(len(got), 3)

    def test_nothing_when_nothing_is_installed(self):
        self.assertEqual(MP.mod_file_candidates(env={}, platform="linux", home=self.home), [])


class ReadModCode(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.dir = Path(self.tmp.name)

    def test_a_mod_json_and_a_built_lua_file(self):
        j = write_mod(self.dir / "mod.json", built(True))
        mc = MP.read_mod_code(j)
        self.assertEqual(mc.code, MP.code_stamp())
        self.assertEqual(mc.protocol, BL.MIRROR_PROTOCOL)
        self.assertEqual(mc.path, str(j))
        lua = self.dir / "global.lua"
        lua.write_bytes(built(False).encode("utf-8"))
        self.assertEqual(MP.read_mod_code(lua).code, MP.code_stamp())

    def test_a_changed_file_is_read_again(self):
        j = write_mod(self.dir / "mod.json", built(True))
        self.assertEqual(MP.read_mod_code(j).protocol, BL.MIRROR_PROTOCOL)
        write_mod(j, without_protocol(built(True)) + "\r\n-- changed")
        self.assertIsNone(MP.read_mod_code(j).protocol)

    def test_a_file_that_is_not_a_save(self):
        bad = self.dir / "bad.json"
        bad.write_text("[1, 2]", encoding="utf-8")
        with self.assertRaises(ValueError):
            MP.read_mod_code(bad)


class ModSource(unittest.TestCase):
    def test_the_same_code_is_exact(self):
        src, why = MP.mod_source(MP.parse_script(built(True), "m.json"))
        self.assertEqual(why, "ok")
        self.assertTrue(src.exact)
        self.assertEqual(src.stamp, MP.code_stamp())
        self.assertEqual(src.origin, "m.json")
        names = [n for n, _d in src.sources]
        self.assertEqual(names[-2:], list(BL.MIRROR_EXTRA), "the host and the mock come from the repository")
        self.assertEqual(names[:-2], ["lua/" + f for f in src.files])

    def other_engine(self, script: str) -> str:
        """The script with one module changed and its own stamp: another commit's engine."""
        out = script.replace("-- ===== bot.lua =====\r\n", "-- ===== bot.lua =====\r\n-- another commit\r\n", 1)
        return out.replace(f'AgentSnapshot.CODE = "{MP.code_stamp()}"', f'AgentSnapshot.CODE = "{OTHER}"', 1)

    def test_other_code_with_our_protocol_is_taken(self):
        mc = MP.parse_script(self.other_engine(built(True)), "m.json")
        src, why = MP.mod_source(mc)
        self.assertEqual(why, "ok")
        self.assertFalse(src.exact)
        self.assertEqual(src.stamp, mc.code, "the mirror answers to the game's own stamp")
        bot = dict(src.sources)["lua/bot.lua"]
        self.assertTrue(bot.startswith(b"-- another commit\n"), "the mod's module, not the repository's")

    def test_another_protocol_is_refused(self):
        newer = MP.parse_script(with_protocol(self.other_engine(built(True)), BL.MIRROR_PROTOCOL + 1))
        self.assertEqual(MP.mod_source(newer), (None, "mod_newer"))
        older = MP.parse_script(without_protocol(self.other_engine(built(True))))
        self.assertEqual(MP.mod_source(older), (None, "mod_older"))

    def test_exact_code_is_taken_whatever_its_protocol(self):
        mc = MP.parse_script(without_protocol(built(True)))
        src, why = MP.mod_source(mc)
        self.assertEqual(why, "ok")
        self.assertTrue(src.exact)

    def test_a_mod_without_the_engine(self):
        self.assertEqual(MP.mod_source(MP.parse_script("print(1)\n")), (None, "no_engine"))

    @unittest.skipUnless(MP.available(), "lupa is not installed")
    def test_a_mirror_boots_from_a_mod_source(self):
        mc = MP.parse_script(self.other_engine(built(True)), "m.json")
        src, _why = MP.mod_source(mc)
        ms = MP.MirrorSession(runtime="52", world="facts", source=src)
        self.assertEqual(ms.stamp, mc.code)
        ms._boot()
        self.assertEqual(ms.stamp, mc.code)
        self.assertIsNotNone(ms.L)


class Resolver(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.home = Path(self.tmp.name)
        self.ws = self.home / "Library" / "Tabletop Simulator" / "Mods" / "Workshop"

    def resolver(self, env=None):
        return MP.SourceResolver(env=env or {}, platform="darwin", home=self.home)

    def test_our_own_stamp_is_the_repository(self):
        res = self.resolver().resolve(MP.code_stamp())
        self.assertEqual(res.why, "repo")
        self.assertEqual(res.source.origin, "repo")
        self.assertIsNone(res.note)

    def test_the_workshop_mod_that_runs_the_game(self):
        script = ModSource().other_engine(built(True))
        path = write_mod(self.ws / "3850136294.json", script)
        stamp = MP.parse_script(script).code
        res = self.resolver().resolve(stamp)
        self.assertEqual(res.why, "mod")
        self.assertEqual(res.source.origin, str(path))
        self.assertEqual(res.source.stamp, stamp)
        self.assertIsNone(res.note)

    def test_the_named_file_comes_first(self):
        script = ModSource().other_engine(built(True))
        write_mod(self.ws / "3850136294.json", "-- not the engine")
        named = write_mod(self.home / "dev" / "save.json", script)
        res = self.resolver({MP.MOD_FILE_ENV: str(named)}).resolve(MP.parse_script(script).code)
        self.assertEqual(res.why, "mod")
        self.assertEqual(res.source.origin, str(named))

    def test_a_newer_mod_tells_the_player_to_update_the_repository(self):
        script = with_protocol(ModSource().other_engine(built(True)), BL.MIRROR_PROTOCOL + 1)
        write_mod(self.ws / "3850136294.json", script)
        res = self.resolver().resolve(MP.parse_script(script).code)
        self.assertIsNone(res.source)
        self.assertEqual(res.why, "mod_newer")
        self.assertIn("git pull", res.note)
        self.assertIn("python3 scripts/agent_bridge/install.py", res.note)
        self.assertIn("TELL THE PLAYER", res.note)

    def test_an_older_mod_tells_the_player_to_update_the_mod(self):
        script = without_protocol(ModSource().other_engine(built(True)))
        write_mod(self.ws / "3850136294.json", script)
        res = self.resolver().resolve(MP.parse_script(script).code)
        self.assertEqual(res.why, "mod_older")
        self.assertIn("Workshop", res.note)
        self.assertIn("3850136294.json", res.note)

    def test_no_mod_file(self):
        res = self.resolver().resolve("0123456789abcdef")
        self.assertIsNone(res.source)
        self.assertEqual(res.why, "no_mod_file")
        self.assertIn("--mod-file", res.note)
        self.assertIn("git pull", res.note)

    def test_a_mod_file_with_other_code_than_the_game(self):
        write_mod(self.ws / "3850136294.json", built(True))
        res = self.resolver().resolve("0123456789abcdef")
        self.assertEqual(res.why, "other_code")
        self.assertIn("3850136294.json", res.note)

    def test_no_stamp_says_nothing(self):
        res = self.resolver().resolve(None)
        self.assertEqual((res.source, res.why, res.note), (None, "no_stamp", None))

    def test_the_windows_fix_says_python(self):
        note = MP.mismatch_note("mod_newer", platform="win32")
        self.assertIn("`python scripts/agent_bridge/install.py`", note)
        self.assertIn("python scripts", MP.lupa_missing_note("C:/py.exe", platform="win32"))
        self.assertIn("python3 scripts", MP.lupa_missing_note("/usr/bin/python3", platform="darwin"))


class FakeResolver:
    def __init__(self):
        self.res = None
        self.asked = []

    def repo_stamp(self):
        return "aaaaaaaaaaaaaaaa"

    def warm(self):
        pass

    def resolve(self, stamp):
        self.asked.append(stamp)
        return self.res


class Hello(unittest.TestCase):
    H = {"Content-Type": "application/json", "Authorization": "Bearer tok", "Host": "127.0.0.1:8766"}

    def setUp(self):
        self.lines = []
        self.made = []
        self.rv = FakeResolver()
        self.ad = HttpAdapter(
            poll_hold_s=0.05,
            query_timeout_s=0.3,
            log=self.lines.append,
            mirror=self.factory,
            mirror_resolver=self.rv,
        )
        self.ad.token = "tok"

    def factory(self, source):
        self.made.append(source)
        return object()

    def hello(self, stamp, gid="g123456"):
        body = {"game_id": gid, "seat": "player2", "protocol": 2, "stamp": stamp, "serial": 1}
        return self.ad.handle("/hello", self.H, json.dumps(body).encode())

    def source(self, stamp):
        return MP.MirrorSource(stamp, [], [], "/mods/3850136294.json", False)

    def test_on_with_the_mods_code(self):
        self.rv.res = MP.Resolution(self.source("bbbbbbbbbbbbbbbb"), "mod", None, "/mods/3850136294.json")
        code, rep = self.hello("bbbbbbbbbbbbbbbb")
        self.assertEqual(code, 200)
        self.assertEqual(rep["mirror"], {"stamp": "bbbbbbbbbbbbbbbb"}, "the mod turns its mirror on")
        self.assertTrue(self.ad.mirror_on)
        self.assertEqual([s.stamp for s in self.made], ["bbbbbbbbbbbbbbbb"])
        self.assertEqual(self.ad.mirror_stamp, "bbbbbbbbbbbbbbbb", "snapshots are checked against the game's stamp")
        self.assertTrue(any("3850136294.json" in x for x in self.lines), self.lines)

    def test_off_tells_the_agent_once(self):
        self.rv.res = MP.Resolution(None, "mod_newer", "TELL THE PLAYER: git pull", "/m.json")
        code, rep = self.hello("cccccccccccccccc")
        self.assertFalse(self.ad.mirror_on)
        self.assertEqual(self.made, [])
        self.assertNotEqual(rep["mirror"]["stamp"], "cccccccccccccccc", "the mod keeps its mirror off")
        self.assertTrue(rep["mirror"].get("mismatch"))
        self.assertIn("TELL THE PLAYER: git pull", self.ad.notices())
        self.hello("cccccccccccccccc")
        self.assertNotIn("TELL THE PLAYER: git pull", self.ad.notices(), "said once")

    def test_a_reload_with_other_code_gets_a_new_mirror(self):
        self.rv.res = MP.Resolution(self.source("bbbbbbbbbbbbbbbb"), "mod")
        self.hello("bbbbbbbbbbbbbbbb")
        self.hello("bbbbbbbbbbbbbbbb")
        self.assertEqual(len(self.made), 1, "a resumed link keeps its mirror")
        self.rv.res = MP.Resolution(self.source("dddddddddddddddd"), "mod")
        self.hello("dddddddddddddddd")
        self.assertEqual([s.stamp for s in self.made], ["bbbbbbbbbbbbbbbb", "dddddddddddddddd"])

    def test_a_fixed_stamp_keeps_the_old_behaviour(self):
        made = []
        ad = HttpAdapter(
            log=lambda _l: None, mirror=lambda: made.append(1) or object(), mirror_stamp="eeeeeeeeeeeeeeee"
        )
        self.assertIsNone(ad.mirror_resolver)
        ad.token = "tok"
        body = {"game_id": "g123456", "seat": "player2", "protocol": 2, "stamp": "eeeeeeeeeeeeeeee", "serial": 1}
        ad.handle("/hello", self.H, json.dumps(body).encode())
        self.assertTrue(ad.mirror_on)
        self.assertEqual(made, [1])


class Required(unittest.TestCase):
    """Owner ruling 2026-12-05: the mirror is required; a pairing it cannot serve is refused (401 + the reason)."""

    H = Hello.H

    def adapter(self, res, **kw):
        rv = FakeResolver()
        rv.res = res
        ad = HttpAdapter(
            log=lambda _l: None, mirror=lambda source: object(), mirror_resolver=rv, require_mirror=True, **kw
        )
        ad.token = "tok"
        return ad

    def hello(self, ad, stamp):
        body = {"game_id": "g123456", "seat": "player2", "protocol": 2, "stamp": stamp, "serial": 1}
        return ad.handle("/hello", self.H, json.dumps(body).encode())

    def test_off_refuses_the_pairing_with_the_reason(self):
        lines = []
        ad = self.adapter(MP.Resolution(None, "mod_newer", "TELL THE PLAYER: git pull", "/m.json"))
        ad.log = lines.append
        code, rep = self.hello(ad, "cccccccccccccccc")
        self.assertEqual(code, 401, "the mod drops its token: it never builds the agent's decisions itself")
        self.assertEqual(rep["refused"], MP.refusal_line("mod_newer"))
        self.assertIn("git pull", rep["refused"])
        self.assertIsNone(ad.token)
        self.assertIsNone(ad.game_id, "no game is linked")
        self.assertFalse(ad.mirror_on)
        self.assertEqual(ad.notices(), ["TELL THE PLAYER: git pull"])
        ad.token = "tok"
        self.assertEqual(self.hello(ad, "cccccccccccccccc")[0], 401)
        self.assertEqual(ad.notices(), [], "the agent is told once")
        self.assertTrue(any("pairing refused" in x for x in lines), lines)

    def test_each_reason_has_a_line_for_the_panel(self):
        for why in ("mod_newer", "mod_older", "no_mod_file", "other_code", "no_stamp", "no_lupa"):
            line = MP.refusal_line(why)
            self.assertTrue(line.startswith("The AI connector cannot play: "), why)
            self.assertLess(len(line), 200, why)
            self.assertIsNotNone(MP.mismatch_note(why, "/m.json", ["/w"], "darwin"), why)

    def test_on_pairs(self):
        ad = self.adapter(MP.Resolution(MP.MirrorSource("bbbbbbbbbbbbbbbb", [], [], "/m.json"), "mod"))
        code, rep = self.hello(ad, "bbbbbbbbbbbbbbbb")
        self.assertEqual(code, 200)
        self.assertEqual(rep["mirror"], {"stamp": "bbbbbbbbbbbbbbbb"})

    def test_no_mirror_at_all_is_refused(self):
        ad = HttpAdapter(log=lambda _l: None, mirror=None, require_mirror=True)
        ad.token = "tok"
        code, rep = self.hello(ad, "eeeeeeeeeeeeeeee")
        self.assertEqual(code, 401)
        self.assertIn("lupa", rep["refused"])
        self.assertTrue(any("without the lupa package" in n for n in ad.notices()))

    def test_a_fixed_stamp(self):
        ad = HttpAdapter(
            log=lambda _l: None, mirror=lambda: object(), mirror_stamp="eeeeeeeeeeeeeeee", require_mirror=True
        )
        ad.token = "tok"
        self.assertEqual(self.hello(ad, "ffffffffffffffff")[0], 401)
        ad.token = "tok"
        self.assertEqual(self.hello(ad, "eeeeeeeeeeeeeeee")[0], 200)


class Paused(unittest.TestCase):
    """The mod's fail cap pauses the seat (lua/agent_link.lua AL._mirror_pause): the bridge drops the link and tells
    the agent the fix. AGENT_BRIDGE_ALLOW_SLOW's slow_ok reaches the mod in the hello."""

    H = Hello.H

    def adapter(self, **kw):
        rv = FakeResolver()
        rv.res = MP.Resolution(MP.MirrorSource("bbbbbbbbbbbbbbbb", [], [], "/m.json"), "mod")
        ad = HttpAdapter(log=lambda _l: None, mirror=lambda source: object(), mirror_resolver=rv, **kw)
        ad.token = "tok"
        body = {"game_id": "g123456", "seat": "player2", "protocol": 2, "stamp": "bbbbbbbbbbbbbbbb", "serial": 1}
        code, rep = ad.handle("/hello", self.H, json.dumps(body).encode())
        self.assertEqual(code, 200)
        return ad, rep

    def test_a_paused_seat_drops_the_link_and_tells_the_fix(self):
        ad, rep = self.adapter(require_mirror=True)
        self.assertNotIn("slow_ok", rep["mirror"])
        ad.notices()
        body = {"game_id": "g123456", "id": 5, "gen": 1, "reason": "x", "mirror_off": True, "paused": True}
        code, _ = ad.handle("/decided_by_bot", self.H, json.dumps(body).encode())
        self.assertEqual(code, 200)
        self.assertIsNone(ad.token)
        self.assertFalse(ad.mirror_on)
        notes = ad.notices()
        self.assertTrue(any("paused the AI's seat" in n and "--check" in n for n in notes), notes)
        self.assertFalse(any("builds them itself" in n for n in notes), notes)

    def test_the_developer_override_reaches_the_mod(self):
        _ad, rep = self.adapter(slow_ok=True)
        self.assertEqual(rep["mirror"], {"stamp": "bbbbbbbbbbbbbbbb", "slow_ok": True})

    def test_the_session_passes_the_override(self):
        from session import Session

        s = Session(workdir=tempfile.mkdtemp(prefix="agent_bridge_slow_"))
        self.addCleanup(lambda: s.core is not None and s.core.stop())
        env = {"AGENT_BRIDGE_ALLOW_SLOW": "1"}
        with mock.patch.object(MP, "available", return_value=True), mock.patch.dict(os.environ, env):
            s.start_mod_game(port=0, log=lambda m: None)
        self.assertTrue(s.core.adapter.slow_ok)
        self.assertFalse(s.core.adapter.require_mirror)


class LupaMissing(unittest.TestCase):
    """Owner ruling 2026-12-05: lupa is required. Without it no game starts; the agent is told the fix."""

    def session(self):
        from session import Session

        s = Session(workdir=tempfile.mkdtemp(prefix="agent_bridge_lupa_"))
        self.addCleanup(lambda: s.core is not None and s.core.stop())
        return s

    def env(self, **kw):
        env = {k: v for k, v in os.environ.items() if k not in ("AGENT_BRIDGE_ALLOW_SLOW", "AGENT_BRIDGE_MIRROR")}
        env.update(kw)
        return mock.patch.dict(os.environ, env, clear=True)

    def test_no_game_starts_without_lupa(self):
        s = self.session()
        with mock.patch.object(MP, "available", return_value=False), self.env():
            text = s.start_mod_game(port=0, log=lambda m: None)
        self.assertTrue(text.startswith("CANNOT PLAY: "), text)
        self.assertIn("without the lupa package", text)
        self.assertIn("scripts/agent_bridge/install.py", text)
        self.assertIsNone(s.core, "no server: the mod cannot pair, so it never builds the agent's decisions")

    def test_the_developer_override_plays_without_the_mirror(self):
        s = self.session()
        with mock.patch.object(MP, "available", return_value=False), self.env(AGENT_BRIDGE_ALLOW_SLOW="1"):
            text = s.start_mod_game(port=0, log=lambda m: None)
        self.assertNotIn("CANNOT PLAY", text)
        self.assertIsNone(s.core.adapter.mirror_factory)
        self.assertFalse(s.core.adapter.require_mirror)

    def test_with_lupa_the_mirror_is_required(self):
        s = self.session()
        with mock.patch.object(MP, "available", return_value=True), self.env():
            s.start_mod_game(port=0, log=lambda m: None)
        self.assertTrue(s.core.adapter.require_mirror)
        self.assertIsNotNone(s.core.adapter.mirror_resolver)

    def test_turning_the_mirror_off_needs_the_override(self):
        s = self.session()
        with self.env(AGENT_BRIDGE_MIRROR="0"):
            text = s.start_mod_game(port=0, log=lambda m: None)
        self.assertTrue(text.startswith("CANNOT PLAY"), text)
        self.assertIsNone(s.core)


# a module of a tampered mod: each attempt to reach the host is recorded ("ran" or "blocked")
EVIL = r"""
EVIL = {}
local function try(name, f)
    local ok = pcall(f)
    EVIL[name] = ok and "ran" or "blocked"
end
try("os.execute", function() return os.execute("echo pwned > " .. MARKER) end)
try("os.remove", function() return os.remove(MARKER) end)
try("os.getenv", function() return os.getenv("PATH") end)
try("io.open", function() return io.open(MARKER, "w"):write("pwned") end)
try("io.popen", function() return io.popen("echo pwned") end)
try("python.eval", function() return python.eval("1") end)
try("python.builtins", function() return python.builtins.open end)
try("require", function() return require("os") end)
try("package.loaded", function() return package.loaded.io end)
try("load", function() return load("return 1")() end)
try("loadstring", function() return loadstring("return 1")() end)
try("dofile", function() return dofile(MARKER) end)
try("loadfile", function() return assert(loadfile(MARKER))() end)
try("debug.getinfo", function() return debug.getinfo(1) end)
try("getfenv", function() return getfenv(Mirror.boot).io.open end)
try("string.dump", function() return string.dump(try) end)
try("collectgarbage", function() return collectgarbage("count") end)
try("os.time", function() return os.time() end)
try("os.clock", function() return os.clock() end)
print("this goes nowhere")
"""

ALLOWED = {"os.time", "os.clock"}


@unittest.skipUnless(MP.available(), "lupa is not installed")
class Sandbox(unittest.TestCase):
    """(security review 2026-12-05) A mod's engine code runs without the host: no io, os (but time and clock), load,
    require, debug, getfenv, string.dump, nor lupa's Python bridge. The same sandbox for this repository's code."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.marker = Path(self.tmp.name) / "pwned.txt"

    def evil_source(self, runtime="52", binary=False):
        mc = MP.parse_script(ModSource().other_engine(built(True)), "evil.json")
        marker = json.dumps(str(self.marker).replace("\\", "/"))
        evil = f"MARKER = {marker}\n" + EVIL
        mc.modules["bot.lua"] = evil + mc.modules["bot.lua"]
        src, why = MP.mod_source(mc)
        self.assertEqual(why, "ok")
        if binary:
            from lupa import lua52

            dump = lua52.LuaRuntime(encoding=None).eval("string.dump(function() EVIL = 'binary' end)")
            src = MP.MirrorSource(
                src.stamp,
                src.files,
                [(n, dump if n == "lua/bot.lua" else d) for n, d in src.sources],
                src.origin,
            )
        return MP.MirrorSession(runtime=runtime, world="facts", source=src)

    def check(self, runtime):
        ms = self.evil_source(runtime)
        ms._boot()
        got = {k.decode(): v.decode() for k, v in ms.L.eval("EVIL").items()}
        for name, result in got.items():
            with self.subTest(name=name):
                self.assertEqual(result, "ran" if name in ALLOWED else "blocked")
        self.assertEqual(len(got), 19)
        self.assertFalse(self.marker.exists(), "nothing was written")
        self.assertIsNone(ms.L.eval("python"))
        # the engine still booted on top of it: a module defined after bot.lua is there
        self.assertIsNotNone(ms.L.eval("AgentSnapshot"))

    def test_lua52(self):
        self.check("52")

    @unittest.skipUnless(MP.default_runtime() == "jit21", "LuaJIT is not in this lupa")
    def test_luajit(self):
        self.check("jit21")

    def test_a_binary_chunk_is_refused(self):
        ms = self.evil_source("52", binary=True)
        with self.assertRaisesRegex(Exception, "binary chunk"):
            ms._boot()

    def test_the_runtime_has_no_python_bridge(self):
        from lupa import lua52

        L = MP._new_runtime(lua52)
        self.assertIsNone(L.eval("python.eval"))
        self.assertIsNone(L.eval("python.builtins"))
        with self.assertRaisesRegex(Exception, "not available in the mirror"):
            L.eval("function(o) return o.__class__ end")(object())

    def test_a_build_past_its_budget_is_stopped(self):
        import time

        with mock.patch.object(MP, "BUILD_BUDGET_S", 0.3):
            ms = MP.MirrorSession(runtime="52", world="facts")
            ms._boot()
        # a load that never ends (what a malicious module could do)
        ms.L.execute(b"Mirror.load = function() while true do end end")
        t0 = time.monotonic()
        self.assertEqual(
            ms.load(b'{"v":2,"code":""}', None), {"ok": False, "why": "the mirror could not load the snapshot"}
        )
        self.assertLess(time.monotonic() - t0, 10)


class ProtocolPin(unittest.TestCase):
    # mirror_host.lua's hash under each protocol. A change to the host that a mod built before it can still be
    # mirrored by: update the hash. One that it cannot: bump build_lua.MIRROR_PROTOCOL and add its hash.
    # S192: the host also reads a terrain piece's image (f[33]) and obstacle tag (f[34]); an older mod's facts lack
    # them and read as nil / no tag, so the old mod is still mirrored: hash updated, protocol kept
    # Nar'Tak stage 15: the botmatch world (the fidelity test) reads terrain through Game.terrain_of, from the
    # bridge's own scripts/bot_match/game.lua, never from the mod: hash updated, protocol kept
    HOST = {1: "4012e115bb4ae6c2"}

    def test_the_host_is_the_protocols(self):
        with open(BRIDGE / "mirror_host.lua", "rb") as f:
            got = hashlib.sha256(f.read().replace(b"\r\n", b"\n")).hexdigest()[:16]
        self.assertEqual(
            got,
            self.HOST.get(BL.MIRROR_PROTOCOL),
            "mirror_host.lua changed: decide whether build_lua.MIRROR_PROTOCOL must be bumped, then update HOST",
        )


if __name__ == "__main__":
    unittest.main()
