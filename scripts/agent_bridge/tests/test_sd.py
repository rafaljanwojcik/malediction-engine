"""Stage 2 S-D: the HttpAdapter the TTS mod talks to (http_adapter.py) -- pairing, the route checks, and a fake of
the mod driving a decision -> answer -> query round trip over real localhost HTTP.

    python -m unittest scripts/agent_bridge/tests/test_sd.py -v
"""

from __future__ import annotations

import json
import sys
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
from adapter import BadValue  # noqa: E402
from http_adapter import CODE_TRIES, POLL_HOLD_S, HttpAdapter, ModServer, Pairing  # noqa: E402

JSON_H = {"Content-Type": "application/json"}


class FakeClock:
    def __init__(self):
        self.t = 1000.0

    def __call__(self):
        return self.t


def code_of(ad: HttpAdapter) -> str:
    return ad.pairing.code


def hdr(token=None, **extra):
    h = dict(JSON_H)
    if token:
        h["Authorization"] = f"Bearer {token}"
    h.update(extra)
    return h


def call(ad, route, body, token=None, **extra):
    memo = ad.__dict__.setdefault("_test_mod_memo", {})
    body = mod_echo(memo, route, body)
    st, r = ad.handle(route, hdr(token, **extra), json.dumps(body).encode())
    mod_echo(memo, route, body, r)
    return st, r


def mod_echo(memo, route, body, reply=None):
    """(S178 round 7, REVIEW7B K-C) what lua/agent_link.lua AL._deliver does: a /delivered names the generation and the
    bridge's sequence number of the answer it acknowledges (the last answer item a poll handed the mod, for that
    id). `memo` is the test mod's own memory (a dict). Called before a post (reply None) and after a poll."""
    if reply is not None:
        if route == "/poll" and isinstance(reply, dict) and reply.get("kind") == "answer":
            memo["last_answer"] = reply
        return body
    if route == "/hello" and body.get("protocol") == 1:
        # (round 8, M-E) the mod this helper models echoes the answer numbers: it speaks protocol 2 (a protocol-1
        # mod's acks are matched the old way: tests/test_r8.py)
        body = dict(body, protocol=2)
    last = memo.get("last_answer")
    if route == "/delivered" and "seq" not in body and last and last.get("id") == body.get("id"):
        body = dict(body, seq=last.get("seq"), gen=body.get("gen", last.get("gen")))
    return body


def decision(i=1, gen=1, events=None, refused=None, reason=None):
    d = {
        "status": "decision",
        "id": i,
        "gen": gen,
        "seat": "player2",
        "type": "action_choose_action",
        "unit": "M1",
        "options": [{"code": "1", "label": "end the activation", "kind": "end"}, {"code": "2", "label": "move"}],
        "view": {"round": 2, "units": []},
        "events": events or [],
    }
    if refused:
        d["refused"], d["reason"] = True, reason
    return d


class TestPairing(unittest.TestCase):
    def test_a_code_works_once(self):
        p = Pairing(FakeClock())
        c = p.issue()
        self.assertRegex(c, r"^\d{6}$")
        self.assertEqual(p.verify(c)[0], 200)
        self.assertEqual(p.verify(c)[0], 410, "used once")

    def test_the_code_expires_after_5_minutes(self):
        clk = FakeClock()
        p = Pairing(clk)
        c = p.issue()
        clk.t += 299
        self.assertTrue(p.live())
        clk.t += 2
        self.assertFalse(p.live())
        self.assertEqual(p.verify(c)[0], 410)

    def test_five_wrong_codes_lock_pairing_until_restart(self):
        p = Pairing(FakeClock())
        c = p.issue()
        wrong = "000000" if c != "000000" else "111111"
        lefts = []
        for _ in range(CODE_TRIES - 1):
            st, r = p.verify(wrong)
            self.assertEqual(st, 403)
            lefts.append(r["tries_left"])
        self.assertEqual(lefts, [4, 3, 2, 1])
        self.assertEqual(p.verify(wrong)[0], 423)
        self.assertEqual(p.verify(c)[0], 423, "the right code is refused once locked")
        self.assertIsNone(p.issue(), "no new code while locked")

    def test_a_malformed_code_is_400_and_costs_no_try(self):
        p = Pairing(FakeClock())
        p.issue()
        for bad in ("12345", "1234567", "abcdef", 123456, None, "12 456"):
            self.assertEqual(p.verify(bad)[0], 400, repr(bad))
        self.assertEqual(p.wrong, 0)


