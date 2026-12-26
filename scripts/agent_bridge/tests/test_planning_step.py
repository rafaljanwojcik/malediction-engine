"""The table's planning step (2026-12-23; docs/dev/agent_bridge.md "The planning step", docs/dev/agent_game_plan.md
"When the agent plans"). With the game plan on, the connector's hello says `game_plan: true`; the mod then opens the
game with one decision of the agent's seat, `agent_plan`, before anyone's first prompt. The agent reads it like any
decision (wait_for_turn, CLI and MCP alike), plans (`lessons`, `plan material`, `plan setup` with its fields), and
(2026-12-24) the step ends when the setup plan is stored: Session tells the adapter (note_plan_done), the next poll reply carries `plan_done`, the
mod answers the step and the game starts. `plan skip` answers the step itself; an act is refused with a plain line; the
step is never answered for the agent. With the switch off nothing of it exists (the hello is as before). The Lua half
is spec/s285_agent_planning_step_spec.lua.

    python -m unittest scripts.agent_bridge.tests.test_planning_step
"""

from __future__ import annotations

import copy
import os
import sys
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import game_plan as G  # noqa: E402
from core import NEVER_AUTO, Core  # noqa: E402
from http_adapter import PLAN_STEP, HttpAdapter  # noqa: E402
from session import Session, activity_of  # noqa: E402
from test_game_plan import clean_env, plan_core, setup_case  # noqa: E402
from test_sd import FakeClock, call, code_of, decision  # noqa: E402

GID = "gP001"
# a setup plan as the agent writes it (spec 2.1): one command, one field a line
SETUP = "setup\nbid: max 2 keep echo for the deploy\ncorner: win -> initiative; lose -> either\nr1: two cheap units to husk_1"


def step(i=1, gen=1, seat="player2", forced=False):
    """The planning step's body as the mod posts it (AgentView.payload of the `agent_plan` decision; the post adds
    game_id and vm). The keys the mod sends: serial, round, id, events, gen, view, type, options, protocol, status,
    seat, own_activation; its one option is Bot.GENERIC's "start" (code 1). No `forced`: the mod sends none for it
    (`forced=True` is the shape a forced body would have, for the never-answered check)."""
    d = {
        "status": "decision",
        "id": i,
        "gen": gen,
        "seat": seat,
        "type": PLAN_STEP,
        "round": 1,
        "options": [{"code": "1", "label": "start"}],
        "view": {"round": 1, "phase": "setup", "units": []},
        "events": [],
        "serial": i,
        "protocol": 2,
        "own_activation": False,
    }
    if forced:
        d["forced"] = True
    return d


class Env(unittest.TestCase):
    PLAN = True

    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()
        clean_env()
        if self.PLAN:
            os.environ["AGENT_BRIDGE_GAME_PLAN"] = "1"

    def tearDown(self):
        self._env.stop()


class AdapterBase(Env):
    HOLD = 0.05

    def adapter(self, plan_on=True):
        self.clk = FakeClock()
        ad = HttpAdapter(clock=self.clk, poll_hold_s=self.HOLD, query_timeout_s=0.2, log=lambda s: None)
        ad.plan_on = plan_on
        ad.new_code()
        ad.notices()
        st, r = call(ad, "/pair", {"code": code_of(ad)})
        self.assertEqual(200, st, r)
        self.tok = r["token"]
        st, self.hello = call(ad, "/hello", {"game_id": GID, "seat": "player2", "vm": "vm1"}, token=self.tok)
        self.assertEqual(200, st, self.hello)
        self.ad = ad
        return ad

    def post(self, route, body):
        return call(self.ad, route, dict(body, game_id=GID, vm="vm1"), token=self.tok)

    def poll(self, **body):
        return self.post("/poll", body)[1]


class TestHello(AdapterBase):
    def test_plan_on_the_hello_says_game_plan(self):
        self.adapter(plan_on=True)
        self.assertIs(True, self.hello.get("game_plan"))

    def test_plan_off_the_hello_is_exactly_as_before(self):
        self.adapter(plan_on=False)
        self.assertEqual({"ok": True, "agent": "none", "resumed": False}, self.hello)

    def test_session_sets_the_switch_from_the_core(self):
        for on in (True, False):
            with self.subTest(on=on), mock.patch.dict(os.environ, {}):
                clean_env()
                if on:
                    os.environ["AGENT_BRIDGE_GAME_PLAN"] = "1"
                os.environ["AGENT_BRIDGE_ALLOW_SLOW"] = "1"
                os.environ["AGENT_BRIDGE_MIRROR"] = "0"
                s = Session(workdir=self._tmp())
                s.start_mod_game(port=0)
                try:
                    self.assertIs(on, s.core.adapter.plan_on)
                finally:
                    s.core.stop()

    def _tmp(self):
        import tempfile

        d = tempfile.mkdtemp()
        self.addCleanup(lambda: __import__("shutil").rmtree(d, ignore_errors=True))
        return d


