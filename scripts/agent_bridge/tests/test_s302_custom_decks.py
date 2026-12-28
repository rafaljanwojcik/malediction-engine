"""S302 (community content step 3): a seat plays a community deck list instead of its Seeker's box deck.

1. community_decks.json: per Seeker key, its lists by name (thundersteps, polinore, jonru, griza), each a legal deck by
   data/card_database.json (two_seats.deck_problems), each with its source.
2. two_seats.deck_problems / community_list: an unknown card, an illegal copy count, a card that is no deck card, a
   size outside 30-50, an unknown list name: a plain error before any game.
3. two_seats.seat_switches: --deck-seat / --deck-list; without them the switches are as before (no "deck" key);
   arm_of gives "community_deck" for a community seat with a list.
4. The handbook: a seat with a list reads it and its list-specific advice (DECKS_COMMUNITY.md "## list advice":
   only the lines whose cards the list holds); S350: the Seeker's guide section is filtered for the list
   (core.list_guide_section); every other handbook is byte for byte as before. The section never
   shows as a Seeker's guide.
5. eval_pairs: `--arm community_deck` (label csd): community_seeker's switches plus --deck-seat X --deck-list <the
   treated Seeker's first list>; the untreated seat's handbook is the community_seeker arm's; the manifest records
   each seat's list and card counts.
6. Core: the seat's own ranged share and the plan's own list read the list it plays, not the box list.
7. A real two-seat game (the play console): the seat's own `deck` (with its hand) is the list; the other seat's `deck
   enemy` reports the list hidden (ruling 24), never the box list; the summary records the list.

    python -m unittest scripts.agent_bridge.tests.test_s302_custom_decks
"""

from __future__ import annotations

import collections
import contextlib
import os
import shutil
import sys
import tempfile
import types
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
import core as C  # noqa: E402
import eval_pairs as E  # noqa: E402
import two_seats as T  # noqa: E402

VELOMA = "veloma-oct-2026"
NARTAK = "guide-built"
MORRIDA = "price-of-devotion-article"
NO_LIST = "sigrith"  # a Seeker with no community deck list


def clean_env() -> None:
    for k in list(os.environ):
        if k.startswith("AGENT_BRIDGE_"):
            del os.environ[k]


class TestCommunityDecksFile(unittest.TestCase):
    def test_the_six_seekers_and_their_first_lists(self):
        d = T.community_decks()
        self.assertEqual(["thundersteps", "polinore", "jonru", "griza", "nartak", "morrida"], list(d))
        self.assertEqual(VELOMA, next(iter(d["thundersteps"])))
        self.assertEqual("player4-oct-2026", next(iter(d["polinore"])))
        self.assertEqual("guide", next(iter(d["jonru"])))
        self.assertEqual("pat-sept-2026", next(iter(d["griza"])))
        self.assertEqual(NARTAK, next(iter(d["nartak"])))
        self.assertEqual(MORRIDA, next(iter(d["morrida"])))
        self.assertEqual(3, len(d["thundersteps"]))
        self.assertEqual(3, len(d["polinore"]))
        self.assertEqual(2, len(d["griza"]))
        self.assertEqual(1, len(d["nartak"]))
        self.assertEqual(1, len(d["morrida"]))
        # a Seeker that really has no list (the "no list" checks below use it)
        self.assertNotIn(NO_LIST, d)

    def test_every_list_is_legal_and_credited(self):
        for seeker, lists in T.community_decks().items():
            self.assertIn(seeker, E.SEEKERS)
            for name, entry in lists.items():
                self.assertEqual([], T.deck_problems(entry["cards"]), f"{seeker}/{name}")
                self.assertEqual(30, sum(entry["cards"].values()), f"{seeker}/{name}")
                self.assertIn("Malediction Stats", entry["source"], f"{seeker}/{name}")
                self.assertNotRegex(entry["source"], r"[A-Za-z]:[\\/]|Users", "no local path in the source")


