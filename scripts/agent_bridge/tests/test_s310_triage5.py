"""S310: the real faults of the step 5 triage (24 games, triage5.md), the connector's halves:

- class 10: the enemy standard list's "N cancels / preventions ..., M still to come" (the Lua fact counts two engine
  effect kinds only) names the other cards of that list that cancel a spell or prevent damage (from their printed text,
  threats.py's cancel class and a prevention phrase; never a card name);
- the "Resistance 2 applies" label of a unit whose card prints Resistance 1 and whose Helm of Wrath adds a Resistance 2
  only at or below half health (the engine applies the highest level whose condition holds);
- `plan game` / `plan setup` whose fields come as separate items of one act are joined into the plan step (only items
  that parse as fields of that plan; a game answer is never taken);
- `lessons ...` inside an act after the game is over is the lessons command, as the plain command;
- the PLAY hold line only when the enemy cannot reach the win total on what the race shows this round;
- a decline at a target-walk pick of a free cast (Rippling Potential) says it cancels the whole cast.

    python -m unittest scripts.agent_bridge.tests.test_s310_triage5
"""

from __future__ import annotations

import copy
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import core as C  # noqa: E402
import game_plan as G  # noqa: E402
from core import Core  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402
from test_game_plan import clean_env, plan_core  # noqa: E402
from test_plan_wiring import WIN, EnvCase  # noqa: E402

# g014p1 line 4: the Lua fact as it printed against Londriel
STD_LINE = "enemy standard list: 3 cancels / preventions (2x Neutralizing Ward, 1x Runefold Ward), 0 still to come"


# --------------------------------------------------------------------------------------------- class 10
class TestStandardListNamesWhatItLeavesOut(unittest.TestCase):
    def test_the_pure_rule_reads_effects_not_names(self):
        deck = {"Reversion": 2, "Resonant Guard": 1, "Neutralizing Ward": 2, "Runefold Ward": 1, "Knight": 3}
        out = C.std_list_with_left_out(STD_LINE, deck)
        self.assertTrue(out.startswith(STD_LINE), out)
        self.assertIn("2x Reversion (cancels a spell)", out)
        self.assertIn("1x Resonant Guard (prevents damage)", out)
        self.assertNotIn("Knight", out)
        # the cards the fact already counts are not named twice
        self.assertEqual(out.count("Neutralizing Ward"), 1, out)

    def test_nothing_left_out_keeps_the_line(self):
        self.assertEqual(C.std_list_with_left_out(STD_LINE, {"Neutralizing Ward": 2, "Runefold Ward": 1}), STD_LINE)
        self.assertEqual(C.std_list_with_left_out(STD_LINE, None), STD_LINE)

    def test_a_no_count_line_names_them_too(self):
        out = C.std_list_with_left_out("enemy standard list: no cancels / preventions", {"Reversion": 1})
        self.assertIn("1x Reversion (cancels a spell)", out)

    def test_the_view_line_against_londriel(self):
        c = Core(Fake([]))
        c.seat = "player1"
        v = copy.deepcopy(VIEW)
        v["opp"] = dict(v["opp"], standard_list=STD_LINE)
        v["units"] = [*v["units"], {"id": "E9", "card": "Londriel, Spellwarden", "mine": False, "seeker": True}]
        line = c._view_lines(v)["std_list"]
        self.assertIn("Reversion (cancels a spell)", line)
        self.assertIn("Resonant Guard (prevents damage)", line)
        self.assertIn("0 still to come", line)


