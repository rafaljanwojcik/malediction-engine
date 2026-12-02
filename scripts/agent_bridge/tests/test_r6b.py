"""S178 round 6, part two: REVIEW6B J-E (m4) on the bridge side.

python -m unittest scripts/agent_bridge/tests/test_r6b.py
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


class OneMirror:
    """A mirror that records which object each step of a build ran on; its load may be held."""

    def __init__(self, log, hold=None):
        self.log, self.hold = log, hold
        self.id, self.gen = 5, 1

    def load(self, text, stamp=None):
        self.log.append(("load", self))
        if self.hold is not None:
            self.hold.wait(5)
        return {"ok": True, "terrain": None}

    def payload_rows(self):
        self.log.append(("rows", self))
        body = {"status": "decision", "id": self.id, "gen": self.gen, "options": [{"code": "1", "label": "M"}]}
        return json.dumps(body), None, 0, None

    def query(self, req, seat):
        return '{"ok":true}', None, 0

    def close_decision(self):
        pass


class TestHelloNeverSwapsTheMirrorUnderABuild(unittest.TestCase):
    def setUp(self):
        self.log, self.made = [], []
        self.hold = threading.Event()

        def factory():
            m = OneMirror(self.log, self.hold if not self.made else None)
            self.made.append(m)
            return m

        self.ad = HttpAdapter(
            poll_hold_s=0.05, query_timeout_s=0.3, log=lambda _l: None, mirror=factory, mirror_stamp=STAMP
        )
        self.ad.token = "tok"
        self.H = {"Content-Type": "application/json", "Authorization": "Bearer tok", "Host": "127.0.0.1:8766"}

    def call(self, route, body):
        raw = body if isinstance(body, bytes) else json.dumps(body).encode()
        return self.ad.handle(route, self.H, raw)

    def test_j_e_a_new_games_hello_waits_for_the_build_and_the_build_keeps_its_mirror(self):
        self.call("/hello", {"game_id": "g123456", "seat": "player2", "protocol": 1, "stamp": STAMP, "serial": 1})
        first = self.made[0]
        body = b'{"game_id":"g123456","id":5,"gen":1,"serial":3,"protocol":1,"snapshot":{"v":4}}'
        out = {}
        t = threading.Thread(target=lambda: out.update(r=self.call("/snapshot", body)))
        t.start()
        for _ in range(200):
            if self.log:
                break
            time.sleep(0.005)
        self.assertEqual(self.log, [("load", first)], "fixture: the build holds the mirror")
        # a new game's hello (a fresh pairing) while the build runs
        self.ad.fresh_pair = True
        h = {}
        th = threading.Thread(
            target=lambda: h.update(
                r=self.call(
                    "/hello", {"game_id": "g999999", "seat": "player2", "protocol": 1, "stamp": STAMP, "serial": 1}
                )
            )
        )
        th.start()
        time.sleep(0.05)
        self.assertIs(self.ad.mirror, first, "the hello replaced the mirror a build was using")
        self.hold.set()
        t.join(5)
        th.join(5)
        rows = [m for k, m in self.log if k == "rows"]
        self.assertTrue(all(m is first for m in rows), "the build's rows ran on another mirror than its load")
        self.assertEqual(len(self.made), 2, "the new game has its own mirror")
        self.assertIs(self.ad.mirror, self.made[1])
        self.assertEqual(h["r"][0], 200, h)
        self.assertTrue(h["r"][1].get("mirror"), h)
        # the old build was dropped (its link moved on), and its close never reached the new game's mirror
        self.assertFalse(out["r"][1].get("ok"), out)
        self.assertIsNone(getattr(self.ad, "mirror_loaded", None))


if __name__ == "__main__":
    unittest.main()
