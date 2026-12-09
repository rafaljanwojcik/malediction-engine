"""S222 fix round (Mad Jonru stages 9-10, R4): the connector's side of Whispers from the Epitaph's three steps and of
Lobotomy's second pass, which opens the activation-start swift window on the seat's OWN activating unit.

    python -m unittest scripts.agent_bridge.tests.test_s222_jonru
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import OWN_ACTIVATION_WINDOW, PROMPT_HELP, WINDOW_IDS, Core, Orders, prompt_key  # noqa: E402
from test_core import Fake, prompt  # noqa: E402

LOBO = [
    {"code": "1", "label": "cast Lobotomy (3)", "kind": "swift", "card": "Lobotomy"},
    {"code": "2", "label": "decline", "kind": "decline"},
]


def window(own: bool, **act):
    """An activation-start swift window on M1 (own) or E1 (an enemy), the Lua view's payload shape."""
    unit = "M1" if own else "E1"
    a = dict({"id": unit, "unit": unit, "seeker": True, "can_attack": []}, **act)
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
    c.orders.units = {"M1": {"id": "M1", "seeker": True}, "E1": {"id": "E1", "seeker": True}}
    c.set_orders(orders)
    return c


class TestOwnActivationPass(unittest.TestCase):
    def test_when_orders_do_not_fire_on_the_seats_own_unit(self):
        c = core("swift lobotomy when seeker activates")
        # control: an ENEMY Seeker activating -- the order casts
        self.assertEqual(c.orders.apply(window(False))[0], "1")
        # the seat's own Seeker activating: the order is about enemy activations; the agent is asked
        self.assertIsNone(c.orders.apply(window(True)))

    def test_each_own_mark_alone_holds_the_order(self):
        # the Lua payload carries both (activating.own, swift_window.own); each alone is enough
        only_act = window(True)
        only_act["swift_window"].pop("own")
        only_sw = window(True)
        only_sw["activating"].pop("own")
        only_sw["stakes"]["activation"] = only_sw["activating"]
        for d in (only_act, only_sw):
            self.assertIsNone(core("swift lobotomy when seeker activates").orders.apply(d))

    def test_any_and_unit_orders_do_not_fire_either(self):
        for order in ("swift lobotomy when any activates", "swift lobotomy when m1 activates"):
            self.assertIsNone(core(order).orders.apply(window(True)), order)

    def test_never_still_declines(self):
        self.assertEqual(core("swift lobotomy never").orders.apply(window(True))[0], "2")

    def test_no_threat_hold_on_the_own_unit(self):
        o = core("swift lobotomy never").orders
        own = window(True, can_attack=["E2"], can_attack_carrier=True, can_attack_seeker=True)
        self.assertIsNone(o._stake_facts(own, own["stakes"], at_start=True))
        enemy = window(False, can_attack=["M2"], can_attack_carrier=True)
        self.assertIn("relic carrier", o._stake_facts(enemy, enemy["stakes"], at_start=True))

    def test_the_own_pass_has_its_own_asked_line_and_end_all_declines_it(self):
        self.assertEqual(prompt_key(window(True)), "own_activation_swift")
        self.assertEqual(prompt_key(window(False)), "swift_reaction")
        self.assertIn("YOUR OWN unit", PROMPT_HELP["own_activation_swift"])
        self.assertIn("own_activation_swift", Core.END_ALL_DECLINES)

    def test_the_window_name_maps_back_to_the_id(self):
        self.assertEqual(WINDOW_IDS[OWN_ACTIVATION_WINDOW], "enemy_activation_start")
        d = dict(prompt(1, "swift_reaction", LOBO), info=f"window: {OWN_ACTIVATION_WINDOW}. Lobotomy here: ...")
        self.assertEqual(Orders.trigger_kind(d), "activation")
        src = (HERE.parents[1] / "lua" / "agent_view.lua").read_text(encoding="utf-8")
        self.assertIn(f'AB.OWN_ACTIVATION_WINDOW = "{OWN_ACTIVATION_WINDOW}"', src)


class TestWhispersSteps(unittest.TestCase):
    def test_each_step_has_its_key_and_asked_line(self):
        for step, word in (("keep", "add ONE"), ("reveal", "reveal cards"), ("discard", "choose one")):
            d = dict(prompt(1, "ability_choice", [{"code": "1", "label": "A", "kind": "choose"}]), whispers=step)
            self.assertEqual(prompt_key(d), "whispers_" + step)
            self.assertIn("WHISPERS FROM THE EPITAPH", PROMPT_HELP["whispers_" + step])
            self.assertIn(word, PROMPT_HELP["whispers_" + step])
        plain = prompt(1, "ability_choice", [{"code": "1", "label": "A", "kind": "choose"}])
        self.assertEqual(prompt_key(plain), "ability_choice")


if __name__ == "__main__":
    unittest.main()
