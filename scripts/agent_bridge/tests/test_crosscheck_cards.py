"""scripts/crosscheck_cards.py: the card data cross-check against Herald Helper (Nar'Tak stage 15 fix round).

    python -m unittest scripts.agent_bridge.tests.test_crosscheck_cards

The fixture (fixtures/heraldhelper_rows.json) is 18 rows of their table, as the page held them on 2026-12-08, trimmed
to the fields the script reads. Our side is the real data/card_database.json, so these tests also say that the
data agrees with them on those cards (or that the difference is settled).
"""

from __future__ import annotations

import copy
import io
import json
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
ROOT = HERE.parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import crosscheck_cards as cc  # noqa: E402

ROWS = json.loads((Path(__file__).resolve().parent / "fixtures" / "heraldhelper_rows.json").read_text(encoding="utf-8"))
ALL_OURS = json.loads((ROOT / "data" / "card_database.json").read_text(encoding="utf-8"))["cards"]


def ours_for_rows() -> list[dict]:
    """Our cards that the fixture rows name (through the aliases)."""
    names = {cc.their_key(r["name"]) for r in ROWS}
    return copy.deepcopy([c for c in ALL_OURS if cc.their_key(cc.ALIASES.get(c["name"], c["name"])) in names])


def page(rows: list[dict]) -> str:
    """A page holding `rows` the way theirs does: a JSON stream cut into Next.js push chunks mid-object."""
    blob = (
        '1:["$","div",null,{"cards":'
        + json.dumps(rows, separators=(",", ":"))
        + ',"other":{"id":"x","label":"not a card"}}]'
    )
    cut = len(blob) // 3
    chunks = [blob[:cut], blob[cut : 2 * cut], blob[2 * cut :]]
    body = "".join(f"<script>self.__next_f.push([1,{json.dumps(c)}])</script>" for c in chunks)
    return f"<html><body>{body}</body></html>"


def by_name(cards: list[dict], name: str) -> dict:
    return next(c for c in cards if c["name"] == name)


class TestExtract(unittest.TestCase):
    def test_the_card_objects_come_out_of_the_chunks(self):
        got = cc.extract(page(ROWS))
        self.assertEqual(sorted(r["name"] for r in ROWS), sorted(r["name"] for r in got))
        self.assertEqual(by_name(ROWS, "Striga Hunter"), by_name(got, "Striga Hunter"))


