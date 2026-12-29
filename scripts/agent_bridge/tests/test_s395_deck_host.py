"""S395: the host's deck file and deck advice switches (eval_pairs' deck_only / ranked_deck arms).

1. two_seats: `community_decks(path)` / `community_list(..., path=)` read a deck list file of community_decks.json's
   shape (default community_decks.json); `seat_switches(..., deck_file=, deck_advice=)` stores both on each deck seat
   (either without --deck-seat is an error); `seat_decks` reads each list from its seat's file and returns "file"
   (the file's name) and "advice"; `apply_seat_switches` records `deck_file` and `deck_advice`; `arm_of` names
   community_plan_deck, deck_only and ranked_deck.
2. cli.py `serve --deck-file PATH --deck-advice on|off` passes both through.
3. core: `handbook_text` / `deck_list_block` / `seat_handbook_kw` work from the resolved list (its cards and source,
   `deck_entry`), with `deck_advice` False leaving out the LIST ADVICE lines; the guide filter (list_guide_section)
   reads the resolved list's cards. Every existing deck handbook is byte for byte as before (pinned sha256).

    python -m unittest scripts.agent_bridge.tests.test_s395_deck_host
"""

from __future__ import annotations

import contextlib
import hashlib
import io
import json
import os
import sys
import tempfile
import types
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import cli  # noqa: E402
import core as C  # noqa: E402
import two_seats as T  # noqa: E402

SEEKERS = {"player1": "thundersteps", "player2": "jonru"}
RANKED_TS = "thundersteps-ranked-1"
RANKED_JONRU = "jonru-ranked-1"

# sha256 of each community list's handbook, computed from the code before S395 (the community_deck seat: tuned guide,
# community "seeker", lookups off, headless; and the community_plan_deck seat: plan, lessons, lookups, mode "plan").
# A change to HANDBOOK*.md / DECKS*.md / community_decks.json moves these on purpose: recompute them from the code
# path that did not change (handbook_text with the list's name) and check the diff is that file's.
PINNED = {
    ("thundersteps", "veloma-oct-2026"): ("42d4e140e9d68a9fc7ec90a2c31ee55b3bc8fc1367d20874e2674cec13e8b382", "fb94f03a8331c9b401874837cdd454be29c52950cf204228897323fdd200e5a5"),
    ("thundersteps", "victusdrake-sept-2026"): ("26f2661f9293ad92f246b10fbcb2d0b7b9626a5aacd2a17316bb128807d5bb00", "649039b09f1591aa5701ec57720b1e7f5c2ba333f68767437e9262cf6d94cc1c"),
    ("thundersteps", "guide-budget"): ("35c797128d78b63054844fb0442bb49180d95b3f745f732be152e7796ccdd202", "8e49982f17c7e352cd1379ab6b218c14a63d09dad7a30a176011c93d4fb1a62f"),
    ("polinore", "player4-oct-2026"): ("6da70a5f43ab9cc43e1d60acd0d9ea2a5c367956204bedcc1acd8f9104eea9f1", "f4130ad1871f3bd287f43f6ae1c5cfb8489f80c25f46da6552ca08a7f853f717"),
    ("polinore", "guide-unlimited"): ("81a249a93625d9a517fd177401ed50dcd7543d22f70c8401ca2cfb8e0687f276", "a77cf2583de4d3da4092fd3352fc202401e429705cdab140b2d238c211c66990"),
    ("polinore", "guide-budget"): ("fe15eca3d03d0f0168eab29966d0ff21f803ebdd87900c80012e730fde28615e", "422a21d165c9acb18583e7dbd707e45ddc4d3b4d3a9ff1510df3ff3e24fbe9b7"),
    ("jonru", "guide"): ("05cd8d72084d359ef45dfa3b88203719967cc562b8bd82034c0bd1d285a065e4", "7fa4a74c774f6d791705bc44b1be7005c3619ddebe9cf7339ccbe36425ca3641"),
    ("griza", "pat-sept-2026"): ("306f5ee449bc2561cb327c2ee8a8999a450c129ea15b23d0b0ce8b51794e9f95", "2375dccbd2c84ab583921c0312c6b2abe019829a7e4fbbc81f1c355a6087929a"),
    ("griza", "convoke-article"): ("f5362b51b644948e6584b8460e7fa26b50f2f4efe8898951262d8651d59a7f97", "9bd725c3efc421fca850a6444bb08004e8f3bef45811ca121bac180ecd2253a5"),
    # AMENDED S407 (owner, 2026-12-29): the list's source credit reworded ("Built from the card choices in the
    # Malediction Stats Nar'Tak guide ..."), and her timing line leads with the guide's win-by-round-3 plan
    ("nartak", "guide-built"): ("434cec172d21254cb0acf1c6850a96f9fec4d2d078c272b6f1430fc106a5fd16", "47fdd3e277a0d6389919e5ef2fdb7dec8948f7059312db9b4eeb5c02b52c2cc0"),
    ("morrida", "price-of-devotion-article"): ("ff658a53439ec6470229834686f34633a1869cea8f62b5b6ce60ff6140422ca5", "ac151ae3c16a11fe02f4b82f7062e3126fe5bf8922093a6c55570dda9fb87c2e"),
}  # fmt: skip


