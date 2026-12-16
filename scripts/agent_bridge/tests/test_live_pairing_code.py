"""Live test 2026-12-07 (Windows, the owner): the model called wait_for_turn right after start_mod_game, so the chat
never showed the pairing code. The start reply now says to write the code in the chat first, and the MCP server
answers the first wait_for_turn of an unpaired code at once with the code instead of waiting.

    python -m unittest scripts.agent_bridge.tests.test_live_pairing_code -v
"""

from __future__ import annotations

import io
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import mcp_server  # noqa: E402
from session import Session  # noqa: E402


def call(srv, out, name, args=None):
    out.seek(0)
    out.truncate()
    srv.handle({"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": name, "arguments": args or {}}})
    return json.loads(out.getvalue().splitlines()[-1])["result"]["content"][0]["text"]


class TestPairingCodeIsShown(unittest.TestCase):
    def setUp(self):
        self.out = io.StringIO()
        self.srv = mcp_server.Server(out=self.out)
        self.srv.session = Session(workdir=tempfile.mkdtemp(prefix="agent_bridge_pair_"))
        self.start = self.srv.session.start_mod_game(port=0, mirror=None, log=lambda m: None)
        self.ad = self.srv.session.core.adapter

    def tearDown(self):
        self.srv.session.core.stop()

    def test_the_start_reply_says_to_write_the_code_first(self):
        self.assertIn("PAIRING CODE " + self.ad.pairing.code, self.start)
        self.assertIn("FIRST write the pairing code to the player in your chat reply", self.start)
        # AMENDED 2026-12-16 (owner): the model waits for the pairing in the same turn; the player does not have to
        # come back to the chat. The first wait's bounce (below) still covers a model that skips writing the code.
        self.assertIn("THEN, in the same turn, call wait_for_turn", self.start)
        self.assertNotIn("end your turn", self.start)
        self.assertLess(self.start.index("FIRST write"), self.start.index("THEN, in the same turn"))

    def test_the_bounce_says_to_write_the_code_and_wait_again_in_the_same_turn(self):
        text = call(self.srv, self.out, "wait_for_turn", {"timeout_s": 30})
        self.assertIn("call wait_for_turn again in this same turn", text)
        self.assertNotIn("end your turn", text)

    def test_a_wait_that_ends_unpaired_says_to_wait_again_while_the_code_is_good(self):
        call(self.srv, self.out, "wait_for_turn", {"timeout_s": 30})
        text = call(self.srv, self.out, "wait_for_turn", {"timeout_s": 0.3})
        self.assertIn("not paired yet", text)
        self.assertIn("STATUS: waiting for the player to type the pairing code; call wait_for_turn again", text)
        self.assertNotIn("the opponent is playing", text)
        self.assertNotIn("end your turn", text)

    def test_a_wait_that_ends_after_the_code_expired_says_to_stop_and_ask(self):
        call(self.srv, self.out, "wait_for_turn", {"timeout_s": 30})
        self.ad.pairing.issued_at -= self.ad.pairing.ttl_s + 1
        text = call(self.srv, self.out, "wait_for_turn", {"timeout_s": 0.3})
        self.assertIn("no pairing code is live", text)
        self.assertIn("end your turn and ask the player", text)
        self.assertIn("STATUS: not paired and no live code", text)
        self.assertNotIn("call wait_for_turn again", text)

    def test_a_wait_returns_as_soon_as_the_player_pairs(self):
        import threading
        import time

        call(self.srv, self.out, "wait_for_turn", {"timeout_s": 30})  # the bounce
        got = {}

        def waiter():
            t = time.monotonic()
            got["text"] = call(self.srv, self.out, "wait_for_turn", {"timeout_s": 20})
            got["s"] = time.monotonic() - t

        th = threading.Thread(target=waiter)
        th.start()
        time.sleep(0.5)
        status, reply = self.ad._pair({"code": self.ad.pairing.code})
        self.assertEqual(200, status, reply)
        self.assertIsNotNone(self.ad.token)
        th.join(25)
        self.assertFalse(th.is_alive(), "the wait ended")
        self.assertLess(got["s"], 5, "the wait ends when the player pairs, not at its timeout")
        self.assertIn("PAIRED: the player typed the code", got["text"])
        self.assertIn("STATUS: paired, the game has not started; call wait_for_turn again", got["text"])
        self.assertNotIn("end your turn", got["text"])
        # and the next wait waits for the game, it does not return at once again
        t = time.monotonic()
        text = call(self.srv, self.out, "wait_for_turn", {"timeout_s": 1.5})
        self.assertGreater(time.monotonic() - t, 1.0)
        self.assertIn("PAIRED", text)

    def test_the_first_wait_of_an_unpaired_code_returns_the_code_at_once(self):
        text = call(self.srv, self.out, "wait_for_turn", {"timeout_s": 30})
        self.assertTrue(text.startswith("NOT PAIRED YET"), text[:200])
        self.assertIn("PAIRING CODE " + self.ad.pairing.code, text)

    def test_the_second_wait_of_the_same_code_waits_as_before(self):
        call(self.srv, self.out, "wait_for_turn", {"timeout_s": 30})
        text = call(self.srv, self.out, "wait_for_turn", {"timeout_s": 0.3})
        self.assertNotIn("NOT PAIRED YET", text)

    def test_a_fresh_code_is_shown_again(self):
        call(self.srv, self.out, "wait_for_turn", {"timeout_s": 30})
        call(self.srv, self.out, "pair")
        text = call(self.srv, self.out, "wait_for_turn", {"timeout_s": 30})
        self.assertIn("PAIRING CODE " + self.ad.pairing.code, text)

    def test_a_paired_game_is_never_bounced(self):
        self.ad.token, self.ad.game_id = "t", "g"
        self.assertIsNone(self.srv.unshown_code())

    def test_a_console_game_is_never_bounced(self):
        self.srv.session.core.stop()
        self.srv.session.core = None
        self.assertIsNone(self.srv.unshown_code())
        self.srv.session.core = type("C", (), {"adapter": object(), "stop": lambda self: None})()
        self.assertIsNone(self.srv.unshown_code())


if __name__ == "__main__":
    unittest.main()
