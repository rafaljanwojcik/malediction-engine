"""S267: the connector's halves of the pilots' Griza-game faults (the Lua halves: spec/s267_agent_view_faults_spec.lua).

python -m unittest scripts.agent_bridge.tests.test_s267_faults
"""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import Core, Orders, handbook_text, seeker_key  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402

# the twelve Seekers by the card the seat's view names (lua/cards.lua, data/card_effect_tags.json "decks")
SEEKER_CARDS = {
    "Auric Evenhand": "auric",
    "Griza, Lingering Wound": "griza",
    "In'Gor, the Spiritbound": "ingor",
    "Mad Jonru, Starving Maw": "jonru",
    "Kar-Mamok": "liena",
    "Londriel, Spellwarden": "londriel",
    "Countess Morrida Umberland": "morrida",
    "Nar'Tak Bluebane": "nartak",
    "Polinore, Prime Archivist": "polinore",
    "Sigrith Andravos": "sigrith",
    "Thundersteps": "thundersteps",
    "Vorendal, the Dreadheart": "vorendal",
}


def view(**me):
    v = json.loads(json.dumps(VIEW))
    v["me"] = dict(v["me"], **me)
    return v


class TestSpiritMasterRefusal(unittest.TestCase):
    """B: a skill the Lua side left out (`gated`, with the engine's reason) is refused with that reason; a skill the
    engine refused for want of a target spent nothing (no card 'stays in your hand')."""

    def test_a_gated_skill_step_says_why(self):
        d = menu(1, opts=[{"code": "1", "label": "end activation", "kind": "end"}])
        d["gated"] = [{"label": "skill Spirit Master", "kind": "skill", "reason": 'no Spirit ally within 6"'}]
        core = Core(Fake([d]))
        core.wait_for_turn(1)
        out = core.act(["skill Spirit Master on M3 E9"])
        self.assertIn('skill Spirit Master is not offered now: no Spirit ally within 6" (nothing was sent)', out)
        self.assertNotIn("no option named", out)

    def test_a_refused_skill_spends_nothing(self):
        opts = [
            {"code": "1", "label": "skill Spirit Master", "kind": "skill", "skill": "Spirit Master"},
            {"code": "2", "label": "end activation", "kind": "end"},
        ]

        def refuse(dec, code, value, ad):
            return {"delivered": code, "events": ["No valid targets for Spirit Master"], "next": menu(2, opts=opts)}

        ad = Fake([menu(1, opts=opts), menu(2, opts=opts)], on_answer=refuse)
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["skill Spirit Master!"])
        self.assertIn("(skill Spirit Master was refused: no valid target for it; nothing was spent)", out)
        self.assertNotIn("stays in your hand", out)

    def test_control_a_card_keeps_its_hand_words(self):
        opts = [{"code": "1", "label": "cast Price of Devotion", "kind": "spell", "card": "Price of Devotion"}]

        def refuse(dec, code, value, ad):
            return {"delivered": code, "events": ["No valid targets for Price of Devotion"], "next": menu(2)}

        ad = Fake([menu(1, opts=opts), menu(2)], on_answer=refuse)
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["cast Price of Devotion"])
        self.assertIn("Price of Devotion stays in your hand", out)


class TestLastWailNotGone(unittest.TestCase):
    """D: a unit at 0 health waiting on its Last Wail (the Lua `wail`) is listed as defeated, not GONE."""

    def test_wail_unit_is_listed_not_gone(self):
        ad = Fake([menu(1)])
        core = Core(ad)
        core.wait_for_turn(1)
        v = json.loads(json.dumps(VIEW))
        v["units"][0] = dict(v["units"][0], hp=0, wail=True)
        ad.view_data = v
        lines = core._view_lines(v)
        self.assertIn("DEFEATED (Last Wail pending)", lines["u:M1"])  # S269: no `wail_acting` (an older game side)
        out = core._render(menu(2), False)
        self.assertNotIn("GONE", out)

    def test_the_race_names_the_pending_defeat(self):
        core = Core(Fake([]))
        rc = {
            "me": {"mastery": 0, "need": 40, "claims": [], "defeats": []},
            "opp": {
                "mastery": 3,
                "need": 37,
                "claims": [],
                "defeats": [],
                "pending": "with the pending Last Wail defeat counted: +3 for M1's defeat",
            },
        }
        line = core._race_line(rc, {"mastery": 0}, {"mastery": 0}, 40)
        self.assertIn("enemy 3/40, needs 37 (with the pending Last Wail defeat counted: +3 for M1's defeat)", line)


class TestExplicitStepBeatsOrder(unittest.TestCase):
    """E: the prompt the agent's own explicit step opened (relic Everkeep Reliquary -> everkeep_reliquary) is the
    agent's; a standing order still answers that prompt when the agent did not open it."""

    TRADE = [
        {"code": "1", "label": "trade Everkeep for Fang of the Damned", "kind": "relic", "card": "Fang of the Damned"},
        {"code": "2", "label": "pass", "kind": "pass"},
    ]

    def _menu(self):
        return menu(
            1,
            opts=[
                {"code": "1", "label": "relic everkeep", "kind": "relic", "card": "Everkeep Reliquary"},
                {"code": "2", "label": "end activation", "kind": "end"},
            ],
        )

    def test_the_step_opens_the_prompt_for_the_agent(self):
        ad = Fake([self._menu(), prompt(2, "everkeep_reliquary", self.TRADE)])
        core = Core(ad)
        core.set_orders("decline everkeep_reliquary always!")
        core.wait_for_turn(1)
        out = core.act(["relic everkeep"])
        self.assertIn("DECISION", out)
        self.assertIn("everkeep_reliquary", out)
        self.assertNotIn("STANDING ORDERS DID", out)
        self.assertEqual([a[0] for a in ad.answers], [1])

    def test_control_the_order_answers_a_prompt_the_agent_did_not_open(self):
        ad = Fake([prompt(2, "everkeep_reliquary", self.TRADE), menu(3)])
        core = Core(ad)
        core.set_orders("decline everkeep_reliquary always!")
        out = core.wait_for_turn(1)
        self.assertEqual([a[0] for a in ad.answers], [2])
        self.assertIn("DECISION", out)


