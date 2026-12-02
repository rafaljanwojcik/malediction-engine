"""S174 anti-stall (the owner: "stating what it can gain, not just the risks ... play actively"): the GAINS line
beside the risks and the STANDOFF line, as core.py renders the Lua side's `me.gains` / `me.standoff` (the figures
themselves: spec/s174_gains_spec.lua); the stop wording neutral; the HANDBOOK's "How to play".

    python -m unittest scripts.agent_bridge.tests.test_stall
"""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import PLAY_LINE, Core  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402

G1 = {"unit": "M1", "target": "E1", "via": "now", "kind": "melee", "n": 2, "kill": 24, "mean": 2.1, "worth": 6}
G2 = {
    "unit": "M2",
    "target": "E3",
    "via": "charge",
    "kind": "melee",
    "n": 1,
    "kill": 12,
    "mean": 1.5,
    "worth": 4,
    "carrier": True,
    "swing": 14,
}
SO = (
    "STANDOFF: no attack by your units for 3 rounds (the last in R1); 2 rounds to the deck end (the R6 Refresh); as "
    "things stand: a draw (mastery you 20, enemy 20); the enemy's attacks this game: 4"
)


def view(**me):
    v = json.loads(json.dumps(VIEW))
    v["me"].update(me)
    return v


class TestGainsLine(unittest.TestCase):
    def test_each_unit_alone_with_its_figures_the_active_unit_first(self):
        line = Core._gains_line([G1, G2], [], {"id": "M2"})
        self.assertEqual(
            "GAINS this round (each unit alone, its best target): M2 (active) charge E3 (carrier) (melee x1, a charge): "
            "kill 12%, mean 1.5 dmg, worth 4, swing 14 (+4 you, -10 the enemy) | M1 attack E1 (melee x2): kill 24%, "
            "mean 2.1 dmg, worth 6",
            line,
        )

    def test_the_husks_the_seat_can_claim_or_deny(self):
        husks = [
            {"id": "husk_2", "mine": ["M1"]},
            {"id": "husk_1", "could": ["M3", "E2"]},
            {"id": "husk_6", "could": ["E1"]},
            {"id": "husk_4", "deny_theirs": ["M2"]},
            {"id": "husk_5", "used": True, "mine": ["M9"]},
        ]
        line = Core._gains_line([], husks)
        self.assertEqual(
            "GAINS this round (each unit alone, its best target): husks: claim husk_2 at the end phase as things stand (M1); husk_1 in claim range "
            "after moves (M3); deny the enemy's claim of husk_4 (M2)",
            line,
        )

    def test_nothing_to_gain_is_no_line(self):
        self.assertIsNone(Core._gains_line(None, None))
        self.assertIsNone(Core._gains_line([], [{"id": "h", "used": True}]))


class TestRendered(unittest.TestCase):
    def render(self, v, d=None):
        ad = Fake([d or menu(1)])
        ad.view_data = v
        c = Core(ad, two_seat=True)
        return c, ad, c.wait_for_turn(1)

    def test_gains_and_standoff_are_in_the_view_beside_exposure(self):
        v = view(gains=[G1], standoff={"text": SO})
        v["active"] = {"id": "M1"}  # the Lua side's active unit (AB.view)
        _, _, out = self.render(v)
        self.assertIn("GAINS this round (each unit alone, its best target): M1 (active) attack E1", out)
        self.assertIn(SO, out)

    def test_shown_again_only_when_changed_never_deferred_at_the_own_menu(self):
        c, ad, _ = self.render(view(gains=[G1], standoff={"text": SO}))
        ad.queue = [menu(2)]
        out = c.wait_for_turn(1)
        self.assertNotIn("GAINS", out, "unchanged: not repeated")
        self.assertNotIn("STANDOFF", out)
        g = dict(G1, kill=40)
        ad.view_data = view(gains=[g], standoff={"text": SO.replace("3 rounds", "4 rounds")})
        ad.queue = [menu(3)]
        out = c.wait_for_turn(1)
        # catches: a changed GAINS / STANDOFF fact held back at the unit's own menu
        self.assertIn("kill 40%", out)
        self.assertIn("for 4 rounds", out)

    def test_no_payload_no_line(self):
        _, _, out = self.render(view())
        self.assertNotIn("GAINS", out)
        self.assertNotIn("STANDOFF", out)


