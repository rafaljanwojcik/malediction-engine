"""Stage 2 S-D follow-ups: the MCP tools for a TTS mod game (start_mod_game, pair), how Core renders each end the
mod can report (a switch to the built-in bot, an end in TTS, a game over with and without a result, a new game
replacing the old one), and the handbook's mod-game section.

    python -m unittest scripts/agent_bridge/tests/test_sd2.py -v
"""

from __future__ import annotations

import contextlib
import io
import json
import sys
import threading
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import http_adapter  # noqa: E402
from core import Core, handbook_text  # noqa: E402
from http_adapter import HttpAdapter, ModServer  # noqa: E402
from test_sd import FakeMod, code_of  # noqa: E402

VIEW = {
    "round": 2,
    "phase": "action",
    "me": {"seat": "player2", "mastery": 3, "echo": 4, "deck": 20},
    "opp": {"seat": "player1", "mastery": 1, "echo": 5, "hand_size": 4, "deck": 21},
    "units": [{"id": "M1", "name": "Boneclaw Raider", "hp": 12, "max_hp": 12, "x": 0, "z": 0, "mine": True}],
}


def menu(i):
    return {
        "status": "decision",
        "id": i,
        "seat": "player2",
        "type": "action_choose_action",
        "unit": "M1",
        "options": [{"code": "1", "label": "end the activation", "kind": "end"}],
    }


class Stub:
    """A GameAdapter that hands out scripted decisions; `game_id` stands for the mod adapter's connected game."""

    def __init__(self, items):
        self.items = list(items)
        self.game_id = "gA001"

    def decision(self, timeout_s=50.0):
        return self.items.pop(0) if self.items else {"status": "waiting"}

    def view(self, active=None, full=False):
        return dict(VIEW)

    def query(self, op, **kw):
        return {}

    def answer(self, *a, **kw):
        return {"next": {"status": "waiting"}}

    def stop(self):
        pass


SWITCHED = {
    "status": "over",
    "winner": None,
    "reason": "the player switched player2 to the built-in bot (Normal) after 2:10; the game goes on without you. "
    "Call stop.",
    "switched": True,
}
ENDED_IN_TTS = {
    "status": "over",
    "winner": None,
    "reason": "the player ended the agent game in TTS. Call stop.",
    "switched": True,
}


class TestEndsRender(unittest.TestCase):
    def core(self):
        c = Core(Stub([]))
        c.seat = "player2"
        return c

    def test_a_switch_to_the_bot_is_not_a_draw(self):
        c = self.core()
        line = c._decision_text(dict(SWITCHED))
        self.assertNotIn("DRAW", line)
        self.assertNotIn("YOU WON", line)
        self.assertNotIn("YOU LOST", line)
        self.assertIn("GAME OVER FOR YOU", line, "a pilot loop that stops on 'GAME OVER' still stops")
        self.assertIn("no result", line)
        self.assertIn("switched player2 to the built-in bot (Normal) after 2:10", line)
        self.assertEqual(c._seat_result(dict(SWITCHED))["outcome"], "none")

    def test_an_end_in_tts_says_what_happened(self):
        c = self.core()
        line = c._decision_text(dict(ENDED_IN_TTS))
        self.assertNotIn("DRAW", line)
        self.assertNotIn("built-in bot", line)
        self.assertIn("ended the agent game in TTS", line)
        self.assertEqual(c._seat_result(dict(ENDED_IN_TTS))["outcome"], "none")

    def test_a_game_over_from_the_mod_names_the_winner(self):
        c = self.core()
        over = {"status": "over", "winner": "player1", "reason": "mastery", "round": 6, "mastery": {"player1": 50}}
        self.assertIn("GAME OVER: YOU LOST (winner player1, mastery, round 6", c._decision_text(over))
        self.assertIn("GAME OVER: YOU WON", c._decision_text(dict(over, winner="player2")))
        self.assertIn("GAME OVER: DRAW", c._decision_text(dict(over, winner="draw")))

    def test_a_game_over_with_no_result_claims_none(self):
        c = self.core()
        over = {"status": "over", "winner": None, "reason": None, "round": 6, "mastery": None}
        line = c._decision_text(over)
        self.assertNotIn("DRAW", line)
        self.assertIn("result was not reported", line)
        self.assertEqual(c._seat_result(dict(over))["outcome"], "unknown")

    def test_a_decision_after_the_end_is_a_new_game_shown_in_full(self):
        c = Core(Stub([menu(1), dict(SWITCHED), menu(1)]))
        self.assertIn("UNITS (", c.wait_for_turn(1))
        self.assertIn("GAME OVER FOR YOU", c.wait_for_turn(1))
        out = c.wait_for_turn(1)
        self.assertIn("UNITS (", out, "the new game's first view is a full one")
        self.assertIsNone(c.over)

    def test_another_game_id_is_a_new_game_shown_in_full(self):
        ad = Stub([menu(1), menu(2), menu(1)])
        c = Core(ad)
        self.assertIn("UNITS (", c.wait_for_turn(1))
        self.assertNotIn("UNITS (", c.wait_for_turn(1), "the same game: changes only")
        ad.game_id = "gB002"
        self.assertIn("UNITS (", c.wait_for_turn(1))


