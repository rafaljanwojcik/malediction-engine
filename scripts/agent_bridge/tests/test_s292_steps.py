"""S292: the connector's plan-step fixes from the 72-game ring (A.md: A1, A8, A16, A17, A19, A20, A7 and the text gaps).

The shapes are the recorded ones (me-planstep scripts/cache/planeval/games/<game>/out/N.txt), copied here minimal.

    python -m unittest scripts.agent_bridge.tests.test_s292_steps
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import Core  # noqa: E402
from test_core import Fake, menu, prompt  # noqa: E402


def core_at(dec, more=(), on_answer=None, **replies):
    ad = Fake([dec, *more, menu(99)], on_answer)
    ad.query_reply.update(replies)
    c = Core(ad)
    c.wait_for_turn(1)
    return c, ad


RT_MENU = menu(
    1,
    opts=[
        {"code": "3", "label": "cast Rebounding Throw [0AP] [2 echo]", "kind": "spell", "card": "Rebounding Throw"},
        {"code": "4", "label": "end activation", "kind": "end"},
    ],
)
RT_ALLY = prompt(2, "action_select_spell_target", [{"code": "1", "label": "target M1 (Auric Evenhand)", "target": "M1"},
                                                    {"code": "2", "label": "cancel", "kind": "cancel"}])  # fmt: skip
RT_ENEMY = prompt(3, "action_select_spell_target", [
    {"code": "1", "label": "target E7 (Herald of Salvation)", "target": "E7"},
    {"code": "2", "label": "target E3 (Knight of Astaris)", "target": "E3"},
    {"code": "3", "label": "cancel", "kind": "cancel"},
])  # fmt: skip


def rt_item(n_items=1):
    # 000_p2 #81: "ASKED: Rebounding Throw -- which item is thrown and returned? OPTIONS: 1=Horned Helmet | 2=decline"
    items = ["Horned Helmet", "Feral Gauntlets"][:n_items]
    opts = [{"code": str(k), "label": c, "kind": "choose", "card": c} for k, c in enumerate(items, 1)]
    opts.append({"code": str(len(items) + 1), "label": "decline", "kind": "decline"})
    d = prompt(4, "action_select_spell_slot_item", opts)
    d["prompt"] = "Rebounding Throw -- which item is thrown and returned?"
    return d


class TestA1SlotPromptNeverTakesTheTargets(unittest.TestCase):
    """000_p2: 'cast Rebounding Throw on M1, E7' sent {"targets": ["M1", "E7"]} to the item slot; the engine read no
    card_name, cancelled the cast, and the reply said "plan done"."""

    def test_the_only_item_is_picked(self):
        c, ad = core_at(RT_MENU, more=[RT_ALLY, RT_ENEMY, rt_item(1)])
        out = c.act(["cast Rebounding Throw on M1, E7"])
        sent = [a for a in ad.answers if a[0] == 4]
        self.assertEqual(sent, [(4, "1", None)], out)
        self.assertNotIn("targets M1, E7", out)

    def test_several_items_stop_and_ask(self):
        c, ad = core_at(RT_MENU, more=[RT_ALLY, RT_ENEMY, rt_item(2)])
        out = c.act(["cast Rebounding Throw on M1, E7"])
        self.assertEqual([a for a in ad.answers if a[0] == 4], [], out)
        self.assertIn("STOPPED at step 1's action_select_spell_slot_item", out)
        self.assertIn("which item is thrown and returned?", out)
        self.assertNotIn("plan done", out)

    def test_a_named_enemy_not_offered_is_named(self):
        # 002_p1 / 011_p1: the thrower was taken, the named enemy is not in the second prompt's list
        c, ad = core_at(RT_MENU, more=[RT_ALLY, RT_ENEMY])
        out = c.act(["cast Rebounding Throw on M1, E5"])
        self.assertIn("E5 is not among this prompt's targets", out)
        self.assertIn("target E7 (Herald of Salvation)", out)
        self.assertNotIn("M1, E5 does not answer it", out)
        self.assertEqual([a[0] for a in ad.answers], [1, 2], out)


def bloodfruit_discard(i=3):
    # 120_p2 out/396.txt: the Harvest discard that pays Ritual of the Bloodfruit (verbatim, `info` cut)
    return {
        "about": "Ritual of the Bloodfruit",
        "about_text": "Until the end of this activation, an ally gets +1 POW, +2 SPD, and +3 ACC.",
        "ap": 2,
        "id": i,
        "info": "HARVEST (Warana): ... Ritual of the Bloodfruit costs 3; a discard makes it 1. You have 8 echo to spend",
        "options": [
            {"card": "Warana", "code": "1", "kind": "discard", "label": "discard Warana (2): Ritual of the Bloodfruit "
             "costs 3 -> 1"},
            {"code": "2", "kind": "decline", "label": "do not discard"},
        ],
        "own_activation": True,
        "round": 3,
        "seat": "player1",
        "status": "decision",
        "type": "optional_discard",
        "unit": "M2",
        "unit_mine": True,
    }  # fmt: skip


class TestA17CastNameNeverAnswersAPayment(unittest.TestCase):
    """120_p2: plan [..., 'cast Ritual of the Bloodfruit on M2', 'cast Warana on M2'] -> "step 4 'cast Warana on M2':
    discard Warana (2): Ritual of the Bloodfruit costs 3 -> 1 (at optional_discard)"."""

    MENU = menu(
        1,
        unit="M2",
        opts=[
            {"code": "3", "label": "cast Ritual of the Bloodfruit [0AP] [3 echo]", "kind": "spell",
             "card": "Ritual of the Bloodfruit"},
            {"code": "4", "label": "cast Warana [0AP] [2 echo]", "kind": "spell", "card": "Warana"},
            {"code": "5", "label": "end activation", "kind": "end"},
        ],
    )  # fmt: skip
    TGT = prompt(
        2, "action_select_spell_target", [{"code": "1", "label": "target M2 (Nar'Tak Bluebane)", "target": "M2"}]
    )

    def test_the_second_cast_stops_at_the_open_payment(self):
        c, ad = core_at(self.MENU, more=[self.TGT, bloodfruit_discard()])
        out = c.act(["cast Ritual of the Bloodfruit on M2", "cast Warana on M2"])
        self.assertEqual([a[0] for a in ad.answers], [1, 2], out)
        self.assertIn("Ritual of the Bloodfruit's payment prompt is open", out)

    def test_a_cast_step_never_takes_a_discard_row(self):
        c = Core(Fake([bloodfruit_discard(1)]))
        c.wait_for_turn(1)
        code, value, err = c._match_step("cast Warana on M2", bloodfruit_discard(1), False)
        self.assertIsNone(code)
        self.assertIn("payment prompt is open", err)


