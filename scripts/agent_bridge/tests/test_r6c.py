"""S178 round 6, part three: the P1 probe game's loop at terrain placement (bridge side).

With the mirror on, a refused answer reaches the bridge as two signals in a fixed order on the mod's one post lane:
its /delivered (ok=false) first, in the tick the engine refused it, and the re-sent decision's /snapshot frames later
(the capture runs over frames). The agent is told the refusal by the first; when it answers again before the second
arrives, that re-send (the refusal it was already told) must not be read as the outcome of the NEW answer. P1: the
answer '1!' got the earlier answer's "placement check refuses (7.3,12)" back while the mod still held '1!' parked,
the agent answered again, and the game looped (902 replies against the control's 69).

With the mirror off the order is the other way round (the /decision re-send is posted inside the engine's refusal,
before /delivered): there the re-send IS the outcome, as before.

    python -m unittest scripts/agent_bridge/tests/test_r6c.py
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

from http_adapter import HttpAdapter  # noqa: E402
from test_r4 import STAMP  # noqa: E402
from test_sd import mod_echo  # noqa: E402

REASON_A = "the engine's placement check refuses (7.3,12): overlaps deployment zone; nothing was sent"


class RefusalMirror:
    """A mirror whose next body is set by the test (a first send, a refusal's re-send, the next decision)."""

    def __init__(self):
        self.body = {"status": "decision", "id": 3, "gen": 1, "options": [{"code": "1", "label": "terrain at 7,12"}]}

    def load(self, text, stamp=None):
        return {"ok": True, "terrain": None}

    def payload_rows(self):
        return json.dumps(self.body), None, 0, None

    def query(self, req, seat):
        return '{"ok":true}', None, 0

    def close_decision(self):
        pass


class Base(unittest.TestCase):
    mirror = True

    def setUp(self):
        self.fm = RefusalMirror()
        kw = {"mirror": (lambda: self.fm), "mirror_stamp": STAMP} if self.mirror else {"mirror": None}
        self.ad = HttpAdapter(poll_hold_s=0.05, query_timeout_s=0.3, log=lambda _l: None, **kw)
        self.ad.token = "tok"
        self.H = {"Content-Type": "application/json", "Authorization": "Bearer tok", "Host": "127.0.0.1:8766"}
        self.serial = 3
        hello = {"game_id": "g123456", "seat": "player2", "protocol": 1, "serial": 1}
        if self.mirror:
            hello["stamp"] = STAMP
        self.call("/hello", hello)

    def call(self, route, body):
        memo = self.__dict__.setdefault("memo", {})
        if isinstance(body, dict):
            body = mod_echo(memo, route, body)
            # (round 7, L-B) the mod names its VM on every post once a hello named one (self.vm, set by a test)
            if getattr(self, "vm", None) and "vm" not in body and route != "/hello":
                body = dict(body, vm=self.vm)
        raw = body if isinstance(body, bytes) else json.dumps(body).encode()
        st, r = self.ad.handle(route, self.H, raw)
        if isinstance(body, dict):
            mod_echo(memo, route, body, r)
        return st, r

    def post(self, did=3, refused=False, refusals=None, reason=None, events=None, answer_seq=None):
        """The mod posts decision `did` (a /snapshot the mirror builds, or the mod's own /decision). (round 7, K-C)
        `answer_seq`: the number of the answer a refused re-send refuses (None: a body without it, the count rule)."""
        body = {"status": "decision", "id": did, "gen": 1, "options": [{"code": "1", "label": "terrain at 7,12"}]}
        if refused:
            body.update(refused=True, reason=reason, refusals=refusals)
            if answer_seq is not None:
                body["answer_seq"] = answer_seq
        if events:
            body["events"] = events
        self.serial += 1
        if self.mirror:
            self.fm.body = body
            raw = '{"game_id":"g123456","id":%d,"gen":1,"serial":%d,"protocol":1,"snapshot":{"v":4}}' % (
                did,
                self.serial,
            )
            return self.call("/snapshot", raw.encode())
        return self.call("/decision", dict(body, game_id="g123456", protocol=1, serial=self.serial))

    def delivered(self, ok, reason=None, refusals=None, did=3, seq=None, vm=None):
        body = {"game_id": "g123456", "id": did, "ok": ok, "protocol": 1}
        if seq is not None:
            body.update(seq=seq, gen=1)
        if vm is not None:
            body["vm"] = vm
        if reason is not None:
            body["reason"] = reason
        if refusals is not None:
            body["refusals"] = refusals
        return self.call("/delivered", body)

    def read(self):
        with self.ad.cv:
            return self.ad._decision_locked()

    def answer(self, did=3, **kw):
        """The agent's answer in its own thread (it waits for the outcome); returns (thread, out) once it is served."""
        out = {}
        t = threading.Thread(target=lambda: out.update(r=self.ad.answer(did, timeout_s=3.0, **kw)), daemon=True)
        t.start()
        for _ in range(300):
            code, item = self.call("/poll", {"game_id": "g123456", "protocol": 1})
            if item.get("kind") == "answer":
                return t, out, item
            time.sleep(0.005)
        self.fail("the answer never reached a poll reply")


class TestMirrorRefusalReSendIsNotTheNextAnswersOutcome(Base):
    def test_p1_the_told_refusals_re_send_is_not_the_new_answers_refusal(self):
        self.post()
        self.read()
        # answer A (a typed point): the engine refuses it; /delivered first (mirror order)
        t, out, _ = self.answer(value={"destination": [7.3, 1.1, 12], "yaw": 90})
        self.delivered(False, REASON_A, refusals=1)
        t.join(3)
        self.assertTrue(out["r"].get("refused"), out)
        self.assertEqual(out["r"].get("reason"), REASON_A)
        # answer B ('1!'), sent before the refusal's re-send reaches the bridge (the mod parks it behind that re-send)
        t, out, item = self.answer(code="1")
        self.assertEqual(item.get("code"), "1")
        code, rep = self.post(refused=True, refusals=1, reason=REASON_A)  # A's re-send, frames after A's /delivered
        self.assertTrue(rep.get("ok"), rep)
        time.sleep(0.2)
        self.assertNotIn(
            "r", out, "the re-send of the refusal the agent was told was read as the outcome of its NEW answer"
        )
        # the mod shows the re-send, then delivers B: accepted, and the next decision comes
        self.delivered(True)
        self.post(did=4)
        t.join(3)
        r = out.get("r") or {}
        self.assertFalse(r.get("refused"), r)
        self.assertEqual((r.get("next") or {}).get("id"), 4, r)

    def test_p1b_a_new_refusal_of_the_new_answer_is_still_told(self):
        """B itself refused (its own /delivered, a count past the one told): told, with B's reason."""
        self.post()
        self.read()
        t, out, _ = self.answer(value={"destination": [7.3, 1.1, 12], "yaw": 90})
        self.delivered(False, REASON_A, refusals=1)
        t.join(3)
        t, out, _ = self.answer(code="1")
        self.post(refused=True, refusals=1, reason=REASON_A)
        self.delivered(False, "no such option", refusals=2)
        t.join(3)
        r = out.get("r") or {}
        self.assertTrue(r.get("refused"), r)
        self.assertEqual(r.get("reason"), "no such option")

    def test_p1e_the_told_re_sends_events_are_kept_for_the_new_answers_reply(self):
        """Not news as a refusal, but its events are: they reach the reply to B."""
        self.post()
        self.read()
        t, out, _ = self.answer(value={"destination": [7.3, 1.1, 12], "yaw": 90})
        self.delivered(False, REASON_A, refusals=1)
        t.join(3)
        t, out, _ = self.answer(code="1")
        self.post(refused=True, refusals=1, reason=REASON_A, events=["Red: a line between the two posts"])
        self.delivered(True)
        self.post(did=4)
        t.join(3)
        r = out.get("r") or {}
        self.assertIn("Red: a line between the two posts", r.get("events") or [], r)

    def test_p1f_a_told_count_of_another_link_epoch_is_not_this_ones(self):
        """A hello (a new epoch) between the ack and the re-send: the re-send is news (V2's own epoch rule)."""
        self.post()
        self.read()
        t, out, _ = self.answer(value={"destination": [7.3, 1.1, 12], "yaw": 90})
        self.delivered(False, REASON_A, refusals=1)
        t.join(3)
        with self.ad.cv:
            # (S178 round 7, K-C / C8: refusals_told is a map keyed (epoch, id, gen))
            ((key, n),) = self.ad.refusals_told.items()
            self.ad.refusals_told = {(key[0] - 1, key[1], key[2]): n}
        posts = self.ad.posts
        t, out, _ = self.answer(code="1")
        self.post(refused=True, refusals=1, reason=REASON_A)
        t.join(3)
        self.assertEqual(self.ad.posts, posts + 1, "a count told on another epoch suppressed this one's re-send")

    def test_p1c_a_re_send_while_no_answer_is_out_is_news_as_before(self):
        """The agent has not answered again: the re-send replaces the open decision (it reads the re-sent body)."""
        self.post()
        self.read()
        t, out, _ = self.answer(value={"destination": [7.3, 1.1, 12], "yaw": 90})
        self.delivered(False, REASON_A, refusals=1)
        t.join(3)
        posts = self.ad.posts
        self.post(refused=True, refusals=1, reason=REASON_A)
        self.assertEqual(self.ad.posts, posts + 1)
        self.assertTrue(self.ad.cur.get("refused"))


class TestMirrorOffRefusalIsTheOutcome(Base):
    mirror = False

    def test_p1d_mirror_off_the_re_send_comes_first_and_is_the_answers_refusal(self):
        """The control's order: the /decision re-send inside the refusal, then /delivered: the re-send is the
        outcome (unchanged), for the first refusal and for a second one."""
        self.post()
        self.read()
        t, out, _ = self.answer(value={"destination": [7.3, 1.1, 12], "yaw": 90})
        self.post(refused=True, refusals=1, reason=REASON_A)
        t.join(3)
        self.assertTrue(out["r"].get("refused"), out)
        self.assertEqual(out["r"].get("reason"), REASON_A)
        self.delivered(False, REASON_A, refusals=1)
        self.read()
        t, out, _ = self.answer(code="1")
        self.post(refused=True, refusals=2, reason="no such option")
        t.join(3)
        r = out.get("r") or {}
        self.assertTrue(r.get("refused"), r)
        self.assertEqual(r.get("reason"), "no such option")


if __name__ == "__main__":
    unittest.main()
