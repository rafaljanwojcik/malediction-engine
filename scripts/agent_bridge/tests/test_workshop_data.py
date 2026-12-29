"""The Deck Workshop's data (scripts/gen_workshop_data.py -> lua/data/workshop_data.lua): the Seeker sigil table
(data/seeker_sigils.json) against every shipped list, the effect classes and card tags frozen from threats.py, the
counter rules (scripts/agent_bridge/COUNTER_RULES.json), the list scores parsed from the source credits, and the
generated file being up to date.

    python -m unittest scripts.agent_bridge.tests.test_workshop_data
"""

from __future__ import annotations

import json
import subprocess
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(ROOT / "scripts"))
import gen_workshop_data as G  # noqa: E402
import mine_lessons as ML  # noqa: E402
import threats as T  # noqa: E402

SEEKERS = [
    "sigrith",
    "auric",
    "thundersteps",
    "ingor",
    "nartak",
    "vorendal",
    "morrida",
    "polinore",
    "londriel",
    "jonru",
    "griza",
    "liena",
]


def shipped_lists() -> list[tuple[str, str, dict]]:
    """[(seeker, label, deck cards)] for every box, community and ranked list the mod ships."""
    db = G.load_card_db()
    boxes = json.loads((ROOT / "data" / "card_effect_tags.json").read_text(encoding="utf-8"))["decks"]
    out = []
    for key, box in boxes.items():
        deck = {n: c for n, c in box.items() if db[n]["card_type"] not in ("seeker", "legacy")}
        out.append((key, f"box {key}", deck))
    for kind, path in (("community", G.COMMUNITY_JSON), ("ranked", G.RANKED_JSON)):
        data = json.loads(path.read_text(encoding="utf-8"))
        for key, lists in data.items():
            if key.startswith("_"):
                continue
            for name, entry in lists.items():
                out.append((key, f"{kind} {key}/{name}", entry["cards"]))
    return out


class SigilTable(unittest.TestCase):
    def setUp(self):
        self.sigils = G.load_sigils()
        self.db = G.load_card_db()

    def test_twelve_seekers_with_known_factions(self):
        self.assertEqual(sorted(SEEKERS), sorted(self.sigils))
        factions = {r.get("faction") for r in self.db.values() if r.get("faction")}
        for key, sig in self.sigils.items():
            self.assertTrue(1 <= len(sig) <= 2, key)
            self.assertTrue(set(sig) <= factions, (key, sig))

    def test_every_shipped_list_passes_the_sigil_rule(self):
        lists = shipped_lists()
        self.assertGreaterEqual(len(lists), 30)
        bad = []
        for key, label, cards in lists:
            bad += G.sigil_violations(cards, self.sigils[key], self.db, label)
        self.assertEqual([], bad)

    def test_the_rule_refuses_an_off_sigil_card_and_allows_a_factionless_one(self):
        # Twin Flames is Conclave; Great Shield has no faction (GR s18: factionless goes in any deck)
        self.assertEqual("Conclave of the Spheres", self.db["Twin Flames"]["faction"])
        self.assertIsNone(self.db["Great Shield"].get("faction"))
        bad = G.sigil_violations({"Twin Flames": 2, "Great Shield": 1}, self.sigils["sigrith"], self.db, "t")
        self.assertEqual(1, len(bad))
        self.assertIn("Twin Flames", bad[0])
        self.assertEqual([], G.sigil_violations({"Twin Flames": 2}, self.sigils["londriel"], self.db, "t"))

    def test_auric_is_the_text_case(self):
        self.assertEqual(["Order of the Shattered Throne", "Primal Blood"], self.sigils["auric"])

    def test_a_card_bearing_two_sigils_needs_both(self):
        # fix round: the printed Jonru's Collector bears Conclave and Legion (docs/decisions.md), the card data one
        both = ["Conclave of the Spheres", "Legion of the Fallen"]
        self.assertEqual({"Jonru's Collector": both}, G.load_card_sigils())
        self.assertEqual(both, G.card_sigils_of("Jonru's Collector", self.db))
        self.assertEqual(["Conclave of the Spheres"], G.card_sigils_of("Twin Flames", self.db))
        self.assertEqual([], G.card_sigils_of("Great Shield", self.db))
        bad = G.sigil_violations({"Jonru's Collector": 3}, self.sigils["polinore"], self.db, "t")
        self.assertEqual(1, len(bad))
        self.assertIn("Legion of the Fallen", bad[0])
        self.assertEqual([], G.sigil_violations({"Jonru's Collector": 3}, self.sigils["jonru"], self.db, "t"))
        data = G.build_data()
        self.assertEqual(both, data["card_faction"]["Jonru's Collector"])
        self.assertEqual("Conclave of the Spheres", data["card_faction"]["Twin Flames"])

    def test_a_bad_card_sigil_override_fails_loudly(self):
        for bad in (
            {"Not A Card": ["Primal Blood"]},
            {"Twin Flames": []},
            {"Twin Flames": ["Primal Blood", "Primal Blood"]},
            {"Twin Flames": ["Nowhere"]},
            {"Twin Flames": ["Primal Blood", "Legion of the Fallen"]},  # the data's own faction must be one of them
            {"Sigrith Andravos": ["Order of the Shattered Throne"]},  # deck cards only
        ):
            with self.assertRaises(G.WorkshopDataError, msg=str(bad)):
                G.check_card_sigils(bad, self.db)