def sha(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def clean_env() -> None:
    for k in list(os.environ):
        if k.startswith("AGENT_BRIDGE_"):
            del os.environ[k]


def seat_core(deck, plan_mode: bool = False) -> types.SimpleNamespace:
    """A two-seat seat's Core as eval_pairs.seat_handbook builds it: the csd seat (or the cpd seat, `plan_mode`)."""
    return types.SimpleNamespace(
        two_seat=True,
        seat_switched=True,
        plan_switch=plan_mode,
        lessons_switch=plan_mode,
        lookups_switch=plan_mode,
        guide_switch=True,
        community_switch="plan" if plan_mode else "seeker",
        deck_switch=deck,
    )


def ranked_fixture(path: Path, seekers=("thundersteps", "jonru")) -> Path:
    """A ranked deck file in community_decks.json's shape: another community list's cards under a new name."""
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


class Base(unittest.TestCase):
    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()
        clean_env()
        self.tmp = tempfile.TemporaryDirectory(ignore_cleanup_errors=True)
        self.root = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()
        self._env.stop()


class TestTodaysHandbooksUnchanged(Base):
    def test_every_list_handbook_is_byte_for_byte_as_before(self):
        have = {(k, n) for k, lists in T.community_decks().items() for n in lists}
        self.assertEqual(set(PINNED), have, "a list was added or renamed: pin its handbook")
        self.assertEqual(6, len({k for k, _ in PINNED}))
        for (seeker, name), (csd, cpd) in PINNED.items():
            with self.subTest(seeker=seeker, name=name):
                lst = T.community_list(seeker, name)
                # the host's resolved list, as apply_seat_switches gives it to the Core (seat_decks: file and advice)
                dk = T.seat_decks({"player1": {"deck": name}}, {"player1": seeker})["player1"]
                for d in (lst, dk):
                    self.assertEqual(csd, sha(C.handbook_text(seeker, **C.seat_handbook_kw(seat_core(d)))))
                    self.assertEqual(cpd, sha(C.handbook_text(seeker, **C.seat_handbook_kw(seat_core(d, True)))))
                # by name (the pre-S395 call) and by the resolved list: the same text
                by_name = C.handbook_text(seeker, community="seeker", live=False, lookups=False, deck_list=name)
                by_list = C.handbook_text(
                    seeker,
                    community="seeker",
                    live=False,
                    lookups=False,
                    deck_list=name,
                    deck_entry={"cards": lst["cards"], "source": lst["source"]},
                )
                self.assertEqual(by_name, by_list)
                self.assertEqual(
                    by_name,
                    C.handbook_text(
                        seeker, community="seeker", live=False, lookups=False, deck_list=name, deck_advice=True
                    ),
                )

    def test_a_box_deck_seat_has_no_deck_keys(self):
        kw = C.seat_handbook_kw(seat_core(None))
        for k in ("deck_list", "deck_entry", "deck_advice"):
            self.assertNotIn(k, kw)


class TestCommunityListFile(Base):
    def test_the_default_file_is_todays(self):
        self.assertEqual(T.community_decks(), T.community_decks(T.COMMUNITY_DECKS_PATH))
        self.assertEqual(T.community_list("jonru"), T.community_list("jonru", path=T.COMMUNITY_DECKS_PATH))

    def test_another_file(self):
        f = ranked_fixture(self.root / "ranked.json")
        self.assertEqual({"thundersteps", "jonru"}, set(T.community_decks(f)))
        lst = T.community_list("thundersteps", path=f)
        self.assertEqual(RANKED_TS, lst["name"])
        self.assertEqual("ranked, 7 games", lst["source"])
        self.assertEqual(T.community_decks()["thundersteps"]["victusdrake-sept-2026"]["cards"], lst["cards"])
        self.assertEqual(RANKED_TS, T.community_list("thundersteps", "first", path=str(f))["name"])

    def test_plain_errors(self):
        with self.assertRaisesRegex(ValueError, "no deck list file .*nothere.json"):
            T.community_list("thundersteps", path=self.root / "nothere.json")
        (self.root / "bad.json").write_text("{", encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "bad.json is not JSON"):
            T.community_list("thundersteps", path=self.root / "bad.json")
        (self.root / "list.json").write_text("[1]", encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "holds no object of Seekers"):
            T.community_list("thundersteps", path=self.root / "list.json")
        f = ranked_fixture(self.root / "only_jonru.json", seekers=("jonru",))
        with self.assertRaisesRegex(ValueError, r"no community deck list for thundersteps \(only_jonru.json has"):
            T.community_list("thundersteps", path=f)
        # today's message for today's file
        with self.assertRaisesRegex(ValueError, r"no community deck list for sigrith \(community_decks.json has"):
            T.community_list("sigrith")


class TestSeatSwitches(Base):
    def test_deck_file_and_advice_on_the_deck_seats(self):
        f = ranked_fixture(self.root / "ranked.json")
        sw = T.seat_switches(True, deck_seat="p1", deck_file=str(f), deck_advice="off", seekers=SEEKERS)
        self.assertEqual(RANKED_TS, sw["player1"]["deck"])
        self.assertEqual((str(f), False), (sw["player1"]["deck_file"], sw["player1"]["deck_advice"]))
        self.assertIsNone(sw["player2"]["deck"])
        self.assertNotIn("deck_file", sw["player2"])
        self.assertNotIn("deck_advice", sw["player2"])
        both = T.seat_switches(True, deck_seat="both", deck_file=str(f), deck_advice=True, seekers=SEEKERS)
        self.assertEqual((RANKED_TS, RANKED_JONRU), (both["player1"]["deck"], both["player2"]["deck"]))
        self.assertTrue(both["player2"]["deck_advice"])
        on = T.seat_switches(True, deck_seat="p2", deck_advice="on")
        self.assertIs(True, on["player2"]["deck_advice"])
        self.assertNotIn("deck_file", on["player2"])

    def test_without_the_flags_the_switches_are_as_before(self):
        sw = T.seat_switches(True, deck_seat="p1", seekers=SEEKERS)
        self.assertEqual({"game_plan", "lessons", "deck"}, set(sw["player1"]))
        self.assertEqual({"game_plan", "lessons", "deck"}, set(sw["player2"]))

    def test_refusals(self):
        with self.assertRaisesRegex(ValueError, "--deck-file .*add --deck-seat"):
            T.seat_switches(True, deck_file="F.json")
        with self.assertRaisesRegex(ValueError, "--deck-advice .*add --deck-seat"):
            T.seat_switches(True, deck_advice="off")
        with self.assertRaisesRegex(ValueError, "--deck-advice takes on or off"):
            T.seat_switches(True, deck_seat="p1", deck_advice="maybe")
        with self.assertRaisesRegex(ValueError, "no deck list file"):
            T.seat_switches(True, deck_seat="p1", deck_file=str(self.root / "nothere.json"), seekers=SEEKERS)
        f = ranked_fixture(self.root / "only_jonru.json", seekers=("jonru",))
        with self.assertRaisesRegex(ValueError, "no community deck list for thundersteps"):
            T.seat_switches(True, deck_seat="p1", deck_file=str(f), seekers=SEEKERS)

    def test_seat_decks_reads_the_file_and_says_it(self):
        f = ranked_fixture(self.root / "ranked.json")
        sw = T.seat_switches(True, deck_seat="p1", deck_file=str(f), deck_advice="off")
        d = T.seat_decks(sw, SEEKERS)
        self.assertEqual({"player1"}, set(d))
        self.assertEqual((RANKED_TS, "ranked.json", False), (d["player1"]["name"], d["player1"]["file"],
                                                            d["player1"]["advice"]))  # fmt: skip
        self.assertEqual(T.community_list("thundersteps", path=f)["cards"], d["player1"]["cards"])
        plain = T.seat_decks(T.seat_switches(True, deck_seat="p1"), SEEKERS)["player1"]
        self.assertEqual(("community_decks.json", True), (plain["file"], plain["advice"]))
        self.assertEqual(T.community_list("thundersteps"), {k: plain[k] for k in ("seeker", "name", "cards", "source")})


class TestArmOf(Base):
    def test_the_new_arms(self):
        off = {"game_plan": False, "lessons": False, "lookups": False, "guide": True, "community": "off"}
        self.assertEqual("released", T.arm_of(off))
        self.assertEqual("released", T.arm_of({**off, "deck": None}))
        self.assertEqual("deck_only", T.arm_of({**off, "deck": "veloma", "deck_advice": False}))
        self.assertEqual("deck_only", T.arm_of({**off, "deck": "v", "deck_file": "x/community_decks.json"}))
        self.assertEqual("ranked_deck", T.arm_of({**off, "deck": "r", "deck_file": "w/ranked_decks.json"}))
        plan = {"game_plan": True, "lessons": True, "lookups": True, "guide": True, "community": "plan"}
        self.assertEqual("community_plan", T.arm_of(plan))
        self.assertEqual("community_plan_deck", T.arm_of({**plan, "deck": "veloma"}))
        seeker = {**off, "community": "seeker"}
        self.assertEqual("community_deck", T.arm_of({**seeker, "deck": "veloma"}))
        self.assertEqual("community_seeker", T.arm_of(seeker))


class FakeGame:
    def __init__(self):
        self.decks = None

    def seekers(self):
        return dict(SEEKERS)

    def set_decks(self, decks):
        self.decks = decks


class TestApplySeatSwitches(Base):
    def run_apply(self, sw):
        game, rows = FakeGame(), []
        sessions = {
            s: types.SimpleNamespace(
                core=C.Core(mock.MagicMock(), two_seat=True), _trail=lambda k, a, r, s=s: rows.append((s, k, a))
            )
            for s in T.SEATS
        }
        T.apply_seat_switches(game, sessions, sw)
        return game, sessions

    def test_the_record_and_the_handbook(self):
        f = ranked_fixture(self.root / "ranked_decks.json")
        sw = T.seat_switches(
            True,
            plan_seat="none",
            lessons_seat="none",
            lookups_seat="none",
            guide_seat="both",
            community_seat="none",
            deck_seat="p1",
            deck_list=RANKED_TS,
            deck_file=str(f),
            deck_advice="off",
            seekers=SEEKERS,
        )
        game, sessions = self.run_apply(sw)
        r1, r2 = game.seat_switches["player1"], game.seat_switches["player2"]
        self.assertEqual("ranked_deck", r1["arm"])
        self.assertEqual("released", r2["arm"])
        self.assertEqual((RANKED_TS, "ranked_decks.json", False), (r1["deck"], r1["deck_file"], r1["deck_advice"]))
        self.assertEqual(T.community_list("thundersteps", path=f)["cards"], r1["deck_cards"])
        self.assertNotIn("deck_file", r2)
        self.assertEqual(T.community_list("thundersteps", path=f)["cards"], game.decks["player1"]["cards"])
        hb = C.handbook_text("thundersteps", **sessions["player1"].seat_kw)
        self.assertIn("YOUR DECK LIST: " + RANKED_TS + " (30 cards; ranked, 7 games)", hb)
        self.assertNotIn("LIST ADVICE (", hb)
        self.assertNotIn("YOUR DECK LIST", C.handbook_text("jonru", **sessions["player2"].seat_kw))
        self.assertEqual(hb, sessions["player1"].core.handbook("thundersteps"))

    def test_a_community_deck_record_says_its_file(self):
        sw = T.seat_switches(True, community_seat="p1", community_mode="seeker", deck_seat="p1", seekers=SEEKERS)
        game, _ = self.run_apply(sw)
        r1 = game.seat_switches["player1"]
        self.assertEqual(("community_deck", "community_decks.json", True), (r1["arm"], r1["deck_file"],
                                                                          r1["deck_advice"]))  # fmt: skip


class TestHandbook(Base):
    def test_advice_off_keeps_the_list_and_drops_its_advice(self):
        name = T.community_list("thundersteps")["name"]
        kw = {"community": "off", "live": False, "lookups": False, "tuned": True, "plan": False, "lessons": False}
        on = C.handbook_text("thundersteps", deck_list=name, **kw)
        off = C.handbook_text("thundersteps", deck_list=name, deck_advice=False, **kw)
        self.assertIn("LIST ADVICE (", on)
        self.assertNotIn("LIST ADVICE (", off)
        self.assertIn("YOUR DECK LIST: " + name, off)
        head = on.split("\nLIST ADVICE (", 1)[0].rstrip("\n")
        self.assertEqual(head + "\n", off, "the same text, less the blank line and the advice")
        self.assertEqual(head, off.rstrip("\n"))

    def test_the_resolved_list_drives_the_block_and_the_guide_filter(self):
        f = ranked_fixture(self.root / "ranked.json")
        lst = T.community_list("thundersteps", path=f)
        kw = {"community": "off", "live": False, "lookups": False, "tuned": True}
        hb = C.handbook_text(
            "thundersteps", deck_list=lst["name"], deck_entry=lst, deck_advice=False, **kw
        )  # a name community_decks.json does not hold
        self.assertIn(f"YOUR DECK LIST: {RANKED_TS} (30 cards; ranked, 7 games)", hb)
        self.assertIn("Cards: " + ", ".join(f"{n}x {c}" for c, n in lst["cards"].items()), hb)
        sec = C._deck_section("thundersteps", True, "off")
        self.assertIn(C.list_guide_section(sec, "thundersteps", lst["cards"]), hb)
        # by name alone a list community_decks.json does not hold shows nothing (as before)
        self.assertNotIn("YOUR DECK LIST", C.handbook_text("thundersteps", deck_list=RANKED_TS, **kw))
        # the same cards as a community list: the guide filtered the same way
        same = T.community_list("thundersteps", "victusdrake-sept-2026")
        other = C.handbook_text("thundersteps", deck_list=same["name"], deck_advice=False, **kw)
        self.assertEqual(other.split("YOUR DECK LIST")[0], hb.split("YOUR DECK LIST")[0])

    def test_deck_list_block(self):
        lst = T.community_list("thundersteps")
        self.assertEqual(
            C.deck_list_block("thundersteps", lst["name"]), C.deck_list_block("thundersteps", lst["name"], lst)
        )
        no = C.deck_list_block("thundersteps", lst["name"], lst, advice=False)
        self.assertNotIn("LIST ADVICE", no)
        self.assertTrue(C.deck_list_block("thundersteps", lst["name"]).startswith(no.rstrip("\n")))
        self.assertEqual("", C.deck_list_block("thundersteps", "nope"))

    def test_seat_handbook_kw(self):
        lst = {**T.community_list("thundersteps"), "file": "ranked.json", "advice": False}
        kw = C.seat_handbook_kw(seat_core(lst))
        self.assertEqual(lst["name"], kw["deck_list"])
        self.assertEqual({"cards": lst["cards"], "source": lst["source"]}, kw["deck_entry"])
        self.assertIs(False, kw["deck_advice"])
        kw = C.seat_handbook_kw(seat_core({**lst, "advice": True}))
        self.assertNotIn("deck_advice", kw)
        kw = C.seat_handbook_kw(seat_core({"seeker": "thundersteps", "name": "x", "cards": {}}))
        self.assertEqual("x", kw["deck_list"])
        self.assertNotIn("deck_entry", kw, "no cards: the list read by name, as before")


class TestCli(Base):
    def test_serve_passes_both(self):
        got = {}

        def fake(*a, **kw):
            got.update(kw)
            raise ValueError("stop here")

        argv = ["serve", "--two-seats", "--p1-seeker", "thundersteps", "--p2-seeker", "jonru", "--deck-seat", "p1"]
        argv += ["--deck-file", "R.json", "--deck-advice", "off"]
        with mock.patch.object(cli, "seat_switches", side_effect=fake), self.assertRaisesRegex(SystemExit, "stop"):
            cli.main(argv)
        self.assertEqual(("R.json", "off", "p1"), (got["deck_file"], got["deck_advice"], got["deck_seat"]))
        got.clear()
        with mock.patch.object(cli, "seat_switches", side_effect=fake), self.assertRaises(SystemExit):
            cli.main(argv[:8])
        self.assertEqual((None, None), (got["deck_file"], got["deck_advice"]))
        err = io.StringIO()
        with contextlib.redirect_stderr(err), self.assertRaises(SystemExit):
            cli.main([*argv[:8], "--deck-advice", "maybe"])
        self.assertIn("--deck-advice", err.getvalue())

    def test_a_bad_file_stops_the_host_before_any_game(self):
        argv = ["serve", "--two-seats", "--p1-seeker", "thundersteps", "--p2-seeker", "jonru", "--deck-seat", "p1"]
        argv += ["--deck-file", str(self.root / "nothere.json")]
        with (
            mock.patch.object(cli, "two_seat_sessions", side_effect=AssertionError("a game was started")),
            self.assertRaisesRegex(SystemExit, "no deck list file"),
        ):
            cli.main(argv)


if __name__ == "__main__":
    unittest.main()
