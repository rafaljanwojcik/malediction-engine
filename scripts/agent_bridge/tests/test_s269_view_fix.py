"""S269: the connector's halves of the fix round after the S265 / S267 review (the Lua halves:
spec/s269_view_fix_spec.lua).

python -m unittest scripts.agent_bridge.tests.test_s269_view_fix
"""

from __future__ import annotations

import json
import re
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import SEEKER_CARDS, Core, Orders, handbook_text, seeker_key  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402


def swift_window(i, rows):
    d = prompt(
        i,
        "proactive_swift_window",
        [
            {"code": "1", "label": "cast Somber Surrender (3)", "kind": "swift", "card": "Somber Surrender"},
            {"code": "2", "label": "pass", "kind": "pass"},
        ],
    )
    d["carriers_hit"] = rows
    return d


class TestLastWailWords(unittest.TestCase):
    """W (d): an open Last Wail offer is a choice not yet made ("may act once"), for either seat's Spirit."""

    def _flags(self, **row):
        core = Core(Fake([menu(1)]))
        core.wait_for_turn(1)
        v = json.loads(json.dumps(VIEW))
        v["units"][1] = dict(v["units"][1], **row)
        return core._view_lines(v)["u:E1"]

    def test_the_enemys_spirit_may_act_once(self):
        line = self._flags(hp=8, wail=True, wail_acting=False)
        self.assertIn("DEFEATED (Last Wail: it may act once, then it is removed)", line)
        self.assertNotIn("it acts once", line)

    def test_an_older_game_side_says_only_pending(self):
        line = self._flags(hp=0, wail=True)
        self.assertIn("DEFEATED (Last Wail pending)", line)
        self.assertNotIn("may act once", line)

    def test_acting_now(self):
        self.assertIn("Last Wail: acting now", self._flags(hp=0, wail=True, wail_acting=True))


class TestQuietCarrierHits(unittest.TestCase):
    """Q: the Lua record is read without change; the connector names each hit row at one decision only, per game."""

    ROWS = [{"seq": 7, "unit": "M3", "amount": 3, "source": "an attack by E2"}]

    def test_named_once_then_not_at_a_later_window(self):
        o = Orders()
        code, note = o.apply(swift_window(1, self.ROWS))
        self.assertEqual(code, "2")
        self.assertIn("after your carrier was damaged: M3 (-3: an attack by E2)", note)
        self.assertNotIn("the enemy's step", note)
        # the same decision read again (the console rebuilds its view on every poll): the same note
        self.assertEqual(o.apply(swift_window(1, self.ROWS))[1], note)
        # a later quiet window, the same rows (the mirror never writes a read mark back): nothing new
        self.assertEqual(o.apply(swift_window(2, self.ROWS)), ("2", None))
        # a new hit: only it
        rows2 = self.ROWS + [{"seq": 9, "unit": "M3", "amount": 3}]
        self.assertIn("M3 (-3)", o.apply(swift_window(3, rows2))[1])

    def test_self_inflicted_damage_is_not_the_enemys_step(self):
        o = Orders()
        note = o.apply(swift_window(1, [{"seq": 1, "unit": "M3", "amount": 3}]))[1]
        self.assertIn("after your carrier was damaged: M3 (-3)", note)
        self.assertNotIn("enemy", note)

    def test_a_restarted_record_is_named_again(self):
        """A reload of the game side restarts the record's numbers: a new hit with an old number is still named."""
        o = Orders()
        o.apply(swift_window(1, [{"seq": 5, "unit": "M3", "amount": 3, "source": "a spell"}]))
        note = o.apply(swift_window(2, [{"seq": 1, "unit": "M4", "amount": 2}]))[1]
        self.assertIn("M4 (-2)", str(note))
        # and a number seen before, restarted, on the same unit and amount in the same round
        o2 = Orders()
        o2.apply(swift_window(1, [{"seq": 1, "unit": "M3", "amount": 3}, {"seq": 2, "unit": "M3", "amount": 1}]))
        note2 = o2.apply(swift_window(2, [{"seq": 1, "unit": "M3", "amount": 3}]))[1]
        self.assertIn("M3 (-3)", str(note2))

    def test_a_restart_past_the_old_numbers_is_named_whole(self):
        """After a reload, more hits than before came before the first window (no number went backwards): each row is
        known by its own facts, so none is dropped as already named."""
        o = Orders()
        o.apply(swift_window(1, [{"seq": i, "unit": "M3", "amount": 1} for i in range(1, 6)]))
        note = o.apply(swift_window(2, [{"seq": i, "unit": "M4", "amount": 2} for i in range(1, 7)]))[1]
        self.assertIn("M4 (-12)", str(note))

    def test_a_new_game_forgets_what_was_named(self):
        core = Core(Fake([]))
        core.orders.apply(swift_window(1, self.ROWS))
        self.assertTrue(core.orders.hit_reported)
        core._new_game()
        self.assertEqual(core.orders.hit_reported, {})


class TestRolledDamage(unittest.TestCase):
    """I (S269): no computed final figure the engine did not produce."""

    def test_resistance_named_not_computed(self):
        core = Core(Fake([]))
        core.units_now = {"E1": {"id": "E1", "card": "Akhenzan Shieldmage", "skills": "Protection 1, Resistance 1"}}
        line = "Blue (enemy) Raider vs Akhenzan Shieldmage — d20=15 + acc=2 = 17 vs def=12 → hit, damage=4"
        out = core._rolled_damage([line])[0]
        self.assertIn("→ hit, rolled damage 4; Resistance 1 applies", out)
        self.assertNotIn("after Resistance", out)
        self.assertIsNone(re.search(r"\b3\b", out.split("damage 4")[1]), out)