RUSHDOWN_ROWS = [
    # 134_p2 out/770.txt (verbatim but `text` cut)
    {"ap": 2, "code": "1", "kind": "charge", "label": "charge E1 (Sigrith Andravos) [Rushdown]", "target": "E1",
     "x": -2.0, "z": 9.0},
    {"ap": 2, "code": "3", "kind": "charge", "label": "charge E6 (Knight of Astaris) (flank landing) [Rushdown]",
     "target": "E6", "text": "lands 0.4\" from husk_5 (claim range 1\", rim to rim). Rushdown: This unit performs a "
     "charge.", "x": -5.9, "z": 9.7},
    {"code": "5", "label": "end activation", "kind": "end"},
]  # fmt: skip


class TestA19RushdownIsACharge(unittest.TestCase):
    def test_skill_rushdown_on_a_target_takes_its_charge_row(self):
        c = Core(Fake([menu(1, opts=RUSHDOWN_ROWS)]))
        c.wait_for_turn(1)
        code, value, err = c._match_step("skill Rushdown on E6", menu(1, opts=RUSHDOWN_ROWS), True)
        self.assertEqual((code, err), ("3", None))

    def test_no_charge_row_says_why(self):
        rows = [{"code": "1", "label": "move X,Z", "kind": "move_any"}, {"code": "2", "label": "end", "kind": "end"}]
        c = Core(Fake([menu(1, opts=rows)]))
        c.wait_for_turn(1)
        code, value, err = c._match_step("skill Rushdown on E6", menu(1, opts=rows), True)
        self.assertIsNone(code)
        self.assertIn("Rushdown is a charge", err)
        self.assertNotIn("not in hand", err)


