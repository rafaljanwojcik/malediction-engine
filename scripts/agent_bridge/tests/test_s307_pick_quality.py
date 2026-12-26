"""S307 (2026-12-25): the quality of the notes pick (the owner's rule: notes are measured facts that make the agent play
better and never hinder; true and useful for the deck being played; gain side as well as risk; no flooding).

- Ranking: a note mined from THIS matchup (own and enemy Seeker both keyed) with SUPPORT_MIN (4) or more supporting
  seat-games outranks every effect-scope note borrowed from another matchup, whatever its strong/weak label; a
  Seeker-own note comes next; borrowed effect notes only fill what is left.
- A games note with SUPPORT_MIN+ supporting seat-games and at least twice as many for as against (`supported`) is
  shown without the weak mark; under that it stays lookup-only.
- Borrowed effect notes: an own-side tag needs the reader's deck to hold it, an enemy-side tag the enemy's; a bare tag
  is refused by `check`; the text must say where the figure comes from ("measured in another matchup"); a version
  whose games come from this very matchup is never shown (its card version did not hold: the figure is not about the
  reader's cards, and "another matchup" would be false).
- Gain side: a note's `side` ("gain" | "risk": scoring or protecting, read from its text) decides the gain-side rule;
  without one its `tone` does (risk -> risk, gain / both -> gain).

    python -m unittest scripts.agent_bridge.tests.test_s307_pick_quality
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import mine_lessons as ML  # noqa: E402
import notes_view as NV  # noqa: E402


def gn(nid, nf, na, own="liena", enemy="jonru", strength="weak", lo=None, **kw):
    """A games note with its evidence as attach_games leaves it."""
    lo = lo if lo is not None else round(ML.wilson_lo(nf, nf + na), 3)
    n = {
        "id": nid,
        "text": f"{nid} fact",
        "keys": {"own": own, "enemy": enemy, "effects": []},
        "source": "games",
        "games_seeker": own if own != "any" else "polinore",
        "kind": "play",
        "status": "live",
        "evidence": {
            "source": "games",
            "strength": strength,
            "n_for": nf,
            "n_against": na,
            "n_with": nf,
            "n_without": na,
            "support_lo": lo,
            "gain_lo": round(lo - 0.5, 3),
            "n_base": 16,
        },
    }
    n.update(kw)
    return n


def eff(nid, tags, nf=12, na=1, origin=("polinore", "londriel"), **kw):
    """A borrowed effect-keyed version (strong unless told)."""
    kw.setdefault("strength", "strong")
    n = gn(nid, nf, na, own="any", enemy="any", scope="effect", effect_of=nid.split("@")[0], **kw)
    n["games_seeker"], n["games_enemy"] = origin
    n["keys"]["effects_all"] = list(tags)
    n["text"] = f"{nid}: measured in another matchup, {{n_base}} games."
    return n


def ids(r):
    return [n["id"] for n in r["picked"]]


LIENA_EFF = ["own:no_roll_damage_spell", "own:forced_charge", "enemy:spell_cancel", "enemy:mill"]


class Ranking(unittest.TestCase):
    def test_a_supported_matchup_note_outranks_a_strong_borrowed_effect_note(self):
        st = {
            "notes": [
                eff("pol_spell@effect", ["own:no_roll_damage_spell"], nf=15, na=0),
                gn("li_mill", 4, 0),  # weak (4 < STRONG_MIN) but 4 supporting seat-games of this matchup
            ]
        }
        r = ML.select(st, st, "liena", "jonru", LIENA_EFF, limit=1)
        self.assertEqual(ids(r), ["li_mill"])
        r = ML.select(st, st, "liena", "jonru", LIENA_EFF)
        self.assertEqual(ids(r), ["li_mill", "pol_spell@effect"], "the borrowed note fills a remaining slot")

    def test_the_order_is_matchup_then_seeker_own_then_borrowed(self):
        own = gn("liena_any", 9, 1, enemy="any", strength="strong")
        st = {
            "notes": [
                eff("b@effect", ["enemy:spell_cancel"], nf=16, na=0),
                own,
                gn("m_weak", 6, 1),
                gn("m_strong", 10, 0, strength="strong"),
            ]
        }
        r = ML.select(st, st, "liena", "jonru", LIENA_EFF)
        self.assertEqual(ids(r), ["m_strong", "m_weak", "liena_any", "b@effect"])
        self.assertGreater(ML._tier(st["notes"][2]), ML._tier(own))
        self.assertGreater(ML._tier(own), ML._tier(st["notes"][0]))

    def test_a_general_note_still_ranks_above_a_borrowed_effect_note(self):
        g = gn("general", 9, 1, own="any", enemy="any", strength="strong", at="bid")
        b = eff("b@effect", ["enemy:spell_cancel"], nf=16, na=0, at="bid")
        st = {"notes": [b, g]}
        self.assertEqual(ids(ML.select(st, st, "liena", "jonru", LIENA_EFF, at="bid", limit=1)), ["general"])


class Support(unittest.TestCase):
    def test_under_four_supporting_games_a_matchup_note_stays_lookup_only(self):
        st = {"notes": [gn("thin", 3, 0)]}
        r = ML.select(st, st, "liena", "jonru")
        self.assertEqual(r["picked"], [])
        self.assertEqual(r["more"], 1)
        self.assertIn("thin fact", NV.more_text({"store": st}, "liena", "jonru"))

    def test_a_note_contradicted_by_more_than_half_its_support_stays_lookup_only(self):
        st = {"notes": [gn("split", 7, 5), gn("two_to_one", 8, 4)]}
        self.assertEqual(ids(ML.select(st, st, "liena", "jonru")), ["two_to_one"])
        self.assertFalse(ML.supported(st["notes"][0]))
        self.assertTrue(ML.supported(st["notes"][1]))

    def test_a_weak_note_of_another_matchup_or_a_borrowed_one_is_not_lifted(self):
        st = {
            "notes": [
                gn("seeker_weak", 6, 0, enemy="any"),
                eff("b@effect", ["enemy:spell_cancel"], nf=6, na=0, strength="weak"),
            ]
        }
        self.assertEqual(ML.select(st, st, "liena", "jonru", LIENA_EFF)["picked"], [])

    def test_a_measured_candidate_note_is_never_supported_by_its_cell_sizes(self):
        n = gn("cand", 60, 10, own="any", enemy="any", candidate="r1_claims_ahead@all")
        n["source"] = None
        self.assertFalse(ML.supported(n))

    def test_the_weak_mark_only_under_support(self):
        self.assertEqual(ML.shown_text(gn("a", 4, 0)), "a fact")
        self.assertEqual(ML.shown_text(gn("b", 3, 0)), "b fact (weak)")
        self.assertEqual(ML.shown_text(gn("c", 7, 5)), "c fact (weak)")
        self.assertEqual(NV.note_line(gn("a", 4, 0)), "  - a fact")
        self.assertIn("[weak evidence]", NV.more_text({"store": {"notes": [gn("b", 3, 0)]}}, "liena", "jonru"))
        self.assertNotIn("[weak evidence]", NV.more_text({"store": {"notes": [gn("a", 4, 0)]}}, "liena", "jonru"))


class EffectGates(unittest.TestCase):
    def test_an_own_side_tag_needs_the_readers_deck_and_an_enemy_side_tag_the_enemys(self):
        own = eff("o@effect", ["own:mill"])
        en = eff("e@effect", ["enemy:mill"])
        st = {"notes": [own, en]}
        self.assertEqual(ids(ML.select(st, st, "liena", "jonru", ["enemy:mill"])), ["e@effect"])
        self.assertEqual(ids(ML.select(st, st, "jonru", "liena", ["own:mill"])), ["o@effect"])
        self.assertEqual(ML.select(st, st, "liena", "auric", ["own:forced_charge"])["picked"], [])

    def test_check_refuses_a_bare_tag_in_an_effect_version(self):
        n = eff("x@effect", ["mill"])
        out = ML.check({"notes": [n]}, card_check=lambda t: ([], None))
        self.assertEqual([r["id"] for r in out], ["x@effect"])
        self.assertIn("own: or enemy:", out[0]["refusals"][0])

    def test_check_refuses_an_effect_version_that_does_not_say_where_its_figure_comes_from(self):
        n = eff("x@effect", ["enemy:mill"])
        self.assertEqual(ML.check({"notes": [n]}, card_check=lambda t: ([], None)), [])
        n["text"] = "In one matchup a seat's spells were cancelled 15 of 32 times."
        out = ML.check({"notes": [n]}, card_check=lambda t: ([], None))
        self.assertIn("another matchup", " ".join(out[0]["refusals"]))

    def test_the_source_clause_renders_its_game_count(self):
        self.assertEqual(ML.render(eff("x@effect", ["enemy:mill"])), "x@effect: measured in another matchup, 16 games.")

    def test_a_version_whose_games_are_this_matchup_is_never_shown(self):
        card = gn("li_mill", 4, 0, needs_enemy=["Tormented Head"])
        v = eff("li_mill@effect", ["enemy:mill"], origin=("liena", "jonru"))
        st = {"notes": [card, v]}
        # Jonru's list without the Head: the card version does not hold, and the effect version is this matchup's
        self.assertEqual(ML.select(st, st, "liena", "jonru", ["enemy:mill", "enemy_card:Corpseleech"])["picked"], [])
        self.assertNotIn("li_mill@effect", NV.more_text({"store": st}, "liena", "jonru", ["enemy:mill"]))
        # another Seeker against a mill deck: shown
        r = ML.select(st, st, "sigrith", "jonru", ["enemy:mill"])
        self.assertEqual(ids(r), ["li_mill@effect"])


class GainSide(unittest.TestCase):
    def test_the_side_field_decides_and_a_both_toned_defensive_note_is_a_risk(self):
        a = gn("carriers_back", 12, 0, strength="strong", tone="both", side="risk")
        b = gn("cancels", 16, 0, strength="strong", tone="gain", side="risk")
        g = gn("artillery_kills", 5, 2, tone="both", side="gain")
        st = {"notes": [a, b, g]}
        r = ML.select(st, st, "liena", "jonru", limit=2)
        # ranked cancels (16-0), carriers_back (12-0), artillery_kills (5-2): both picked are defensive, so the
        # gain-side note takes the weaker one's slot (by tone alone both count as gain and nothing would change)
        self.assertEqual(ids(r), ["cancels", "artillery_kills"])
        self.assertIn({"id": "carriers_back", "gain_side_for": "artillery_kills"}, r["dropped"])

    def test_without_a_side_the_tone_decides_as_before(self):
        self.assertEqual(ML._side({"tone": "both"}), "gain")
        self.assertEqual(ML._side({"tone": "gain"}), "gain")
        self.assertEqual(ML._side({"tone": "risk"}), "risk")
        self.assertIsNone(ML._side({}))
        self.assertEqual(ML._side({"tone": "both", "side": "risk"}), "risk")

    def test_a_free_slot_takes_the_gain_note(self):
        a = gn("r1", 12, 0, strength="strong", tone="risk")
        g = gn("g1", 5, 1, tone="gain", text="g1 fact", side="gain")
        st = {"notes": [a, g]}
        # g1 is eligible on its own (supported, this matchup) and simply joins
        self.assertEqual(ids(ML.select(st, st, "liena", "jonru", limit=3)), ["r1", "g1"])

    def test_a_weak_gain_note_borrowed_from_another_matchup_never_fills_the_gain_side(self):
        a = gn("r1", 12, 0, strength="strong", tone="risk")
        g = eff("g@effect", ["enemy:mill"], nf=6, na=0, strength="weak", tone="gain")
        st = {"notes": [a, g]}
        self.assertEqual(ids(ML.select(st, st, "liena", "jonru", ["enemy:mill"])), ["r1"])

    def test_a_seeker_own_supported_gain_note_may_fill_the_gain_side(self):
        a = gn("r1", 12, 0, strength="strong", tone="risk")
        g = gn("g_own", 6, 1, enemy="any", tone="gain")
        st = {"notes": [a, g]}
        self.assertEqual(ids(ML.select(st, st, "liena", "jonru")), ["r1", "g_own"])

    def test_a_gain_note_dropped_only_as_untested_still_fills_an_all_risk_pick(self):
        # the auric vs vorendal shape: three risk notes; the one gain note has no measured pair with them
        r1 = gn("r1", 8, 1, strength="strong", tone="risk", lo=0.6)
        r2 = gn("r2", 12, 3, strength="strong", tone="risk", lo=0.55)
        r3 = gn("r3", 5, 1, tone="risk", lo=0.45)
        g = gn("g", 6, 2, tone="gain", lo=0.4)
        st = {"notes": [r1, r2, r3, g], "pairs": {}, "game_pairs": True}
        for n in st["notes"]:
            n["keys"] = {"own": "auric", "enemy": "vorendal", "effects": []}
        r = ML.select(st, st, "auric", "vorendal")
        self.assertEqual(ids(r), ["r1", "r2", "r3", "g"])
        self.assertNotIn("untested_with", " ".join(str(d) for d in r["dropped"]))
        self.assertIn(["r1", "g"], r["untested"])

    def test_a_general_gain_note_never_takes_a_matchup_notes_slot(self):
        a = gn("li_carriers", 12, 0, strength="strong", tone="both", side="risk")
        g = gn("r1_claims", 60, 60, own="any", enemy="any", strength="strong", tone="both")
        st = {"notes": [a, g]}
        self.assertEqual(ids(ML.select(st, st, "liena", "jonru", limit=1)), ["li_carriers"])

    def test_a_decision_pick_is_never_traded_for_the_gain_side(self):
        a = gn("gz_no_claim", 4, 0, tone="risk", at="bid")
        g = gn("gz_bid_gain", 9, 1, strength="strong", tone="gain", at="bid", lo=0.4)
        st = {"notes": [a, g]}
        # gz_no_claim ranks first (support .51 against .40); at the bid it stays, at plan time it would be traded
        self.assertEqual(ids(ML.select(st, st, "griza", "thundersteps", at="bid", limit=1)), [])
        a["keys"] = g["keys"] = {"own": "griza", "enemy": "thundersteps", "effects": []}
        self.assertEqual(ids(ML.select(st, st, "griza", "thundersteps", at="bid", limit=1)), ["gz_no_claim"])
        for n in (a, g):
            n.pop("at")
        r = ML.select(st, st, "griza", "thundersteps", limit=1)
        self.assertEqual(ids(r), ["gz_bid_gain"])

    def test_the_store_shape_accepts_a_side_string_only(self):
        st = {"notes": [gn("a", 4, 0, side="gain")]}
        self.assertEqual(NV.validate_store(st), [])
        st["notes"][0]["side"] = 1
        self.assertIn("side is not a string", NV.validate_store(st)[0])
        st["notes"][0]["side"] = "offence"
        self.assertIn("side", NV.validate_store(st)[0])


if __name__ == "__main__":
    unittest.main()
