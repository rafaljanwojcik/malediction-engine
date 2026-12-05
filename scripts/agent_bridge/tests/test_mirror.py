"""S178 phase I: the mirror (scripts/agent_bridge/mirror.py, mirror_host.lua) and the HttpAdapter's /snapshot route.

A headless game (tests/mirror_fixture.lua) gives real snapshots, each with the body and a `view` query the mod built
in-process for the same decision. Checked: the mirror builds the same text; the stamp gate; the adapter serves the
mirrored body as the decision, answers queries from the mirror (no query reaches the mod), owes the write-backs to the
next poll reply, falls back in fixed words, bounds the body; and the snapshot (a unique marker planted in it) is found
in no reply, log line, adapter field, agent-facing decision or query result.

    python -m unittest scripts/agent_bridge/tests/test_mirror.py      (needs lupa; skipped without it)
"""

from __future__ import annotations

import json
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
BRIDGE = os.path.dirname(HERE)
ROOT = os.path.dirname(os.path.dirname(BRIDGE))
sys.path.insert(0, BRIDGE)

import mirror as MP  # noqa: E402
from http_adapter import MAX_MOD_BODY, MAX_SNAPSHOT_BODY, HttpAdapter  # noqa: E402

STAMP = "a1b2c3d4e5f60718"
MARKER = "PRIVACY-MARKER-7f3a9c"
_FIX = None


def fixture():
    """Six real decisions (cached for the module): snapshot text, in-process body and view query."""
    global _FIX
    if _FIX is None:
        from lupa import lua52

        L = lua52.LuaRuntime(unpack_returned_tuples=True, encoding=None)
        L.execute(("package.path = '" + ROOT.replace("\\", "/") + "/lua/?.lua;' .. package.path").encode())
        run = L.eval(
            b"function(root, stamp, n, seed) local chunk = assert(loadfile(root .. "
            b"'/scripts/agent_bridge/tests/mirror_fixture.lua')) return chunk(root, stamp, n, seed) end"
        )
        t = run(ROOT.replace("\\", "/").encode(), STAMP.encode(), b"14", b"3")
        _FIX = []
        for i in range(1, len(t) + 1):
            r = t[i]
            _FIX.append({k.decode(): (v.decode() if isinstance(v, bytes) else v) for k, v in r.items()})
    return _FIX


def session():
    return MP.MirrorSession(root=ROOT, runtime="52", world="botmatch", det="1")


def replay_before(ms, r):
    """Load the fixture's decisions before `r`, in order, into the session `ms`. A session that saw the game's
    decisions in order builds each body as the mod did (0 differences in the fixture's 100 rows); one dropped into
    the middle of a game may list other bot move points, as the first run on Linux showed (its seeded game is another
    game, and its first action menu is such a row)."""
    for x in fixture():
        if x is r:
            break
        ms.load(x["text"], stamp=STAMP)
        ms.payload()


def plant(text: str) -> str:
    """The snapshot with a marker in a State field (a root the mirror restores and no build reads)."""
    g = json.loads(text)
    g["roots"]["State.zz_privacy_marker"] = MARKER
    return json.dumps(g, separators=(",", ":"), ensure_ascii=False)


