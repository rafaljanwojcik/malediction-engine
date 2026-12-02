"""S174, live drive 3 (docs/progress/phase_4f.md section 10): LD3-2 (every reply within a bound below the CLI's HTTP
timeout; the client's own timeout one clean line; a newer call of a seat releases an older blocked one, so a killed
client cannot lock the seat) and LD3-3 (a slow table's query: a longer bound, "still being
computed", the same query asked again waits for the same result).

    python -m unittest scripts.agent_bridge.tests.test_ld3 -v
"""

from __future__ import annotations

import json
import socket
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
import cli  # noqa: E402
from http_adapter import QUERY_TIMEOUT_S, HttpAdapter  # noqa: E402
from session import CALL_BOUND_S, CLIENT_TIMEOUT_S, STILL_RUNNING, SUPERSEDED, Session  # noqa: E402

JSON_H = {"Content-Type": "application/json"}


class SlowCore:
    """A Core stand-in whose act blocks until released (a plan waiting through the opponent's activations)."""

    def __init__(self):
        self.release = threading.Event()
        self.acts = 0
        self.waits = 0
        self.adapter = None

    def act(self, plan):
        self.acts += 1
        self.release.wait(30)
        return f"PLAN DONE {plan}"

    def wait_for_turn(self, timeout_s):
        self.waits += 1
        if getattr(self, "block_waits", False):
            # a wait blocked on the opponent: it ends at its timeout or when the session releases it
            t0 = time.monotonic()
            while time.monotonic() - t0 < min(timeout_s, 30):
                ev = getattr(self, "interrupt", None)
                if ev is not None and ev.is_set():
                    break
                time.sleep(0.02)
            return self.wait_reply
        return "DECISION #7"

    def state(self, detail):
        if detail == "boom":
            raise RuntimeError("the view broke")
        return "STATE " + detail


def slow_session(bound=0.3):
    s = Session()
    s.core = SlowCore()
    s.call_bound_s = bound
    return s