# --------------------------------------------------------------------------------------------- Resistance label
class TestHelmOfWrathOverAPrintedResistance(unittest.TestCase):
    """g006p2 line 71/76: E1 Akhenzan Shieldmage (prints Resistance 1) with Helm of Wrath at 12/12 read "Resistance 2
    applies"; the engine applied the card's 1 (EffectRegistry.primary_source: the highest level whose condition
    passes)."""

    LINE = "Red Knight vs Akhenzan Shieldmage — d20=12 + acc=4 = 16 vs def=12 → hit, damage=5"

    def core(self, hp, att=("Helm of Wrath",)):
        c = Core(Fake([]))
        c.seat = "player2"
        c.units_now = {
            "M1": {"id": "M1", "card": "Knight", "skills": ""},
            "E1": {
                "id": "E1",
                "card": "Akhenzan Shieldmage",
                "skills": "Protection 1, Resistance 2, Berserk 2",
                "att": list(att),
                "hp": hp,
                "max_hp": 12,
            },
        }
        return c

    def test_above_half_the_printed_level_applies(self):
        out = self.core(12)._seat_lines([self.LINE])[0]
        self.assertNotIn("Resistance 2 applies", out)
        self.assertIn("Resistance 1 applies", out)
        self.assertIn("Resistance 2 (Helm of Wrath) off: above half health", out)

    def test_at_half_the_helm_level_applies(self):
        out = self.core(6)._seat_lines([self.LINE])[0]
        self.assertIn("Resistance 2 applies", out)

    def test_without_the_helm_the_merged_level(self):
        c = self.core(12, att=())
        c.units_now["E1"]["skills"] = "Protection 1, Resistance 1"
        self.assertIn("Resistance 1 applies", c._seat_lines([self.LINE])[0])


# --------------------------------------------------------------------------------------------- plan fields
class TestPlanFieldsAsSeparateItems(EnvCase):
    def test_split_joins_the_following_field_items(self):
        pre, rest = G.split_plan_steps(["plan game", "win: claims on husk_1 by R6", "rule: keep M1 back", "1"])
        self.assertEqual(pre, ["plan game\nwin: claims on husk_1 by R6\nrule: keep M1 back"])
        self.assertEqual(rest, ["1"])

    def test_a_setup_plan_takes_only_setup_fields(self):
        pre, rest = G.split_plan_steps(["plan setup", "terrain: Starcast Halls at the centre", "bid: 3", "win: x"])
        self.assertEqual(pre, ["plan setup\nterrain: Starcast Halls at the centre\nbid: 3"])
        self.assertEqual(rest, ["win: x"])

    def test_a_game_answer_is_never_joined(self):
        pre, rest = G.split_plan_steps(["plan game", "win: claims on husk_1 by R6", "move M1 to 2,3", "rule: x"])
        self.assertEqual(pre, ["plan game\nwin: claims on husk_1 by R6"])
        self.assertEqual(rest, ["move M1 to 2,3", "rule: x"])
        # a plan step that is not a whole plan joins nothing
        self.assertEqual(G.split_plan_steps(["plan keep", "win: x"]), (["plan keep"], ["win: x"]))

    def test_the_recorded_act_g022p1(self):
        c, ad = self.core([dict(menu(1), round=2), menu(2), menu(99)])
        out = c.act(["plan game", WIN, "rule: keep M1 out of E1's reach", "4"])
        self.assertIn("plan game: stored", out)
        self.assertNotIn("no field found", out)
        self.assertEqual([a[1] for a in ad.answers], ["4"], out)


# --------------------------------------------------------------------------------------------- lessons in act
class TestLessonsInsideActAfterGameOver(unittest.TestCase):
    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()
        clean_env()
        os.environ["AGENT_BRIDGE_LESSONS"] = "1"
        self.tmp = Path(tempfile.mkdtemp())

    def tearDown(self):
        self._env.stop()

    def test_g005p2_lessons_write_in_act_is_stored(self):
        c = plan_core()
        c.game_dir = self.tmp / "game"
        c.game_dir.mkdir(exist_ok=True)
        c.wait_for_turn(1.0)
        c.adapter.queue = [{"status": "over", "winner": "player2", "reason": "mastery", "round": 7, "mastery": {}}]
        c.wait_for_turn(1.0)
        out = c.act(["lessons write Their archers decided it."])
        self.assertNotIn("No decision is pending", out)
        self.assertIn("report stored", out)

    def test_at_a_decision_the_game_steps_still_run(self):
        c = plan_core()
        c.game_dir = self.tmp / "game"
        c.game_dir.mkdir(exist_ok=True)
        c.adapter.queue = [menu(1), menu(2)]
        c.wait_for_turn(1.0)
        out = c.act(["lessons write a note", "4"])
        self.assertIn("report stored", out)
        self.assertEqual([a[1] for a in c.adapter.answers], ["4"], out)