class TestRoutes(unittest.TestCase):
    """The checks on every mod route (handle(), no socket)."""

    def setUp(self):
        self.clk = FakeClock()
        self.ad = HttpAdapter(clock=self.clk, poll_hold_s=0.05, log=lambda s: None)
        self.ad.new_code()

    def pair(self):
        st, r = call(self.ad, "/pair", {"code": code_of(self.ad)})
        self.assertEqual(st, 200)
        return r["token"]

    def test_pair_returns_a_token_and_never_the_code(self):
        tok = self.pair()
        self.assertGreaterEqual(len(tok), 32)
        st, r = call(self.ad, "/pair_request", {})
        self.assertEqual(st, 200)
        self.assertNotIn("code", json.dumps(r))

    def test_origin_is_403_on_every_route(self):
        for route in ("/pair", "/pair_request", "/hello", "/decision", "/poll", "/bye"):
            st, _ = call(self.ad, route, {}, Origin="http://evil.example")
            self.assertEqual(st, 403, route)

    def test_a_body_that_is_not_json_is_415_or_400(self):
        st, _ = self.ad.handle("/pair", {"Content-Type": "text/plain"}, b'{"code":"1"}')
        self.assertEqual(st, 415)
        st, _ = self.ad.handle("/pair", {"Content-Type": "application/x-www-form-urlencoded"}, b"code=1")
        self.assertEqual(st, 415)
        st, _ = self.ad.handle("/pair", JSON_H, b"{not json")
        self.assertEqual(st, 400)
        st, _ = self.ad.handle("/pair", JSON_H, b"[1,2]")
        self.assertEqual(st, 400)
        st, _ = self.ad.handle("/pair", JSON_H, b"x" * (1024 * 1024 + 1))
        self.assertEqual(st, 413)

    def test_a_token_on_every_route_but_pair(self):
        tok = self.pair()
        for route in ("/hello", "/decision", "/poll", "/delivered", "/query_result", "/bye"):
            self.assertEqual(call(self.ad, route, {"game_id": "g0001"})[0], 401, route)
            self.assertEqual(call(self.ad, route, {"game_id": "g0001"}, token="x" * 43)[0], 401, route)
            self.assertEqual(
                self.ad.handle(route, {"Content-Type": "application/json", "Authorization": tok}, b"{}")[0],
                401,
                route + " (no Bearer)",
            )
        self.assertEqual(call(self.ad, "/hello", {"game_id": "g0001", "seat": "player2"}, token=tok)[0], 200)
        self.assertEqual(call(self.ad, "/nope", {}, token=tok)[0], 404)

    def test_a_second_game_id_is_409_until_bye(self):
        tok = self.pair()
        self.assertEqual(call(self.ad, "/hello", {"game_id": "gA001", "seat": "player2"}, token=tok)[0], 200)
        self.assertEqual(call(self.ad, "/hello", {"game_id": "gB002", "seat": "player2"}, token=tok)[0], 409)
        self.assertEqual(call(self.ad, "/decision", dict(decision(), game_id="gB002"), token=tok)[0], 409)
        self.assertEqual(call(self.ad, "/bye", {"game_id": "gA001", "reason": "cancel"}, token=tok)[0], 200)
        self.assertEqual(call(self.ad, "/hello", {"game_id": "gB002", "seat": "player2"}, token=tok)[0], 200)

    def test_a_new_pairing_may_start_a_new_game_id(self):
        """The player left a game without an end and paired again for a new one: the new id replaces the old."""
        tok = self.pair()
        self.assertEqual(call(self.ad, "/hello", {"game_id": "gA001", "seat": "player2"}, token=tok)[0], 200)
        call(self.ad, "/decision", dict(decision(), game_id="gA001"), token=tok)
        self.ad.new_code()
        self.ad.notices()
        tok2 = self.pair()
        self.assertEqual(call(self.ad, "/hello", {"game_id": "gC003", "seat": "player2"}, token=tok2)[0], 200)
        self.assertTrue(any("NEW game" in s for s in self.ad.notices()))
        self.assertEqual(self.ad.decision(0.05), {"status": "waiting"}, "the old game's decision is gone")
        self.assertEqual(call(self.ad, "/hello", {"game_id": "gD004", "seat": "player2"}, token=tok2)[0], 409)

    def test_hello_checks_its_fields(self):
        tok = self.pair()
        for body in (
            {"game_id": "g", "seat": "player2"},
            {"game_id": "g 1", "seat": "player2"},
            {"game_id": "g0001", "seat": "player1"},
            {"game_id": 5, "seat": "player2"},
        ):
            self.assertEqual(call(self.ad, "/hello", body, token=tok)[0], 400, repr(body))

    def test_a_new_pairing_replaces_the_token(self):
        old = self.pair()
        self.ad.new_code()
        new = self.pair()
        self.assertNotEqual(old, new)
        self.assertEqual(call(self.ad, "/hello", {"game_id": "g0001", "seat": "player2"}, token=old)[0], 401)
        self.assertEqual(call(self.ad, "/hello", {"game_id": "g0001", "seat": "player2"}, token=new)[0], 200)

    def test_pair_request_issues_a_code_only_when_none_is_live_and_rate_limited(self):
        self.ad.notices()
        self.assertFalse(call(self.ad, "/pair_request", {})[1]["issued"], "a live code: none issued")
        self.pair()  # the code is used
        self.clk.t += 11
        self.assertTrue(call(self.ad, "/pair_request", {})[1]["issued"])
        notes = self.ad.notices()
        self.assertTrue(any("PAIRING CODE" in s for s in notes), notes)
        self.pair()
        self.clk.t += 2
        self.assertFalse(call(self.ad, "/pair_request", {})[1]["issued"], "at most one per 10 s")

    def test_the_server_binds_127_0_0_1(self):
        srv = ModServer(HttpAdapter(log=lambda s: None), port=0)
        try:
            self.assertEqual(srv.httpd.server_address[0], "127.0.0.1")
        finally:
            srv.close()


