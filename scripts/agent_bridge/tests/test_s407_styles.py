"""S407 (owner's decision 2026-12-29): the Hard opponent's styles are Base ("official"), Strategist (Male Lab)
("malelab") and Strategist (Malediction Stats) ("mstats"). Both Strategists are the community_plan_deck arm's seat
(plan, lessons, lookups, the tuned guide, the community mode `plan`); Male Lab plays the Male Lab pick
(malelab_decks.json, the one table the generated Lua data reads too) with the community content set, Malediction
Stats plays the Seeker's first Malediction Stats list with the Malediction Stats content set (the *_MSTATS.* files,
each falling back to its community file while missing: core.content_path). The eval arm mstats_plan_deck (mpd) is
cpd with `--content-set mstats`.

    python -m unittest discover -s scripts/agent_bridge/tests -p "test_s407_styles.py" -v
"""

from __future__ import annotations

import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
REPO = HERE.parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(REPO / "scripts"))
import community_content as CC  # noqa: E402
import core as C  # noqa: E402
import eval_pairs as E  # noqa: E402
import gen_deck_lists as G  # noqa: E402
import notes_view as NV  # noqa: E402
import two_seats as T  # noqa: E402

KEYS = (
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
)
FROM_MSTATS = {"thundersteps", "nartak", "morrida", "polinore", "jonru", "griza"}
CPD_SWITCHES = {
    "plan": True,
    "lessons": True,
    "lookups": True,
    "community": "plan",
    "tuned": True,
    "sheet": True,
    "drop_lookups": False,
}


def _json(name: str):
    return json.loads((HERE / name).read_text(encoding="utf-8"))


class Clean(unittest.TestCase):
    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()
        for k in list(os.environ):
            if k.startswith("AGENT_BRIDGE_"):
                del os.environ[k]
        C.set_content_set(None)

    def tearDown(self):
        C.set_content_set(None)
        self._env.stop()


class TestContentPath(Clean):
    """The one function every reader resolves a community content file through."""

    def test_present_and_missing_files_per_set(self):
        with tempfile.TemporaryDirectory() as d:
            base = Path(d)
            for name in C.CONTENT_SET_FILES:
                (base / name).write_text("community", encoding="utf-8")
            # no Malediction Stats file yet: every one falls back to its community file
            for name in C.CONTENT_SET_FILES:
                self.assertEqual(base / name, C.content_path(base / name, "mstats"))
                self.assertEqual(base / name, C.content_path(base / name, "community"))
            # one present: that one only
            (base / "DECKS_MSTATS.md").write_text("mstats", encoding="utf-8")
            self.assertEqual(base / "DECKS_MSTATS.md", C.content_path(base / "DECKS_COMMUNITY.md", "mstats"))
            self.assertEqual(base / "HANDBOOK_COMMUNITY.md", C.content_path(base / "HANDBOOK_COMMUNITY.md", "mstats"))
            self.assertEqual(base / "DECKS_COMMUNITY.md", C.content_path(base / "DECKS_COMMUNITY.md", "community"))
            # all present
            for alt in C.CONTENT_SET_FILES.values():
                (base / alt).write_text("mstats", encoding="utf-8")
            for name, alt in C.CONTENT_SET_FILES.items():
                self.assertEqual(base / alt, C.content_path(base / name, "mstats"))
            # a file the table does not name is itself
            self.assertEqual(base / "DECKS.md", C.content_path(base / "DECKS.md", "mstats"))

    def test_the_set_in_force(self):
        with tempfile.TemporaryDirectory() as d:
            base = Path(d)
            (base / "COMBOS_MSTATS.json").write_text("{}", encoding="utf-8")
            p = base / "COMBOS_COMMUNITY.json"
            self.assertEqual("community", C.content_set())
            self.assertEqual(p, C.content_path(p))
            os.environ[C.CONTENT_SET_ENV] = "mstats"
            self.assertEqual("mstats", C.content_set())
            self.assertEqual(base / "COMBOS_MSTATS.json", C.content_path(p))
            # a style's set wins over the host's; None gives the host's back
            C.set_content_set("community")
            self.assertEqual(p, C.content_path(p))
            C.set_content_set(None)
            self.assertEqual("mstats", C.content_set())
            os.environ[C.CONTENT_SET_ENV] = "nonsense"
            self.assertEqual("community", C.content_set())
            C.set_content_set("nonsense")
            self.assertEqual("community", C.content_set())

    def test_the_readers_follow_the_set(self):
        os.environ[C.CONTENT_SET_ENV] = "mstats"
        self.assertEqual({n: HERE / C.CONTENT_SET_FILES.get(n, n) for n in C.COMMUNITY_FILES}, C.community_file_paths())
        self.assertEqual(HERE / "notes_mstats.json", NV.community_path())
        os.environ[C.CONTENT_SET_ENV] = "community"
        self.assertEqual(HERE / "notes_community.json", NV.community_path())
        # the community notes store's own switch still wins
        os.environ[NV.COMMUNITY_ENV] = str(HERE / "x.json")
        self.assertEqual(HERE / "x.json", NV.community_path())


