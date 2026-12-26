"""S175 anti-passivity round 2 (the owner: "The bot is supposed to play, even if its highly likely it will loose and
engine shows it small chances of success. Sometimes RNG works in your favour, sometimes good spell or combo appears
in your hand, sometimes oponent makes mistake"): the BEST SHOTS line (the Lua side's `me.best_shots`; the figures:
spec/s175_best_shots_spec.lua), the PLAY line's standing sentence and its wider trigger, the passive-round stop of a
plain 'end all' / a plain 'end' of the last unit, the tool descriptions and the HANDBOOK.

    python -m unittest scripts.agent_bridge.tests.test_stall2
"""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import PLAY_AHEAD, PLAY_BEHIND, PLAY_LINE, Core  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402

S1 = {
    "unit": "M1",
    "target": "E1",
    "via": "move",
    "kind": "melee",
    "n": 1,
    "hit": 45,
    "mean": 1.8,
    "kill": 0,
    "worth": 9,
    "ev": 0,
}
S2 = {
    "unit": "M2",
    "target": "E2",
    "via": "charge",
    "kind": "melee",
    "n": 1,
    "hit": 60,
    "mean": 2.4,
    "kill": 5,
    "worth": 4,
    "carrier": True,
    "swing": 14,
    "ev": 0.7,
}
NONE = {"none": {"unit": "M2", "target": "E1", "dist": 14.3, "spd": 5, "moves": 2}}
# a unit menu with no attack on it now (the attack is after a move: BEST SHOTS has it, the menu does not)
QUIET = [
    {"code": "1", "label": "move", "kind": "move", "x": 1.0, "z": 2.0},
    {"code": "4", "label": "end activation", "kind": "end"},
]


def view(units=None, **me):
    v = json.loads(json.dumps(VIEW))
    v["me"].update(me)
    if units is not None:
        v["units"] = units
    return v


def two_units(m2_exhausted=False):
    return [
        {"id": "M1", "card": "Knight", "mine": True, "hp": 10, "max_hp": 12, "x": 1, "z": 1},
        {"id": "M2", "card": "Knight", "mine": True, "hp": 10, "max_hp": 12, "x": 2, "z": 1, "exhausted": m2_exhausted},
        {"id": "E1", "card": "Raider", "mine": False, "hp": 6, "max_hp": 12, "x": 4, "z": 4},
    ]


def core_at(dec, v, more=()):
    ad = Fake([dec, *more, menu(99)])
    ad.view_data = v
    c = Core(ad)
    c.wait_for_turn(1)
    return c, ad


class TestBestShotsLine(unittest.TestCase):
    def test_the_shots_with_their_figures_low_odds_included(self):
        line = Core._best_shots_line({"shots": [S2, S1]})
        self.assertEqual(
            "BEST SHOTS this round (your top attacks by kill chance x worth, then mean damage; low odds included): M2 "
            "charge E2 (carrier) (melee x1, a charge): hit 60% an attack, mean 2.4 dmg, kill 5%, worth 4 if killed "
            "(swing 14), kill x worth 0.7 | M1 attack E1 (melee x1, after a move): hit 45% an attack, mean 1.8 dmg, "
            "kill 0%, worth 9 if killed, kill x worth 0",
            line,
        )

    def test_no_legal_attack_names_the_closest_unit_and_enemy(self):
        self.assertEqual(
            # (S190 fix round, review m4: the Lua side picks among the units that can still move)
            "BEST SHOTS: no attack is legal for any of your units this round; the closest of your units that can "
            'still move: M2 is 14.3" (rim to rim) '
            "from E1 (speed 5, 2 moves this round)",
            Core._best_shots_line(NONE),
        )

    def test_no_payload_no_line(self):
        self.assertIsNone(Core._best_shots_line(None))
        self.assertIsNone(Core._best_shots_line({}))

    def test_rendered_in_the_view_without_gains(self):
        _, _, out = TestPlay().render(view(best_shots={"shots": [S1]}))
        self.assertIn("BEST SHOTS this round", out)
        self.assertNotIn("GAINS", out)


