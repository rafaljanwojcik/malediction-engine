"""S178 round 9 (N-C): VERIFY9's own checks of M-D (mirror_kept), ported from test_zz_ver9.py.

python -m unittest scripts/agent_bridge/tests/test_s178_r9.py
"""

from __future__ import annotations

import os
import sys
import threading
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
sys.path.insert(0, HERE)

from test_r6c import Base  # noqa: E402


class TestR9Kept(Base):
    def fallback(self, **kw):
        real = self.fm.load
        self.fm.load = lambda text, stamp=None: {"ok": False, "why": "the mirror could not load it"}
        _code, rep = self.post(**kw)
        self.fm.load = real
        self.assertTrue(rep.get("fallback"), rep)

    def ask(self):
        out = {}
        t = threading.Thread(target=lambda: out.update(r=self.ad.query("threats")), daemon=True)
        t.start()
        return t, out

    def test_k1_kept_then_the_same_decision_built_here_again_is_the_mirrors(self):
        """kept (re-send fell back), then a later re-send of the SAME id is built here: its queries are the mirror's."""
        self.post()
        self.read()
        self.fallback(refused=True, refusals=1, reason="no such option")
        self.assertIsNotNone(self.ad.mirror_kept)
        self.post(refused=True, refusals=2, reason="no such option")
        self.read()
        r = self.ad.query("threats")
        self.assertEqual(r, {"ok": True}, r)

    def test_k2_a_hello_ends_the_kept_mark(self):
        """kept, then the mod says hello again (a reload): the old mark never routes the new link's queries."""
        self.post()
        self.read()
        self.fallback(refused=True, refusals=1, reason="no such option")
        self.call("/hello", {"game_id": "g123456", "seat": "player2", "protocol": 2, "serial": 50, "stamp": "x"})
        # the mirror is off for another stamp: queries go to the mod anyway; with the stamp, the mirror is on again
        from test_mirror import STAMP

        self.call("/hello", {"game_id": "g123456", "seat": "player2", "protocol": 2, "serial": 51, "stamp": STAMP})
        self.serial = 60
        self.fallback(refused=True, refusals=1, reason="no such option")
        # (after a hello the agent has not been shown decision 3 on this link: a fallback is not kept)
        r = self.ad.query("threats")
        self.assertTrue(r.get("unavailable"), r)


if __name__ == "__main__":
    unittest.main()
