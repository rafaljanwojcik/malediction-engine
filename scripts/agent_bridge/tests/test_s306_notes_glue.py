"""S306: the notes glue in core.py (the relic claim's offer reaches notes_view.pick, the shown notes reach the threat
list) and the pick size (mine_lessons: a pair is judged from PAIR_MIN seat-games in its cell; a picked note keeps at
most UNTESTED_MAX untested partners).

Every store here is synthetic; the decks and views are the repo's card data and the recorded fixture the plan tests
already use.

    python -m unittest scripts.agent_bridge.tests.test_s306_notes_glue
"""

from __future__ import annotations

import copy
import sys
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import mine_lessons as ML  # noqa: E402
import notes_view as NV  # noqa: E402
from test_game_plan import setup_case  # noqa: E402
from test_s298_notes_wiring import Env, note, store  # noqa: E402
from test_s304_notes_fixes import gnote, ids, liena_games, tags  # noqa: E402

# ---------------------------------------------------------------------------------------------- the claim's offer
# a relic note whose text names no relic: only its `relic` field says which relic it is about
HELM = note("helm_fact", "Claimed in rounds 1-2 by a unit of 10 hp or less, it was lost once in 22.", at="claim")
HELM["relic"] = "Helm of Wrath"


class TestClaimOffer(Env):
    def claim(self, offered):
        self.notes_file(store(HELM))
        c = self.core()
        d, v, _ = setup_case()
        self.show(c, v, d)
        v3 = copy.deepcopy(v)
        v3["phase"] = "end"
        opts = [{"code": str(i), "label": f"claim {r} for M3 at husk_1", "card": r} for i, r in enumerate(offered, 1)]
        return c, self.show(c, v3, dict(d, id=6, type="relic_claim", options=opts))

    def test_a_relic_note_shows_only_when_its_relic_is_offered(self):
        _c, out = self.claim(["Everkeep Reliquary", "Veilpiercer"])
        self.assertNotIn("lost once in 22", out)
        c, out = self.claim(["Everkeep Reliquary", "Helm of Wrath"])
        self.assertIn("lost once in 22", out)
        self.assertEqual(c.notes_state["at"], ["helm_fact"])

    def test_the_offer_is_the_options_relics(self):
        seen = []
        real = NV.pick

        def spy(*a, **k):
            if k.get("at") == "claim":
                seen.append(k.get("offered"))
            return real(*a, **k)

        with mock.patch.object(NV, "pick", spy):
            self.claim(["Everkeep Reliquary", "Helm of Wrath"])
        self.assertTrue(seen)
        self.assertEqual(sorted(seen[0]), ["Everkeep Reliquary", "Helm of Wrath"])

    def test_other_decisions_pass_no_offer(self):
        bid = note("bid_fact", "Setup-bid winners won {wr_with}.", at="bid", sign="=")
        self.notes_file(store(bid))
        c = self.core()
        d, v, _ = setup_case()
        self.show(c, v, d)
        seen = []
        real = NV.pick

        def spy(*a, **k):
            seen.append((k.get("at"), k.get("offered")))
            return real(*a, **k)

        with mock.patch.object(NV, "pick", spy):
            out = self.show(c, v, dict(d, id=2, type="setup_bid"))
        self.assertIn("Setup-bid winners", out)
        self.assertIn(("bid", None), seen)


# ---------------------------------------------------------------------------------------------- the threat list
WEAVER = note("weaver_fact", "Momentum Weaver shot 12 of the carriers that fell.", own="griza")


class TestThreatsDropShownNotes(Env):
    def deploy(self, c, v, d, i=4):
        v2 = copy.deepcopy(v)
        v2["phase"] = "deploy"
        return self.show(c, v2, dict(d, id=i, type="deploy_select"))

    def threat_lines(self, out):
        lines = out.split("\n")
        k = next(i for i, ln in enumerate(lines) if ln.startswith("ENEMY THREATS"))
        body = []
        for ln in lines[k + 1 :]:
            if not ln.startswith("  - "):
                break
            body.append(ln)
        return "\n".join(body)

    def test_an_entry_a_shown_note_names_is_left_out(self):
        self.notes_file(store(WEAVER))
        c = self.core()
        d, v, _ = setup_case()
        first = self.show(c, v, d)
        self.assertIn("Momentum Weaver shot 12", first)
        th = self.threat_lines(self.deploy(c, v, d))
        self.assertNotIn("Momentum Weaver", th)
        self.assertIn("Polinore, Prime Archivist RNG 12", th, "the Seeker line stays")

    def test_without_the_lessons_the_list_is_whole(self):
        self.notes_file(store(WEAVER))
        c = self.core(lessons=False, plan=True)
        d, v, _ = setup_case()
        self.show(c, v, d)
        self.assertIn("Momentum Weaver RNG 10", self.threat_lines(self.deploy(c, v, d)))

    def test_a_note_shown_at_the_same_decision_counts(self):
        # a Core made later: the block and the threat list come at the same decision; the threat list still comes first
        self.notes_file(store(WEAVER))
        c = self.core()
        d, v, _ = setup_case()
        out = self.deploy(c, v, d, i=1)
        self.assertIn("Momentum Weaver shot 12", out)
        self.assertLess(out.index("ENEMY THREATS"), out.index("Momentum Weaver shot 12"))
        self.assertNotIn("Momentum Weaver", self.threat_lines(out))