@unittest.skipUnless(MP.available(), "lupa is not installed")
class TestMirrorBuilds(unittest.TestCase):
    def test_fidelity(self):
        """Every fixture decision: the mirror's body and view query are the in-process text, byte for byte."""
        fx = fixture()
        self.assertGreaterEqual(len(fx), 6)
        ms = session()
        for r in fx:
            got = ms.load(r["text"], stamp=STAMP)
            self.assertTrue(got["ok"], got)
            body, _wb, stubs = ms.payload()
            self.assertEqual(stubs, 0)
            self.assertEqual(body, r["payload"], r["type"])
            q, _wb2, _s = ms.query({"op": "view"}, "player2")
            self.assertEqual(q, r["view"], r["type"])

    def test_stamp_gate(self):
        r = fixture()[0]
        self.assertEqual(MP.snapshot_stamp(r["text"]), STAMP)
        ms = session()
        bad = ms.load(r["text"], stamp="ffffffffffffffff")
        self.assertEqual(bad, {"ok": False, "why": "stale code"})
        self.assertFalse(ms.open)
        with self.assertRaises(MP.MirrorError):
            ms.payload()

    def test_code_stamp_follows_the_sources(self):
        a = MP.code_stamp()
        self.assertRegex(a, r"^[0-9a-f]{16}$")
        self.assertEqual(a, MP.code_stamp())

    def test_build_and_bridge_stamps_agree_dev_and_release(self):
        """review B M2: the stamp build_lua.py injects into a dev build and into a release build is the bridge's."""
        bl = MP._build_lua()
        lua_dir = os.path.join(ROOT, "lua")
        order = bl.read_build_order(os.path.join(lua_dir, "_build_order.txt"))
        dev = bl.code_stamp(lua_dir, order)
        rel = bl.code_stamp(lua_dir, bl.release_build_order(order))
        self.assertEqual(dev, rel)
        self.assertEqual(dev, MP.code_stamp())
        for files, release in ((order, False), (bl.release_build_order(order), True)):
            text = bl.concatenate_lua(lua_dir, files, release=release)
            self.assertIn('AgentSnapshot.CODE = "' + dev + '"', text)
        # the mirror boots exactly the stamped files (never a dev module)
        self.assertEqual(MP.mirror_files(), bl.mirror_files(order))
        for m in bl.DEV_MODULES:
            self.assertNotIn(m, MP.mirror_files())

    def test_query_ops_are_the_mods(self):
        """The mirrored query ops are AgentLink.QUERY_OPS (lua/agent_link.lua), the one list."""
        import re

        from http_adapter import MIRROR_QUERY_OPS

        with open(os.path.join(ROOT, "lua", "agent_link.lua"), encoding="utf-8") as f:
            src = f.read()
        block = src[src.index("AL.QUERY_OPS = {") : src.index("}", src.index("AL.QUERY_OPS = {"))]
        mod_ops = set(re.findall(r"(\w+) = true", block))
        self.assertEqual(set(MIRROR_QUERY_OPS), mod_ops)

    def test_a_value_handler_the_mirror_lacks_refuses_the_decision(self):
        """A handler TTS holds on a value event (a skill's transient closure: Wild Strike's -2 ACC mid-attack) that
        the mirror cannot rebuild: the body and the queries go to TTS, never a number without it."""
        r = next(x for x in fixture() if x["type"] == "action_choose_action")
        ms = session()
        ms.load(r["text"], stamp=STAMP)
        body, _wb, _st = ms.payload()
        self.assertIn('"status":"decision"', body, "fixture: the plain snapshot builds")
        g = json.loads(r["text"])
        tabs = g["tabs"]
        tabs.append([[1], ["on_compute_stat|wild_strike_acc:zz_unit"]])
        g["roots"]["~handlers"] = {"r": len(tabs)}
        ms.load(json.dumps(g, separators=(",", ":")), stamp=STAMP)
        body, _wb, _st = ms.payload()
        self.assertIn('"none"', body)
        _q, _wb, stubs = ms.query({"op": "view"}, "player2")
        self.assertGreater(stubs, 0, "the query is sent to TTS")

    def test_r4_handlers_take_the_order_tts_shipped(self):
        """(round 4, F-E) after each load every handler TTS shipped an order number for carries that number here (the
        same fire order as TTS), and the snapshot ships an order at all."""
        fx = fixture()
        ms = session()
        checked = 0
        for r in fx:
            got = ms.load(r["text"], stamp=STAMP)
            self.assertTrue(got["ok"], got)
            f = ms.L.eval(
                b"""function()
                local order = AgentSnapshot._last and AgentSnapshot._last.vals["~order"]
                if type(order) ~= "table" then return -1, "no order shipped" end
                local n = 0
                for ev, list in pairs(order) do
                    local want, used = {}, {}
                    for _, rr in ipairs(list) do
                        want[rr.s] = want[rr.s] or {}
                        table.insert(want[rr.s], rr.q)
                    end
                    local mine = {}
                    for _, h in ipairs(Events._handlers[ev] or {}) do mine[#mine + 1] = h end
                    table.sort(mine, function(a, b) return a.seq < b.seq end)
                    for _, h in ipairs(mine) do
                        local w = want[h.source_id]
                        if w then
                            used[h.source_id] = (used[h.source_id] or 0) + 1
                            local q = w[used[h.source_id]]
                            if q and h.seq ~= q then return -1, ev .. " " .. tostring(h.source_id) end
                            n = n + 1
                        end
                    end
                end
                return n, ""
            end"""
            )
            n, why = f()
            self.assertGreaterEqual(n, 0, why)
            checked += n
        self.assertGreater(checked, 10, "handlers checked")

    def test_caches_start_as_at_boot_on_every_load(self):
        """The unshipped caches are the boot values again at each load (one kept from the last decision's builds
        answers differently; Bot._last_eval must keep its boot fields: an empty table broke the evaluator)."""
        fx = [x for x in fixture() if x["type"] == "action_choose_action"]
        ms = session()
        ms.load(fx[0]["text"], stamp=STAMP)
        ms.payload()
        ms.L.execute(b"Bot._eval_cache = { stale = true } Bot._last_eval = { profiles = 99, cache_hits = 7 }")
        ms.load(fx[1]["text"], stamp=STAMP)
        probe = ms.L.eval(
            b"function() return tostring(next(Bot._eval_cache) == nil) .. ' ' .. tostring(Bot._last_eval.profiles)"
            b" .. ' ' .. tostring(Bot._last_eval.cache_hits) end"
        )
        self.assertEqual(probe().decode(), "true 0 0")

    def test_memory_over_100_loads(self):
        """review B M3: a load does not keep anything of the last one (the mock's frames, the decoded state)."""
        r = next(x for x in fixture() if x["type"] == "action_choose_action")
        ms = session()
        ms.load(r["text"], stamp=STAMP)
        # (security review) collectgarbage is not in the sandbox: the host's own, handed over by the boot
        mem = ms.lua_memory_kb
        for _ in range(10):
            ms.load(r["text"], stamp=STAMP)
        base = mem()
        for _ in range(100):
            ms.load(r["text"], stamp=STAMP)
        grown = mem() - base
        self.assertLess(grown, 0.1 * base, f"{grown:.0f} KB more after 100 loads (of {base:.0f})")

    def test_unreadable_snapshot_is_told_in_fixed_words(self):
        ms = session()
        r = ms.load(
            '{"v":2,"code":"' + STAMP + '","roots":{"x":' + json.dumps(MARKER) + "}",
            stamp=STAMP,
        )
        self.assertFalse(r["ok"])
        self.assertNotIn(MARKER, json.dumps(r))