class TestDeckChecks(unittest.TestCase):
    def cards(self) -> dict:
        return dict(T.community_list("thundersteps")["cards"])

    def test_legal(self):
        self.assertEqual([], T.deck_problems(self.cards()))

    def test_unknown_card(self):
        c = self.cards()
        c["Paxos Gorehorne"] = c.pop("Paxos Gorehorn")
        bad = T.deck_problems(c)
        self.assertTrue(any("unknown card 'Paxos Gorehorne'" in b for b in bad), bad)

    def test_copy_limits_by_rank(self):
        for card, n in (("Tarok Beast", 4), ("Boneclaw Raider", 3), ("Ymirian Rage", 2)):
            c = self.cards()
            c[card] = n
            bad = T.deck_problems(c)
            self.assertTrue(any(card in b and "copies" in b for b in bad), (card, bad))

    def test_not_a_deck_card_and_size_and_counts(self):
        for card in ("Ring of Time", "Thundersteps", "Storm's Eye"):
            c = self.cards()
            c["Scout's Boots"] = 1
            c[card] = 1
            self.assertTrue(any(card in b and "not a deck card" in b for b in T.deck_problems(c)), card)
        c = self.cards()
        del c["Scout's Boots"]
        self.assertTrue(any("holds 28 cards" in b for b in T.deck_problems(c)))
        for n in (0, 1.5, True, "2"):
            c = self.cards()
            c["Scout's Boots"] = n
            self.assertTrue(T.deck_problems(c), n)

    def test_community_list_names(self):
        self.assertEqual(VELOMA, T.community_list("thundersteps")["name"])
        self.assertEqual(VELOMA, T.community_list("thundersteps", "first")["name"])
        self.assertEqual("guide-budget", T.community_list("thundersteps", "guide-budget")["name"])
        with self.assertRaisesRegex(ValueError, "no community deck list 'nope'.*veloma-oct-2026"):
            T.community_list("thundersteps", "nope")
        with self.assertRaisesRegex(ValueError, "no community deck list for sigrith"):
            T.community_list(NO_LIST)

    def test_an_illegal_file_entry_is_refused(self):
        bad = {"thundersteps": {"x": {"source": "s", "cards": {"Tarok Beast": 4}}}}
        with (
            mock.patch.object(T, "community_decks", return_value=bad),
            self.assertRaisesRegex(ValueError, "not a legal deck.*Tarok Beast: 4 copies"),
        ):
            T.community_list("thundersteps")


class TestSeatSwitches(unittest.TestCase):
    def test_no_deck_flag_no_deck_key(self):
        self.assertIsNone(T.seat_switches(True))
        sw = T.seat_switches(True, community_seat="p1", community_mode="seeker")
        self.assertNotIn("deck", sw["player1"])
        self.assertEqual(sw, T.seat_switches_base(True, community_seat="p1", community_mode="seeker"))

    def test_deck_seat(self):
        sw = T.seat_switches(True, community_seat="p1", community_mode="seeker", deck_seat="p1")
        self.assertEqual("first", sw["player1"]["deck"])
        self.assertIsNone(sw["player2"]["deck"])
        sw = T.seat_switches(
            True, deck_seat="both", deck_list="p1=guide-budget", seekers={"player1": "thundersteps", "player2": "jonru"}
        )
        self.assertEqual("guide-budget", sw["player1"]["deck"])
        self.assertEqual("guide", sw["player2"]["deck"])
        self.assertEqual({"game_plan": False, "lessons": False, "deck": "guide"}, sw["player2"])

    def test_errors_before_any_game(self):
        with self.assertRaisesRegex(ValueError, "add --deck-seat"):
            T.seat_switches(True, deck_list="guide")
        with self.assertRaisesRegex(ValueError, "add --two-seats"):
            T.seat_switches(False, deck_seat="p1")
        with self.assertRaisesRegex(ValueError, "--deck-seat takes one of"):
            T.seat_switches(True, deck_seat="p3")
        with self.assertRaisesRegex(ValueError, "no community deck list for sigrith"):
            T.seat_switches(True, deck_seat="p2", seekers={"player1": "thundersteps", "player2": NO_LIST})
        with self.assertRaisesRegex(ValueError, "--deck-list takes NAME or p1=NAME"):
            T.seat_switches(True, deck_seat="p1", deck_list="p3=x")

    def test_arm_of(self):
        sw = T.seat_switches(True, lookups_seat="none", guide_seat="both", community_seat="p1", community_mode="seeker")
        self.assertEqual("community_seeker", T.arm_of(sw["player1"]))
        sw = T.seat_switches(
            True,
            lookups_seat="none",
            guide_seat="both",
            community_seat="p1",
            community_mode="seeker",
            deck_seat="p1",
            seekers={"player1": "thundersteps", "player2": "polinore"},
        )
        self.assertEqual("community_deck", T.arm_of(sw["player1"]))
        self.assertEqual("released", T.arm_of(sw["player2"]))
        self.assertIn("deck list veloma-oct-2026", T.switches_line(sw))


