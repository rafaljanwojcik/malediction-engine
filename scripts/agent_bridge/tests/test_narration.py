"""The table narrates what the agent is doing (2026-12-23; docs/dev/agent_bridge.md "The table narrates what the agent
is doing"): the connector keeps a small ACTIVITY KEY (never game content) set by each command of the agent as it
arrives (session.activity_of, Session._locked_call), and every /poll reply carries it with its age; a held poll returns
early (at most once a second) when a new activity is set; `plan_done` rides once in the first reply after all three
plan parts are written; nothing of it while no decision of the agent's seat is open. The Lua half (the words, the
12 s freshness, the sticky plan_write, the 2 s minimum) is
spec/s283_agent_narration_spec.lua.

    python -m unittest scripts.agent_bridge.tests.test_narration
"""

from __future__ import annotations

import json
import sys
import threading
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import cli  # noqa: E402
import mcp_server  # noqa: E402
from http_adapter import ACTIVITY_GAP_S, ACTIVITY_KEYS, PLAN_STEP, HttpAdapter  # noqa: E402
from session import PLAN_CHECK_HEAD, Session, activity_of, activity_then, plan_stages  # noqa: E402
from test_sd import FakeClock, call, code_of, decision  # noqa: E402

CARD = "Boneclaw Raider"


class TestActivityOf(unittest.TestCase):
    """Each command of the agent and the key it sets on arrival; anything else sets none."""

    CASES = [
        (("plan", {"args": "material"}), "decks"),
        (("plan", {"args": "material enemy"}), "decks"),
        (("state", {"detail": "deck"}), "decks"),
        (("state", {"detail": "deck enemy"}), "decks"),
        (("lessons", {"args": ""}), "lessons"),
        (("lessons", {}), "lessons"),
        (("plan", {"args": "write plan go wide"}), "plan_write"),
        (("plan", {"args": "amend threats watch the flank"}), "plan_amend"),
        # (2026-12-24, the plan rework, spec 2.1 / 2.2) the two plans, the round check's answers
        (
            ("plan", {"args": "setup\nterrain: tall pieces between the centre husks\nbid: max 2\ncorner: win -> zone"}),
            "setup_write",
        ),
        (("plan", {"args": "setup bid: max 2"}), "setup_write"),
        (("plan", {"args": "Setup\nr1: two cheap units to the near husks"}), "setup_write"),
        (("plan", {"args": "game\nwin: claims on husk_2 and husk_4, 40 by R6\nrule: keep 3 echo"}), "plan_write"),
        (("plan", {"args": "setup"}), "plan_read"),
        (("plan", {"args": "game"}), "plan_read"),
        (("plan", {"args": "keep"}), "plan_check"),
        (("plan", {"args": "amend echo: keep 2 for Rebounding Throw"}), "plan_amend"),
        (("plan", {"args": "rule 2: Seeker hp >= 6"}), "plan_amend"),
        (("plan", {"args": "rule 1 off"}), "plan_amend"),
        (("act", {"plan": ["plan keep", "pass the bid"]}), "plan_check"),
        (("act", {"plan": ["Plan keep"]}), "plan_check"),
        (("act", {"plan": ["plan amend echo: keep 2 for Rebounding Throw", "1"]}), "plan_amend"),
        (("act", {"plan": ["plan keep", "plan rule 3 off", "end"]}), "plan_amend"),
        (("act", {"plan": ["place near M3", "plan keep"]}), "move"),  # only LEADING pseudo-steps
        (("act", {"plan": ["planet", "1"]}), "move"),
        (("act", {"plan": [{"code": "1"}, "plan keep"]}), "move"),
        (("plan", {"args": ""}), "plan_read"),
        (("plan", {"args": "combos"}), "plan_read"),
        (("state", {"detail": "full"}), "board"),
        (("state", {"detail": "brief"}), "board"),
        (("state", {}), "board"),
        (("odds", {"args": "M1 E2"}), "attack"),
        (("kill_plan", {"args": "all"}), "attack"),
        (("threats", {"args": ""}), "threats"),
        (("reach", {"unit": "M1"}), "distances"),
        (("husks", {"args": ""}), "husks"),
        (("rules", {"topic": CARD}), "card"),
        (("rules", {"topic": CARD.lower()}), "card"),
        (("rules", {"topic": "Molech"}), "card"),  # the start of exactly one name
        (("rules", {"topic": "Arks Vision"}), "card"),  # a name without its apostrophe
        (("rules", {"topic": "Runefold"}), "rules"),  # the start of several names
        (("combos", {"args": ""}), "card"),
        (("rules", {"topic": "nearby"}), "rules"),
        (("rules", {"topic": ""}), "rules"),
        (("handbook", {}), "rules"),
        (("act", {"plan": ["1"]}), "move"),
    ]

    def test_each_command_sets_its_key(self):
        for (fn, args), key in self.CASES:
            with self.subTest(fn=fn, args=args):
                self.assertEqual(key, activity_of(fn, args))

    def test_every_key_is_reached_and_every_key_is_one_of_the_fixed_set(self):
        got = {k for _c, k in self.CASES}
        self.assertEqual(set(ACTIVITY_KEYS), got)

    def test_other_commands_set_none(self):
        for fn, args in [
            ("wait_for_turn", {}),  # set after the call, and only when it handed a decision (Session)
            ("orders", {"text": "x"}),
            ("summary", {}),
            ("pair", {}),
            ("stop", {}),
            ("concede", {}),
            ("start_game", {}),
            ("lessons", {"args": "write the flank held"}),
            ("lessons", {"args": "consolidate keep carriers healthy"}),
            ("plan", {"args": "frobnicate the plan"}),
            ("plan", {"args": "write"}),
            ("plan", {"args": "amend"}),
            ("plan", {"args": "rule"}),
            ("plan", {"args": "keep going wide"}),
            ("plan", {"args": "combos extra"}),
            ("debug", {}),
        ]:
            with self.subTest(fn=fn, args=args):
                self.assertIsNone(activity_of(fn, args))

    def test_bad_arguments_never_raise(self):
        for args in (None, {"args": 5}, {"topic": None}, {"detail": None}, {"args": None}):
            for fn in ("rules", "plan", "state", "lessons"):
                with self.subTest(fn=fn, args=args):
                    k = activity_of(fn, args)
                    self.assertTrue(k is None or k in ACTIVITY_KEYS)

    def test_an_act_that_writes_a_plan_first_is_plan_writing(self):
        # fix round (review drift #10): core takes `plan setup ...` / `plan game ...` as an act's leading steps
        self.assertEqual("plan_write", activity_of("act", {"plan": ["plan game\nwin: husk_2 by R6", "1"]}))
        self.assertEqual("setup_write", activity_of("act", {"plan": ["plan setup\nbid: max 2", "1"]}))
        self.assertEqual("move", activity_then("act", {"plan": ["plan game\nwin: husk_2 by R6", "1"]}))

    def test_an_act_that_answers_the_check_is_followed_by_its_move(self):
        self.assertEqual("move", activity_then("act", {"plan": ["plan keep", "pass the bid"]}))
        self.assertEqual("move", activity_then("act", {"plan": ["plan amend echo: keep 2 for X", {"code": "1"}]}))
        for fn, args in [
            ("act", {"plan": ["plan keep"]}),  # nothing after the answer
            ("act", {"plan": ["1"]}),  # its own key is move already
            ("plan", {"args": "keep"}),
            ("act", None),
            ("act", {"plan": "plan keep"}),
        ]:
            with self.subTest(fn=fn, args=args):
                self.assertIsNone(activity_then(fn, args))


