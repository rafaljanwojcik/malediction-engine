"""S393: three deck arms of eval_pairs, all against the released seat.

1. `community_plan_deck` (label cpd): the community_plan seat (plan, frozen notes, lookups, tuned guide, community mode
   `plan`) playing its Seeker's first community list (community_decks.json) with the list's advice, delivered as the
   community_deck arm delivers it (--deck-seat X --deck-list NAME: the handbook's YOUR DECK LIST block and LIST ADVICE).
2. `deck_only` (label dko): the released seat's configuration (--community-seat none: both seats' community mode
   off) playing its Seeker's first community list, without the list's advice (--deck-advice off).
3. `ranked_deck` (label rdk): as deck_only, the list from ranked_decks.json (--deck-file F, frozen into the run
   folder by `design`); a missing file or Seeker is a plain error.

The manifest records each seat's list (name, file, sha256, advice) and the design the treated Seekers' lists;
`design` refuses a handbook that does not show the list, or shows its advice when the arm shows none (the host does
not know --deck-file / --deck-advice yet: DECK_HOST_CHANGE); `analyze` refuses a seat whose record (mine_games
`deck`) names another list or other cards; the delivery check reports the list and the advice in each brief.

    python -m unittest scripts.agent_bridge.tests.test_s393_deck_arms
"""

from __future__ import annotations

import contextlib
import inspect
import io
import json
import os
import stat
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import core as C  # noqa: E402
import eval_pairs as E  # noqa: E402
import mine_games as MG  # noqa: E402
import two_seats as T  # noqa: E402
from test_mine_two_seats import make_folder  # noqa: E402

# the host's --deck-file / --deck-advice switches (DECK_HOST_CHANGE): there since S395
HOST_DECK_SWITCHES = {"deck_file", "deck_advice"} <= set(inspect.signature(T.seat_switches).parameters)
PAIRS = (("thundersteps", "jonru", 1),)
RANKED_TS = "thundersteps-ranked-1"
RANKED_JONRU = "jonru-ranked-1"


class Out(io.StringIO):
    """A captured stdout that eval_pairs.main can reconfigure."""

    def reconfigure(self, **kw) -> None:
        pass


def clean_env() -> None:
    for k in list(os.environ):
        if k.startswith("AGENT_BRIDGE_"):
            del os.environ[k]


def rows(pairs=PAIRS) -> list:
    return E.design(list(pairs), 1, seed=90001, stride=1)


def man(arm: str, pairs=PAIRS, **kw) -> dict:
    return E.manifest(rows(pairs), None, token_dir="T", workdir_base="W", arm=arm, against="released", **kw)


def ranked_fixture(path: Path, seekers=("thundersteps", "jonru")) -> Path:
    """A ranked_decks.json in community_decks.json's shape: per Seeker one legal list (another community list's cards
    under a new name, so the ranked list is not the first community list)."""
    cd = T.community_decks()
    data: dict = {"_about": "test fixture"}
    if "thundersteps" in seekers:
        data["thundersteps"] = {
            RANKED_TS: {
                "source": "ranked, 7 games",
                "cards": dict(cd["thundersteps"]["victusdrake-sept-2026"]["cards"]),
            }
        }
    if "jonru" in seekers:
        data["jonru"] = {RANKED_JONRU: {"source": "ranked, 12 games", "cards": dict(cd["jonru"]["guide"]["cards"])}}
    path.write_text(json.dumps(data), encoding="utf-8")
    return path


def fake_handbook(advice: bool = False, deck_on_other: bool = False):
    """A seat_handbook stand-in for the host the deck-only arms need: the deck seat's text names its list (with or
    without the advice); a box-deck seat's names none."""

    def hb(game, seat):
        if seat == game["plan_seat"] or deck_on_other:
            tail = "\n" + E.LIST_ADVICE_HEAD + "...)\n" if advice else ""
            return "HANDBOOK\n" + E.DECK_LIST_HEAD + " x\nCards: ...\n" + tail
        return "HANDBOOK\nthe box deck\n"

    return hb


