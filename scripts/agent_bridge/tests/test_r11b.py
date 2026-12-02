"""Agent bridge round 11, the core.py half the Lua round left owed (docs/dev/agent_bridge.md "Round 11", "Owed by
core.py"; the fix round 11b): the AFTER line at a pre-damage window, the husk stop before an 'end', the attack
declared mid-attack, stable staged numbers, and an 'activate <unit>' step whose menu is another unit's.

    python -m unittest scripts/agent_bridge/tests/test_r11b.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import Core, handbook_text  # noqa: E402
from test_core import Fake, menu, prompt  # noqa: E402


def select(i, *units):
    return prompt(
        i, "action_select_unit", [{"code": str(k + 1), "label": f"activate {u}"} for k, u in enumerate(units)]
    )


class TestPreDamageAfterLine(unittest.TestCase):
    """B1: at the damage_about_to_be_dealt window the hit has not landed: an unchanged hp is not the outcome."""

    def _window(self, pre):
        d = prompt(
            1,
            "swift_reaction",
            [{"code": "1", "label": "cast Ward of Valcaris"}, {"code": "2", "label": "decline", "kind": "decline"}],
        )
        d["stakes"] = {"unit": "M1", "mine": True, "hp": 10, "damage": 5, "lethal": False}
        if pre:
            d["stakes"].update(pre_damage=True, pending=5)
        return d

    def test_pre_damage_window_says_the_damage_is_not_applied_yet(self):
        ad = Fake([self._window(True), menu(2)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["decline"])
        self.assertIn("AFTER YOUR swift_reaction ANSWER: M1 hp 10 -> 10 (damage not applied yet: it lands after", out)
        self.assertNotIn("(unchanged)", out)

    def test_other_windows_still_say_unchanged(self):
        ad = Fake([self._window(False), menu(2)])
        core = Core(ad)
        core.wait_for_turn(1)
        self.assertIn("M1 hp 10 -> 10 (unchanged)", core.act(["decline"]))


class TestHuskStopBeforeEnd(unittest.TestCase):
    """B2: 'move toward husk_N' then 'end' at a menu whose husk_short says one more move reaches its claim range."""

    TEXT = 'M1 has 1 AP; husk_3 is 2.6" away: one more move reaches claim range'

    def _menus(self, husk="husk_3"):
        m2 = menu(2, ap=1)
        m2["husk_short"] = [{"husk": husk, "unit": "M1", "ap": 1, "rim": 2.6, "moves": 1, "text": self.TEXT}]
        return [menu(1), m2, select(3, "M2")]

    def _ad(self, husk="husk_3"):
        ad = Fake(self._menus(husk))
        ad.query_reply["toward"] = {"x": 5.0, "z": 5.0, "moved": 6.0, "left": 2.6}
        return ad

    def _query(self, ad):
        def query(op, **kw):
            ad.queries.append((op, kw))
            return dict(ad.query_reply.get(op) or {})

        ad.query = query

    def test_end_after_the_move_toward_the_husk_stops(self):
        ad = self._ad()
        self._query(ad)
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["move toward husk_3", "end"])
        self.assertIn("STOPPED before step 2: " + self.TEXT, out)
        self.assertIn("'end!'", out)
        self.assertEqual([a[0] for a in ad.answers], [1], out)

    def test_end_bang_overrides_it(self):
        ad = self._ad()
        self._query(ad)
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["move toward husk_3", "end!"])
        self.assertNotIn("STOPPED", out)
        self.assertEqual([a[0] for a in ad.answers], [1, 2], out)

    def test_end_all_stops_too(self):
        ad = self._ad()
        self._query(ad)
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["move toward husk_3", "end all"])
        self.assertIn("STOPPED before step 2: " + self.TEXT, out)
        self.assertEqual([a[0] for a in ad.answers], [1], out)

    def test_another_husk_short_of_reach_stops_too(self):
        # amended in round 16 (review13c G5): the stop is read from the menu state, whichever husk the move went for
        ad = self._ad(husk="husk_1")
        self._query(ad)
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["move toward husk_3", "end"])
        self.assertIn("STOPPED before step 2: M1 has", out)
        self.assertEqual([a[0] for a in ad.answers], [1], out)


class TestAttackDeclared(unittest.TestCase):
    """B2: a reply whose decision is raised inside an attack (mid_attack) is not 'plan done'."""

    def test_mid_attack_reply_says_the_attack_resolves_after_the_answer(self):
        trade = prompt(2, "everkeep_reliquary", [{"code": "1", "label": "trade"}, {"code": "2", "label": "decline"}])
        trade["mid_attack"] = True
        ad = Fake([menu(1), trade])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["attack E1"])
        self.assertIn("attack declared; it resolves after this answer", out)
        self.assertNotIn("plan done", out)


class TestStagedNumbers(unittest.TestCase):
    """B3: '(staged N)' names the entry's own number (`no`, kept until placed), and the answer sends its index."""

    def _prompt(self):
        opts = [{"code": "1", "label": "done", "kind": "answer"}]
        pr = prompt(1, "deploy_place", opts)
        # the first Knight was placed: the second keeps its number 2, now at index 1
        pr["staged"] = [{"idx": 1, "card": "Knight", "no": 2}, {"idx": 2, "card": "Knight", "no": 3}]
        pr["staged_idx"] = 1
        return pr

    def test_staged_number_is_matched_against_no_and_sends_idx(self):
        ad = Fake([self._prompt(), menu(2)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["place Knight (staged 3) 3,4"])
        self.assertEqual(ad.answers[0][1:], (None, {"staged_idx": 2, "position": [3.0, 4.0]}), out)

    def test_a_number_no_entry_has_is_not_staged(self):
        ad = Fake([self._prompt(), menu(2)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["place Knight (staged 1) 3,4"])
        self.assertEqual(ad.answers, [])
        self.assertIn("is not staged now", out)

    def test_without_no_the_index_is_the_number(self):
        pr = self._prompt()
        for st in pr["staged"]:
            st.pop("no")
        ad = Fake([pr, menu(2)])
        core = Core(ad)
        core.wait_for_turn(1)
        core.act(["place Knight (staged 2) 3,4"])
        self.assertEqual(ad.answers[0][1:], (None, {"staged_idx": 2, "position": [3.0, 4.0]}))


class TestActivateNamesTheUnit(unittest.TestCase):
    """B4: the menu right after 'activate M5' is M6's (the engine moved on): M5's steps are never played by M6."""

    def test_another_units_menu_stops_the_plan(self):
        ad = Fake([select(1, "M5", "M6"), menu(2, unit="M6"), menu(3, unit="M6", ap=1)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["activate M5", "move 1,2", "end"])
        self.assertIn("STOPPED before step 2: M5's activation ended; M6 is up now", out)
        self.assertEqual([a[0] for a in ad.answers], [1], out)

    def test_the_named_units_menu_goes_on(self):
        ad = Fake([select(1, "M5", "M6"), menu(2, unit="M5"), menu(3, unit="M5", ap=1)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["activate M5", "move 1,2", "end"])
        self.assertIn("plan done", out)
        self.assertEqual([a[0] for a in ad.answers], [1, 2, 3], out)


class TestHandbookRound11b(unittest.TestCase):
    def test_the_lines(self):
        hb = handbook_text()
        self.assertIn("one more move would reach a husk's claim range", hb)
        self.assertIn("`end!`", hb)
        self.assertIn("attack declared; it resolves after this answer", hb)


if __name__ == "__main__":
    unittest.main()