class TestPlayLine(unittest.TestCase):
    """The owner's fixed play direction in the decision reply itself (the one advice line, by his order)."""

    def core(self, v):
        ad = Fake([])
        ad.view_data = v
        return Core(ad, two_seat=True), ad

    def step(self, c, ad, d, v=None):
        if v is not None:
            ad.view_data = v
        ad.queue = [d]
        return c.wait_for_turn(1)

    def test_a_the_first_reply_of_each_round_only(self):
        c, ad = self.core(view())
        out = self.step(c, ad, prompt(1, "action_select_unit", [{"code": "1", "label": "activate M1"}]))
        self.assertEqual(1, out.count(PLAY_LINE))
        out = self.step(c, ad, prompt(2, "action_select_unit", [{"code": "1", "label": "activate M1"}]))
        self.assertNotIn(PLAY_LINE, out, "the same round, no unit menu with gains")
        v3 = view()
        v3["round"] = 3
        out = self.step(c, ad, prompt(3, "action_select_unit", [{"code": "1", "label": "activate M1"}]), v3)
        self.assertIn(PLAY_LINE, out, "a new round")

    def test_b_at_a_unit_menu_with_gains_and_no_attack_this_round(self):
        c, ad = self.core(view())
        self.step(c, ad, prompt(1, "action_select_unit", [{"code": "1", "label": "activate M1"}]))
        out = self.step(c, ad, menu(2, unit="M1"), view(gains=[G1]))
        self.assertIn(PLAY_LINE, out)
        out = self.step(c, ad, menu(3, unit="M1"), view(gains=[dict(G1, kill=30)]))
        self.assertNotIn(PLAY_LINE, out, "once per activation")
        out = self.step(c, ad, menu(4, unit="M2"), view(gains=[G1], last_attack_round=2))
        self.assertNotIn(PLAY_LINE, out, "the seat attacked this round")
        out = self.step(c, ad, menu(5, unit="M3"), view())
        self.assertNotIn(PLAY_LINE, out, "nothing to gain listed")
        out = self.step(c, ad, menu(6, unit="M4"), view(gains=[dict(G1, unit="M4")]))
        self.assertIn(PLAY_LINE, out, "another unit's menu")

    def test_not_at_a_reaction_prompt_nor_in_setup(self):
        c, ad = self.core(view())
        sw = dict(
            prompt(
                1,
                "swift_reaction",
                [{"code": "1", "label": "cast Shield", "kind": "swift"}, {"code": "2", "label": "decline"}],
            ),
            own_activation=False,
            unit="E1",
        )
        out = self.step(c, ad, sw)
        self.assertNotIn(PLAY_LINE, out)
        vs = view()
        vs["phase"] = "setup"
        c2, ad2 = self.core(vs)
        out = self.step(c2, ad2, prompt(1, "mulligan", [{"code": "1", "label": "keep"}]))
        self.assertNotIn(PLAY_LINE, out)

    def test_the_line_is_one_line_and_in_the_tool_descriptions(self):
        self.assertNotIn("\n", PLAY_LINE)
        self.assertTrue(PLAY_LINE.startswith("PLAY: be proactive and aggressive"))
        src = (HERE / "mcp_server.py").read_text(encoding="utf-8")
        self.assertGreaterEqual(src.count("never to wait the opponent out"), 2, "act and wait_for_turn")


class TestWording(unittest.TestCase):
    def test_the_risk_stops_read_as_facts(self):
        src = (HERE / "core.py").read_text(encoding="utf-8")
        # the '!' override of an action stop says what it sends, not that the action is a lapse ("anyway")
        for w in (
            "to do it anyway",
            "to move anyway",
            "to use it anyway",
            "to place it anyway",
            "to cast it anyway",
            'use it "\n                "anyway',
            "to the engine anyway",
        ):
            self.assertNotIn(w, src)

    def test_the_handbook_says_how_to_play(self):
        hb = (HERE / "HANDBOOK.md").read_text(encoding="utf-8")
        head = hb.split("## Live TTS games", 1)[0]
        self.assertIn("## How to play", head, "near the top")
        for s in (
            "proactively and aggressively",
            "never to wait the opponent out",
            "A draw is a failure",
            "unspent at\nthe end score nothing",
            "`GAINS`",
            "`STANDOFF`",
        ):
            self.assertIn(s, hb)
        self.assertIn("a low-odds attack that risks little beats a certain draw", hb)


if __name__ == "__main__":
    unittest.main()
