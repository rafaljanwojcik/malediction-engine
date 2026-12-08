"""S224 fix round (Mad Jonru stages 11-12, F5): the connector's side of Expropriate's replay offer and of Jonru's
Mastercraft's mode question -- each rides a generic prompt type and is keyed apart, with its own ASKED line.

    python -m unittest scripts.agent_bridge.tests.test_s224_jonru
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import PROMPT_HELP, prompt_key  # noqa: E402
from test_core import prompt  # noqa: E402

REPLAY = [
    {"code": "1", "label": "Play Healing Light (no echo)", "kind": "choose"},
    {"code": "2", "label": "Decline", "kind": "decline"},
]
MODE = [
    {"code": "1", "label": "Only that ally", "kind": "choose"},
    {"code": "2", "label": 'Also other allies you own within 3" of it', "kind": "choose"},
]


class TestExpropriateAndMastercraftKeys(unittest.TestCase):
    def test_the_replay_offer_has_its_key_and_asked_line(self):
        d = dict(prompt(1, "ability_choice", REPLAY), expropriate=True)
        self.assertEqual(prompt_key(d), "expropriate_replay")
        self.assertIn("EXPROPRIATE", PROMPT_HELP["expropriate_replay"])
        self.assertIn("without spending echo", PROMPT_HELP["expropriate_replay"])
        # control: an unmarked ability_choice keeps the generic key
        self.assertEqual(prompt_key(prompt(1, "ability_choice", REPLAY)), "ability_choice")

    def test_the_mode_question_has_its_key_and_asked_line(self):
        d = dict(prompt(1, "action_select_spell_slot_mode", MODE), mastercraft_mode=True)
        self.assertEqual(prompt_key(d), "mastercraft_mode")
        self.assertIn("JONRU'S MASTERCRAFT", PROMPT_HELP["mastercraft_mode"])
        self.assertIn("mastery", PROMPT_HELP["mastercraft_mode"])
        self.assertEqual(
            prompt_key(prompt(1, "action_select_spell_slot_mode", MODE)), "action_select_spell_slot_mode"
        )

    def test_the_view_marks_both(self):
        src = (HERE.parents[1] / "lua" / "agent_view.lua").read_text(encoding="utf-8")
        self.assertIn('ctx.source == "Expropriate"', src)
        self.assertIn("expropriate = (", src)
        self.assertIn("mastercraft_mode = (", src)


if __name__ == "__main__":
    unittest.main()
