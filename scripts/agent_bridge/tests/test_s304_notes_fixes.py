"""S304 (2026-12-25): fix round C on the notes store and its pick (the pre-measurement check's verdict).

- notes_view: the store's shape is checked once when read (a clear error, the file's SHA-256 and the live-note count
  for the start-up line); the threat list names the enemy Seeker's own attack profile and the deck's top melee killers,
  separates entries with ";" and leaves out a card a shown note already names; a weak note carries one word in the
  shown block.
- mine_lessons: a games note whose for-games won against its tone (a risk note above the Seeker's base rate in the
  matchup, a gain note below it) is flagged and not shown until reworded; "strong" needs STRONG_MIN supporting games and
  agreement between the seed halves; the ranking is plain (scope tier, then method, then the score); a matchup note
  outranks a general one at the same decision; two notes resting on games are pair-checked from their games; a text
  duplicate or conflict inside one pick is dropped; `check` refuses internal game numbers and Seeker keys; an
  effect-keyed version of a note is shown only where its card-specific version does not hold.

    python -m unittest scripts.agent_bridge.tests.test_s304_notes_fixes
"""

from __future__ import annotations

import hashlib
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import mine_lessons as ML  # noqa: E402
import notes_view as NV  # noqa: E402


def seat_game(num, seat, seeker, enemy, win, seed=None):
    s = seed if seed is not None else 9000 + int(num)
    return {
        "game": f"{num}_{seeker}_{enemy}_s{s}_planp1/{seat}",
        "set": f"{num}_{seeker}_{enemy}_s{s}_planp1",
        "seat": seat,
        "seed": s,
        "seeker": seeker,
        "enemy": enemy,
        "scalars": {"win": win, "mean_lead": 1.0},
    }


def liena_games(wins):
    """Liena (player1) vs Jonru in games 001.. with the given results; Jonru's seat the other way."""
    out = []
    for i, w in enumerate(wins, 1):
        num = f"{i:03d}"
        out.append(seat_game(num, "player1", "liena", "jonru", w))
        out.append(seat_game(num, "player2", "jonru", "liena", 1 - w))
    return out


def gnote(nid, f=(), a=(), own="liena", enemy="jonru", **kw):
    n = {
        "id": nid,
        "text": f"{nid} text",
        "keys": {"own": own, "enemy": enemy, "effects": []},
        "source": "games",
        "games_seeker": own,
        "for_games": list(f),
        "against_games": list(a),
        "kind": "play",
        "status": "live",
    }
    n.update(kw)
    return n


def tags(*nums):
    return [f"{x:03d}p1" for x in nums]


def ids(r):
    return [n["id"] for n in r["picked"]]


