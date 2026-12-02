"""REVIEW183 (independent review of S183): holes in the `why` containment and the markers writer.

Tests named *_hole fail on the change as delivered; the rest pin behaviour the review confirmed."""

from __future__ import annotations

import io
import json
import sys
import tempfile
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import mcp_server  # noqa: E402
from core import Core  # noqa: E402
from session import WHY_MAX, Markers, Session, clean_why  # noqa: E402
from test_core import Fake, menu, prompt  # noqa: E402
from test_sd import FakeMod  # noqa: E402

LONE = "\ud800"  # a lone surrogate: json.loads('"\\ud800"') gives it, from MCP or the CLI's HTTP body


def read_jsonl(path: Path) -> list:
    if not path.exists():
        return []
    return [json.loads(x) for x in path.read_text(encoding="utf-8").splitlines() if x.strip()]


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="agent_bridge_rev183_"))

    def session(self, record_why: bool, seen: list | None = None) -> Session:
        s = Session(workdir=self.tmp, record_why=record_why)
        ad = Fake([menu(1), prompt(2, "action_select_unit", [{"code": "1", "label": "activate M2"}])])
        s.core = Core(ad)
        real = s.core.act
        if seen is not None:

            def spy(plan):
                seen.append(plan)
                return real(plan)

            s.core.act = spy
        s.cfg = {"workdir": str(self.tmp)}
        s.core.trail = lambda kind, a, reply: s._trail(kind, a, reply)
        return s


class TestWhyEdges(Base):
    def test_r1_hole_a_lone_surrogate_why_must_not_turn_a_carried_out_act_into_an_error(self):
        seen = []
        s = self.session(True, seen)
        s.call("wait_for_turn", {"timeout_s": 1})
        # the answer is sent to the game first; the trail write afterwards must not raise into the reply
        out = s.call("act", {"plan": ["4"], "why": "flank " + LONE + " left"})
        self.assertEqual(seen, [["4"]])
        self.assertIsInstance(out, str)

    def test_r2_without_the_switch_the_same_why_is_dropped_and_harmless(self):
        s = self.session(False)
        s.call("wait_for_turn", {"timeout_s": 1})
        out = s.call("act", {"plan": ["4"], "why": "flank " + LONE})
        self.assertIsInstance(out, str)

    def test_r3_hole_the_stored_why_has_no_control_characters(self):
        w = clean_why("a\x00b\x1b[31mc\x07d\x7f")
        self.assertFalse(any(ord(c) < 32 or ord(c) == 127 for c in w), repr(w))

    def test_r4_megabytes_and_odd_types_are_bounded_and_never_crash(self):
        t = time.monotonic()
        w = clean_why("x" * 4_000_000 + "\n" * 1000)
        self.assertLess(time.monotonic() - t, 5.0)
        self.assertEqual(len(w), WHY_MAX)
        for v in (True, 0, 1.5, [1, 2], {"a": "b"}, "é" * 500, "😀" * 500):
            w = clean_why(v)
            self.assertTrue(w is None or (len(w) <= WHY_MAX and "\n" not in w), (v, w))
        s = self.session(True)
        s.call("wait_for_turn", {"timeout_s": 1})
        s.call("act", {"plan": ["4"], "why": "z" * 3_000_000})
        row = [r for r in read_jsonl(self.tmp / "agent_trail.jsonl") if r["kind"] == "act"][-1]
        self.assertEqual(len(row["args"]["why"]), WHY_MAX)

    def test_r5_why_on_a_non_act_call_never_reaches_the_reply(self):
        a, b = self.session(False), self.session(False)
        for s in (a, b):
            s.call("wait_for_turn", {"timeout_s": 1})
        self.assertEqual(
            a.call("state", {"detail": "brief"}), b.call("state", {"detail": "brief", "why": "SECRET-WHY"})
        )

    def test_r6_mcp_without_the_switch_a_why_is_dropped_silently_no_error_text(self):
        replies = []
        for args in ({"plan": ["4"]}, {"plan": ["4"], "why": "a reason"}):
            out = io.StringIO()
            srv = mcp_server.Server(out=out, record_why=False)
            s = srv.session
            s.workdir = self.tmp
            s.core = Core(Fake([menu(1), prompt(2, "action_select_unit", [{"code": "1", "label": "activate M2"}])]))
            s.call("wait_for_turn", {"timeout_s": 1})
            srv.handle(
                {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "act", "arguments": args}}
            )
            res = json.loads(out.getvalue())["result"]
            replies.append((res["isError"], res["content"][0]["text"]))
        self.assertEqual(replies[0], replies[1])
        self.assertFalse(replies[1][0])