@unittest.skipUnless(MP.available(), "lupa is not installed")
class TestAdapterSnapshot(unittest.TestCase):
    def setUp(self):
        self.lines = []
        self.ad = HttpAdapter(
            poll_hold_s=0.05,
            query_timeout_s=0.5,
            log=self.lines.append,
            mirror=session,
            mirror_stamp=STAMP,
        )
        self.ad.token = "tok"
        self.H = {
            "Content-Type": "application/json",
            "Authorization": "Bearer tok",
            "Host": "127.0.0.1:8766",
        }
        self.replies = []

    def call(self, route, body):
        raw = body if isinstance(body, bytes) else json.dumps(body).encode()
        code, rep = self.ad.handle(route, self.H, raw)
        self.replies.append(json.dumps(rep))
        return code, rep

    def hello(self, stamp=STAMP):
        return self.call(
            "/hello",
            {"game_id": "g123456", "seat": "player2", "protocol": 1, "stamp": stamp},
        )

    def snapshot(self, r, text=None):
        body = (
            '{"game_id":"g123456","id":'
            + str(r["id"])
            + ',"gen":'
            + str(r["gen"])
            + ',"serial":7,"protocol":1,"snapshot":'
            + (text or r["text"])
            + "}"
        )
        return self.call("/snapshot", body.encode())

    def test_hello_handshake(self):
        code, rep = self.hello()
        self.assertEqual(code, 200)
        self.assertEqual(rep["mirror"], {"stamp": STAMP})
        self.assertTrue(self.ad.mirror_on)
        code, rep = self.hello(stamp="0000000000000000")
        # (round 3) another code: the mod is told (it prints one chat line), the bridge logs one line, once
        self.assertEqual(rep["mirror"], {"stamp": STAMP, "mismatch": True})
        self.assertFalse(self.ad.mirror_on)
        said = [x for x in self.lines if "other game code" in x]
        self.assertEqual(len(said), 1)
        self.hello(stamp="0000000000000000")
        self.assertEqual(len([x for x in self.lines if "other game code" in x]), 1, "once for the same stamp")
        self.assertNotIn("0000000000000000" + "x", " ".join(self.lines))

    def test_round3_body_of_another_generation_is_a_fallback(self):
        """(round 3, a round-2 surviving mutation) a body the mirror built for another generation is never shown."""
        self.hello()
        r = next(x for x in fixture() if x["type"] == "action_choose_action")
        body = (
            '{"game_id":"g123456","id":'
            + str(r["id"])
            + ',"gen":'
            + str(r["gen"] + 1)
            + ',"serial":7,"protocol":1,"snapshot":'
            + r["text"]
            + "}"
        )
        code, rep = self.call("/snapshot", body.encode())
        self.assertEqual(code, 200)
        self.assertFalse(rep["ok"])
        self.assertTrue(rep.get("fallback"))
        self.assertIsNone(self.ad.mirror_id)

    def test_round3_mirror_boots_from_the_stamped_bytes(self):
        """(round 3) the stamp covers the host and the mock too, and a session boots from the bytes read once."""
        stamp, src = MP.sources()
        names = [n for n, _ in src]
        self.assertIn("scripts/agent_bridge/mirror_host.lua", names)
        self.assertIn("spec/tts_mock.lua", names)
        self.assertEqual(stamp, MP.code_stamp())
        bl = MP._build_lua()
        lua_dir = os.path.join(ROOT, "lua")
        self.assertEqual(stamp, bl.code_stamp(lua_dir, bl.read_build_order(os.path.join(lua_dir, "_build_order.txt"))))
        # a change on disk after the read changes nothing the mirror boots (the cache is the bytes)
        self.assertIs(MP.sources()[1], src)

    def test_mirrored_decision_and_queries(self):
        self.hello()
        fx = fixture()
        r = (
            next(x for x in fx if x["type"] == "action_choose_action")
            if any(x["type"] == "action_choose_action" for x in fx)
            else fx[-1]
        )
        replay_before(self.ad.mirror, r)
        code, rep = self.snapshot(r)
        self.assertEqual(code, 200)
        self.assertTrue(rep["ok"], rep)
        d = self.ad.decision(timeout_s=0.5)
        want = json.loads(r["payload"])
        want.pop("events", None)
        got = {k: v for k, v in d.items() if k in want}
        self.assertEqual(got, want)
        # a query is the mirror's: nothing goes to the mod
        v = self.ad.view()
        self.assertEqual(v, json.loads(r["view"])["view"])
        self.assertEqual(list(self.ad.outbox), [])
        self.assertEqual(self.ad.stats["mirror_queries"], 1)
        # the write-back (if the query wrote any) rides on the next poll reply: an object, named by the decision id
        # and the mod's capture serial
        owed = list(self.ad.wb_out)
        code, rep = self.call("/poll", {"game_id": "g123456", "last_id": r["id"]})
        if owed:
            self.assertEqual(rep.get("writebacks"), owed)
            for w in owed:
                self.assertEqual((w["id"], w["serial"]), (r["id"], 7))
                self.assertEqual(w["wb"]["v"], 4)
                self.assertIsInstance(w["wb"]["seq"], int)
        self.assertEqual(self.ad.wb_out, [])

    def test_warm_view_is_the_view_on_demand(self):
        """E2: the view built right after the body is served as the agent's first view, and is the same text."""
        import time

        self.hello()
        r = next(x for x in fixture() if x["type"] == "action_choose_action")
        self.snapshot(r)
        for _ in range(200):
            if self.ad.mirror_warm is not None:
                break
            time.sleep(0.05)
        self.assertIsNotNone(self.ad.mirror_warm, "the warm view was built")
        v = self.ad.view()
        self.assertEqual(self.ad.stats["mirror_warm_hits"], 1)
        self.assertEqual(v, json.loads(r["view"])["view"])
        # another query first: the warm one is dropped, the view is built on demand (the same text)
        self.ad.query("threats")
        self.assertIsNone(self.ad.mirror_warm)
        self.assertEqual(self.ad.view(), v)

    def test_decision_from_the_mod_ends_the_mirrors_decision(self):
        """A /decision the mod built itself: the mirror holds nothing for it, its queries go to the mod."""
        self.hello()
        r = next(x for x in fixture() if x["type"] == "action_choose_action")
        self.snapshot(r)
        self.assertEqual(self.ad.mirror_id, r["id"])
        body = json.loads(r["payload"])
        body["game_id"] = "g123456"
        self.call("/decision", body)
        self.assertIsNone(self.ad.mirror_id)
        self.assertIsNone(self.ad._mirror_ask({"op": "view"}))

    def test_query_only_for_the_open_decision(self):
        """The mirror answers only for the decision it holds: another decision open on the bridge goes to the mod."""
        self.hello()
        fx = [x for x in fixture() if x["type"] == "action_choose_action"]
        self.snapshot(fx[0])
        self.assertIsNotNone(self.ad._mirror_ask({"op": "view"}))
        with self.ad.cv:
            self.ad.cur = dict(self.ad.cur, id=fx[0]["id"] + 1000)
        self.assertIsNone(self.ad._mirror_ask({"op": "view"}))
        # (round 3, group 3 d) and with the mirror on, such a query is never sent to TTS: a fixed sentence
        n0 = len(self.ad.outbox)
        got = self.ad._ask({"op": "view"})
        self.assertTrue(got.get("unavailable"), got)
        self.assertEqual(len(self.ad.outbox), n0, "nothing was queued for the mod")
        self.assertEqual(self.ad.stats.get("queries_unavailable"), 1)

    def test_resumed_hello_keeps_the_owed_writebacks(self):
        self.hello()
        self.ad.wb_out = [{"id": 1, "serial": 2, "wb": {"v": 3, "set": []}}]
        self.hello()  # the same game: a resumed link
        self.assertEqual(len(self.ad.wb_out), 1)
        # a new pairing for another game: nothing of the old one is owed
        self.ad.fresh_pair = True
        self.call("/hello", {"game_id": "g999999", "seat": "player2", "protocol": 1, "stamp": STAMP})
        self.assertEqual(self.ad.wb_out, [])

    def test_body_of_another_decision_falls_back(self):
        """The envelope names the decision the mod posted: a body for another id is never shown as it."""
        self.hello()
        r = next(x for x in fixture() if x["type"] == "action_choose_action")
        wrong = dict(r, id=r["id"] + 5)
        code, rep = self.snapshot(wrong, r["text"])
        self.assertEqual((code, rep.get("fallback")), (200, True), rep)
        self.assertIsNone(self.ad.mirror_id)

    def test_every_failure_is_a_200_fallback(self):
        """An exception inside the build, a malformed snapshot: 200 and a fallback, never an error status."""
        self.hello()
        code, rep = self.call("/snapshot", b'{"game_id":"g123456","id":1,"gen":1,"snapshot":[1,2]}')
        self.assertEqual((code, rep["fallback"]), (200, True))

        class Boom(MP.MirrorSession):
            def payload_rows(self):
                raise RuntimeError("boom")

        self.ad.mirror = Boom(root=ROOT, runtime="52", world="botmatch", det="1")
        code, rep = self.snapshot(fixture()[0])
        self.assertEqual((code, rep["fallback"]), (200, True))
        self.assertNotIn("boom", json.dumps(rep))

    def test_fallback_words(self):
        self.hello()
        r = fixture()[0]
        stale = r["text"].replace('"code":"' + STAMP + '"', '"code":"ffffffffffffffff"', 1)
        code, rep = self.snapshot(r, stale)
        self.assertEqual(code, 200)
        # (round 5, REVIEW5A G-C: the refusal carries its reason code; the mod shows its own words for it)
        self.assertEqual(rep, {"ok": False, "fallback": True, "why": "stale code", "code": "stale_code"})
        self.assertIsNone(self.ad.cur)
        self.assertEqual(self.ad.stats["fallbacks"], 1)

    def test_stub_falls_back(self):
        """A build that called a closure of the live engine (a stub) is refused: the mod builds that decision."""

        class Stubbing(MP.MirrorSession):
            def payload_rows(self):
                self.L.execute(
                    b"local real = AgentView.payload "
                    b"AgentView.payload = function(p) pcall(AgentSnapshot.closure_stub) return real(p) end"
                )
                return super().payload_rows()

        self.ad.mirror_factory = lambda: Stubbing(root=ROOT, runtime="52", world="botmatch", det="1")
        self.hello()
        code, rep = self.snapshot(fixture()[0])
        self.assertEqual(
            rep,
            {
                "ok": False,
                "fallback": True,
                "why": "this decision needs the live engine",
                "code": "needs_engine",  # (round 5, G-C)
                # (REVIEW3B m5) a refusal of this decision, not counted toward the cap that turns the mirror off
                "decision": True,
            },
        )
        self.assertIsNone(self.ad.cur)

    def test_mirror_off_falls_back(self):
        self.hello(stamp="0000000000000000")
        code, rep = self.snapshot(fixture()[0])
        self.assertEqual((code, rep["fallback"]), (200, True))

    def test_body_bounds(self):
        self.hello()
        big = b'{"game_id":"g123456","snapshot":"' + b"x" * (MAX_SNAPSHOT_BODY + 1) + b'"}'
        self.assertEqual(self.call("/snapshot", big)[0], 413)
        mid = b'{"game_id":"g123456","snapshot":{},"pad":"' + b"x" * (MAX_MOD_BODY + 10) + b'"}'
        self.assertNotEqual(
            self.call("/snapshot", mid)[0],
            413,
            "a snapshot may be bigger than a decision body",
        )
        dec = b'{"game_id":"g123456","pad":"' + b"x" * (MAX_MOD_BODY + 10) + b'"}'
        self.assertEqual(self.call("/decision", dec)[0], 413)

    def test_privacy(self):
        """The snapshot is found nowhere: replies, log lines, adapter fields, the decision and query the agent gets."""
        self.hello()
        fx = fixture()
        for r in fx:
            self.snapshot(r, plant(r["text"]))
            d = self.ad.decision(timeout_s=0.2)
            self.assertNotIn(MARKER, json.dumps(d))
            self.assertNotIn(MARKER, json.dumps(self.ad.view()))
            self.assertNotIn(MARKER, json.dumps(self.ad.query("threats")))
            self.call("/poll", {"game_id": "g123456", "last_id": r["id"]})
        # a malformed one: refused in fixed words
        self.call(
            "/snapshot",
            ('{"game_id":"g123456","id":1,"gen":1,"snapshot":{"x":"' + MARKER + '"}}').encode(),
        )
        self.call(
            "/snapshot",
            ('{"game_id":"g123456","id":1,"gen":1,"snapshot":"' + MARKER + '"}').encode(),
        )
        for s in self.replies + self.lines + self.ad.notices():
            self.assertNotIn(MARKER, s)

        def walk(x, depth=0):
            if depth > 8:
                return
            if isinstance(x, str):
                self.assertNotIn(MARKER, x)
            elif isinstance(x, dict):
                for k, v in x.items():
                    walk(k, depth + 1)
                    walk(v, depth + 1)
            elif isinstance(x, list | tuple | set) or type(x).__name__ == "deque":
                for v in x:
                    walk(v, depth + 1)

        fields = {k: v for k, v in vars(self.ad).items() if k not in ("mirror", "mirror_factory", "cv", "log")}
        walk(fields)

    def test_snapshot_never_kept_on_the_adapter(self):
        """Static: the route keeps its snapshot in locals only (no `self.<x> = snap|text|body`)."""
        import inspect

        src = inspect.getsource(HttpAdapter._r_snapshot)
        for name in ("snap", "text", "body"):
            self.assertNotRegex(src, r"self\.\w+\s*=\s*" + name + r"\b")