class TestPlanStages(unittest.TestCase):
    """What core.plan says is stored: the PlanBook ({"setup": ..., "game": ...}, a dict or an object with those
    attributes; spec 2.0)."""

    def test_the_book_as_a_dict_or_an_object(self):
        self.assertEqual(set(), plan_stages({"setup": None, "game": None, "versions": []}))
        self.assertEqual({"setup"}, plan_stages({"setup": object(), "game": None}))
        self.assertEqual({"setup", "game"}, plan_stages(FakeBook(setup="s", game="g")))
        self.assertEqual({"game"}, plan_stages(FakeBook(game="g")), "the setup plan skipped")

    def test_nothing_stored(self):
        # fix round (review drift #7): core.plan is always a PlanBook; the older Plan's fallback is gone
        class Old:
            def complete(self):
                return True

        self.assertEqual(set(), plan_stages(Old()))
        for bad in (None, 5, "plan", object()):
            self.assertEqual(set(), plan_stages(bad))


class Base(unittest.TestCase):
    def setUp(self):
        self.clk = FakeClock()
        self.ad = HttpAdapter(clock=self.clk, poll_hold_s=self.HOLD, log=lambda s: None)
        self.ad.new_code()
        self.ad.notices()
        st, r = call(self.ad, "/pair", {"code": code_of(self.ad)})
        self.assertEqual(200, st, r)
        self.tok = r["token"]
        st, r = call(self.ad, "/hello", {"game_id": "gN001", "seat": "player2", "vm": "vm1"}, token=self.tok)
        self.assertEqual(200, st, r)
        self.gid = "gN001"
        # the agent's turn: a decision of its seat is open (the narration is sent only then)
        self.post("/decision", decision(i=1))

    HOLD = 0.05

    def post(self, route, body):
        return call(self.ad, route, dict(body, game_id=self.gid, vm="vm1"), token=self.tok)

    def poll(self, **body):
        return self.post("/poll", body)[1]

    def poll_in_thread(self, **body):
        out = {}

        def run():
            t0 = time.monotonic()
            out["r"] = self.poll(**body)
            out["took"] = time.monotonic() - t0

        t = threading.Thread(target=run, daemon=True)
        t.start()
        return t, out


