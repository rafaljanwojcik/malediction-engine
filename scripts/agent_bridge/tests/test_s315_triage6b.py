"""S315 (step 6 triage, second Python pass): the two follow-ups of the Lua view pass and the LOW Python items.

- E11: a ONE DEFEAT line the Lua view marks `quiet` (no enemy can attack those units this round) gets no "!!!";
- H6c: a charge across Hazardous terrain (the Lua view's stop on every such charge) stops once per unit per round,
  sharing the moves' once-a-round Hazardous key; later the same fact is a line; a lethal crossing always stops;
- P9: a focus-rule note never names an option code of a menu the seat was not shown;
- H3e: the first leg's move-plan line of a multi-leg walk says it is move 1 of N;
- H5b: `reach`'s husk line says when one move leaves the husk no nearer in a straight line;
- E8: an activation-damage defeat is "due at its own activation", not "certain";
- L11: a declined reaction on a Last Wail unit says the decline dealt nothing;
- L25c: a cast step's named target survives the cast's mode prompt to the target prompt after it;
- L27: a carrier hit at a quiet point reads "M1 lost 10 hp (...)".

    python -m unittest tests.test_s315_triage6b   (from scripts/agent_bridge)
"""

from __future__ import annotations

import json
import os
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import plan_rules as PR  # noqa: E402
from core import Core, Orders  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402


def view(**kw):
    v = json.loads(json.dumps(VIEW))
    v.update(kw)
    return v


def race(**me):
    return {"me": dict({"mastery": 30}, **me), "opp": {"mastery": 36}}


ONE = "ONE DEFEAT TAKES THE ENEMY TO 40: the enemy needs 4 (36/40, you 30): ...; attackable this round: "


class TestOneDefeatQuiet(unittest.TestCase):
    def test_e11_a_quiet_line_has_no_alarm(self):
        c = Core(Fake([]))
        L = c._view_lines(view(race=race(one_defeat={"text": ONE + "none", "quiet": True})))
        self.assertEqual(L["one_defeat"], ONE + "none")

    def test_e11_the_alarm_stays_when_not_quiet(self):
        c = Core(Fake([]))
        L = c._view_lines(view(race=race(one_defeat={"text": "!!! " + ONE + "E2 (by E5)"})))
        self.assertEqual(L["one_defeat"], "!!! " + ONE + "E2 (by E5)")
        L = c._view_lines(view(race=race(one_defeat={"text": ONE + "E2 (by E5)"})))
        self.assertTrue(L["one_defeat"].startswith("!!! "))


CHARGE_HZ = "M2's charge crosses Hazardous terrain: 3 damage as it enters (hp 9 -> 6)"
CHARGE_LETHAL = "M2's charge crosses Hazardous terrain: 3 damage as it enters (hp 2 -> 0: DEFEATED before it attacks)"


class TestChargeHazardOnceARound(unittest.TestCase):
    def core(self):
        c = Core(Fake([]))
        c.round_now = 4
        return c

    def test_h6c_once_per_unit_per_round(self):
        c = self.core()
        first = c._stops({"stops": [CHARGE_HZ]}, "M2", False)
        self.assertIn("charge crosses Hazardous", first)
        c.events = []
        self.assertIsNone(c._stops({"stops": [CHARGE_HZ]}, "M2", False), "the second one is a line")
        self.assertTrue(any("stopped once this round already" in e for e in c.events), c.events)
        c.round_now = 5
        self.assertIsNotNone(c._stops({"stops": [CHARGE_HZ]}, "M2", False), "a new round stops again")

    def test_h6c_shares_the_moves_key(self):
        c = self.core()
        c.stops_said.add((4, "M2", "hazard_path"))  # a move of M2 already stopped on Hazardous this round
        self.assertIsNone(c._stops({"stops": [CHARGE_HZ]}, "M2", False))
        c2 = self.core()
        c2._stops({"stops": [CHARGE_HZ]}, "M2", False)
        self.assertIn((4, "M2", "hazard_path"), c2.stops_said)

    def test_h6c_another_unit_is_judged_on_its_own(self):
        c = self.core()
        c._stops({"stops": [CHARGE_HZ]}, "M2", False)
        self.assertIsNotNone(c._stops({"stops": [CHARGE_HZ.replace("M2", "M3")]}, "M3", False))

    def test_h6c_a_lethal_crossing_always_stops(self):
        c = self.core()
        self.assertIsNotNone(c._stops({"stops": [CHARGE_LETHAL]}, "M2", False))
        self.assertIsNotNone(c._stops({"stops": [CHARGE_LETHAL]}, "M2", False))

    def test_h6c_bang_records_nothing(self):
        c = self.core()
        self.assertIsNone(c._stops({"stops": [CHARGE_HZ]}, "M2", True))
        self.assertNotIn((4, "M2", "hazard_path"), c.stops_said)