class TestCompare(unittest.TestCase):
    def setUp(self):
        self.ours = ours_for_rows()
        self.assertEqual(len(ROWS), len(self.ours), "every fixture row has a card of ours")

    def run_cc(self, settled=None) -> dict:
        return cc.compare(self.ours, ROWS, settled)

    def fields(self, res: dict, card: str) -> list[str]:
        return [f for c, f, _ in res["unsettled"] if c == card]

    def test_the_data_agrees_with_these_rows(self):
        res = self.run_cc()
        self.assertEqual([], res["unsettled"])
        self.assertEqual([], res["missing_theirs"])
        self.assertEqual([], res["missing_ours"])
        # the two settled ones in the fixture, each with its reason
        self.assertEqual(
            {("Disgraced Kinship", "power_graze"), ("Revalis Penitent", "skill:Noxious Fumes")},
            {(c, f) for c, f, _ in res["settled"]},
        )

    def test_the_printed_values_of_this_fix_round(self):
        # the values before the fix: Striga Hunter's Defense and Health swapped, Thrice Murdered's Speed 9
        st = by_name(self.ours, "Striga Hunter")["stats"]
        st["defense"], st["health"] = 12, 13
        by_name(self.ours, "Thrice Murdered")["stats"]["speed"] = 9
        res = self.run_cc()
        self.assertEqual(["defense", "health"], self.fields(res, "Striga Hunter"))
        self.assertEqual(["speed"], self.fields(res, "Thrice Murdered"))
        self.assertIn(("Thrice Murdered", "speed", "ours 9, theirs 8"), res["unsettled"])

    def test_their_mislabelled_stat_fields(self):
        nt = by_name(self.ours, "Nar'Tak Bluebane")["stats"]
        nt["accuracy"] += 1  # their "move"
        nt["power_hit"] += 1  # their "damage", before the slash
        nt["power_graze"] += 1  # after it
        res = self.run_cc()
        self.assertEqual(["accuracy", "power_hit", "power_graze"], self.fields(res, "Nar'Tak Bluebane"))

    def test_a_dash_is_0_and_a_missing_stat_is_0(self):
        # Nar'Tak's range is absent in ours and "-" in theirs; Primal Totem prints "-" for four stats
        self.assertIsNone(by_name(self.ours, "Nar'Tak Bluebane")["stats"].get("range"))
        self.assertEqual("-", by_name(ROWS, "Primal Totem")["stats"]["engagement"])
        res = self.run_cc()
        self.assertEqual([], self.fields(res, "Nar'Tak Bluebane") + self.fields(res, "Primal Totem"))
        by_name(self.ours, "Primal Totem")["stats"]["speed"] = 3
        self.assertEqual(["speed"], self.fields(self.run_cc(), "Primal Totem"))

    def test_the_cost_and_a_legacys_starting_echo(self):
        by_name(self.ours, "Convoke")["echo_cost"] += 1
        by_name(self.ours, "Andravon")["echo_cost"] = 20
        res = self.run_cc()
        self.assertEqual(["cost"], self.fields(res, "Convoke"))
        self.assertIn(("Andravon", "cost", "ours 20, theirs 25"), res["unsettled"])

    def test_names_match_through_the_aliases_and_curly_apostrophes(self):
        names = {c["name"] for c in self.ours}
        self.assertIn("Disciple of Anush-Vah", names)
        self.assertIn("Muq'Tovor, Bodybreaker", names)
        saved = dict(cc.ALIASES)
        try:
            cc.ALIASES.pop("Disciple of Anush-Vah")
            res = self.run_cc()
        finally:
            cc.ALIASES.clear()
            cc.ALIASES.update(saved)
        self.assertEqual(["Disciple of Anush-Vah"], res["missing_theirs"])
        self.assertEqual(["Anush-Vah Disciple"], res["missing_ours"])

    def test_skills_and_their_levels(self):
        skills = by_name(self.ours, "Nar'Tak Bluebane")["skills"]
        by = {s["name"]: s for s in skills}
        by["Disruptor"]["level"] = 3
        skills.append({"name": "Cleave", "level": 1})
        res = self.run_cc()
        self.assertIn(
            ("Nar'Tak Bluebane", "skill:Disruptor", "skill Disruptor: level ours 3, theirs 4"), res["unsettled"]
        )
        self.assertIn(("Nar'Tak Bluebane", "skill:Cleave", "skill Cleave: not in their text"), res["unsettled"])

    def test_a_stat_skill_reads_plus_n_name(self):
        # Amulet of Vigor: ours Max Health 3, theirs "+3 Max Health"
        self.assertEqual([], self.fields(self.run_cc(), "Amulet of Vigor"))
        by_name(self.ours, "Amulet of Vigor")["skills"][0]["level"] = 4
        self.assertEqual(["skill:Max Health"], self.fields(self.run_cc(), "Amulet of Vigor"))

    def test_text_style_is_not_a_difference_but_a_word_is(self):
        # Corpse Explosion 3 inches / 3", Curse of Lethargy 1 AP / 1AP, Entrap the Mind owner's / owner's (curly),
        # Chaotic Bargain's bullets "-" / a diamond, Triumvirate Liturgy's "(1)" / a diamond, Fang's "This unit gains:"
        res = self.run_cc()
        for card in ("Corpse Explosion", "Curse of Lethargy", "Entrap the Mind", "Chaotic Bargain",
                     "Triumvirate Liturgy", "Fang of the Damned"):  # fmt: skip
            self.assertEqual([], self.fields(res, card), card)
        conv = by_name(self.ours, "Convoke")
        conv["ability_text"] = conv["ability_text"].replace("Reveal it", "Revealt it")
        cb = by_name(self.ours, "Chaotic Bargain")
        cb["ability_text"] = cb["ability_text"].replace("Roll a die", "Rolla die")
        ce = by_name(self.ours, "Corpse Explosion")
        ce["ability_text"] = ce["ability_text"].replace("3 inches", "4 inches")
        res = self.run_cc()
        for card in ("Convoke", "Chaotic Bargain", "Corpse Explosion"):
            self.assertEqual(["text"], self.fields(res, card), card)

    def test_their_icon_is_a_note_not_a_difference(self):
        res = self.run_cc()
        self.assertEqual([], self.fields(res, "Rebounding Throw"))
        self.assertIn(("Rebounding Throw", "their text has an icon here (ours 'power')"), res["notes"])
        # the number beside the icon is still compared
        rt = by_name(self.ours, "Rebounding Throw")
        rt["ability_text"] = rt["ability_text"].replace("+2 POW", "+3 POW")
        self.assertEqual(["text"], self.fields(self.run_cc(), "Rebounding Throw"))

    def test_settled_and_stale_entries(self):
        res = self.run_cc(settled={})
        self.assertEqual(["power_graze"], self.fields(res, "Disgraced Kinship"))
        stale = {("Striga Hunter", "defense"): "a difference that is gone"}
        res = self.run_cc(settled=stale)
        self.assertEqual([("Striga Hunter", "defense")], res["stale"])
        self.assertTrue(cc.failed(res))
        self.assertFalse(cc.failed(self.run_cc()))


