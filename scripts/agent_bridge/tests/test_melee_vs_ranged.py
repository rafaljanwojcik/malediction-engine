"""The orientation hint `melee_vs_ranged` (docs/dev/agent_hints.md, "Orientation"): a GENERAL hint shown when the
seat's own deck has almost no ranged units (ranged share under 0.2) and the enemy's mostly shoots (0.5 or more), once
in round 1 and once more in round 2; never from a list of Seeker names (the share is counted from the card data over
the deck's cards), never with a query of its own to the game side.

The seat's own deck is judged only from what the seat itself read with `deck` (fix round, review S3: an imported deck
is not its Seeker's printed list): its `deck` answer, its hand and its units, once 20 cards are seen.

Real shapes: tests/fixtures/strategy_real.json.xz (headless Griza games: `setup_plain` is round 1's first prompt with
the enemy's standard-list fact and its face-up Legacy, Ark of Lamentation; `e4` a round-1 activation-phase prompt;
`carrier_move` a round-2 menu against Polinore with the game side's own `deck enemy` answer); OWN_GRIZA is the game
side's own `deck` answer recorded in Griza run 5 seed 3 (scripts/cache/.../n5p_s3/out/36.txt, its `cards`).

python -m unittest scripts.agent_bridge.tests.test_melee_vs_ranged
"""

from __future__ import annotations

import copy
import json
import lzma
import os
import sys
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import core as C  # noqa: E402
from core import Core  # noqa: E402
from test_core import Fake, menu  # noqa: E402

REAL = json.loads(
    lzma.decompress((Path(__file__).resolve().parent / "fixtures" / "strategy_real.json.xz").read_bytes()).decode()
)
HEAD = "MELEE AGAINST RANGED"
# Griza run 5 seed 3, the seat's `deck` answer (23 cards still in its deck)
OWN_GRIZA = [
    {"card": "Barrow Defiler", "cost": 8, "n": 1, "type": "unit"},
    {"card": "Deadly Bargain", "cost": 2, "n": 2, "type": "channel"},
    {"card": "Dilemma of Fate", "cost": 3, "n": 2, "type": "channel"},
    {"card": "Disgraced Kinship", "cost": 3, "n": 3, "type": "unit"},
    {"card": "Echo of Sarstan", "cost": 3, "n": 1, "type": "swift"},
    {"card": "Epher, the Setting Sun", "cost": 8, "n": 1, "type": "unit"},
    {"card": "Pact of Demise", "cost": 2, "n": 1, "type": "channel"},
    {"card": "Revalis Penitent", "cost": 5, "n": 2, "type": "unit"},
    {"card": "Rush of Salvation", "cost": 3, "n": 2, "type": "swift"},
    {"card": "Somber Surrender", "cost": 3, "n": 1, "type": "swift"},
    {"card": "Tear of Gold", "cost": 1, "n": 1, "type": "attachment"},
    {"card": "Tragedy of Greed", "cost": 3, "n": 3, "type": "unit"},
    {"card": "Tragedy of the Wronged", "cost": 7, "n": 2, "type": "unit"},
    {"card": "Umberland Lantern", "cost": 3, "n": 1, "type": "attachment"},
]


# Griza run 5 seed 1, the seat's hand as the view sends it (n5p_s1 out/102.txt `me.hand`), and two more of her cards
HAND_N5P_S1 = [
    {"card": "Somber Surrender", "cost": 3, "text": "Deal any amount of damage to an ally you own, up to its health. "
     "Another ally recovers health equal to the damage suff...", "type": "swift"},
    {"card": "Revalis Penitent", "cost": 5, "text": "[skills: Bestow Regeneration 2, Decaying 2, Noxious Fumes 2]",
     "type": "unit"},
    {"card": "Echo of Sarstan", "cost": 3, "text": "If an ally would suffer damage from an attack, search your deck for "
     "a basic or elite spell and reveal it. Add it to y...", "type": "swift"},
    {"card": "Umberland Lantern", "cost": 3, "text": "This unit becomes a Spirit. If this unit's rank is elite or "
     "lower, it gains Flying skill. Additionally, if this unit'...", "type": "attachment"},
]  # fmt: skip
HAND_MORE = [
    {"card": "Tragedy of Greed", "cost": 3, "text": "", "type": "unit"},
    {"card": "Deadly Bargain", "cost": 2, "text": "", "type": "channel"},
]


