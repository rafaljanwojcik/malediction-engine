"""S190 (backlog section 10, items 1-12: the trial game live11, scripts/cache/bridge_games/live11), the Python side:
what core.py and the HTTP adapter render of the facts the Blue agent read wrong or contradictory.

python -m unittest scripts.agent_bridge.tests.test_s190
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
from test_core import VIEW, Fake, menu, prompt  # noqa: E402
from test_r13 import view  # noqa: E402


class TestItem1PlayLineFromTheClock(unittest.TestCase):
    """#10: the PLAY line's standing and RACE's clock clause are one reading (the Lua side's me.standing, now in every
    phase); the PLAY line never says "you lose" beside "the enemy's deck comes up short first"."""

    def test_the_standing_the_lua_side_sends_decides_the_sentence(self):
        ck = {
            "me": {"deck": 24, "need": 2, "short_round": 15},
            "opp": {"deck": 2, "need": 2, "short_round": 14},
            "first_short": "opp",
        }
        rc = {"me": {"mastery": 0}, "opp": {"mastery": 0}}
        ad = Fake([menu(1)])
        ad.view_data = view(
            round=1,
            phase="deploy",
            me=dict(VIEW["me"], mastery=0, standing={"result": "you win", "deck_end": 14}),
            opp=dict(VIEW["opp"], mastery=0),
            clock=ck,
            race=rc,
        )
        c = Core(ad)
        c.wait_for_turn(1)
        play = c._play_text(ad.view_data)
        self.assertNotIn("You lose", play)
        # S292 (G22, owner's ruling 2026-12-24): the opponent short first, the seat level: hold and deny, never "press it"
        self.assertIn("denying the enemy's claims wins at the R14 Refresh", play)


class TestItem3NearestPointAsChecked(unittest.TestCase):
    """#28 / #29: the Lua side checked (7.45,2.73) with the engine's move check (the rounded (7.5,2.7) failed it); the
    'move X,Z' the stop offers is that point, not one rounded to a tenth."""

    def test_the_offered_point_keeps_its_hundredths(self):
        way = (
            'path blocked by Astarian Pathways -- no path within 6"; its speed is 6"; the point is 6.2" away in a '
            'straight line, 6.2" by path; nearest legal point toward it: (7.45,2.73) (0.2" short)'
        )
        ad = Fake([menu(1), menu(99)])
        ad.query_reply["check_move"] = {
            "valid": False,
            "reason": way,
            "nearest": {"x": 7.45, "z": 2.73},
        }
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["move 7.5,2.5"])
        self.assertEqual(ad.answers, [])
        # catches: "'move 7.5,2.7' goes to the nearest legal point", a point the engine then refused
        self.assertIn("'move 7.45,2.73' goes to the nearest legal point", out)
        self.assertNotIn("'move 7.5,2.7'", out)

    def test_a_tenth_stays_a_tenth(self):
        ad = Fake([menu(1), menu(99)])
        ad.query_reply["check_move"] = {
            "valid": False,
            "reason": "exceeds speed",
            "nearest": {"x": -5.3, "z": 0.2},
        }
        c = Core(ad)
        c.wait_for_turn(1)
        self.assertIn("'move -5.3,0.2' goes to the nearest legal point", c.act(["move 9,9"]))


class TestItem5OneNeedInTheRaceLine(unittest.TestCase):
    """#59: "enemy 17/40, needs 26 | ... (it needs 23)": at 42 to 17 the enemy must pass 42; both figures are the Lua
    side's race.opp.need."""

    def test_the_clock_clause_uses_the_race_need(self):
        ck = {
            "me": {"deck": 20, "need": 2, "short_round": 14},
            "opp": {"deck": 8, "need": 2, "short_round": 13},
            "first_short": "opp",
        }
        rc = {"me": {"mastery": 42, "need": 0}, "opp": {"mastery": 17, "need": 26}}
        ad = Fake([menu(1)])
        # AMENDED S319 (triage7 item 1): RACE's deck clause only within 2 rounds of the deck end: R11 (was R4) for the
        # enemy's R13 short Refresh
        ad.view_data = view(
            round=11,
            me=dict(VIEW["me"], mastery=42),
            opp=dict(VIEW["opp"], mastery=17),
            clock=ck,
            race=rc,
        )
        out = Core(ad).wait_for_turn(1)
        self.assertIn("enemy 17/40, needs 26", out)
        # catches: "(it needs 23)" (40 - 17) beside "needs 26" in the same line
        self.assertIn("(it needs 26)", out)
        self.assertNotIn("(it needs 23)", out)