class TestReplyBound(unittest.TestCase):
    """LD3-2: Session.call answers within its bound whatever the call blocks on."""

    def test_the_bound_is_safely_below_the_client_and_tool_timeouts(self):
        # the pilot's shell tool stops at 120 s, client start-up included: the client stops first, the bridge earlier
        self.assertLessEqual(CLIENT_TIMEOUT_S, 105)
        self.assertLessEqual(CALL_BOUND_S, 75)
        self.assertLessEqual(CALL_BOUND_S, CLIENT_TIMEOUT_S - 20)
        self.assertLessEqual(QUERY_TIMEOUT_S, CALL_BOUND_S)

    def test_the_cores_own_waits_end_below_the_bound(self):
        # catches: a wait (100 s two seats), an act's fold (105 s) or a paused 'end all' outlasting the reply bound
        from core import Core

        class Ad:
            pass

        c = Core(Ad(), two_seat=True)
        self.assertGreater(c.max_wait, 75, "PRECONDITION: the core's own two-seat wait")
        s = Session(call_bound_s=75.0)
        s.core = c
        s._bound_core()
        self.assertEqual(60.0, c.max_wait)
        self.assertEqual(60.0, c.act_fold_s)
        self.assertLessEqual(c.end_all_budget_s, 60.0)
        self.assertLess(c.call_s, 75.0)
        self.assertIs(s.interrupt, c.adapter.interrupt, "the adapter's wait loops read the release")
        s.call_bound_s = 200.0
        s._bound_core()
        self.assertEqual(100.0, c.max_wait, "a wider bound gives back the core's own value, never more")

    def test_a_call_past_the_bound_answers_still_running_and_its_reply_is_the_next_waits(self):
        s = slow_session()
        t0 = time.monotonic()
        out = s.call("act", {"plan": ["end"]})
        took = time.monotonic() - t0
        self.assertLess(took, 2.0, "answered at the bound")
        self.assertTrue(out.startswith(STILL_RUNNING), out)
        self.assertIn("act call is still being carried out", out)
        self.assertIn("call wait", out)
        self.assertEqual(1, len(out.splitlines()), "one line")
        s.core.release.set()
        w = s.call("wait_for_turn", {"timeout_s": 1})
        self.assertIn("PLAN DONE ['end']", w, "the wait returns the act's reply")
        self.assertIn("reply of your earlier act call", w)
        self.assertEqual(0, s.core.waits, "the wait itself was not run (the earlier reply is its reply)")
        # the next wait is an ordinary one
        self.assertEqual("DECISION #7", s.call("wait_for_turn", {"timeout_s": 1}))

    def test_a_call_while_the_earlier_one_still_works_is_not_run(self):
        # an act still carrying out its steps (no wait the release can end)
        s = slow_session()
        s.call("act", {"plan": ["end"]})
        out = s.call("state", {"detail": "full"})
        self.assertTrue(out.startswith(STILL_RUNNING), out)
        self.assertIn("earlier act call", out)
        self.assertIn("this state call was not run", out)
        self.assertEqual(1, s.core.acts)
        s.core.release.set()
        time.sleep(0.1)
        # a read-only call runs and says the act's reply is owed; the next wait returns it
        out = s.call("state", {"detail": "brief"})
        self.assertIn("STATE brief", out)
        self.assertIn("the reply of your earlier act call is waiting for you", out)
        self.assertNotIn("PLAN DONE", out)
        w = s.call("wait_for_turn", {})
        self.assertIn("PLAN DONE", w)
        self.assertEqual("STATE brief", s.call("state", {"detail": "brief"}))

    def test_an_act_sent_with_a_reply_owed_is_not_run(self):
        s = slow_session()
        s.call("act", {"plan": ["a"]})
        s.core.release.set()
        time.sleep(0.1)
        out = s.call("act", {"plan": ["b"]})
        self.assertIn("PLAN DONE ['a']", out)
        self.assertIn("this act call was not run", out)
        self.assertEqual(1, s.core.acts)

    def test_a_call_in_time_is_unchanged_and_raises_as_before(self):
        s = slow_session(bound=5.0)
        self.assertEqual("STATE full", s.call("state", {"detail": "full"}))
        with self.assertRaises(RuntimeError):
            s.call("state", {"detail": "boom"})
        self.assertIsNone(s.job, "nothing parked")

    def test_an_error_of_a_parked_call_is_its_reply(self):
        s = slow_session()

        def boom(plan):
            s.core.release.wait(30)
            raise RuntimeError("the plan broke")

        s.core.act = boom
        s.call("act", {"plan": ["x"]})
        s.core.release.set()
        time.sleep(0.1)
        self.assertIn("error: the plan broke", s.call("wait_for_turn", {}))

    def test_the_deadline_counts_from_the_request(self):
        s = slow_session(bound=30.0)
        t0 = time.monotonic()
        out = s.call("act", {"plan": ["end"]}, deadline=time.monotonic() + 0.2)
        self.assertLess(time.monotonic() - t0, 2.0)
        self.assertTrue(out.startswith(STILL_RUNNING))
        s.core.release.set()