def list_base(seeker: str, name: str) -> str:
    """S350 (step 13 CT9): the handbook a list seat reads before its list block: the plain one with the Seeker's guide
    section filtered for the list (core.list_guide_section); every other part byte for byte as before."""
    base = C.handbook_text(seeker, community="seeker", live=False, lookups=False)
    key = C.seeker_key(seeker) or seeker
    sec = C._deck_section(key, C.tuned_guides_on(), "seeker")
    e = C.community_deck_entry(key, name)
    assert sec and e and sec in base, (seeker, name)
    return base.replace(sec, C.list_guide_section(sec, key, e["cards"]), 1)


class TestHandbook(unittest.TestCase):
    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()
        clean_env()

    def tearDown(self):
        self._env.stop()

    def test_the_list_block(self):
        base = list_base("thundersteps", VELOMA)
        hb = C.handbook_text("thundersteps", community="seeker", live=False, lookups=False, deck_list=VELOMA)
        self.assertTrue(hb.startswith(base.rstrip("\n")), "the list block comes after everything else")
        block = hb[len(base.rstrip("\n")) :]
        self.assertIn("YOUR DECK LIST: veloma-oct-2026", block)
        self.assertIn("Malediction Stats meta report Oct-Nov 2026", block)
        self.assertIn("3x Paxos Gorehorn", block)
        self.assertIn("2x Scout's Boots", block)
        # the list's own advice: a line only when the list holds its cards
        self.assertIn("Hit and Run", block)  # Scout's Boots
        self.assertIn("Frenzied", block)  # Paxos Gorehorn
        budget = C.handbook_text(
            "thundersteps", community="seeker", live=False, lookups=False, deck_list="guide-budget"
        )
        self.assertNotIn("Frenzied", budget[len(base.rstrip("\n")) :])  # no Paxos Gorehorn in the budget list
        self.assertNotIn("{", block)  # the card tags are not shown
        for line in block.splitlines():
            self.assertNotRegex(line, r"\b(must|always|never)\b(?! a reason)", "suggestions, never orders")

    def test_every_list_seeker_has_advice_and_no_list_no_block(self):
        for seeker, lists in T.community_decks().items():
            for name in lists:
                hb = C.handbook_text(seeker, community="seeker", live=False, lookups=False, deck_list=name)
                self.assertIn(f"YOUR DECK LIST: {name}", hb)
                self.assertIn("LIST ADVICE", hb, f"{seeker}/{name}")
        plain = C.handbook_text("thundersteps", community="seeker", live=False, lookups=False)
        self.assertNotIn("YOUR DECK LIST", plain)
        self.assertEqual(
            plain, C.handbook_text("thundersteps", community="seeker", live=False, lookups=False, deck_list=None)
        )

    def test_the_section_is_no_seekers_guide(self):
        text = C.DECKS_COMMUNITY_PATH.read_text(encoding="utf-8")
        self.assertIn("\n## list advice\n", text)
        for key in E.SEEKERS:
            sec = C._deck_section(key, True, "seeker")
            self.assertNotIn("## list advice", sec, key)
            self.assertNotIn("LIST ADVICE", sec, key)
        # the last Seeker's section ends where it always did (the new section is not the file's last)
        self.assertTrue(C._deck_section("thundersteps", True, "seeker").rstrip().endswith("slowing down to heal."))

    def _block(self, seeker: str, name: str) -> str:
        base = list_base(seeker, name)
        hb = C.handbook_text(seeker, community="seeker", live=False, lookups=False, deck_list=name)
        self.assertTrue(hb.startswith(base.rstrip("\n")))
        return hb[len(base.rstrip("\n")) :]

    def test_the_nartak_list_advice(self):
        block = self._block("nartak", NARTAK)
        self.assertIn("LIST ADVICE", block)
        # said plainly in the advice (not only in the list's source line): built from the guide's named cards
        advice = block.split("LIST ADVICE", 1)[1]
        self.assertIn("built for these test games from the cards the Malediction Stats Nar'Tak guide names", advice)
        self.assertIn("the guide prints no full list", advice)
        for phrase in ("Relocate 2", "Valorous Command (2", "Trial of Stone (2)", "Battle Cry", "Adrenaline Rush (3)",
                       "Rogarth, the Breaker (POW 6", "Ward of Valcaris (3", "Herald of Salvation", "Valcarist Priests",
                       "Tarok Beast (SPD 10)"):  # fmt: skip
            self.assertIn(phrase, block)
        self.assertNotIn("{", block)
        for line in block.splitlines():
            self.assertNotRegex(line, r"\b(must|always|never)\b(?! a reason)", "suggestions, never orders")

    def test_the_morrida_list_advice(self):
        block = self._block("morrida", MORRIDA)
        self.assertIn("LIST ADVICE", block)
        for phrase in ("Disgraced Kinship (Onslaught", "Pact of Demise (2)", "Rippling Potential (5)", "Runefold Ward (4)",
                       "Neutralizing Ward (3)", "Gateway Guardian (9", "Demanifest (6)"):  # fmt: skip
            self.assertIn(phrase, block)
        self.assertNotIn("{", block)
        for line in block.splitlines():
            self.assertNotRegex(line, r"\b(must|always|never)\b(?! a reason)", "suggestions, never orders")

    def test_new_list_advice_is_live_and_its_numbers_are_printed(self):
        """Every line of the two new blocks shows for its list (its braced cards are all on it), and its numbers are the
        printed ones: `Card (N` an echo cost, `Card (... STAT N` a stat, `Skill N` a level a card on the list prints."""
        import json
        import re

        root = HERE.parents[1]
        db = {c["name"]: c for c in json.loads((root / "data" / "card_database.json").read_text("utf-8"))["cards"]}
        skills = json.loads((root / "data" / "skill_taxonomy.json").read_text("utf-8"))
        stat = {"POW": "power_hit", "SPD": "speed", "DEF": "defense", "RNG": "range", "ACC": "accuracy"}
        text = C.DECKS_COMMUNITY_PATH.read_text(encoding="utf-8")
        for seeker, name in (("nartak", NARTAK), ("morrida", MORRIDA)):
            cards = T.community_list(seeker, name)["cards"]
            sec = text.split("\n## list advice\n", 1)[1].split("\n## ", 1)[0]
            blk = sec.split(f"\n### {seeker}\n", 1)[1].split("\n### ", 1)[0]
            lines = [x for x in blk.split("\n") if x.startswith("- ")]
            self.assertGreaterEqual(len(lines), 6, seeker)
            self.assertEqual(
                len(lines), len(C._list_advice(seeker, cards)), f"{seeker}: a line for cards not on the list"
            )
            printed = {(sk["name"], str(sk.get("level"))) for c in cards for sk in (db[c].get("skills") or [])}
            checked = 0

            def card_at_end(run: str):
                """The card name a run of words ends with (its longest such suffix; a plural too), or None."""
                words = run.strip().split(" ")
                for i in range(len(words)):
                    for name in (" ".join(words[i:]), " ".join(words[i:])[:-1]):
                        if name in db:
                            return name
                return None

            for line in lines:
                for m in re.finditer(r"([A-Za-z' ,-]+) \((\d+)[:;)]", line):
                    card = card_at_end(m.group(1))
                    if card:
                        self.assertEqual(int(m.group(2)), db[card]["echo_cost"], (seeker, line))
                        checked += 1
                for m in re.finditer(r"([A-Za-z' ,-]+) \(([^)]*)\)", line):
                    card = card_at_end(m.group(1))
                    if card:
                        for st, n in re.findall(r"\b(POW|SPD|DEF|RNG|ACC) (\d+)", m.group(2)):
                            self.assertEqual(int(n), db[card]["stats"][stat[st]], (seeker, card, st, line))
                            checked += 1
                for sk, lv in re.findall(r"([A-Z][A-Za-z']+(?: [A-Z][A-Za-z']+)?) (\d+)\b", line):
                    if sk in skills:
                        self.assertIn((sk, lv), printed, (seeker, sk, lv, line))
                        checked += 1
            self.assertGreaterEqual(checked, 7, seeker)

    def test_seat_handbook_kw(self):
        core = types.SimpleNamespace(
            two_seat=True,
            seat_switched=True,
            plan_switch=False,
            lessons_switch=False,
            lookups_switch=False,
            guide_switch=True,
            community_switch="seeker",
            deck_switch={"seeker": "thundersteps", "name": VELOMA, "cards": {}},
        )
        self.assertEqual(VELOMA, C.seat_handbook_kw(core)["deck_list"])
        core.deck_switch = None
        self.assertNotIn("deck_list", C.seat_handbook_kw(core))
        del core.deck_switch
        self.assertNotIn("deck_list", C.seat_handbook_kw(core))