class TestMstatsContentSet(Clean):
    """The Malediction Stats set (written by its own content step): loads, validates, stacks on the base guide."""

    def test_it_loads_and_validates(self):
        out = CC.problems(
            plan=CC.load_plan(HERE / "MSTATS_PLAN.json"),
            combos=CC.load_combos(HERE / "COMBOS_MSTATS.json"),
            matchups=CC.load_matchups(HERE / "MATCHUPS_MSTATS.json"),
            notes=CC.load_notes(HERE / "notes_mstats.json"),
            handbook_community=(HERE / "HANDBOOK_MSTATS.md").read_text(encoding="utf-8"),
        )
        self.assertEqual([], out)

    def test_the_style_reads_it_and_only_it(self):
        C.set_content_set("mstats")
        block, swaps = C.community_plan_parts()
        self.assertIn("Malediction Stats; suggestions, never orders", block)
        self.assertNotIn("Seekers of the Malediction", block)
        self.assertTrue(swaps)
        self.assertEqual(CC.load_combos(HERE / "COMBOS_MSTATS.json"), C.community_data("combos"))
        self.assertNotIn("morrida", C.community_data("combos") or {})
        self.assertNotIn("S-hand-discard", [n["id"] for n in _json("notes_mstats.json")["notes"]])
        mor = T.community_list("morrida")
        self.assertEqual([], C._list_advice("morrida", mor["cards"]))
        # the community set has them
        C.set_content_set("community")
        self.assertIn("Seekers of the Malediction", C.community_plan_parts()[0])
        self.assertEqual(CC.load_combos(), C.community_data("combos"))

    def test_seekers_without_a_section_still_read_their_guide(self):
        for cset in C.CONTENT_SETS:
            C.set_content_set(cset)
            for key in ("auric", "sigrith", "londriel", "vorendal"):
                self.assertTrue(C._deck_section(key, True, "seeker").startswith("## " + key), (cset, key))