class TestKilledClient(unittest.TestCase):
    """LD3-2 (b): a pilot killed its client during a wait; the seat's later calls must not queue behind it."""

    def blocked(self, reply="STATUS: waiting (again)", fn="wait_for_turn"):
        s = slow_session(bound=10.0)
        s.core.block_waits = True
        s.core.wait_reply = reply
        if fn == "act":
            # an act folding through the opponent's play: it waits like a wait does

            def act(plan):
                s.core.acts += 1
                return "PLAN " + str(plan) + "\n" + s.core.wait_for_turn(60)

            s.core.act = act
        out = {}
        args = {"timeout_s": 60} if fn == "wait_for_turn" else {"plan": ["end"]}
        t = threading.Thread(target=lambda: out.update(r=s.call(fn, args)), daemon=True)
        t.start()
        time.sleep(0.2)
        self.assertIsNotNone(s.job, "PRECONDITION: the call is blocked")
        return s, t, out

    def test_a_read_only_call_does_not_queue_behind_a_blocked_wait(self):
        for fn, args, want in (("state", {"detail": "brief"}, "STATE brief"), ("summary", {}, "summary")):
            s, t, out = self.blocked()
            s.summary = lambda: {"summary": True}
            t0 = time.monotonic()
            got = s.call(fn, args)
            # catches: the read-only call waiting out the old wait behind the session
            self.assertLess(time.monotonic() - t0, 2.0, fn)
            self.assertIn(want, got)
            t.join(5)
            self.assertTrue(out["r"].startswith(SUPERSEDED), out["r"])
            self.assertEqual([], s.owed, "a released wait that read nothing is not owed")

    def test_a_new_wait_supersedes_the_blocked_one(self):
        s, t, out = self.blocked()
        t0 = time.monotonic()
        s.core.block_waits = False  # the new wait finds its decision
        got = s.call("wait_for_turn", {"timeout_s": 60})
        self.assertLess(time.monotonic() - t0, 2.0)
        self.assertEqual("DECISION #7", got, "the new wait reads the game itself")
        t.join(5)
        self.assertTrue(out["r"].startswith(SUPERSEDED))
        self.assertEqual(2, s.core.waits)

    def test_a_released_wait_that_read_something_is_owed_to_the_next_wait(self):
        s, t, out = self.blocked(reply="EVENTS: E1 moved\nDECISION #9")
        got = s.call("state", {"detail": "brief"})
        self.assertIn("STATE brief", got)
        t.join(5)
        self.assertEqual(1, len(s.owed))
        w = s.call("wait_for_turn", {"timeout_s": 1})
        self.assertIn("DECISION #9", w, "nothing it read is lost")
        self.assertIn("E1 moved", w)

    def test_a_blocked_act_is_released_and_its_reply_owed(self):
        s, t, out = self.blocked(fn="act")
        t0 = time.monotonic()
        got = s.call("wait_for_turn", {"timeout_s": 60})
        self.assertLess(time.monotonic() - t0, 2.0)
        self.assertIn("PLAN ['end']", got, "the act's outcome reaches the new wait")
        t.join(5)
        self.assertTrue(out["r"].startswith(SUPERSEDED))

    def test_the_two_seat_adapter_wait_is_released(self):
        from two_seats import SeatAdapter

        class G:
            final = None
            stopped = False
            pending = "player1"
            cv = threading.Condition()
            stats = {"player2": {"waiting_s": 0.0}}

        ad = SeatAdapter.__new__(SeatAdapter)
        ad.game, ad.seat = G(), "player2"
        ad.interrupt = threading.Event()
        threading.Timer(0.2, ad.interrupt.set).start()
        t0 = time.monotonic()
        r = ad.decision(30)
        # catches: the opponent's turn holding a released wait for its whole timeout
        self.assertLess(time.monotonic() - t0, 2.0)
        self.assertEqual("waiting", r["status"])

    def test_the_mod_adapter_wait_is_released(self):
        ad = HttpAdapter(poll_hold_s=0.05, log=lambda s: None)
        ad.interrupt = threading.Event()
        threading.Timer(0.2, ad.interrupt.set).start()
        t0 = time.monotonic()
        r = ad.decision(30)
        self.assertLess(time.monotonic() - t0, 2.0)
        self.assertEqual("waiting", r["status"])


class TestClientTimeout(unittest.TestCase):
    """LD3-2: the CLI client turns its own timeout into one line (no traceback)."""

    def test_a_bridge_that_never_answers_reads_still_running(self):
        srv = socket.socket()
        srv.bind(("127.0.0.1", 0))
        srv.listen(1)
        port = srv.getsockname()[1]
        held = []
        th = threading.Thread(target=lambda: held.append(srv.accept()), daemon=True)
        th.start()
        tf = Path(tempfile.mkdtemp()) / "token"
        tf.write_text("tok", encoding="utf-8")
        real = cli.CLIENT_TIMEOUT_S
        cli.CLIENT_TIMEOUT_S = 0.5
        try:
            out = cli.call(port, "act", {"plan": ["end"]}, tf)
        finally:
            cli.CLIENT_TIMEOUT_S = real
            srv.close()
            for conn, _addr in held:
                conn.close()
            tf.unlink()
        self.assertTrue(out.startswith("still waiting:"), out)
        self.assertIn("act call", out)
        self.assertIn("call wait again", out)
        self.assertEqual(1, len(out.splitlines()))

    def test_no_bridge_is_one_error_line(self):
        s = socket.socket()
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
        s.close()
        tf = Path(tempfile.mkdtemp()) / "token"
        tf.write_text("tok", encoding="utf-8")
        try:
            out = cli.call(port, "state", {}, tf)
        finally:
            tf.unlink()
        self.assertTrue(out.startswith("error: the agent bridge"), out)


def call(ad, route, body, token=None):
    h = dict(JSON_H)
    if token:
        h["Authorization"] = f"Bearer {token}"
    return ad.handle(route, h, json.dumps(body).encode())


