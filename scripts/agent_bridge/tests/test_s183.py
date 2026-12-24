"""S183 (battle reports): the bridge's markers (markers.jsonl, one line per decision with the times the bridge
observed) and the agent's optional one-line `why` on act (the recording switch `--record-why`).

- TestMarkers: a fake of the TTS mod over real localhost HTTP drives decision -> wait -> act -> ack -> next
  decision through a Session; the marker's times are the ones observed, in order; a refusal, a decision the mod's
  bot took and the game's end each leave their line.
- TestWhy: the `why` is stored (trimmed to one line of 160 characters) in the trail and the marker, never handed to
  the core and never posted to the mod; without the switch it is dropped, the handbook, the MCP tool list and every
  reply are unchanged; with it the handbook gains exactly one sentence.
- TestTwoSeatWhy: in a two-agent game each seat's why stays in its own trail; the other seat reads none of it.

    python -m unittest scripts/agent_bridge/tests/test_s183.py -v
"""

from __future__ import annotations

import io
import json
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import mcp_server  # noqa: E402
from core import Core, handbook_text  # noqa: E402
from session import (  # noqa: E402
    WHY_MAX,
    WHY_SENTENCE,
    Markers,
    Session,
    clean_why,
    reply_outcome,
    reply_score,
    with_why,
)
from test_core import Fake, menu, prompt  # noqa: E402
from test_sd import FakeMod  # noqa: E402

VIEW = {
    "round": 2,
    "phase": "action",
    "me": {"seat": "player2", "mastery": 3, "echo": 4, "deck": 20},
    "opp": {"seat": "player1", "mastery": 1, "echo": 5, "hand_size": 4, "deck": 21},
    "units": [{"id": "M1", "name": "Boneclaw Raider", "hp": 12, "max_hp": 12, "x": 0, "z": 0, "mine": True}],
}
WHY = "kill the carrier before it reaches the husk"


def read_jsonl(path: Path) -> list:
    if not path.exists():
        return []
    return [json.loads(x) for x in path.read_text(encoding="utf-8").splitlines() if x.strip()]


class ModLoop:
    """The mod's side: polls, answers view queries, acks each answer (or refuses the ones `refuse` names) and posts
    the next decision `gap` seconds later. Everything a poll handed the mod is kept in `got`."""

    def __init__(self, mod: FakeMod, refuse=(), gap=0.05, next_ids=None):
        self.mod, self.refuse, self.gap = mod, set(refuse), gap
        self.next_ids = list(next_ids or [])
        self.got, self.posted = [], []
        self.stop = False
        self.t = threading.Thread(target=self.run, daemon=True)
        self.t.start()

    def run(self):
        while not self.stop:
            try:
                st, item = self.mod.poll()
            except OSError:
                return
            if st != 200:
                return
            self.got.append(json.dumps(item, sort_keys=True))
            if item.get("kind") == "query":
                res = {"view": VIEW} if item["req"]["op"] == "view" else {"error": "not in this fake"}
                self.mod.post("/query_result", {"game_id": self.mod.game_id, "qid": item["qid"], "result": res})
            elif item.get("kind") == "answer":
                ok = (item["id"], item.get("code")) not in self.refuse
                time.sleep(self.gap)
                body = {"game_id": self.mod.game_id, "id": item["id"], "ok": ok}
                if not ok:
                    body["reason"] = "off the board"
                self.mod.post("/delivered", body)
                if ok and self.next_ids:
                    time.sleep(self.gap)
                    self.mod.decision(i=self.next_ids.pop(0))