class TestStepCardLifetime(unittest.TestCase):
    """E (S269): the explicit step's card does not outlive its act; the item kind is `equip`."""

    TRADE = [
        {"code": "1", "label": "trade Everkeep for Fang of the Damned", "kind": "relic", "card": "Fang of the Damned"},
        {"code": "2", "label": "pass", "kind": "pass"},
    ]
    RELIC = [
        {"code": "1", "label": "relic everkeep", "kind": "relic", "card": "Everkeep Reliquary"},
        {"code": "2", "label": "end activation", "kind": "end"},
    ]

    def test_a_later_prompt_about_the_same_card_is_the_orders(self):
        def reply(dec, code, value, ad):
            if dec and dec.get("id") == 1:
                return {"delivered": code, "events": [], "next": {"status": "waiting", "who": "opponent"}}
            return None

        ad = Fake([menu(1, opts=self.RELIC), prompt(3, "everkeep_reliquary", self.TRADE), menu(4)], on_answer=reply)
        core = Core(ad)
        core.set_orders("decline everkeep_reliquary always!")
        core.wait_for_turn(1)
        core.act(["relic everkeep"])
        out = core.wait_for_turn(1)
        self.assertEqual([a[0] for a in ad.answers], [1, 3], out)

    def test_the_steps_own_prompt_stays_the_agents_after_the_act(self):
        ad = Fake([menu(1, opts=self.RELIC), prompt(2, "everkeep_reliquary", self.TRADE)])
        core = Core(ad)
        core.set_orders("decline everkeep_reliquary always!")
        core.wait_for_turn(1)
        out = core.act(["relic everkeep"])
        self.assertIn("everkeep_reliquary", out)
        core.wait_for_turn(1)  # the same prompt read again
        self.assertEqual([a[0] for a in ad.answers], [1])

    def test_after_the_act_only_its_own_stop_is_the_agents(self):
        """The act stopped at the step's own prompt; that prompt was then taken elsewhere (a timeout's bot) and a NEW
        prompt about the same card comes: the standing order answers it."""
        ad = Fake([menu(1, opts=self.RELIC), prompt(2, "everkeep_reliquary", self.TRADE)])
        core = Core(ad)
        core.set_orders("decline everkeep_reliquary always!")
        core.wait_for_turn(1)
        core.act(["relic everkeep"])
        ad.queue = [prompt(5, "everkeep_reliquary", self.TRADE), menu(6)]
        core.wait_for_turn(1)
        self.assertEqual([a[0] for a in ad.answers], [1, 5])

    def test_an_equip_step_names_its_card(self):
        d = menu(1, opts=[{"code": "1", "label": "equip Fang of the Damned on M2", "kind": "equip", "card": FANG}])
        core = Core(Fake([d]))
        core._deliver(d, "1", None)
        self.assertEqual(core._step_card, "fang_of_the_damned")


FANG = "Fang of the Damned"


class TestSeekerNames(unittest.TestCase):
    """L (S269): short names; one Seeker table in three places; a second mod game gets its own guide."""

    def test_short_names(self):
        for typed, key in [
            ("In'Gor", "ingor"),
            ("ingor", "ingor"),
            ("Mad Jonru", "jonru"),
            ("jonru", "jonru"),
            ("Nar'Tak", "nartak"),
            ("NarTak", "nartak"),
            ("morrida", "morrida"),
            ("Countess Morrida", "morrida"),
            ("Kar-Mamok", "liena"),
            ("vorendal", "vorendal"),
            ("Polinore", "polinore"),
        ]:
            self.assertEqual(seeker_key(typed), key, typed)
        self.assertIsNone(seeker_key("the"))
        self.assertIsNone(seeker_key("will"))

    def test_handbook_never_two_sections(self):
        hb = handbook_text("Nar'Tak")
        self.assertIn("## nartak", hb)
        self.assertEqual(hb.count("\n## "), 1 + handbook_text("").count("\n## "), "one section only")
        base = handbook_text("")
        self.assertEqual(handbook_text("n"), base, "a stray letter matches no section")

    def test_the_tables_agree(self):
        lua = (ROOT / "lua" / "agent_view.lua").read_text(encoding="utf-8")
        block = re.search(r"AB\.SEEKER_KEYS = \{(.*?)\n    \}", lua, re.S).group(1)
        lua_map = dict(re.findall(r'\["([^"]+)"\] = "(\w+)"', block))
        self.assertEqual(lua_map, SEEKER_CARDS)
        setup = (ROOT / "lua" / "setup.lua").read_text(encoding="utf-8")
        block = re.search(r"local SEEKER_LIST = \{(.*?)\n\}", setup, re.S).group(1)
        rows = re.findall(r'key = "(\w+)", name = "([^"]+)"', block)
        self.assertEqual(len(rows), 12)
        self.assertEqual({k for k, _ in rows}, set(SEEKER_CARDS.values()))
        for key, name in rows:
            self.assertEqual(seeker_key(name), key, name)

    def test_a_second_mod_game_gets_its_own_seeker(self):
        from session import Session

        s = Session.__new__(Session)
        s.cfg = dict(me="player1", my_seeker=None, mod_port=8765)
        s.record_why = False
        core = Core(Fake([menu(1)]))
        s.core = core
        core.my_seeker = "morrida"
        s._note_seeker()
        core.my_seeker = "griza"
        s._note_seeker()
        self.assertEqual(s.cfg["my_seeker"], "griza")
        # a console game keeps its start_game Seeker
        s2 = Session.__new__(Session)
        s2.cfg = dict(me="player1", my_seeker="sigrith")
        s2.core = core
        s2._note_seeker()
        self.assertEqual(s2.cfg["my_seeker"], "sigrith")


if __name__ == "__main__":
    unittest.main()