class TestOfferOfAnUnseenMenu(unittest.TestCase):
    def test_p9_no_option_code_of_an_unseen_menu(self):
        o = {"unit": "M8", "target": "E1", "code": "1", "label": "attack E1", "kind": "attack", "unseen": True}
        txt = PR._offer_words(o, {"units": [{"id": "E1", "card": "Thundersteps"}]})
        self.assertNotIn("option 1", txt)
        self.assertIn("attack E1", txt)
        o.pop("unseen")
        self.assertIn("option 1", PR._offer_words(o, {"units": []}))

    def test_p9_core_marks_offers_of_a_later_menu(self):
        c = Core(Fake([]))
        c.cur = menu(1, unit="M8")
        later = menu(2, unit="M8")
        self.assertTrue(all(o.get("unseen") for o in c._focus_offers(later, "M8") if not o.get("shot")))
        self.assertFalse(any(o.get("unseen") for o in c._focus_offers(c.cur, "M8")))


class TestMovePlanFirstLeg(unittest.TestCase):
    def test_h3e_the_first_leg_is_move_1_of_n(self):
        os.environ.pop("AGENT_BRIDGE_GAME_PLAN", None)
        ad = Fake([menu(1), menu(2, ap=1), menu(3, ap=0)])
        ad.query_reply["toward"] = {
            "x": 2.2,
            "z": -13.9,
            "legs": [{"x": 2.2, "z": -13.9, "moved": 6, "left": 2.1}, {"x": 3.0, "z": -15.0, "moved": 2, "left": 0}],
        }
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["move toward husk_3 all"])
        self.assertIn("(move toward all: 2 moves", out)
        self.assertIn("(move plan: move 1 of 2, to (2.2,-13.9)", out)


class TestReachHuskBends(unittest.TestCase):
    def test_h5b_a_move_that_ends_no_nearer(self):
        ad = Fake([])
        ad.query_reply["reach"] = {
            "ap": 2,
            "husks": [{"id": "husk_2", "rim": 5.3, "why": "too far", "after_move": {"x": -5.7, "z": -4.2, "rim": 8.4}}],
        }
        out = Core(ad).reach("M1")
        # S332 (F35): a point farther than now is no longer offered; the fact is said instead
        self.assertIn('leaves it 8.4" away, farther than now', out)
        self.assertNotIn("a move to (-5.7,-4.2)", out)
        ad.query_reply["reach"]["husks"][0]["after_move"]["rim"] = 5.3
        self.assertIn("no nearer in a straight line", Core(ad).reach("M1"))
        ad.query_reply["reach"]["husks"][0]["after_move"]["rim"] = 2.0
        self.assertNotIn("no nearer", Core(ad).reach("M1"))


class TestActivationDamageWords(unittest.TestCase):
    def test_e8_due_not_certain(self):
        opp = {
            "mastery": 20,
            "need": 20,
            "certain": [{"unit": "E6", "worth": 5, "text": "E6: Decaying 2 (hp 1 -> DEFEATED: +5 to you)"}],
        }
        line = Core._race_line({"me": {"mastery": 20}, "opp": opp}, {"mastery": 20}, {"mastery": 20}, 40)
        self.assertNotIn("certain this round", line)
        self.assertIn("due at its own activation this round (unless its owner removes it first): E6: Decaying", line)