class TestPollReplies(Base):
    def test_no_activity_the_idle_reply_is_as_before(self):
        r = self.poll()
        self.assertEqual({"kind", "agent_seen_s"}, set(r))

    def test_the_idle_reply_carries_the_key_and_its_age(self):
        self.ad.note_activity("attack")
        self.clk.t += 1.4
        r = self.poll()
        self.assertEqual("idle", r["kind"])
        self.assertEqual({"key": "attack", "age_s": 1.4}, r["activity"])

    def test_the_activity_object_has_only_the_fixed_keys(self):
        self.ad.note_activity("card")
        r = self.poll()
        self.assertEqual({"key", "age_s"}, set(r["activity"]))
        self.assertIn(r["activity"]["key"], ACTIVITY_KEYS)
        self.assertIsInstance(r["activity"]["age_s"], float)

    def test_a_key_outside_the_set_is_never_kept_or_sent(self):
        for bad in (CARD, "M1", "attack M1", "", None, 5, "ATTACK"):
            self.ad.note_activity(bad)
        r = self.poll()
        self.assertNotIn("activity", r)
        self.assertNotIn(CARD, json.dumps(r))

    def test_the_newest_key_wins(self):
        self.ad.note_activity("board")
        self.ad.note_activity("threats")
        self.assertEqual("threats", self.poll()["activity"]["key"])

    def test_an_answer_item_carries_it_and_the_kept_item_is_untouched(self):
        self.post("/decision", decision(i=1))
        self.ad.decision(0.05)
        out = {}
        t = threading.Thread(target=lambda: out.update(r=self.ad.answer(1, code="1", timeout_s=3)), daemon=True)
        t.start()
        for _ in range(200):
            if self.ad.outbox:
                break
            time.sleep(0.01)
        self.ad.note_activity("move")
        item = self.poll(got=0)
        self.assertEqual("answer", item["kind"])
        self.assertEqual("move", item["activity"]["key"])
        self.assertNotIn("activity", self.ad.ans["item"], "the outbox item itself is never changed")
        self.post("/delivered", {"id": 1, "gen": 1, "ok": True, "seq": item["seq"]})
        self.post("/decision", decision(i=2))
        t.join(5)
        self.assertNotIn("error", out["r"])

    def test_a_query_item_carries_it(self):
        self.ad.note_activity("attack")
        with self.ad.cv:
            self.ad.outbox.append({"kind": "query", "qid": 1, "req": {"op": "odds"}})
        r = self.poll()
        self.assertEqual(("query", "attack"), (r["kind"], r["activity"]["key"]))

    def test_plan_done_rides_once(self):
        self.ad.note_plan_done()
        self.assertIs(True, self.poll().get("plan_done"))
        self.assertNotIn("plan_done", self.poll())

    def test_another_vms_poll_gets_nothing_of_it(self):
        self.ad.note_activity("attack")
        self.ad.note_plan_done()
        st, r = call(self.ad, "/poll", {"game_id": self.gid, "vm": "vm0"}, token=self.tok)
        self.assertEqual({"kind": "idle", "moved_on": True}, r)
        self.assertIs(True, self.poll().get("plan_done"), "still owed to this VM")

    def test_a_new_game_starts_without_the_old_activity(self):
        self.ad.note_activity("attack")
        self.ad.note_plan_done()
        self.post("/bye", {"reason": "over", "result": {"winner": "player1"}})
        st, _r = call(self.ad, "/hello", {"game_id": "gN002", "seat": "player2", "vm": "vm2"}, token=self.tok)
        self.assertEqual(200, st)
        self.gid = "gN002"
        r = call(self.ad, "/poll", {"game_id": self.gid, "vm": "vm2"}, token=self.tok)[1]
        self.assertNotIn("activity", r)
        self.assertNotIn("plan_done", r)

    def test_a_reconnect_of_the_same_game_keeps_it(self):
        self.ad.note_activity("attack")
        st, _r = call(self.ad, "/hello", {"game_id": self.gid, "seat": "player2", "vm": "vm3"}, token=self.tok)
        self.assertEqual(200, st)
        # the reconnected mod posts its open decision again
        call(self.ad, "/decision", dict(decision(i=1), game_id=self.gid, vm="vm3"), token=self.tok)
        r = call(self.ad, "/poll", {"game_id": self.gid, "vm": "vm3"}, token=self.tok)[1]
        self.assertEqual("attack", r["activity"]["key"])

    def answered_and_acked(self):
        """The agent answers the open decision and the mod acknowledges it: no decision of the agent's is open."""
        self.ad.decision(0.05)
        out = {}
        t = threading.Thread(target=lambda: out.update(r=self.ad.answer(1, code="1", timeout_s=0.5)), daemon=True)
        t.start()
        for _ in range(200):
            if self.ad.outbox:
                break
            time.sleep(0.01)
        item = self.poll(got=0)
        self.assertEqual("answer", item["kind"])
        self.post("/delivered", {"id": 1, "gen": 1, "ok": True, "seq": item["seq"]})
        t.join(3)
        self.assertFalse(self.ad.cur_open)
        return item

    def test_not_the_agents_turn_nothing_is_kept_or_sent(self):
        self.answered_and_acked()
        self.ad.note_activity("threats")
        self.assertIsNone(self.ad.activity, "a lookup on the player's turn is not kept")
        self.post("/decision", decision(i=2))
        self.assertNotIn("activity", self.poll(got=1), "nor sent once the agent's next decision opens")

    def test_an_activity_of_the_agents_turn_stops_with_it(self):
        self.ad.note_activity("attack")
        self.answered_and_acked()
        self.assertNotIn("activity", self.poll(got=1))
        self.post("/decision", decision(i=2))
        self.assertNotIn("activity", self.poll(got=1), "nor carried into the agent's next turn")

    def test_the_answer_on_its_way_still_carries_it(self):
        self.ad.note_activity("move")
        item = self.answered_and_acked()
        self.assertEqual("move", item["activity"]["key"])

    def test_plan_done_ends_plan_write(self):
        self.ad.note_activity("plan_write")
        self.ad.note_plan_done()
        r = self.poll()
        self.assertIs(True, r.get("plan_done"))
        self.assertNotIn("activity", r, "the plan is written: no more 'writing its plan'")

    def test_a_key_after_the_told_one(self):
        self.ad.note_activity("decks")
        self.ad.note_activity("plan_write", after_told=True)
        self.assertEqual("decks", self.poll()["activity"]["key"], "decks is told first")
        self.assertEqual("plan_write", self.ad.activity[0])
        self.ad.note_activity("plan_write", after_told=True)  # nothing untold: at once
        self.assertEqual("plan_write", self.poll()["activity"]["key"])

    def test_a_newer_key_replaces_the_one_waiting(self):
        self.ad.note_activity("decks")
        self.ad.note_activity("plan_write", after_told=True)
        self.ad.note_activity("rules")
        self.assertEqual("rules", self.poll()["activity"]["key"])
        self.assertEqual("rules", self.poll()["activity"]["key"], "the waiting plan_write is gone")