class Base(unittest.TestCase):
    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()
        clean_env()
        self.tmp = tempfile.TemporaryDirectory(ignore_cleanup_errors=True)
        self.root = Path(self.tmp.name)

    def tearDown(self):
        for p in self.root.rglob("*"):
            with contextlib.suppress(OSError):
                os.chmod(p, stat.S_IWRITE | stat.S_IREAD)
        self.tmp.cleanup()
        self._env.stop()


class TestArmNames(Base):
    def test_arms_pairings_words_and_texts(self):
        for arm, ap, word in (
            ("community_plan_deck", "community_plan_deck_vs_released", "cpd"),
            ("deck_only", "deck_only_vs_released", "dko"),
            ("ranked_deck", "ranked_deck_vs_released", "rdk"),
        ):
            self.assertIn(arm, E.ARMS)
            self.assertEqual(ap, E.arm_pairing(arm, "released"))
            self.assertEqual(word, E.ARM_WORDS[ap])
            self.assertIn(arm, E.ARM_TEXT)
            self.assertIn(ap, E.AP_TEXT)
            lab = E.label({**rows()[0], "arm": arm, "against": "released"})
            self.assertTrue(lab.endswith(f"_{word}p1"), lab)
            self.assertEqual(word, E.word_of(lab))
            self.assertEqual(E.pair_of("thundersteps_jonru_s90001_" + word + "p1"), "thundersteps_jonru_s90001")
            with self.assertRaises(ValueError):
                E.arm_pairing(arm, "control")
        # the reports' labels are plain words, not the arm codes
        self.assertNotIn("_", E.AP_TEXT["deck_only_vs_released"])
        self.assertNotIn("_", E.AP_TEXT["ranked_deck_vs_released"])
        self.assertNotIn("_", E.AP_TEXT["community_plan_deck_vs_released"])

    def test_design_help_lists_them(self):
        out = Out()
        with contextlib.redirect_stdout(out), self.assertRaises(SystemExit):
            E.main(["design", "--help"])
        text = out.getvalue()
        for arm in ("community_plan_deck", "deck_only", "ranked_deck", "--deck-file"):
            self.assertIn(arm, text)


