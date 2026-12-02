"""S178 round 7: an answer's acknowledgement and refusal belong to that answer only (bridge side).

REVIEW7B R1 (ported from the reviewer's tests/test_zz_rev7b.py, red before the fix): mirror off (and any mirror-on
re-send built in TTS: a `final` one), the mod posts a refused answer's /decision re-send FIRST and its /delivered
AFTER, a frame later; an agent that answered B meanwhile got A's late ack read as B's outcome (the ack was matched by
decision id only). K-C: every answer carries the bridge's sequence number (`seq` in the poll item); the mod echoes it
in its /delivered and in a re-send that refuses it (`answer_seq`); the bridge reads an ack or a refusal as an answer's
outcome only under that number (and the same link epoch, id and generation). The refusal-count rule stays as a second
line; refusals_told is a map keyed (epoch, id, gen) (C8), H3's two-item case below.

REVIEW7A z1..z5 (ported from tests/test_zz_rev7a.py; z1 red before the fix) and L-B: every post of another Lua VM than
the latest hello's is dropped (/delivered, /poll, /query_result, /decided_by_bot, /bye as well as /decision and
/snapshot).

    python -m unittest scripts/agent_bridge/tests/test_r7.py
"""

from __future__ import annotations

import os
import sys
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
sys.path.insert(0, HERE)

from test_r4 import STAMP  # noqa: E402
from test_r6c import REASON_A, Base  # noqa: E402


class TestR1LateAckOfAIsNotBsOutcome(Base):
    mirror = False

    def test_r1_mirror_off_a_late_ack_of_the_refused_answer_is_not_the_next_answers_refusal(self):
        self.post()
        self.read()
        t, out, item_a = self.answer(value={"destination": [7.3, 1.1, 12], "yaw": 90})
        seq_a = item_a.get("seq")
        self.assertIsInstance(seq_a, int, "the answer carries the bridge's sequence number")
        # the re-send, posted inside RM.refuse: it names the answer it refuses
        self.post(refused=True, refusals=1, reason=REASON_A, answer_seq=seq_a)
        t.join(3)
        self.assertTrue(out["r"].get("refused"), out)
        # the agent answers B at once; A's /delivered (sent from the /decision post's callback, a frame later)
        # arrives after B was queued: it names A's number
        t, out, item = self.answer(code="1")
        self.assertEqual(item.get("code"), "1")
        self.assertNotEqual(item.get("seq"), seq_a)
        self.delivered(False, REASON_A, refusals=1, seq=seq_a)
        time.sleep(0.3)
        self.assertNotIn(
            "r",
            out,
            "A's late /delivered was read as B's outcome: answer(B) returned "
            + repr(out.get("r", {}).get("reason"))
            + " while B is still on its way to the mod",
        )
        # B's own outcome: accepted, the next decision comes
        self.delivered(True)
        self.post(did=4)
        t.join(3)
        r = out.get("r") or {}
        self.assertFalse(r.get("refused"), r)
        self.assertEqual((r.get("next") or {}).get("id"), 4, r)

    def test_r1b_a_re_send_refusing_an_earlier_answer_is_not_the_new_answers_outcome(self):
        """The mirror-off order again, but A's re-send itself reaches the bridge after B was sent (a re-raise)."""
        self.post()
        self.read()
        t, out, item_a = self.answer(code="1")
        self.delivered(False, REASON_A, refusals=1)
        t.join(3)
        self.assertTrue(out["r"].get("refused"), out)
        t, out, _ = self.answer(code="1")
        self.post(refused=True, refusals=1, reason=REASON_A, answer_seq=item_a["seq"])
        time.sleep(0.2)
        self.assertNotIn("r", out, "a re-send refusing answer A was read as answer B's outcome")
        self.delivered(True)
        self.post(did=4)
        t.join(3)
        self.assertEqual(((out.get("r") or {}).get("next") or {}).get("id"), 4, out)

    def test_r1d_a_retried_re_send_of_an_earlier_refusal_is_not_news(self):
        """Mirror off: A refused by its re-send (the outcome), its late ack ignored (B is out), then the post lane's
        retry of that same re-send (answer_seq A, no count told for it): only the answer number tells it is A's."""
        self.post()
        self.read()
        t, out, item_a = self.answer(code="1")
        self.post(refused=True, refusals=1, reason=REASON_A, answer_seq=item_a["seq"])
        t.join(3)
        self.assertTrue(out["r"].get("refused"), out)
        t, out, _ = self.answer(code="1")
        self.delivered(False, REASON_A, refusals=1, seq=item_a["seq"])
        self.post(refused=True, refusals=1, reason=REASON_A, answer_seq=item_a["seq"])  # the retry
        time.sleep(0.2)
        self.assertNotIn("r", out, "a retry of answer A's re-send was read as answer B's outcome")
        self.delivered(True)
        self.post(did=4)
        t.join(3)
        self.assertEqual(((out.get("r") or {}).get("next") or {}).get("id"), 4, out)

    def test_r1c_a_re_send_refusing_the_answer_out_is_its_outcome(self):
        """Control: the same re-send naming the answer that is out IS its refusal (with its reason)."""
        self.post()
        self.read()
        t, out, item = self.answer(code="1")
        self.post(refused=True, refusals=1, reason="no such option", answer_seq=item["seq"])
        t.join(3)
        r = out.get("r") or {}
        self.assertTrue(r.get("refused"), r)
        self.assertEqual(r.get("reason"), "no such option")