class TestDeclineOnALastWailUnit(unittest.TestCase):
    def test_l11(self):
        c = Core(Fake([]))
        c.units_now = {"E2": {"card": "Spirit", "hp": 0, "wail": True}}
        out = c._reaction_after(("retaliation_offer", "E2", 1, False, None, {}), declined=True)
        self.assertIn("your decline dealt nothing", out)
        self.assertIn("Last Wail", out)
        self.assertNotIn("lost 1", out)
        c.units_now = {"E2": {"card": "Spirit", "hp": 0}}
        self.assertIn("lost 1", c._reaction_after(("retaliation_offer", "E2", 1, False, None, {}), declined=True))


def rites_game():
    m1 = menu(1, opts=[{"code": "1", "label": "cast Rites of Healing", "kind": "spell", "card": "Rites of Healing"}])
    mode = dict(
        prompt(
            2,
            "action_select_spell_slot_mode",
            [
                {"code": "1", "label": "An ally recovers 10 health"},
                {"code": "2", "label": "Up to three allies each recover 5"},
                {"code": "3", "label": "decline", "kind": "decline"},
            ],
        ),
        unit="M1",
    )
    tgt = dict(
        prompt(
            3,
            "action_select_spell_target",
            [
                {"code": "1", "label": "target M1 (Lancer)", "target": "M1"},
                {"code": "2", "label": "target M3 (Lancer)", "target": "M3"},
                {"code": "3", "label": "cancel", "kind": "cancel"},
            ],
        ),
        unit="M1",
    )
    return Fake([m1, mode, tgt, menu(4)])


class TestTargetPastTheMode(unittest.TestCase):
    def setUp(self):
        os.environ.pop("AGENT_BRIDGE_GAME_PLAN", None)

    def test_l25c_the_named_target_is_sent_after_the_mode(self):
        ad = rites_game()
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["cast Rites of Healing on M3"])
        self.assertIn("M3", out.split("DECISION", 1)[0])
        c.act(["1"])
        self.assertEqual([a[:2] for a in ad.answers], [(1, "1"), (2, "1"), (3, "2")])

    def test_l25c_a_decline_of_the_mode_sends_no_target(self):
        ad = rites_game()
        c = Core(ad)
        c.wait_for_turn(1)
        c.act(["cast Rites of Healing on M3"])
        c.act(["decline"])
        self.assertEqual([a[:2] for a in ad.answers], [(1, "1"), (2, "3")])

    def test_l25c_a_plan_with_its_own_target_step_is_left_alone(self):
        ad = rites_game()
        c = Core(ad)
        c.wait_for_turn(1)
        c.act(["cast Rites of Healing on M3"])
        c.act(["1", "M1"])
        self.assertEqual([a[:2] for a in ad.answers], [(1, "1"), (2, "1"), (3, "1")])


class TestCarrierHitWords(unittest.TestCase):
    def test_l27(self):
        o = Orders()
        d = {"id": 7, "round": 3, "carriers_hit": [{"seq": 1, "unit": "M1", "amount": 10, "source": "an attack by E5"}]}
        self.assertEqual(o._carrier_hits(d), "M1 lost 10 hp (an attack by E5)")
        d2 = {"id": 8, "round": 3, "carriers_hit": [{"seq": 2, "unit": "M3", "amount": 2}]}
        self.assertEqual(o._carrier_hits(d2), "M3 lost 2 hp")


# ------------------------------------------------------------------------------- the notes store tool (mine_lessons)
import mine_lessons as ML  # noqa: E402


