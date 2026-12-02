"""S178 round 5 (bridge side): the live findings of LIVE04 that the bridge owns.

L1: the reason a decision went to the built-in bot (the mod's `detail`) reaches the bridge's log and the trail, never
the agent's text. L4: after the mod's bot took a decision the agent had answered, the answer's reply is the bot
sentence and the NEXT decision (built from the state after the bot's action), never the stale one re-opened; and a
move plan line of a step that was not carried out never reaches the agent's events. L6: a typed value the bridge
cannot work out right now never claims a game fact ("no legal move").

    python -m unittest scripts/agent_bridge/tests/test_r5.py
"""

from __future__ import annotations

import json
import os
import sys
import threading
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
sys.path.insert(0, HERE)

import test_r4  # noqa: E402
from core import Core  # noqa: E402
from http_adapter import HttpAdapter  # noqa: E402
from test_core import Fake, menu  # noqa: E402
from test_r4 import STAMP, FakeMirror  # noqa: E402

BOT = "this decision was taken by the built-in bot: a write-back was refused; read the next one"


class R5Bridge(unittest.TestCase):
    def setUp(self):
        self.fm = FakeMirror()
        self.lines = []
        self.trail = []
        self.ad = HttpAdapter(
            poll_hold_s=0.05,
            query_timeout_s=0.3,
            log=self.lines.append,
            mirror=lambda: self.fm,
            mirror_stamp=STAMP,
        )
        self.ad.trail = lambda kind, args, reply: self.trail.append((kind, args, reply))
        self.ad.token = "tok"
        self.H = {"Content-Type": "application/json", "Authorization": "Bearer tok", "Host": "127.0.0.1:8766"}

    def call(self, route, body):
        raw = body if isinstance(body, bytes) else json.dumps(body).encode()
        return self.ad.handle(route, self.H, raw)

    def hello(self, serial=1):
        return self.call(
            "/hello", {"game_id": "g123456", "seat": "player2", "protocol": 1, "stamp": STAMP, "serial": serial}
        )

    def snapshot(self, did=5, gen=1, serial=7):
        body = '{"game_id":"g123456","id":%d,"gen":%d,"serial":%d,"protocol":1,"snapshot":{"v":4}}' % (did, gen, serial)
        return self.call("/snapshot", body.encode())

    def test_gb_a_new_generation_of_a_bot_taken_id_is_answerable_and_a_hello_clears_the_memory(self):
        """(G-B cover) decision 5 gen 1 taken by the bot; the mod sends decision 5 again as gen 2 on the same link:
        its answer reaches the mod. A hello empties the memory (no growth across links)."""
        self.hello()
        self.snapshot(serial=7)
        self.call("/decided_by_bot", {"game_id": "g123456", "id": 5, "gen": 1, "reason": "x"})
        self.fm.id, self.fm.gen = 5, 2
        code, rep = self.snapshot(did=5, gen=2, serial=8)
        self.assertTrue(rep.get("ok"), rep)
        with self.ad.cv:
            self.ad._decision_locked()
        out = {}
        t = threading.Thread(target=lambda: out.update(r=self.ad.answer(5, code="1", timeout_s=0.3)))
        t.start()
        sent = None
        for _ in range(100):
            if self.ad.outbox:
                sent = dict(self.ad.outbox[0])
                break
            time.sleep(0.01)
        t.join(2)
        self.assertIsNotNone(sent, out.get("r"))
        self.assertTrue(self.ad.bot_decided)
        self.hello()
        self.assertEqual(self.ad.bot_decided, {})

    def test_l1_the_refusal_detail_is_logged_and_trailed_not_told_to_the_agent(self):
        self.hello()
        self.snapshot(serial=7)
        self.call(
            "/decided_by_bot",
            {
                "game_id": "g123456",
                "id": 5,
                "gen": 1,
                "reason": "a write-back was refused",
                "detail": "a write-back applied already (or older than one applied)",
            },
        )
        self.assertTrue(any("older than one applied" in x for x in self.lines), self.lines)
        self.assertTrue(
            any(k == "decided_by_bot" and "older than one applied" in json.dumps(a) for k, a, _r in self.trail),
            self.trail,
        )
        r = self.ad.answer(5, code="1", timeout_s=0.1)
        self.assertNotIn("older", r.get("error", ""), "the agent reads the plain sentence only")

    def test_he_dh_a_handover_resets_the_mirrors_plans_and_an_unseen_build_is_rolled_back(self):
        """(REVIEW5B H-E, H-D) /decided_by_bot -> the mirror's after_handover; a late build -> its rollback."""
        calls = []
        self.fm.after_handover = lambda: calls.append("handover")
        self.fm.rollback_build = lambda: calls.append("rollback")
        self.hello()
        self.snapshot(serial=7)
        self.call("/decided_by_bot", {"game_id": "g123456", "id": 5, "gen": 1, "reason": "x"})
        self.assertIn("handover", calls)
        self.ad.mirror_loaded = 7
        self.ad._close_own(7)
        self.assertIn("rollback", calls)
        calls.clear()
        self.ad._close_own(8)  # another build's serial: never closed here
        self.assertNotIn("rollback", calls)

    def test_l4_a_parked_answer_refused_by_the_bots_handover_is_not_the_stale_decision_reopened(self):
        """live04 #19: the answer went out, the mod's bot took the decision (/decided_by_bot, then /delivered
        ok=false): the answer's reply re-opened the stale decision #19 ("ap left 2") although the bot had moved."""
        self.hello()
        self.snapshot(serial=7)
        with self.ad.cv:
            self.ad._decision_locked()
        out = {}
        t = threading.Thread(target=lambda: out.update(r=self.ad.answer(5, value={"destination": [1, 1.1, 2]})))
        t.start()
        time.sleep(0.1)
        self.call("/decided_by_bot", {"game_id": "g123456", "id": 5, "gen": 1, "reason": "a write-back was refused"})
        self.call(
            "/delivered",
            {
                "game_id": "g123456",
                "id": 5,
                # (S178 round 7, K-C) the mod echoes the answer's generation and the bridge's sequence number
                "gen": 1,
                "seq": self.ad.aseq,
                "ok": False,
                "reason": "this decision was taken by the built-in bot: a write-back was refused; read the next one",
            },
        )
        t.join(5)
        r = out["r"]
        self.assertTrue(r.get("bot_decided"), r)
        self.assertNotEqual((r.get("next") or {}).get("id"), 5, "never the stale decision")
        self.assertFalse(self.ad.cur_open and self.ad.cur.get("id") == 5, "the stale decision is not open again")