class TestStyles(Clean):
    def test_the_rows(self):
        self.assertEqual({"official", "strategist", "malelab", "mstats"}, set(C.STYLES))
        for name, content, kinds in (
            ("malelab", "community", ("malelab", "community", "ranked")),
            ("mstats", "mstats", ("community",)),
        ):
            row = C.STYLES[name]
            self.assertEqual(CPD_SWITCHES, {k: row[k] for k in CPD_SWITCHES}, name)
            self.assertEqual((True, content, kinds), (row["deck"], row["content"], row["deck_kinds"]))

    def test_the_labels(self):
        # (owner, 2026-12-29: the engine is named as the mod's AI connector; the deck and advice after it)
        self.assertEqual(
            "Base (AI connector engine: plays the box deck from the board, with our standard instructions)",
            C.style_label("official"),
        )
        self.assertEqual(
            "Strategist, Male Lab pick (AI connector engine: game plan, lookups and notes; deck and advice: Male Lab's "
            "pick, started from a Malediction Stats or top-ranked malediction.gg list and community notes, tuned on AI "
            "vs AI games)",
            C.style_label("malelab"),
        )
        self.assertEqual(
            "Strategist, Malediction Stats (AI connector engine: game plan, lookups and notes; deck and advice: "
            "Malediction Stats' list and guidelines)",
            C.style_label("mstats"),
        )
        for label in C.STYLE_LABELS.values():
            self.assertNotIn("Official", label)

    def test_male_lab_notes_the_pick_for_every_seeker(self):
        for key in KEYS:
            pick = _json("malelab_decks.json")[key]
            name, sw, known = C.resolve_style("malelab", key, {"kind": "malelab", "name": pick["list"]})
            self.assertEqual(("malelab", True, "plan", "community"), (name, known, sw["community"], sw["content"]))
            src = _json("community_decks.json" if pick["source"] == "mstats" else "ranked_decks.json")
            self.assertEqual(src[key][pick["list"]]["cards"], sw["deck"]["cards"], key)
            self.assertEqual(pick["source"] == "mstats", key in FROM_MSTATS, key)
            # its handbook shows the list it plays (a ranked list too: the entry goes with the name)
            hb = C.handbook_text(key, **C.style_handbook_kw(sw))
            self.assertIn("YOUR DECK LIST: " + pick["list"], hb, key)

    def test_one_source_of_truth_with_the_generated_lua_data(self):
        """The deck the connector notes for Male Lab is the one gen_deck_lists writes into deck_lists.lua."""
        built = G.build(
            list(KEYS),
            json.loads(G.TAGS_JSON.read_text(encoding="utf-8")),
            json.loads(G.COMMUNITY_JSON.read_text(encoding="utf-8")),
            G.load_card_db(),
            json.loads(G.RANKED_JSON.read_text(encoding="utf-8")),
            json.loads(G.MALELAB_JSON.read_text(encoding="utf-8")),
        )
        self.assertEqual(12, len(built))
        for key, e in built:
            (m,) = e["malelab"]
            got = C.malelab_entry(key)
            for k in ("name", "cards", "source", "from"):
                self.assertEqual(m[k], got[k], (key, k))
            # what the mod sends for that half is noted as that very list
            sw = C.resolve_style("malelab", key, {"kind": "malelab", "name": m["name"]})[1]
            self.assertEqual(m["cards"], sw["deck"]["cards"], key)
        # and the file on disk is what those sources give (its --check)
        self.assertEqual(G.generate(), G.OUT_LUA.read_text(encoding="utf-8").replace("\r\n", "\n"))

    def test_male_lab_without_a_list_it_knows_notes_none(self):
        for deck in (None, {"kind": "official", "name": "Official"}, {"kind": "malelab", "name": "no-such"}):
            self.assertIsNone(C.resolve_style("malelab", "sigrith", deck)[1]["deck"], deck)
        # an older or newer mod's other list name: noted when either file holds it
        sw = C.resolve_style("malelab", "thundersteps", {"kind": "ranked", "name": "full-agro-tournament"})[1]
        self.assertEqual(
            _json("ranked_decks.json")["thundersteps"]["full-agro-tournament"]["cards"], sw["deck"]["cards"]
        )

    def test_an_old_mod_sending_mstats_gets_the_malediction_stats_strategist_on_its_list(self):
        first = T.community_list("thundersteps")["name"]
        name, sw, known = C.resolve_style("mstats", "thundersteps", {"kind": "community", "name": first})
        self.assertEqual(("mstats", True, True, "mstats"), (name, known, sw["plan"], sw["content"]))
        self.assertEqual(first, sw["deck"]["name"])
        # mstats notes only Malediction Stats lists
        self.assertIsNone(C.resolve_style("mstats", "sigrith", {"kind": "malelab", "name": "muie"})[1]["deck"])

    def test_the_style_sets_and_clears_the_content_set(self):
        core = C.Core.__new__(C.Core)
        core.seat_switched = False
        core.plan = None
        core.set_style(C.resolve_style("mstats", "griza")[1])
        self.assertEqual("mstats", C.content_set())
        core.set_style(C.resolve_style("malelab", "griza")[1])
        self.assertEqual("community", C.content_set())
        os.environ[C.CONTENT_SET_ENV] = "mstats"
        core.set_style(None)
        self.assertEqual("mstats", C.content_set(), "no style: the host's set")