# ---------------------------------------------------------------------------------------------- the pick size
class TestPickSize(unittest.TestCase):
    def setUp(self):
        # Liena wins 1-6, loses 7-10, wins 11-12
        self.games = liena_games([1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 1, 1])

    def strong(self, st, *los):
        for n, lo in zip(st["notes"], los, strict=True):
            n["evidence"].update({"strength": "strong", "support_lo": lo})

    def test_the_constants(self):
        self.assertEqual(ML.PAIR_MIN, 3)
        self.assertEqual(ML.UNTESTED_MAX, 2)
        doc = ML.select.__doc__ + ML.__doc__
        self.assertIn("PAIR_MIN", doc)
        self.assertIn("UNTESTED_MAX", doc)

    def test_three_seat_games_in_the_both_cell_are_judged(self):
        a = gnote("a", f=tags(1, 2, 3, 4, 5, 6), tone="gain")
        b = gnote("b", f=tags(1, 2, 3, 11, 12), tone="gain")  # both = 1, 2, 3: 3 seat-games, all won
        st = {"notes": [a, b]}
        ML.attach_games(st, self.games)
        self.assertEqual(st["pair_min"], 3)
        self.strong(st, 0.8, 0.6)
        r = ML.select(st, st, "liena", "jonru")
        self.assertEqual(ids(r), ["a", "b"])
        self.assertEqual(r["untested"], [], "judged: ok")

    def test_two_are_not(self):
        a = gnote("a", f=tags(1, 2, 3, 4, 5, 6), tone="gain")
        b = gnote("b", f=tags(1, 2, 11, 12), tone="gain")  # both = 1, 2
        st = {"notes": [a, b]}
        ML.attach_games(st, self.games)
        self.strong(st, 0.8, 0.6)
        self.assertEqual(ML.select(st, st, "liena", "jonru")["untested"], [["a", "b"]])

    def test_an_old_store_attached_again_takes_the_new_threshold(self):
        st = {"notes": [gnote("a", f=tags(1, 2), tone="gain")], "pair_min": 5}
        ML.attach_games(st, self.games)
        self.assertEqual(st["pair_min"], ML.PAIR_MIN)
        ML.attach(st, {"candidates": {}, "pairs": {}, "pair_min": 5})
        self.assertEqual(st["pair_min"], ML.PAIR_MIN, "the judge threshold is this module's")

    def test_a_judged_pair_that_works_against_still_drops_the_weaker(self):
        games = liena_games([1] * 3 + [0] * 3 + [1] * 6)
        # tone "both": a gain note below the base rate would be hidden by the tone check
        a = gnote("a", f=tags(1, 2, 3, 4, 5, 6, 7, 8, 9, 10), tone="both")  # 7 of 10 won
        b = gnote("b", f=tags(4, 5, 6, 11), tone="both")  # both = 4, 5, 6: 0 of 3
        st = {"notes": [a, b]}
        ML.attach_games(st, games)
        self.strong(st, 0.8, 0.6)
        r = ML.select(st, st, "liena", "jonru")
        self.assertEqual(ids(r), ["a"])
        self.assertIn({"id": "b", "works_against": "a"}, r["dropped"])

    def test_a_picked_note_keeps_two_untested_partners(self):
        # four notes with no shared seat-game of both favoured states: each pair untested
        notes = [gnote(x, f=tags(k), tone="gain") for x, k in (("a", 1), ("b", 2), ("c", 3), ("d", 4))]
        st = {"notes": notes}
        ML.attach_games(st, self.games)
        self.strong(st, 0.8, 0.7, 0.6, 0.5)
        r = ML.select(st, st, "liena", "jonru")
        # b: a's 1st partner; c: a's 2nd and b's 2nd (2 untested each); d: a would hold 3: dropped
        self.assertEqual(ids(r), ["a", "b", "c"])
        self.assertIn({"id": "d", "untested_with": "a"}, r["dropped"])

    def test_a_new_note_with_three_untested_partners_is_dropped(self):
        # a, b, c judged ok together (shared won games); d untested with all three
        a = gnote("a", f=tags(1, 2, 3, 4), tone="gain")
        b = gnote("b", f=tags(1, 2, 3, 5), tone="gain")
        c = gnote("c", f=tags(1, 2, 3, 6), tone="gain")
        d = gnote("d", f=tags(11), tone="gain")
        st = {"notes": [a, b, c, d]}
        ML.attach_games(st, self.games)
        self.strong(st, 0.8, 0.7, 0.6, 0.5)
        r = ML.select(st, st, "liena", "jonru")
        self.assertEqual(ids(r), ["a", "b", "c"])
        self.assertIn({"id": "d", "untested_with": "a"}, r["dropped"])

    def test_the_limits_hold(self):
        notes = [gnote(f"n{i}", f=tags(1, 2, 3, 4, 5, 6), tone="gain", text="F " + "x" * 150) for i in range(8)]
        st = {"notes": notes}
        ML.attach_games(st, self.games)
        self.strong(st, *[0.9 - i / 100 for i in range(8)])
        r = ML.select(st, st, "liena", "jonru")
        self.assertLessEqual(len(r["picked"]), 5)
        self.assertLessEqual(r["chars"], 800)

    def test_still_one_passive_note(self):
        a = gnote("a", f=tags(1, 2, 3, 4), tone="gain", leans="passive")
        b = gnote("b", f=tags(1, 2, 3, 5), tone="gain", leans="passive")
        st = {"notes": [a, b]}
        ML.attach_games(st, self.games)
        self.strong(st, 0.8, 0.7)
        r = ML.select(st, st, "liena", "jonru")
        self.assertEqual(ids(r), ["a"])
        self.assertIn({"id": "b", "passive_with": "a"}, r["dropped"])


if __name__ == "__main__":
    unittest.main()
