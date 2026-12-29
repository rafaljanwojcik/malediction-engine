"""S399 (the Deck Workshop's link): the MCP side (mcp_server.Server): the `workshop` tool and each verb, the answer's
verdict (accepted with what the player sees, refused with the problems, the three-refusal cap), the bounce a new
request gives wait_for_turn (no game: at once and first; a game connected: one line at the end, never ending a wait),
the tool list and the INSTRUCTIONS. The routes are tests/test_http_workshop.py.

    python -m unittest discover -s scripts/agent_bridge/tests -p "test_mcp_workshop.py" -v
"""

from __future__ import annotations

import copy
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
import workshop as WS  # noqa: E402
from session import Session  # noqa: E402
from test_sd import call as mod_call  # noqa: E402
from test_workshop import example_body, good_answer  # noqa: E402

BOUNCE = (
    "WORKSHOP REQUEST {} (no game is running): the player opened the Deck Workshop and asks for a deck analysis and a "
    "counter deck. Call workshop with args 'guide' once per chat, then 'request', then answer."
)


def call(srv, out, name, args=None):
    out.seek(0)
    out.truncate()
    srv.handle({"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": name, "arguments": args or {}}})
    res = json.loads(out.getvalue().splitlines()[-1])["result"]
    return res["content"][0]["text"], res["isError"]


class Base(unittest.TestCase):
    def setUp(self):
        self.out = io.StringIO()
        self.srv = mcp_server.Server(out=self.out)
        self.srv.session = Session(workdir=tempfile.mkdtemp(prefix="agent_bridge_ws_"))
        self.srv.session.start_mod_game(port=0, mirror=None, log=lambda m: None)
        self.ad = self.srv.session.core.adapter
        st, r = mod_call(self.ad, "/pair", {"code": self.ad.pairing.code})
        self.assertEqual(200, st)
        self.tok = r["token"]
        self.ad.notices()
        self.ad.pair_news = False

    def tearDown(self):
        self.srv.session.core.stop()

    def send(self, rid="example-1"):
        st, r = mod_call(self.ad, "/workshop", example_body(rid), self.tok)
        self.assertEqual(200, st, r)
        return r

    def ws(self, args, **kw):
        text, err = call(self.srv, self.out, "workshop", dict({"args": args}, **kw))
        self.assertFalse(err, text)
        return text


class TestToolList(unittest.TestCase):
    def test_the_tool_is_served_and_last_of_the_plain_list(self):
        names = [t["name"] for t in mcp_server.TOOLS]
        self.assertEqual("workshop", names[-1])
        t = mcp_server.TOOLS[-1]
        self.assertEqual({"args", "answer"}, set(t["inputSchema"]["properties"]))
        self.assertEqual(["args"], t["inputSchema"]["required"])
        for verb in ("guide", "request", "pool <seeker>", "cards <name>; <name>", "answer"):
            self.assertIn(verb, t["description"])

    def test_the_instructions_name_the_workshop(self):
        ins = mcp_server.INSTRUCTIONS
        self.assertIn("Deck Workshop", ins)
        self.assertIn("arrive through wait_for_turn as WORKSHOP REQUEST", ins)
        self.assertIn("keep calling wait_for_turn", ins)
        # (the start_mod_game description stays as it was: tests/test_sd2.py bounds it at 200 characters)


