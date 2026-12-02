"""Round 8, core side: a plan that the opponent's reaction window cut goes on when the opponent declines it.

- TestWindowFake: a scripted two-seat flow (the Fake adapter of test_core.py, `two_seat=True`).
- TestWindowConsole: one console game, both seats piloted by threads; player2 declines every swift by a standing
  order, player1 plays two-step plans ("activate M?", "end"); at least one plan goes through player2's window.
  Skipped unless AGENT_BRIDGE_CONSOLE=1 (a console game: about a minute and a lua process).

    python -m unittest scripts.agent_bridge.tests.test_r8_core
"""

from __future__ import annotations

import os
import re
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import Core, you_words  # noqa: E402
from test_core import Fake, menu, prompt  # noqa: E402

WAIT_OPP = {"status": "waiting", "who": "opponent"}
# round 12: a public window's decline (a retaliation offer: the engagement is on the board). A swift window's decline
# was this line until round 12; it is hidden information now (core.HAND_GATED, tests/test_r12.py), so it makes no
# line and no note, and the plan going on through it is test_r12's
DECLINED = "[OPP] retaliation_offer -> decline"
# round 12: a swift cast in the window is told by its public line; the opponent's own answer line is hidden
HIDDEN = "[OPP] swift_reaction -> (a hidden choice)"
CAST = "Blue plays Neutralizing Ward in response to Unstoppable Rush."


def select_unit(i):
    return prompt(
        i,
        "action_select_unit",
        [
            {"code": "1", "label": "activate M6 (Knight)", "kind": "activate"},
            {"code": "2", "label": "activate M2 (Priest)", "kind": "activate"},
        ],
    )


def hand_over_on(ids):
    """An answer to a decision in `ids` hands the decision to the opponent (its reaction window opens)."""

    def on_answer(dec, code, value, ad):
        if dec and dec.get("id") in ids:
            return {"delivered": f"answer {code or value}", "events": [], "next": dict(WAIT_OPP)}
        return None

    return on_answer