def sg(num, seat, seeker, enemy, win, run=None):
    g = {
        "game": f"{num}_{seeker}_{enemy}_s9{num}_planp1/{seat}",
        "set": f"{num}_{seeker}_{enemy}_s9{num}_planp1",
        "seat": seat,
        "seeker": seeker,
        "enemy": enemy,
        "seed": int(num),
        "scalars": {"win": win, "mean_lead": 1.0},
    }
    if run:
        g["run"] = run
    return g


def gnote(f=(), a=(), tone="gain"):
    return {
        "id": "n",
        "text": "n text",
        "keys": {"own": "liena", "enemy": "jonru", "effects": []},
        "source": "games",
        "games_seeker": "liena",
        "for_games": list(f),
        "against_games": list(a),
        "kind": "play",
        "status": "live",
        "tone": tone,
    }


class TestToneConflictRounding(unittest.TestCase):
    def test_a_for_rate_equal_to_the_base_is_no_conflict(self):
        # 2 of 7 for-games won, and 4 of 14 seat-games overall (both 0.2857...): the base rounded to 0.286 is above
        # the for-games' rate only by its rounding
        games = [sg(f"{i:03d}", "player1", "liena", "jonru", 1 if i < 4 else 0) for i in range(14)]
        st = {"notes": [gnote(f=[f"{i:03d}p1" for i in (0, 1, 4, 5, 6, 7, 8)])]}
        ML.attach_games(st, games)
        e = st["notes"][0]["evidence"]
        self.assertEqual((e["wins_for"], e["n_for"], e["base_wr"]), (2, 7, 0.286))
        self.assertNotIn("tone_conflict", e)

    def test_a_real_conflict_is_kept(self):
        games = [sg(f"{i:03d}", "player1", "liena", "jonru", 1 if i < 4 else 0) for i in range(14)]
        st = {"notes": [gnote(f=[f"{i:03d}p1" for i in (0, 4, 5, 6, 7, 8, 9)])]}
        ML.attach_games(st, games)
        self.assertIn("tone_conflict", st["notes"][0]["evidence"])


class TestRunPrefix(unittest.TestCase):
    def test_the_seat_tag_carries_a_run_prefix(self):
        self.assertEqual(ML.seat_tag(sg("005", "player1", "liena", "jonru", 1)), "005p1")
        self.assertEqual(ML.seat_tag(sg("005", "player1", "liena", "jonru", 1, run="pe4")), "pe4:005p1")

    def test_games_of_two_runs_do_not_collide(self):
        old = [sg("005", "player1", "liena", "jonru", 0)]
        new = ML.with_run([sg("005", "player1", "liena", "jonru", 1)], "pe4")
        st = {"notes": [gnote(f=["005p1", "pe4:005p1"])]}
        ML.attach_games(st, old + new)
        e = st["notes"][0]["evidence"]
        self.assertEqual((e["n_for"], e["wins_for"], e["n_base"]), (2, 1, 2))
        self.assertNotIn("unknown", e)

    def test_the_cli_reads_prefixed_mined_files(self):
        import tempfile  # noqa: PLC0415

        with tempfile.TemporaryDirectory() as d:
            p_old, p_new, p_notes = (Path(d) / x for x in ("old.json", "new.json", "notes.json"))
            p_old.write_text(json.dumps({"games": [sg("005", "player1", "liena", "jonru", 0)]}), encoding="utf-8")
            p_new.write_text(json.dumps({"games": [sg("005", "player1", "liena", "jonru", 1)]}), encoding="utf-8")
            p_notes.write_text(json.dumps({"notes": [gnote(f=["005p1", "pe4:005p1"])]}), encoding="utf-8")
            ML.main(["attach-games", str(p_notes), str(p_old), f"pe4={p_new}"])
            e = json.loads(p_notes.read_text(encoding="utf-8"))["notes"][0]["evidence"]
        self.assertEqual((e["n_for"], e["wins_for"]), (2, 1))

    def test_a_prefixed_tag_in_a_note_text_is_refused(self):
        self.assertTrue(ML.wording_refusals("as in pe4:005p1 and later"))


if __name__ == "__main__":
    unittest.main()
