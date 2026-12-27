"""S292 ring fix, TEXT stage: HANDBOOK.md / DECKS.md sizes, the live-only markers and the corrected facts.

The handbook reply (HANDBOOK.md + one DECKS.md section + plan help) must fit the 30,000-character tool cap (EH.md H1).
The text half: no DECKS.md section over 3,500 characters; HANDBOOK.md without its live-only sections kept at or under
its measured size (a ratchet: lower it when the text shrinks).
"""

from __future__ import annotations

import re
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))

HANDBOOK = (HERE / "HANDBOOK.md").read_text(encoding="utf-8")
DECKS_MD = (HERE / "DECKS.md").read_text(encoding="utf-8")
MARK = "<!-- live-only -->"


def sections(text: str) -> list[str]:
    return [p for p in re.split(r"(?m)^(?=## )", text) if p.startswith("## ")]


def flat(text: str) -> str:
    return " ".join(text.split())


class TestSizes(unittest.TestCase):
    def test_every_deck_section_within_4000(self):
        # S344 (the owner, 2026-12-27: no squeezing text to a size limit): 3,500 -> 4,000 for the Jonru deck clock
        # line (step 12 R27, 3,886 with it); the handbook reply's own cap (test_s292_fixround.test_sizes) still holds
        for p in sections(DECKS_MD):
            self.assertLessEqual(len(p), 4000, p.split("\n", 1)[0])

    def test_handbook_without_live_only_sections(self):
        kept = "".join(p for p in re.split(r"(?m)^(?=## )", HANDBOOK) if MARK not in p.split("\n")[1:2])
        self.assertLessEqual(len(kept), 25900)


class TestLiveOnlyMarkers(unittest.TestCase):
    def test_marker_on_the_line_after_its_heading(self):
        marked = [p.split("\n", 1)[0] for p in sections(HANDBOOK) if p.split("\n")[1] == MARK]
        self.assertEqual(marked, ["## Live TTS games", "## Playing a human opponent"])
        self.assertEqual(HANDBOOK.count(MARK), 2)


class TestFacts(unittest.TestCase):
    def test_handbook_corrections(self):
        hb = flat(HANDBOOK)
        self.assertNotIn("on a wounded unit", hb)  # Protection has no such condition
        self.assertNotIn("Listed points are true", hb)
        for s in (
            "makes ONE move",  # `move toward` is one move (core.py: legs only with `all`)
            "`move toward ... all` spends every move left",
            "Only a refreshed unit can, and it spends its activation this round",  # Persist
            "decline it and Price of Devotion can be offered next",
            "its number is your starting echo, not a price",  # rules 2.2
            "No attack misses: a roll under DEF is a graze",
            "never follows a paid move",
            "Divine Retribution needs a FULL prevention",
            "Clumsy units and carriers cannot claim but still deny",
            "`swap attachments`",
            "relic dominance",
        ):
            self.assertIn(s, hb, s)

    def test_decks_corrections(self):
        self.assertNotIn("(x1, legacy, cost", DECKS_MD)
        self.assertNotIn("legacy, 20 echo", DECKS_MD)
        liena = DECKS_MD.split("## liena\n", 1)[1].split("\n## ", 1)[0]
        self.assertIn("Seeker: **Kar-Mamok**", liena)
        self.assertIn("Legacy: **Liena, Who Dreams** (always active; starting echo 20)", liena)
        ingor = flat(DECKS_MD.split("## ingor\n", 1)[1].split("\n## ", 1)[0])
        self.assertIn("If the Boar was NOT the active unit, Ravenous Swarm then gains Quicken", ingor)
        vorendal = flat(DECKS_MD.split("## vorendal\n", 1)[1].split("\n## ", 1)[0])
        self.assertIn("lets ONE non-Seeker Fallen ally", vorendal)
        self.assertIn("Persist, Vorendal too", vorendal)


if __name__ == "__main__":
    unittest.main()
