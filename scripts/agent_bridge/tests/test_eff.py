"""Efficiency pass (docs/dev/agent_bridge.md, "Efficiency pass"): fewer calls and smaller replies for the same
decisions. Every "only when changed" or "later" block here has a test that turns red when it is suppressed although
it changed, or when its diff base moves past what the seat last saw.

python -m unittest scripts.agent_bridge.tests.test_eff
"""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import core as core_mod  # noqa: E402
from core import FOLD_LINE, PROMPT_HELP, Core, head_delta  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402

OPP_WAIT = {"status": "waiting", "who": "opponent"}


def view(**kw):
    v = json.loads(json.dumps(VIEW))
    v.update(kw)
    return v


def unit_choice(i, units=("M1",), rnd=2):
    return dict(
        prompt(i, "action_select_unit", [{"code": str(k + 1), "label": f"activate {u}"} for k, u in enumerate(units)]),
        round=rnd,
    )


def swift_window(i):
    return dict(
        prompt(
            i,
            "swift_reaction",
            [{"code": "1", "label": "cast Shield", "kind": "swift"}, {"code": "2", "label": "decline"}],
        ),
        own_activation=False,
        unit="E1",
    )


class Script(Fake):
    """A two-seat game side: `script` is what the seat meets next, in order: a decision (pending until answered),
    "opp" (the answer before it hands the turn to the opponent: its `next` reads waiting, who: opponent; a blocking
    decision() call then gets the decision after it) or "wait" (one decision() call times out: waiting). An answer
    followed by a decision gets it as its `next`."""

    def __init__(self, script, views=None):
        super().__init__([])
        self.script = list(script)
        self.pending = None
        self.views_by_id = views or {}

    def decision(self, timeout_s=50.0):
        while self.pending is None and self.script:
            x = self.script.pop(0)
            if x == "wait":
                return dict(OPP_WAIT)
            if x == "opp":
                continue
            self.pending = x
        return self.pending or dict(OPP_WAIT)

    def answer(self, dec_id, code=None, value=None, timeout_s=50.0, auto=None):
        self.answers.append((dec_id, code, value))
        self.pending = None
        nxt = dict(OPP_WAIT)
        if self.script and self.script[0] == "opp":
            self.script.pop(0)
        elif self.script and self.script[0] != "wait":
            self.pending = self.script.pop(0)
            nxt = self.pending
        return {"delivered": code or value, "events": [], "next": nxt}

    def view(self, active=None, full=False):
        self.views.append((active, full))
        d = self.pending or {}
        return self.views_by_id.get(d.get("id"), self.view_data)


class TestActWaitsOn(unittest.TestCase):
    """Lever 3: a two-seat act that passes the turn waits on for the seat's next decision in the same call."""

    def test_the_turn_passing_act_shows_the_next_decision(self):
        ad = Script([menu(1), "opp", unit_choice(2)])
        c = Core(ad, two_seat=True)
        c.wait_for_turn(1)
        out = c.act(["end"])
        self.assertIn(FOLD_LINE, out)
        self.assertIn("DECISION #2 action_select_unit", out)
        self.assertIn("plan done; DECISION #2 below is yours now: act on it (no wait needed)", out)
        self.assertNotIn("STATUS: the turn passed", out)
        self.assertEqual((c.cur or {}).get("id"), 2)
        again = c.act(["activate M1"])
        self.assertNotIn("Nothing was sent", again)
        self.assertEqual(ad.answers[-1][0], 2)

    def test_no_decision_in_time_keeps_the_status_line(self):
        ad = Script([menu(1)])
        c = Core(ad, two_seat=True)
        c.wait_for_turn(1)
        out = c.act(["end"])
        self.assertNotIn(FOLD_LINE, out)
        self.assertIn("STATUS: the turn passed (the opponent decides now): NEXT call wait_for_turn", out)
        self.assertTrue(c.act(["activate M1"]).startswith("Nothing was sent: your last reply passed the turn"))

    def test_the_call_budget_is_kept(self):
        ad = Script([menu(1), "opp", unit_choice(2)])
        c = Core(ad, two_seat=True)
        c.wait_for_turn(1)
        old = core_mod.ACT_CALL_S
        core_mod.ACT_CALL_S = 0.5
        try:
            out = c.act(["end"])
        finally:
            core_mod.ACT_CALL_S = old
        self.assertNotIn(FOLD_LINE, out)
        self.assertIn("STATUS: the turn passed", out)

    def test_a_one_thread_driver_turns_it_off(self):
        ad = Script([menu(1), "opp", unit_choice(2)])
        c = Core(ad, two_seat=True)
        c.act_fold_s = 0
        c.wait_for_turn(1)
        out = c.act(["end"])
        self.assertNotIn(FOLD_LINE, out)
        self.assertIn("STATUS: the turn passed", out)

    def test_a_single_seat_act_does_not_fold(self):
        ad = Script([menu(1), "opp", unit_choice(2)])
        c = Core(ad)
        c.wait_for_turn(1)
        self.assertNotIn(FOLD_LINE, c.act(["end"]))

    def test_the_stop_words_say_no_wait_when_folded(self):
        ad = Script([menu(1), "opp", unit_choice(2)])
        c = Core(ad, two_seat=True)
        c.wait_for_turn(1)
        out = c.act(["end", "activate M2"])
        self.assertIn("NOT CARRIED OUT", out)
        self.assertNotIn("after wait_for_turn shows", out)
        self.assertIn("send them in your next act, at your next unit choice", out)