class TestItem6ChargeAtAnotherPrompt(unittest.TestCase):
    """#55: a 'charge E3' step at an open spell-target prompt: the reason is the prompt, not the menu's reach."""

    def test_the_prompt_is_the_reason(self):
        tgt = prompt(
            2,
            "action_select_spell_target",
            [
                {
                    "code": "1",
                    "label": "target M2 (Thundersteps)",
                    "kind": "target",
                    "target": "M2",
                },
                {"code": "2", "label": "cancel", "kind": "cancel"},
            ],
        )
        tgt["unit"] = "M2"
        ad = Fake(
            [
                menu(
                    1,
                    unit="M2",
                    opts=[
                        {
                            "code": "3",
                            "label": "cast Fireball",
                            "kind": "spell",
                            "card": "Fireball",
                        }
                    ],
                ),
                tgt,
            ]
        )
        ad.query_reply["reach"] = {
            "reach": [
                {
                    "id": "E3",
                    "why": 'out of range by 4.0" for an attack from here; a charge reaches it',
                    "charge": True,
                }
            ]
        }
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["cast Fireball", "charge E3"])
        self.assertIn("a new prompt needs a choice (action_select_spell_target)", out)
        # catches: "no charge on E3 at this menu (out of range by 4.0" for an attack from here; a charge reaches it)"
        self.assertNotIn("out of range", out)
        # (fix round, review M2: no claim of where the charge is chosen; the prompt and its answer)
        self.assertIn("an action_select_spell_target prompt is open and offers no charge: answer it first", out)
        self.assertNotIn("action menu", out)

    def test_at_the_menu_a_charge_the_reach_check_allows_says_so(self):
        ad = Fake([menu(1, opts=[{"code": "4", "label": "end activation", "kind": "end"}])])
        ad.query_reply["reach"] = {
            "reach": [
                {
                    "id": "E3",
                    "why": 'out of range by 4.0" for an attack from here; a charge reaches it',
                    "charge": True,
                }
            ]
        }
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["charge E3"])
        self.assertIn("no charge on E3 at this menu", out)
        # an attack's range is no reason for a charge
        self.assertNotIn("out of range by 4.0", out)


class TestFixM2PromptsThatChooseTheAttack(unittest.TestCase):
    """Fix round (review M2): at the prompts where an attack or a charge IS chosen (a grant's, a charge pick) and at any
    other prompt: no "a charge is chosen at the unit's action menu" (no menu follows a grant outside the activation),
    no "a attack"."""

    def _run(self, ty, step, opts):
        p = prompt(1, ty, opts)
        p["unit"] = "M1"
        ad = Fake([p])
        ad.query_reply["reach"] = {"reach": [{"id": "E3", "why": 'out of range by 4.0"', "charge": False}]}
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act([step])
        self.assertEqual(ad.answers, [])
        self.assertNotIn("action menu", out)
        self.assertNotIn("a attack", out)
        return out

    MOVE = [{"code": "1", "label": "move 1,2", "kind": "move", "x": 1.0, "z": 2.0}]

    def test_a_granted_ap_action_with_no_charge_row(self):
        out = self._run("action_granted_ap_choose", "charge E3", self.MOVE)
        self.assertIn(
            "this prompt (action_granted_ap_choose) offers no charge on E3: none of its options is a charge", out
        )

    def test_a_granted_ap_action_with_no_attack_row(self):
        out = self._run("action_granted_ap_choose", "attack E3", self.MOVE)
        self.assertIn("offers no attack on E3: none of its options is an attack", out)

    def test_every_prompt_that_chooses_the_kind(self):
        for ty, step in (
            ("action_granted_choose", "attack E3"),
            ("action_granted_attack_target", "attack E3"),
            ("action_charge_pick_target", "charge E3"),
            ("action_granted_charge_pick", "charge E3"),
        ):
            with self.subTest(ty=ty):
                out = self._run(ty, step, [{"code": "1", "label": "cancel", "kind": "cancel"}])
                self.assertIn(f"this prompt ({ty}) offers no", out)

    def test_another_prompt_says_an_attack(self):
        out = self._run(
            "action_select_spell_target", "attack E3", [{"code": "1", "label": "target M2", "kind": "target"}]
        )
        self.assertIn("an action_select_spell_target prompt is open and offers no attack: answer it first", out)

    def test_at_the_menu_a_charge_never_takes_the_attacks_reason(self):
        # (review m6) a reach row with no charge fields: an attack's reason ("engaged") is no reason for a charge
        ad = Fake([menu(1, opts=[{"code": "4", "label": "end activation", "kind": "end"}])])
        ad.query_reply["reach"] = {"reach": [{"id": "E3", "why": "engaged"}]}
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["charge E3"])
        self.assertIn("no charge on E3 at this menu", out)
        self.assertNotIn("engaged", out)


class TestFixItem8FallbackFiguresSaidStale(unittest.TestCase):
    """Fix round (review m8): the fallback view (the mirror holds no decision) is the last decision's: the reply says
    its figures are as of that decision."""

    def test_the_fallback_view_is_marked_and_the_reply_says_so(self):
        ad = HttpAdapter(seat="player2", log=lambda s: None)
        ad.cur = {"id": 7, "type": "action_choose_action", "view": dict(VIEW)}
        ad.cur_open = False
        ad._ask = lambda req: {"error": ad.UNAVAILABLE, "unavailable": True}
        got = ad.view()
        self.assertTrue(got.get("as_of_last_decision"))
        # the decision still open: its own view, unmarked
        ad.cur_open = True
        self.assertFalse(ad.view().get("as_of_last_decision"))

    def test_the_reply_names_it(self):
        ad = Fake([menu(1)])
        ad.view_data = dict(VIEW, as_of_last_decision=True)
        out = Core(ad).wait_for_turn(1)
        self.assertIn("AS OF YOUR LAST DECISION", out)
        ad2 = Fake([menu(1)])
        self.assertNotIn("AS OF YOUR LAST DECISION", Core(ad2).wait_for_turn(1))