class TestServeArgs(Base):
    def args(self, arm, **kw):
        return E.serve_args(rows()[0], token_dir="T", workdir_base="W", arm=arm, against="released", **kw)

    def test_cpd_is_cpr_plus_the_deck_flags(self):
        cpd = self.args("community_plan_deck", notes_file="N.json")
        cpr = self.args("community_plan", notes_file="N.json")
        first = T.community_list("thundersteps")["name"]
        i = cpr.index("--community-mode") + 2
        want = [x.replace("cprp1", "cpdp1") for x in cpr[:i] + ["--deck-seat", "p1", "--deck-list", first] + cpr[i:]]
        self.assertEqual(want, cpd)
        self.assertNotIn(E.DECK_ADVICE_FLAG, cpd)
        with self.assertRaisesRegex(ValueError, "needs --notes-file"):
            self.args("community_plan_deck")

    def test_deck_only_is_the_released_seat_with_a_list(self):
        a = self.args("deck_only")
        first = T.community_list("thundersteps")["name"]
        i = a.index("--game-plan-seat")
        self.assertEqual(
            [
                "--game-plan-seat", "none", "--lessons-seat", "none", "--lookups-seat", "none", "--guide-seat", "both",
                "--community-seat", "none", "--deck-seat", "p1", "--deck-list", first, "--deck-advice", "off",
                "--workdir", str(Path("W") / "000_thundersteps_jonru_s90001_dkop1"),
            ],
            a[i:],
        )  # fmt: skip
        for flag in ("--community-mode", "--released-guides", "--notes-file", "--deck-file"):
            self.assertNotIn(flag, a)
        with self.assertRaisesRegex(ValueError, "shows no notes"):
            self.args("deck_only", notes_file="N.json")
        # the second game of the pair: the deck on player2, the Seeker there
        b = E.serve_args(rows()[1], token_dir="T", workdir_base="W", arm="deck_only", against="released")
        self.assertEqual(["p2", "--deck-list", T.community_list("jonru")["name"]], b[b.index("--deck-seat") + 1 :][:3])

    def test_ranked_reads_the_deck_file(self):
        f = ranked_fixture(self.root / "ranked_decks.json")
        a = self.args("ranked_deck", deck_file=str(f))
        i = a.index("--deck-seat")
        self.assertEqual(
            ["--deck-seat", "p1", "--deck-list", RANKED_TS, "--deck-file", str(f), "--deck-advice", "off"], a[i : i + 8]
        )
        self.assertTrue(a[a.index("--workdir") + 1].endswith("_rdkp1"))
        self.assertEqual(a[:i], [x.replace("dkop1", "rdkp1") for x in self.args("deck_only")][:i])

    def test_ranked_file_or_seeker_missing_is_a_plain_error(self):
        with self.assertRaisesRegex(ValueError, "no deck list file .*nothere.json"):
            self.args("ranked_deck", deck_file=str(self.root / "nothere.json"))
        missing = self.root / "ranked_decks.json"
        with (
            mock.patch.object(E, "RANKED_DECKS_PATH", missing),
            self.assertRaisesRegex(ValueError, "no deck list file .*ranked_decks.json"),
        ):
            self.args("ranked_deck")
        f = ranked_fixture(self.root / "only_jonru.json", seekers=("jonru",))
        with self.assertRaisesRegex(ValueError, "no deck list for thundersteps in only_jonru.json .*jonru"):
            self.args("ranked_deck", deck_file=str(f))
        bad = self.root / "bad.json"
        bad.write_text(json.dumps({"thundersteps": {"x": {"cards": {"No Such Card": 3}}}}), encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "not a legal deck"):
            self.args("ranked_deck", deck_file=str(bad))
        (self.root / "notjson.json").write_text("{", encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "is not JSON"):
            self.args("ranked_deck", deck_file=str(self.root / "notjson.json"))


class TestManifestCpd(Base):
    def test_the_treated_seat_reads_the_list_and_its_advice_in_plan_mode(self):
        cpd = man("community_plan_deck", notes_file="N.json")
        cpr = man("community_plan", notes_file="N.json")
        self.assertEqual("community_plan_deck_vs_released", cpd["design"]["arm_pairing"])
        self.assertEqual(cpr["design"]["community_files"], cpd["design"]["community_files"])
        for g, h in zip(cpd["games"], cpr["games"], strict=True):
            seat = g["plan_seat"]
            other = g["control_seat"]
            k = g["seekers"][seat]
            lst = T.community_list(k)
            d = g["decks"][seat]
            self.assertEqual((lst["name"], E.COMMUNITY_DECKS_NAME, True), (d["name"], d["file"], d["advice"]))
            self.assertEqual(E.deck_sha(lst["cards"]), d["sha256"])
            self.assertIsNone(g["decks"][other])
            self.assertEqual("community_plan_deck", g["seat_arms"][seat])
            hb = E.seat_handbook(g, seat)
            self.assertIn(E.DECK_LIST_HEAD + " " + lst["name"], hb)
            self.assertTrue(C._list_advice(k, lst["cards"]))
            self.assertIn(E.LIST_ADVICE_HEAD, hb)
            self.assertEqual(h["handbooks"][other], g["handbooks"][other], "the other seat is cpr's released seat")
            self.assertNotEqual(h["handbooks"][seat], g["handbooks"][seat])
            # the plan mode's own parts stay: cpr's handbook starts the same way
            self.assertEqual(E.seat_handbook(h, seat)[:2000], hb[:2000])
            brief = E.brief_text(g, seat, ".", handbook=hb)
            self.assertIn(E.PLAN_LINES[0], brief)
            self.assertIn("`threats`", brief)
        self.assertEqual(
            {k: T.community_list(k)["name"] for k in ("thundersteps", "jonru")},
            {k: v["name"] for k, v in cpd["design"]["decks"].items()},
        )