class TestCommandLine(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.dir = Path(self.tmp.name)
        self.html = self.dir / "heraldhelper.html"
        self.html.write_text(page(ROWS), encoding="utf-8")
        self.db = self.dir / "card_database.json"

    def run_main(self, *argv: str) -> tuple[int, str]:
        buf = io.StringIO()
        with redirect_stdout(buf):
            code = cc.main(list(argv))
        return code, buf.getvalue()

    def write_db(self, cards: list[dict]) -> None:
        self.db.write_text(json.dumps({"cards": cards}), encoding="utf-8")

    def test_compare_passes_on_agreeing_data_and_fails_on_a_difference(self):
        ours = ours_for_rows()
        self.write_db(ours)
        code, out = self.run_main("compare", "--html", str(self.html), "--db", str(self.db))
        self.assertEqual(0, code, out)
        self.assertIn("No unsettled differences.", out)
        by_name(ours, "Striga Hunter")["stats"]["defense"] = 12
        self.write_db(ours)
        code, out = self.run_main("compare", "--html", str(self.html), "--db", str(self.db))
        self.assertEqual(1, code, out)
        self.assertIn("- Striga Hunter [defense]: ours 12, theirs 13", out)

    def test_compare_without_the_page_says_how_to_get_it(self):
        self.write_db([])
        code, out = self.run_main("compare", "--html", str(self.dir / "none.html"), "--db", str(self.db))
        self.assertEqual(2, code)
        self.assertIn("crosscheck_cards.py fetch", out)

    def test_fetch_writes_the_page_with_a_generic_user_agent(self):
        seen = {}

        class Reply(io.BytesIO):
            def __enter__(self):
                return self

            def __exit__(self, *a):
                return False

        def fake_urlopen(req, timeout=None):
            seen["ua"] = req.get_header("User-agent")
            seen["url"] = req.full_url
            return Reply(b"<html>page</html>")

        saved = cc.urllib.request.urlopen
        cc.urllib.request.urlopen = fake_urlopen
        try:
            out = cc.fetch(self.dir / "cache" / "page.html")
        finally:
            cc.urllib.request.urlopen = saved
        self.assertEqual(b"<html>page</html>", out.read_bytes())
        self.assertEqual(cc.URL, seen["url"])
        self.assertNotIn("@", seen["ua"])


if __name__ == "__main__":
    unittest.main()