class FakeMod:
    """The mod's side over real HTTP (what lua/agent_link.lua does): POST JSON with the token."""

    def __init__(self, port: int):
        self.base = f"http://127.0.0.1:{port}"
        self.token = None
        self.game_id = "g0123abcd"

    def post(self, route, body, timeout=10):
        self.__dict__.setdefault("memo", {})
        body = mod_echo(self.memo, route, body)
        st, r = self._post(route, body, timeout)
        mod_echo(self.memo, route, body, r)
        return st, r

    def _post(self, route, body, timeout=10):
        h = dict(JSON_H)
        if self.token:
            h["Authorization"] = f"Bearer {self.token}"
        req = urllib.request.Request(self.base + route, data=json.dumps(body).encode(), headers=h, method="POST")
        try:
            with urllib.request.urlopen(req, timeout=timeout) as r:
                return r.status, json.loads(r.read())
        except urllib.error.HTTPError as e:
            return e.code, json.loads(e.read() or b"{}")

    def pair(self, code):
        st, r = self.post("/pair", {"code": code})
        assert st == 200, (st, r)
        self.token = r["token"]
        st, r = self.post("/hello", {"game_id": self.game_id, "seat": "player2", "protocol": 1})
        assert st == 200, (st, r)
        return r

    def decision(self, **kw):
        return self.post("/decision", dict(decision(**kw), game_id=self.game_id))

    def poll(self):
        return self.post("/poll", {"game_id": self.game_id})