class TestMarkers(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="agent_bridge_s183_"))

    def start(self, record_why=True):
        s = Session(workdir=self.tmp, record_why=record_why)
        s.start_mod_game(port=0, mirror=None, poll_hold_s=0.5, query_timeout_s=5.0, log=lambda m: None)
        ad = s.core.adapter
        mod = FakeMod(ad.server.port)
        mod.pair(ad.pairing.code)
        return s, ad, mod

    def tearDown(self):
        loop = getattr(self, "loop", None)
        if loop is not None:
            loop.stop = True
        s = getattr(self, "s", None)
        if s is not None and s.core is not None:
            s.core.adapter.stop()

    def test_m1_one_cycle_writes_one_line_with_the_observed_times_in_order(self):
        self.s, ad, mod = self.start()
        t0 = time.time()
        mod.decision(i=1)
        self.loop = ModLoop(mod, next_ids=[2])
        text = self.s.call("wait_for_turn", {"timeout_s": 5})
        self.assertIn("DECISION #1", text)
        time.sleep(0.05)
        out = self.s.call("act", {"plan": ["end"], "why": WHY})
        self.assertIn("DECISION #2", out)
        rows = read_jsonl(self.tmp / "markers.jsonl")
        self.assertEqual(len(rows), 1, rows)
        m = rows[0]
        self.assertEqual(
            (m["kind"], m["no"], m["id"], m["type"], m["by"], m["seat"]),
            ("decision", 1, 1, "action_choose_action", "agent", "player2"),
        )
        self.assertEqual(m["round"], 2, "the decision body's view names the round")
        self.assertEqual(m["phase"], "action", "from the prompt type when the body names none")
        order = ["t_snapshot", "t_shown", "t_answer", "t_sent", "t_delivered", "t_settled"]
        times = [m[k] for k in order]
        self.assertTrue(all(isinstance(x, float) for x in times), m)
        self.assertEqual(times, sorted(times), m)
        self.assertGreaterEqual(times[0], t0 - 0.01)
        self.assertLessEqual(times[-1], time.time())
        # the mod's ack and the next capture are observed 0.05 s apart (the fake's gap): distinct times
        self.assertGreater(m["t_delivered"] - m["t_sent"], 0.03, m)
        self.assertGreater(m["t_settled"] - m["t_delivered"], 0.03, m)
        self.assertEqual(m["settled_by"], "next")
        self.assertEqual(m["plan"], ["end"])
        self.assertEqual(m["why"], WHY)
        self.assertFalse(m["refused"])
        self.assertIsNotNone(m["outcome"])
        # the mod got the answer, and nothing of the why
        self.assertTrue(any('"kind": "answer"' in g for g in self.loop.got))
        self.assertFalse(any(WHY in g or "why" in g for g in self.loop.got), self.loop.got)

    def test_m2_a_refused_answer_is_settled_by_its_refusal_and_the_retry_keeps_the_number(self):
        self.s, ad, mod = self.start()
        mod.decision(i=5)
        self.loop = ModLoop(mod, refuse={(5, "1")}, next_ids=[6])
        self.s.call("wait_for_turn", {"timeout_s": 5})
        self.s.call("act", {"plan": ["1"]})
        self.s.call("act", {"plan": ["2"]})
        rows = read_jsonl(self.tmp / "markers.jsonl")
        self.assertEqual(
            [(r["no"], r["refused"], r["settled_by"]) for r in rows], [(1, True, "refused"), (1, False, "next")]
        )
        self.assertEqual(rows[0]["reason"], "off the board")
        self.assertIsNone(rows[0]["why"], "no why was sent")

    def test_m3_a_decision_the_bot_took_and_the_game_end_leave_their_lines(self):
        self.s, ad, mod = self.start()
        mod.decision(i=3)
        self.s.call("wait_for_turn", {"timeout_s": 5})
        mod.post("/decided_by_bot", {"game_id": mod.game_id, "id": 3, "gen": 1, "reason": "test"})
        result = {"winner": "player1", "reason": "mastery", "round": 3, "mastery": {"player1": 40, "player2": 10}}
        mod.post("/bye", {"game_id": mod.game_id, "reason": "over", "result": result})
        self.s.markers.drain()  # (review F3) rows are written off the adapter's lock: by a session call or the pump
        rows = read_jsonl(self.tmp / "markers.jsonl")
        self.assertEqual([r["kind"] for r in rows], ["decision", "end"], rows)
        self.assertEqual((rows[0]["by"], rows[0]["no"], rows[0]["reason"]), ("bot", 1, "test"))
        self.assertIsNone(rows[0]["t_answer"])
        self.assertEqual((rows[1]["winner"], rows[1]["round"]), ("player1", 3))
        self.assertEqual(rows[1]["mastery"], {"player1": 40, "player2": 10})

    def test_m4_a_plans_inner_step_has_no_number_and_no_shown_time(self):
        self.s, ad, mod = self.start()
        mod.decision(i=1)
        self.loop = ModLoop(mod, next_ids=[2, 3])
        self.s.call("wait_for_turn", {"timeout_s": 5})
        self.s.call("act", {"plan": ["2", "end"], "why": WHY})
        rows = read_jsonl(self.tmp / "markers.jsonl")
        self.assertGreaterEqual(len(rows), 2, rows)
        self.assertEqual(rows[0]["no"], 1)
        self.assertIsNone(rows[1]["no"], "a plan's inner decision is never shown")
        self.assertIsNone(rows[1]["t_shown"])
        self.assertIsNotNone(rows[1]["t_snapshot"])
        self.assertEqual({r["why"] for r in rows}, {WHY}, "every answer of the act carries its why")

    def test_m5_markers_without_the_switch_carry_no_why(self):
        self.s, ad, mod = self.start(record_why=False)
        mod.decision(i=1)
        self.loop = ModLoop(mod, next_ids=[2])
        self.s.call("wait_for_turn", {"timeout_s": 5})
        self.s.call("act", {"plan": ["end"], "why": WHY})
        rows = read_jsonl(self.tmp / "markers.jsonl")
        self.assertEqual(len(rows), 1)
        self.assertIsNone(rows[0]["why"])
        trail = (self.tmp / "agent_trail.jsonl").read_text(encoding="utf-8")
        self.assertNotIn(WHY, trail)

    def test_m6_unit_the_recorder_never_guesses_a_time(self):
        clock = iter([100.0 + i for i in range(50)])
        mk = Markers(self.tmp / "u.jsonl", "player2", wall=lambda: next(clock))
        mk("capture", id=1, gen=1, type="mulligan", round=None, t_post=10.0)
        mk.begin("act", {"plan": ["keep"]}, 12.0)
        mk("answer", id=1, gen=1, seq=1, t=13.0)
        mk.end("act", "step 1 'keep': keep\nplan done", None)
        mk.close()
        (row,) = read_jsonl(self.tmp / "u.jsonl")
        self.assertEqual((row["t_snapshot"], row["t_answer"], row["t_sent"]), (10.0, 12.0, 13.0))
        self.assertIsNone(row["t_shown"], "no core: nothing was observed shown")
        self.assertIsNone(row["t_delivered"], "no ack came")
        self.assertIsNone(row["t_settled"], "no next capture came")
        self.assertEqual(row["phase"], "setup")