class TestHeldPoll(Base):
    HOLD = 4.0

    def test_a_held_poll_with_no_new_activity_holds(self):
        self.ad.note_activity("board")
        self.poll()  # told (an early return)
        self.ad.poll_hold_s = 2.0
        t0 = time.monotonic()
        r = self.poll()
        self.assertGreaterEqual(time.monotonic() - t0, 1.9, "held past the 1 s gap: nothing new to tell")
        self.assertEqual("board", r["activity"]["key"], "the same activity, still carried")

    def test_a_new_game_has_nothing_to_tell_a_held_poll(self):
        self.ad.note_activity("board")
        self.post("/bye", {"reason": "over", "result": {"winner": "player1"}})
        st, _r = call(self.ad, "/hello", {"game_id": "gN002", "seat": "player2", "vm": "vm2"}, token=self.tok)
        self.assertEqual(200, st)
        call(self.ad, "/decision", dict(decision(i=1), game_id="gN002", vm="vm2"), token=self.tok)
        self.ad.poll_hold_s = 1.2
        t0 = time.monotonic()
        r = call(self.ad, "/poll", {"game_id": "gN002", "vm": "vm2"}, token=self.tok)[1]
        self.assertGreaterEqual(time.monotonic() - t0, 1.1, "no early return for the old game's activity")
        self.assertNotIn("activity", r)

    def test_a_turn_that_ended_untold_ends_no_held_poll(self):
        self.ad.note_activity("attack")
        self.post("/decided_by_bot", {"id": 1, "gen": 1, "reason": "test"})
        self.assertFalse(self.ad.cur_open, "PRECONDITION: the agent's turn is over")
        self.ad.poll_hold_s = 1.2
        t0 = time.monotonic()
        r = self.poll()
        self.assertGreaterEqual(time.monotonic() - t0, 1.1, "nothing to tell off the agent's turn")
        self.assertNotIn("activity", r)

    def test_a_new_activity_ends_a_held_poll_early(self):
        t, out = self.poll_in_thread()
        time.sleep(0.2)
        self.ad.note_activity("attack")
        t.join(3)
        self.assertFalse(t.is_alive())
        self.assertLess(out["took"], 1.5, "returned early, not at the 4 s hold")
        self.assertEqual(("idle", "attack"), (out["r"]["kind"], out["r"]["activity"]["key"]))

    def test_a_new_activity_wakes_the_held_poll_at_once(self):
        t, out = self.poll_in_thread()
        time.sleep(0.2)
        self.ad.note_activity("attack")
        t.join(3)
        self.assertLess(out["took"], 0.6, "woken, not found at the next 1 s check")

    def test_a_hold_that_ran_out_does_not_delay_the_next_early_return(self):
        self.ad.poll_hold_s = 0.3
        self.assertNotIn("activity", self.poll(), "a hold that ran out")
        self.ad.poll_hold_s = 4.0
        self.ad.note_activity("husks")
        t0 = time.monotonic()
        r = self.poll()
        self.assertLess(time.monotonic() - t0, 0.5, "no 1 s gap after a poll that did not end early")
        self.assertEqual("husks", r["activity"]["key"])

    def test_plan_done_ends_a_held_poll_early(self):
        t, out = self.poll_in_thread()
        time.sleep(0.2)
        self.ad.note_plan_done()
        t.join(3)
        self.assertLess(out["took"], 1.5)
        self.assertIs(True, out["r"].get("plan_done"))

    def test_an_activity_set_between_polls_is_carried_at_once(self):
        self.ad.note_activity("husks")
        t0 = time.monotonic()
        r = self.poll()
        self.assertLess(time.monotonic() - t0, 1.0)
        self.assertEqual("husks", r["activity"]["key"])

    def test_early_returns_are_at_most_one_a_second(self):
        self.ad.note_activity("board")
        r1 = self.poll()
        t1 = time.monotonic()
        self.assertEqual("board", r1["activity"]["key"])
        self.ad.note_activity("attack")
        r2 = self.poll()
        t2 = time.monotonic()
        self.assertEqual("attack", r2["activity"]["key"])
        self.assertGreaterEqual(t2 - t1, ACTIVITY_GAP_S - 0.05, "the second early return waited out the gap")
        self.assertLess(t2 - t1, ACTIVITY_GAP_S + 0.8, "and came soon after it")

    def test_an_answer_during_the_hold_is_delivered_once(self):
        self.post("/decision", decision(i=1))
        self.ad.decision(0.05)
        self.ad.note_activity("board")
        self.poll()  # an early idle reply (the activity)
        out = {}
        t = threading.Thread(target=lambda: out.update(r=self.ad.answer(1, code="2", timeout_s=4)), daemon=True)
        t.start()
        self.ad.note_activity("move")
        got = []
        for _ in range(4):
            r = self.poll(got=got[-1]["seq"] if got else 0)
            if r["kind"] == "answer":
                got.append(r)
                break
        self.assertEqual(1, len(got), "the answer was handed out")
        self.assertEqual("2", got[0]["code"])
        nxt = self.poll(got=got[0]["seq"])
        self.assertEqual("idle", nxt["kind"], "and not handed out twice")
        self.post("/delivered", {"id": 1, "gen": 1, "ok": True, "seq": got[0]["seq"]})
        self.post("/decision", decision(i=2))
        t.join(5)
        self.assertNotIn("error", out["r"])