class TestEndToEnd(unittest.TestCase):
    """A fake of the mod and the agent's adapter, over real localhost HTTP."""

    def setUp(self):
        self.ad = HttpAdapter(poll_hold_s=2.0, query_timeout_s=5.0, log=lambda s: None)
        self.srv = ModServer(self.ad, port=0)
        self.ad.start()
        self.mod = FakeMod(self.srv.port)

    def tearDown(self):
        self.ad.stop()

    def in_thread(self, fn, *a, **kw):
        out = {}

        def run():
            try:
                out["r"] = fn(*a, **kw)
            except Exception as e:  # surfaced by the test
                out["e"] = e

        t = threading.Thread(target=run, daemon=True)
        t.start()
        return t, out

    def test_decision_answer_query_round_trip(self):
        notes = self.ad.notices()
        self.assertTrue(any("PAIRING CODE" in s and code_of(self.ad) in s for s in notes), notes)
        self.assertEqual(self.ad.decision(0.2), {"status": "waiting"}, "nothing before the mod connects")
        hello = self.mod.pair(code_of(self.ad))
        self.assertTrue(hello["ok"])
        self.assertEqual(self.mod.decision(i=1, events=['E1 (Raider) moved 6.0" to (1.0,2.0)'])[0], 200)
        d = self.ad.decision(2.0)
        self.assertEqual(d["status"], "decision")
        self.assertEqual(d["id"], 1)
        self.assertEqual(d["events"], ['E1 (Raider) moved 6.0" to (1.0,2.0)'])
        self.assertEqual(self.ad.decision(0.1)["events"], [], "the same open decision, its events read once")
        # the agent answers code 1; the answer waits for the mod's next decision
        t, out = self.in_thread(self.ad.answer, 1, code="1", timeout_s=10)
        st, item = self.mod.poll()
        self.assertEqual((st, item["kind"], item["id"], item["gen"], item["code"]), (200, "answer", 1, 1, "1"))
        self.assertEqual(self.mod.post("/delivered", {"game_id": self.mod.game_id, "id": 1, "ok": True})[0], 200)
        self.assertEqual(self.mod.decision(i=2, events=["player1 ends the activation"])[0], 200)
        t.join(10)
        r = out["r"]
        self.assertEqual(r["delivered"], "end the activation")
        self.assertEqual(r["next"]["id"], 2)
        self.assertEqual(r["events"], ["player1 ends the activation"])
        self.assertNotIn("events", r["next"])
        # a query: the agent asks, the mod answers on its next poll
        t, out = self.in_thread(self.ad.query, "reach", unit="M1")
        st, item = self.mod.poll()
        self.assertEqual(item["kind"], "query")
        self.assertEqual(item["req"], {"op": "reach", "unit": "M1"})
        self.mod.post("/query_result", {"game_id": self.mod.game_id, "qid": item["qid"], "result": {"reach": []}})
        t.join(10)
        self.assertEqual(out["r"], {"reach": []})
        # the view is a query too
        t, out = self.in_thread(self.ad.view, "M1")
        st, item = self.mod.poll()
        self.assertEqual(item["req"], {"op": "view", "active": "M1", "full": False})
        self.mod.post(
            "/query_result", {"game_id": self.mod.game_id, "qid": item["qid"], "result": {"view": {"round": 2}}}
        )
        t.join(10)
        self.assertEqual(out["r"], {"round": 2})
        # an idle poll reports when the agent last called
        st, item = self.mod.poll()
        self.assertEqual(item["kind"], "idle")
        self.assertIsInstance(item["agent_seen_s"], int)

    def test_a_refused_answer_and_a_stale_id(self):
        self.mod.pair(code_of(self.ad))
        self.mod.decision(i=5, gen=2)
        self.ad.decision(1.0)
        self.assertIn("stale", self.ad.answer(4, code="1", timeout_s=1)["error"])
        with self.assertRaises(BadValue):
            self.ad.answer(5, value={"action": "lua"}, timeout_s=1)
        with self.assertRaises(BadValue):
            self.ad.answer(5, code="1; os.exit()", timeout_s=1)
        # refused by the engine (Bot.remote_answer false): the same decision comes back to answer
        t, out = self.in_thread(self.ad.answer, 5, value={"action": "move", "destination": [1, 2]}, timeout_s=10)
        st, item = self.mod.poll()
        self.assertEqual(item["value"], {"action": "move", "destination": [1.0, 1.1, 2.0]})
        self.mod.post("/delivered", {"game_id": self.mod.game_id, "id": 5, "ok": False, "reason": "off the board"})
        t.join(10)
        self.assertTrue(out["r"]["refused"])
        self.assertEqual(out["r"]["reason"], "off the board")
        self.assertEqual(out["r"]["next"]["id"], 5)
        # a re-raised refusal (the engine's re-send of the same id, refused) reads the same way
        t, out = self.in_thread(self.ad.answer, 5, code="2", timeout_s=10)
        self.mod.poll()
        self.mod.post("/delivered", {"game_id": self.mod.game_id, "id": 5, "ok": True})
        self.mod.decision(i=5, gen=2, refused=True, reason="reraised")
        t.join(10)
        self.assertTrue(out["r"]["refused"])
        self.assertEqual(out["r"]["reason"], "reraised")

    def test_an_answer_with_no_next_decision_returns_waiting(self):
        self.mod.pair(code_of(self.ad))
        self.mod.decision(i=1)
        self.ad.decision(1.0)
        t, out = self.in_thread(self.ad.answer, 1, code="1", timeout_s=1.0)
        self.mod.poll()
        self.mod.post("/delivered", {"game_id": self.mod.game_id, "id": 1, "ok": True})
        t.join(5)
        self.assertEqual(out["r"]["next"], {"status": "waiting"})
        self.assertEqual(self.ad.decision(0.1), {"status": "waiting"}, "an answered decision is not shown again")

    def test_switched_ends_the_game_for_the_agent(self):
        self.mod.pair(code_of(self.ad))
        self.mod.decision(i=3)
        self.mod.post("/bye", {"game_id": self.mod.game_id, "reason": "switched", "waited_s": 130})
        d = self.ad.decision(1.0)
        self.assertEqual(d["status"], "over")
        self.assertTrue(d["switched"])
        self.assertIn("switched player2 to the built-in bot (Normal) after 2:10", d["reason"])
        self.assertTrue(any(s.startswith("SWITCHED:") for s in self.ad.notices()))
        self.assertIn("error", self.ad.answer(3, code="1", timeout_s=0.5))
        # a new game may connect now
        self.mod.game_id = "gNEW1234"
        self.assertEqual(self.mod.post("/hello", {"game_id": "gNEW1234", "seat": "player2"})[0], 200)

    def test_game_over(self):
        self.mod.pair(code_of(self.ad))
        result = {"winner": "player1", "reason": "mastery", "round": 6, "mastery": {"player1": 50, "player2": 30}}
        self.mod.post("/bye", {"game_id": self.mod.game_id, "reason": "over", "result": result})
        d = self.ad.decision(1.0)
        self.assertEqual((d["status"], d["winner"], d["round"]), ("over", "player1", 6))

    def test_a_reload_resumes_the_game_by_its_id(self):
        self.mod.pair(code_of(self.ad))
        self.mod.decision(i=7)
        self.ad.decision(0.5)
        # the mod reloads: no token; it asks for a code, the agent's next reply shows it, the player types it
        self.mod.token = None
        self.ad.pairing.code = None
        self.ad.last_code_at = -1e9
        self.ad.notices()
        st, r = self.mod.post("/pair_request", {})
        self.assertTrue(r["issued"])
        notes = self.ad.notices()
        self.assertTrue(any(code_of(self.ad) in s for s in notes), notes)
        hello = self.mod.pair(code_of(self.ad))
        self.assertTrue(hello["resumed"])
        self.assertTrue(any("reconnected" in s for s in self.ad.notices()))
        self.assertEqual(self.ad.decision(0.1), {"status": "waiting"}, "the old decision waits for the re-send")
        self.mod.decision(i=8, gen=3)
        self.assertEqual(self.ad.decision(1.0)["id"], 8)

    def test_one_poll_held_beside_a_post(self):
        """The mod keeps a poll held while it posts a decision (two lanes): the post is not blocked by the poll."""
        self.mod.pair(code_of(self.ad))
        t, out = self.in_thread(self.mod.poll)
        time.sleep(0.2)
        t0 = time.monotonic()
        self.assertEqual(self.mod.decision(i=1)[0], 200)
        self.assertLess(time.monotonic() - t0, 1.0)
        t.join(5)
        self.assertEqual(out["r"][1]["kind"], "idle")


