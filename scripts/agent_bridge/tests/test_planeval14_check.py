"""planeval14: the connector faults of the six agent-vs-agent check games (reports under the me-decks cache,
planeval14/reports/NNN_playerK.md), the halves in core.py.

    python -m unittest scripts.agent_bridge.tests.test_planeval14_check
"""

from __future__ import annotations

import copy
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import Core  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402


def toward_reply(legs, **kw):
    r = {"legs": legs, "x": legs[-1]["x"], "z": legs[-1]["z"], "moves_left": 0}
    r.update(kw)
    return r


class PerPointFake(Fake):
    """check_move answers by the typed point (x rounded to a tenth): `moves[x]`, else {"valid": True}."""

    def __init__(self, queue, moves):
        super().__init__(queue)
        self.moves = moves

    def query(self, op, **kw):
        if op == "check_move":
            self.queries.append((op, kw))
            return dict(self.moves.get(round(float(kw["target"][0]), 1), {"valid": True}))
        return super().query(op, **kw)


class TestItem1BangCoversEveryMoveOfTheWalk(unittest.TestCase):
    """Game 000 p2 (R1, M3): 'move toward husk_1 all' stopped on the walk's shortfall; the '!' resend sent move 1, then
    move 2 stopped on leaving husk_2's 1" (a fact the toward reply's leg check did not carry: the unit came into
    husk_2's 1" by move 1). The stop's own words: "end the step with '!' to send every move as written"."""

    def test_bang_after_a_shown_shortfall_sends_every_leg_even_with_a_new_fact(self):
        warn = 'M3 leaves husk_2\'s 1" (0.6" -> 5.1"): it no longer denies or claims it from there'
        ad = PerPointFake(
            [menu(1, unit="M3"), menu(2, unit="M3", ap=1), menu(3, unit="M3", ap=0)],
            {2.0: {"valid": True, "warning": warn}},
        )
        ad.query_reply["toward"] = toward_reply(
            [
                {"x": 1.0, "z": 1.0, "moved": 5, "left": 9.6},
                {"x": 2.0, "z": 3.0, "moved": 5, "left": 4.6, "check": {"valid": True}},
            ],
            final_claim_rim=5.24,
            stopped='speed 5.0"',
        )
        core = Core(ad)
        core.wait_for_turn(5)
        out = core.act(["move toward husk_1 all"])
        self.assertEqual(ad.answers, [], out)
        self.assertIn("short of husk_1's claim range", out)
        self.assertIn("send every move as written", out)
        out = core.act(["move toward husk_1 all!"])
        self.assertEqual(len(ad.answers), 2, out)
        self.assertNotIn("leaves husk_2", out.split("NOT CARRIED OUT")[0] if "NOT CARRIED OUT" in out else "")