def own_answer(key: str) -> list:
    """A standard deck's printed list in the `deck` answer's shape (its Seeker and Legacy aside)."""
    lst = C.standard_deck(key)
    return [{"card": n, "n": k} for n, k in lst.items() if C.seeker_key(n) is None]


def no_raisers(v: dict) -> dict:
    """S344: the enemy rows without Dual Spell / Empower Spell. S342 (step 12 A13) reads a carrier or the Seeker at any
    health while a live enemy holds one (core's no-roll check then asks `deck enemy`), which these Polinore fixtures
    have; the hint's own "no query" is what these tests pin, so that read is kept out of them."""
    for u in v.get("units") or []:
        if isinstance(u, dict) and u.get("mine") is not True and u.get("skills"):
            u["skills"] = ", ".join(x for x in str(u["skills"]).split(", ") if x not in ("Dual Spell", "Empower Spell"))
    return v


def enemy_queries(c: Core) -> list:
    return [q for q in c.adapter.queries if q[0] == "deck" and q[1].get("name") == "enemy"]


class Base(unittest.TestCase):
    def setUp(self):
        p = mock.patch.dict(os.environ, {"AGENT_BRIDGE_HINTS_OFF": "", "AGENT_BRIDGE_STRATEGY": "0"})
        p.start()
        self.addCleanup(p.stop)

    def core(self, key: str, own: list | None = OWN_GRIZA) -> Core:
        """A Core on a real decision and view; `own`: the seat reads its own deck first (`deck`)."""
        r = REAL[key]
        ad = Fake([copy.deepcopy(r["decision"])])
        ad.view_data = no_raisers(copy.deepcopy(r["view"]))
        ad.view_data["me"]["seeker_key"] = "griza"
        c = Core(ad)
        if own is not None:
            ad.query_reply = {"deck": {"cards": copy.deepcopy(own)}}
            self.assertIn("YOUR DECK", c.state("deck"))
            ad.query_reply = {}
        return c

    def next_view(self, c: Core, key: str, rnd: int | None = None, did: int = 900, edit=None) -> str:
        r = REAL[key]
        d = copy.deepcopy(r["decision"])
        d["id"] = did
        c.adapter.queue = [d]
        v = no_raisers(copy.deepcopy(r["view"]))
        if rnd is not None:
            v["round"] = rnd
        if edit:
            edit(d, v)
        c.adapter.view_data = v
        return c.wait_for_turn(1)


class TestShare(unittest.TestCase):
    def test_the_standard_decks_as_deck_profiles_counts_them(self):
        # docs/reference/deck_profiles.md "Ranged share": unit copies with a printed range above 0, the Seeker apart
        want = {"griza": 0.0, "auric": 0.0, "thundersteps": 2 / 16, "polinore": 8 / 14, "londriel": 8 / 14}
        want.update({"liena": 0.6, "morrida": 0.2, "sigrith": 0.4})
        for key, share in want.items():
            self.assertAlmostEqual(C.ranged_share(C.standard_deck(key)), share, 6, key)

    def test_the_deck_enemy_answer_counts_the_same(self):
        q = REAL["carrier_move"]["deck_enemy"]
        self.assertAlmostEqual(C.ranged_share(C.answer_deck(q)), 8 / 14, 6)

    def test_no_unit_in_the_card_data(self):
        self.assertIsNone(C.ranged_share({"Twin Flames": 3}))
        self.assertIsNone(C.ranged_share({}))

    def test_a_hidden_list_is_no_list(self):
        # the game side's answer for a custom (imported) deck: `standard` false, its cards are only its public zones
        q = copy.deepcopy(REAL["carrier_move"]["deck_enemy"])
        self.assertTrue(C.answer_deck(q))
        q["standard"] = False
        self.assertIsNone(C.answer_deck(q))
        q["standard"], q["piles"] = True, False
        self.assertIsNone(C.answer_deck(q))