class TestMarkersEdges(Base):
    def test_r7_hole_one_unwritable_row_must_not_silence_every_later_marker_and_the_end_line(self):
        mk = Markers(self.tmp / "m.jsonl", "player2", wall=time.time)
        mk("capture", id=1, gen=1, type="action_choose_action", t_post=1.0)
        mk.begin("act", {"plan": ["move " + LONE]}, 2.0)  # a plan step (no switch needed: plans are always kept)
        mk("answer", id=1, gen=1, seq=1, t=3.0)
        mk.end("act", "plan done", None)
        for i in (2, 3, 4):
            with self._quiet():
                mk("capture", id=i, gen=1, type="action_choose_action", t_post=float(i * 10))
                mk("bot", id=i, gen=1, reason="test", t=float(i * 10 + 1))
        with self._quiet():
            mk("ended", t=99.0, reason="over", result={"winner": "player1"})
        mk.drain()
        rows = read_jsonl(self.tmp / "m.jsonl")
        self.assertEqual([r["kind"] for r in rows].count("end"), 1, rows)
        self.assertEqual(len([r for r in rows if r.get("by") == "bot"]), 3, rows)

    def test_r8_hole_no_duplicate_rows_after_a_failed_write(self):
        mk = Markers(self.tmp / "d.jsonl", "player2", wall=time.time)
        mk("capture", id=1, gen=1, type="action_choose_action", t_post=1.0)
        mk.begin("act", {"plan": ["end"]}, 2.0)
        mk("answer", id=1, gen=1, seq=1, t=3.0)
        mk("capture", id=2, gen=1, type="action_choose_action", t_post=4.0)
        mk("answer", id=2, gen=1, seq=2, t=5.0)  # inner step of the same act
        mk.open[-1]["plan"] = [LONE]  # (the second row unwritable)
        mk("delivered", seq=2, id=2, gen=1, ok=False, reason="r", t=5.5)  # row 2 settled (refused) in the call
        with self._quiet():
            mk.end("act", "plan done", None)  # rows 1 and 2 ready in ONE flush: row 1 written, row 2 raises
        with self._quiet():
            mk("capture", id=3, gen=1, type="action_choose_action", t_post=6.0)
        with self._quiet():
            mk("bot", id=3, gen=1, reason="x", t=7.0)
        ids = [r["id"] for r in read_jsonl(self.tmp / "d.jsonl")]
        self.assertEqual(ids.count(1), 1, ids)

    def _quiet(self):
        import contextlib

        return contextlib.suppress(Exception)  # the adapter calls the hook under suppress(): mirror that


class TestHotPath(unittest.TestCase):
    def test_r9_hole_the_marker_hook_runs_with_the_adapter_lock_held(self):
        tmp = Path(tempfile.mkdtemp(prefix="agent_bridge_rev183h_"))
        s = Session(workdir=tmp)
        s.start_mod_game(port=0, mirror=None, poll_hold_s=0.3, query_timeout_s=5.0, log=lambda m: None)
        ad = s.core.adapter
        # (fix: the hook may run under the adapter's lock, but it must do NO disk I/O there: the rows are written by
        # Markers.drain, off that lock)
        import builtins

        held, opened = [], []
        real = ad.rec
        ad.rec = lambda ev, **f: (held.append(ev), real(ev, **f))
        real_open = builtins.open

        def spy(file, *a, **k):
            if str(file).endswith("markers.jsonl"):
                opened.append(ad.cv._is_owned())
            return real_open(file, *a, **k)

        builtins.open = spy
        try:
            mod = FakeMod(ad.server.port)
            mod.pair(ad.pairing.code)
            mod.decision(i=1)
            mod.post("/decided_by_bot", {"game_id": mod.game_id, "id": 1, "gen": 1, "reason": "test"})
            time.sleep(0.2)
            s.markers.drain()
        finally:
            builtins.open = real_open
            ad.stop()
        self.assertTrue(held, "no capture observed")
        self.assertTrue(opened, "the markers file was never written")
        self.assertEqual([o for o in opened if o], [], "the markers file was opened under the adapter's lock")


if __name__ == "__main__":
    unittest.main()
