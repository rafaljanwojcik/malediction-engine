"""S421 (owner's decision 2026-12-31): the Hard opponent's Base style on a deck that is NOT the box deck (a Malediction
Stats list, the Male Lab pick, a Deck Workshop ready-made list). The agent is told which list it holds (the handbook's
deck block: its name, cards and source, without the list's advice) and is never told it plays the box deck (the
NOTICE's label). Base stays Base: no game plan, lessons, lookups or community advice. Base on the box deck is what
it was, byte for byte (the same switches, the same handbook arguments, the same label).

    python -m unittest scripts.agent_bridge.tests.test_s421_base_on_a_list
"""

from __future__ import annotations

import io
import json
import os
import sys
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import core as C  # noqa: E402
import mcp_server  # noqa: E402
from test_game_plan import clean_env  # noqa: E402

LIST = "veloma-oct-2026"  # a thundersteps list in community_decks.json (its first)
BASE_LABEL = "Base (AI connector engine: plays the box deck from the board, with our standard instructions)"
# the released Base: every switch off, no deck noted (test_style_setup.OFF)
OFF = {
    "plan": False,
    "lessons": False,
    "lookups": False,
    "community": None,
    "deck": None,
    "tuned": None,
    "sheet": True,
    "drop_lookups": False,
    "content": None,
}
# the handbook arguments of the released Base
OFF_KW = {"plan": False, "lessons": False, "lookups": False, "drop_lookups": False, "community": "off"}


class Env(unittest.TestCase):
    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()
        clean_env()

    def tearDown(self):
        self._env.stop()


def ranked_name(key: str) -> str:
    return next(iter(json.loads(C.RANKED_DECKS_PATH.read_text(encoding="utf-8"))[key]))


class TestBoxDeckUnchanged(Env):
    def test_the_switches_the_handbook_arguments_and_the_label(self):
        for deck in (None, {"kind": "official", "name": "Official"}, {"kind": "custom", "name": "Built counter"}):
            with self.subTest(deck=deck):
                name, sw, known = C.resolve_style("official", "thundersteps", deck)
                self.assertEqual(("official", OFF, True), (name, sw, known))
                self.assertEqual(OFF_KW, C.style_handbook_kw(sw))
        self.assertEqual(BASE_LABEL, C.style_label("official"))
        self.assertEqual(BASE_LABEL, C.STYLE_LABELS["official"])


class TestBaseOnAList(Env):
    def cases(self):
        pick = C.malelab_pick("vorendal")["list"]
        return (
            ("thundersteps", {"kind": "community", "name": LIST}, LIST),
            ("vorendal", {"kind": "malelab", "name": pick}, pick),
            ("thundersteps", {"kind": "ranked", "name": ranked_name("thundersteps")}, ranked_name("thundersteps")),
        )

    def test_the_list_is_noted_and_base_stays_base(self):
        for seeker, deck, want in self.cases():
            with self.subTest(deck=deck):
                name, sw, known = C.resolve_style("official", seeker, deck)
                self.assertEqual(("official", True), (name, known))
                self.assertEqual(
                    {k: OFF[k] for k in OFF if k != "deck"},
                    {k: sw[k] for k in OFF if k != "deck"},
                    "Base: no plan, lessons, lookups or community",
                )
                dk = sw["deck"]
                self.assertEqual((seeker, want), (dk["seeker"], dk["name"]))
                self.assertTrue(dk["cards"])
                self.assertIs(False, dk["advice"], "the list's advice is not Base's")
                kw = C.style_handbook_kw(sw)
                self.assertEqual(want, kw["deck_list"])
                self.assertIs(False, kw["deck_advice"])

    def test_the_handbook_names_the_list_without_its_advice_or_a_plan(self):
        for seeker, deck, want in self.cases():
            with self.subTest(deck=deck):
                sw = C.resolve_style("official", seeker, deck)[1]
                hb = C.handbook_text(seeker, **C.style_handbook_kw(sw))
                self.assertIn("YOUR DECK LIST: " + want, hb)
                self.assertIn("not your Seeker's box deck", hb)
                self.assertNotIn("LIST ADVICE", hb)
                self.assertNotIn("## Your game plan", hb)

    def test_the_label_names_the_list_never_the_box_deck(self):
        for seeker, deck, want in self.cases():
            with self.subTest(deck=deck):
                sw = C.resolve_style("official", seeker, deck)[1]
                label = C.style_label("official", deck=sw["deck"])
                self.assertNotIn("box deck", label)
                self.assertTrue(label.startswith("Base (AI connector engine: plays from the board"), label)
                self.assertIn(want, label)
        # the Strategists' labels are untouched by a deck
        for st in ("mstats", "malelab"):
            self.assertEqual(C.style_label(st), C.style_label(st, deck={"name": LIST, "cards": {"x": 1}}))

    def test_the_notice_names_the_list_and_adds_no_tool(self):
        out = io.StringIO()
        srv = mcp_server.Server(out=out)
        srv.session.apply_style(*C.resolve_style("official", "thundersteps", {"kind": "community", "name": LIST})[:2])
        srv.handle({"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "rules", "arguments": {}}})
        msgs = [json.loads(x) for x in out.getvalue().splitlines() if x.strip()]
        text = msgs[-1]["result"]["content"][0]["text"]
        first = text.split("\n")[0]
        self.assertTrue(first.startswith("NOTICE: the player picked the Base"), first)
        self.assertIn(LIST, first)
        self.assertNotIn("box deck", first)
        self.assertNotIn("new tools", first)
        self.assertFalse(any(m.get("method") == "notifications/tools/list_changed" for m in msgs))


if __name__ == "__main__":
    unittest.main()