# --------------------------------------------------------------------------------------------------- notes_view: B3
class StoreShape(unittest.TestCase):
    def setUp(self):
        NV.reset()
        self.tmp = Path(tempfile.mkdtemp())

    def write(self, obj) -> Path:
        p = self.tmp / "notes.json"
        p.write_text(json.dumps(obj), encoding="utf-8")
        return p

    def test_a_good_store_gives_its_sha256_and_live_count(self):
        good = {"id": "a", "text": "t", "keys": {"own": "any", "enemy": "any"}, "status": "live", "kind": "play"}
        good["evidence"] = {"strength": "strong"}
        old = dict(good, id="b", status="retired")
        bare = dict(good, id="c")
        bare.pop("evidence")  # no evidence: a pick cannot show it
        p = self.write({"notes": [good, old, bare]})
        s = NV.snapshot(p)
        self.assertNotIn("error", s)
        self.assertEqual(s["sha256"], hashlib.sha256(p.read_bytes()).hexdigest())
        self.assertEqual((s["n"], s["live"]), (3, 1))
        self.assertIsNone(NV.snapshot_problem(s))
        line = NV.startup_line(s)
        self.assertIn(s["sha256"], line)
        self.assertIn("1 live", line)

    def test_a_malformed_note_is_a_clear_error_at_read(self):
        bad = [
            {"id": "a", "text": 5, "keys": {}, "status": "live"},
            {"id": "b", "text": "t", "keys": "liena", "status": "live"},
            {"text": "t", "keys": {}, "status": "live"},
            {"id": "d", "text": "t", "keys": {}, "status": "alive"},
            {"id": "e", "text": "t", "keys": {"effects": "mill"}, "status": "live"},
        ]
        for n in bad:
            NV.reset()
            s = NV.snapshot(self.write({"notes": [n]}))
            self.assertIn("error", s, n)
            self.assertEqual(s["store"]["notes"], [], "nothing of a malformed store is shown")
            self.assertTrue(s["sha256"], "the file was read: its hash is known")
            self.assertIsNone(s["sha"], "a store not used has no short hash (a start-up comparison sees a change)")
            self.assertIn("notes file", NV.snapshot_problem(s))
        NV.reset()
        dup = {"id": "a", "text": "t", "keys": {}, "status": "live"}
        s = NV.snapshot(self.write({"notes": [dup, dict(dup)]}))
        self.assertIn("duplicate id 'a'", s["error"])

    def test_no_live_note_and_a_missing_file_are_problems(self):
        s = NV.snapshot(self.write({"notes": [{"id": "a", "text": "t", "keys": {}, "status": "retired"}]}))
        self.assertIn("0 live notes", NV.snapshot_problem(s))
        NV.reset()
        s = NV.snapshot(self.tmp / "nope.json")
        self.assertIn("error", s)
        self.assertIsNone(s["sha256"])
        self.assertIn("cannot be read", NV.snapshot_problem(s))
        self.assertIsNone(NV.snapshot_problem(None), "no notes file set: not a problem")


# --------------------------------------------------------------------------------------------------- notes_view: M3
class ThreatList(unittest.TestCase):
    def setUp(self):
        NV.reset()
        self.decks = ML.load_card_data()["decks"]

    def test_names_the_enemy_seeker_and_melee_killers_within_the_budget(self):
        t = NV.threat_list(self.decks["thundersteps"], "Thundersteps", "Storm's Eye")
        self.assertLessEqual(len(t), NV.THREATS_MAX)
        self.assertIn("enemy Seeker: Thundersteps POW 7 ACC 5", t)
        self.assertIn("melee attackers (POW x ACC):", t)
        g = NV.threat_list(self.decks["griza"], "Griza, Lingering Wound", None)
        self.assertIn("enemy Seeker: Griza, Lingering Wound", g)
        self.assertLessEqual(len(g), NV.THREATS_MAX)

    def test_entries_are_separated_by_semicolons(self):
        t = NV.threat_list(self.decks["jonru"], "Mad Jonru, Starving Maw", "Malwat Cauldron")
        self.assertIn("Experiment 2, Alekia RNG 10", t, "a comma name stays one entry")
        shooters = next(ln for ln in t.split("\n") if "shooters:" in ln)
        self.assertNotIn(", Alekia RNG 10, ", shooters)
        self.assertIn(";", shooters)

    def test_a_card_a_shown_note_names_is_left_out(self):
        full = NV.threat_list(self.decks["jonru"], "Mad Jonru, Starving Maw", "Malwat Cauldron")
        self.assertIn("Experiment 2, Alekia", full)
        shown = [{"id": "x", "text": "Alekia (rng 10, Flying) killed 11 units."}]
        t = NV.threat_list(self.decks["jonru"], "Mad Jonru, Starving Maw", "Malwat Cauldron", shown=shown)
        self.assertNotIn("Alekia", t)


