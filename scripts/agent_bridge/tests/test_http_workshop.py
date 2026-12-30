"""S399 (the Deck Workshop's link): the connector's two Workshop routes (http_adapter.HttpAdapter._r_workshop and
_r_workshop_result): the token, the game id exemption, a newer request replacing an older one, the held result that
an answer ends, the refused bodies, the reply's bound, the "listening" flag, the news that ends a held wait of the
agent while no game is connected (and never during a game), and that nothing here touches a game. The mod's half
is spec/s399_agent_link_workshop_spec.lua; the MCP tool is tests/test_mcp_workshop.py.

    python -m unittest discover -s scripts/agent_bridge/tests -p "test_http_workshop.py" -v
"""

from __future__ import annotations

import copy
import json
import sys
import threading
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import http_adapter as H  # noqa: E402
from http_adapter import HttpAdapter, ModServer  # noqa: E402
from test_sd import FakeClock, call, code_of, decision  # noqa: E402
from test_workshop import example_body, good_answer  # noqa: E402

GID = "gS399work01"


def paired(clock=None, hold=0.0):
    """An adapter paired by the mod (no hello: the Workshop opens at the main menu), and its token."""
    ad = HttpAdapter(clock=clock or FakeClock(), poll_hold_s=0.05, log=lambda s: None)
    ad.workshop_hold_s = hold
    ad.new_code()
    st, r = call(ad, "/pair", {"code": code_of(ad)})
    assert st == 200, r
    return ad, r["token"]


