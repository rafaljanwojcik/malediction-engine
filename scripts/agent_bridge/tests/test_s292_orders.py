"""S292: standing-order fixes from the 72-game ring (A.md A8, A9, A10, A2; EH.md H12).

python -m unittest scripts.agent_bridge.tests.test_s292_orders
"""

from __future__ import annotations

import subprocess
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import Core, Orders  # noqa: E402
from test_core import Fake, prompt  # noqa: E402

LOBO = [
    {"code": "1", "label": "cast Lobotomy (3)", "kind": "swift", "card": "Lobotomy"},
    {"code": "2", "label": "decline", "kind": "decline"},
]


def window(own: bool, **act):
    """An activation-start swift window (test_s222_jonru's shape: the Lua view's payload)."""
    unit = "M1" if own else "E1"
    a = dict({"id": unit, "unit": unit, "card": "Knight of Astaris", "can_attack": []}, **act)
    if own:
        a["own"] = True
    sw = {"kind": "activation", "unit": unit}
    if own:
        sw["own"] = True
    return dict(
        prompt(1, "swift_reaction", LOBO),
        unit=unit,
        swift_window=sw,
        activating=a,
        stakes={"echo": 6, "unit": unit, "mine": False, "window": "enemy_activation_start", "activation": a},
    )


def core(orders: str) -> Core:
    c = Core(Fake([]))
    c.orders.units = {"M1": {"id": "M1"}, "E1": {"id": "E1"}}
    c.set_orders(orders)
    return c


class TestA8IfOrdersAtActivationStarts(unittest.TestCase):
    """108_p2, 109_p2, 110_p1, 121_p1: 'swift lobotomy if lethal | carrier | seeker' covered no Lobotomy window: every
    activation start woke the pilot."""

    ORDER = "swift lobotomy if lethal | carrier | seeker"

    def test_an_enemy_that_threatens_neither_is_declined(self):
        r = core(self.ORDER).orders.apply(window(False, can_attack=["M3"]))
        self.assertIsNotNone(r)
        self.assertEqual(r[0], "2")

    def test_an_enemy_that_can_attack_the_carrier_wakes_you(self):
        self.assertIsNone(core(self.ORDER).orders.apply(window(False, can_attack=["M2"], can_attack_carrier=True)))
        self.assertIsNone(core(self.ORDER).orders.apply(window(False, can_attack=["M2"], can_attack_seeker=True)))

    def test_your_own_activation_is_declined(self):
        r = core(self.ORDER).orders.apply(window(True, can_attack=["E2"]))
        self.assertIsNotNone(r)
        self.assertEqual(r[0], "2")

    def test_the_listing_says_activation_starts_are_covered(self):
        out = Orders().set(self.ORDER)
        self.assertIn("activation starts", out)


class TestA8OrdersText(unittest.TestCase):
    def test_merged_orders_are_refused_as_an_unknown_card(self):
        # 108_p2: the cli glued two arguments into one line, accepted with a nonsense card name
        out = Orders().set("swift Lobotomy when any activates and can attack any swift Lobotomy if lethal")
        self.assertIn("REFUSED", out)
        self.assertIn("not a card name", out)
        self.assertNotIn("STANDING ORDERS: swift lobotomy when", out)

    def test_a_known_card_or_a_word_of_one_is_kept(self):
        self.assertNotIn("REFUSED", Orders().set("swift Lobotomy never"))
        self.assertNotIn("REFUSED", Orders().set("swift dreadheart's presence when any activates"))

    def test_cli_joins_quoted_arguments_with_newlines(self):
        # the source-text check this replaced pinned an unconditional newline join, which broke C2 below
        import cli

        text = cli.orders_text(["swift Lobotomy when any activates", "swift Lobotomy if lethal"])
        self.assertEqual(text, "swift Lobotomy when any activates\nswift Lobotomy if lethal")
        self.assertEqual(Orders().set(text).count("REFUSED"), 0)

    def test_c2_an_unquoted_single_order_still_works(self):
        # S292 fix round (C2): `cli.py orders absorb never` arrives as two words; it is one order
        import cli

        self.assertEqual(cli.orders_text(["absorb", "never"]), "absorb never")
        out = Orders().set(cli.orders_text(["absorb", "never"]))
        self.assertNotIn("NOT UNDERSTOOD", out)
        self.assertIn("absorb never", out)


class TestA9A2CastLineNamesTheCard(unittest.TestCase):
    def test_the_did_line_names_the_activating_unit_card(self):
        r = core("swift lobotomy when any activates").orders.apply(window(False, can_attack=["M3"]))
        self.assertEqual(r[0], "1")
        self.assertIn("E1 (Knight of Astaris)", r[1])

    def test_vs_and_when_orders_say_they_cast(self):
        out = Orders().set("swift lobotomy when any activates; swift lobotomy vs carrier")
        self.assertEqual(out.count("casts it for you"), 2, out)


class TestA10DeclineNamesTheAction(unittest.TestCase):
    def test_the_decline_note_names_the_enemy_action(self):
        d = prompt(1, "swift_reaction", [
            {"code": "1", "label": "cast Arcane Mirroring (2)", "kind": "swift", "card": "Arcane Mirroring"},
            {"code": "2", "label": "decline", "kind": "decline"},
        ])  # fmt: skip
        d["swift_window"] = {"kind": "move", "text": "THE ENEMY'S 1-AP ACTION that opened it: E3 moved to (1,2). x"}
        d["stakes"] = {"window": "action_resolved", "echo": 5}
        c = core("swift arcane mirroring only after attacks")
        r = c.orders.apply(d)
        self.assertEqual(r[0], "2")
        self.assertIn("E3 moved to (1,2)", r[1])


class TestH12OrdersHelp(unittest.TestCase):
    def test_orders_help_lists_the_forms(self):
        out = subprocess.run(
            [sys.executable, str(HERE / "cli.py"), "orders", "--help"], capture_output=True, text=True, timeout=60
        ).stdout
        self.assertIn("swift <card> when", out)
        self.assertIn("decline <prompt> always", out)


if __name__ == "__main__":
    unittest.main()