# --------------------------------------------------------------------------------------------------- claim notes
class ClaimOffered(unittest.TestCase):
    def test_a_relic_note_only_when_its_relic_is_offered(self):
        helm = snote("helm", 0.7, own="any", enemy="any", at="claim", relic="Helm of Wrath")
        fang = snote("fang", 0.6, own="any", enemy="any", at="claim", relic="Fang of the Damned")
        snap = {"store": {"notes": [helm, fang]}}
        r = NV.pick(snap, "liena", "jonru", at="claim", limit=1, offered=["Fang of the Damned", "Veilpiercer"])
        self.assertEqual(ids(r), ["fang"])
        self.assertEqual(NV.pick(snap, "liena", "jonru", at="claim", limit=1, offered=["Veilpiercer"])["picked"], [])
        self.assertEqual(
            ids(NV.pick(snap, "liena", "jonru", at="claim", limit=1)), ["helm"], "offers unknown: as before"
        )


# --------------------------------------------------------------------------------------------------- notes_view: mark
class WeakMark(unittest.TestCase):
    def test_a_weak_note_carries_one_word_in_the_block(self):
        strong = {"id": "s", "text": "strong fact", "evidence": {"strength": "strong"}}
        weak = {"id": "w", "text": "weak fact", "evidence": {"strength": "weak"}}
        lines = NV.block_lines([strong, weak])
        self.assertEqual(lines[1], "  - strong fact")
        self.assertEqual(lines[2], "  - weak fact (weak)")


# --------------------------------------------------------------------------------------------------- M4 tone check
class ToneCheck(unittest.TestCase):
    # Liena 2 of 8 overall (base 25%)
    GAMES = liena_games([1, 1, 0, 0, 0, 0, 0, 0])

    def test_a_risk_note_whose_games_won_above_the_base_rate_is_flagged_and_hidden(self):
        risk = gnote("r", f=tags(1, 2, 3), tone="risk")
        ok = gnote("ok", f=tags(3, 4, 5), tone="risk")
        st = {"notes": [risk, ok]}
        ML.attach_games(st, self.GAMES)
        e = risk["evidence"]
        self.assertEqual((e["base_wr"], e["n_base"]), (0.25, 8))
        self.assertIn("tone_conflict", e)
        self.assertNotIn("tone_conflict", ok["evidence"])
        for n in (risk, ok):
            n["evidence"]["strength"] = "strong"
        self.assertEqual(ids(ML.select(st, st, "liena", "jonru")), ["ok"])

    def test_a_gain_note_whose_games_won_below_the_base_rate_is_flagged(self):
        gain = gnote("g", f=tags(3, 4, 5), tone="gain")
        both = gnote("b", f=tags(3, 4, 5), tone="both")
        ML.attach_games({"notes": [gain, both]}, self.GAMES)
        self.assertIn("tone_conflict", gain["evidence"])
        self.assertNotIn("tone_conflict", both["evidence"])

    def test_a_reworded_and_reviewed_note_is_shown_again(self):
        risk = gnote("r", f=tags(1, 2, 3), tone="risk", text="Reworded: Liena won {wins_for} of {n_for}.")
        risk["tone_reviewed"] = ML.text_sha(risk["text"])
        st = {"notes": [risk]}
        ML.attach_games(st, self.GAMES)
        self.assertTrue(risk["evidence"]["tone_conflict"]["reviewed"])
        risk["evidence"]["strength"] = "strong"
        self.assertEqual(ids(ML.select(st, st, "liena", "jonru")), ["r"])
        self.assertEqual(ML.render(risk), "Reworded: Liena won 2 of 3.")
        risk["text"] = "Changed after the review."
        ML.attach_games(st, self.GAMES)
        risk["evidence"]["strength"] = "strong"
        self.assertEqual(ids(ML.select(st, st, "liena", "jonru")), [], "a new text needs a new review")