class TestEndAllWaitsOn(unittest.TestCase):
    """Lever 3: an 'end all' paused on the opponent's activations goes on inside one wait call (it paused twice)."""

    def test_two_pauses_in_one_wait(self):
        m11, m13 = dict(menu(11, unit="M2"), round=2), dict(menu(13, unit="M3"), round=2)
        # each end hands the turn over ("opp"); the run's own wait for the opponent times out ("wait"): a pause
        ad = Script([unit_choice(10, ("M2", "M3")), m11, "opp", "wait", unit_choice(12, ("M3",)), m13, "opp", "wait"])
        ad.view_data = view(
            units=[
                {"id": "M2", "card": "Knight", "mine": True, "hp": 10, "max_hp": 12, "x": 1, "z": 1},
                {"id": "M3", "card": "Knight", "mine": True, "hp": 10, "max_hp": 12, "x": 2, "z": 1},
                {"id": "E1", "card": "Raider", "mine": False, "hp": 6, "max_hp": 12, "x": 9, "z": 9},
            ]
        )
        c = Core(ad, two_seat=True)
        c.last = {"head": "x"}
        c.end_all_round, c.end_all_force = 2, True
        c.end_all_budget_s = 5.0
        out = c.wait_for_turn(3)
        self.assertEqual([a[0] for a in ad.answers], [10, 11, 12, 13], out)
        self.assertEqual(out.count("('end all' from your last act goes on)"), 1, out)
        self.assertIn("STATUS: waiting", out)
        self.assertIn("'end all' is waiting for the enemy's activations", out)


def xp_unit(uid, text, **kw):
    u = {"id": uid, "card": "Knight", "mine": True, "hp": 10, "max_hp": 12, "x": 1, "z": 1, "exposure": {"text": text}}
    u.update(kw)
    return u


def board(xp1, xp2="rest: low", theirs=(), clock=None, **kw):
    v = view(
        units=[
            xp_unit("M1", xp1),
            xp_unit("M2", xp2, x=3),
            {"id": "E1", "card": "Raider", "mine": False, "hp": 6, "max_hp": 12, "x": 4, "z": 4},
        ],
        husks=[{"id": "husk_1", "x": 0, "z": 0, "mine_rim": 2, "enemy_rim": 3, "theirs": list(theirs)}],
    )
    if clock:
        v["clock"] = clock
    v.update(kw)
    return v


class TestReactionPromptsDefer(unittest.TestCase):
    """Lever 1: at a reaction prompt in the enemy's activation the board blocks wait; the next other prompt shows what
    changed since the seat last SAW them."""

    def setUp(self):
        self.views = {1: board("rest: safe"), 2: board("rest: E1 melee x2", theirs=["E1"]), 3: None}
        self.views[3] = self.views[2]
        self.ad = Script([unit_choice(1), swift_window(2), unit_choice(3)], self.views)
        self.c = Core(self.ad)
        self.first = self.c.wait_for_turn(1)

    def test_deferred_then_shown(self):
        # S189 (item 4d): the fixture's seat is behind 3 to 5, so the EXPOSURE head says the score
        self.assertIn("EXPOSURE (your units; you are behind on mastery, 3 to 5): M1: rest: safe", self.first)
        at = self.c.act(["activate M1"])  # answers #1: the window comes next
        self.assertIn("DECISION #2 swift_reaction", at)
        self.assertNotIn("rest: E1 melee", at)
        self.assertNotIn("ENEMY CAN CLAIM", at)
        self.assertIn("DEFERRED (changed;", at)
        self.assertIn("EXPOSURE, HUSKS", at)
        nxt = self.c.act(["decline"])
        self.assertIn("DECISION #3 action_select_unit", nxt)
        self.assertIn("rest: E1 melee x2", nxt)  # the same view as the window's, but not yet seen
        self.assertIn("ENEMY CAN CLAIM with E1", nxt)
        self.assertNotIn("DEFERRED", nxt)

    def test_an_own_turn_prompt_never_defers(self):
        self.views[2] = self.views[3]
        ad = Script([unit_choice(1), dict(swift_window(2), own_activation=True), unit_choice(3)], self.views)
        c = Core(ad)
        c.wait_for_turn(1)
        at = c.act(["activate M1"])
        self.assertIn("rest: E1 melee x2", at)
        self.assertNotIn("DEFERRED", at)

    def test_state_brief_shows_them_at_the_window(self):
        self.c.act(["activate M1"])
        brief = self.c.state("brief")
        self.assertIn("rest: E1 melee x2", brief)
        self.assertIn("ENEMY CAN CLAIM with E1", brief)

    def test_an_alarm_line_is_never_deferred(self):
        ck = {
            "me": {"deck": 2, "short_round": 3, "need": 2},
            "opp": {"deck": 20, "short_round": 12},
            "first_short": "me",
            "margin_rounds": 9,
        }
        self.views[2] = board("rest: E1 melee", clock=ck)
        at = self.c.act(["activate M1"])
        self.assertIn("DECISION #2 swift_reaction", at)
        self.assertIn("!!! DECK", at)


