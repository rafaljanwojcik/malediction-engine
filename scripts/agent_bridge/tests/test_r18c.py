"""Round 18c, the Python side (review16d X1 / X2, review16c W1, review16b V1): core.py, the handbook, on the Fake
adapter.

python -m unittest scripts.agent_bridge.tests.test_r18c
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import core as _C  # noqa: E402
from core import Orders  # noqa: E402
from test_r18 import SeatFeed  # noqa: E402

# v44 n=161 as the Lua side sends it now (AB.quiet_guard)
GUARD = {
    "units": ["M3"],
    "act": "E3",
    "carrier_seeker": True,
    "text": "Somber Surrender castable now (E3 is activating; ...); at stake this activation: M3 (Seeker, RELIC "
    "carrier, hp 2) can be attacked by E3 ranged x2 (in reach now), kill 100%",
}


def window(n: int = 161, guard: dict | None = GUARD, rnd: int = 4) -> dict:
    d = {
        "id": n,
        "type": "proactive_swift_window",
        "round": rnd,
        "options": [
            {"code": "1", "kind": "swift", "card": "Somber Surrender", "label": "cast Somber Surrender (3)"},
            {"code": "2", "kind": "pass", "label": "pass"},
        ],
    }
    if guard is not None:
        d["quiet_guard"] = guard
    return d


class TestX1QuietGuard(unittest.TestCase):
    """review16d X1 (SEVERE): a quiet point with a stake wakes the seat; one with none is passed as before."""

    def test_the_v44_window_wakes_the_seat_with_its_fact(self):
        o = Orders()
        self.assertIsNone(o.apply(window()))
        line = o.held[161]
        self.assertTrue(line.startswith("QUIET POINT: Somber Surrender castable now"), line)
        self.assertIn("M3 (Seeker, RELIC carrier, hp 2)", line)
        self.assertNotIn(161, {n for n, _ in o.quiet_passed})

    def test_nothing_at_stake_passes_silently_as_before(self):
        o = Orders()
        self.assertEqual(o.apply(window(guard=None)), ("2", None))
        self.assertEqual(o.apply(window(guard={"units": []})), ("2", None))

    def test_once_per_activation_and_stake(self):
        o = Orders()
        self.assertIsNone(o.apply(window(161)))
        self.assertEqual(o.apply(window(162)), ("2", None))  # the same activation, the same units: passed
        other = dict(GUARD, units=["M3", "M5"])
        self.assertIsNone(o.apply(window(163, other)))  # a new unit at stake: asked again
        self.assertIsNone(o.apply(window(164, dict(GUARD, act="E4"))))  # another enemy's activation
        self.assertIsNone(o.apply(window(165, rnd=5)))  # the next round

    def test_an_explicit_never_passes_except_the_carrier_seeker_rule(self):
        o = Orders()
        o.set("swift somber surrender never")
        self.assertIsNone(o.apply(window()))  # the Seeker / carrier guard still holds it
        self.assertIn("ORDER HELD: 'swift somber surrender never'", o.held[161])
        o2 = Orders()
        o2.set("swift somber surrender never!")
        self.assertEqual(o2.apply(window())[0], "2")
        o3 = Orders()
        o3.set("swift somber surrender never")
        one_defeat = dict(GUARD, carrier_seeker=None, text="M5 (its defeat takes the enemy to 40, hp 3) ...")
        self.assertEqual(o3.apply(window(guard=one_defeat))[0], "2")
        o4 = Orders()
        o4.set("decline swifts")
        self.assertEqual(o4.apply(window(guard=one_defeat))[0], "2")

    def test_the_quiet_points_order_still_asks(self):
        o = Orders()
        o.set("swift somber surrender at quiet points")
        self.assertIsNone(o.apply(window(guard=None)))

    def test_the_once_record_survives_new_orders(self):
        o = Orders()
        self.assertIsNone(o.apply(window(161)))
        o.set("reserve 2")
        self.assertEqual(o.apply(window(162))[0], "2")

    def test_the_handbook_and_listing_say_what_is_passed(self):
        hb = (
            (HERE / "HANDBOOK.md").read_text(encoding="utf-8")
            + "\n"
            + "\n".join(
                (_C.HELP_DEPLOY, _C.HELP_ITEMS, _C.HELP_END_ALL, _C.HELP_GRANT, _C.HELP_TARGETS, _C.HELP_ORDERS)
            )
        )  # S292 (H1): the syntax blocks moved out of HANDBOOK.md are shown at their prompts / the orders reply
        self.assertNotIn("No orders: every choice wakes you.\n", hb)
        self.assertIn("every choice wakes you but the quiet points above", hb)
        # S332 fix round (HELP-ORDERS-STALE-QUIET): the seat is asked again when a unit at stake loses health
        self.assertIn(
            "a `QUIET POINT` line, and again in that activation when one of those units loses more health", hb
        )
        self.assertIn("are answered for you,\n  and quiet points", hb)
        self.assertIn("except quiet points with nothing at stake", Orders().set("clear"))


class TestX2SpellRecallFallback(unittest.TestCase):
    """review16d X2 (ruling 40), the unmarked fallback: a Spell Recall cancelled at its picker leaves nothing."""

    def test_a_cancelled_recall_leaves_nothing(self):
        out = SeatFeed().read(
            [
                "[OPP] action_choose_action -> skill Spell Recall",
                "[OPP] action_select_skill_discard_spell -> cancel",
            ],
            ["[OPP] E2 (Sek'Takar): move to (1,2), end"],
        )
        joined = "\n".join(out)
        self.assertNotIn("Spell Recall", joined)
        self.assertNotIn("discard_spell", joined)
        self.assertIn("move to (1,2)", joined)

    def test_a_cancelled_runefold_pick_leaves_nothing(self):
        out = SeatFeed().read(
            ["[OPP] action_choose_action -> runefold Twin Flames", "[OPP] runefold_pick -> decline"],
            ["[OPP] E2 (Sek'Takar): move to (1,2), end"],
        )
        joined = "\n".join(out)
        self.assertNotIn("runefold", joined)
        self.assertNotIn("Twin Flames", joined)

    def test_a_skill_that_casts_nothing_stays_public(self):
        out = SeatFeed().read(["[OPP] action_choose_action -> skill Teleport"])
        self.assertIn("skill Teleport", out[0])


if __name__ == "__main__":
    unittest.main()