# --------------------------------------------------------------------------------------------------- M5 strength
class GamesStrength(unittest.TestCase):
    def games(self, n):
        out = []
        for i in range(1, n + 1):
            out.append(seat_game(f"{i:03d}", "player1", "liena", "jonru", 1, seed=2000 + i))
        return out

    def test_four_of_four_is_not_strong(self):
        n = gnote("a", f=tags(1, 2, 3, 4))
        ML.attach_games({"notes": [n]}, self.games(8))
        self.assertEqual(n["evidence"]["strength"], "weak")

    def test_strong_needs_both_seed_halves_to_agree(self):
        # seeds 2001..: odd for 1,3,5,..; even for 2,4,6,..
        good = gnote("good", f=tags(1, 2, 3, 4, 5, 6))
        one_half = gnote("one", f=tags(1, 3, 5, 7, 9, 11))
        split = gnote("split", f=tags(1, 3, 5, 7, 9, 11, 13, 2, 4), a=tags(6, 8))  # 9 of 11: Wilson 0.52
        ML.attach_games({"notes": [good, one_half, split]}, self.games(14))
        self.assertEqual(good["evidence"]["strength"], "strong")
        self.assertEqual(good["evidence"]["halves"], [[3, 0], [3, 0]])
        self.assertEqual(one_half["evidence"]["strength"], "weak", "every game in one seed half")
        self.assertEqual(split["evidence"]["strength"], "weak", "the even half has 2 for, 2 against")


# --------------------------------------------------------------------------------------------------- M5 / M7 ranking
def cnote(nid, gain_lo, own="any", enemy="any", at=None):
    n = {
        "id": nid,
        "text": f"{nid} fact",
        "keys": {"own": own, "enemy": enemy, "effects": []},
        "candidate": f"c_{nid}@all",
        "sign": "+",
        "kind": "play",
        "status": "live",
        "evidence": {"strength": "strong", "gain_lo": gain_lo, "n_with": 30, "n_without": 30},
    }
    if at:
        n["at"] = at
    return n


def snote(nid, support_lo, own="liena", enemy="jonru", at=None, nf=8, **kw):
    n = {
        "id": nid,
        "text": f"{nid} fact",
        "keys": {"own": own, "enemy": enemy, "effects": []},
        "source": "games",
        "kind": "play",
        "status": "live",
        "evidence": {
            "source": "games",
            "strength": "strong",
            "support_lo": support_lo,
            "gain_lo": round(support_lo - 0.5, 3),
            "n_with": nf,
            "n_without": 0,
        },
    }
    if at:
        n["at"] = at
    n.update(kw)
    return n


class Ranking(unittest.TestCase):
    def test_a_matchup_note_outranks_a_general_one_at_the_same_decision(self):
        st = {"notes": [cnote("general_bid", 0.4, at="bid"), snote("matchup_bid", 0.55, at="bid")]}
        r = ML.select(st, st, "liena", "jonru", at="bid", limit=1)
        self.assertEqual(ids(r), ["matchup_bid"])

    def test_measured_differences_and_game_lists_are_not_on_one_scale(self):
        # same scope tier: the measured difference first, whatever the games note's number
        st = {"notes": [snote("games", 0.9, own="any", enemy="any"), cnote("measured", 0.01)]}
        r = ML.select(st, st, "liena", "jonru", limit=2)
        self.assertEqual(ids(r), ["measured", "games"])
        key = ML._rank_key(st["notes"][0])
        self.assertEqual(key[:2], (-0, 1), "tier 0 (general), method 1 (own games)")

    def test_games_notes_rank_by_their_support_bound(self):
        st = {"notes": [snote("lo", 0.55), snote("hi", 0.7), snote("tie_b", 0.6, nf=9), snote("tie_a", 0.6, nf=9)]}
        r = ML.select(st, st, "liena", "jonru")
        self.assertEqual(ids(r), ["hi", "tie_a", "tie_b", "lo"])