class TestCredits(Clean):
    """Owner (2026-12-29): the Male Lab and Malediction Stats descriptions credit every source in what the option
    uses for that Seeker, from data: the deck's (its player or the malediction.gg title and author) and the advice's
    public creators (COMMUNITY_PLAN.json sources, mapped in ONE place: gen_deck_lists.SOURCE_CREATORS)."""

    def test_the_deck_credits(self):
        self.assertEqual(
            "Veloma's list, published by Malediction Stats",
            G.community_credit("Malediction Stats meta report Oct-Nov 2026 (Veloma, 4-1); the same main deck"),
        )
        self.assertEqual("a list built from the Malediction Stats guide", G.community_credit("Built from the card x"))
        self.assertEqual("the Malediction Stats list", G.community_credit("Malediction Stats Mad Jonru guide"))
        src = 'malediction.gg ranked decks: "Pile.jpg" by Ty Crump, 83.3% over 6 games (read 2026-12-28)'
        self.assertEqual(
            'the top-ranked malediction.gg list "Pile.jpg" by Ty Crump', G.ranked_credit("v", "Pile.jpg", src)
        )
        with self.assertRaises(G.DeckListError):
            G.ranked_credit("v", "X", "no author here")

    def test_the_advice_creators_and_an_unknown_file_fails(self):
        plan = _json("COMMUNITY_PLAN.json")
        for key in KEYS:
            self.assertEqual("Malediction Stats and Seekers of the Malediction", G.advice_creators(key, plan), key)
            # (round 5) the same creators as the Decks screen's badge keys
            self.assertEqual(["mstats", "sotm"], G.advice_keys(key, plan), key)
        only = {"general": {"items": [{"sources": ["article_8_lessons.txt"]}]}, "griza": {"sources": []}}
        self.assertEqual("Malediction Stats", G.advice_creators("griza", only))
        bad = {"general": {"items": []}, "griza": {"sources": ["video_new_channel.md"]}}
        with self.assertRaisesRegex(G.DeckListError, "video_new_channel.md"):
            G.advice_creators("griza", bad)
        # every source file the plan names has a public name (no file name reaches a player)
        files = {f for it in plan["general"]["items"] for f in it.get("sources") or []}
        files |= {f for k, v in plan.items() if isinstance(v, dict) for f in v.get("sources") or []}
        self.assertEqual(set(), files - set(G.SOURCE_CREATORS))

    def test_the_generated_lua_carries_them(self):
        text = G.OUT_LUA.read_text(encoding="utf-8")
        self.assertEqual(12, text.count('malelab_advice = "Malediction Stats and Seekers of the Malediction"'))
        self.assertEqual(12, text.count('malelab_advice_keys = { "mstats", "sotm" }'))
        self.assertIn("credit = 'the top-ranked malediction.gg list \"Pile.jpg\" by Ty Crump'", text)
        self.assertNotIn(".md", "".join(ln for ln in text.splitlines() if "credit" in ln or "advice" in ln))