class TestH3ToldCountsPerDecision(Base):
    """C8 / H3: the told counts are kept per (epoch, id, gen). Decision 3 told at 2; then decision 4 refused once (its
    own ack): 4's count is recorded although it is below 3's, so 4's re-send (count 1, a body WITHOUT answer_seq:
    the count rule alone) is not the outcome of the next answer."""

    def test_h3_a_second_decisions_told_refusal_is_not_news(self):
        self.post()
        self.read()
        t, out, _ = self.answer(code="1")
        self.delivered(False, REASON_A, refusals=2)
        t.join(3)
        self.post(did=4)
        self.read()
        t, out, _ = self.answer(code="1", did=4)
        self.delivered(False, "no such option", refusals=1, did=4)
        t.join(3)
        self.assertEqual((out.get("r") or {}).get("reason"), "no such option", out)
        with self.ad.cv:
            self.assertEqual({(1, 3, 1): 2, (1, 4, 1): 1}, self.ad.refusals_told, "one told count per (epoch, id, gen)")
        t, out, _ = self.answer(code="1", did=4)
        self.post(did=4, refused=True, refusals=1, reason="no such option")
        time.sleep(0.2)
        self.assertNotIn("r", out, "decision 4's told re-send was read as the outcome of the next answer")
        self.delivered(True, did=4)
        self.post(did=5)
        t.join(3)
        self.assertEqual(((out.get("r") or {}).get("next") or {}).get("id"), 5, out)

    def test_h3b_a_hello_clears_the_told_counts(self):
        self.post()
        self.read()
        t, out, _ = self.answer(code="1")
        self.delivered(False, REASON_A, refusals=1)
        t.join(3)
        with self.ad.cv:
            self.assertEqual(1, len(self.ad.refusals_told))
        self.call("/hello", {"game_id": "g123456", "seat": "player2", "protocol": 1, "serial": 40, "stamp": STAMP})
        with self.ad.cv:
            self.assertEqual({}, self.ad.refusals_told)


class TestH2NotRefusedReSend(Base):
    """H2 (REVIEW7B survivor): a re-send that is NOT a refusal (the mod's retry of a processed post) while the answer
    is out is not news AND its events are not kept twice -- even with a told count for that decision on record."""

    def test_h2_a_retry_with_a_count_is_not_a_told_refusal(self):
        self.post()
        self.read()
        t, out, _ = self.answer(code="1")
        self.delivered(False, REASON_A, refusals=1)
        t.join(3)
        t, out, _ = self.answer(code="1")
        body = {"status": "decision", "id": 3, "gen": 1, "refusals": 1, "events": ["Red: twice?"]}
        body["options"] = [{"code": "1", "label": "terrain at 7,12"}]
        self.serial += 1
        self.fm.body = body
        raw = '{"game_id":"g123456","id":3,"gen":1,"serial":%d,"protocol":1,"snapshot":{"v":4}}' % self.serial
        self.call("/snapshot", raw.encode())
        self.delivered(True)
        self.post(did=4)
        t.join(3)
        r = out.get("r") or {}
        self.assertEqual((r.get("next") or {}).get("id"), 4, r)
        self.assertNotIn("Red: twice?", r.get("events") or [], "a retry's events were kept (as a told refusal's)")