class FakeCore:
    """A Core stand-in on a real HttpAdapter: the commands Session._call routes."""

    def __init__(self, ad):
        self.adapter = ad
        self.plan = FakeBook()
        self.wait_text = "DECISION"

    def helper(self, name, *parts):
        return f"HELPER {name}"

    def wait_for_turn(self, timeout_s):
        d = self.adapter.decision(0.05)
        return self.wait_text if d.get("status") == "decision" else "STATUS: waiting"

    act_hands = False  # the act's plan ends at the agent's next decision (handed to it)

    def act(self, plan):
        if self.act_hands:
            self.adapter.decision(0.05)
        return "ACT"

    def state(self, detail):
        return "STATE"

    def rules(self, topic):
        return "RULES"

    def reach(self, unit):
        return "REACH"

    def set_orders(self, t):
        return "ORDERS"

    def lessons_cmd(self, t):
        return "LESSONS"

    def plan_cmd(self, text):
        verb, _sep, body = text.partition("\n") if "\n" in text else text.partition(" ")
        if verb in ("setup", "game") and body:
            setattr(self.plan, verb, body)
        return "PLAN"


class FakeBook:
    """The PlanBook's two slots as core keeps them (spec 2.0): None until that plan is stored."""

    def __init__(self, setup=None, game=None):
        self.setup = setup
        self.game = game


