"""S269: the fix round's facts as the MIRROR reads them (a view built in a second Lua state from a snapshot of the
engine, as in a real mod game): the quiet-window damage record is shipped and read without a mark (the same rows at
every load; the connector keeps what it named), the Gift of Flesh half and the Last Wail offer mark cross, and an
entrapped unit counts for its true owner.

python -m unittest scripts.agent_bridge.tests.test_s269_mirror      (needs lupa; skipped without it)
"""

from __future__ import annotations

import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
BRIDGE = os.path.dirname(HERE)
ROOT = os.path.dirname(os.path.dirname(BRIDGE))
sys.path.insert(0, BRIDGE)
sys.path.insert(0, HERE)

import mirror as MP  # noqa: E402
from core import Orders  # noqa: E402

_FIX = None


def fixture() -> dict:
    global _FIX
    if _FIX is None:
        from lupa import lua52

        L = lua52.LuaRuntime(unpack_returned_tuples=True, encoding=None)
        L.execute(("package.path = '" + ROOT.replace("\\", "/") + "/lua/?.lua;' .. package.path").encode())
        run = L.eval(
            b"function(root, stamp) local chunk = assert(loadfile(root .. "
            b"'/scripts/agent_bridge/tests/s269_fixture.lua')) return chunk(root, stamp) end"
        )
        t = run(ROOT.replace("\\", "/").encode(), b"s269stamp")
        _FIX = {k.decode(): (v.decode() if isinstance(v, bytes) else v) for k, v in t.items()}
    return _FIX


def lua_rows(t) -> list:
    out = []
    for i in range(1, len(t) + 1):
        r = t[i]
        out.append({k.decode(): (v.decode() if isinstance(v, bytes) else v) for k, v in r.items()})
    return out


@unittest.skipUnless(MP.available(), "lupa is not installed")
class TestS269Mirror(unittest.TestCase):
    def session(self):
        return MP.MirrorSession(root=ROOT, runtime="52", world="botmatch", det="1")

    def test_hit_record_is_read_the_same_at_every_load(self):
        fx = fixture()
        ms = self.session()
        seen = []
        for _ in range(2):
            r = ms.load(fx["hit"], stamp=None)
            self.assertTrue(r["ok"], r)
            AV = ms.L.globals()[b"AgentView"]
            first = lua_rows(AV[b"quiet_carriers_hit"](b"player1"))
            # the same build reads it again (the console's poll, a second helper): the same rows
            self.assertEqual(first, lua_rows(AV[b"quiet_carriers_hit"](b"player1")), "a pure read within one load")
            seen.append(first)
        self.assertEqual(seen[0], seen[1], "a pure read: nothing moved between the two windows")
        self.assertEqual(len(seen[0]), 1, seen)
        self.assertEqual(seen[0][0]["unit"], fx["hit_code"])
        self.assertEqual(seen[0][0]["amount"], 2)
        # the connector names it at the first window only
        o = Orders()
        opts = [
            {"code": "1", "label": "cast Somber Surrender (3)", "kind": "swift", "card": "Somber Surrender"},
            {"code": "2", "label": "pass", "kind": "pass"},
        ]
        notes = []
        for i, rows in enumerate(seen, start=1):
            d = {"status": "decision", "id": i, "type": "proactive_swift_window", "options": opts}
            d["carriers_hit"] = rows
            notes.append(o.apply(d)[1])
        self.assertIn(f"after your carrier was damaged: {fx['hit_code']} (-2: a spell)", notes[0])
        self.assertIsNone(notes[1])

    def test_gift_of_flesh_offer_crosses(self):
        fx = fixture()
        self.assertEqual(fx["gift_unruled"], 0, "no withheld unit field in the capture")
        ms = self.session()
        r = ms.load(fx["gift"], stamp=None)
        self.assertTrue(r["ok"], r)
        G = ms.L.globals()
        AV = G[b"AgentView"]
        self.assertTrue(G[b"State"][b"units"][b"sp"][b"_last_wail_offered"])
        pay = AV[b"wail_defeat_pay"](b"sp")
        self.assertEqual(pay[b"worth"], 1, "Gift of Flesh pays half of 3 (the engine's math.floor)")
        # the entrapped unit counts for its true owner (player2), not its controller
        self.assertEqual(AV[b"on_table_count"](b"player2", b"Tragedy of Greed"), 1)
        self.assertEqual(AV[b"on_table_count"](b"player1", b"Tragedy of Greed"), 1, "only Red's own Greed")
        self.assertEqual(fx["gift_opp_mastery"], 11)


if __name__ == "__main__":
    unittest.main()