class TestBaseFloor(Clean):
    """Owner (2026-12-29): no Seeker's Strategist seat is barer than its Base seat (Malediction Stats' authors assume
    the reader knows the game; thin or absent Seeker guidance must not leave the seat bare). For all twelve Seekers
    and both Strategists: every line of the Base handbook (official) is in the Strategist's handbook, except (a) the
    passages the content set's swaps deliberately replace (core.community_plan_parts' OLD texts: five today, the same
    five in both sets) and (b) the Base guide's lines on box cards the played list does not hold (core.list_guide_section,
    S350: a list without those cards is not told to play them). The Base combo sheet stays (sheet True)."""

    @staticmethod
    def handbook(style: str, key: str, deck=None) -> tuple:
        sw = C.resolve_style(style, key, deck)[1]
        C.set_content_set(sw.get("content"))
        try:
            return C.handbook_text(key, live=False, **C.style_handbook_kw(sw)), sw, C.community_plan_parts()[1]
        finally:
            C.set_content_set(None)

    def test_every_seeker_reads_at_least_its_base_guidance(self):
        for style in ("malelab", "mstats"):
            for key in KEYS:
                with self.subTest(style=style, key=key):
                    if style == "malelab":
                        deck = {"kind": "malelab", "name": C.malelab_pick(key)["list"]}
                    else:
                        lists = T.community_decks().get(key)
                        deck = {"kind": "community", "name": next(iter(lists))} if lists else None
                    base = self.handbook("official", key)[0]
                    got, sw, swaps = self.handbook(style, key, deck)
                    self.assertTrue(sw["sheet"], "the Base sheet stays")
                    have = set(got.split("\n"))
                    sec = C._deck_section(key, True, "off")
                    self.assertTrue(sec.startswith("## " + key))
                    cards = (sw.get("deck") or {}).get("cards")
                    guide = C.list_guide_section(sec, key, cards) if cards else sec
                    self.assertEqual([], [ln for ln in guide.split("\n") if ln.strip() and ln not in have])
                    general = C._apply_swaps(base.replace(sec, ""), swaps)
                    self.assertEqual([], [ln for ln in general.split("\n") if ln.strip() and ln not in have])

    def test_the_swapped_passages_are_the_same_five_in_both_sets(self):
        olds = {}
        for cset in C.CONTENT_SETS:
            C.set_content_set(cset)
            olds[cset] = [o for o, _n in C.community_plan_parts()[1]]
        self.assertEqual(5, len(olds["community"]))
        self.assertEqual(olds["community"], olds["mstats"])


class TestEvalArm(Clean):
    def rows(self):
        return E.design([("thundersteps", "jonru", 1)], 1, seed=90001, stride=1)

    def args(self, arm):
        r = self.rows()[0]
        return E.serve_args(r, token_dir="T", workdir_base="W", arm=arm, against="released", notes_file="N.json")

    def test_mpd_is_cpd_with_the_content_set(self):
        cpd = self.args("community_plan_deck")
        mpd = self.args("mstats_plan_deck")
        i = mpd.index("--content-set")
        self.assertEqual(["--content-set", "mstats"], mpd[i : i + 2])
        self.assertEqual([x.replace("cpdp1", "mpdp1") for x in cpd], mpd[:i] + mpd[i + 2 :])
        self.assertEqual("mstats_plan_deck_vs_released", E.arm_pairing("mstats_plan_deck", "released"))
        self.assertEqual("mpd", E.word_of(mpd[mpd.index("--workdir") + 1]))
        self.assertIn("mstats_plan_deck", E.ARM_TEXT)
        self.assertNotIn("_", E.AP_TEXT["mstats_plan_deck_vs_released"])

    def test_the_manifest_hashes_and_handbooks_are_the_sets(self):
        cpd = E.manifest(self.rows(), None, token_dir="T", workdir_base="W", arm="community_plan_deck",
                         against="released", notes_file="N.json")  # fmt: skip
        mpd = E.manifest(self.rows(), None, token_dir="T", workdir_base="W", arm="mstats_plan_deck",
                         against="released", notes_file="N.json")  # fmt: skip
        os.environ[C.CONTENT_SET_ENV] = "mstats"
        want = C.community_files_sha(fresh=True)
        del os.environ[C.CONTENT_SET_ENV]
        self.assertEqual(want, mpd["design"]["community_files"])
        self.assertNotEqual(cpd["design"]["community_files"], mpd["design"]["community_files"])
        for g, h in zip(mpd["games"], cpd["games"], strict=True):
            seat, other = g["plan_seat"], g["control_seat"]
            self.assertEqual(h["handbooks"][other], g["handbooks"][other])
            self.assertNotEqual(h["handbooks"][seat], g["handbooks"][seat])
            self.assertNotIn("Seekers of the Malediction", E.seat_handbook(g, seat))
        self.assertEqual("community", C.content_set(), "the design leaves the environment as it was")

    def test_the_seat_record_names_the_arm(self):
        sw = {"game_plan": True, "lessons": True, "community": "plan", "deck": "x"}
        self.assertEqual("community_plan_deck", T.arm_of(sw))
        self.assertEqual("mstats_plan_deck", T.arm_of({**sw, "content_set": "mstats"}))


if __name__ == "__main__":
    unittest.main()