class TestWhen(Base):
    def test_round_one_once_then_round_two_once(self):
        c = self.core("setup_plain")
        t1 = c.wait_for_turn(1)
        self.assertEqual(t1.count(HEAD), 1, "the game's first reply")
        self.assertLess(t1.index("DECISION #1"), t1.index(HEAD))
        self.assertEqual(c._hint_last, ["melee_vs_ranged"], "the reply's record names it")
        self.assertEqual(c._hint_shown_since, ["melee_vs_ranged"])
        self.assertNotIn(HEAD, self.next_view(c, "setup_plain", did=2), "round 1 again: not again")
        self.assertEqual(c._hint_last, [])
        self.assertNotIn(HEAD, self.next_view(c, "e4", did=3), "round 1's action phase: not again")
        self.assertEqual(self.next_view(c, "carrier_move", did=4).count(HEAD), 1, "round 2's first decision")
        self.assertNotIn(HEAD, self.next_view(c, "carrier_move", did=5), "round 2 again: not again")
        self.assertNotIn(HEAD, self.next_view(c, "carrier_move", rnd=3, did=6), "round 3: never")
        self.assertEqual(c.summary()["hints"].get("melee_vs_ranged"), 2)
        self.assertEqual(enemy_queries(c), [], "no query sent for it")
        self.assertEqual(len(c.adapter.queries), 1, "the seat's own `deck` read only")

    def hand_core(self, hand: list, units: list | None = None) -> Core:
        c = self.core("setup_plain", own=None)
        c.adapter.view_data["me"]["hand"] = copy.deepcopy(hand)
        c.adapter.view_data["units"] = copy.deepcopy(units or [])
        return c

    def test_a_standard_opening_hand_fires_with_no_deck_read(self):
        # coordinator's follow-up to S3: every own card seen (4 or more) fits the Seeker's printed list: that list
        c = self.hand_core(HAND_N5P_S1 + HAND_MORE)
        self.assertIn(HEAD, c.wait_for_turn(1), "the first own decision of round 1")
        self.assertEqual(c.adapter.queries, [], "no `deck` read, no query")

    def test_a_card_not_in_the_list_or_too_many_copies_or_too_few(self):
        foreign = HAND_N5P_S1 + [{"card": "Twin Flames", "cost": 2, "text": "", "type": "channel"}]
        self.assertNotIn(HEAD, self.hand_core(foreign).wait_for_turn(1), "a card the printed list does not hold")
        pact = {"card": "Pact of Demise", "cost": 2, "text": "", "type": "channel"}  # printed: 1 copy
        self.assertNotIn(HEAD, self.hand_core(HAND_N5P_S1 + [pact, pact]).wait_for_turn(1), "copies exceeded")
        self.assertNotIn(HEAD, self.hand_core(HAND_N5P_S1[:3]).wait_for_turn(1), "3 cards seen: too few")
        # an own unit on the table counts too: a foreign one rules the list out
        unit = {"id": "M2", "card": "Conclave Scholar", "mine": True, "hp": 6, "max_hp": 6, "x": -12, "z": 12,
                "defeat": "enemy +4"}  # fmt: skip
        self.assertNotIn(HEAD, self.hand_core(HAND_N5P_S1, [unit]).wait_for_turn(1))

    def test_a_foreign_card_seen_once_rules_the_list_out_for_the_game(self):
        foreign = HAND_N5P_S1 + [{"card": "Twin Flames", "cost": 2, "text": "", "type": "channel"}]
        c = self.hand_core(foreign)
        self.assertNotIn(HEAD, c.wait_for_turn(1))

        def standard_hand(d, v):
            v["me"]["hand"] = copy.deepcopy(HAND_N5P_S1 + HAND_MORE)
            v["opp"]["standard_list"] = "x"

        self.assertNotIn(HEAD, self.next_view(c, "carrier_move", did=2, edit=standard_hand), "round 2: still out")

    def test_a_deck_answer_too_small_to_judge_still_must_fit(self):
        c = self.core("setup_plain", own=OWN_GRIZA[:3])  # 5 cards of the printed list, no hand: fits, 5 >= 4
        self.assertIn(HEAD, c.wait_for_turn(1))
        c = self.core("setup_plain", own=[{"card": "Twin Flames", "n": 3}])
        self.assertNotIn(HEAD, c.wait_for_turn(1))

    def test_a_card_drawn_since_the_deck_read_is_not_a_copy_too_many(self):
        # the deck answer was read before a draw: the drawn copy is in both; each moment is checked apart
        c = self.core("setup_plain", own=[{"card": "Pact of Demise", "n": 1}, {"card": "Tear of Gold", "n": 3}])
        c.adapter.view_data["me"]["hand"] = [{"card": "Pact of Demise", "cost": 2, "text": "", "type": "channel"}]
        self.assertIn(HEAD, c.wait_for_turn(1))

    def test_an_imported_own_deck_is_read_from_its_cards(self):
        # a Griza seat whose deck shoots (Polinore's cards): judged by what it holds, not by its Seeker
        self.assertNotIn(HEAD, self.core("setup_plain", own=own_answer("polinore")).wait_for_turn(1))
        self.assertIn(HEAD, self.core("setup_plain", own=own_answer("auric")).wait_for_turn(1))

    def test_judged_once_a_round_shown_or_not(self):
        c = self.core("setup_plain")

        def melee_enemy(d, v):
            v["opp"]["legacy"]["card"] = "Ihreniv"  # Griza's Legacy: share 0

        c.adapter.view_data["opp"]["legacy"]["card"] = "Ihreniv"
        self.assertNotIn(HEAD, c.wait_for_turn(1))
        with mock.patch.object(Core, "_orient_melee_vs_ranged", autospec=True, return_value=True) as spy:
            self.assertNotIn(HEAD, self.next_view(c, "setup_plain", did=2, edit=melee_enemy), "judged in round 1")
            self.assertEqual(spy.call_count, 0)
            self.assertIn(HEAD, self.next_view(c, "carrier_move", did=3), "round 2 is judged again")
            self.assertEqual(spy.call_count, 1)

    def test_the_text_and_its_size(self):
        c = self.core("setup_plain")
        t = c.wait_for_turn(1)
        self.assertIn("\n" + C.MELEE_VS_RANGED, t)
        self.assertLessEqual(len(C.MELEE_VS_RANGED), 825)
        for word in ("Griza", "Polinore", "Londriel", "Auric", "Thundersteps", "Kar-Mamok"):
            self.assertNotIn(word, C.MELEE_VS_RANGED)
        self.assertIn("to weigh, not orders", C.MELEE_VS_RANGED)
        self.assertIn("units in the way block their sight", C.MELEE_VS_RANGED)

    def test_from_a_cached_deck_enemy_answer(self):
        # no standard-list fact in the view: the `deck enemy` answer another reader already holds is used
        c = self.core("carrier_move")
        c._low_deck = (("any",), copy.deepcopy(REAL["carrier_move"]["deck_enemy"]))
        self.assertEqual(c.wait_for_turn(1).count(HEAD), 1)
        self.assertEqual(enemy_queries(c), [])

    def test_exactly_half_their_units_shoot(self):
        half = {"piles": True, "standard": True, "cards": [
            {"card": "Conclave Scholar", "n": 2, "type": "unit"},  # range 6
            {"card": "Spellbound Gargoyle", "n": 2, "type": "unit"},  # range 0
            {"card": "Twin Flames", "n": 3, "type": "channel"},
        ]}  # fmt: skip
        self.assertEqual(C.ranged_share(C.answer_deck(half)), 0.5)
        c = self.core("carrier_move")
        c._low_deck = (("any",), half)
        self.assertIn(HEAD, c.wait_for_turn(1), "0.5 is 'mostly' (the bar is 0.5 or more)")
        half["cards"][0]["n"] = 1
        c = self.core("carrier_move")
        c._low_deck = (("any",), half)
        self.assertNotIn(HEAD, c.wait_for_turn(1))

    def test_unknown_enemy_deck_never_fires_nor_asks(self):
        c = self.core("carrier_move")  # no standard-list fact, nothing cached
        self.assertNotIn(HEAD, c.wait_for_turn(1))
        self.assertEqual(enemy_queries(c), [])
        c = self.core("setup_plain")
        c.adapter.view_data["opp"].pop("standard_list")  # a custom (imported) enemy deck: no printed list
        self.assertNotIn(HEAD, c.wait_for_turn(1))
        c = self.core("carrier_move")
        hidden = copy.deepcopy(REAL["carrier_move"]["deck_enemy"])
        hidden["standard"] = False
        c._low_deck = (("any",), hidden)
        self.assertNotIn(HEAD, c.wait_for_turn(1), "a hidden list's public zones are not its list")

    def test_a_ranged_own_deck_or_a_melee_enemy(self):
        for own in ("polinore", "sigrith", "morrida"):
            self.assertNotIn(HEAD, self.core("setup_plain", own=own_answer(own)).wait_for_turn(1), own)
        c = self.core("setup_plain")
        c.adapter.view_data["opp"]["legacy"]["card"] = "Ihreniv"  # Griza's Legacy: share 0
        self.assertNotIn(HEAD, c.wait_for_turn(1))
        self.assertIn(HEAD, self.core("setup_plain", own=own_answer("thundersteps")).wait_for_turn(1), "2 of 16")

    def test_never_first_at_a_reaction_prompt_in_the_enemy_turn(self):
        c = self.core("e4")
        c.adapter.queue = [{"status": "decision", "id": 7, "seat": "player1", "type": "swift_reaction",
                            "own_activation": False, "options": [{"code": "1", "label": "pass"},
                                                                 {"code": "2", "label": "cast Rush of Salvation"}]}]  # fmt: skip
        c.adapter.view_data["opp"]["standard_list"] = REAL["setup_plain"]["view"]["opp"]["standard_list"]
        self.assertNotIn(HEAD, c.wait_for_turn(1))
        self.assertIn(HEAD, self.next_view(c, "e4", did=8, edit=lambda d, v: v["opp"].update(standard_list="x")))

    def test_off_by_name_or_group(self):
        for off in ("melee_vs_ranged", "general"):
            with mock.patch.dict(os.environ, {"AGENT_BRIDGE_HINTS_OFF": off}):
                c = self.core("setup_plain")
                self.assertNotIn(HEAD, c.wait_for_turn(1), off)
                self.assertIn("melee_vs_ranged", c.summary()["layers"]["general_hints_off"])

    def test_a_reconnect_and_a_re_pair_do_not_repeat_it(self):
        from session import carry_numbering

        c = self.core("setup_plain")
        c.adapter.game_id = "g1"
        self.assertIn(HEAD, c.wait_for_turn(1))
        # a reconnect (the mod said hello again): the full view is shown again, the orientation is not
        r = REAL["e4"]
        d = copy.deepcopy(r["decision"])
        d["id"], d["link_epoch"] = 2, 1
        c.adapter.queue = [d]
        c.adapter.view_data = copy.deepcopy(r["view"])
        self.assertNotIn(HEAD, c.wait_for_turn(1))
        d = copy.deepcopy(d)
        d["id"], d["link_epoch"] = 3, 2
        c.adapter.queue = [d]
        t = c.wait_for_turn(1)
        self.assertIn("RECONNECTED", t)
        self.assertNotIn(HEAD, t)
        # a re-paired connector in the same game
        new = self.core("e4")
        new.adapter.game_id = "g1"
        carry_numbering(c, new)
        self.assertNotIn(HEAD, new.wait_for_turn(1))

    def test_a_raising_reader_is_counted_once_a_round_and_shows_nothing(self):
        c = self.core("setup_plain")
        with mock.patch.object(C, "ranged_share", side_effect=RuntimeError("boom")):
            self.assertNotIn(HEAD, c.wait_for_turn(1))
            self.assertNotIn(HEAD, self.next_view(c, "setup_plain", did=2))
            self.assertEqual(c.summary()["trigger_failures"].get("melee_vs_ranged"), 1, "not run again this round")
        self.assertIn(HEAD, self.next_view(c, "carrier_move", did=3), "round 2 runs it again")

    def test_a_connector_paired_in_round_two(self):
        ad = Fake([menu(1)])
        v = copy.deepcopy(REAL["carrier_move"]["view"])
        v["opp"]["standard_list"] = REAL["setup_plain"]["view"]["opp"]["standard_list"]
        ad.view_data = v
        c = Core(ad)
        ad.query_reply = {"deck": {"cards": copy.deepcopy(OWN_GRIZA)}}
        c.state("deck")
        self.assertEqual(c.wait_for_turn(1).count(HEAD), 1)


class TestSoulSacrificeLine(unittest.TestCase):
    """Run 5 (pilot 10 left Somber Surrender unplayed, "never had 3 echo"): the DECKS.md line Griza's pilots read says
    a swift too, at 0 echo, while her health stays above the cost (card text: data/skill_taxonomy.json Soul Sacrifice;
    owner ruling 2026-12-20, docs/decisions.md)."""

    def test_the_decks_md_line(self):
        dk = (HERE / "DECKS.md").read_text(encoding="utf-8")
        ln = next(x for x in dk.splitlines() if x.startswith("- Soul Sacrifice:"))
        for s in ("any spell", "a swift", "0 echo", "health stays above the cost"):
            self.assertIn(s, ln)


if __name__ == "__main__":
    unittest.main()