class TestSessionHook(Base):
    def setUp(self):
        super().setUp()
        self.s = Session()
        self.s.core = FakeCore(self.ad)

    def key(self):
        return self.ad.activity[0] if self.ad.activity else None

    def test_a_command_sets_its_key_on_arrival(self):
        for fn, args, key in [
            ("odds", {"args": "M1 E1"}, "attack"),
            ("threats", {}, "threats"),
            ("reach", {"unit": "M1"}, "distances"),
            ("state", {"detail": "deck enemy"}, "decks"),
            ("rules", {"topic": CARD}, "card"),
            ("act", {"plan": ["1"]}, "move"),
            ("lessons", {"args": ""}, "lessons"),
        ]:
            with self.subTest(fn=fn):
                self.s.call(fn, args)
                self.assertEqual(key, self.key())

    def test_an_unknown_command_leaves_the_activity_as_it_was(self):
        self.s.call("odds", {})
        self.s.call("orders", {"text": "hold"})
        self.assertEqual("attack", self.key())

    def test_a_wait_sets_board_only_when_it_handed_a_decision(self):
        self.s.call("threats", {})
        with self.ad.cv:
            self.ad.cur_open = False  # (the decision was taken meanwhile)
        self.s.call("wait_for_turn", {"timeout_s": 0.05})
        self.assertEqual("threats", self.key(), "a wait that handed nothing")
        self.post("/decision", decision(i=2))
        self.s.call("wait_for_turn", {"timeout_s": 0.05})
        self.assertEqual("board", self.key())

    def test_an_act_that_hands_the_next_decision_sets_board(self):
        self.s.call("act", {"plan": ["1"]})
        self.assertEqual("move", self.key(), "an act that handed nothing")
        self.s.core.act_hands = True
        self.s.call("act", {"plan": ["1"]})
        self.assertEqual("board", self.key())

    def test_plan_material_is_decks_then_plan_write(self):
        self.s.call("plan", {"args": "material"})
        self.assertEqual("decks", self.key(), "decks first, until a reply has told it")
        self.assertEqual("decks", self.poll()["activity"]["key"])
        self.assertEqual("plan_write", self.key())
        self.assertEqual("plan_write", self.poll()["activity"]["key"])

    def test_a_plan_read_is_not_followed_by_plan_write(self):
        self.s.call("plan", {"args": ""})
        self.poll()
        self.assertEqual("plan_read", self.key())

    def test_the_setup_plan_stored_says_plan_done_with_its_stage_once(self):
        self.s.call("plan", {"args": "help"})
        self.assertFalse(self.ad.plan_done_owed, "nothing stored")
        self.s.call("plan", {"args": "setup\nbid: max 2\ncorner: win -> zone\nr1: two units to the husks"})
        self.assertTrue(self.ad.plan_done_owed)
        r = self.poll()
        self.assertEqual((True, "setup"), (r.get("plan_done"), r.get("plan_stage")))
        self.s.call("plan", {"args": "keep"})
        self.assertNotIn("plan_done", self.poll(), "once a game")

    def test_the_game_plan_stored_says_its_stage_alone_once(self):
        self.s.call("plan", {"args": "setup\nbid: max 2"})
        self.poll()
        self.s.call("plan", {"args": "game\nwin: husk_2 and husk_4, 40 by R6"})
        r = self.poll()
        self.assertEqual("game", r.get("plan_stage"))
        self.assertNotIn("plan_done", r, "an older mod reads plan_done as the step's end: never sent for the game plan")
        self.s.call("plan", {"args": "amend echo: keep 2 for Rebounding Throw"})
        self.assertNotIn("plan_stage", self.poll(), "once a game: no line for an amend")

    def test_a_new_book_a_new_game_may_say_both_again(self):
        self.s.call("plan", {"args": "setup\nbid: max 2"})
        self.s.call("plan", {"args": "game\nwin: husk_2, R6"})
        self.poll()
        self.poll()
        self.s.core.plan = FakeBook()
        self.s.call("plan", {"args": "setup\nbid: max 1"})
        self.assertTrue(self.ad.plan_done_owed)

    def test_a_wait_whose_reply_holds_the_round_check_is_plan_check(self):
        self.s.core.wait_text = (
            "DECISION #9 initiative_bid\n"
            + PLAN_CHECK_HEAD
            + 'R3, plan v2; put "plan keep" first in your next act, or "plan amend <field>: <text>"):\n'
            + "  win: claims on husk_2 and husk_4 plus the Sigrith kill, 40 by R6"
        )
        self.post("/decision", decision(i=2))
        self.s.call("wait_for_turn", {"timeout_s": 0.05})
        self.assertEqual("plan_check", self.key())
        # a reply without it: board, as before
        self.s.core.wait_text = "DECISION #10 initiative_bid"
        self.post("/decision", decision(i=3))
        self.s.call("wait_for_turn", {"timeout_s": 0.05})
        self.assertEqual("board", self.key())

    def test_the_check_head_mid_text_or_the_stopped_act_line_is_not_the_block(self):
        self.s.core.wait_text = (
            'DECISION\nsee GAME PLAN CHECK (R3) above\nGAME PLAN CHECK: nothing was sent: put "plan keep"'
        )
        self.post("/decision", decision(i=2))
        self.s.call("wait_for_turn", {"timeout_s": 0.05})
        self.assertEqual("board", self.key())

    def test_an_act_answering_the_check_shows_the_answer_then_the_move(self):
        self.s.call("act", {"plan": ["plan amend echo: keep 2 for Rebounding Throw", "1"]})
        self.assertEqual("plan_amend", self.poll()["activity"]["key"])
        self.assertEqual("move", self.poll()["activity"]["key"])

    def test_plan_material_at_the_planning_step_is_followed_by_setup_write(self):
        with self.ad.cv:
            self.ad.cur = dict(self.ad.cur, type=PLAN_STEP)
        self.s.call("plan", {"args": "material"})
        self.assertEqual("decks", self.poll()["activity"]["key"])
        self.assertEqual("setup_write", self.poll()["activity"]["key"])

    def test_the_replies_the_agent_reads_are_unchanged(self):
        self.assertEqual("HELPER odds", self.s.call("odds", {}))
        self.assertEqual("PLAN", self.s.call("plan", {"args": "setup\nbid: max 2"}))

    def test_an_adapter_without_the_hook_is_fine(self):
        class Bare:
            pass

        self.s.core.adapter = Bare()
        self.assertEqual("HELPER odds", self.s.call("odds", {}))