# --------------------------------------------------------------------------------------------- PLAY hold line
def hold_view(m=30, o=25, race_opp=None):
    v = copy.deepcopy(VIEW)
    v["me"] = dict(v["me"], mastery=m)
    v["opp"] = dict(v["opp"], mastery=o)
    v["clock"] = {"first_short": "opp", "opp": {"short_round": 9}, "me": {"short_round": 12}}
    if race_opp is not None:
        v["race"] = {"me": {"mastery": m, "need": 40 - m}, "opp": dict({"mastery": o, "need": 40 - o}, **race_opp)}
    return v


class TestHoldLineOnlyWhenTheEnemyCannotReachTheWinTotal(unittest.TestCase):
    def core(self):
        c = Core(Fake([]))
        c.seat = "player1"
        return c

    def test_control_nothing_in_reach_says_hold(self):
        v = hold_view(race_opp={"after_moves": {"mastery": 30}})
        self.assertTrue(Core._clock_holds(v))
        self.assertIn("holding your position", self.core()._play_text(v))

    def test_g008p1_claims_and_kills_in_reach_reach_40(self):
        # claims after moves to 35, and M2 (worth 7) in E3's attack reach this round
        v = hold_view(
            race_opp={
                "after_moves": {"mastery": 35},
                "defeats": [{"target": "M2", "worth": 7, "by": ["E3"]}],
            }
        )
        self.assertFalse(Core._clock_holds(v))
        out = self.core()._play_text(v)
        self.assertNotIn("holding your position", out)
        self.assertIn("R9 Refresh", out)
        self.assertIn("can reach 42", out)

    def test_a_carrier_in_reach_counts(self):
        v = hold_view(o=28, race_opp={"carriers": [{"target": "M1", "worth": 12, "by": ["E1"], "text": "M1 ..."}]})
        self.assertFalse(Core._clock_holds(v))

    def test_a_defeat_nobody_can_attack_does_not_count(self):
        v = hold_view(race_opp={"after_moves": {"mastery": 35}, "defeats": [{"target": "M2", "worth": 7, "by": []}]})
        self.assertTrue(Core._clock_holds(v))

    def test_behind_never_holds(self):
        self.assertFalse(Core._clock_holds(hold_view(m=20, o=25, race_opp={})))

    def test_the_handbook_says_the_same(self):
        hb = (HERE / "HANDBOOK.md").read_text(encoding="utf-8")
        self.assertIn("not behind on mastery", hb)
        self.assertIn("cannot reach 40", hb)


# --------------------------------------------------------------------------------------------- Rippling Potential
class TestFreeCastPickDeclineSaysItCancels(unittest.TestCase):
    """g009p1 lines 178-179: "3=decline" at "which revealed spell is cast free?" cancelled the whole cast (echo 24 ->
    24, Rippling Potential back on the menu) with no word."""

    def dec(self, ask, opts):
        d = prompt(119, "action_select_spell_slot_card_name", opts)
        d.update(unit="M4", ap=2, prompt=ask, about="Rippling Potential")
        return d

    def test_the_free_pick_says_what_decline_does(self):
        c = Core(Fake([]))
        c.seat = "player1"
        d = self.dec(
            "Rippling Potential -- which revealed spell is cast free?",
            [
                {"code": "1", "label": "Trial of Stone"},
                {"code": "2", "label": "Mind Harvest"},
                {"code": "3", "label": "decline"},
            ],
        )
        out = c._decision_text(d)
        self.assertIn("decline cancels the whole cast of Rippling Potential", out)
        self.assertIn("stays in your hand", out)

    def test_control_a_pick_that_says_its_own_cancel(self):
        c = Core(Fake([]))
        c.seat = "player1"
        d = self.dec(
            "Rippling Potential -- and a second, DIFFERENT channel? (Cancel = only the first)",
            [{"code": "1", "label": "Mind Harvest"}, {"code": "2", "label": "decline"}],
        )
        self.assertNotIn("cancels the whole cast", c._decision_text(d))


if __name__ == "__main__":
    unittest.main()