class R5Core(unittest.TestCase):
    """The agent-side half of L4 and L6 (core.py over a scripted adapter)."""

    TOWARD = {"x": 3.0, "z": 4.0, "moved": 4.5, "left": 2.0, "path_left": 4.5, "goal_now": 9.0, "goal_after": 4.5}

    def test_l4_a_move_plan_line_of_a_step_the_bot_took_is_dropped_and_the_next_decision_shown(self):
        def took(dec, code, value, ad):
            if value is not None:
                # the mod's bot took the decision; the bridge's answer: the sentence, then the NEXT decision
                return {"error": BOT, "bot_decided": True, "events": [], "next": menu(7, ap=1)}
            return None

        ad = Fake([menu(1), menu(7, ap=1)], took)
        ad.query_reply["toward"] = dict(self.TOWARD)
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["move toward E1", "end"])
        self.assertIn("taken by the built-in bot", out)
        self.assertNotIn("(move plan:", out, "a plan line of a step that was not carried out")
        # S180: the number counts the decisions SHOWN to this seat: the next one shown is #2 (never the game side's 7)
        self.assertIn("DECISION #2", out, "the next decision, built after the bot's action")
        self.assertNotIn("DECISION #1 ", out)
        self.assertNotIn("(move plan:", " | ".join(str(e) for e in core.events))

    def test_l4_a_refused_move_drops_its_plan_line_too(self):
        def refuse(dec, code, value, ad):
            if value is not None:
                return {"delivered": "move", "refused": True, "reason": "Invalid move: blocked", "next": menu(1)}
            return None

        ad = Fake([menu(1)], refuse)
        ad.query_reply["toward"] = dict(self.TOWARD)
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["move toward E1"])
        self.assertIn("REFUSED", out)
        self.assertNotIn("(move plan:", out)

    def test_l6_an_unavailable_query_claims_no_game_fact(self):
        ad = Fake([menu(1)])
        ad.query_reply["toward"] = {
            "error": HttpAdapter.UNAVAILABLE,
            "unavailable": True,
        }
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["move toward E1"])
        self.assertNotIn("no legal move", out)
        self.assertIn("nothing was sent", out)
        self.assertEqual(ad.answers, [])