class TestPlanStageReplies(Base):
    """The adapter's half of the two chat lines (spec 2.8): plan_done (+ plan_stage "setup") when the setup plan is
    stored, so an older mod still ends its planning step; plan_stage "game" alone for the game plan, which an older
    mod ignores."""

    def test_setup_rides_with_plan_done(self):
        self.ad.note_plan_done("setup")
        r = self.poll()
        self.assertEqual((True, "setup"), (r.get("plan_done"), r.get("plan_stage")))
        r = self.poll()
        self.assertNotIn("plan_done", r)
        self.assertNotIn("plan_stage", r)

    def test_the_default_stage_is_the_setup_plans(self):
        self.ad.note_plan_done()
        self.assertEqual("setup", self.poll().get("plan_stage"))

    def test_game_rides_alone_once(self):
        self.ad.note_plan_done("game")
        r = self.poll()
        self.assertEqual("game", r.get("plan_stage"))
        self.assertNotIn("plan_done", r)
        self.assertNotIn("plan_stage", self.poll())

    def test_both_owed_one_reply_each_the_setup_first(self):
        self.ad.note_plan_done("game")
        self.ad.note_plan_done("setup")
        r1, r2, r3 = self.poll(), self.poll(), self.poll()
        self.assertEqual((True, "setup"), (r1.get("plan_done"), r1.get("plan_stage")))
        self.assertEqual((None, "game"), (r2.get("plan_done"), r2.get("plan_stage")))
        self.assertNotIn("plan_stage", r3)

    def test_the_game_plan_never_closes_the_planning_step_or_marks_the_setup_stored(self):
        with self.ad.cv:
            self.ad.cur = dict(self.ad.cur, type=PLAN_STEP)
        self.ad.note_plan_done("game")
        self.assertTrue(self.ad.cur_open)
        self.assertIsNone(self.ad.plan_stored_game)
        self.ad.note_plan_done("setup")
        self.assertFalse(self.ad.cur_open)
        self.assertEqual(self.gid, self.ad.plan_stored_game)

    def test_each_stage_ends_the_writing_line(self):
        self.ad.note_activity("setup_write")
        self.ad.note_plan_done("setup")
        self.assertNotIn("activity", self.poll())
        self.ad.note_activity("setup_write")
        self.ad.note_plan_done("game")
        self.assertEqual("setup_write", self.poll()["activity"]["key"], "the game plan does not end the setup's")
        self.ad.note_activity("plan_write")
        self.ad.note_plan_done("game")
        self.assertNotIn("activity", self.poll())

    def test_the_step_said_again_carries_the_setup_stage(self):
        self.ad.note_plan_done("setup")
        self.poll()
        r = self.poll(planning=True)
        self.assertEqual((True, "setup"), (r.get("plan_done"), r.get("plan_stage")))

    def test_a_bad_stage_is_dropped(self):
        for bad in ("combos", None, 5, "GAME"):
            self.ad.note_plan_done(bad)
        self.assertEqual({"kind", "agent_seen_s"}, set(self.poll()))

    def test_a_new_game_owes_neither(self):
        self.ad.note_plan_done("game")
        self.post("/bye", {"reason": "over", "result": {"winner": "player1"}})
        st, _r = call(self.ad, "/hello", {"game_id": "gN009", "seat": "player2", "vm": "vm9"}, token=self.tok)
        self.assertEqual(200, st)
        r = call(self.ad, "/poll", {"game_id": "gN009", "vm": "vm9"}, token=self.tok)[1]
        self.assertNotIn("plan_stage", r)