@unittest.skipUnless(
    MP.available() and os.environ.get("AGENT_BRIDGE_CONSOLE") == "1",
    "probe game: set AGENT_BRIDGE_CONSOLE=1 (needs lupa)",
)
class TestModLinkMirror(unittest.TestCase):
    """The mod's own link Lua (scripts/agent_bridge/modlink_host.lua, with the snapshot module and the bridge's stamp)
    over real HTTP to the session's adapter: the bodies and queries come from the mirror, the write-backs reach the
    mod, a scripted pilot plays two rounds through the link."""

    def test_two_rounds_through_the_mirror(self):
        from modlink_probe import ModLinkProbe, Pilot

        probe = ModLinkProbe(seed=3, mirror=True)
        try:
            probe.start()
            probe.pair()
            pilot = Pilot(probe.call, max_round=2).run()
            ad = probe.adapter
            link = probe.eval(
                "return { mirror = AgentLink.mirror, mirrored = AgentLink.stats.mirrored, "
                "fallbacks = AgentLink.stats.mirror_fallbacks, writebacks = AgentLink.stats.writebacks, "
                "dropped = AgentLink.stats.wb_dropped, errors = AgentLink.stats.errors, round = State.round }"
            )
        finally:
            probe.stop()
        self.assertTrue(link["mirror"], link)
        self.assertGreater(ad.stats["mirrored"], 10, ad.stats)
        self.assertGreater(ad.stats["mirror_queries"], 0, ad.stats)
        self.assertGreater(link["writebacks"], 0, link)
        self.assertEqual(link["errors"], 0, link)
        self.assertGreaterEqual(link["round"], 2, link)
        self.assertTrue(pilot.rows, "the pilot played")
        self.assertTrue(any(r["ok"] for r in pilot.rows))