class TestWhy(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="agent_bridge_s183w_"))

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

    def trail(self) -> list:
        return read_jsonl(self.tmp / "agent_trail.jsonl")

    def test_w1_clean_why_trims_and_folds_lines(self):
        self.assertEqual(clean_why("  a\nb\r\n  c\t "), "a b c")
        long = "x" * 300
        self.assertEqual(len(clean_why(long)), WHY_MAX)
        self.assertIsNone(clean_why("   \n "))
        self.assertIsNone(clean_why(None))
        self.assertEqual(clean_why(42), "42")

    def test_w2_with_the_switch_the_why_is_stored_trimmed_and_never_handed_to_the_core(self):
        seen = []
        s = self.session(True, seen)
        s.call("wait_for_turn", {"timeout_s": 1})
        raw = "line one\nline two " + "y" * 300
        out = s.call("act", {"plan": ["4"], "why": raw})
        self.assertEqual(seen, [["4"]], "the core gets the plan only")
        self.assertNotIn("line one", out)
        row = [r for r in self.trail() if r["kind"] == "act"][-1]
        self.assertEqual(row["args"]["why"], clean_why(raw))
        self.assertLessEqual(len(row["args"]["why"]), WHY_MAX)
        self.assertNotIn("\n", row["args"]["why"])
        self.assertEqual(row["args"]["plan"], ["4"])

    def test_w3_without_the_switch_the_why_is_dropped(self):
        seen = []
        s = self.session(False, seen)
        s.call("wait_for_turn", {"timeout_s": 1})
        s.call("act", {"plan": ["4"], "why": WHY})
        self.assertEqual(seen, [["4"]])
        row = [r for r in self.trail() if r["kind"] == "act"][-1]
        self.assertNotIn("why", row["args"])

    def test_w4_every_reply_is_the_same_with_and_without_the_switch(self):
        outs = []
        for rec in (False, True):
            s = self.session(rec)
            o = [s.call("wait_for_turn", {"timeout_s": 1}), s.call("act", {"plan": ["4"], "why": WHY})]
            o.append(s.call("state", {"detail": "brief"}))
            outs.append(o)
        self.assertEqual(outs[0], outs[1])

    def test_w5_the_handbook_gains_exactly_one_sentence_with_the_switch(self):
        base = handbook_text("sigrith")
        self.assertEqual(Session()._call("handbook", {"seeker": "sigrith"}), base)
        rec = Session(record_why=True)._call("handbook", {"seeker": "sigrith"})
        self.assertNotEqual(rec, base)
        self.assertEqual(rec.replace(WHY_SENTENCE + "\n", "", 1), base)
        self.assertEqual(rec.count("."), base.count(".") + WHY_SENTENCE.count("."))
        self.assertEqual(WHY_SENTENCE.rstrip(".").count(". "), 0, "one sentence")
        self.assertIn("## The turn loop\n" + WHY_SENTENCE + "\n", rec)
        self.assertEqual(with_why("no heading"), "no heading\n" + WHY_SENTENCE + "\n")

    def mcp(self, record_why: bool, method: str, params=None) -> dict:
        out = io.StringIO()
        srv = mcp_server.Server(out=out, record_why=record_why)
        srv.handle({"jsonrpc": "2.0", "id": 1, "method": method, "params": params or {}})
        return json.loads(out.getvalue())["result"]

    def test_w6_the_mcp_tool_list_and_handbook_change_only_with_the_switch(self):
        plain = self.mcp(False, "tools/list")["tools"]
        self.assertIs(mcp_server.tools_for(False), mcp_server.TOOLS)
        self.assertEqual(json.dumps(plain, sort_keys=True), json.dumps(mcp_server.TOOLS, sort_keys=True))
        self.assertNotIn('"why"', json.dumps(plain))
        recd = self.mcp(True, "tools/list")["tools"]
        act = next(t for t in recd if t["name"] == "act")
        self.assertEqual(act["inputSchema"]["properties"]["why"]["maxLength"], WHY_MAX)
        self.assertNotIn("why", next(t for t in mcp_server.TOOLS if t["name"] == "act")["inputSchema"]["properties"])
        others = [t for t in recd if t["name"] != "act"]
        self.assertEqual(others, [t for t in mcp_server.TOOLS if t["name"] != "act"])
        raw = (HERE / "HANDBOOK.md").read_text(encoding="utf-8")
        # S292 (H1): the live-only marker lines are never served (an MCP game is live: its sections stay); the file
        # with those lines taken out is what the switch-off reply must equal, word for word
        hb = "\n".join(ln for ln in raw.split("\n") if ln.strip() != "<!-- live-only -->")
        self.assertIn("<!-- live-only -->", raw, "the file still marks its live-only sections")
        res = self.mcp(False, "resources/read", {"uri": "malediction://handbook"})["contents"][0]["text"]
        self.assertNotIn("<!-- live-only -->", res)
        self.assertEqual(res, hb)
        res = self.mcp(True, "resources/read", {"uri": "malediction://handbook"})["contents"][0]["text"]
        self.assertEqual(res, with_why(hb))
        brief = self.mcp(False, "prompts/get", {"name": "briefing"})["messages"][0]["content"]["text"]
        self.assertNotIn(WHY_SENTENCE, brief)
        brief = self.mcp(True, "prompts/get", {"name": "briefing"})["messages"][0]["content"]["text"]
        self.assertIn(WHY_SENTENCE, brief)

    def test_w7_the_cli_sends_why_only_when_given_and_shows_it_in_no_help(self):
        import cli

        sent = []
        real = cli.call
        cli.call = lambda port, fn, a, tf=None: sent.append((fn, a)) or "ok"
        try:
            cli.main(["act", "--why", "a reason", "move 1,2", "end"])
            cli.main(["act", "end"])
        finally:
            cli.call = real
        self.assertEqual(sent, [("act", {"plan": ["move 1,2", "end"], "why": "a reason"}), ("act", {"plan": ["end"]})])
        buf = io.StringIO()
        old = sys.stdout
        sys.stdout = buf
        try:
            with self.assertRaises(SystemExit):
                cli.main(["act", "--help"])
            with self.assertRaises(SystemExit):
                cli.main(["serve", "--help"])
        finally:
            sys.stdout = old
        self.assertNotIn("why", buf.getvalue())

    def test_w8_unit_score_and_outcome_from_a_reply(self):
        text = (
            "step 1 'attack E2!': attack E2 (Thundersteps)\nplan done\nGONE (defeated or removed): M4\n"
            "R3 action | you (player2) mastery 0/40 echo 3 deck 19 | enemy mastery 25/40 echo 4"
        )
        self.assertEqual(reply_score(text), {"you": 0, "enemy": 25, "win": 40})
        self.assertEqual(reply_outcome(text), "GONE (defeated or removed): M4")
        self.assertEqual(reply_outcome("step 1 'end': end activation\nplan done"), "plan done")
        self.assertIsNone(reply_score("nothing here"))