class TestItem2ExposureStopJudgedAgainstTheWalkStart(unittest.TestCase):
    """Game 013 p2 (R3, M5): 'move toward E2 all' walked a non-carrier into 92% EXPOSURE with no stop. The Lua leg check
    compares the last landing with the earlier leg's end (the unit is put there for the check), and the connector drops
    the earlier leg's exposure (the unit moves on): a walk whose two landings are both deadly stopped on neither."""

    EXPO = {
        "attackers": ["E2", "E3", "E4"],
        "kill_now": 92,
        "kill_next": 92,
        "text": (
            "EXPOSURE M1 at (2,3): each of this round and their next activations: E2 melee x2 (after a move) = 4 "
            "attacks, mean 14.8 dmg on hp 12, together kill 92% (kill %: if every listed enemy spends these attacks "
            "on it); its defeat: the enemy +3"
        ),
    }

    def run_walk(self, start_exposure=None, check_extra=None, plan="move toward E1 all"):
        ad = Fake([menu(1), menu(2, ap=1), menu(3, ap=0)])
        if start_exposure is not None:
            v = copy.deepcopy(VIEW)
            v["units"][0]["exposure"] = {"text": start_exposure}
            ad.view_data = v
        chk = {"valid": True, "exposure": dict(self.EXPO)}
        chk.update(check_extra or {})
        ad.query_reply["toward"] = toward_reply(
            [
                {"x": 1.0, "z": 1.0, "moved": 6, "left": 8},
                {"x": 2.0, "z": 3.0, "moved": 6, "left": 2.1, "check": chk},
            ]
        )
        core = Core(ad)
        core.wait_for_turn(5)
        return ad, core.act([plan])

    def test_a_deadly_last_landing_from_a_safe_start_stops_the_walk(self):
        ad, out = self.run_walk()
        self.assertEqual(ad.answers, [], out)
        self.assertIn("together kill 92%", out)
        self.assertIn("where it stands now: kill 0%", out)
        self.assertIn("nothing was sent", out)

    def test_bang_sends_it(self):
        ad, _ = self.run_walk(plan="move toward E1 all!")
        self.assertEqual(len(ad.answers), 2)

    def test_no_new_stop_when_the_start_is_as_deadly(self):
        start = (
            "M1: each of this round and their next activations: E2 melee x2 = 2 attacks, mean 14.0 dmg on hp 12, "
            "together kill 95% (kill %: ...); its defeat: the enemy +3"
        )
        ad, out = self.run_walk(start_exposure=start)
        self.assertEqual(len(ad.answers), 2, out)

    def test_the_lua_stop_when_present_is_not_doubled(self):
        st = [
            {"kind": "exposure", "text": self.EXPO["text"] + " (after the earlier move, at (1,1): kill 0% next round)"}
        ]
        ad, out = self.run_walk(check_extra={"stops": st})
        self.assertEqual(ad.answers, [], out)
        self.assertEqual(out.count("together kill 92%"), 1, out)


class TestItem3LastApWarning(unittest.TestCase):
    """Game 016 p1 (R2): a 'move toward ... all' spends the AP the unit had for an attack, with no word. A stop that
    '!' overrides (like the other move stops), never a refusal."""

    def run_plan(self, reach_rows, plan="move toward E2 all", ap=2, legs=2):
        q = [menu(1, ap=ap)] + [menu(2 + i, ap=max(0, ap - 1 - i)) for i in range(legs)]
        ad = Fake(q)
        ls = [{"x": 1.0 + i, "z": 1.0, "moved": 6, "left": 6 - i, "check": {"valid": True}} for i in range(legs)]
        ls[0].pop("check")
        ad.query_reply["toward"] = toward_reply(ls) if legs > 1 else {"x": 1.0, "z": 1.0, "moved": 6, "left": 3}
        ad.query_reply["reach"] = {"reach": reach_rows}
        core = Core(ad)
        core.wait_for_turn(5)
        return ad, core.act([plan])

    def test_a_walk_spending_the_last_ap_while_an_attack_is_possible_stops(self):
        ad, out = self.run_plan([{"id": "E1", "rim": 0.5, "now": "melee"}])
        self.assertEqual(ad.answers, [], out)
        self.assertIn("last AP", out)
        self.assertIn("E1", out)
        self.assertIn("'!'", out)

    def test_a_move_then_attack_counts_with_2_ap(self):
        ad, out = self.run_plan([{"id": "E1", "rim": 5, "after_move": {"x": 1, "z": 1, "attack_type": "melee"}}])
        self.assertEqual(ad.answers, [], out)
        self.assertIn("move to reach E1", out)

    def test_a_charge_counts_with_2_ap(self):
        ad, out = self.run_plan([{"id": "E1", "rim": 5, "charge": True}])
        self.assertEqual(ad.answers, [], out)
        self.assertIn("charge E1", out)

    def test_bang_sends_it(self):
        ad, _ = self.run_plan([{"id": "E1", "rim": 0.5, "now": "melee"}], plan="move toward E2 all!")
        self.assertEqual(len(ad.answers), 2)

    def test_no_attack_possible_no_stop(self):
        ad, out = self.run_plan([{"id": "E1", "rim": 13, "why": "out of range"}])
        self.assertEqual(len(ad.answers), 2, out)

    def test_after_a_move_one_ap_and_an_attack_now(self):
        ad, out = self.run_plan([{"id": "E1", "rim": 0.5, "now": "melee"}], ap=1, legs=1)
        self.assertEqual(ad.answers, [], out)
        self.assertIn("last AP", out)

    def test_a_walk_that_leaves_ap_does_not_stop(self):
        # review of S404 (no cover on the AP term): one move at 2 AP leaves 1 for the attack: sent, no word
        ad, out = self.run_plan([{"id": "E1", "rim": 0.5, "now": "melee"}], ap=2, legs=1)
        self.assertEqual(len(ad.answers), 1, out)
        self.assertNotIn("last AP", out)
        ad, out = self.run_plan([{"id": "E1", "rim": 0.5, "now": "melee"}], ap=3, legs=2)
        self.assertEqual(len(ad.answers), 2, out)
        self.assertNotIn("last AP", out)


