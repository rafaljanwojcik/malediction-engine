"""Nar'Tak stage 15: the seeker-deck tools agree with each other and the terrain tools can add one new seeker.

    python -m unittest scripts.agent_bridge.tests.test_seeker_deck_tools

The connector's seeker list (session.SEEKERS), the harness decks (scripts/bot_match/seeker_decks.lua, written by
scripts/gen_seeker_decks.py from lua/setup.lua's SEEKER_LIST) and the agent's deck guides (data/card_effect_tags.json
`decks`) name the same seekers; the live terrain capture plans each seeker once; the fixture generator's
--keep-existing keeps every other seeker's block word for word.
"""

from __future__ import annotations

import io
import json
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(ROOT / "scripts"))
import capture_terrain_fixture  # noqa: E402
import gen_seeker_decks  # noqa: E402
import gen_terrain_fixture  # noqa: E402
import session  # noqa: E402

FIXTURE = ROOT / "scripts" / "bot_match" / "terrain_fixture.lua"
DECKS_LUA = ROOT / "scripts" / "bot_match" / "seeker_decks.lua"


def harness_keys() -> list[str]:
    keys = []
    for line in DECKS_LUA.read_text(encoding="utf-8").splitlines():
        s = line.strip()
        if line.startswith("    ") and not line.startswith("        ") and s.endswith("= {"):
            keys.append(s.split()[0])
    return keys


def piece(seeker: str, i: int) -> dict:
    return {
        "seeker": seeker,
        "seat": "player1",
        "key": f"terrain_{i}",
        "card_name": "Astarian Pathways",
        "name": "Astarian Pathways",
        "image": f"https://example.invalid/{i}.png",
        "scale": [1.0, 1.0, 1.0],
        "bounds": [3.0, 4.0],
        "probe": {"rotation_y": 359.5, "polygons": [[[-1, -1], [1, -1], [1, 1]]]},
    }


class TestSeekerLists(unittest.TestCase):
    def test_one_list_everywhere(self):
        menu = [s["key"] for s in gen_seeker_decks.read_seeker_list(gen_seeker_decks.SETUP_LUA)]
        self.assertIn("nartak", menu)
        self.assertEqual(menu.index("nartak"), menu.index("ingor") + 1)
        # Mad Jonru stage 13: the twelfth seeker, in the Conclave group after Londriel
        self.assertIn("jonru", menu)
        self.assertEqual(menu.index("jonru"), menu.index("londriel") + 1)
        self.assertEqual(sorted(menu), sorted(harness_keys()))
        self.assertEqual(sorted(menu), list(session.SEEKERS))
        tags = json.loads((ROOT / "data" / "card_effect_tags.json").read_text(encoding="utf-8"))
        self.assertEqual(sorted(menu), sorted(tags["decks"]))
        for key, deck in tags["decks"].items():
            self.assertEqual(32, sum(deck.values()), key)
            for name in deck:
                self.assertIn(name, tags["cards"], f"{key}: {name}")

    def test_the_capture_plans_each_seeker_once(self):
        plan = capture_terrain_fixture.plan(capture_terrain_fixture.PAIRS)
        kept = []
        for red, blue, seats in plan:
            kept += [red if seat == "player1" else blue for seat in seats]
        self.assertEqual(sorted(kept), sorted(harness_keys()))
        self.assertEqual(
            [("nartak", "auric", ("player1",))], capture_terrain_fixture.plan(capture_terrain_fixture.PAIRS, {"nartak"})
        )
        self.assertEqual(
            [("jonru", "vorendal", ("player1",))],
            capture_terrain_fixture.plan(capture_terrain_fixture.PAIRS, {"jonru"}),
        )


class TestTerrainMerge(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.out = Path(self.tmp.name) / "terrain_fixture.lua"
        self.out.write_text(FIXTURE.read_text(encoding="utf-8"), encoding="utf-8", newline="\n")
        self.src = Path(self.tmp.name) / "capture.json"

    def run_gen(self, recs: list[dict], *extra: str) -> None:
        self.src.write_text(json.dumps(recs), encoding="utf-8")
        with redirect_stdout(io.StringIO()):
            gen_terrain_fixture.main([str(self.src), "--out", str(self.out), *extra])

    def test_keep_existing_adds_one_seeker_and_keeps_the_rest_word_for_word(self):
        before = gen_terrain_fixture.existing_blocks(self.out)
        self.assertNotIn("zz_new", before)
        self.run_gen([piece("zz_new", i) for i in range(1, 6)], "--keep-existing")
        after = gen_terrain_fixture.existing_blocks(self.out)
        self.assertEqual(sorted([*before, "zz_new"]), sorted(after))
        for key, lines in before.items():
            self.assertEqual(lines, after[key], key)
        self.assertEqual(5, sum(1 for ln in after["zz_new"] if ln.strip().startswith('key = "terrain_')))
        self.assertIn("probe_rotation_y = -0.5,", "\n".join(after["zz_new"]))

    def header(self) -> str:
        text = self.out.read_text(encoding="utf-8")
        return text[: text.index("return {")]

    def test_keep_existing_keeps_the_seekers_sorted(self):
        self.run_gen([piece("aa_new", i) for i in range(1, 6)], "--keep-existing")
        keys = list(gen_terrain_fixture.existing_blocks(self.out))
        self.assertEqual("aa_new", keys[0])
        self.assertEqual(sorted(keys), keys)
        self.run_gen([piece("zz_new", i) for i in range(1, 6)], "--keep-existing")
        keys = list(gen_terrain_fixture.existing_blocks(self.out))
        self.assertEqual(["aa_new", "zz_new"], [keys[0], keys[-1]])
        self.assertEqual(sorted(keys), keys)

    def test_keep_existing_header_names_what_came_from_where(self):
        self.run_gen([piece("zz_new", i) for i in range(1, 6)], "--keep-existing")
        head = self.header()
        self.assertNotIn("Source: a LIVE TTS capture (capture.json)", head)
        self.assertIn("zz_new from capture.json", head)
        self.assertIn("kept word for word", head)
        self.assertTrue(all(ln.startswith("--") for ln in head.splitlines()), head)

    def test_without_keep_existing_the_source_is_the_whole_file(self):
        self.run_gen([piece("zz_new", i) for i in range(1, 6)])
        self.assertEqual(["zz_new"], list(gen_terrain_fixture.existing_blocks(self.out)))
        self.assertIn("Source: a LIVE TTS capture (capture.json)", self.header())

    def test_two_captures_of_one_seeker_are_refused(self):
        recs = [piece("zz_new", i) for i in range(1, 6)] * 2
        with self.assertRaises(SystemExit):
            self.run_gen(recs, "--keep-existing")


if __name__ == "__main__":
    unittest.main()