class TestRoutes(unittest.TestCase):
    def test_both_routes_listed_and_exempt_from_the_game_id_only(self):
        for r in ("/workshop", "/workshop_result"):
            self.assertIn(r, H.ROUTES)
            self.assertIn(r, H.WORKSHOP_ROUTES)
            self.assertNotIn(r, H.NO_TOKEN_ROUTES)

    def test_the_token_is_required(self):
        ad, tok = paired()
        for route, body in (("/workshop", example_body("w1")), ("/workshop_result", {"req_id": "w1"})):
            st, _ = call(ad, route, body)
            self.assertEqual(401, st, route)
            st, _ = call(ad, route, body, token="not-the-token-0123456789")
            self.assertEqual(401, st, route)
        self.assertIsNone(ad.workshop_store.current if ad.workshop_store else None)

    def test_no_game_needed_and_a_connected_game_is_not_asked_for(self):
        ad, tok = paired()
        st, r = call(ad, "/workshop", example_body("w1"), tok)
        self.assertEqual(200, st, r)
        self.assertEqual({"ok": True, "req_id": "w1", "agent_listening": False}, r)
        # a game connected meanwhile: the Workshop's bodies (no game_id, or another one) are still taken
        st, _ = call(ad, "/hello", {"game_id": GID, "seat": "player2", "protocol": 2}, tok)
        self.assertEqual(200, st)
        st, r = call(ad, "/workshop", dict(example_body("w2"), game_id="gOther"), tok)
        self.assertEqual((200, True), (st, r["ok"]))
        st, r = call(ad, "/workshop_result", {"req_id": "w2"}, tok)
        self.assertEqual((200, "pending"), (st, r["state"]))

    def test_a_bad_body_is_refused_with_a_plain_message_and_nothing_kept(self):
        ad, tok = paired()
        for bad, needle in (
            (dict(example_body("w1"), seeker="nobody"), "unknown Seeker"),
            (dict(example_body("w1"), cards={}), "cards must be"),
            (dict(example_body("w1"), req_id="bad id!"), "req_id"),
        ):
            st, r = call(ad, "/workshop", bad, tok)
            self.assertEqual(400, st)
            self.assertIs(False, r["ok"])
            self.assertIn(needle, r["error"])
        st, r = call(ad, "/workshop_result", {"req_id": "w1"}, tok)
        self.assertEqual("unknown", r["state"])
        self.assertIsNone(ad.workshop_news)

    def test_a_newer_request_replaces_the_older(self):
        ad, tok = paired()
        call(ad, "/workshop", example_body("w1"), tok)
        call(ad, "/workshop", example_body("w2"), tok)
        self.assertEqual("unknown", call(ad, "/workshop_result", {"req_id": "w1"}, tok)[1]["state"])
        self.assertEqual("pending", call(ad, "/workshop_result", {"req_id": "w2"}, tok)[1]["state"])
        self.assertEqual("w2", ad.workshop_news)

    def test_done_carries_the_answer_flat_and_bounded(self):
        ad, tok = paired()
        call(ad, "/workshop", example_body("example-1"), tok)
        ok, problems, st = ad.workshop_submit(good_answer())
        self.assertTrue(ok, problems)
        st, r = call(ad, "/workshop_result", {"req_id": "example-1"}, tok)
        self.assertEqual("done", r["state"])
        self.assertEqual("example-1", r["req_id"])
        self.assertIn("analysis", r)
        self.assertIn("counter", r)
        self.assertNotIn("answer", r)
        sw = r["analysis"]["swaps"]
        for s in sw:
            self.assertEqual({"out_card", "out_n", "in_card", "in_n"}, set(s))
        # (AMENDED S409: the use lines of the cards the counter adds ride with it)
        self.assertEqual(
            {"seeker", "based_on", "name", "kind", "cards", "why", "uses"},
            set(r["counter"]),
        )
        self.assertLessEqual(len(json.dumps(r).encode()), H.WORKSHOP_REPLY_MAX)

    def test_an_oversized_reply_is_never_sent(self):
        ad, _ = paired()
        big = {"state": "done", "req_id": "w1", "answer": {"analysis": {"comment": "x" * (H.WORKSHOP_REPLY_MAX + 10)}}}
        r = ad.workshop_reply(big)
        self.assertEqual("refused", r["state"])
        self.assertLessEqual(len(json.dumps(r).encode()), H.WORKSHOP_REPLY_MAX)

    def test_refused_bodies_after_three_bad_answers(self):
        ad, tok = paired()
        call(ad, "/workshop", example_body("example-1"), tok)
        bad = copy.deepcopy(good_answer())
        bad["analysis"]["well"] = ["x" * 200]
        for i in range(3):
            ok, problems, st = ad.workshop_submit(bad)
            self.assertFalse(ok)
            r = call(ad, "/workshop_result", {"req_id": "example-1"}, tok)[1]
            if i < 2:
                self.assertEqual("pending", r["state"])
                self.assertEqual(i + 1, r["attempts"])
                self.assertTrue(r["why"])
        self.assertEqual("refused", r["state"])
        self.assertTrue(all(isinstance(w, str) for w in r["why"]))
        self.assertEqual(3, len(ad.workshop_store.current.refusals))

    def test_nothing_of_a_game_changes(self):
        ad, tok = paired()
        before = (ad.game_id, ad.cur, ad.cur_open, list(ad.outbox), ad.over, ad.switched, ad.link_epoch, ad.posts)
        call(ad, "/workshop", example_body("example-1"), tok)
        ad.workshop_submit(good_answer())
        call(ad, "/workshop_result", {"req_id": "example-1"}, tok)
        after = (ad.game_id, ad.cur, ad.cur_open, list(ad.outbox), ad.over, ad.switched, ad.link_epoch, ad.posts)
        self.assertEqual(before, after)


class TestHeldResult(unittest.TestCase):
    def test_held_while_pending_and_ended_by_the_answer(self):
        ad, tok = paired(clock=time.monotonic, hold=10.0)
        call(ad, "/workshop", example_body("example-1"), tok)
        got = {}

        def poll():
            t0 = time.monotonic()
            got["r"] = call(ad, "/workshop_result", {"req_id": "example-1"}, tok)[1]
            got["s"] = time.monotonic() - t0

        th = threading.Thread(target=poll)
        th.start()
        time.sleep(0.3)
        self.assertTrue(th.is_alive(), "the result is held while pending")
        ok, problems, _ = ad.workshop_submit(good_answer())
        self.assertTrue(ok, problems)
        th.join(5)
        self.assertFalse(th.is_alive())
        self.assertEqual("done", got["r"]["state"])
        self.assertLess(got["s"], 5.0)

    def test_the_hold_ends_pending_at_its_bound(self):
        ad, tok = paired(clock=time.monotonic, hold=0.3)
        call(ad, "/workshop", example_body("w1"), tok)
        t0 = time.monotonic()
        r = call(ad, "/workshop_result", {"req_id": "w1"}, tok)[1]
        self.assertEqual("pending", r["state"])
        self.assertGreaterEqual(time.monotonic() - t0, 0.25)
        self.assertIn("agent_listening", r)

    def test_an_unknown_request_is_answered_at_once(self):
        ad, tok = paired(clock=time.monotonic, hold=10.0)
        t0 = time.monotonic()
        r = call(ad, "/workshop_result", {"req_id": "never"}, tok)[1]
        self.assertEqual("unknown", r["state"])
        self.assertLess(time.monotonic() - t0, 1.0)

    def test_over_a_real_socket(self):
        import urllib.request

        ad, tok = paired(clock=time.monotonic, hold=0.2)
        srv = ModServer(ad, 0).start()
        try:

            def post(route, body):
                req = urllib.request.Request(
                    f"http://127.0.0.1:{srv.port}{route}",
                    data=json.dumps(body).encode(),
                    headers={"Content-Type": "application/json", "Authorization": f"Bearer {tok}"},
                    method="POST",
                )
                with urllib.request.urlopen(req, timeout=10) as f:
                    return json.loads(f.read())

            self.assertTrue(post("/workshop", example_body("w9"))["ok"])
            self.assertEqual("pending", post("/workshop_result", {"req_id": "w9"})["state"])
        finally:
            srv.close()