# --------------------------------------------------------------------------------------------------- M6 text check
class TextCheck(unittest.TestCase):
    EFF = ["own_card:Liastrum Discharge", "own_card:Twin Flames", "enemy_card:Londriel, Spellwarden"]

    def test_two_notes_on_the_same_card_and_count_keep_the_stronger(self):
        a = snote("a", 0.8, own="polinore", enemy="londriel", tone="gain")
        a["text"] = "Liastrum Discharge after a hit killed 24 of the enemy's units."
        b = snote("b", 0.7, own="polinore", enemy="londriel", tone="gain")
        b["text"] = "Twin Flames killed 5 units, against Discharge's 24 (Liastrum Discharge)."
        st = {"notes": [a, b]}
        r = ML.select(st, st, "polinore", "londriel", self.EFF)
        self.assertEqual(ids(r), ["a"])
        self.assertIn({"id": "b", "duplicate_of": "a"}, r["dropped"])
        self.assertIn("repeats the fact of a", ML.format_selection(r, "polinore", "londriel", []))

    def test_a_gain_and_a_risk_note_on_the_same_card_conflict(self):
        a = snote("a", 0.8, own="polinore", enemy="londriel", tone="gain", text="Twin Flames killed 5 units.")
        b = snote("b", 0.7, own="polinore", enemy="londriel", tone="risk", text="Twin Flames lost 8 targets.")
        st = {"notes": [a, b]}
        r = ML.select(st, st, "polinore", "londriel", self.EFF)
        self.assertEqual(ids(r), ["a"])
        self.assertIn({"id": "b", "conflicts_with": "a"}, r["dropped"])

    def test_the_seekers_of_the_game_are_not_a_shared_subject(self):
        a = snote("a", 0.8, own="polinore", enemy="londriel", tone="gain", text="Londriel, Spellwarden fell 3 times.")
        b = snote("b", 0.7, own="polinore", enemy="londriel", tone="risk", text="Londriel, Spellwarden shot 27 units.")
        st = {"notes": [a, b]}
        self.assertEqual(ids(ML.select(st, st, "polinore", "londriel", self.EFF)), ["a", "b"])


