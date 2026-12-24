"""S225 fix round: every combo note's "Card (cost, type)" bracket agrees with the card data the connector loads.

decks.COMBOS names cards with their echo cost and sometimes their type in brackets right after the name:
"Lobotomy (3, swift)", "Feral Gauntlets (2)", "Malwat Cauldron (legacy, 20 echo)", "Storm's Eye (legacy)". Each such
bracket is checked against data/card_database.json (decks.DB). DECKS.md is pinned to COMBOS by test_r13.

Brackets after a card name that are not a cost or a type are skipped, and counted, so a format change shows:
"Warana (+2)", "Break the Striga (+X, ...)", "Hunter's Scenthound (Spotter)", "Answer the Call (2 + the unit's cost)".

    python -m unittest discover -s scripts/agent_bridge/tests -p "test_s225_combo_costs.py"
"""

from __future__ import annotations

import re
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
import decks  # noqa: E402

TYPES = "swift|channel|legacy|unit|attachment|relic|seeker|terrain"
NAMED = re.compile(
    r"(?<![\w'])(" + "|".join(re.escape(n) for n in sorted(decks.DB, key=len, reverse=True)) + r") \(([^)]*)\)"
)
# "3", "3, swift", "3; X = ...", "2: 2 damage", "3, swift: hurt ..."
COST_FIRST = re.compile(rf"^(\d+)(?:, ({TYPES}))?(?=$|[,;:])")
# "legacy", "legacy, 20 echo", "swift: +1 POW ..."
TYPE_FIRST = re.compile(rf"^({TYPES})(?:, (\d+) echo)?(?=$|[,;:])")


def parse(inner: str) -> tuple[int | None, str | None] | None:
    m = COST_FIRST.match(inner)
    if m:
        return int(m.group(1)), m.group(2)
    m = TYPE_FIRST.match(inner)
    if m:
        return (int(m.group(2)) if m.group(2) else None), m.group(1)
    return None


def checked_notes(combos: dict) -> tuple[list, list, list]:
    """(checked, wrong, skipped): each entry (seeker, card, bracket text)."""
    checked, wrong, skipped = [], [], []
    for seeker, notes in combos.items():
        for note in notes:
            for m in NAMED.finditer(note):
                name, inner = m.group(1), m.group(2)
                got = parse(inner)
                if got is None:
                    skipped.append((seeker, name, inner))
                    continue
                cost, typ = got
                card = decks.DB[name]
                bad = (cost is not None and cost != card.get("echo_cost")) or (
                    typ is not None and typ != card.get("card_type")
                )
                (wrong if bad else checked).append((seeker, name, inner, card.get("echo_cost"), card.get("card_type")))
    return checked, wrong, skipped


class TestComboCostsMatchCardData(unittest.TestCase):
    def test_every_bracketed_cost_and_type_matches_the_card_database(self):
        checked, wrong, _ = checked_notes(decks.COMBOS)
        self.assertEqual(wrong, [], "combo note disagrees with data/card_database.json (cost, type)")
        # every deck with notes has at least one checked bracket, the parse did not silently match nothing
        self.assertEqual({s for s, *_ in checked}, set(decks.COMBOS))
        self.assertGreaterEqual(len(checked), 45)

    def test_jonru_brackets_are_all_checked(self):
        checked, _, skipped = checked_notes({"jonru": decks.COMBOS["jonru"]})
        self.assertEqual(skipped, [])
        names = {c for _, c, *_ in checked}
        # S292 fix round (the 3,500-character section): the notes' filler "Lobotomy (3, swift), Chimer Improvement (3,
        # swift) and Body Harvest (2, swift) are above" went; those three are the guide's Key cards, whose cost and
        # type are printed from the card data itself
        dk = (Path(decks.__file__).parent / "DECKS.md").read_text(encoding="utf-8")
        jonru = dk.split("## jonru\n", 1)[1].split("\n## ", 1)[0]
        for card in ("Lobotomy", "Body Harvest", "Chimer Improvement"):
            c = decks.DB[card]
            self.assertIn(f"- {card} (x", jonru)
            self.assertIn(
                f", {c['card_type']}, cost {c['echo_cost']}): ", jonru.split(f"- {card} (x", 1)[1].split("\n")[0]
            )
        for card in (
            "Expropriate",
            "Whispers from the Epitaph",
            "Jonru's Mastercraft",
            "Preserved Atrocity",
            "Malwat Cauldron",
        ):
            self.assertIn(card, names)

    def test_a_wrong_cost_or_type_is_caught(self):
        # the review's mutation: Lobotomy is 3 echo in the data
        _, wrong, _ = checked_notes({"jonru": ["Lobotomy (2, swift): ..."]})
        self.assertEqual([w[1] for w in wrong], ["Lobotomy"])
        _, wrong, _ = checked_notes({"jonru": ["Lobotomy (3, channel): ..."]})
        self.assertEqual([w[1] for w in wrong], ["Lobotomy"])
        _, wrong, _ = checked_notes({"jonru": ["Malwat Cauldron (legacy, 25 echo) ..."]})
        self.assertEqual([w[1] for w in wrong], ["Malwat Cauldron"])

    def test_the_skipped_brackets_are_the_known_free_text_ones(self):
        _, _, skipped = checked_notes(decks.COMBOS)
        self.assertEqual(
            sorted((s, c) for s, c, _ in skipped),
            [
                ("nartak", "Break the Striga"),
                ("nartak", "Hunter's Scenthound"),
                ("nartak", "Warana"),
                ("sigrith", "Answer the Call"),
            ],
        )


if __name__ == "__main__":
    unittest.main()