class TestEvalPairs(unittest.TestCase):
    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()
        clean_env()

    def tearDown(self):
        self._env.stop()

    def man(self, arm: str, pairs=(("thundersteps", "polinore", 1),)) -> dict:
        rows = E.design(list(pairs), 1, seed=90001, stride=1)
        return E.manifest(rows, None, token_dir="T", workdir_base="W", arm=arm, against="released")

    def test_the_arm(self):
        self.assertIn("community_deck", E.ARMS)
        self.assertEqual("community_deck_vs_released", E.arm_pairing("community_deck", "released"))
        csd, csr = self.man("community_deck"), self.man("community_seeker")
        for g, h in zip(csd["games"], csr["games"], strict=True):
            self.assertTrue(g["label"].endswith("csd" + g["label"][-2:]), g["label"])
            seat = g["plan_seat"]
            other = "player2" if seat == "player1" else "player1"
            a = g["args"]
            self.assertEqual("seeker", a[a.index("--community-mode") + 1])
            self.assertEqual(a[a.index("--community-seat") + 1], a[a.index("--deck-seat") + 1])
            first = next(iter(T.community_decks()[g["seekers"][seat]]))
            self.assertEqual(first, a[a.index("--deck-list") + 1])
            # the args are community_seeker's plus the deck flags (and the label)
            rest = [x for x in a if x not in ("--deck-seat", "--deck-list", first, a[a.index("--deck-seat") + 1])]
            ref = [x for x in h["args"] if x != a[a.index("--deck-seat") + 1]]
            self.assertEqual([x.replace("csd", "csr") for x in rest], ref)
            # the untreated seat: byte for byte the community_seeker arm's handbook, no list
            self.assertEqual(h["handbooks"][other], g["handbooks"][other])
            self.assertIsNone(g["decks"][other])
            # the treated seat: its list and card counts in the manifest, its handbook with the list block
            self.assertEqual(first, g["decks"][seat]["name"])
            self.assertEqual(30, sum(g["decks"][seat]["cards"].values()))
            self.assertNotEqual(h["handbooks"][seat], g["handbooks"][seat])
            self.assertIn("YOUR DECK LIST", E.seat_handbook(g, seat))
            self.assertEqual("community_deck", g["seat_arms"][seat])
        self.assertNotIn("decks", csr["games"][0], "the other arms' manifests are as before")
        self.assertEqual("csd", E.word_of(csd["games"][0]["label"]))

    def test_a_seeker_without_a_list_is_refused(self):
        with self.assertRaisesRegex(ValueError, "no community deck list for sigrith"):
            self.man("community_deck", ((NO_LIST, "polinore", 1),))

    def test_brief_and_design_flags(self):
        g = self.man("community_deck")["games"][0]
        text = E.brief_text(g, g["plan_seat"], ".")
        self.assertNotIn("`threats`", text)
        self.assertIn("community_deck", E.ARM_TEXT)
        self.assertIn("community_deck_vs_released", E.AP_TEXT)