class TestPlanHelp(unittest.TestCase):
    """The plan's command forms as the CLI and the MCP tool give them (spec 2.1 / 2.2)."""

    SETUP = [
        "setup",
        "terrain: tall pieces between the centre husks and corner 4's exits",
        'husks: one central, one 8" from each long edge',
        "bid: max 2",
        "corner: win -> initiative; lose -> no preference",
        "r1: two cheap fast units to the two nearest husks",
    ]

    def test_a_multi_line_body_in_one_argument_passes_unchanged(self):
        body = "\n".join(self.SETUP)
        self.assertEqual(body, cli.plan_text([body]))
        game = "game\nwin: claims on husk_2 and husk_4, 40 by R6\nrule: carriers no lone charge\nrule: keep 3 echo"
        self.assertEqual(game, cli.plan_text([game]))

    def test_one_quoted_argument_per_field_line(self):
        self.assertEqual("\n".join(self.SETUP), cli.plan_text(self.SETUP))
        self.assertEqual("\n".join(self.SETUP), cli.plan_text(["setup", "\n".join(self.SETUP[1:])]))

    def test_plain_words_a_field_name_starts_a_line(self):
        words = "game win: husk_2 and husk_4 by R6 targets: Sigrith Andravos rule: keep 3 echo rule: Seeker hp >= 6"
        self.assertEqual(
            "game\nwin: husk_2 and husk_4 by R6\ntargets: Sigrith Andravos\nrule: keep 3 echo\nrule: Seeker hp >= 6",
            cli.plan_text(words.split()),
        )

    def test_the_other_forms_join_with_spaces_as_before(self):
        for parts, want in [
            (["keep"], "keep"),
            (["amend", "echo:", "keep", "2", "for", "Rebounding", "Throw"], "amend echo: keep 2 for Rebounding Throw"),
            (["amend echo: keep 2 for Rebounding Throw"], "amend echo: keep 2 for Rebounding Throw"),
            (["rule", "2:", "Seeker", "hp", ">=", "6"], "rule 2: Seeker hp >= 6"),
            (["rule", "1", "off"], "rule 1 off"),
            (["material", "enemy"], "material enemy"),
            ([], ""),
            (["setup"], "setup"),
        ]:
            with self.subTest(parts=parts):
                self.assertEqual(want, cli.plan_text(parts))

    def test_the_cli_sends_the_body_through_unchanged(self):
        sent = {}

        def fake_call(port, fn, body, tf):
            sent["fn"], sent["body"] = fn, body
            return "ok"

        orig = cli.call
        cli.call = fake_call
        try:
            for argv in (["plan", "\n".join(self.SETUP)], ["plan", *self.SETUP]):
                with self.subTest(argv=argv):
                    sent.clear()
                    cli.main(argv)
                    self.assertEqual(("plan", {"args": "\n".join(self.SETUP)}), (sent["fn"], sent["body"]))
        finally:
            cli.call = orig

    def test_the_cli_help_names_the_forms(self):
        h = cli.HELPER_HELP["plan"]
        for form in (
            "plan setup",
            "plan game",
            "plan amend <field>: <text>",
            "plan rule <n>",
            "plan help",
        ):
            self.assertIn(form, h)
        self.assertNotIn("Claude", h)
        self.assertNotIn("bot", h)

    def test_the_mcp_tool_names_the_forms(self):
        d = mcp_server.PLAN_TOOL["description"]
        for form in (
            "'setup'",
            "'game'",
            "'amend <field>: <text>'",
            "'rule <n>: <rule>'",
            "'rule <n> off'",
            "'help'",
            "'material'",
            "'skip'",
            "bid: max <N>",
            "corner:",
            "r1:",
            "win:",
            "targets:",
            "rule:",
            '["plan amend targets: E2", ',
            "GAME PLAN CHECK",
        ):
            self.assertIn(form, d, form)
        # S302: the round check waits for no answer: 'keep' is no longer offered
        for gone in ("three parts", "write <plan|combos|threats>", "sheet", "'keep'", "plan keep"):
            self.assertNotIn(gone, d)
        self.assertNotIn("Claude", d)


if __name__ == "__main__":
    unittest.main()