# --------------------------------------------------------------------------------------------------- the pair check
class GamesPairs(unittest.TestCase):
    """Two games notes' favoured seat-games (a gain note's for-games; a risk note's: the population without them) give
    the both / only-A / only-B cells; the existing rules then apply."""

    def setUp(self):
        # Liena wins 1-6 and 7-10 lost, 11-12 won
        self.games = liena_games([1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 1, 1])

    def test_the_cells_come_from_the_games(self):
        a = gnote("a", f=tags(1, 2, 3, 4, 5, 6, 7), tone="gain")
        b = gnote("b", f=tags(1, 2, 3, 4, 5, 8), tone="gain")
        st = {"notes": [a, b]}
        ML.attach_games(st, self.games)
        cells = ML.pair_lookup(st, "g:a", "g:b")
        self.assertEqual(cells[(True, True)], {"n": 5, "wins": 5, "lead_sum": 5.0})
        self.assertEqual(cells[(True, False)]["n"], 2)
        self.assertEqual(cells[(False, True)]["n"], 1)
        self.assertEqual(cells[(False, False)]["n"], 4)
        self.assertTrue(st["game_pairs"])

    def test_a_risk_note_favours_the_games_without_its_fact(self):
        r = gnote("r", f=tags(7, 8, 9, 10), tone="risk")
        g = gnote("g", f=tags(1, 2, 3, 4, 5, 6, 11), tone="gain")
        st = {"notes": [r, g]}
        ML.attach_games(st, self.games)
        cells = ML.pair_lookup(st, "g:r", "g:g")
        self.assertEqual(cells[(True, True)]["n"], 7, "the risk's favoured games are 1-6, 11, 12")

    def test_untested_when_the_both_cell_is_small(self):
        a = gnote("a", f=tags(1, 2, 3, 4, 5, 6, 11, 12), tone="gain")
        b = gnote("b", f=tags(7, 8, 9, 10, 11, 12), tone="both")
        st = {"notes": [a, b]}
        ML.attach_games(st, self.games)
        for n, lo in ((a, 0.8), (b, 0.6)):
            n["evidence"].update({"strength": "strong", "support_lo": lo})
        r = ML.select(st, st, "liena", "jonru")  # both = 11, 12: 2 seat-games (S306: PAIR_MIN 3)
        self.assertEqual(ids(r), ["a", "b"])
        self.assertEqual(r["untested"], [["a", "b"]])

    def test_works_against_drops_the_weaker_note(self):
        games = liena_games([1] * 10 + [0] * 10)
        # a's favoured games 1-14 win 10 of 14 (71%); with b's (both = 1, 11-14) 1 of 5
        a = gnote("a", f=tags(*range(1, 15)), tone="gain")
        b = gnote("b", f=tags(1, *range(11, 19)), tone="both")
        st = {"notes": [a, b]}
        ML.attach_games(st, games)
        for n, lo in ((a, 0.8), (b, 0.6)):
            n["evidence"].update({"strength": "strong", "support_lo": lo})
        r = ML.select(st, st, "liena", "jonru")
        self.assertEqual(ids(r), ["a"])
        self.assertIn({"id": "b", "works_against": "a"}, r["dropped"])

    def test_untested_pairs_are_capped_as_before(self):
        a = gnote("a", f=tags(1, 2), tone="gain")
        b = gnote("b", f=tags(3, 4), tone="gain")
        c = gnote("c", f=tags(5, 6), tone="gain")
        d = gnote("d", f=tags(11, 12), tone="gain")  # S306: UNTESTED_MAX 2, so the fourth is the one dropped
        st = {"notes": [a, b, c, d]}
        ML.attach_games(st, self.games)
        for n, lo in ((a, 0.8), (b, 0.7), (c, 0.6), (d, 0.5)):
            n["evidence"].update({"strength": "strong", "support_lo": lo})
        r = ML.select(st, st, "liena", "jonru")
        self.assertEqual(ids(r), ["a", "b", "c"])
        self.assertIn({"id": "d", "untested_with": "a"}, r["dropped"])

    def test_the_pick_through_notes_view_sees_the_game_pairs(self):
        a = gnote("a", f=tags(1, 2), tone="gain")
        b = gnote("b", f=tags(3, 4), tone="gain")
        c = gnote("c", f=tags(5, 6), tone="gain")
        d = gnote("d", f=tags(11, 12), tone="gain")  # S306: UNTESTED_MAX 2, so the fourth is the one dropped
        st = {"notes": [a, b, c, d]}
        ML.attach_games(st, self.games)
        for n, lo in ((a, 0.8), (b, 0.7), (c, 0.6), (d, 0.5)):
            n["evidence"].update({"strength": "strong", "support_lo": lo})
        r = NV.pick({"store": st}, "liena", "jonru")
        self.assertEqual(ids(r), ["a", "b", "c"])
        self.assertEqual(r["untested"], [["a", "b"], ["a", "c"], ["b", "c"]])

    def test_notes_of_two_populations_are_untested_together(self):
        a = gnote("a", f=tags(1, 2, 3, 4, 5, 6), tone="gain")
        other = gnote("o", f=["001p2"], own="jonru", enemy="liena", tone="gain")
        st = {"notes": [a, other]}
        ML.attach_games(st, self.games)
        self.assertEqual(ML._pair_verdict(st, a, other, 5), "untested")


# --------------------------------------------------------------------------------------------------- check rules
class CheckWording(unittest.TestCase):
    def refusals(self, text):
        n = {"id": "x", "text": text, "keys": {}, "status": "live"}
        out = ML.check({"notes": [n]}, card_check=lambda t: ([], None), seeker_keys=ML.SEEKER_SPELLING)
        return " | ".join(out[0]["refusals"]) if out else ""

    def test_game_numbers_internal_keys_and_ids_are_refused(self):
        self.assertIn("game number", self.refusals("in 105 she ran out at R7"))
        self.assertIn("game number", self.refusals("in the 2 games neither scored (084, 090) you lost"))
        self.assertIn("Seeker key", self.refusals("liena lost all 5"))
        self.assertIn("Seeker key", self.refusals("killed 11 Nartak units"))
        self.assertIn("Seeker key", self.refusals("Ingor's one Cataclysmic Blast"))
        self.assertIn("internal id", self.refusals("as in 096p1"))
        self.assertIn("internal id", self.refusals("see li_graze_mill"))

    def test_proper_names_and_counts_pass(self):
        for ok in (
            "Liena lost all 5; Nar'Tak and In'Gor fell 10 times in 16 games.",
            "Mad Jonru won 9 of 10 by R7, ahead 38-37.",
            "Thundersteps killed 105 units",  # a count, not a game number
        ):
            self.assertEqual(self.refusals(ok), "", ok)