class TestItem5DemandSpellOddsNote(unittest.TestCase):
    """Game 021 p2: 'odds M6 E8 with Demand Spell' read hit 6 / graze 4 for Helena (POW 5/3, Demand Spell 2: "If they
    don't [discard a spell], this attack deals 2 extra damage"). The Lua figure counts half the level against a hand
    that is not empty (bot.lua _demand_extra): the reply says so."""

    def test_the_estimate_is_said(self):
        ad = Fake([menu(1, unit="M6")])
        v = copy.deepcopy(VIEW)
        v["units"].append(
            {
                "id": "M6",
                "card": "Helena, Bane of the Striga",
                "mine": True,
                "hp": 18,
                "max_hp": 18,
                "x": 0,
                "z": 0,
                "skills": ["Demand Spell 2", "Heavy"],
            }
        )
        v["units"].append({"id": "E8", "card": "Deadeye Archer", "mine": False, "hp": 5, "max_hp": 8, "x": 1, "z": 0})
        ad.view_data = v
        ad.query_reply["odds"] = {
            "text": (
                "M6 on E8 (melee): hit 65% (dmg 5), graze 25% (3), crit 5% (8), nat-1 5% (1)\n"
                "  with Demand Spell (1 AP): hit 65% (dmg 6), graze 25% (4), crit 5% (9), nat-1 5% (2); this one "
                "attack: mean dmg 4.6, kills 70%"
            )
        }
        core = Core(ad)
        core.wait_for_turn(5)
        out = core.helper("odds", "M6", "E8", "with", "Demand", "Spell")
        self.assertIn("with Demand Spell (1 AP): hit 65% (dmg 6)", out)
        self.assertIn("+1 of Demand Spell 2's +2", out)
        self.assertIn("+2 if no spell is discarded", out)


class TestItem7AnsweredGrazeAndOneTrialOfStone(unittest.TestCase):
    """M36, game 021 p1: the Disembody reply listed "5 from a later attack (a hit); 5 from a later attack (a hit); 5 to
    Trial of Stone's attack" for graze 2 + hit 5 + Trial of Stone 5: the Trial attack's roll line and its own
    "[damage] ... lost 5 health to Trial of Stone's attack" line were both counted, and the answered hit's graze was
    not given."""

    EVS = [
        "[swift] Red (you) casts Disembody",
        "[Disembody] the hit of E5 on M2 became a graze: 2 dealt",
        "Blue (enemy) Behemoth Khuyakine vs Countess Morrida Umberland — d20=12 + acc=4 = 16 vs def=13 → hit, damage=5",
        "[OPP] action_choose_action -> attack M2 (Countess Morrida Umberland)",
        "[spell] Blue (enemy) casts Trial of Stone (channel)",
        "Blue (enemy) Behemoth Khuyakine vs Countess Morrida Umberland (Trial of Stone attack) — d20=10 + acc=4 = 14 "
        "vs def=13 → hit, damage=5",
        "[damage] M2 (Countess Morrida Umberland) lost 5 health to Trial of Stone's attack by E5 (Behemoth Khuyakine)",
    ]

    def test_figures_match_what_was_dealt(self):
        core = Core(Fake([menu(1)]))
        core._react_card = "Countess Morrida Umberland"
        out = core._after_split("swift_reaction", "M2", 12, None, list(self.EVS), {"pre_damage": True, "damage": 5})
        self.assertIn("the answered hit: 2 (a graze, by Disembody)", out)
        self.assertEqual(out.count("5 from a later attack"), 1, out)
        self.assertIn("5 to Trial of Stone's attack by E5 (Behemoth Khuyakine) (a hit)", out)
        self.assertEqual(out.count("Trial of Stone"), 1, out)


