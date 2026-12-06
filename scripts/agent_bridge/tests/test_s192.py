"""S192 B2 fix round (A1): the placement options' purpose lines built by the bridge's mirror in its default world
("facts": the TTS objects as the snapshot's world facts describe them, as session.start_mod_game boots it) are the
lines the mod builds in-process for the same decision. Before the fix the facts carried no terrain texture or tag, so
the carried piece had no regions there and every terrain option read "little effect on any corner".

A headless game (tests/s192_fixture.lua) gives the snapshot of Blue's first terrain placement turn with terrain down
and of its first husk turn, each with the body built in-process.

    python -m unittest scripts/agent_bridge/tests/test_s192.py      (needs lupa; skipped without it)
"""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import mirror as MP  # noqa: E402

ROOT = str(Path(__file__).resolve().parents[3]).replace("\\", "/")
STAMP = "5192a1b2c3d4e5f6"
_FIX = None


def fixture() -> list[dict]:
    global _FIX
    if _FIX is None:
        from lupa import lua52

        L = lua52.LuaRuntime(unpack_returned_tuples=True, encoding=None)
        L.execute(("package.path = '" + ROOT + "/lua/?.lua;' .. package.path").encode())
        run = L.eval(
            b"function(root, stamp, seed) local chunk = assert(loadfile(root .. "
            b"'/scripts/agent_bridge/tests/s192_fixture.lua')) return chunk(root, stamp, seed) end"
        )
        t = run(ROOT.encode(), STAMP.encode(), b"3")
        _FIX = []
        for i in range(1, len(t) + 1):
            _FIX.append({k.decode(): (v.decode() if isinstance(v, bytes) else v) for k, v in t[i].items()})
    return _FIX


def point_texts(body: str) -> list[tuple[str, str]]:
    """(label, text) of each placement point option of a /decision body."""
    b = json.loads(body)
    out = []
    for o in b.get("options") or []:
        label = str(o.get("label", ""))
        if label.startswith("terrain at ") or label.startswith("husk at "):
            out.append((label, str(o.get("text", ""))))
    return out


@unittest.skipUnless(MP.available(), "lupa is not installed")
class TestS192MirrorFacts(unittest.TestCase):
    def test_a1_facts_mirror_gives_the_in_process_purposes(self):
        fx = fixture()
        self.assertEqual(sorted(r["stage"] for r in fx), ["husks", "terrain"], "precondition: both turns reached")
        ms = MP.MirrorSession(root=ROOT, runtime="52", world="facts", det="1")
        for r in fx:
            got = ms.load(r["text"], stamp=STAMP)
            self.assertTrue(got["ok"], got)
            body, _wb, stubs = ms.payload()
            ms.close_decision()
            self.assertEqual(stubs, 0, r["stage"])
            want = point_texts(r["payload"])
            have = point_texts(body)
            self.assertGreaterEqual(len(want), 4, r["stage"])
            # precondition: the in-process control judged the points (a purpose, never the "no regions" words)
            judged = [t for _, t in want if "corner" in t and "not evaluated" not in t]
            self.assertGreaterEqual(len(judged), 4, (r["stage"], want))
            if r["stage"] == "terrain":
                self.assertFalse(all("little effect" in t for _, t in want), want)
            self.assertEqual(have, want, r["stage"])


if __name__ == "__main__":
    unittest.main()