class TestVerbs(Base):
    def test_guide_pool_and_cards(self):
        g = self.ws("guide")
        self.assertIn("---", g)
        self.assertGreater(len(g), 2000)
        p = self.ws("pool polinore")
        self.assertTrue(p.startswith("CARD POOL of"), p[:80])
        self.assertIn("unknown Seeker", self.ws("pool nobody"))
        c = self.ws("cards Adrenaline Rush; No Such Card")
        self.assertIn("Adrenaline Rush", c)
        self.assertEqual(2, len(c.splitlines()))

    def test_request_without_and_with_one(self):
        self.assertEqual(WS.NO_REQUEST_TEXT, self.ws("request"))
        self.send()
        t = self.ws("request")
        self.assertTrue(t.startswith("DECK WORKSHOP REQUEST example-1"), t[:80])
        self.assertIn("ANSWER FORMAT", t)

    def test_a_cancelled_request_is_no_open_request(self):
        # fix round: the player closed the Workshop (or a test game started): the agent is told there is none
        self.send("w5")
        self.assertTrue(self.ws("request").startswith("DECK WORKSHOP REQUEST w5"))
        st, r = mod_call(self.ad, "/workshop_cancel", {"req_id": "w5"}, self.tok)
        self.assertEqual((200, True), (st, r["dropped"]))
        self.assertEqual(WS.NO_REQUEST_TEXT, self.ws("request"))
        self.assertIn(WS.NO_REQUEST_ANSWER, self.ws("answer", answer=dict(good_answer(), req="w5")))
        # and a game's hello drops one still pending
        self.send("w6")
        mod_call(self.ad, "/hello", {"game_id": "gWS2", "seat": "player2", "protocol": 2}, self.tok)
        self.assertEqual(WS.NO_REQUEST_TEXT, self.ws("request"))

    def test_an_unknown_verb_lists_the_verbs(self):
        t = self.ws("dance")
        self.assertIn("'guide', 'request'", t)
        text, err = call(self.srv, self.out, "workshop", {"args": 5})
        self.assertTrue(err)

    def test_answer_accepted_as_text_and_what_the_player_sees(self):
        self.send()
        t = self.ws("answer " + json.dumps(good_answer()))
        self.assertTrue(t.startswith("accepted: request example-1 is answered."), t)
        self.assertIn("The player now sees your analysis", t)
        self.assertIn("your counter deck", t)
        self.assertIn("Call wait_for_turn again", t)
        self.assertEqual("done", self.ad.workshop_store.state("example-1")["state"])

    def test_answer_accepted_as_an_object(self):
        self.send()
        t = self.ws("answer", answer=good_answer())
        self.assertTrue(t.startswith("accepted"), t)

    def test_answer_refused_with_the_problems_then_closed_after_three(self):
        self.send()
        bad = copy.deepcopy(good_answer())
        bad["analysis"]["well"] = ["x" * 200]
        t1 = self.ws("answer", answer=bad)
        self.assertTrue(t1.startswith("refused (answer 1 of 3 for request example-1"), t1)
        self.assertIn("\n- ", t1)
        self.ws("answer", answer=bad)
        t3 = self.ws("answer", answer=bad)
        self.assertTrue(t3.startswith("REFUSED: request example-1 is closed after three refused answers"), t3)
        self.assertEqual("refused", self.ad.workshop_store.state("example-1")["state"])
        t4 = self.ws("answer", answer=good_answer())
        self.assertIn("takes no more answers", t4)

    def test_a_stale_answer_does_not_count(self):
        self.send("w2")
        t = self.ws("answer", answer=good_answer())  # its req is example-1
        self.assertIn("the current request is 'w2'", t)
        self.assertEqual(0, self.ad.workshop_store.state("w2")["attempts"])

    def test_answer_with_nothing(self):
        self.send()
        self.assertIn("send the answer", self.ws("answer"))

    def test_without_a_tts_link(self):
        out = io.StringIO()
        srv = mcp_server.Server(out=out)
        self.assertIn("not started", call(srv, out, "workshop", {"args": "request"})[0])
        self.assertIn("not started", call(srv, out, "workshop", {"args": "answer {}"})[0])
        self.assertIn("CARD POOL", call(srv, out, "workshop", {"args": "pool sigrith"})[0])


class TestBounce(Base):
    def test_a_request_before_the_wait_is_said_at_once(self):
        self.send("w1")
        t0 = time.monotonic()
        text, _ = call(self.srv, self.out, "wait_for_turn", {"timeout_s": 20})
        self.assertLess(time.monotonic() - t0, 2.0)
        self.assertTrue(text.startswith(BOUNCE.format("w1")), text[:300])
        self.assertIn("call wait_for_turn again: the player may ask for another counter", text)
        # said once: the next wait waits
        t0 = time.monotonic()
        text, _ = call(self.srv, self.out, "wait_for_turn", {"timeout_s": 1})
        self.assertGreater(time.monotonic() - t0, 0.8)
        self.assertNotIn("WORKSHOP REQUEST", text)

    def test_a_request_ends_a_held_wait(self):
        got = {}

        def waiter():
            t = time.monotonic()
            got["text"] = call(self.srv, self.out, "wait_for_turn", {"timeout_s": 20})[0]
            got["s"] = time.monotonic() - t

        th = threading.Thread(target=waiter)
        th.start()
        time.sleep(0.5)
        r = self.send("w7")
        self.assertTrue(r["agent_listening"])
        th.join(10)
        self.assertFalse(th.is_alive())
        self.assertLess(got["s"], 5)
        self.assertTrue(got["text"].startswith(BOUNCE.format("w7")), got["text"][:300])

    def test_during_a_connected_game_the_news_ends_a_reply(self):
        mod_call(self.ad, "/hello", {"game_id": "gWS1", "seat": "player2", "protocol": 2}, self.tok)
        self.send("w3")
        t0 = time.monotonic()
        text, _ = call(self.srv, self.out, "wait_for_turn", {"timeout_s": 1})
        self.assertGreater(time.monotonic() - t0, 0.8, "the game's wait is not cut short")
        self.assertFalse(text.startswith("WORKSHOP"))
        self.assertIn("NOTICE: WORKSHOP REQUEST w3 came from the Deck Workshop while a game is connected", text)
        self.assertTrue(text.rstrip().endswith("only when no decision of yours is open."))
        text, _ = call(self.srv, self.out, "wait_for_turn", {"timeout_s": 0.3})
        self.assertNotIn("WORKSHOP REQUEST", text)

    def test_the_pairing_code_bounce_comes_first(self):
        out = io.StringIO()
        srv = mcp_server.Server(out=out)
        srv.session = Session(workdir=tempfile.mkdtemp(prefix="agent_bridge_ws2_"))
        srv.session.start_mod_game(port=0, mirror=None, log=lambda m: None)
        try:
            text, _ = call(srv, out, "wait_for_turn", {"timeout_s": 5})
            self.assertTrue(text.startswith("NOT PAIRED YET"))
        finally:
            srv.session.core.stop()


if __name__ == "__main__":
    unittest.main()