class TestWindowFake(unittest.TestCase):
    def core(self, ad):
        c = Core(ad, two_seat=True)
        c.seat = "player1"
        c.window_wait_s = 0.5
        return c

    def test_a_declined_window_after_the_activation_lets_the_plan_go_on(self):
        # the record's case (v03 p1 #53): "activate M6" opened the enemy's swift window, the enemy declined
        m = dict(menu(2, unit="M6"), events=[DECLINED])
        ad = Fake([select_unit(1), m, menu(3, unit="M6", ap=1)], hand_over_on({1}))
        core = self.core(ad)
        core.wait_for_turn(5)
        out = core.act(["activate M6", "move 1,2", "end"])
        self.assertEqual([a[0] for a in ad.answers], [1, 2, 3], out)
        self.assertIn("window passed", out)
        self.assertNotIn("NOT CARRIED OUT", out)
        self.assertIn("plan done", out)

    def test_a_declined_window_after_a_move_lets_the_plan_go_on(self):
        m2 = dict(menu(2, ap=1), events=[DECLINED])
        ad = Fake([menu(1), m2, menu(3, ap=0)], hand_over_on({1}))
        core = self.core(ad)
        core.wait_for_turn(5)
        out = core.act(["move 1,2", "attack E1", "end"])
        self.assertEqual([a[0] for a in ad.answers], [1, 2, 3], out)
        self.assertIn("plan done", out)

    def test_a_declined_window_after_a_target_prompt_lets_the_plan_go_on(self):
        tgt = prompt(2, "action_select_spell_target", [{"code": "1", "label": "target E1", "target": "E1"}])
        m3 = dict(menu(3, ap=1), events=[DECLINED])
        ad = Fake([menu(1), tgt, m3, menu(4, ap=0)], hand_over_on({2}))
        core = self.core(ad)
        core.wait_for_turn(5)
        out = core.act(["cast Fireball on E1", "attack E1", "end"])
        self.assertEqual([a[0] for a in ad.answers], [1, 2, 3, 4], out)
        self.assertIn("plan done", out)

    def test_a_cast_in_the_window_stops_the_plan_and_shows_it(self):
        m = dict(menu(2, unit="M6"), events=[HIDDEN, "Blue plays Neutralizing Ward in response."])
        ad = Fake([select_unit(1), m], hand_over_on({1}))
        core = self.core(ad)
        core.wait_for_turn(5)
        out = core.act(["activate M6", "move 1,2", "end"])
        self.assertEqual([a[0] for a in ad.answers], [1], out)
        self.assertIn("the enemy reacted", out)
        self.assertIn("Neutralizing Ward", out)
        self.assertIn("NOT CARRIED OUT (2): 'move 1,2' | 'end'", out)
        self.assertIn("DECISION #2", out)  # the new menu is shown at once: no extra wait_for_turn

    def test_an_answer_that_is_not_a_decline_stops_the_plan(self):
        # a retaliation, an absorb: the enemy did something (any opponent line other than a decline or a pass)
        m = dict(menu(2, ap=1), events=["[OPP] retaliation_offer -> retaliate"])
        ad = Fake([menu(1), m, menu(3, ap=0)], hand_over_on({1}))
        core = self.core(ad)
        core.wait_for_turn(5)
        out = core.act(["move 1,2", "attack E1", "end"])
        self.assertEqual([a[0] for a in ad.answers], [1], out)
        self.assertIn("the enemy reacted", out)

    def test_a_decline_with_an_alarm_stops_the_plan(self):
        m = dict(menu(2, ap=1), events=[DECLINED])
        ad = Fake([menu(1), m, menu(3, ap=0)], hand_over_on({1}))
        core = self.core(ad)
        core.wait_for_turn(5)
        core.alarms = ["M1 took 3 damage"]
        real = core._pull

        def pull(t):
            d = real(t)
            core.alarms += ["M1 took 3 damage"]
            return d

        core._pull = pull
        out = core.act(["move 1,2", "attack E1", "end"])
        self.assertEqual([a[0] for a in ad.answers], [1], out)

    def test_a_window_after_the_attacks_own_die_roll_is_waited_through(self):
        # v03 p1 #354 shape: 'attack E14' -> the die (routine, auto) -> the opponent's damage window
        die = prompt(2, "die_roll", [{"code": "1", "label": "roll d20"}])
        ad = Fake([menu(1), die, dict(menu(3, ap=1), events=[DECLINED]), menu(4, ap=0)], hand_over_on({2}))
        core = self.core(ad)
        core.wait_for_turn(5)
        out = core.act(["attack E1", "attack E1", "end"])
        self.assertEqual([a[0] for a in ad.answers], [1, 2, 3, 4], out)
        self.assertIn("window passed", out)
        self.assertIn("plan done", out)

    def test_a_cast_after_the_die_roll_stops_the_plan(self):
        die = prompt(2, "die_roll", [{"code": "1", "label": "roll d20"}])
        m3 = dict(menu(3, ap=1), events=[HIDDEN, CAST])
        ad = Fake([menu(1), die, m3, menu(4, ap=0)], hand_over_on({2}))
        core = self.core(ad)
        core.wait_for_turn(5)
        out = core.act(["attack E1", "attack E1", "end"])
        self.assertEqual([a[0] for a in ad.answers], [1, 2], out)
        self.assertIn("NOT CARRIED OUT (2): 'attack E1' | 'end'", out)

    def test_an_opponent_cast_inside_the_short_pull_stops_the_plan(self):
        # the opponent answered within the routine pull: its cast is read, not skipped
        die = prompt(2, "die_roll", [{"code": "1", "label": "roll d20"}])
        m3 = dict(menu(3, ap=1), events=[HIDDEN, CAST])
        ad = Fake([menu(1), die, m3, menu(4, ap=0)])
        core = self.core(ad)
        core.wait_for_turn(5)
        out = core.act(["attack E1", "attack E1", "end"])
        self.assertEqual([a[0] for a in ad.answers], [1, 2], out)
        self.assertIn("the enemy reacted", out)

    def test_an_opponent_line_seen_in_the_short_pull_is_named_when_the_plan_stops(self):
        die = prompt(2, "die_roll", [{"code": "1", "label": "roll d20"}])
        cast = CAST

        def on_answer(dec, code, value, ad):
            if dec and dec["id"] == 2:
                return {"delivered": "d20", "events": [HIDDEN, cast], "next": dict(WAIT_OPP)}
            return None

        class Slow(Fake):
            # the opponent still deciding at the short pull's first look, its answer at the next
            def decision(self, timeout_s=50.0):
                if self.queue and self.queue[0].get("status") == "waiting":
                    return self.queue.pop(0)
                return super().decision(timeout_s)

        ad = Slow([menu(1), die, dict(WAIT_OPP), menu(3, ap=1)], on_answer)
        core = self.core(ad)
        core.wait_for_turn(5)
        out = core.act(["attack E1", "attack E1", "end"])
        # round 13 (review10a T12(1)): a seat reads the engine's colours as "Blue (enemy)" / "Red (you)"
        self.assertIn(f"the enemy reacted: {you_words(cast, 'player1')}", out)

    def test_a_die_roll_with_no_opponent_answer_goes_on(self):
        die = prompt(2, "die_roll", [{"code": "1", "label": "roll d20"}])
        ad = Fake([menu(1), die, menu(3, ap=1), menu(4, ap=0)])
        core = self.core(ad)
        core.wait_for_turn(5)
        out = core.act(["attack E1", "attack E1", "end"])
        self.assertEqual([a[0] for a in ad.answers], [1, 2, 3, 4], out)

    def test_an_answer_with_no_opponent_line_lets_the_plan_go_on(self):
        # round 12 (reversed): the opponent answered and nothing this seat may read says what. Every answer in a
        # two-seat game has a line except one to a hand-gated window (core.HAND_GATED), whose pass must read like no
        # window at all, and whose cast has its own public line; so a plan stopped here would tell the hidden window
        ad = Fake([menu(1), menu(2, ap=1), menu(3, ap=0)], hand_over_on({1}))
        core = self.core(ad)
        core.wait_for_turn(5)
        out = core.act(["move 1,2", "attack E1", "end"])
        self.assertEqual([a[0] for a in ad.answers], [1, 2, 3], out)
        self.assertNotIn("reacted", out)

    def test_a_cast_in_the_window_after_a_target_prompt_counts_the_cast_as_carried_out(self):
        tgt = prompt(2, "action_select_spell_target", [{"code": "1", "label": "target E1", "target": "E1"}])
        m3 = dict(menu(3, ap=1), events=[HIDDEN, CAST])
        ad = Fake([menu(1), tgt, m3], hand_over_on({2}))
        core = self.core(ad)
        core.wait_for_turn(5)
        out = core.act(["cast Fireball on E1", "attack E1", "end"])
        self.assertIn("STOPPED before step 2: the enemy reacted", out)
        self.assertIn("NOT CARRIED OUT (2): 'attack E1' | 'end'", out)

    def test_a_hand_over_outside_an_activation_is_never_waited_on(self):
        # deploying alternates: after a placement the opponent deploys, which is not a reaction window
        opts = [{"code": "1", "label": "place Knight", "kind": "place", "x": 1.0, "z": 1.0}]
        nxt = dict(prompt(2, "deploy_place", opts), events=[DECLINED])
        ad = Fake([prompt(1, "deploy_place", opts), nxt], hand_over_on({1}))
        core = self.core(ad)
        core.wait_for_turn(5)
        out = core.act(["place 1,1", "place 1,1"])
        self.assertEqual([a[0] for a in ad.answers], [1], out)
        self.assertNotIn("window passed", out)

    def test_a_window_with_no_answer_in_time_stops_and_says_so(self):
        ad = Fake([menu(1)], hand_over_on({1}))
        core = self.core(ad)
        core.wait_for_turn(5)
        out = core.act(["move 1,2", "attack E1", "end"])
        # round 12: worded as any other wait (was "the enemy is still deciding its reaction")
        self.assertIn("the opponent is playing (no decision of yours within", out)
        self.assertIn("NOT CARRIED OUT (2): 'attack E1' | 'end'", out)

    def test_an_end_hands_the_turn_over_and_the_plan_never_waits_on_the_opponents_activation(self):
        ad = Fake([menu(1), dict(menu(2, unit="M2"), events=[DECLINED])], hand_over_on({1}))
        core = self.core(ad)
        core.wait_for_turn(5)
        t0 = time.monotonic()
        out = core.act(["end", "activate M2", "end"])
        self.assertLess(time.monotonic() - t0, 0.4)
        self.assertEqual([a[0] for a in ad.answers], [1], out)
        self.assertIn("NOT CARRIED OUT (2)", out)

    def test_the_last_step_of_a_plan_waits_for_its_reaction_window(self):
        # round 9 (review6 c18, reversing round 8): the reaction a plan's LAST step opens is waited for, so what it did
        # (a unit dying to Overwatch) is in this reply, not the next wait; nothing more is sent
        ad = Fake([menu(1), dict(menu(2, ap=1), events=[DECLINED])], hand_over_on({1}))
        core = self.core(ad)
        core.wait_for_turn(5)
        out = core.act(["move 1,2"])
        self.assertEqual([a[0] for a in ad.answers], [1], out)
        self.assertIn("DECISION #2", out)
        self.assertIn("it declined", out)
        self.assertNotIn("STATUS: waiting", out)

    def test_one_seat_mode_is_unchanged(self):
        # against the bot the engine answers its own windows: a waiting reply is pulled as before
        m = dict(menu(2, unit="M6"), events=["[OPP] swift_reaction -> decline"])
        ad = Fake(
            [select_unit(1), m, menu(3, unit="M6", ap=1)],
            lambda dec, code, value, ad: (
                {"delivered": "x", "events": [], "next": {"status": "waiting"}} if dec and dec["id"] == 1 else None
            ),
        )
        core = Core(ad)
        core.act_wait_s = 0.5
        core.wait_for_turn(5)
        out = core.act(["activate M6", "move 1,2", "end"])
        self.assertEqual([a[0] for a in ad.answers], [1, 2, 3], out)