class FrozenFacts(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.data = G.build_data()

    def test_classes_equal_threats(self):
        classes = self.data["classes"]
        self.assertGreater(len(classes), 50)
        for name in self.data["card_faction"]:
            want = [k for k, _ in T.CLASSES if k in T.card_classes(name)]
            self.assertEqual(want, classes.get(name, []), name)
        self.assertEqual(["no_roll"], classes["Twin Flames"])

    def test_card_tags_equal_mine_lessons(self):
        db, skills = T._db(), T._SKILLS
        for name in self.data["card_faction"]:
            want = sorted(
                set(ML.deck_effect_tags([name], db, skills))
                | set(ML.deck_effect_tags([name], db, skills, ML.COMMUNITY_EFFECT_TAGS))
            )
            self.assertEqual(want, self.data["card_tags"].get(name, []), name)

    def test_lua_side_deck_tags_reproduce_threats_deck_tags(self):
        """The frozen per-card facts give the same swarm / ranged_units / push_pull and text tags as
        threats.deck_tags for every shipped list (what the Lua analysis will compute)."""
        for _key, label, cards in shipped_lists():
            self.assertEqual(sorted(T.deck_tags(cards)), sorted(G.frozen_deck_tags(cards, self.data)), label)
        # with the box's Seeker and Legacy as `extra` (read for text tags and push_pull only)
        boxes = json.loads((ROOT / "data" / "card_effect_tags.json").read_text(encoding="utf-8"))["decks"]
        db = G.load_card_db()
        for key, box in boxes.items():
            extra = [n for n in box if db[n]["card_type"] in ("seeker", "legacy")]
            deck = {n: c for n, c in box.items() if n not in extra}
            self.assertEqual(len(extra), 2, key)
            want = sorted(T.deck_tags(deck, extra))
            self.assertEqual(want, sorted(G.frozen_deck_tags(deck, self.data, extra)), key)

    def test_rank_and_faction(self):
        self.assertEqual("basic", self.data["card_rank"]["Valcarist Priest"])
        self.assertIs(False, self.data["card_faction"]["Great Shield"])
        self.assertNotIn("Sigrith Andravos", self.data["card_faction"])  # deck cards only


class CounterRules(unittest.TestCase):
    def test_rules_are_well_formed_and_cited(self):
        rules = G.load_counter_rules()
        self.assertGreaterEqual(len(rules), 8)
        ids = [r["id"] for r in rules]
        self.assertEqual(len(ids), len(set(ids)))
        for r in rules:
            self.assertTrue(r["text"] and r["sources"], r["id"])
            self.assertTrue(0 <= r["weight"] <= 1, r["id"])

    def test_a_bad_rule_is_refused(self):
        good = G.load_counter_rules()[0]
        for change in (
            {"when": {"class": "no_such_class", "min": 1}},
            {"counter": {"tag": "no_such_tag", "min": 1}},
            {"weight": 1.5},
            {"sources": []},
            {"text": ""},
            {"when": {"class": "heal"}},
        ):
            with self.assertRaises(G.WorkshopDataError, msg=change):
                G.check_rules([{**good, **change}])


class ListScores(unittest.TestCase):
    def test_parsing(self):
        self.assertEqual(
            {"games": 15, "wins": 11, "win_rate": 0.733}, G.parse_score("ranked", "x, 73.3% over 15 games")
        )
        self.assertEqual(
            {"games": 5, "wins": 4, "win_rate": 0.8}, G.parse_score("community", "report (Veloma, 4-1); y")
        )
        self.assertEqual({"games": 3, "wins": 3, "win_rate": 1.0}, G.parse_score("community", "Sept 2026 (Pat, 3-0)"))
        self.assertIsNone(G.parse_score("community", "Malediction Stats Mad Jonru guide"))

    def test_scores_of_the_shipped_lists(self):
        s = G.build_data()["list_scores"]
        self.assertEqual({"games": 15, "wins": 11, "win_rate": 0.733}, s["sigrith"]["ranked:muie"])
        self.assertEqual({"games": 5, "wins": 4, "win_rate": 0.8}, s["thundersteps"]["community:veloma-oct-2026"])
        self.assertEqual({"games": 4, "wins": 3, "win_rate": 0.75}, s["polinore"]["community:player4-oct-2026"])
        self.assertNotIn("community:guide", s.get("jonru", {}))
        self.assertEqual({"games": 6, "wins": 3, "win_rate": 0.5}, s["jonru"]["ranked:mad-jonru-victusdrake"])


class Matchups(unittest.TestCase):
    def test_shape(self):
        m = G.load_matchups()
        for own, row in m.items():
            self.assertIn(own, SEEKERS)
            for vs, e in row.items():
                self.assertIn(vs, SEEKERS)
                self.assertNotEqual(own, vs)
                self.assertTrue(0 <= e["wins"] <= e["games"], (own, vs))
                self.assertTrue(e["source"] and e["read"], (own, vs))
        # DECK_BUILDING.md 4.9: Griza vs Thundersteps 32% (34); 4.3: Thundersteps vs Griza 68% (34)
        self.assertEqual((11, 34), (m["griza"]["thundersteps"]["wins"], m["griza"]["thundersteps"]["games"]))
        self.assertEqual((23, 34), (m["thundersteps"]["griza"]["wins"], m["thundersteps"]["griza"]["games"]))


class Generated(unittest.TestCase):
    def test_check_is_clean(self):
        r = subprocess.run(
            [sys.executable, str(ROOT / "scripts" / "gen_workshop_data.py"), "--check"],
            capture_output=True,
            text=True,
            cwd=ROOT,
        )
        self.assertEqual(0, r.returncode, r.stdout + r.stderr)
        self.assertIn("workshop data up to date", r.stdout)

    def test_output_is_deterministic_and_lf(self):
        a, b = G.generate(), G.generate()
        self.assertEqual(a, b)
        self.assertNotIn("\r", a)
        self.assertTrue(a.startswith("-- GENERATED by scripts/gen_workshop_data.py"))


if __name__ == "__main__":
    unittest.main()
