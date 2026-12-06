"""Stage 2 S-D, the verifier round (docs/progress/phase_4f.md section 7): a finished or switched agent game loaded again
from a save goes on, a re-sent /decision never re-opens an answered one, and (amended after live_setup_g1) an answer
not confirmed by a call's timeout stays out instead of being re-opened.

    python -m unittest scripts/agent_bridge/tests/test_sd3.py -v
"""

from __future__ import annotations

import sys
import threading
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from http_adapter import HttpAdapter  # noqa: E402
from test_sd import FakeClock, call, code_of, decision  # noqa: E402


class Base(unittest.TestCase):
    def setUp(self):
        self.clk = FakeClock()
        self.ad = HttpAdapter(clock=self.clk, poll_hold_s=0.05, query_timeout_s=0.05, log=lambda s: None)
        self.ad.new_code()
        self.ad.notices()

    def pair(self, gid="gA001"):
        """A fresh pairing (the player typed the code), then the mod's hello."""
        if not self.ad.pairing.live():
            self.ad.new_code()
        st, r = call(self.ad, "/pair", {"code": code_of(self.ad)})
        self.assertEqual(st, 200, r)
        self.tok = r["token"]
        return self.hello(gid)

    def hello(self, gid="gA001"):
        st, r = call(self.ad, "/hello", {"game_id": gid, "seat": "player2"}, token=self.tok)
        self.assertEqual(st, 200, r)
        self.gid = gid
        return r

    def post(self, route, body):
        return call(self.ad, route, dict(body, game_id=self.gid), token=self.tok)

    def poll(self):
        return self.post("/poll", {})[1]

    def answer_in_thread(self, *a, **kw):
        out = {}

        def run():
            out["r"] = self.ad.answer(*a, **kw)

        t = threading.Thread(target=run, daemon=True)
        t.start()
        return t, out

    def wait_outbox(self):
        for _ in range(200):
            if self.ad.outbox:
                return
            time.sleep(0.01)
        self.fail("nothing queued")

    def answered(self, i, gen=1):
        """Decision i read and answered; the answer handed to a poll and confirmed by the mod."""
        d = self.ad.decision(0.05)
        self.assertEqual((d["id"], d["gen"]), (i, gen))
        t, out = self.answer_in_thread(i, code="1", timeout_s=3)
        self.wait_outbox()
        self.assertEqual(self.poll()["kind"], "answer")
        self.post("/delivered", {"id": i, "ok": True})
        return t, out


# V1 -----------------------------------------------------------------------
class TestRewindAfterTheEnd(Base):
    def test_a_save_from_before_the_end_goes_on_after_a_fresh_pairing(self):
        self.pair()
        self.post("/decision", decision(i=3, gen=2))
        self.ad.decision(0.05)
        self.post("/bye", {"reason": "over", "result": {"winner": "player1"}})
        self.assertEqual(self.ad.decision(0.05)["status"], "over")
        # the player loads a mid-game save of the same game and pairs again
        self.ad.new_code()
        self.pair()
        self.assertEqual(self.ad.decision(0.05), {"status": "waiting"}, "the old end is gone")
        self.post("/decision", decision(i=4, gen=3))
        d = self.ad.decision(0.05)
        self.assertEqual((d["status"], d["id"]), ("decision", 4))
        t, out = self.answer_in_thread(4, code="1", timeout_s=3)
        self.wait_outbox()
        self.assertEqual(self.poll()["kind"], "answer", "the answer goes to the mod")
        self.post("/delivered", {"id": 4, "ok": True})
        self.post("/decision", decision(i=5, gen=3))
        t.join(5)
        self.assertEqual(out["r"]["next"]["id"], 5)

    def test_a_save_from_before_a_switch_goes_on_after_a_fresh_pairing(self):
        self.pair()
        self.post("/decision", decision(i=3))
        self.post("/bye", {"reason": "switched", "waited_s": 95})
        self.assertTrue(self.ad.decision(0.05).get("switched"))
        self.ad.new_code()
        self.pair()
        self.post("/decision", decision(i=3, gen=2))
        d = self.ad.decision(0.05)
        self.assertEqual((d["status"], d["id"], d["gen"]), ("decision", 3, 2))
        self.assertNotIn("error", self.ad.answer(3, code="1", timeout_s=0.05))

    def test_a_reloaded_finished_game_ends_again_on_its_own_bye(self):
        # the mod's pump re-sends the end of a finished game after its hello (AL._game_over on a fresh VM)
        self.pair()
        self.post("/bye", {"reason": "over", "result": {"winner": "player2"}})
        self.ad.new_code()
        self.pair()
        self.post("/bye", {"reason": "over", "result": {"winner": "player2"}})
        d = self.ad.decision(0.05)
        self.assertEqual((d["status"], d["winner"]), ("over", "player2"))

    def test_a_decision_after_a_kept_end_clears_it(self):
        # a hello WITHOUT a fresh pairing keeps the end; the mod posts a decision only while its game is live
        self.pair()
        self.post("/bye", {"reason": "over", "result": {"winner": "player1"}})
        self.hello()
        self.assertEqual(self.ad.decision(0.05)["status"], "over", "a stale hello alone does not undo the end")
        self.post("/decision", decision(i=7, gen=2))
        d = self.ad.decision(0.05)
        self.assertEqual((d["status"], d["id"]), ("decision", 7))


