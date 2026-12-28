"""S333 step 11 (pilot reports, planeval11): guide text that misled a pilot.

- F43 (r004 p1): the handbook gave the Everkeep Reliquary order as a bare `decline everkeep_reliquary always`, which
  reads as a plan step; `act` refuses it ("is a standing order, not a plan step"). It is sent with `orders`.
- F44 (r020 p2): Nar'Tak's "Not possible: ... a move and then a charge in one activation" left out the relic Boots of
  Celerity, whose Dash 1 reads "During this unit's activation, it may perform a free move."
- F47 (r010 p1): the community advice on whether to press gave criteria with no deck clock; the handbook's deck race
  says the side whose deck runs out first (or both together while behind or level) is the side that must score.
- F27 (r019): the console's damage line; its test is spec/s333_step11_damage_line_spec.lua (busted).

    python -m unittest test_s333_step11_text      (from scripts/agent_bridge/tests)
"""

from __future__ import annotations

import json
import re
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
ROOT = HERE.parent.parent
sys.path.insert(0, str(HERE))

import core as C  # noqa: E402


def read(name: str) -> str:
    return (HERE / name).read_text(encoding="utf-8")


def nartak_line(text: str) -> str:
    sec = next(p for p in re.split(r"(?m)^(?=## )", text) if p.split("\n", 1)[0].strip() == "## nartak")
    return next(x for x in sec.split("\n") if x.startswith("- Not possible:"))


class TestF43EverkeepOrder(unittest.TestCase):
    def test_the_everkeep_line_names_the_orders_command(self):
        hb = read("HANDBOOK.md")
        line = next(x for x in hb.split("- ") if x.startswith("Everkeep Reliquary's trade prompt"))
        self.assertIn("`orders decline everkeep_reliquary always`", line)

    def test_no_bare_order_form_reads_as_a_step(self):
        for name in ("HANDBOOK.md", "HANDBOOK_COMMUNITY.md"):
            self.assertFalse("(`decline everkeep_reliquary always`)" in read(name), name)

    def test_act_still_refuses_it_with_the_same_command(self):
        # the handbook's form is the one core.py's refusal names (`act` sends nothing and says to use `orders`)
        self.assertIn("f\"'orders {s.rstrip('!').strip()}'", read("core.py"))


class TestF44NartakDash(unittest.TestCase):
    DASH = json.loads((ROOT / "data" / "skill_taxonomy.json").read_text(encoding="utf-8"))["Dash"]["levels"]["1"]

    def test_the_card_texts_quoted(self):
        cards = json.loads((ROOT / "data" / "card_database.json").read_text(encoding="utf-8"))
        rows = cards if isinstance(cards, list) else cards.get("cards", [])
        boots = next(c for c in rows if isinstance(c, dict) and c.get("name") == "Boots of Celerity")
        self.assertEqual(boots.get("card_type"), "relic")
        self.assertIn({"name": "Dash", "level": 1}, boots.get("skills"))
        self.assertEqual(self.DASH, "During this unit's activation, it may perform a free move.")

    def test_both_guides_name_the_relic_and_quote_dash(self):
        for name in ("DECKS_TUNED.md", "DECKS_COMMUNITY.md"):
            line = nartak_line(read(name))
            self.assertIn("Boots of Celerity", line, name)
            self.assertIn(self.DASH, line, name)
            self.assertIn("no card in her deck gives extra AP or a free move", line, name)

    def test_the_two_lines_are_the_same(self):
        # the community section holds every base line verbatim (test_community_mode TestStacking)
        self.assertEqual(nartak_line(read("DECKS_TUNED.md")), nartak_line(read("DECKS_COMMUNITY.md")))


class TestF47DeckClockInPressAdvice(unittest.TestCase):
    def test_the_press_line_names_the_deck_running_out_first(self):
        block, _ = C.community_parts()
        line = next(x for x in block.split("\n- ") if x.startswith("Judge each round whether you must press"))
        line = " ".join(line.split())
        self.assertIn("your deck runs out first", line)
        self.assertIn("behind or level", line)

    def test_the_handbook_deck_race_says_the_same(self):
        hb = read("HANDBOOK.md")
        self.assertIn("If your deck runs out first, or both together while you are behind or level", hb)


if __name__ == "__main__":
    unittest.main()