class TestEndsOverHttp(unittest.TestCase):
    """The real HttpAdapter and a fake of the mod: each end, as the agent's next reply shows it."""

    def setUp(self):
        from session import Session

        self.s = Session(workdir=None)
        self.s.cfg = {}
        self.ad = HttpAdapter(poll_hold_s=0.3, query_timeout_s=3.0, log=lambda m: None)
        self.srv = ModServer(self.ad, port=0)
        self.ad.start()
        self.s.core = Core(self.ad)
        self.mod = FakeMod(self.srv.port)
        self.mod.pair(code_of(self.ad))
        self.stop = False
        self.loop = threading.Thread(target=self.run_mod, daemon=True)
        self.loop.start()

    def run_mod(self):
        while not self.stop:
            try:
                st, item = self.mod.poll()
            except OSError:
                return
            if st != 200:
                continue
            if item.get("kind") == "query":
                res = {"view": VIEW} if item["req"]["op"] == "view" else {"error": "not in this fake"}
                self.mod.post("/query_result", {"game_id": self.mod.game_id, "qid": item["qid"], "result": res})

    def tearDown(self):
        self.stop = True
        self.ad.stop()
        self.loop.join(5)

    def test_switched(self):
        self.mod.decision(i=3)
        # S180: the number counts the decisions SHOWN to this seat: the mod's id 3 is this bridge's first, #1
        self.assertIn("DECISION #1", self.s.call("wait_for_turn", {"timeout_s": 2}))
        self.mod.post("/bye", {"game_id": self.mod.game_id, "reason": "switched", "waited_s": 95})
        out = self.s.call("wait_for_turn", {"timeout_s": 2})
        self.assertIn("NOTICE: SWITCHED:", out)
        self.assertIn("GAME OVER FOR YOU", out)
        self.assertNotIn("DRAW", out)
        self.assertEqual(self.s.core.summary()["over"]["outcome"], "none")
        # act after the switch says the game is over, and claims nothing either
        out = self.s.call("act", {"plan": ["end"]})
        self.assertNotIn("DRAW", out)

    def test_game_over_with_the_mods_result(self):
        self.mod.decision(i=1)
        self.s.call("wait_for_turn", {"timeout_s": 2})
        res = {"winner": "player2", "reason": "mastery", "round": 6, "mastery": {"player1": 30, "player2": 41}}
        self.mod.post("/bye", {"game_id": self.mod.game_id, "reason": "over", "result": res})
        out = self.s.call("wait_for_turn", {"timeout_s": 2})
        self.assertIn("GAME OVER: YOU WON (winner player2, mastery, round 6", out)

    def test_a_new_pairing_and_game_replaces_the_old_one_shown_in_full(self):
        self.mod.decision(i=4)
        self.assertIn("UNITS (", self.s.call("wait_for_turn", {"timeout_s": 2}))
        self.s.call("pair")
        self.mod.game_id = "gNEW5678"
        self.mod.pair(code_of(self.ad))
        self.mod.decision(i=1)
        out = self.s.call("wait_for_turn", {"timeout_s": 2})
        self.assertIn("NEW game replaced", out)
        self.assertIn("UNITS (", out, "a new game's first view is a full one")

    def test_a_new_game_after_the_bye_reaches_the_agent(self):
        """Fix round B2: a /hello with a new game id after a /bye clears the old end (it was a known bug)."""
        self.mod.post("/bye", {"game_id": self.mod.game_id, "reason": "over", "result": {"winner": "player1"}})
        self.s.call("wait_for_turn", {"timeout_s": 1})
        self.s.call("pair")
        self.mod.game_id = "gNEXT999"
        self.mod.pair(code_of(self.ad))
        self.mod.decision(i=1)
        self.assertIn("DECISION #1", self.s.call("wait_for_turn", {"timeout_s": 2}))