# V2 -----------------------------------------------------------------------
class TestResentDecision(Base):
    def test_a_resent_decision_whose_answer_is_on_its_way_is_not_reopened(self):
        self.pair()
        self.post("/decision", decision(i=1))
        self.ad.decision(0.05)
        t, out = self.answer_in_thread(1, code="1", timeout_s=3)
        self.wait_outbox()
        self.post("/decision", decision(i=1))  # the mod's retry of a post that was processed
        self.assertFalse(self.ad.cur_open, "the answered decision stays answered")
        self.assertEqual(self.poll()["kind"], "answer")
        self.post("/delivered", {"id": 1, "ok": True})
        self.post("/decision", decision(i=2))
        t.join(5)
        self.assertEqual(out["r"]["next"]["id"], 2, "not the ghost of decision 1")

    def test_a_resent_decision_after_its_answer_was_confirmed_is_not_reopened(self):
        self.pair()
        self.post("/decision", decision(i=1))
        t, out = self.answered(1)
        self.post("/decision", decision(i=1))  # stall recovery re-sends the in-flight post
        self.assertFalse(self.ad.cur_open)
        t.join(5)
        self.assertEqual(self.ad.decision(0.05), {"status": "waiting"})

    def test_a_refusal_of_the_same_id_is_still_news(self):
        self.pair()
        self.post("/decision", decision(i=1))
        t, out = self.answered(1)
        self.post("/decision", decision(i=1, refused=True, reason="unchanged"))
        t.join(5)
        self.assertTrue(out["r"].get("refused"))
        self.assertEqual(out["r"]["next"]["id"], 1)

    def test_a_resent_decision_after_its_answer_was_refused_is_open_again(self):
        # the answer() call had returned (queued, not picked up); the mod refused it later and sends the decision again
        self.pair()
        self.post("/decision", decision(i=1))
        self.ad.decision(0.05)
        self.assertEqual(self.ad.answer(1, code="1", timeout_s=0.1)["next"], {"status": "waiting"})
        self.assertEqual(self.poll()["kind"], "answer")
        self.post("/delivered", {"id": 1, "ok": False, "reason": "not legal now"})
        self.post("/decision", decision(i=1))
        d = self.ad.decision(0.05)
        self.assertEqual((d.get("status"), d.get("id")), ("decision", 1))

    def test_a_new_generation_of_the_same_id_is_news(self):
        self.pair()
        self.post("/decision", decision(i=1))
        t, out = self.answered(1)
        self.post("/decision", decision(i=1, gen=2))
        t.join(5)
        self.assertEqual((out["r"]["next"]["id"], out["r"]["next"]["gen"]), (1, 2))

    def test_after_a_reload_the_same_decision_is_open_again(self):
        # a save from before the answer: a new link, the same (id, gen) posted again is the live decision
        self.pair()
        self.post("/decision", decision(i=1))
        t, _ = self.answered(1)
        t.join(5)
        self.ad.new_code()
        self.pair()
        self.post("/decision", decision(i=1))
        d = self.ad.decision(0.05)
        self.assertEqual((d.get("status"), d.get("id")), ("decision", 1))


# V3 -----------------------------------------------------------------------
class TestUnconfirmedAnswer(Base):
    def test_an_answer_unconfirmed_at_the_timeout_stays_out(self):
        """Amended after live_setup_g1 (fault 1): an answer handed to a poll and not confirmed by the call's deadline
        used to be re-opened as "not confirmed"; the mod was frozen or backgrounded, not lost, and the game had taken
        it. It stays out now: no error, a NOTICE, the decision not open again (a lost reply: test_live_g1)."""
        self.pair()
        self.post("/decision", decision(i=1))
        self.ad.decision(0.05)
        t, out = self.answer_in_thread(1, code="1", timeout_s=0.4)
        self.wait_outbox()
        self.poll()  # handed out; the mod then says nothing until the deadline
        t.join(5)
        r = out["r"]
        self.assertNotIn("error", r)
        self.assertIn("delivered", r)
        self.assertEqual(r["next"], {"status": "waiting"})
        self.assertTrue(any("not confirmed it yet" in s for s in self.ad.notices()))
        self.assertEqual(self.ad.decision(0.05), {"status": "waiting"})


# V4 -----------------------------------------------------------------------
class TestNewGameIsNotAReconnect(Base):
    """Through Core: a second game, or a rewind after the end, is a new game, not "RECONNECTED"."""

    def core(self):
        from core import Core

        c = Core(self.ad)
        c.act_wait_s = 0.05
        return c

    def test_a_second_game_after_the_end_is_not_a_reconnection(self):
        c = self.core()
        self.pair()
        self.post("/decision", decision(i=1))
        self.assertNotIn("RECONNECTED", c.wait_for_turn(0.2))
        self.post("/bye", {"reason": "over", "result": {"winner": "player1"}})
        c.wait_for_turn(0.2)
        self.ad.new_code()
        self.pair("gB002")
        self.post("/decision", decision(i=1))
        self.assertNotIn("RECONNECTED", c.wait_for_turn(0.2))

    def test_a_rewind_after_the_end_is_not_a_reconnection(self):
        c = self.core()
        self.pair()
        self.post("/decision", decision(i=1))
        c.wait_for_turn(0.2)
        self.post("/bye", {"reason": "over", "result": {"winner": "player1"}})
        c.wait_for_turn(0.2)
        self.ad.new_code()
        self.pair()
        self.post("/decision", decision(i=4, gen=3))
        self.assertNotIn("RECONNECTED", c.wait_for_turn(0.2))

    def test_a_reload_of_a_live_game_is_a_reconnection(self):
        c = self.core()
        self.pair()
        self.post("/decision", decision(i=1))
        c.wait_for_turn(0.2)
        self.ad.new_code()
        self.pair()
        self.post("/decision", decision(i=1, gen=2))
        self.assertIn("RECONNECTED", c.wait_for_turn(0.2))


if __name__ == "__main__":
    unittest.main()