class TestPlay(unittest.TestCase):
    def render(self, v, d=None):
        ad = Fake([d or menu(1)])
        ad.view_data = v
        c = Core(ad, two_seat=True)
        return c, ad, c.wait_for_turn(1)

    def step(self, c, ad, d, v=None):
        if v is not None:
            ad.view_data = v
        ad.queue = [d]
        return c.wait_for_turn(1)

    def test_the_standing_sentence(self):
        # the Lua standing: a draw at the deck end
        _, _, out = self.render(view(standing={"result": "a draw", "deck_end": 6}))
        self.assertIn(f"{PLAY_LINE}. {PLAY_BEHIND}", out)
        _, _, out = self.render(view(standing={"result": "you win", "deck_end": 6}))
        # S313 (P2): "you win" at the deck end while behind on mastery (VIEW: 3 vs 5) is the enemy's deck running out
        # first: not "press your lead"
        self.assertIn(f"{PLAY_LINE}. You are behind on mastery; the deck end wins for you only because", out)
        self.assertNotIn(PLAY_AHEAD, out)
        # catches: the sentence read from the mastery now when the deck end says otherwise
        self.assertNotIn(PLAY_BEHIND, out)
        _, _, out = self.render(view(standing={"result": "you win", "deck_end": 6}, mastery=9))
        self.assertIn(f"{PLAY_LINE}. {PLAY_AHEAD}", out)
        # no standing sent: the mastery totals now (3 vs 5: behind)
        _, _, out = self.render(view())
        self.assertIn(PLAY_BEHIND, out)
        v = view(mastery=9)
        _, _, out = self.render(v)
        self.assertIn(PLAY_AHEAD, out)

    def test_at_a_unit_menu_whenever_a_legal_attack_exists_gains_or_not(self):
        c, ad, _ = self.render(view(), prompt(1, "action_select_unit", [{"code": "1", "label": "activate M1"}]))
        out = self.step(c, ad, menu(2, unit="M1"), view(best_shots={"shots": [S1]}))
        self.assertIn(PLAY_LINE, out, "BEST SHOTS lists an attack, GAINS nothing")
        out = self.step(c, ad, menu(3, unit="M2"), view(best_shots=NONE))
        self.assertNotIn(PLAY_LINE, out, "no legal attack")
        out = self.step(c, ad, menu(4, unit="M3"), view(best_shots={"shots": [S1]}, last_attack_round=2))
        self.assertNotIn(PLAY_LINE, out, "the seat attacked this round")

    def test_not_after_an_attack_sent_this_round(self):
        c, ad, _ = self.render(view(), prompt(1, "action_select_unit", [{"code": "1", "label": "activate M1"}]))
        ad.queue = [menu(2, unit="M1"), menu(3, unit="M1")]
        ad.view_data = view(best_shots={"shots": [S1]})
        c.wait_for_turn(1)
        c.act(["attack E1"])
        # the next view's record has no attack yet (the frozen payload): the sent attack counts
        out = self.step(c, ad, menu(4, unit="M2"), view(best_shots={"shots": [S1]}))
        self.assertNotIn(PLAY_LINE, out)

    def test_not_at_a_reaction_prompt(self):
        sw = dict(
            prompt(
                1,
                "swift_reaction",
                [{"code": "1", "label": "cast Shield", "kind": "swift"}, {"code": "2", "label": "decline"}],
            ),
            own_activation=False,
            unit="E1",
        )
        c, ad, _ = self.render(view(), prompt(1, "action_select_unit", [{"code": "1", "label": "activate M1"}]))
        sw["id"] = 2
        out = self.step(c, ad, sw, view(best_shots={"shots": [S1]}))
        self.assertNotIn(PLAY_LINE, out)
        # catches: BEST SHOTS not in DEFER_KEYS (a changed line shown at the enemy's reaction window)
        self.assertNotIn("BEST SHOTS", out, "held at a reaction prompt")
        out = self.step(c, ad, menu(3, unit="M1"))
        self.assertIn("BEST SHOTS this round", out, "shown at the seat's next own decision")