class TestCoreOwnList(unittest.TestCase):
    def test_own_share_and_plan_list_read_the_played_list(self):
        core = C.Core(mock.MagicMock(), two_seat=True)
        lst = T.community_list("thundersteps")
        core.set_seat_switches(False, False, community="seeker", deck=lst)
        self.assertEqual(lst, core.deck_switch)
        want = C.ranged_share(lst["cards"])
        self.assertEqual(want, core._own_share_now({"me": {"seeker": "Thundersteps", "hand": []}}))
        core.set_seat_switches(False, False, deck=False)
        self.assertIsNone(core.deck_switch)
        self.assertIn("deck_switch", C.Core.KEEP_ACROSS_GAMES)


class FakeAd:
    def __init__(self, reply='{"ok":true,"seats":{}}'):
        self.n, self.inflight, self.sent, self.reply = 1, None, [], reply

    def _send(self, src):
        self.n += 1
        self.sent.append(src)
        return self.n

    def _wait(self, n, t):
        return self.reply

    def _parse(self, text, n):
        import json

        return json.loads(text)


class TestSetDecks(unittest.TestCase):
    def game(self, reply='{"ok":true,"seats":{}}'):
        g = T.TwoSeatGame.__new__(T.TwoSeatGame)
        import threading

        g.ad, g.io, g.dir, g.decks = FakeAd(reply), threading.Lock(), tempfile.mkdtemp(prefix="s302_"), {}
        g.cfg = {"p1": "thundersteps:hard", "p2": "polinore:hard"}
        return g

    def test_written_as_data_and_sent(self):
        g = self.game()
        try:
            self.assertEqual({"player1": "thundersteps", "player2": "polinore"}, g.seekers())
            lst = T.community_list("thundersteps")
            g.set_decks({"player1": lst})
            import json

            data = json.loads((Path(g.dir) / "decks.json").read_text(encoding="utf-8"))
            self.assertEqual({"name": VELOMA, "cards": lst["cards"]}, data["player1"])
            self.assertIsNone(data["player2"])
            self.assertEqual(1, len(g.ad.sent))
            self.assertIn("GAME_REF.set_seat_decks_file(", g.ad.sent[0])
            self.assertNotIn("Paxos", g.ad.sent[0], "the cards are data, not Lua source")
            self.assertEqual(VELOMA, g.decks["player1"]["name"])
        finally:
            shutil.rmtree(g.dir, ignore_errors=True)

    def test_refused(self):
        g = self.game('{"error":"deck list for player1: no"}')
        try:
            with self.assertRaisesRegex(RuntimeError, "refused the deck lists: deck list for player1"):
                g.set_decks({"player1": T.community_list("thundersteps")})
            g2 = self.game()
            g2.ad.n = 3
            with self.assertRaisesRegex(RuntimeError, "before the game's first request"):
                g2.set_decks({"player1": T.community_list("thundersteps")})
            shutil.rmtree(g2.dir, ignore_errors=True)
        finally:
            shutil.rmtree(g.dir, ignore_errors=True)


