"""S343 step 12 join: what fell between the Lua fix (S341) and the core fix (S342) of TRIAGE12.md.

- R3 (g000p2 / g002p1 / g003p2): BEST SHOTS and GAINS rows carry the Lua row's `free_hits`, `falls_first` and
  `kill_if_stands` (AB.shot_rows); core printed a `survive` field the Lua side never sends, and GAINS printed none.
- R44 (r008p1): a second `plan game` replaced the whole plan while the texts read as a merge.

    python -m unittest test_s343_step12_join      (from scripts/agent_bridge/tests)
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import game_plan as gp  # noqa: E402
from core import Core  # noqa: E402

# a BEST SHOTS / GAINS row as AB.shot_rows sends it (g002p1: the 1-hp Fleshgrafter engaged with Thundersteps)
ROW = {"unit": "M2", "target": "E1", "kind": "ranged", "n": 1, "via": "now", "hit": 55, "mean": 3.1, "kill": 4,
       "worth": 18, "ev": 0.7, "free_hits": ["E1"], "falls_first": 85, "kill_if_stands": 27}  # fmt: skip


class TestR3FreeHitsOnShotRows(unittest.TestCase):
    def test_best_shots_prints_the_lua_fields(self):
        out = Core._shot_texts({"shots": [dict(ROW)]})[0]
        self.assertIn("[free hits before it attacks: E1; they defeat M2 first 85%; kill 27% if it stands; the kill % "
                      "above counts that]", out)  # fmt: skip

    def test_gains_prints_them_too(self):
        out = Core._gains_line([dict(ROW)], [])
        self.assertIn("free hits before it attacks: E1; they defeat M2 first 85%; kill 27% if it stands", out)

    def test_hits_that_cannot_defeat_it(self):
        row = {k: v for k, v in ROW.items() if k not in ("falls_first", "kill_if_stands")}
        out = Core._shot_texts({"shots": [row]})[0]
        self.assertIn("[free hits before it attacks: E1; they cannot defeat M2 first]", out)
        self.assertNotIn("first 85%", out)

    def test_control_a_row_with_no_free_hits(self):
        row = {k: v for k, v in ROW.items() if k not in ("free_hits", "falls_first", "kill_if_stands")}
        self.assertNotIn("free hits", Core._shot_texts({"shots": [row]})[0])
        self.assertNotIn("free hits", Core._gains_line([row], []))


WIN = "win: husk_1 and husk_2 with M1 by R3"


class TestR44SecondPlanGameReplaces(unittest.TestCase):
    def test_a_second_plan_game_says_it_replaced_the_first(self):
        b = gp.PlanBook()
        ok1, r1 = b.write_game(WIN, None, 1, 5)
        self.assertTrue(ok1, r1)
        self.assertNotIn("replaced", r1)
        ok2, r2 = b.write_game("win: husk_3 with M2 by R4", None, 2, 9)
        self.assertTrue(ok2, r2)
        self.assertIn("it replaced your earlier game plan whole", r2)
        self.assertIn("plan amend <field>: <text> changes one field", r2)

    def test_the_start_line_says_so(self):
        seed = {"fields": {"role": "x"}}
        head = gp.game_start_lines(seed)[0]
        self.assertIn("a second `plan game` replaces your whole plan", head)
        head2 = gp.game_start_lines({"fields": None})[0]
        self.assertIn("a second `plan game` replaces your whole plan", head2)


if __name__ == "__main__":
    unittest.main()