@unittest.skipUnless(os.environ.get("AGENT_BRIDGE_CONSOLE") == "1", "a console game: set AGENT_BRIDGE_CONSOLE=1")
class TestWindowConsole(unittest.TestCase):
    """Both seats piloted by threads in one console game (v03's seekers): player2 declines every swift by an order,
    player1 activates with two-step plans. The test ends once a plan went through a window, or at its budget."""

    def test_a_plan_goes_through_the_opponents_declined_window(self):
        from session import two_seat_sessions

        tmp = tempfile.mkdtemp(prefix="agent_bridge_r8_")
        game, ss = two_seat_sessions(p1_seeker="sigrith", p2_seeker="morrida", seed=3, workdir=tmp)
        res = {"passed": [], "cut": [], "stop": False}
        ss["player2"].call("orders", {"text": "decline swifts"})

        def first_code(core):
            return ((core.cur or {}).get("options") or [{"code": "1"}])[0]["code"]

        def pilot(seat):
            s = ss[seat]
            t0 = time.monotonic()
            while not res["stop"] and time.monotonic() - t0 < 600:
                r = s.call("wait_for_turn", {"timeout_s": 2})
                if "GAME OVER" in r:
                    break
                if r.strip().startswith("{") or "DECISION #" not in r:
                    continue
                d = s.core.cur or {}
                plan = [first_code(s.core)]
                if seat == "player1" and d.get("type") == "action_select_unit":
                    m = re.match(r"activate (M\d+)", str((d.get("options") or [{}])[0].get("label")))
                    if m:
                        # amended round 16 (review13c G5): a plain 'end' now stops while a husk is in claim reach
                        # this activation (any step before it); this test is about the window: 'end!'
                        plan = [f"activate {m.group(1)}", "end!"]
                out = s.call("act", {"plan": plan})
                if len(plan) > 1:
                    # AMENDED round 15 (item 0): since round 12 a hidden window (the opponent's swift, declined by its
                    # order) is never shown, its pass included (a "window passed" line would tell this seat the
                    # opponent held a swift): the plan must go through it SILENTLY, to its end
                    ok = "plan done" in out and "window" not in out.lower()
                    (res["passed"] if ok else res["cut"]).append(out[:600])
                    if res["passed"]:
                        res["stop"] = True
                n = 0
                while "REFUSED" in out and n < 5:
                    n += 1
                    out = s.call("act", {"plan": [str(n + 1)]})
                if "GAME OVER" in out:
                    break

        th = [threading.Thread(target=pilot, args=(s,), daemon=True) for s in ss]
        try:
            for t in th:
                t.start()
            for t in th:
                t.join(660)
            self.assertTrue(res["passed"], f"no plan went through a window; cut: {res['cut'][:3]}")
            self.assertNotIn("the turn passed to the opponent", res["passed"][0])
        finally:
            res["stop"] = True
            for s in ss.values():
                if s.core is not None:
                    s.call("stop")


if __name__ == "__main__":
    unittest.main()