@unittest.skipUnless(MP.available(), "lupa is not installed")
class TestReview3B(unittest.TestCase):
    """REVIEW3B: the bridge half of B1 (a rebuilt decision is shown, answers to it carry its revision) and the M2
    cover (each line had no regression cover: a wrong-value mutation survived)."""

    def setUp(self):
        self.lines = []
        self.ad = HttpAdapter(
            poll_hold_s=0.05, query_timeout_s=0.5, log=self.lines.append, mirror=session, mirror_stamp=STAMP
        )
        self.ad.token = "tok"
        self.H = {"Content-Type": "application/json", "Authorization": "Bearer tok", "Host": "127.0.0.1:8766"}

    def call(self, route, body):
        raw = body if isinstance(body, bytes) else json.dumps(body).encode()
        return self.ad.handle(route, self.H, raw)

    def hello(self):
        return self.call("/hello", {"game_id": "g123456", "seat": "player2", "protocol": 1, "stamp": STAMP})

    def dec(self, did=5, gen=1, **extra):
        d = {"game_id": "g123456", "status": "decision", "id": did, "gen": gen, "options": [{"code": "1"}]}
        d.update(extra)
        return self.call("/decision", d)

    # (round 4, F-A) test_b1_rebuilt_decision_is_news_and_answers_carry_its_revision and
    # test_b1_answer_to_the_body_read_before_a_rebuild_is_stale are deleted with the rebuild (the mod never rebuilds
    # rows the bridge showed: the built-in bot takes that decision; tests/test_r4.py covers /decided_by_bot)

    def test_m2_mirror_id_named_before_the_accept(self):
        self.hello()
        rec = next(x for x in fixture() if x["type"] == "action_choose_action")
        seen = {}
        real = self.ad._accept_decision_locked

        def spy(d):
            seen["mirror_id"] = self.ad.mirror_id
            return real(d)

        self.ad._accept_decision_locked = spy
        body = (
            '{"game_id":"g123456","id":'
            + str(rec["id"])
            + ',"gen":'
            + str(rec["gen"])
            + ',"serial":7,"protocol":1,"snapshot":'
            + rec["text"]
            + "}"
        )
        code, rep = self.call("/snapshot", body.encode())
        self.assertTrue(rep.get("ok"), rep)
        self.assertEqual(seen.get("mirror_id"), rec["id"])

    def test_m4_query_budget_holds_under_luajit(self):
        """REVIEW3B m4: under LuaJIT a count hook never fires in compiled code: the query runs with the JIT off."""
        try:
            from lupa import luajit21  # noqa: F401
        except Exception:
            self.skipTest("no LuaJIT in lupa")
        import time as _t

        rec = next(x for x in fixture() if x["type"] == "action_choose_action")
        ms = MP.MirrorSession(root=ROOT, runtime="jit21", world="botmatch", det="1")
        ms.load(rec["text"], stamp=STAMP)
        ms.payload()
        ms.L.execute(
            b"Mirror.QUERY_BUDGET_S = 0.3 _G.__zz_q = AgentView.query "
            b"AgentView.query = function() local n = 0 while true do n = n + 1 end end"
        )
        t0 = _t.monotonic()
        res, wb, _ = ms.query({"op": "view"}, "player2")
        took = _t.monotonic() - t0
        ms.L.execute(b"AgentView.query = _G.__zz_q")
        self.assertIn("took more than", res)
        self.assertIsNone(wb)
        self.assertLess(took, 5.0, "the budget held")

    def test_g4_default_runtime_and_its_switch(self):
        import os as _os

        old = _os.environ.get("AGENT_BRIDGE_MIRROR_LUA")
        try:
            _os.environ["AGENT_BRIDGE_MIRROR_LUA"] = "52"
            self.assertEqual(MP.default_runtime(), "52")
            _os.environ["AGENT_BRIDGE_MIRROR_LUA"] = ""
            self.assertIn(MP.default_runtime(), ("jit21", "52"))
        finally:
            if old is None:
                _os.environ.pop("AGENT_BRIDGE_MIRROR_LUA", None)
            else:
                _os.environ["AGENT_BRIDGE_MIRROR_LUA"] = old

    def test_m2_slow_build_logged_at_60_s(self):
        self.assertEqual(self.ad.mirror_build_log_s, 60.0)

    def test_m2_timed_out_query_has_no_writeback_and_is_rolled_back(self):
        rec = next(x for x in fixture() if x["type"] == "action_choose_action")
        ms = session()
        ms.load(rec["text"], stamp=STAMP)
        ms.payload()
        ms.L.execute(
            b"Mirror.QUERY_BUDGET_S = 0.05 "
            b"_G.__zz_real_query = AgentView.query "
            b"AgentView.query = function() AgentView.log_mark = 424242 local n = 0 while true do n = n + 1 end end"
        )
        before = ms.L.eval(b"AgentView.log_mark")
        res, wb, stubs = ms.query({"op": "view"}, "player2")
        ms.L.execute(b"AgentView.query = _G.__zz_real_query")
        self.assertIn("took more than", res)
        self.assertIsNone(wb, "a timed-out query returns no write-back")
        self.assertEqual(stubs, 0)
        self.assertEqual(ms.L.eval(b"AgentView.log_mark"), before, "its half-made changes are taken back")


if __name__ == "__main__":
    unittest.main()