class TestCoreOverHttp(unittest.TestCase):
    """The agent-facing Core on the HttpAdapter, the mod a fake that keeps polling (as agent_link.lua does): a
    wait_for_turn renders the decision with the view fetched by query, and an act's 'end' travels as an answer."""

    VIEW = {
        "round": 2,
        "phase": "action",
        "me": {"seat": "player2", "mastery": 3, "echo": 4, "deck": 20},
        "opp": {"seat": "player1", "mastery": 1, "echo": 5, "hand_size": 4, "deck": 21},
        "units": [{"id": "M1", "name": "Boneclaw Raider", "hp": 12, "max_hp": 12, "x": 0, "z": 0, "mine": True}],
    }

    def setUp(self):
        from core import Core

        self.ad = HttpAdapter(poll_hold_s=0.5, query_timeout_s=5.0, log=lambda s: None)
        self.srv = ModServer(self.ad, port=0)
        self.ad.start()
        self.mod = FakeMod(self.srv.port)
        self.mod.pair(code_of(self.ad))
        self.core = Core(self.ad)
        self.stop = False
        self.answers = []
        self.queries = []
        self.loop = threading.Thread(target=self.run_mod, daemon=True)
        self.loop.start()

    def run_mod(self):
        while not self.stop:
            try:
                st, item = self.mod.poll()
            except OSError:
                return
            if st != 200:
                return
            if item.get("kind") == "query":
                self.queries.append(item["req"])
                res = {"view": self.VIEW} if item["req"]["op"] == "view" else {"error": "not in this fake"}
                self.mod.post("/query_result", {"game_id": self.mod.game_id, "qid": item["qid"], "result": res})
            elif item.get("kind") == "answer":
                self.answers.append(item)
                self.mod.post("/delivered", {"game_id": self.mod.game_id, "id": item["id"], "ok": True})
                self.mod.decision(i=item["id"] + 1, events=["player1 moved"])

    def tearDown(self):
        self.stop = True
        self.ad.stop()
        self.loop.join(5)

    def test_wait_and_act(self):
        self.mod.decision(i=1)
        text = self.core.wait_for_turn(5)
        self.assertIn("OPTIONS:", text)
        self.assertIn("end the activation", text)
        self.assertTrue(any(q["op"] == "view" for q in self.queries), self.queries)
        out = self.core.act(["end"])
        self.assertEqual(len(self.answers), 1, out)
        self.assertEqual(self.answers[0]["id"], 1)
        self.assertEqual(self.answers[0]["code"], "1")