class TestMenuExposure(unittest.TestCase):
    """Lever 1: at the active unit's own menu EXPOSURE shows that unit's changed line and names the others."""

    def test_others_named_then_shown(self):
        views = {1: board("a1", "a2"), 2: board("b1", "b2"), 3: board("b1", "b2")}
        ad = Script([unit_choice(1, ("M1", "M2")), menu(2), unit_choice(3, ("M2",))], views)
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["activate M1"])
        self.assertIn("M1: b1", out)
        self.assertNotIn("b2", out)
        self.assertIn("changed too: M2", out)
        nxt = c.act(["end"])
        self.assertIn("M2: b2", nxt)
        self.assertNotIn("M1: b1", nxt)  # shown at the menu already


class TestHeadAndStats(unittest.TestCase):
    def test_head_delta(self):
        a = "R2 action | you (player1) mastery 3/40 echo 4 deck 20 | enemy mastery 5/40 echo 2 hand 4 deck 18 | initiative you"
        b = a.replace("echo 4", "echo 6")
        self.assertEqual(
            head_delta(a, b), "R2 action | you (player1) mastery 3/40 echo 6 deck 20 (the other head facts: as before)"
        )
        self.assertEqual(head_delta(a, b.replace("R2 action", "R3 action")), b.replace("R2 action", "R3 action"))
        self.assertEqual(head_delta("", b), b)
        both = b.replace("hand 4", "hand 3").replace("initiative you", "initiative enemy")
        self.assertEqual(head_delta(a, both).count(" | "), 3)

    def test_head_part_shown_when_changed(self):
        ad = Script([menu(1), menu(2)], {1: view(), 2: view(me=dict(VIEW["me"], echo=9))})
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["move 1,2"])
        self.assertIn("R2 action | you (player1) mastery 3/40 echo 9 deck 20 (the other head facts: as before)", out)

    def test_traits_only_stats(self):
        def u(**kw):
            x = {"id": "M1", "card": "Knight", "mine": True, "hp": 10, "max_hp": 12, "x": 1, "z": 1, "spd": 5}
            x.update(kw)
            return view(units=[x])

        ad = Script(
            [menu(1), menu(2), menu(3)],
            {1: u(traits=["basic"]), 2: u(traits=["basic", "denier"]), 3: u(spd=7, traits=["basic", "denier"])},
        )
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["move 1,2"])
        self.assertIn("STATS M1 (stats as before) traits now: basic, denier", out)
        out2 = c.act(["move 1,2"])
        self.assertIn("STATS M1 Knight spd7", out2)


class TestHelpOnce(unittest.TestCase):
    def test_the_menu_help_once_a_game_and_in_a_full_state(self):
        ad = Script([menu(1), menu(2)])
        c = Core(ad)
        help_ = PROMPT_HELP["action_choose_action"]
        self.assertIn(help_, c.wait_for_turn(1))
        out = c.act(["move 1,2"])
        self.assertIn("DECISION #2", out)
        self.assertNotIn(help_, out)
        self.assertIn(help_, c.state("full"))

    def test_the_engine_prompt_words_stay(self):
        p = dict(prompt(1, "andravons_protection", [{"code": "1", "label": "decline"}]), prompt="discard a card now")
        p2 = dict(p, id=2)
        ad = Script([p, p2])
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["decline"])
        self.assertIn("ASKED: discard a card now", out)


class TestNotFinishedNamesTheDecision(unittest.TestCase):
    def test_a_refused_plan_names_the_decision_shown(self):
        ad = Script([menu(1)])
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["attack E9"])
        self.assertIn("PLAN NOT FINISHED: the reason is at the top of this reply; DECISION #1 above is yours now", out)


class TestHandbook(unittest.TestCase):
    def test_smaller_and_says_the_new_reply_shape(self):
        hb = (HERE / "HANDBOOK.md").read_text(encoding="utf-8")
        self.assertLessEqual(len(hb.encode("utf-8")), 28000)
        for s in ("WAITED", "DEFERRED", "`state brief` shows", "is shown the first time"):
            self.assertIn(s, hb)


if __name__ == "__main__":
    unittest.main()