class McpHarness:
    """The MCP server in-process, its mod port moved off 8766 (port 0: any free one)."""

    def __init__(self):
        import mcp_server

        self.out = io.StringIO()
        self.srv = mcp_server.Server(out=self.out)
        self.n = 0
        self._port = http_adapter.MOD_PORT
        http_adapter.MOD_PORT = 0

    def request(self, method, params=None):
        self.n += 1
        before = len(self.out.getvalue())
        with contextlib.redirect_stderr(io.StringIO()):
            self.srv.handle({"jsonrpc": "2.0", "id": self.n, "method": method, "params": params or {}})
        return json.loads(self.out.getvalue()[before:].strip().splitlines()[-1])

    def call(self, name, args=None):
        r = self.request("tools/call", {"name": name, "arguments": args or {}})["result"]
        return r["content"][0]["text"], r["isError"]

    def close(self):
        http_adapter.MOD_PORT = self._port
        if self.srv.session.core is not None:
            self.srv.session.core.stop()


class TestMcpModTools(unittest.TestCase):
    def setUp(self):
        self.h = McpHarness()

    def tearDown(self):
        self.h.close()

    def test_the_tools_are_listed_with_short_descriptions(self):
        tools = {t["name"]: t for t in self.h.request("tools/list")["result"]["tools"]}
        for name in ("start_mod_game", "pair"):
            self.assertIn(name, tools)
            self.assertLessEqual(len(tools[name]["description"]), 200, name)
            self.assertEqual(tools[name]["inputSchema"].get("additionalProperties"), False)

    def test_pair_before_a_game_says_what_to_call(self):
        text, err = self.h.call("pair")
        self.assertIn("start_mod_game", text)

    def test_start_then_pair_then_the_mod_connects(self):
        text, err = self.h.call("start_mod_game")
        self.assertFalse(err, text)
        ad = self.h.srv.session.core.adapter
        self.assertIsInstance(ad, HttpAdapter)
        self.assertIn("PAIRING CODE " + code_of(ad), text)
        first = code_of(ad)
        text, err = self.h.call("pair")
        self.assertFalse(err, text)
        self.assertIn("PAIRING CODE " + code_of(ad), text)
        self.assertNotEqual(code_of(ad), None)
        # the code it shows pairs the mod, over real HTTP. (connector setup) FakeMod names no code stamp, which a real
        # bridge refuses (the mirror is required: test_mod_source.py); this test is about the MCP tools
        ad.require_mirror = False
        mod = FakeMod(ad.server.port)
        self.assertTrue(mod.pair(code_of(ad))["ok"])
        self.assertIsNotNone(first)
        mod.post("/bye", {"game_id": mod.game_id, "reason": "switched", "waited_s": 91})
        text, err = self.h.call("wait_for_turn", {"timeout_s": 1})
        self.assertIn("GAME OVER FOR YOU", text)
        self.assertNotIn("DRAW", text)

    def test_start_mod_game_takes_no_arguments(self):
        text, err = self.h.call("start_mod_game", {"port": 1234})
        self.assertTrue(err)
        self.assertIsNone(self.h.srv.session.core)


class TestHandbook(unittest.TestCase):
    def test_the_mod_game_section(self):
        hb = handbook_text()
        sec = hb.split("## Live TTS games")[1].split("\n## ")[0]
        for needle in ("6-digit", "`pair`", "NOTICE", "90 s", "TTS chat", "narrat", "hand"):
            self.assertIn(needle, sec, needle)
        self.assertLess(len(sec), 2200, "kept tight")


if __name__ == "__main__":
    unittest.main()