class TestTwoSeatWhy(unittest.TestCase):
    """A real two-agent console game, a few decisions: each seat's why stays in its own trail."""

    def test_t1_each_seats_why_stays_its_own(self):
        from session import two_seat_sessions

        tmp = Path(tempfile.mkdtemp(prefix="agent_bridge_s183t_"))
        game, ss = two_seat_sessions(seed=4, workdir=tmp, record_why=True)
        whys = {"player1": "RED-REASON-alpha", "player2": "BLUE-REASON-omega"}
        replies = {"player1": [], "player2": []}
        try:
            for s in ss.values():
                s.core.act_fold_s = 0
            t0 = time.monotonic()
            acted = {"player1": 0, "player2": 0}
            while min(acted.values()) < 3 and time.monotonic() - t0 < 240:
                for seat, s in ss.items():
                    r = s.call("wait_for_turn", {"timeout_s": 2})
                    replies[seat].append(r)
                    if "DECISION #" in r and s.core.cur:
                        code = (s.core.cur.get("options") or [{"code": "1"}])[0]["code"]
                        replies[seat].append(s.call("act", {"plan": [code + "!"], "why": whys[seat]}))
                        acted[seat] += 1
            self.assertGreaterEqual(min(acted.values()), 3, acted)
            for seat in ss:
                opp = "player2" if seat == "player1" else "player1"
                mine = (tmp / f"agent_trail_{seat}.jsonl").read_text(encoding="utf-8")
                self.assertIn(whys[seat], mine)
                self.assertNotIn(whys[opp], mine, "the other seat's why is not in this seat's trail")
                for r in replies[seat]:
                    self.assertNotIn(whys[opp], r)
                    self.assertNotIn(whys[seat], r)
        finally:
            for s in ss.values():
                if s.core is not None:
                    s.call("stop")


if __name__ == "__main__":
    unittest.main()