# --------------------------------------------------------------------------------------------------- effect versions
class EffectVersions(unittest.TestCase):
    def setUp(self):
        card = snote("li_mill", 0.7, needs_enemy=["Tormented Head"], text="The Head bearer milled 26 cards.")
        eff = snote(
            "li_mill@effect",
            0.7,
            own="any",
            enemy="any",
            scope="effect",
            effect_of="li_mill",
            text="An enemy mill effect milled 26 cards.",
        )
        eff["keys"]["effects_all"] = ["enemy:mill"]
        self.st = {"notes": [card, eff]}

    def test_the_card_version_where_its_cards_are_in_the_decks(self):
        r = ML.select(self.st, self.st, "liena", "jonru", ["enemy:mill", "enemy_card:Tormented Head"])
        self.assertEqual(ids(r), ["li_mill"])

    def test_the_effect_version_otherwise_and_never_both(self):
        r = ML.select(self.st, self.st, "liena", "jonru", ["enemy:mill", "enemy_card:Corpseleech"])
        self.assertEqual(ids(r), ["li_mill@effect"])
        r = ML.select(self.st, self.st, "sigrith", "jonru", ["enemy:mill", "enemy_card:Tormented Head"])
        self.assertEqual(ids(r), ["li_mill@effect"], "another Seeker: the matchup note does not hold")
        self.assertEqual(ML.select(self.st, self.st, "sigrith", "auric", ["enemy:damage_absorb"])["picked"], [])

    def test_every_listed_effect_is_needed(self):
        self.st["notes"][1]["keys"]["effects_all"] = ["enemy:mill", "own:spell_cancel"]
        self.assertEqual(ML.select(self.st, self.st, "sigrith", "jonru", ["enemy:mill"])["picked"], [])
        r = ML.select(self.st, self.st, "sigrith", "jonru", ["enemy:mill", "own:spell_cancel"])
        self.assertEqual(ids(r), ["li_mill@effect"])

    def test_effect_versions_are_specific_notes_for_the_untested_cap(self):
        e = self.st["notes"][1]
        self.assertEqual(ML._scope_class(e), "specific")
        # four effect notes from four populations beside each other: the fourth is a third untested partner (S306)
        notes = []
        for i, pop in enumerate(("polinore", "morrida", "auric", "sigrith")):
            n = gnote(f"e{i}", f=["001p1"], own=pop, enemy="londriel", tone="gain")
            notes.append(n)
        effs = []
        for i, n in enumerate(notes):
            v = dict(n, id=f"e{i}@effect", effect_of=n["id"], scope="effect", games_enemy="londriel")
            v["keys"] = {"own": "any", "enemy": "any", "effects": [], "effects_all": ["enemy:spell_cancel"]}
            v["evidence"] = {"strength": "strong", "support_lo": 0.8 - i / 10, "n_with": 9, "n_without": 0}
            effs.append(v)
        st = {"notes": effs, "pairs": {}, "game_pairs": True}
        r = ML.select(st, st, "liena", "jonru", ["enemy:spell_cancel"])
        self.assertEqual(ids(r), ["e0@effect", "e1@effect", "e2@effect"])
        self.assertIn({"id": "e3@effect", "untested_with": "e0@effect"}, r["dropped"])

    def test_check_refuses_a_card_name_in_an_effect_version(self):
        self.st["notes"][1]["text"] = "Tormented Head milled 26 cards."
        out = ML.check(self.st, card_check=lambda t: ([], None), card_names={"Tormented Head"})
        self.assertEqual([r["id"] for r in out], ["li_mill@effect"])
        self.assertIn("names a card", out[0]["refusals"][0])


if __name__ == "__main__":
    unittest.main()