class TestPlanDone(AdapterBase):
    def setUp(self):
        super().setUp()
        self.adapter()

    def test_plan_done_closes_the_open_step_and_rides_the_next_poll(self):
        self.post("/decision", step())
        self.assertEqual(PLAN_STEP, self.ad.decision(0.01)["type"])
        self.ad.note_plan_done()
        self.assertFalse(self.ad.cur_open, "the step is closed: the table ends it")
        self.assertEqual({"status": "waiting"}, self.ad.decision(0.01))
        self.assertIs(True, self.poll().get("plan_done"))
        self.assertNotIn("plan_done", self.poll(), "once")

    def test_plan_done_leaves_any_other_decision_open(self):
        self.post("/decision", decision(i=1))
        self.ad.note_plan_done()
        self.assertTrue(self.ad.cur_open)
        self.assertEqual("action_choose_action", self.ad.decision(0.01)["type"])

    def test_the_step_sent_again_once_the_plan_is_stored_is_never_opened(self):
        self.post("/decision", step())
        self.ad.decision(0.01)
        self.ad.note_plan_done()
        self.poll()
        # the mod's re-send (a reconnect, a stall recovery): not opened, plan_done said again
        st, r = self.post("/decision", step(gen=2))
        self.assertEqual((200, True), (st, r.get("ok")))
        self.assertFalse(self.ad.cur_open)
        self.assertIs(True, self.poll().get("plan_done"))
        # the next real decision opens as ever
        self.post("/decision", decision(i=2))
        self.assertTrue(self.ad.cur_open)

    def test_a_poll_naming_the_step_up_hears_plan_done_again_while_it_is_stored(self):
        self.assertNotIn("plan_done", self.poll(planning=True), "nothing stored: nothing said")
        self.post("/decision", step())
        self.ad.note_plan_done()
        self.poll()
        self.assertNotIn("plan_done", self.poll(), "the step is not up: said once")
        self.assertIs(True, self.poll(planning=True).get("plan_done"), "the reply that said it was lost")
        self.assertIs(True, self.poll(planning=True).get("plan_done"))
        self.assertNotIn("plan_done", self.poll(planning="yes"), "only true counts")

    def test_another_games_stored_plan_says_nothing(self):
        self.post("/decision", step())
        self.ad.note_plan_done()
        self.poll()
        self.ad.fresh_pair = True
        st, r = call(self.ad, "/hello", {"game_id": "gP002", "seat": "player2", "vm": "vm2"}, token=self.tok)
        self.assertEqual(200, st, r)
        st, r = call(self.ad, "/poll", {"game_id": "gP002", "vm": "vm2", "planning": True}, token=self.tok)
        self.assertNotIn("plan_done", r)
        st, r = call(self.ad, "/decision", dict(step(), game_id="gP002", vm="vm2"), token=self.tok)
        self.assertTrue(self.ad.cur_open, "a new game's step opens")


class CoreBase(Env):
    def core(self, lessons=False, after=None):
        if lessons:
            os.environ["AGENT_BRIDGE_LESSONS"] = "1"
            os.environ["AGENT_BRIDGE_LESSONS_FILE"] = str(Path(self._tmp()) / "l.json")
        d, v, _de = setup_case()
        st = step(seat=d["seat"])
        nxt = after if after is not None else d
        c = plan_core(queue=[st, nxt])
        self.trail = []
        c.trail = lambda kind, a, reply: self.trail.append((kind, a))
        return c

    def _tmp(self):
        import shutil
        import tempfile

        dd = tempfile.mkdtemp()
        self.addCleanup(lambda: shutil.rmtree(dd, ignore_errors=True))
        return dd