class TestRolledDamage(unittest.TestCase):
    """I: the engine's roll line's damage is the ROLLED figure; with the landing figure when this reply knows it."""

    ROLL = "Red (you) Tragedy of Greed vs Umberland Shade — d20=8 + acc=2 = 10 vs def=11 → graze, damage=2"

    def test_phasing_after_it(self):
        core = Core(Fake([]))
        out = core._rolled_damage([self.ROLL, "[Phasing] Umberland Shade prevents the graze damage (2 -> 0)."])
        self.assertIn("→ graze, rolled damage 2, 0 after Phasing", out[0])
        self.assertNotIn("damage=", out[0])

    def test_resistance_of_the_one_unit_with_that_card(self):
        core = Core(Fake([]))
        core.units_now = {"E1": {"id": "E1", "card": "Akhenzan Shieldmage", "skills": "Protection 1, Resistance 1"}}
        line = "Blue (enemy) Raider vs Akhenzan Shieldmage — d20=15 + acc=2 = 17 vs def=12 → hit, damage=4"
        self.assertIn("→ hit, rolled damage 4; Resistance 1 applies", core._rolled_damage([line])[0])

    def test_unknown_landing_is_only_labelled(self):
        core = Core(Fake([]))
        out = core._rolled_damage([self.ROLL])
        self.assertTrue(out[0].endswith("→ graze, rolled damage 2"), out[0])
        # the reaction check still reads the line
        self.assertTrue(core.ATTACK_LINE.search(out[0]))


class TestFacts(unittest.TestCase):
    """J: a quiet point passed after the enemy's step damaged a carrier says so; the relic-dominance game over says
    what it means; K: the first view's DECK LISTS hint says what `deck enemy` counts now."""

    def test_quiet_point_pass_names_the_damaged_carrier(self):
        o = Orders()
        d = prompt(
            1,
            "proactive_swift_window",
            [
                {"code": "1", "label": "cast Somber Surrender (3)", "kind": "swift", "card": "Somber Surrender"},
                {"code": "2", "label": "pass", "kind": "pass"},
            ],
        )
        d["carriers_hit"] = ["M3 (-4)"]
        code, note = o.apply(d)
        self.assertEqual(code, "2")
        self.assertIn("after your carrier was damaged: M3 (-4)", note)  # S269 wording
        self.assertIn("'swift <card> at quiet points' asks you there", note)
        d.pop("carriers_hit")
        self.assertEqual(o.apply(d), ("2", None))

    def test_relic_dominance_is_explained(self):
        core = Core(Fake([]))
        core.seat = "player1"
        t = core._decision_text({"status": "over", "winner": "player1", "reason": "relic_dominance", "round": 6})
        self.assertIn("relic dominance: no husk was left and every equipped relic was on one side's units", t)

    def test_deck_lists_hint(self):
        ad = Fake([menu(1)])
        out = Core(ad).wait_for_turn(1)
        self.assertIn("what is still to come and its piles", out)
        self.assertNotIn("not what is left", out)


class TestSeekerGuide(unittest.TestCase):
    """L: the Seeker's deck guide by its key or its card's full name; a mod game learns the key from the first view."""

    def test_every_seeker_card_name_gives_its_key(self):
        for card, key in SEEKER_CARDS.items():
            self.assertEqual(seeker_key(card), key, card)
            self.assertEqual(seeker_key(card.upper()), key, card)
            self.assertEqual(seeker_key(key), key)
        self.assertEqual(seeker_key("Liena, Who Dreams"), "liena")
        self.assertIsNone(seeker_key("Boneclaw Raider"))
        self.assertIsNone(seeker_key(None))

    def test_handbook_with_a_full_card_name(self):
        hb = handbook_text("Countess Morrida Umberland")
        self.assertIn("## morrida", hb)
        self.assertNotIn("## griza", hb)
        self.assertEqual(hb, handbook_text("morrida"))

    def test_the_first_view_names_the_seeker(self):
        ad = Fake([menu(1)])
        ad.view_data = view(seeker="Countess Morrida Umberland", seeker_key="morrida")
        core = Core(ad)
        core.wait_for_turn(1)
        self.assertEqual(core.my_seeker, "morrida")
        # an older game side without the key: from the card's name
        ad2 = Fake([menu(1)])
        ad2.view_data = view(seeker="Kar-Mamok")
        core2 = Core(ad2)
        core2.wait_for_turn(1)
        self.assertEqual(core2.my_seeker, "liena")

    def test_session_handbook_in_a_mod_game(self):
        from session import Session

        s = Session.__new__(Session)
        s.cfg = dict(me="player2", my_seeker=None)
        s.record_why = False
        core = Core(Fake([menu(1)]))
        core.my_seeker = "morrida"
        s.core = core
        out = s._call("handbook", {})
        self.assertIn("## morrida", out)
        self.assertEqual(s.cfg["my_seeker"], "morrida")


if __name__ == "__main__":
    unittest.main()