class TestListeningAndNews(unittest.TestCase):
    def test_listening_is_a_wait_now_or_a_call_within_a_minute(self):
        clk = FakeClock()
        ad, tok = paired(clock=clk)
        self.assertFalse(ad.agent_listening())
        ad._seen()
        self.assertTrue(ad.agent_listening())
        clk.t += H.WORKSHOP_LISTEN_S + 1
        self.assertFalse(ad.agent_listening())
        ad.waits_open = 1
        self.assertTrue(ad.agent_listening())
        ad.waits_open = 0
        clk.t += 1
        ad.workshop_current()  # a Workshop tool call counts too
        self.assertTrue(call(ad, "/workshop", example_body("w1"), tok)[1]["agent_listening"])

    def test_a_request_ends_a_held_wait_with_no_game(self):
        ad, tok = paired(clock=time.monotonic)
        ad.pair_news = False
        got = {}

        def wait():
            t0 = time.monotonic()
            got["d"] = ad.decision(20.0)
            got["s"] = time.monotonic() - t0

        th = threading.Thread(target=wait)
        th.start()
        time.sleep(0.3)
        self.assertTrue(ad.agent_listening(), "a wait in progress is listening")
        r = call(ad, "/workshop", example_body("w1"), tok)[1]
        self.assertTrue(r["agent_listening"])
        th.join(5)
        self.assertFalse(th.is_alive())
        self.assertEqual({"status": "waiting"}, got["d"])
        self.assertLess(got["s"], 5.0)
        # said once: the next wait waits again (no spin), and the MCP server takes the news once
        self.assertIsNone(ad.workshop_news)
        self.assertEqual("w1", ad.take_workshop_news())
        self.assertIsNone(ad.take_workshop_news())
        t0 = time.monotonic()
        ad.decision(0.5)
        self.assertGreaterEqual(time.monotonic() - t0, 0.4)

    def test_no_pairing_line_beside_the_workshop_news(self):
        ad, tok = paired(clock=time.monotonic)
        ad.pair_news = False
        call(ad, "/workshop", example_body("w1"), tok)
        ad.notices()
        ad.decision(1.0)
        self.assertEqual([], ad.notices())

    def test_during_a_connected_game_the_news_never_ends_a_wait(self):
        ad, tok = paired(clock=time.monotonic)
        ad.pair_news = False
        call(ad, "/hello", {"game_id": GID, "seat": "player2", "protocol": 2}, tok)
        call(ad, "/workshop", example_body("w1"), tok)
        t0 = time.monotonic()
        self.assertEqual({"status": "waiting"}, ad.decision(0.6))
        self.assertGreaterEqual(time.monotonic() - t0, 0.5)
        self.assertIsNone(ad.take_workshop_news())
        self.assertEqual("w1", ad.take_workshop_news(connected_ok=True))
        # and a decision the game posts is handed as ever
        call(ad, "/decision", dict(decision(1), game_id=GID), tok)
        self.assertEqual("decision", ad.decision(1.0).get("status"))

    def test_cancel_drops_the_request_and_its_news(self):
        # fix round: the mod closed the Workshop (Back, or a test game starting)
        ad, tok = paired()
        self.assertIn("/workshop_cancel", H.ROUTES)
        self.assertIn("/workshop_cancel", H.WORKSHOP_ROUTES)
        call(ad, "/workshop", example_body("w1"), tok)
        self.assertEqual(401, call(ad, "/workshop_cancel", {"req_id": "w1"})[0])
        self.assertEqual("pending", ad.workshop_store.state("w1")["state"], "no token: nothing dropped")
        st, r = call(ad, "/workshop_cancel", {"req_id": "w0"}, tok)
        self.assertEqual((200, True, False), (st, r["ok"], r["dropped"]))
        self.assertEqual("pending", ad.workshop_store.state("w1")["state"], "another id: nothing dropped")
        # exempt from the game id check: a game is connected, the body names none
        call(ad, "/hello", {"game_id": GID, "seat": "player2", "protocol": 2}, tok)
        call(ad, "/workshop", example_body("w2"), tok)
        st, r = call(ad, "/workshop_cancel", {"req_id": "w2"}, tok)
        self.assertEqual((200, True, True), (st, r["ok"], r["dropped"]))
        self.assertIsNone(ad.workshop_current())
        self.assertIsNone(ad.take_workshop_news(connected_ok=True))
        self.assertEqual("unknown", call(ad, "/workshop_result", {"req_id": "w2"}, tok)[1]["state"])

    def test_cancel_ends_a_held_result_at_once(self):
        ad, tok = paired(hold=5.0)
        call(ad, "/workshop", example_body("w1"), tok)
        got = {}

        def ask():
            t0 = time.monotonic()
            got["r"] = call(ad, "/workshop_result", {"req_id": "w1"}, tok)[1]
            got["s"] = time.monotonic() - t0

        th = threading.Thread(target=ask)
        th.start()
        time.sleep(0.2)
        call(ad, "/workshop_cancel", {"req_id": "w1"}, tok)
        th.join(5)
        self.assertLess(got["s"], 3.0)
        self.assertEqual("unknown", got["r"]["state"])

    def test_a_game_connecting_drops_a_pending_request(self):
        ad, tok = paired()
        call(ad, "/workshop", example_body("w1"), tok)
        self.assertEqual(200, call(ad, "/hello", {"game_id": GID, "seat": "player2", "protocol": 2}, tok)[0])
        self.assertIsNone(ad.workshop_current())
        self.assertIsNone(ad.take_workshop_news(connected_ok=True))
        self.assertEqual("unknown", call(ad, "/workshop_result", {"req_id": "w1"}, tok)[1]["state"])

    def test_the_same_request_posted_again_is_kept(self):
        ad, tok = paired()
        call(ad, "/workshop", example_body("example-1"), tok)
        self.assertEqual("example-1", ad.take_workshop_news())
        ok, problems, _st = ad.workshop_submit(good_answer())
        self.assertTrue(ok, problems)
        st, r = call(ad, "/workshop", example_body("example-1"), tok)
        self.assertEqual((200, True, "example-1"), (st, r["ok"], r["req_id"]))
        self.assertEqual("done", call(ad, "/workshop_result", {"req_id": "example-1"}, tok)[1]["state"])
        self.assertIsNone(ad.workshop_news, "a kept request is not news again")

    def test_a_request_is_keyed_by_the_mods_vm(self):
        ad, tok = paired()
        call(ad, "/workshop", dict(example_body("w1"), vm="vm-old"), tok)
        st, r = call(ad, "/workshop_result", {"req_id": "w1", "vm": "vm-new"}, tok)
        self.assertEqual("unknown", r["state"], "a reloaded mod's w1 is not this one")
        self.assertEqual("pending", call(ad, "/workshop_result", {"req_id": "w1", "vm": "vm-old"}, tok)[1]["state"])
        self.assertFalse(call(ad, "/workshop_cancel", {"req_id": "w1", "vm": "vm-new"}, tok)[1]["dropped"])

    def test_news_of_an_answered_request_is_not_said(self):
        ad, tok = paired()
        call(ad, "/workshop", example_body("example-1"), tok)
        ad.workshop_submit(good_answer())
        self.assertIsNone(ad.take_workshop_news())


if __name__ == "__main__":
    unittest.main()