class TestPassiveRoundStop(unittest.TestCase):
    def test_a_plain_end_all_stops_once_a_round_with_the_shots(self):
        c, ad = core_at(menu(1, opts=QUIET), view(best_shots={"shots": [S1]}))
        out = c.act(["end all"])
        self.assertIn("STOPPED in 'end all' at M1 (2 AP): no attack by your units this round", out)
        self.assertIn("BEST SHOTS: M1 attack E1 (melee x1, after a move): hit 45% an attack", out)
        self.assertIn("'end all!' ends every unit anyway", out)
        self.assertEqual(ad.answers, [], "nothing sent")
        # once a round: the next 'end all' goes on
        c.act(["end all"])
        self.assertEqual(ad.answers[0][1], "4")

    def test_end_all_bang_is_never_stopped(self):
        c, ad = core_at(menu(1, opts=QUIET), view(best_shots={"shots": [S1]}))
        out = c.act(["end all!"])
        self.assertNotIn("no attack by your units this round", out)
        self.assertEqual(ad.answers[0][1], "4")

    def test_no_stop_once_the_seat_attacked_or_with_no_legal_attack(self):
        c, ad = core_at(menu(1, opts=QUIET), view(best_shots={"shots": [S1]}, last_attack_round=2))
        self.assertNotIn("no attack by your units", c.act(["end all"]))
        self.assertEqual(ad.answers[0][1], "4")
        c, ad = core_at(menu(1, opts=QUIET), view(best_shots=NONE))
        self.assertNotIn("no attack by your units", c.act(["end all"]))
        c, ad = core_at(menu(1, opts=QUIET), view())
        self.assertNotIn("no attack by your units", c.act(["end all"]))

    def test_the_shots_of_exhausted_units_are_left_out(self):
        c, ad = core_at(menu(1, opts=QUIET), view(two_units(m2_exhausted=True), best_shots={"shots": [S2]}))
        self.assertNotIn("no attack by your units", c.act(["end all"]), "M2 activated already")

    def test_a_plain_end_of_the_last_unit_stops_once(self):
        c, ad = core_at(menu(1, opts=QUIET), view(best_shots={"shots": [S1]}))
        out = c.act(["end"])
        self.assertIn("no attack by your units this round, and attacks are legal: BEST SHOTS: M1 attack E1", out)
        self.assertIn("'end!' ends it anyway", out)
        self.assertEqual(ad.answers, [])
        c.act(["end"])
        self.assertEqual(ad.answers[0][1], "4", "once a round")

    def test_end_bang_and_a_unit_not_the_last_are_not_stopped(self):
        c, ad = core_at(menu(1, opts=QUIET), view(best_shots={"shots": [S1]}))
        c.act(["end!"])
        self.assertEqual(ad.answers[0][1], "4")
        c, ad = core_at(menu(1, opts=QUIET), view(two_units(), best_shots={"shots": [S1, S2]}))
        self.assertNotIn("no attack by your units", c.act(["end"]), "M2 has not activated: not the last unit")
        self.assertEqual(ad.answers[0][1], "4")

    def test_the_last_unit_stop_names_its_own_shots_only(self):
        c, ad = core_at(menu(1, opts=QUIET), view(best_shots={"shots": [S2]}))
        self.assertNotIn("no attack by your units", c.act(["end"]), "only M2's attack listed")


class TestWords(unittest.TestCase):
    def test_the_tool_descriptions(self):
        src = (HERE / "mcp_server.py").read_text(encoding="utf-8")
        self.assertEqual(2, src.count("Low odds are no reason to pass"), "act and wait_for_turn")
        self.assertEqual(2, src.count("a lead is pressed, not sat on"))

    def test_the_handbook(self):
        hb = (HERE / "HANDBOOK.md").read_text(encoding="utf-8")
        head = hb.split("## Live TTS games", 1)[0]
        for s in (
            "Play every round. Low odds are not a reason to pass",
            "waiting never can",
            "A lead is to be pressed, not sat on",
            "a real risk to a key unit this turn",
            "set up a better attack next activation",
            "with no fighting is a failure for",
            "`BEST SHOTS`",
        ):
            self.assertIn(s, head)
        self.assertNotIn("The side that may wait", hb)
        self.assertLessEqual(
            len(hb.encode("utf-8")), 28450
        )  # S279 (faults7 group 3): 28000 -> 28450 for six one-line facts


if __name__ == "__main__":
    unittest.main()