class TestSlowQuery(unittest.TestCase):
    """LD3-3: a query the slow table has not answered within its bound."""

    def setUp(self):
        self.ad = HttpAdapter(poll_hold_s=0.05, query_timeout_s=0.3, log=lambda s: None)
        self.ad.new_code()
        st, r = call(self.ad, "/pair", {"code": self.ad.pairing.code})
        self.tok = r["token"]
        st, _ = call(self.ad, "/hello", {"game_id": "gLD3a", "seat": "player2", "protocol": 1}, self.tok)
        self.assertEqual(st, 200)

    def tearDown(self):
        self.ad.stop()

    def poll(self):
        return call(self.ad, "/poll", {"game_id": "gLD3a"}, self.tok)[1]

    def result(self, qid, res):
        return call(self.ad, "/query_result", {"game_id": "gLD3a", "qid": qid, "result": res}, self.tok)

    def test_the_default_bound_fits_a_slow_table(self):
        # live drive 3: a `state full` took 27 s; the old bound was 30 s
        self.assertGreaterEqual(QUERY_TIMEOUT_S, 60)

    def test_still_computing_then_the_same_query_gets_the_same_result(self):
        r = self.ad.query("kill_plan", target="ALL")
        self.assertTrue(r.get("still_computing"), r)
        self.assertIn("still computing this query", r["error"])
        self.assertNotIn("did not answer", r["error"])
        item = self.poll()
        self.assertEqual("query", item["kind"])
        # the work finishes after the bound: the result is kept for the same query
        self.result(item["qid"], {"text": "KILL PLANS (one line per enemy): E1: kill 40%"})
        r2 = self.ad.query("kill_plan", target="ALL")
        self.assertEqual({"text": "KILL PLANS (one line per enemy): E1: kill 40%"}, r2)
        self.assertEqual("idle", self.poll()["kind"], "the game was not asked twice")
        self.assertEqual(1, self.ad.stats["queries"])
        self.assertEqual({}, self.ad.q_pending)
        self.assertEqual({}, self.ad.results)

    def test_asked_again_while_still_computing_waits_on_the_same_query(self):
        self.assertEqual({}, self.ad.view(None, full=True))  # still computing: the view falls back to the decision's
        item = self.poll()
        self.assertEqual({"op": "view", "active": None, "full": True}, item["req"])
        out = {}
        t = threading.Thread(target=lambda: out.update(r=self.ad._ask(item["req"])), daemon=True)
        t.start()
        time.sleep(0.1)
        self.assertEqual("idle", self.poll()["kind"], "not sent again")
        self.result(item["qid"], {"view": {"round": 3}})
        t.join(5)
        self.assertEqual({"view": {"round": 3}}, out["r"])

    def test_a_new_decision_makes_the_late_result_stale(self):
        self.ad.query("kill_plan", target="ALL")
        item = self.poll()
        d = {"status": "decision", "id": 4, "gen": 1, "options": [{"code": "1", "label": "end"}], "view": {}}
        self.assertEqual(200, call(self.ad, "/decision", dict(d, game_id="gLD3a"), self.tok)[0])
        self.ad.query("kill_plan", target="ALL")  # a new query: the state moved on
        item2 = self.poll()
        self.assertEqual("query", item2["kind"])
        self.assertNotEqual(item["qid"], item2["qid"])
        self.result(item["qid"], {"text": "OLD"})
        self.assertNotIn(item["qid"], self.ad.results, "a stale late result is dropped, never held")
        self.result(item2["qid"], {"text": "NEW"})
        self.assertEqual({"text": "NEW"}, self.ad.query("kill_plan", target="ALL"))

    def test_a_reconnect_ends_a_query_being_computed(self):
        self.ad.query("kill_plan", target="ALL")
        self.poll()
        self.ad.new_code()
        st, r = call(self.ad, "/pair", {"code": self.ad.pairing.code})
        self.tok = r["token"]
        call(self.ad, "/hello", {"game_id": "gLD3a", "seat": "player2", "protocol": 1}, self.tok)
        self.assertEqual({}, self.ad.q_pending)
        self.ad.query("kill_plan", target="ALL")
        self.assertEqual("query", self.poll()["kind"], "asked afresh on the new link")


if __name__ == "__main__":
    unittest.main()