class TestManifestDeckOnly(Base):
    def test_against_todays_host(self):
        # S395: the host has --deck-file / --deck-advice (two_seats.seat_switches(deck_file=, deck_advice=))
        self.assertTrue(HOST_DECK_SWITCHES)
        g = man("deck_only")["games"][0]
        seat, other = g["plan_seat"], g["control_seat"]
        hb = E.seat_handbook(g, seat)
        self.assertIn(E.DECK_LIST_HEAD, hb)
        self.assertNotIn(E.LIST_ADVICE_HEAD, hb)
        csd = man("community_deck")["games"][0]
        self.assertEqual(csd["handbooks"][other], g["handbooks"][other], "the other seat: the released seat")

    def test_the_record_with_a_host_that_has_the_switches(self):
        with mock.patch.object(E, "seat_handbook", fake_handbook()):
            m = man("deck_only")
        for g in m["games"]:
            seat = g["plan_seat"]
            lst = T.community_list(g["seekers"][seat])
            d = g["decks"][seat]
            self.assertEqual((lst["name"], E.COMMUNITY_DECKS_NAME, False), (d["name"], d["file"], d["advice"]))
            self.assertEqual(lst["cards"], d["cards"])
            self.assertEqual(E.deck_sha(lst["cards"]), d["sha256"])
            self.assertIsNone(g["decks"][g["control_seat"]])
            self.assertEqual({seat: "deck_only", g["control_seat"]: "released"}, g["seat_arms"])
            self.assertNotIn("community_files", g)
            text = E.brief_text(g, seat, ".", handbook="HB")
            self.assertNotIn("`threats`", text)
            self.assertNotIn("`plan`", text)
            self.assertNotIn("`lessons`", text)
        self.assertEqual({"thundersteps", "jonru"}, set(m["design"]["decks"]))
        self.assertIsNone(m["design"]["notes_file"])

    def test_a_handbook_off_the_design_is_refused(self):
        for hb, msg in (
            (fake_handbook(advice=True), "would show the list advice"),
            (lambda g, s: "HANDBOOK\n", "would not show the deck list"),
            (fake_handbook(deck_on_other=True), "a seat on its box deck would read a deck list block"),
        ):
            with mock.patch.object(E, "seat_handbook", hb), self.assertRaisesRegex(ValueError, msg):
                man("deck_only")

    def test_ranked_record(self):
        f = ranked_fixture(self.root / "ranked_decks.json")
        with mock.patch.object(E, "seat_handbook", fake_handbook()):
            m = man("ranked_deck", deck_file=str(f))
        g = m["games"][0]
        d = g["decks"][g["plan_seat"]]
        self.assertEqual((RANKED_TS, "ranked_decks.json", False), (d["name"], d["file"], d["advice"]))
        self.assertEqual(T.community_decks()["thundersteps"]["victusdrake-sept-2026"]["cards"], d["cards"])
        self.assertEqual(str(f), g["args"][g["args"].index("--deck-file") + 1])
        self.assertEqual({RANKED_TS, RANKED_JONRU}, {v["name"] for v in m["design"]["decks"].values()})