class TestItem8RunefoldPriceBreakdown(unittest.TestCase):
    """M34, games 005 p1 / 008 p1: a Runefold Discharge on Arcane terrain paid 3 (printed 3, +1 Runefold Acquisition,
    -1 Arcane under the active unit); the reply gave no ECHO line at all for a 'runefold' step (only 'cast' steps
    had one) and no price breakdown."""

    def test_the_runefold_spend_is_itemised(self):
        rf = {"code": "3", "label": "runefold (from your discard: Liastrum Discharge 3)", "kind": "legacy"}
        stride = {
            "code": "2",
            "label": "cast Liastrum Stride",
            "kind": "spell",
            "card": "Liastrum Stride",
            "price": 0,
            "price_why": "1 - 1 Arcane (Starcast Halls under M1)",
        }
        pick = prompt(
            2,
            "runefold_pick",
            [
                {"code": "1", "label": "Liastrum Discharge (3 echo)", "card": "Liastrum Discharge"},
                {"code": "2", "label": "decline"},
            ],
        )
        end = {"code": "4", "label": "end activation", "kind": "end"}

        def on_answer(dec, code, value, ad):
            if dec and dec.get("type") == "runefold_pick":
                v = copy.deepcopy(ad.view_data)
                v["me"]["echo"] = 2
                ad.view_data = v
                return {
                    "delivered": code,
                    "events": [
                        "[spell] Red casts Liastrum Discharge (channel)",
                        "[banished] Runefold Acquisition: Red banishes Liastrum Discharge from Red's discard pile",
                    ],
                    "next": ad.queue[0] if ad.queue else {"status": "waiting"},
                }
            return None

        ad = Fake([menu(1, opts=[stride, rf, end]), pick, menu(3, opts=[end])], on_answer=on_answer)
        v = copy.deepcopy(VIEW)
        v["me"]["echo"] = 5
        ad.view_data = v
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["runefold Liastrum Discharge"])
        self.assertIn("ECHO 5 -> 2 (spent 3", out)
        self.assertIn("3 printed + 1 Runefold Acquisition - 1 Arcane (Starcast Halls under M1)", out)


class TestItem9EnemyEchoAtActivationStart(unittest.TestCase):
    """Game 013 p1: the Speak no Evil window at an enemy's activation start did not give the enemy's echo (public on
    the table; it says which spells the enemy can still pay for this activation)."""

    def test_the_enemy_echo_is_in_the_window(self):
        d = prompt(
            1,
            "swift_reaction",
            [
                {"code": "1", "label": "cast Speak no Evil (3)", "kind": "swift", "card": "Speak no Evil"},
                {"code": "2", "label": "decline", "kind": "decline"},
            ],
        )
        d.update(
            unit="E1",
            info="window: enemy activation start. Speak no Evil here: Choose an enemy that is being activated.",
            stakes={"unit": "E1", "hp": 8, "worth": 3},
        )
        ad = Fake([d])
        v = copy.deepcopy(VIEW)
        v["opp"]["echo"] = 11
        v["opp"]["hand_size"] = 4
        ad.view_data = v
        out = Core(ad).wait_for_turn(1)
        self.assertIn("enemy echo 11", out)
        self.assertIn("hand 4", out)


if __name__ == "__main__":
    unittest.main()
