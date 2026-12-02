"""S178 round 4 (bridge side): F-A (/decided_by_bot), F-B (only the mod's current capture is shown; a retry is
answered from its build), M-4 (one write-back per capture owed), and the review-4B repros r1, r2, r2b ported (each
asserts the safe outcome).

    python -m unittest scripts/agent_bridge/tests/test_r4.py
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

from http_adapter import HttpAdapter  # noqa: E402

STAMP = "a1b2c3d4e5f60718"


class FakeMirror:
    """A mirror whose build of decision (id, gen) may be held (a slow build); counts its builds."""

    def __init__(self):
        self.id, self.gen = 5, 1
        self.hold = None
        self.entered = threading.Event()
        self.builds = 0

    def load(self, text, stamp=None):
        return {"ok": True, "terrain": None}

    def payload_rows(self):
        did, gen = self.id, self.gen
        self.builds += 1
        self.entered.set()
        if self.hold is not None:
            self.hold.wait(5)
        body = {"status": "decision", "id": did, "gen": gen, "options": [{"code": "1", "label": "MIRROR"}]}
        return json.dumps(body), None, 0, None

    def query(self, req, seat):
        return '{"ok":true}', '{"v":4,"seq":%d,"w":{}}' % (self.builds + 1), 0

    def close_decision(self):
        pass


class R4(unittest.TestCase):
    def setUp(self):
        self.fm = FakeMirror()
        self.lines = []
        self.ad = HttpAdapter(
            poll_hold_s=0.05,
            query_timeout_s=0.3,
            log=self.lines.append,
            mirror=lambda: self.fm,
            mirror_stamp=STAMP,
        )
        self.ad.token = "tok"
        self.H = {"Content-Type": "application/json", "Authorization": "Bearer tok", "Host": "127.0.0.1:8766"}

    def call(self, route, body):
        raw = body if isinstance(body, bytes) else json.dumps(body).encode()
        return self.ad.handle(route, self.H, raw)

    def hello(self, serial=1):
        return self.call(
            "/hello", {"game_id": "g123456", "seat": "player2", "protocol": 1, "stamp": STAMP, "serial": serial}
        )

    def dec(self, did=5, gen=1, serial=None, **extra):
        d = {"game_id": "g123456", "status": "decision", "id": did, "gen": gen, "options": [{"code": "1"}]}
        if serial is not None:
            d["serial"] = serial
        d.update(extra)
        return self.call("/decision", d)

    def snapshot(self, did=5, gen=1, serial=7):
        body = '{"game_id":"g123456","id":%d,"gen":%d,"serial":%d,"protocol":1,"snapshot":{"v":4}}' % (did, gen, serial)
        return self.call("/snapshot", body.encode())

    # ------------------------------------------------------------------ F-A
    def test_fa_decided_by_bot_is_counted_logged_and_answers_get_one_sentence(self):
        self.hello()
        code, rep = self.snapshot(serial=7)
        self.assertTrue(rep.get("ok"), rep)
        code, rep = self.call("/decided_by_bot", {"game_id": "g123456", "id": 5, "gen": 1, "reason": "rows refused"})
        self.assertEqual(code, 200)
        self.assertEqual(self.ad.stats["bot_decided"], 1)
        self.assertTrue(any("taken by the built-in bot" in x for x in self.lines), self.lines)
        self.assertFalse(self.ad.cur_open, "the decision is closed")
        self.assertIsNone(self.ad.mirror_id)
        r = self.ad.answer(5, code="1", timeout_s=0.1)
        self.assertEqual(r.get("error"), "this decision was taken by the built-in bot: rows refused; read the next one")
        self.assertFalse(self.ad.outbox, "nothing sent to the mod")

    def test_fa_mirror_off_is_told_to_the_agent(self):
        self.hello()
        self.call("/decided_by_bot", {"game_id": "g123456", "id": 5, "gen": 1, "reason": "x", "mirror_off": True})
        self.assertTrue(any("builds them itself" in n for n in self.ad.notices()))

    def test_fa_r1_after_a_bot_decision_and_a_hello_the_next_answer_carries_nothing_extra(self):
        """(review 4B r1, ported: the rebuild and its revision are gone) after a decision the bot took and a hello,
        the next mirrored decision is answerable and its answer is the plain one."""
        self.hello()
        self.call("/decided_by_bot", {"game_id": "g123456", "id": 5, "gen": 1, "reason": "x"})
        self.hello(serial=20)
        self.fm.id = 6
        code, rep = self.snapshot(did=6, serial=21)
        self.assertTrue(rep.get("ok"), rep)
        with self.ad.cv:
            self.ad._decision_locked()
        out = {}
        t = threading.Thread(target=lambda: out.update(r=self.ad.answer(6, code="1", timeout_s=0.3)))
        t.start()
        for _ in range(200):
            if self.ad.outbox:
                break
            time.sleep(0.01)
        item = dict(self.ad.outbox[0]) if self.ad.outbox else {}
        t.join(2)
        # (S178 round 7, K-C) the answer carries the bridge's sequence number, nothing else extra
        self.assertEqual(item, {"kind": "answer", "id": 6, "gen": 1, "code": "1", "seq": self.ad.aseq})

    # ------------------------------------------------------------------ F-B
    def test_fb_r2_a_late_build_never_replaces_the_newer_post(self):
        """(review 4B r2) a /snapshot build still running when the mod posted something newer is never shown."""
        self.hello()
        self.fm.hold = threading.Event()
        res = {}
        t = threading.Thread(target=lambda: res.update(r=self.snapshot(serial=7)))
        t.start()
        self.assertTrue(self.fm.entered.wait(3))
        self.dec(serial=8)
        self.fm.hold.set()
        t.join(5)
        self.assertEqual(self.ad.cur["options"][0].get("label"), None, "the late mirror body replaced the newer one")
        self.assertIsNone(self.ad.mirror_id, "queries would be answered by a build the mod abandoned")
        self.assertTrue(res["r"][1].get("moved_on"), res)
        self.assertTrue(any("late build" in x for x in self.lines))

    def test_fb_r2b_a_late_build_of_an_older_decision_never_becomes_current(self):
        self.hello()
        self.fm.hold = threading.Event()
        t = threading.Thread(target=lambda: self.snapshot(serial=7))
        t.start()
        self.assertTrue(self.fm.entered.wait(3))
        self.dec(did=6, gen=1, serial=8)
        self.fm.hold.set()
        t.join(5)
        self.assertEqual(self.ad.cur["id"], 6, "a dead decision is shown to the agent")

    def test_fb_a_retry_of_the_same_capture_is_answered_from_its_build(self):
        self.hello()
        self.fm.hold = threading.Event()
        res = {}
        t1 = threading.Thread(target=lambda: res.update(a=self.snapshot(serial=7)))
        t1.start()
        self.assertTrue(self.fm.entered.wait(3))
        t2 = threading.Thread(target=lambda: res.update(b=self.snapshot(serial=7)))
        t2.start()
        time.sleep(0.1)
        self.fm.hold.set()
        t1.join(5)
        t2.join(5)
        self.assertEqual(self.fm.builds, 1, "built twice")
        self.assertEqual(res["a"], res["b"])
        code, again = self.snapshot(serial=7)
        self.assertEqual(again, res["a"][1], "a finished build answers a late retry")
        self.assertEqual(self.fm.builds, 1)

    def test_fb_an_older_serial_is_never_built(self):
        self.hello(serial=10)
        code, rep = self.snapshot(serial=9)
        self.assertTrue(rep.get("moved_on"), rep)
        self.assertEqual(self.fm.builds, 0)

    def test_fb_a_hello_restarts_the_serials(self):
        """A TTS load restarts the mod's serials at 1: after its hello, its first snapshot is current."""
        self.hello(serial=500)
        self.hello(serial=1)
        code, rep = self.snapshot(serial=2)
        self.assertTrue(rep.get("ok"), rep)

    def test_fb_the_decision_body_never_shows_the_serial(self):
        self.hello()
        self.dec(serial=9)
        self.assertNotIn("serial", self.ad.cur)

    # ------------------------------------------------------------------ M-4
    def test_m4_only_the_latest_write_back_of_a_capture_is_owed(self):
        self.hello()
        code, rep = self.snapshot(serial=7)
        self.assertTrue(rep.get("ok"), rep)
        for _ in range(5):
            self.ad._mirror_ask({"op": "view", "active": None, "full": False, "zz": 1})
        self.assertEqual(len(self.ad.wb_out), 1, "a pile of write-backs")


if __name__ == "__main__":
    unittest.main()