class TestVmOnEveryRoute(Base):
    """REVIEW7A z1 and L-B: the bridge drops any post whose VM token is not the latest hello's."""

    def hello(self, vm):
        body = {"game_id": "g123456", "seat": "player2", "protocol": 1, "serial": self.serial, "vm": vm, "stamp": STAMP}
        self.serial += 1
        self.vm = vm
        return self.call("/hello", body)

    def post_vm(self, vm, did=3):
        self.serial += 1
        self.fm.body = {
            "status": "decision",
            "id": did,
            "gen": 1,
            "options": [{"code": "1", "label": "terrain at 7,12"}],
        }
        raw = '{"game_id":"g123456","id":%d,"gen":1,"serial":%d,"vm":"%s","protocol":1,"snapshot":{"v":4}}' % (
            did,
            self.serial,
            vm,
        )
        return self.call("/snapshot", raw.encode())

    def test_z1_a_late_refusal_ack_of_the_old_vm_is_not_the_new_answers_outcome(self):
        self.hello("A")
        self.post_vm("A")
        self.read()
        t, out, item1 = self.answer(code="1")  # answer A1 to VM A; TTS reloads before it acks
        self.hello("B")  # the reloaded VM B: A1 is lost
        t.join(3)
        self.assertIn("reconnected", (out.get("r") or {}).get("error", ""), out)
        self.post_vm("B")  # VM B posts the decision again
        self.read()
        t, out, _ = self.answer(code="1")  # answer A2, on its way to VM B
        # the old VM's /delivered of A1 (refused, its count 1), as the old mod sends it (its VM, A1's number)
        self.delivered(False, REASON_A, refusals=1, seq=item1["seq"], vm="A")
        t.join(1.0)
        r = out.get("r") or {}
        self.assertFalse(r.get("refused"), f"the NEW answer was reported refused with the old VM reason: {r!r}")
        with self.ad.cv:
            self.assertEqual({}, self.ad.refusals_told, "the old VM's count was recorded")

    def test_lb_every_route_of_another_vm_is_dropped(self):
        self.hello("B")
        self.post_vm("B")
        self.read()
        t, out, item = self.answer(code="1")
        # the answer was handed to VM B's poll; a second answer waits in the outbox
        # an old VM's poll is never handed an item
        with self.ad.cv:
            self.ad.outbox.append({"kind": "answer", "id": 3, "gen": 1, "seq": 999, "code": "1"})
        code, rep = self.call("/poll", {"game_id": "g123456", "protocol": 1, "vm": "A"})
        self.assertEqual("idle", rep.get("kind"), rep)
        with self.ad.cv:
            self.assertEqual(1, len(self.ad.outbox), "an old VM's poll took an item")
            self.ad.outbox.clear()
        # an old VM's ack of this very answer (same number) is not its ack
        self.delivered(True, seq=item["seq"], vm="A")
        time.sleep(0.2)
        self.assertNotIn("r", out)
        # an old VM's bot notice, query result and bye are not read
        self.call("/decided_by_bot", {"game_id": "g123456", "id": 3, "gen": 1, "reason": "x", "vm": "A"})
        with self.ad.cv:
            self.assertEqual({}, self.ad.bot_decided)
        with self.ad.cv:
            self.ad.q_pending = {"k": (77, 0, 0)}
        self.call("/query_result", {"game_id": "g123456", "qid": 77, "result": {"x": 1}, "vm": "A"})
        with self.ad.cv:
            self.assertNotIn(77, self.ad.results)
            self.ad.q_pending = {}
        self.call("/bye", {"game_id": "g123456", "reason": "over", "result": {}, "vm": "A"})
        with self.ad.cv:
            self.assertIsNone(self.ad.over)
            self.assertEqual("g123456", self.ad.game_id)
        # the right VM's ack is read
        self.delivered(True, seq=item["seq"], vm="B")
        self.post_vm("B", did=4)
        t.join(3)
        self.assertEqual(((out.get("r") or {}).get("next") or {}).get("id"), 4, out)