class TestCore(CoreBase):
    def test_the_step_is_shown_with_its_line_and_never_answered_for_the_agent(self):
        self.assertIn(PLAN_STEP, NEVER_AUTO)
        c = self.core()
        text = c.wait_for_turn(1.0)
        self.assertIn("DECISION #1 agent_plan", text)
        self.assertIn(G.setup_step_line(False), text)
        self.assertNotIn(G.SETUP_START_LINE, text, "the step's line in place of the start line")
        self.assertEqual([], c.adapter.answers, "one forced option, still the agent's")
        # each time it is shown
        self.assertIn(G.setup_step_line(False), c.state("full"))
        # the own list is read at it (round 1, setup), as at the first decision before
        self.assertTrue(c.plan_own)

    def test_with_the_lessons_on_the_line_names_lessons_first(self):
        # S298: the notes are shown in the reply itself (notes_view); the line no longer points to `lessons`
        c = self.core(lessons=True)
        text = c.wait_for_turn(1.0)
        self.assertIn(G.setup_step_line(True), text)
        self.assertEqual(G.setup_step_line(True), G.setup_step_line(False))
        self.assertNotIn(G.START_LESSONS, text)
        self.assertNotIn("`lessons`", G.setup_step_line(False))

    def test_an_act_on_the_step_sends_nothing_and_says_so(self):
        c = self.core()
        c.wait_for_turn(1.0)
        for plan in (["1"], ["1!"], [{"code": "1", "force": True}]):
            with self.subTest(plan=plan):
                self.assertEqual(G.SETUP_STEP_ACT_STOP, c.act(plan))
        self.assertEqual([], c.adapter.answers)
        self.assertIn("setup", c.plan.stops_said, "the step is the setup plan's one stop")
        self.assertIn("step_act_stop", [a.get("event") for k, a in self.trail if k == "plan"])

    def test_plan_skip_answers_the_step_and_shows_the_next_decision(self):
        c = self.core()
        c.wait_for_turn(1.0)
        out = c.plan_cmd("skip")
        self.assertEqual([(1, "1", None)], c.adapter.answers)
        self.assertIn("place here", out, "the next decision (the placement prompt) is the reply")
        self.assertIn("skip", [a.get("event") for k, a in self.trail if k == "plan"])
        # the game's first real act is not stopped again: skipping was the agent's choice
        self.assertNotIn("nothing was sent", c.act(["1"]))  # S296: no first-act stop exists any more
        self.assertEqual(2, len(c.adapter.answers))

    def test_plan_skip_with_no_step_open(self):
        c = self.core()
        c.adapter.queue.pop(0)
        c.wait_for_turn(1.0)
        self.assertEqual(G.STEP_NONE, c.plan_cmd("skip"))
        self.assertEqual([], c.adapter.answers)

    def test_once_stored_the_step_reads_stored_and_an_act_or_skip_sends_nothing(self):
        c = self.core()
        c.wait_for_turn(1.0)
        self.assertIn("stored", c.plan_cmd(SETUP))
        self.assertEqual(G.SETUP_STEP_DONE_LINE, c.act(["1"]))
        self.assertEqual(G.SETUP_STEP_DONE_LINE, c.plan_cmd("skip"))
        self.assertIn(G.SETUP_STEP_DONE_LINE, c.state("full"))
        self.assertEqual([], c.adapter.answers)

    def test_a_second_wait_on_the_step_repeats_the_step_line_never_answer_it_with_act(self):
        c = self.core()
        c.wait_for_turn(1.0)
        again = c.wait_for_turn(1.0)
        self.assertEqual(G.setup_step_line(False), again)
        self.assertNotIn("answer it with act", again)
        c.plan_cmd(SETUP)
        self.assertEqual(G.SETUP_STEP_DONE_LINE, c.wait_for_turn(1.0))

    def test_an_incomplete_setup_plan_is_stored_at_the_step(self):
        # S303 (M17): the planning step never refuses a setup plan: what parses is stored, the rest named; the table
        # is held as before (until a setup plan is stored, or skipped)
        for bad in ("setup\nbid: max 2\ncorner: either", "setup\nbid: all of it\ncorner: zone\nr1: husk_1"):
            with self.subTest(bad=bad):
                c = self.core()
                c.wait_for_turn(1.0)
                out = c.plan_cmd(bad)
                self.assertNotIn("REFUSED", out)
                self.assertTrue(c.plan.complete())
                self.assertEqual(G.SETUP_STEP_DONE_LINE, c.act(["1"]))
                self.assertEqual([], c.adapter.answers)
                self.assertNotIn("game", c.plan.stops_said)

    def test_skip_still_answers_the_step(self):
        c = self.core()
        c.wait_for_turn(1.0)
        self.assertIn(G.setup_step_line(False), c.state("full"))
        self.assertEqual(G.SETUP_STEP_ACT_STOP, c.act(["1"]))
        c.plan_cmd("skip")
        self.assertEqual([(1, "1", None)], c.adapter.answers)
        # the game plan is still asked for at R1 deploy: skip skips the setup plan only
        self.assertNotIn("game", c.plan.stops_said)

    def test_a_game_plan_at_the_step_is_refused_with_its_reason(self):
        # fix round (review lua #3): a game plan written while the step is open would leave the table's "preparing
        # its setup plan" heading up until the 90 s popup: refused, nothing stored, the step still open
        c = self.core()
        c.wait_for_turn(1.0)
        out = c.plan_cmd("game\nwin: claims on husk_1 for 40 by R6")
        self.assertEqual(G.SETUP_STEP_GAME, out)
        self.assertIsNone(c.plan.game)
        self.assertIn(G.setup_step_line(False), c.state("full"))
        self.assertIn("stored", c.plan_cmd(SETUP))
        self.assertIn("stored", c.plan_cmd("game\nwin: claims on husk_1 for 40 by R6"), "after the setup plan: stored")

    def test_a_forced_body_is_not_answered_either(self):
        d, _v, _de = setup_case()
        c = plan_core(queue=[step(seat=d["seat"], forced=True), d])
        c.trail = lambda *a: None
        self.assertIn("agent_plan", c.wait_for_turn(1.0))
        self.assertEqual([], c.adapter.answers)

    def test_plan_skip_is_the_move_activity(self):
        self.assertEqual("move", activity_of("plan", {"args": "skip"}))
        self.assertIsNone(activity_of("plan", {"args": "skip now"}))