class TestFixItem11OwnUnitOnTheLine(unittest.TestCase):
    """Item 11: a typed move followed by 'attack E2': the move's check names E2 (the Lua side's stop for an own unit
    on the line from the landing), and that stop stops the plan before the move is sent."""

    def test_the_stop_stops_the_plan(self):
        ad = Fake([menu(1), menu(2)])
        stop = "M1 at (2,0): no line of sight from there to E2 for the attack planned after the move: your own M3 (X)"
        ad.query_reply["check_move"] = {"valid": True, "stops": [stop + " on the line"]}
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["move 2,0", "attack E2"])
        self.assertEqual(ad.answers, [])
        self.assertIn(stop, out)
        self.assertTrue(any(op == "check_move" and kw.get("name") == "E2" for op, kw in ad.queries), ad.queries)


class TestItem12OwnLossLine(unittest.TestCase):
    """Item 12: the Lua side's race.me.own_loss, a !!! line of its own, beside CARRIERS (kept)."""

    def test_the_line(self):
        t = "!!! YOUR 42 IS NOT SAFE: M5 carries a relic; its defeat costs you 10 (42 -> 32, below 40)"
        car = {"target": "M5", "text": "M5 carrier: defeat = the enemy +4, you -10 (42 -> 32, below 40); x"}
        rc = {"me": {"mastery": 42, "own_loss": {"text": t}}, "opp": {"mastery": 17, "carriers": [car]}}
        c = Core(Fake([menu(1)]))
        L = c._view_lines(view(me=dict(VIEW["me"], mastery=42), opp=dict(VIEW["opp"], mastery=17), race=rc))
        self.assertEqual(L["own_loss"], t)
        self.assertIn("42 -> 32, below 40", L["carriers"])
        rc["me"].pop("own_loss")
        L2 = c._view_lines(view(me=dict(VIEW["me"], mastery=42), opp=dict(VIEW["opp"], mastery=17), race=rc))
        self.assertNotIn("own_loss", L2)


class TestItem8NoStaleActiveUnit(unittest.TestCase):
    """'state brief' while waiting (the mirror's view of a decision already answered, the adapter's fallback): who
    was active at that decision is no fact now."""

    def test_the_fallback_view_of_an_answered_decision_names_no_active_unit(self):
        ad = HttpAdapter(seat="player2", log=lambda s: None)
        v = {
            "round": 2,
            "units": [
                {"id": "M2", "mine": True, "active": True, "hp": 20},
                {"id": "E1", "mine": False},
            ],
            "active": {"id": "M2", "ap": 0, "spd": 8, "reach": []},
        }
        ad.cur = {"id": 7, "type": "action_choose_action", "view": v}
        ad.cur_open = False
        ad._ask = lambda req: {"error": ad.UNAVAILABLE, "unavailable": True}
        got = ad.view()
        # catches: "ACTIVE M2 ap 0" and the row's ACTIVE flag during the opponent's turn (live11)
        self.assertNotIn("active", got)
        self.assertFalse(any(u.get("active") for u in got["units"]))
        self.assertEqual(got["units"][0]["hp"], 20, "the rest of the view stays")
        # the decision still open: its own view, as it was
        ad.cur_open = True
        self.assertEqual(ad.view()["active"]["id"], "M2")


class TestItem9NoMovesForAUnitWithNoSpeed(unittest.TestCase):
    """A Totem as BEST SHOTS' closest unit (only when no unit that moves can act): no "2 moves this round"."""

    def test_speed_zero(self):
        line = Core._best_shots_line({"none": {"unit": "M7", "target": "E5", "dist": 5.4, "spd": 0, "moves": 0}})
        self.assertIn('M7 is 5.4" (rim to rim) from E5 (speed 0: it cannot move)', line)
        self.assertNotIn("moves this round", line)

    def test_a_unit_that_moves(self):
        line = Core._best_shots_line({"none": {"unit": "M1", "target": "E5", "dist": 9, "spd": 6, "moves": 2}})
        self.assertIn("(speed 6, 2 moves this round)", line)
        # (fix round, review m4) the Lua side picks among the units that can still move: a nearer Totem is not it
        self.assertIn("the closest of your units that can still move: M1 is", line)

    def test_a_totem_only_when_no_unit_that_moves_can_act(self):
        line = Core._best_shots_line({"none": {"unit": "M7", "target": "E5", "dist": 5.4, "spd": 0, "moves": 0}})
        self.assertIn("no unit of yours that can move can still act; the closest that can act: M7 is", line)


if __name__ == "__main__":
    unittest.main()