class TestFixRound(unittest.TestCase):
    """The S-D fix round (docs/progress/phase_4f.md section 7): each finding's example, on handle() (no socket)."""

    def setUp(self):
        self.clk = FakeClock()
        self.ad = HttpAdapter(clock=self.clk, poll_hold_s=0.05, log=lambda s: None)
        self.ad.new_code()
        self.ad.notices()

    def pair(self, gid="gA001"):
        if not self.ad.pairing.live():
            self.ad.new_code()
        st, r = call(self.ad, "/pair", {"code": code_of(self.ad)})
        self.assertEqual(st, 200, r)
        self.tok = r["token"]
        st, r = call(self.ad, "/hello", {"game_id": gid, "seat": "player2"}, token=self.tok)
        self.assertEqual(st, 200, r)
        self.gid = gid
        return r

    def post(self, route, body):
        return call(self.ad, route, dict(body, game_id=self.gid), token=self.tok)

    def poll(self):
        return self.post("/poll", {})[1]

    def answer_in_thread(self, *a, **kw):
        out = {}

        def run():
            out["r"] = self.ad.answer(*a, **kw)

        t = threading.Thread(target=run, daemon=True)
        t.start()
        return t, out

    def wait_outbox(self):
        for _ in range(200):
            if self.ad.outbox:
                return
            time.sleep(0.01)
        self.fail("nothing queued")

    # B1 ------------------------------------------------------------------
    def test_b1_a_second_bind_on_the_port_fails(self):
        import socket

        srv = ModServer(HttpAdapter(log=lambda s: None), port=0)
        try:
            with self.assertRaises(OSError):
                ModServer(HttpAdapter(log=lambda s: None), port=srv.port).close()
            s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            try:
                s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                with self.assertRaises(OSError):
                    s.bind(("127.0.0.1", srv.port))
            finally:
                s.close()
        finally:
            srv.close()

    def test_b1_the_cli_host_refuses_a_second_bind_too(self):
        from http.server import BaseHTTPRequestHandler

        import cli

        class H(BaseHTTPRequestHandler):
            pass

        a = cli.make_httpd(0, H)
        try:
            self.assertEqual(H.timeout, cli.HANDLER_TIMEOUT_S, "a socket timeout on the host's handlers")
            with self.assertRaises(OSError):
                cli.make_httpd(a.server_address[1], H).server_close()
        finally:
            a.server_close()

    # B2 ------------------------------------------------------------------
    def test_b2_a_new_game_after_a_bye_is_not_over(self):
        self.pair()
        self.post("/decision", decision(i=4))
        self.assertEqual(self.post("/bye", {"reason": "over", "result": {"winner": "player1"}})[0], 200)
        self.assertEqual(self.ad.decision(0.05)["status"], "over")
        self.assertEqual(call(self.ad, "/hello", {"game_id": "gB002", "seat": "player2"}, token=self.tok)[0], 200)
        self.gid = "gB002"
        self.assertEqual(self.ad.decision(0.05), {"status": "waiting"}, "neither the old end nor the old decision")
        self.post("/decision", decision(i=1))
        self.assertEqual(self.ad.decision(0.05)["id"], 1)
        # a switch, then a new game
        self.post("/bye", {"reason": "switched", "waited_s": 3})
        call(self.ad, "/hello", {"game_id": "gC003", "seat": "player2"}, token=self.tok)
        self.gid = "gC003"
        self.assertEqual(self.ad.decision(0.05), {"status": "waiting"})

    def test_b2_the_game_that_ended_saying_hello_again_keeps_its_end(self):
        """A reloaded save of the game that ended (the same game id) ends again on its own bye.

        Amended in the verifier round (V1, docs/progress/phase_4f.md section 7): this test used to expect the end to
        survive the fresh pairing's hello by itself, which made a save from BEFORE the end a dead end (the agent was
        told "over" while the mod waited for an answer). A reloaded FINISHED game re-sends its own bye "over" after
        its hello (AL._game_over on a fresh VM), so that is what keeps its end now."""
        self.pair()
        self.post("/bye", {"reason": "over", "result": {"winner": "player2"}})
        self.ad.new_code()
        self.pair()  # the same id, gA001
        self.post("/bye", {"reason": "over", "result": {"winner": "player2"}})
        d = self.ad.decision(0.05)
        self.assertEqual((d["status"], d["winner"]), ("over", "player2"))

    # B3 / B5 -------------------------------------------------------------
    def test_b3_an_answer_whose_poll_reply_was_lost_is_handed_out_again(self):
        """Amended after live_setup_g1 (fault 1, docs/dev/agent_bridge.md "Live game live_setup_g1"): this test used
        to let the mod fall silent after the serving poll and expected the decision re-opened at the call's deadline.
        A silent mod is also what a frozen or backgrounded TTS looks like, and there the game HAD taken the answer
        (#48, #60). A lost reply is now the mod's next poll naming an older answer (`got`): it is handed out again."""
        self.pair()
        self.post("/decision", decision(i=1))
        self.ad.decision(0.05)
        t, out = self.answer_in_thread(1, code="1", timeout_s=2)
        self.wait_outbox()
        item = self.post("/poll", {"got": 0})[1]  # handed out; the reply is "lost": the mod never receives it
        self.assertEqual(item["kind"], "answer")
        again = self.post("/poll", {"got": 0})[1]
        self.assertEqual((again["kind"], again["code"], again["seq"]), ("answer", "1", item["seq"]), "sent again")
        self.post("/delivered", {"id": 1, "gen": 1, "ok": True, "seq": item["seq"]})
        self.post("/decision", decision(i=2))
        t.join(5)
        self.assertNotIn("error", out["r"])
        self.assertEqual(out["r"]["next"]["id"], 2)

    def test_b3_an_acknowledged_answer_with_no_next_decision_is_not_reopened(self):
        self.pair()
        self.post("/decision", decision(i=1))
        self.ad.decision(0.05)
        t, out = self.answer_in_thread(1, code="1", timeout_s=0.4)
        self.wait_outbox()
        self.poll()
        self.post("/delivered", {"id": 1, "ok": True})
        t.join(5)
        self.assertEqual(self.ad.decision(0.05), {"status": "waiting"}, "delivered: the opponent plays now")

    def test_b3_an_answer_not_picked_up_stays_queued(self):
        self.pair()
        self.post("/decision", decision(i=1))
        self.ad.decision(0.05)
        r = self.ad.answer(1, code="1", timeout_s=0.2)
        self.assertEqual(r["next"], {"status": "waiting"})
        self.assertTrue(any("not picked it up" in s for s in self.ad.notices()))
        self.assertEqual(self.poll()["kind"], "answer", "the mod picks it up late")

    def test_b5_a_reconnect_drops_a_queued_answer_and_says_so(self):
        self.pair()
        self.post("/decision", decision(i=1))
        self.ad.decision(0.05)
        t, out = self.answer_in_thread(1, code="1", timeout_s=3)
        self.wait_outbox()
        # the mod reloads before it polls: a new pairing, the same game id
        self.ad.new_code()
        self.pair()
        self.post("/decision", decision(i=1, gen=2))
        t.join(5)
        r = out["r"]
        self.assertNotIn("delivered", r, "nothing reached the game")
        self.assertIn("did not reach", r["error"])
        self.assertEqual(self.poll()["kind"], "idle", "the old answer is gone from the outbox")

    def test_b4_hello_clears_the_outbox(self):
        self.pair()
        out = {}
        t = threading.Thread(target=lambda: out.update(r=self.ad.query("reach", unit="M1")), daemon=True)
        t.start()
        self.wait_outbox()
        self.ad.new_code()
        self.pair()
        t.join(5)
        self.assertIn("reconnected", out["r"]["error"])
        self.assertEqual(self.poll()["kind"], "idle")

    # B4 ------------------------------------------------------------------
    def test_b4_an_answer_to_a_decision_that_changed_since_it_was_read_is_refused(self):
        self.pair()
        self.post("/decision", decision(i=3, gen=1))
        self.assertEqual(self.ad.decision(0.05)["gen"], 1)
        # a rewind: the same id again with a new generation, not yet read by the agent
        self.post("/decision", decision(i=3, gen=2))
        r = self.ad.answer(3, code="1", timeout_s=0.2)
        self.assertIn("changed", r["error"])
        self.assertEqual(len(self.ad.outbox), 0, "nothing was sent")
        d = self.ad.decision(0.05)
        self.assertEqual(d["gen"], 2)
        t, out = self.answer_in_thread(3, code="1", timeout_s=2)
        self.wait_outbox()
        self.assertEqual(self.poll()["gen"], 2, "the generation the agent read")
        self.post("/delivered", {"id": 3, "ok": True})
        t.join(5)

    def test_b4_a_resumed_hello_drops_the_decision_the_agent_read(self):
        self.pair()
        self.post("/decision", decision(i=3, gen=1))
        self.ad.decision(0.05)
        self.ad.new_code()
        self.assertTrue(self.pair()["resumed"])
        self.post("/decision", decision(i=3, gen=1))
        r = self.ad.answer(3, code="1", timeout_s=0.2)
        self.assertIn("changed", r["error"], "codes may have been renumbered: read it again first")
        self.assertEqual(self.ad.decision(0.05)["id"], 3)
        t, out = self.answer_in_thread(3, code="1", timeout_s=2)
        self.wait_outbox()
        self.assertEqual(self.poll()["kind"], "answer")
        self.post("/delivered", {"id": 3, "ok": True})
        t.join(5)

    def test_b4_the_same_decision_posted_twice_while_open_shows_its_events_once(self):
        self.pair()
        self.post("/decision", decision(i=1, events=["E1 moved"]))
        self.post("/decision", decision(i=1, events=["E1 moved"]))
        self.assertEqual(self.ad.decision(0.05)["events"], ["E1 moved"])
        # a refusal of the same id is news
        self.post("/decision", decision(i=1, events=["refused line"], refused=True, reason="unchanged"))
        self.assertEqual(self.ad.decision(0.05)["events"], ["refused line"])

    # B6 ------------------------------------------------------------------
    def test_b6_a_silent_mod_is_a_notice(self):
        ad = HttpAdapter(clock=self.clk, poll_hold_s=20, log=lambda s: None)
        self.ad = ad
        ad.new_code()
        self.pair()
        ad.notices()
        # (live_g3, fault 2) a live TTS froze 78-91 s by the bot's thinking: MOD_GONE_S (180 s), not 3 poll holds
        self.clk.t += 179
        ad.decision(0.01)
        self.assertFalse(any("not heard" in s for s in ad.notices()))
        self.clk.t += 2
        ad.decision(0.01)
        notes = ad.notices()
        self.assertTrue(any("not heard from the TTS mod for 3:01" in s for s in notes), notes)
        ad.decision(0.01)
        self.assertFalse(any("not heard" in s for s in ad.notices()), "once per silence")

    def test_b6_every_hello_bumps_the_link_epoch_and_the_decision_carries_it(self):
        seen = []
        self.ad.on_relink = lambda: seen.append(self.ad.link_epoch)
        self.pair()
        self.post("/decision", decision(i=1))
        self.assertEqual(self.ad.decision(0.05)["link_epoch"], 1)
        self.ad.new_code()
        self.pair()
        self.post("/decision", decision(i=1, gen=2))
        self.assertEqual(self.ad.decision(0.05)["link_epoch"], 2)
        self.assertEqual(seen, [2], "the agent side is told to show the next view in full")

    # B7 ------------------------------------------------------------------
    def test_b7_a_body_with_invalid_utf8_is_read(self):
        self.pair()
        body = json.dumps(dict(decision(i=1), game_id=self.gid)).encode().replace(b"move", b"mov\xff")
        st, _ = self.ad.handle("/decision", hdr(self.tok), body)
        self.assertEqual(st, 200)
        self.assertEqual(self.ad.decision(0.05)["id"], 1)

    def test_b7_a_host_other_than_this_computer_is_refused(self):
        self.assertEqual(call(self.ad, "/pair_request", {}, Host="evil.example:8766")[0], 403)
        self.assertEqual(call(self.ad, "/pair_request", {}, Host="127.0.0.1.evil.example")[0], 403)
        self.assertEqual(call(self.ad, "/pair_request", {}, Host="127.0.0.1:8766")[0], 200)
        self.assertEqual(call(self.ad, "/pair_request", {}, Host="localhost")[0], 200)
        import cli

        st = cli.check_request(hdr("t", Host="evil.example"), b'{"fn": "state"}', "t")[0]
        self.assertEqual(st, 403)
        self.assertEqual(cli.check_request(hdr("t", Host="127.0.0.1:8765"), b'{"fn": "state"}', "t")[0], 200)

    def test_b7_the_handlers_have_a_socket_timeout(self):
        srv = ModServer(HttpAdapter(log=lambda s: None), port=0)
        try:
            to = srv.httpd.RequestHandlerClass.timeout
            self.assertIsNotNone(to)
            self.assertGreater(to, POLL_HOLD_S)
            self.assertLessEqual(to, 120)
        finally:
            srv.close()

    def test_b7_query_request_refuses_odd_values(self):
        from adapter import ConsoleAdapter

        for kw in (
            {"target": [float("nan"), 1]},
            {"target": [1, float("inf")]},
            {"target": [True, 1]},
            {"target": [[1, 2], 3]},
            {"unit": {"x": 1}},
            {"unit": [1, 2]},
            {"max": -1},
            {"max": True},
            {"max": float("nan")},
            {"max": [3]},
            {"name": ["a", "b"]},
        ):
            with self.assertRaises((BadValue, ValueError), msg=repr(kw)):
                ConsoleAdapter.query_request("reach", **kw)
        self.assertEqual(ConsoleAdapter.query_request("reach", target=[1.5, -2])["target"], [1.5, -2])
        self.assertEqual(ConsoleAdapter.query_request("toward", target="E1", max=3.5)["max"], 3.5)
        self.assertEqual(ConsoleAdapter.query_request("threats", max=3)["max"], 3)

    def test_b7_a_successful_pair_resets_the_wrong_count(self):
        p = Pairing(FakeClock())
        c = p.issue()
        wrong = "000000" if c != "000000" else "111111"
        p.verify(wrong)
        p.verify(wrong)
        self.assertEqual(p.verify(c)[0], 200)
        self.assertEqual(p.wrong, 0)

    def test_b7_a_code_replaced_while_live_is_not_a_wrong_code(self):
        p = Pairing(FakeClock())
        old = p.issue()
        new = p.issue()
        while new == old:
            new = p.issue()
        st, r = p.verify(old)
        self.assertEqual(st, 410, r)
        self.assertIn("replaced", r["error"])
        self.assertEqual(p.wrong, 0)
        self.assertEqual(p.verify(new)[0], 200)

    def test_b7_pair_request_issues_one_code_under_racing_requests(self):
        self.ad.pairing.code = None
        self.ad.last_code_at = -1e9
        got = []
        ts = [
            threading.Thread(target=lambda: got.append(call(self.ad, "/pair_request", {})[1]["issued"]))
            for _ in range(8)
        ]
        for t in ts:
            t.start()
        for t in ts:
            t.join(5)
        self.assertEqual(got.count(True), 1)


