"""S178 mirror round 8 (VERIFY8 / the owner's calls M-A .. M-G): the bridge-side and mirror-side covers.

python -m unittest scripts/agent_bridge/tests/test_r8.py
"""

from __future__ import annotations

import json
import os
import sys
import threading
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
BRIDGE = os.path.dirname(HERE)
sys.path.insert(0, BRIDGE)
sys.path.insert(0, HERE)

import http_adapter  # noqa: E402
import mirror as MP  # noqa: E402
from test_mirror import STAMP, fixture, replay_before, session  # noqa: E402
from test_r6c import Base  # noqa: E402


@unittest.skipUnless(MP.available(), "lupa is not installed")
class TestR8MirrorResolveCount(unittest.TestCase):
    def test_mb_resolve_count_is_the_mirrors_own_per_load(self):
        """M-B (VERIFY8 H1): the snapshot carries no resolve count; the mirror's builds read one of their own, a new
        value at each load (the cache keys), the same through one load's builds."""
        r = next(x for x in fixture() if x["type"] == "action_choose_action")
        self.assertNotIn('"State._decision_resolve_count"', r["text"])
        ms = session()
        replay_before(ms, r)
        read = None
        values = []
        for _ in range(3):
            ms.load(r["text"], stamp=STAMP)
            read = read or ms.L.eval(b"function() return State._decision_resolve_count end")
            v1 = read()
            ms.payload()
            self.assertEqual(v1, read(), "one load's builds read one value")
            values.append(v1)
        self.assertEqual(len(set(values)), 3, values)
        # the body is the in-process one all the same (the count only keys caches)
        ms.load(r["text"], stamp=STAMP)
        body = ms.payload()
        body = body[0] if isinstance(body, tuple) else body
        self.assertEqual(body, r["payload"])


class TestR8KeptReSendQueriesGoToTheMod(Base):
    """M-D (VERIFY8 K1): a re-send of the shown decision whose build fell back here is KEPT by the mod (round 7 K-D)
    on the rows it installed; its queries go to the mod as with the mirror off (H-B), never "unavailable"."""

    def ask(self, op="threats"):
        out = {}
        t = threading.Thread(target=lambda: out.update(r=self.ad.query(op)), daemon=True)
        t.start()
        return t, out

    def mod_answers_query(self, result):
        for _ in range(300):
            _code, item = self.call("/poll", {"game_id": "g123456", "protocol": 1})
            if item.get("kind") == "query":
                self.call("/query_result", {"game_id": "g123456", "qid": item["qid"], "result": result})
                return True
            time.sleep(0.005)
        return False

    def fallback_resend(self):
        real = self.fm.load
        self.fm.load = lambda text, stamp=None: {"ok": False, "why": "the mirror could not load it"}
        _code, rep = self.post(refused=True, refusals=1, reason="no such option")
        self.fm.load = real
        self.assertTrue(rep.get("fallback"), rep)

    def test_md1_kept_re_send_queries_reach_the_mod(self):
        self.post()
        self.read()
        self.fallback_resend()
        t, out = self.ask()
        self.assertTrue(self.mod_answers_query({"ok": True, "from": "mod"}), "the query never reached the mod")
        t.join(3)
        self.assertEqual(out.get("r"), {"ok": True, "from": "mod"}, out)

    def test_md2_a_built_decision_is_the_mirrors_again(self):
        """The next decision built here: its queries are the mirror's (the kept mark names only that decision)."""
        self.post()
        self.read()
        self.fallback_resend()
        self.post(did=4)
        self.read()
        self.assertEqual(self.ad.query("threats"), {"ok": True})

    def test_md3_a_bot_taken_decision_stays_unavailable(self):
        """The mod handed the re-send to the bot instead (/decided_by_bot): nothing to ask the mod about."""
        self.post()
        self.read()
        self.fallback_resend()
        self.call("/decided_by_bot", {"game_id": "g123456", "id": 3, "gen": 1, "reason": "the capture failed"})
        r = self.ad.query("threats")
        self.assertTrue(r.get("unavailable"), r)

    def test_md4_a_first_send_that_fell_back_is_not_kept(self):
        """Control: only a re-send of the decision the agent was shown is kept; a first send's fallback is the bot's."""
        self.post()
        self.read()
        real = self.fm.load
        self.fm.load = lambda text, stamp=None: {"ok": False, "why": "the mirror could not load it"}
        self.post(did=4)
        self.fm.load = real
        self.assertIsNone(self.ad.mirror_kept)


class TestR8Protocol(Base):
    """M-E (VERIFY8 K2): the protocol is bumped; a mod of protocol 1 (no answer numbers echoed) has its acks matched
    the old way (link epoch, id, gen), and the bridge says so once in its log; the current mod's acks need the number."""

    mirror = False

    def setUp(self):
        self.lines = []
        super().setUp()
        self.ad.log = self.lines.append

    def raw(self, route, body):
        return self.ad.handle(route, self.H, json.dumps(body).encode())

    def old_hello(self):
        return self.raw("/hello", {"game_id": "g123456", "seat": "player2", "protocol": 1, "serial": 1})

    def test_me0_the_bridge_speaks_protocol_2(self):
        self.assertEqual(http_adapter.PROTOCOL, 2)
        code = self.ad.pairing.issue()
        st, r = self.raw("/pair", {"code": code, "protocol": 2})
        self.assertEqual(st, 200, r)
        self.assertEqual(r.get("protocol"), 2)

    def test_me1_a_protocol_1_mods_ack_is_matched_by_decision(self):
        self.old_hello()
        self.post()
        self.read()
        t, out, _item = self.answer(code="1")
        # the old mod's /delivered names no answer number: another generation's is not this answer's (never the id
        # alone, REVIEW7A L-B); its own generation's is
        body = {"game_id": "g123456", "id": 3, "ok": False, "reason": "no such option", "protocol": 1}
        self.raw("/delivered", dict(body, gen=9))
        time.sleep(0.2)
        self.assertNotIn("r", out, "another generation's ack was read as the answer's")
        self.raw("/delivered", dict(body, gen=1))
        t.join(3)
        r = out.get("r") or {}
        self.assertTrue(r.get("refused"), r)
        self.assertEqual(r.get("reason"), "no such option")
        said = [x for x in self.lines if "protocol 1" in x]
        self.assertEqual(len(said), 1, self.lines)
        self.old_hello()
        self.assertEqual(len([x for x in self.lines if "protocol 1" in x]), 1, "said once")

    def test_me2_the_current_mods_ack_needs_the_answer_number(self):
        self.post()
        self.read()
        t, out, item = self.answer(code="1")
        self.raw("/delivered", {"game_id": "g123456", "id": 3, "gen": 1, "ok": False, "reason": "x", "protocol": 2})
        time.sleep(0.2)
        self.assertNotIn("r", out, "an ack without the answer's number was read as its outcome")
        self.raw(
            "/delivered",
            {"game_id": "g123456", "id": 3, "gen": 1, "seq": item["seq"], "ok": False, "reason": "y", "protocol": 2},
        )
        t.join(3)
        self.assertEqual((out.get("r") or {}).get("reason"), "y")
        self.assertEqual([x for x in self.lines if "protocol 1" in x], [])


if __name__ == "__main__":
    unittest.main()