class TestA16OrderTypedInsideAnAct(unittest.TestCase):
    """048_p1: "STOPPED at step 1 ('decline everkeep_reliquary always'): no option named ... at this prompt"."""

    def test_an_order_form_is_named_an_order(self):
        for step in ("decline everkeep_reliquary always", "swift Lobotomy never", "absorb never", "reserve 2",
                     "swift Lobotomy if carrier", "push max", "legacy relentless_surge never"):  # fmt: skip
            c = Core(Fake([menu(1)]))
            c.wait_for_turn(1)
            code, value, err = c._match_step(step, menu(1), True)
            self.assertIsNone(code, step)
            self.assertIn("standing order", err, step)
            self.assertIn("orders", err, step)


class TestA20PointAtAGrantChoice(unittest.TestCase):
    """027_p2: 'at 0.5,14' at action_granted_choose -> "no option named 'at 0.5,14' at this prompt"."""

    def test_at_x_z_is_a_move_there(self):
        d = prompt(1, "action_granted_choose", [
            {"code": "1", "label": "move@(1,13)", "kind": "move", "x": 1.0, "z": 13.0},
            {"code": "2", "label": "decline", "kind": "decline"},
        ])  # fmt: skip
        d["unit"] = "M3"
        c = Core(Fake([d]))
        c.wait_for_turn(1)
        code, value, err = c._match_step("at 0.5,14", d, True)
        self.assertIsNone(err)
        self.assertEqual(value, {"destination": [0.5, 14.0]})


def immunity(label):
    # 020_p1 out/234.txt (decision #28: "1=immune"; decision #45: "1=ignore")
    return {
        "about": "Death's Call",
        "id": 1,
        "options": [
            {"code": "1", "kind": "answer", "label": label},
            {"code": "2", "decline_last": True, "kind": "answer", "label": "do not ignore"},
        ],
        "round": 2,
        "seat": "player1",
        "status": "decision",
        "type": "spell_immunity",
        "unit": "M2",
        "unit_mine": True,
    }


class TestA7ImmuneIsIgnore(unittest.TestCase):
    """020_p1: the answer word flipped between 'immune' and 'ignore'; 'immune' was then refused."""

    def test_either_word_answers_either_label(self):
        for label in ("immune", "ignore"):
            for step in ("immune", "ignore"):
                c = Core(Fake([immunity(label)]))
                c.wait_for_turn(1)
                code, value, err = c._match_step(step, immunity(label), False)
                self.assertEqual((code, err), ("1", None), (label, step))


class TestF22DoneNeverAnswersAnUnseenItemStep(unittest.TestCase):
    """020_p1 line 65: plan ['1', 'done']: placing the last staged unit raised deploy_equip_select; the 'done' written
    ahead answered it and Ring of Vitality stayed in hand."""

    def place(self):
        d = prompt(1, "deploy_place", [{"code": "1", "label": "place Knight", "kind": "place", "x": 1.0, "z": 1.0},
                                       {"code": "2", "label": "done", "kind": "done"}])  # fmt: skip
        d["staged"] = [{"card": "Knight", "idx": 1}]
        return d

    def equip(self, i=2):
        return prompt(i, "deploy_equip_select", [
            {"code": "1", "label": "equip Ring of Vitality (2)", "kind": "equip", "card": "Ring of Vitality"},
            {"code": "2", "label": "done", "kind": "done"},
        ])  # fmt: skip

    def test_the_plan_stops_at_the_item_step(self):
        c, ad = core_at(self.place(), more=[self.equip()])
        out = c.act(["1", "done"])
        self.assertEqual([a[0] for a in ad.answers], [1], out)
        self.assertIn("opened the item step", out)

    def test_bang_sends_it(self):
        c, ad = core_at(self.place(), more=[self.equip()])
        out = c.act(["1", "done!"])
        self.assertEqual([a[0] for a in ad.answers], [1, 2], out)


if __name__ == "__main__":
    unittest.main()