class TestCoreOff(CoreBase):
    PLAN = False

    def test_switch_off_no_line_and_skip_is_off(self):
        c = self.core()
        text = c.wait_for_turn(1.0)
        self.assertNotIn(G.START_PREFIX, text)
        self.assertEqual("plan: the game plan is off here", c.plan_cmd("skip"))


class TestSessionEndToEnd(AdapterBase):
    """A real Session, Core and HttpAdapter: the step handed by a wait, the setup plan, the table told, the step closed."""

    def setUp(self):
        super().setUp()
        self.adapter()
        self.s = Session()
        self.s.core = Core(self.ad)
        self.s.core.trail = lambda *a: None
        # the game side's answers, as the mirror or the mod would give them (no TTS here)
        _d, self.v, _de = setup_case()
        self.ad.view = lambda active=None, full=False: copy.deepcopy(self.v)
        self.ad.query = lambda op, **kw: {}

    def test_the_setup_plan_and_the_table_is_told(self):
        st = step()
        st["view"] = copy.deepcopy(self.v)
        self.post("/decision", st)
        text = self.s.call("wait_for_turn", {"timeout_s": 0.2})
        self.assertIn("agent_plan", text)
        self.assertIn(G.setup_step_line(False), text)
        self.assertEqual("board", self.ad.activity[0])
        self.assertFalse(self.ad.plan_done_owed)
        # S303 (M17): at the step even an incomplete setup plan is stored (the rest named) and the table told
        out = self.s.call("plan", {"args": "setup\nbid: max 2"})
        self.assertIn("stored", out)
        self.assertIn("corner, r1 missing", out)
        self.assertTrue(self.ad.plan_done_owed)
        self.assertFalse(self.ad.cur_open, "the step closed for the agent")
        self.assertIs(True, self.poll().get("plan_done"))
        self.assertIn("STATUS", self.s.call("wait_for_turn", {"timeout_s": 0.05}))

    def test_waits_after_the_plan_is_stored_do_not_say_plan_done_again(self):
        st = step()
        st["view"] = copy.deepcopy(self.v)
        self.post("/decision", st)
        self.s.call("wait_for_turn", {"timeout_s": 0.2})
        self.s.call("plan", {"args": SETUP})
        self.assertIs(True, self.poll().get("plan_done"))
        for _ in range(3):
            self.s.call("wait_for_turn", {"timeout_s": 0.05})
            self.assertFalse(self.ad.plan_done_owed, "a plain wait does not wake the mod's poll again")
            self.assertNotIn("plan_done", self.poll())

    def test_the_step_handed_again_with_the_plan_stored_tells_the_table_again(self):
        # a connector started again in the same game (its adapter has no memory): the step comes, the plan is there
        self.s.core.plan.setup = G.SetupPlan()
        self.s._plan_told = {"setup": self.s.core.plan}
        self.post("/decision", step())
        self.s.call("wait_for_turn", {"timeout_s": 0.2})
        self.assertTrue(self.ad.plan_done_owed)
        self.assertFalse(self.ad.cur_open)


class TestTwoSeatsAndHeadless(Env):
    def test_an_adapter_without_the_hooks_is_fine(self):
        """A headless seat (ConsoleAdapter, two_seats.SeatAdapter) has no note_plan_done and no hello: no step there,
        and the session's hook is a no-op."""

        class Bare:
            pass

        s = Session()
        c = plan_core()
        c.adapter = Bare()
        s.core = c
        c.plan.setup = G.SetupPlan()
        s._narrate_after("plan", {"args": "setup\nbid: max 1"}, None)
        s._narrate_after("wait_for_turn", {}, 0)

    def test_no_headless_adapter_has_the_step(self):
        import adapter as A
        import two_seats as T

        for cls in (A.ConsoleAdapter, T.SeatAdapter):
            with self.subTest(cls=cls.__name__):
                self.assertFalse(hasattr(cls, "note_plan_done"))
                self.assertFalse(hasattr(cls, "plan_on"))


if __name__ == "__main__":
    unittest.main()