class TestDesignCommand(Base):
    def run_design(self, *extra) -> tuple:
        err, out = io.StringIO(), Out()
        argv = ["design", "thundersteps:jonru", "--seeds", "1", "--seed", "90001", "--against", "released"]
        argv += ["--token-dir", str(self.root / "t"), "--workdir-base", str(self.root / "w")]
        argv += ["--manifest", str(self.root / "m.json"), *extra]
        with contextlib.redirect_stderr(err), contextlib.redirect_stdout(out):
            code = E.main(argv)
        return code, out.getvalue(), err.getvalue()

    def test_ranked_design_freezes_the_deck_file(self):
        f = ranked_fixture(self.root / "ranked_decks.json")
        with mock.patch.object(E, "seat_handbook", fake_handbook()):
            code, out, err = self.run_design("--arm", "ranked_deck", "--deck-file", str(f))
        self.assertEqual(0, code, err)
        m = json.loads((self.root / "m.json").read_text(encoding="utf-8"))
        info = m["design"]["deck_file"]
        copy = Path(info["path"])
        self.assertEqual(self.root / "w", copy.parent)
        self.assertEqual(f.read_bytes(), copy.read_bytes())
        self.assertFalse(os.access(copy, os.W_OK), "the copy is read-only")
        for g in m["games"]:
            self.assertEqual(str(copy), g["args"][g["args"].index("--deck-file") + 1])
            self.assertEqual(copy.name, g["decks"][g["plan_seat"]]["file"])
        self.assertIn("deck: thundersteps plays " + RANKED_TS, out)
        self.assertIn("notes: none", out)

    def test_refusals(self):
        code, _out, err = self.run_design("--arm", "ranked_deck", "--deck-file", str(self.root / "nothere.json"))
        self.assertEqual(2, code)
        self.assertIn("no deck list file", err)
        code, _out, err = self.run_design("--arm", "deck_only", "--notes-file", "N.json")
        self.assertEqual(2, code)
        self.assertIn("shows no notes", err)
        code, _out, err = self.run_design("--arm", "deck_only", "--deck-file", "F.json")
        self.assertEqual(2, code)
        self.assertIn("--deck-file names the ranked_deck arm", err)
        code, _out, err = self.run_design("--arm", "community_plan_deck")
        self.assertEqual(2, code)
        self.assertIn("needs --notes-file", err)


def mined_rows(m: dict, deck_of=None) -> list:
    """Mined seat rows for every game of a manifest, each recording the deck its seat played (`deck_of(game, seat,
    designed)`; default: the design's list; "absent": no `deck` key)."""
    out = []
    for g in m["games"]:
        for s in ("player1", "player2"):
            d = (g.get("decks") or {}).get(s)
            row = {
                "game": f"{g['label']}/{s}",
                "seat": s,
                "arm": g["seat_arms"][s],
                "seed": g["seed"],
                "through": {"result": {"winner": "player1"}},
                "scalars": {"mean_lead_r2_on": 1.0 if s == g["plan_seat"] else -1.0},
                "deck": {"name": d["name"], "cards": dict(d["cards"])} if d else None,
            }
            if deck_of is not None:
                v = deck_of(g, s, row["deck"])
                if v == "absent":
                    del row["deck"]
                else:
                    row["deck"] = v
            out.append(row)
    return out


class TestAnalyzeDeckCheck(Base):
    def setUp(self):
        super().setUp()
        with mock.patch.object(E, "seat_handbook", fake_handbook()):
            self.m = man("deck_only")

    def test_the_designed_decks_pass(self):
        got = E.analysis_rows(mined_rows(self.m), self.m)
        self.assertEqual(4, len(got))
        self.assertEqual({"deck_only_vs_released"}, {r["arm_pairing"] for r in got})

    def test_other_cards_another_list_or_none_recorded_are_refused(self):
        def other_cards(g, s, d):
            return {**d, "cards": {**d["cards"], "Extra Card": 1}} if d else d

        def other_name(g, s, d):
            return {**d, "name": "another"} if d else d

        def box(g, s, d):
            return None

        def absent(g, s, d):
            return "absent"

        def list_on_other(g, s, d):
            return {"name": "x", "cards": {}} if s == g["control_seat"] else d

        for fn, msg in (
            (other_cards, "other cards than the design's"),
            (other_name, "played the list 'another'"),
            (box, "played its box deck"),
            (absent, "no deck recorded"),
            (list_on_other, "the design has its box deck"),
        ):
            with (
                self.subTest(fn.__name__),
                self.assertRaisesRegex(ValueError, "did not play the deck the design.*" + msg),
            ):
                E.analysis_rows(mined_rows(self.m, fn), self.m)

    def test_a_community_deck_game_mined_before_the_record_is_read(self):
        m = man("community_deck")
        got = E.analysis_rows(mined_rows(m, lambda g, s, d: "absent"), m)
        self.assertEqual(4, len(got))
        with self.assertRaisesRegex(ValueError, "other cards"):
            E.analysis_rows(mined_rows(m, lambda g, s, d: {**d, "cards": {}} if d else d), m)