class TestToldCountAndAnotherDecision(Base):
    """REVIEW7A covers z2..z5 (green on the round-6 tree)."""

    def test_z2_a_told_count_does_not_hide_a_new_decision(self):
        self.post()
        self.read()
        t, out, _ = self.answer(value={"destination": [7.3, 1.1, 12], "yaw": 90})
        self.delivered(False, REASON_A, refusals=2)
        t.join(3)
        t, out, _ = self.answer(code="1")
        # a refused post of ANOTHER decision id with a count below the told one: news (a re-raise is a new id)
        self.post(did=4, refused=True, refusals=1, reason="the engine refused it: Invalid move: exceeds speed")
        t.join(3)
        r = out.get("r") or {}
        self.assertEqual((r.get("next") or {}).get("id"), 4, r)
        self.assertTrue(r.get("refused"), r)

    def test_z3_an_ack_of_another_decision_is_not_this_answers(self):
        """The mod acks a dropped parked answer of an older decision (AL._drop_parked posts /delivered with that id)
        while the agent's answer to decision 3 is out: never read as decision 3's outcome."""
        self.post()
        self.read()
        t, out, _ = self.answer(code="1")
        self.delivered(False, "that decision is no longer open: read the current one", refusals=4, did=2)
        t.join(0.6)
        self.assertNotIn("r", out, f"an ack of decision 2 ended the answer to decision 3: {out!r}")
        with self.ad.cv:
            self.assertEqual({}, self.ad.refusals_told)
        self.delivered(True)
        self.post(did=4)
        t.join(3)
        self.assertEqual(((out.get("r") or {}).get("next") or {}).get("id"), 4, out)

    def test_z4_the_second_told_refusal_re_send_is_not_the_third_answers_outcome(self):
        """A refused (count 1), B refused (count 2, its own ack), C sent; B's re-send (count 2) arrives after C was
        sent: C's outcome is still to come (the told count is the LATEST ack's, not the first)."""
        self.post()
        self.read()
        t, out, _ = self.answer(value={"destination": [7.3, 1.1, 12], "yaw": 90})
        self.delivered(False, REASON_A, refusals=1)
        t.join(3)
        t, out, _ = self.answer(code="1")
        self.post(refused=True, refusals=1, reason=REASON_A)
        self.delivered(False, "no such option", refusals=2)
        t.join(3)
        self.assertEqual((out.get("r") or {}).get("reason"), "no such option", out)
        t, out, _ = self.answer(code="1")
        self.post(refused=True, refusals=2, reason="no such option")  # B's re-send, frames after B's ack
        time.sleep(0.2)
        self.assertNotIn("r", out, "B's told re-send was read as the outcome of C")
        self.delivered(True)
        self.post(did=4)
        t.join(3)
        self.assertEqual(((out.get("r") or {}).get("next") or {}).get("id"), 4, out)

    def test_z5_after_a_reconnect_the_same_decision_sent_again_is_news(self):
        """An answer lost by a hello (resume); the mod sends decision 3 again (same id and gen): the agent can read it
        (V2's 'not news' holds only on the answer's own link epoch)."""
        self.post()
        self.read()
        t, out, _ = self.answer(code="1")
        self.call("/hello", {"game_id": "g123456", "seat": "player2", "protocol": 1, "serial": 50, "stamp": STAMP})
        t.join(3)
        self.serial = 60
        self.post()
        with self.ad.cv:
            self.assertTrue(self.ad.cur_open, "the decision sent again after the reconnect is not open")


if __name__ == "__main__":
    unittest.main()