class Rev5A(unittest.TestCase):
    """REVIEW5A z1, z2 (ported; each asserts the safe outcome). The round-4 set-up, not its tests."""

    setUp = test_r4.R4.setUp
    call = test_r4.R4.call
    hello = test_r4.R4.hello
    snapshot = test_r4.R4.snapshot

    def _answer_async(self, did):
        out = {}
        t = threading.Thread(target=lambda: out.update(r=self.ad.answer(did, code="1", timeout_s=0.3)))
        t.start()
        for _ in range(100):
            if self.ad.outbox or "r" in out:
                break
            time.sleep(0.01)
        item = dict(self.ad.outbox[0]) if self.ad.outbox else None
        t.join(2)
        return out.get("r"), item

    def test_z1_bot_decided_id_from_before_a_reload_never_blocks_a_new_decision_of_that_id(self):
        """Decision 5 (gen 1) was taken by the bot; the player loads an earlier save of the same game (resumed hello;
        the mod's ids continue from the save's seq, a new generation): the NEW decision 5 (gen 2) must be answerable."""
        self.hello()
        self.call("/decided_by_bot", {"game_id": "g123456", "id": 5, "gen": 1, "reason": "rows refused"})
        self.hello(serial=1)
        self.fm.id, self.fm.gen = 5, 2
        code, rep = self.snapshot(did=5, gen=2, serial=2)
        self.assertTrue(rep.get("ok"), rep)
        with self.ad.cv:
            self.ad._decision_locked()
        r, item = self._answer_async(5)
        self.assertIsNotNone(item, f"the agent's answer to the live decision 5 (gen 2) never reached the mod: {r!r}")

    def test_z2_bot_decided_from_a_previous_game_never_reaches_the_next_game(self):
        """A new game (new game id after a bye and a fresh pairing) whose ids restart (a fresh mod load)."""
        self.hello()
        self.call("/decided_by_bot", {"game_id": "g123456", "id": 5, "gen": 1, "reason": "rows refused"})
        self.call("/bye", {"game_id": "g123456", "reason": "over"})
        self.ad.fresh_pair = True
        self.call("/hello", {"game_id": "g999999", "seat": "player2", "protocol": 1, "stamp": STAMP, "serial": 1})
        self.fm.id, self.fm.gen = 5, 1
        body = '{"game_id":"g999999","id":5,"gen":1,"serial":2,"protocol":1,"snapshot":{"v":4}}'
        code, rep = self.call("/snapshot", body.encode())
        self.assertTrue(rep.get("ok"), rep)
        with self.ad.cv:
            self.ad._decision_locked()
        r, item = self._answer_async(5)
        self.assertIsNotNone(item, f"game 2's decision 5 is refused with game 1's bot sentence: {r!r}")


if __name__ == "__main__":
    unittest.main()
