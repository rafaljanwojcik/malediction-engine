"""S178 round 5: the review 5B repros (bridge side), ported from scratchpad/mirror_review5_b
(tests/test_zz_rev5b.py). Each asserts the SAFE outcome: red = finding.

    python -m unittest scripts/agent_bridge/tests/test_r5b.py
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
from test_r4 import STAMP, FakeMirror  # noqa: E402


class Rev5B(unittest.TestCase):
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

    def hello(self, serial=1, gid="g123456"):
        return self.call("/hello", {"game_id": gid, "seat": "player2", "protocol": 1, "stamp": STAMP, "serial": serial})

    def snapshot(self, did=5, gen=1, serial=7):
        self.fm.id, self.fm.gen = did, gen
        body = '{"game_id":"g123456","id":%d,"gen":%d,"serial":%d,"protocol":1,"snapshot":{"v":4}}' % (did, gen, serial)
        return self.call("/snapshot", body.encode())

    def answer_now(self, did):
        with self.ad.cv:
            self.ad._decision_locked()
        out = {}
        t = threading.Thread(target=lambda: out.update(r=self.ad.answer(did, code="1", timeout_s=0.3)))
        t.start()
        sent = None
        for _ in range(100):
            if self.ad.outbox:
                sent = dict(self.ad.outbox[0])
                break
            time.sleep(0.01)
        t.join(2)
        return sent, out.get("r")

    def test_r5b_1_a_reused_decision_id_after_a_load_is_answerable(self):
        """Decision 40 was taken by the bot. TTS loads an earlier save of the SAME game (a crash recovery, an
        autosave): Bot._remote.seq is restored from the save (max(0, saved)), so ids after the save are issued again.
        The new decision 40 (another generation) is mirrored and shown to the agent; its answer must reach the mod."""
        self.hello(serial=1)
        code, rep = self.snapshot(did=40, gen=3, serial=7)
        self.assertTrue(rep.get("ok"), rep)
        self.call("/decided_by_bot", {"game_id": "g123456", "id": 40, "gen": 3, "reason": "rows refused"})
        # the TTS load: a new VM (serials restart), same game id: a resumed hello
        self.hello(serial=1)
        code, rep = self.snapshot(did=40, gen=5, serial=2)
        self.assertTrue(rep.get("ok"), rep)
        self.assertEqual(self.ad.cur.get("id"), 40)
        sent, r = self.answer_now(40)
        self.assertIsNotNone(sent, f"the agent's answer to the NEW decision 40 never reaches the mod: {r!r}")

    def test_r5b_1b_a_new_game_on_the_same_bridge_starts_clean(self):
        """Game 1: decision 12 taken by the bot. The player reloads the mod (a new VM: Bot._remote.seq from 0) and
        pairs the SAME bridge for a new game (fresh pairing, new game id). Its decision 12 must be answerable."""
        self.hello(serial=1)
        self.snapshot(did=12, gen=1, serial=3)
        self.call("/decided_by_bot", {"game_id": "g123456", "id": 12, "gen": 1, "reason": "x"})
        self.ad.fresh_pair = True
        code, rep = self.call(
            "/hello", {"game_id": "g999999", "seat": "player2", "protocol": 1, "stamp": STAMP, "serial": 1}
        )
        self.assertEqual(code, 200, rep)
        body = '{"game_id":"g999999","id":12,"gen":1,"serial":2,"protocol":1,"snapshot":{"v":4}}'
        self.fm.id, self.fm.gen = 12, 1
        code, rep = self.call("/snapshot", body.encode())
        self.assertTrue(rep.get("ok"), rep)
        sent, r = self.answer_now(12)
        self.assertIsNotNone(sent, f"a new game's decision 12 is refused as bot-taken: {r!r}")

    def test_r5b_2_after_the_fail_cap_turns_the_mirror_off_queries_still_work(self):
        """The mod's fail cap turned its mirror off (/decided_by_bot mirror_off) and it now builds every decision itself
        (/decision). 'Mirror off = behaviour exactly as before': the agent's queries go to the mod again."""
        self.hello(serial=1)
        for i in range(5):
            self.snapshot(did=10 + i, gen=1, serial=2 + i)
            self.call(
                "/decided_by_bot",
                {"game_id": "g123456", "id": 10 + i, "gen": 1, "reason": "x", "mirror_off": i == 4 or None},
            )
        d = {"game_id": "g123456", "status": "decision", "id": 20, "gen": 1, "options": [{"code": "1"}], "serial": 9}
        self.call("/decision", d)
        with self.ad.cv:
            self.ad._decision_locked()
        out = {}
        t = threading.Thread(target=lambda: out.update(r=self.ad.query("threats")))
        t.start()
        sent = None
        for _ in range(100):
            if self.ad.outbox:
                sent = dict(self.ad.outbox[0])
                break
            time.sleep(0.01)
        t.join(2)
        self.assertIsNotNone(sent, "the query is refused, never asked of the mod: {!r}".format(out.get("r")))

    def test_r5b_3_a_late_post_of_the_old_vm_never_blocks_the_new_one(self):
        """(reachability low: the old VM's /snapshot must reach the bridge after the new VM's hello) a TTS load restarts
        the serials at 1; a post of the old VM (serial 300) that arrives after the new hello must not make every capture
        of the new VM 'older'."""
        # (ported to REVIEW5B H-F: every post names its VM token; the reviewer's test had no way to tell the VMs apart)
        self.call(
            "/hello", {"game_id": "g123456", "seat": "player2", "protocol": 1, "stamp": STAMP, "serial": 500, "vm": "A"}
        )
        self.call(
            "/hello", {"game_id": "g123456", "seat": "player2", "protocol": 1, "stamp": STAMP, "serial": 1, "vm": "B"}
        )
        self.fm.id, self.fm.gen = 9, 2
        late = '{"game_id":"g123456","id":9,"gen":2,"serial":300,"vm":"A","protocol":1,"snapshot":{"v":4}}'
        code, rep = self.call("/snapshot", late.encode())  # the old VM's late post
        self.assertTrue(rep.get("moved_on"), rep)
        self.fm.id, self.fm.gen = 11, 3
        cur = '{"game_id":"g123456","id":11,"gen":3,"serial":2,"vm":"B","protocol":1,"snapshot":{"v":4}}'
        code, rep = self.call("/snapshot", cur.encode())  # the new VM's current capture
        self.assertTrue(rep.get("ok"), f"the new VM's capture is refused as older: {rep!r}")

    def test_r5b_4_cover_a_build_begun_before_a_tts_load_is_never_shown(self):
        """(cover for the link epoch: P3 survived every bridge test) a build of serial 300 under way, then the new
        VM's hello (serial 1): the old build finishes and must not become the current decision."""
        self.hello(serial=299)
        self.fm.hold = threading.Event()
        res = {}
        t = threading.Thread(target=lambda: res.update(r=self.snapshot(did=9, gen=2, serial=300)))
        t.start()
        self.assertTrue(self.fm.entered.wait(3))
        self.hello(serial=1)
        self.fm.hold.set()
        t.join(5)
        self.assertTrue(res["r"][1].get("moved_on"), res)
        self.assertIsNone(self.ad.mirror_id)


if __name__ == "__main__":
    unittest.main()
