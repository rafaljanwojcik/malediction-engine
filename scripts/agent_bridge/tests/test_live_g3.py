"""Live game live_g3 (2026-12-06, Opus on Blue vs Normal, lost 21-43): the connector's faults under a slow game.

TTS took ~78 s to confirm answers in setup and deploy (the Normal bot's own thinking freezes it; no poll at all
meanwhile). Fault 1: a staging plan whose first step was not confirmed in time stopped "the decision is the opponent's
now" and dropped its other steps, although the next decision was the seat's own (#12, #13). Fault 2: the same slow
confirm said "not heard from the TTS mod for 1:26 ... the player may need to pair again" while the mod was alive.

    python -m unittest scripts/agent_bridge/tests/test_live_g3.py -v
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import Core  # noqa: E402
from http_adapter import HttpAdapter  # noqa: E402
from test_core import Fake, menu, prompt  # noqa: E402
from test_sd import decision  # noqa: E402
from test_sd3 import Base  # noqa: E402


def stage_prompt(i, cards, rnd=1):
    opts = [{"code": str(k), "label": f"stage {c}"} for k, c in enumerate(cards, 1)]
    opts.append({"code": str(len(opts) + 1), "label": "done staging"})
    return dict(prompt(i, "deploy_select", opts), round=rnd)


class SlowGame(Fake):
    """A game whose confirmation of an answer is late: the answer's call returns "waiting" with the answer still out
    (`pending`), and the next decision arrives only when the test releases it."""

    def __init__(self, queue):
        super().__init__(queue)
        self.pending = False
        self.held: list = []
        self.slow_ids: set = set()

    def answer(self, dec_id, code=None, value=None, timeout_s=50.0, auto=None):
        if dec_id in self.slow_ids:
            self.queue.pop(0)
            self.answers.append((dec_id, code, value))
            self.pending = True
            return {"delivered": code or value, "events": [], "next": {"status": "waiting"}}
        return super().answer(dec_id, code, value, timeout_s, auto)

    def answer_pending(self) -> bool:
        return self.pending

    def confirm(self):
        self.pending = False
        self.queue = self.held + self.queue
        self.held = []


class TestUnconfirmedStepPausesThePlan(unittest.TestCase):
    def setUp(self):
        self.ad = SlowGame([stage_prompt(11, ["Twinblades Skirmisher", "Auric Evenhand", "Cabra Mauler"])])
        self.ad.slow_ids = {11}
        self.ad.held = [
            stage_prompt(12, ["Auric Evenhand", "Cabra Mauler"]),
            stage_prompt(13, ["Auric Evenhand"]),
            prompt(14, "deploy_place", [{"code": "1", "label": "place Twinblades Skirmisher", "x": 1.0, "z": 1.0}]),
        ]
        self.core = Core(self.ad)
        self.core.wait_for_turn(5)
        self.plan = ["stage Twinblades Skirmisher", "stage Cabra Mauler", "done staging"]

    def test_the_reply_never_says_the_opponent_decides(self):
        out = self.core.act(self.plan)
        self.assertNotIn("opponent's now", out)
        self.assertNotIn("the opponent is playing", out)
        self.assertIn("PAUSED before step 2", out)
        self.assertIn("not confirmed step 1", out)
        self.assertIn("'stage Cabra Mauler' | 'done staging'", out)
        self.assertIn("wait_for_turn", out)

    def test_the_next_wait_carries_out_the_rest_when_the_game_confirms(self):
        self.core.act(self.plan)
        self.ad.confirm()
        out = self.core.wait_for_turn(5)
        self.assertEqual([a[0] for a in self.ad.answers], [11, 12, 13])
        self.assertEqual(self.ad.answers[1][1], "2", "stage Cabra Mauler at #12")
        self.assertEqual(self.ad.answers[2][1], "2", "done staging at #13")
        self.assertIn("RESUMED", out)
        self.assertIn("deploy_place", out)
        # resumed once only
        self.assertIsNone(self.core.paused_plan)

    def test_an_act_while_paused_sends_nothing_and_says_why(self):
        self.core.act(self.plan)
        out = self.core.act(["stage Cabra Mauler"])
        self.assertIn("Nothing was sent", out)
        self.assertIn("not confirmed", out)
        self.assertNotIn("opponent decides now", out)
        self.assertEqual(len(self.ad.answers), 1)

    def test_a_wait_before_the_confirmation_says_so(self):
        self.core.act(self.plan)
        out = self.core.wait_for_turn(1)
        self.assertIn("confirm", out)
        self.assertNotIn("the opponent is playing", out)
        self.assertEqual(len(self.ad.answers), 1)

    def test_a_decision_the_rest_does_not_answer_drops_it_and_says_so(self):
        self.core.act(self.plan)
        self.ad.held = [menu(20, unit="M1")]  # another kind of decision follows
        self.ad.confirm()
        out = self.core.wait_for_turn(5)
        self.assertEqual(len(self.ad.answers), 1, "nothing of the paused plan was sent")
        self.assertIn("PAUSED PLAN DROPPED", out)
        self.assertIn("'stage Cabra Mauler'", out)
        self.assertIn("DECISION #", out)
        self.assertIsNone(self.core.paused_plan)

    def test_a_refusal_reopening_the_same_decision_never_resumes(self):
        self.core.act(self.plan)
        self.ad.held = [stage_prompt(11, ["Twinblades Skirmisher", "Auric Evenhand", "Cabra Mauler"])]
        self.ad.confirm()
        out = self.core.wait_for_turn(5)
        self.assertEqual(len(self.ad.answers), 1)
        self.assertIn("PAUSED PLAN DROPPED", out)

    def test_a_confirmed_step_with_no_next_decision_yet_pauses_too(self):
        # live_g3 #11: the ack came 1 s before the act's wait was released; the seat's next decision 40 s later
        ad = SlowGame([stage_prompt(11, ["Knight", "Raider"])])
        ad.slow_ids = {11}
        core = Core(ad)
        core.wait_for_turn(5)
        ad.pending = False
        ad.answer_pending = lambda: False
        out = core.act(["stage Knight", "stage Raider", "done staging"])
        self.assertNotIn("opponent's now", out)
        self.assertIn("PAUSED before step 2: step 1 ('stage Knight') went through", out)
        self.assertIn("STATUS: waiting for your next decision", out)
        ad.held = [stage_prompt(12, ["Raider"]), stage_prompt(13, [])]
        ad.confirm()
        out = core.wait_for_turn(5)
        self.assertIn("RESUMED", out)
        self.assertEqual([a[0] for a in ad.answers], [11, 12, 13])

    def test_two_seats_keep_the_opponents_words(self):
        # two seats: the adapter says who decides ("opponent"); a confirmed answer is not paused
        wait = {"status": "waiting", "who": "opponent"}
        ad = Fake([stage_prompt(11, ["Knight"])], on_answer=lambda d, c, v, a: {"delivered": c, "next": wait})
        core = Core(ad, two_seat=True)
        core.act_fold_s = 0
        core.wait_for_turn(1)
        out = core.act(["stage Knight", "done staging"])
        self.assertIn("the decision is the opponent's now", out)
        self.assertIsNone(core.paused_plan)

    def test_an_activation_that_ended_meanwhile_is_never_played_on(self):
        ad = SlowGame([menu(1, unit="M1")])
        ad.slow_ids = {1}
        core = Core(ad)
        core.wait_for_turn(5)
        out = core.act(["move 1,2", "end"])
        self.assertIn("PAUSED before step 2", out)
        unit_choice = prompt(5, "action_select_unit", [{"code": "1", "label": "activate M2", "unit": "M2"}])
        ad.held = [unit_choice]
        ad.confirm()
        out = core.wait_for_turn(5)
        self.assertEqual(len(ad.answers), 1)
        self.assertIn("PAUSED PLAN DROPPED: M1's activation ended", out)

    def test_a_new_round_drops_it(self):
        ad = SlowGame([dict(menu(1, unit="M1"), round=3)])
        ad.slow_ids = {1}
        core = Core(ad)
        core.wait_for_turn(5)
        core.act(["move 1,2", "end"])
        ad.held = [dict(menu(9, unit="M1"), round=4)]
        ad.confirm()
        out = core.wait_for_turn(5)
        self.assertEqual(len(ad.answers), 1)
        self.assertIn("PAUSED PLAN DROPPED: a new round began", out)

    def test_steps_after_an_unconfirmed_end_are_dropped_without_blaming_the_opponent(self):
        ad = SlowGame([menu(1, unit="M1")])
        ad.slow_ids = {1}
        core = Core(ad)
        core.wait_for_turn(5)
        out = core.act(["end", "activate M2"])
        self.assertNotIn("opponent's now", out)
        self.assertIn("not confirmed step 1", out)
        self.assertIsNone(core.paused_plan, "steps after an 'end' are never resumed")


class TestAMovePushedOnTheWayStops(unittest.TestCase):
    """PR #35's board (seed 11, test_console.TestConsoleRound3): 'move to reach E7!' planned a 2.7" move to
    (-1.1,8.3); leaving its engagement drew a Cabra Mauler free hit whose Knockback pushed M1 1" to (1.5,8), where the
    engine ends the move (phases.lua, `was_force_moved`), and the plan went on to 'attack E7!', refused "out of range by
    2.5"". The planner's distance was right; the plan read the enemy's push as nothing (an alarm at the unit's own menu
    never stopped a plan)."""

    def game(self, pushed=True, who="M1"):
        ev = ["Blue (enemy) Cabra Mauler free-hits Armored Revenant -- hit, damage=3"]
        if pushed:
            ev.append(f'[moved] {who} (Armored Revenant) was pushed 1" (1.3,7.1) -> (1.5,8)')

        def on_answer(dec, code, value, ad):
            if dec and dec["id"] == 1:
                return {
                    "delivered": "move",
                    "events": ev,
                    "alarm": ["M1 took 3 damage"],
                    "moved_to": {"unit": "M1", "x": 1.5 if pushed else -1.1, "z": 8.0 if pushed else 8.3},
                    "next": ad.queue[0],
                }
            return None

        ad = Fake([menu(1, unit="M1"), menu(2, unit="M1", ap=1)], on_answer=on_answer)
        core = Core(ad)
        core.wait_for_turn(5)
        return ad, core

    def test_the_plan_stops_after_the_push(self):
        ad, core = self.game()
        out = core.act(["move -1.1,8.3", "attack E1!"])
        self.assertEqual(len(ad.answers), 1, "the attack was planned from the landing the push took away")
        self.assertIn("STOPPED before step 2: the enemy acted against you", out)
        self.assertIn("M1 was pushed during this move", out)
        self.assertIn("NOT CARRIED OUT (1): 'attack E1!'", out)

    def test_another_unit_pushed_is_not_the_movers_landing(self):
        ad, core = self.game(who="E2")
        core.act(["move -1.1,8.3", "attack E1!"])
        self.assertEqual(len(ad.answers), 2)

    def test_a_free_hit_with_no_push_keeps_the_landing_and_the_plan(self):
        ad, core = self.game(pushed=False)
        core.act(["move -1.1,8.3", "attack E1!"])
        self.assertEqual(len(ad.answers), 2)


class TestDashRouteKeepsTheForce(unittest.TestCase):
    """PR #35's board (seed 3): 'move to reach E2!' (its '!' overrides the plan's stops) took the free (Dash) leg, then
    its second leg, added as a plain 'move -2.3,3.2', stopped on an EXPOSURE stop the '!' had overridden."""

    def run_plan(self, step):
        from test_r16 import core_at

        opts = [
            {"code": "1", "label": "move", "kind": "move", "x": 1.0, "z": 2.0, "ap": 0},
            {"code": "2", "label": "end activation", "kind": "end"},
        ]
        rp = {"x": 3.2, "z": -5.9, "dash": {"x": 1.3, "z": -3.2}, "text": "reach: the free move (Dash) to (1.3,-3.2)"}
        c, ad = core_at(menu(1, opts=opts), more=[menu(2, opts=opts)], reach_point=rp)
        return c.act([step]), ad

    def test_the_second_leg_carries_the_bang(self):
        out, ad = self.run_plan("move to reach E5!")
        self.assertIn("'move 3.2,-5.9!'", out)
        self.assertEqual(ad.answers[1][2], {"action": "move", "destination": [3.2, 1.1, -5.9]})

    def test_without_it_the_second_leg_keeps_its_stops(self):
        out, _ad = self.run_plan("move to reach E5")
        self.assertIn("'move 3.2,-5.9'", out)


class TestAnswerPending(Base):
    def test_pending_until_the_ack_or_the_next_decision(self):
        self.pair()
        self.post("/decision", decision(i=1))
        self.ad.decision(0.05)
        self.assertFalse(self.ad.answer_pending())
        r = self.ad.answer(1, code="1", timeout_s=0.1)
        self.assertIn("delivered", r)
        self.assertTrue(self.ad.answer_pending(), "the mod has not picked it up: the answer is out")
        item = self.post("/poll", {"got": 0})[1]
        self.assertTrue(self.ad.answer_pending(), "handed to a poll, not confirmed")
        self.post("/delivered", {"id": 1, "gen": 1, "ok": True, "seq": item["seq"]})
        self.assertFalse(self.ad.answer_pending())

    def test_the_next_decision_confirms_it(self):
        self.pair()
        self.post("/decision", decision(i=1))
        self.ad.decision(0.05)
        self.ad.answer(1, code="1", timeout_s=0.1)
        self.post("/decision", decision(i=2))
        self.assertFalse(self.ad.answer_pending())


class TestSlowModIsNotAGoneMod(unittest.TestCase):
    def setUp(self):
        from test_sd import FakeClock, call, code_of

        self.clk = FakeClock()
        self.ad = HttpAdapter(clock=self.clk, poll_hold_s=20, query_timeout_s=0.05, log=lambda s: None)
        self.ad.new_code()
        st, r = call(self.ad, "/pair", {"code": code_of(self.ad)})
        self.tok = r["token"]
        call(self.ad, "/hello", {"game_id": "gA001", "seat": "player2"}, token=self.tok)
        self.call = call
        self.ad.notices()

    def quiet(self, s):
        self.clk.t += s
        self.ad.decision(0.01)
        return [x for x in self.ad.notices() if "not heard" in x]

    def test_a_normal_slow_window_says_nothing_about_pairing(self):
        self.assertEqual(self.quiet(86), [], "live_g3: 1:26 of a frozen but live TTS")
        self.assertEqual(self.quiet(60), [])

    def test_a_mod_gone_for_long_is_still_told(self):
        got = self.quiet(181)
        self.assertEqual(len(got), 1, got)
        self.assertIn("pair again", got[0])

    def test_an_answer_in_flight_waits_longer(self):
        self.call(self.ad, "/decision", dict(decision(i=1), game_id="gA001"), token=self.tok)
        self.ad.decision(0.01)
        self.ad.answer(1, code="1", timeout_s=0.05)
        self.ad.notices()
        self.assertEqual(self.quiet(200), [], "the answer is out: TTS is busy with it")
        got = self.quiet(170)
        self.assertEqual(len(got), 1, got)


if __name__ == "__main__":
    unittest.main()