class TestSessionFixRound(unittest.TestCase):
    def session(self):
        from session import Session

        s = Session(workdir=tempfile.mkdtemp(prefix="agent_bridge_sdfix_"))
        self.addCleanup(lambda: s.core is not None and s.core.stop())
        return s

    def test_pair_shows_the_pending_notices(self):
        s = self.session()
        s.start_mod_game(port=0, log=lambda m: None)
        s.core.adapter.notes.append("the TTS mod connected: you play player2")
        out = s.call("pair")
        self.assertIn("NOTICE: the TTS mod connected", out)
        self.assertEqual(out.count("PAIRING CODE"), 1, out)

    def test_the_trail_never_holds_a_pairing_code(self):
        s = self.session()
        s.start_mod_game(port=0, log=lambda m: None)
        first = s.core.adapter.pairing.code
        s.call("pair")
        second = s.core.adapter.pairing.code
        s._trail("start_mod_game", {}, f"PAIRING CODE {first}: ...")
        text = (Path(s.cfg["workdir"]) / "agent_trail.jsonl").read_text(encoding="utf-8")
        self.assertIn("PAIRING CODE", text)
        self.assertNotIn(first, text)
        self.assertNotIn(second, text)

    def test_start_mod_game_binds_before_it_stops_the_old_game(self):
        s = self.session()
        stopped = []

        class Old:
            adapter = None

            def stop(self):
                stopped.append(True)

        busy = ModServer(HttpAdapter(log=lambda m: None), port=0)
        self.addCleanup(busy.close)
        s.core = Old()
        with self.assertRaises(OSError):
            s.start_mod_game(port=busy.port, log=lambda m: None)
        self.assertEqual(stopped, [], "the old game is kept when the port cannot be bound")
        self.assertIsInstance(s.core, Old)
        s.core = None

    def test_a_new_link_shows_the_next_view_in_full(self):
        s = self.session()
        s.start_mod_game(port=0, log=lambda m: None)
        s.core.last = {"u:M1": "x"}
        s.core.terrain_shown = True
        s.core.adapter.on_relink()
        self.assertEqual(s.core.last, {})
        self.assertFalse(s.core.terrain_shown)


class TestSession(unittest.TestCase):
    def test_start_mod_game_shows_the_code_and_pair_issues_another(self):
        from session import Session

        s = Session(workdir=tempfile.mkdtemp(prefix="agent_bridge_sd_"))
        try:
            text = s.start_mod_game(port=0, log=lambda m: None)
            code = s.core.adapter.pairing.code
            self.assertIn(code, text)
            self.assertIn("PAIRING CODE", text)
            again = s.call("pair")
            self.assertIn("PAIRING CODE", again)
            self.assertNotEqual(s.core.adapter.pairing.code, None)
            # a notice reaches the agent at the front of its next reply
            s.core.adapter.notes.append("the TTS mod connected: you play player2")
            out = s.call("wait_for_turn", {"timeout_s": 0.5})
            self.assertTrue(out.startswith("NOTICE: the TTS mod connected"), out[:200])
        finally:
            if s.core is not None:
                s.core.stop()


if __name__ == "__main__":
    unittest.main()