class TestDelivery(Base):
    def test_the_deck_fields(self):
        with mock.patch.object(E, "seat_handbook", fake_handbook()):
            m = man("deck_only")
        g = m["games"][0]
        seat, other = g["plan_seat"], g["control_seat"]
        good = fake_handbook()(g, seat)
        self.assertTrue(E.deck_delivery(g, seat, good)["deck_ok"])
        self.assertTrue(E.deck_delivery(g, other, fake_handbook()(g, other))["deck_ok"])
        self.assertFalse(E.deck_delivery(g, seat, fake_handbook(advice=True)(g, seat))["deck_ok"])
        self.assertFalse(E.deck_delivery(g, other, good)["deck_ok"])
        self.assertFalse(E.deck_delivery(g, seat, None)["deck_ok"])
        # the analyze rows from briefs written with the stand-in's handbooks
        bd = self.root / "briefs"
        with mock.patch.object(E, "seat_handbook", fake_handbook()):
            m = E.manifest(rows(), None, brief_dir=str(bd), token_dir="T", workdir_base="W", arm="deck_only",
                           against="released")  # fmt: skip
            E.write_briefs(m, str(bd))
            got = E.delivery_check(m, [])
        self.assertTrue(all(r["deck_ok"] for r in got), got)
        text = E.delivery_text(got)
        self.assertIn("list in brief yes, advice no (as designed)", text)
        self.assertIn("deck box: list in brief no, advice no (as designed)", text)
        cd = E.manifest(rows(), None, brief_dir=str(bd), token_dir="T", workdir_base="W", arm="community_deck",
                        against="released")  # fmt: skip
        E.write_briefs(cd, str(bd))
        r = [x for x in E.delivery_check(cd, []) if x["seat"] == cd["games"][0]["plan_seat"]][0]
        self.assertEqual((True, True, True), (r["deck_list_in_brief"], r["list_advice_in_brief"], r["deck_ok"]))
        self.assertNotIn("deck_ok", E.delivery_check(man("community_seeker"), [])[0], "the other arms: as before")


class TestMineDeck(Base):
    def test_the_seat_switches_deck_is_mined(self):
        sw = {
            "player1": {"game_plan": False, "lessons": False, "deck": "veloma", "deck_cards": {"A": 2}},
            "player2": {"game_plan": False, "lessons": False, "deck": None},
        }
        d = make_folder(self.root, switches=sw)
        r1, r2 = MG.load(d, "player1"), MG.load(d, "player2")
        self.assertEqual({"name": "veloma", "cards": {"A": 2}}, r1["two_seat"]["deck"])
        self.assertIsNone(r2["two_seat"]["deck"])
        self.assertEqual({"name": "veloma", "cards": {"A": 2}}, MG.mine(r1)["deck"])
        self.assertIn("deck", MG.mine(r2))
        self.assertIsNone(MG.mine(r2)["deck"])

    def test_no_deck_seat_no_key(self):
        d = make_folder(self.root)
        r = MG.load(d, "player1")
        self.assertNotIn("deck", r["two_seat"])
        self.assertNotIn("deck", MG.mine(r))


if __name__ == "__main__":
    unittest.main()