class TestLiveTwoSeatGame(unittest.TestCase):
    """A real console game: player1 plays the Veloma list, player2 the Polinore box deck."""

    @classmethod
    def setUpClass(cls):
        from session import two_seat_sessions

        cls._env = mock.patch.dict(os.environ, {})
        cls._env.start()
        clean_env()
        cls.tmp = tempfile.mkdtemp(prefix="s302_live_")
        cls.game, cls.ss = two_seat_sessions("thundersteps", "polinore", seed=5, workdir=cls.tmp)
        try:
            sw = T.seat_switches(
                True,
                lookups_seat="none",
                guide_seat="both",
                community_seat="p1",
                community_mode="seeker",
                deck_seat="p1",
                seekers=cls.game.seekers(),
            )
            T.apply_seat_switches(cls.game, cls.ss, sw)
            for _ in range(40):
                got = [cls.game.request(s, {"op": "decision"}) for s in T.SEATS]
                if any(r.get("status") == "decision" for r in got):
                    break
        except BaseException:
            cls.tearDownClass()
            raise

    @classmethod
    def tearDownClass(cls):
        for s in cls.ss.values():
            if s.core is not None:
                with contextlib.suppress(Exception):
                    s.call("stop")
        with contextlib.suppress(Exception):
            cls.game.stop()
        cls._env.stop()
        shutil.rmtree(cls.tmp, ignore_errors=True)

    def test_own_deck_is_the_list(self):
        ad = self.ss["player1"].core.adapter
        q = ad.query("deck")
        have = collections.Counter()
        for c in q.get("cards") or []:
            have[c["card"]] += c["n"]
        for h in (ad.view().get("me") or {}).get("hand") or []:
            have[h.get("card") if isinstance(h, dict) else h] += 1
        self.assertEqual(collections.Counter(T.community_list("thundersteps")["cards"]), have)

    def test_the_enemy_list_is_hidden_and_the_box_list_public(self):
        q = self.ss["player2"].core.adapter.query("deck", name="enemy")
        self.assertFalse(q.get("standard"), q.get("text"))
        self.assertIn("custom deck list", q.get("text") or "")
        q1 = self.ss["player1"].core.adapter.query("deck", name="enemy")
        self.assertTrue(q1.get("standard"), q1.get("text"))

    def test_the_record(self):
        sw = self.game.seat_switches
        self.assertEqual(VELOMA, sw["player1"]["deck"])
        self.assertEqual(30, sum(sw["player1"]["deck_cards"].values()))
        self.assertEqual("community_deck", sw["player1"]["arm"])
        self.assertIsNone(sw["player2"]["deck"])
        self.assertIn("YOUR DECK LIST: veloma-oct-2026", self.ss["player1"].call("handbook", {}))
        self.assertNotIn("YOUR DECK LIST", self.ss["player2"].call("handbook", {}))


if __name__ == "__main__":
    unittest.main()
