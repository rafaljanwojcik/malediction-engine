"""S300 (2026-12-25): the notes store built from the matchup readers' notes, and the miner's measurement faults.

- mine_lessons: a note carries its own evidence from listed seat-games (`for_games` / `against_games` /
  `games_checked`, tags like "096p1"), computed by `attach_games` from mined.json (never typed); a note may need cards
  in this game's decks (`needs_own` / `needs_enemy`); a passivity-leaning note (`leans: "passive"`) is shown at most
  once a pick.
- notes_view: the decks of this game reach `select` (card entries in the effects list), so `needs_*` is checked there.
- mine_games: a unit returned to hand (Demanifest) is not a defeat; Price of Devotion's sacrifice is an own sacrifice;
  a Seeker's defeat is booked as `seeker_defeat` by the unit's own flag; Gift of Flesh gives half; Dire and an enemy's
  Death Throes are not "own effect"; a spell's attack ("Rebounding Throw's attack by E1") is an attack.

The event lines and unit fields below are copied from real records (planeval2 games 001, 016, 033, 049, 080, 082);
the figures around them are small and synthetic.

    python -m unittest scripts.agent_bridge.tests.test_s300_notes_store
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import mine_games as MG  # noqa: E402
import mine_lessons as ML  # noqa: E402
import notes_view as NV  # noqa: E402

# --------------------------------------------------------------------------------------------------- mine_games


def _view(rnd, me, opp, units, seeker, seat="player2"):
    return (
        "view",
        {},
        {
            "view": {
                "round": rnd,
                "phase": "action",
                "units": units,
                "husks": [],
                "me": {"mastery": me, "seeker": seeker, "seat": seat},
                "opp": {"mastery": opp, "seat": "player1" if seat == "player2" else "player2"},
            }
        },
    )


def _answer(label, events, i):
    return ("answer", {"id": f"d{i}"}, {"delivered": label, "events": list(events)})


def _rec(entries, own, enemy, seat="player2"):
    return {"name": "t300_s1", "entries": entries, "trail": [], "seats": [own, enemy, seat]}


def _unit(uid, card, hp, mine, defeat, **kw):
    u = {"id": uid, "card": card, "hp": hp, "max_hp": max(hp, 8), "mine": mine, "defeat": defeat, "x": 0, "z": 0}
    u.update(kw)
    return u


LONDRIEL = _unit("M1", "Londriel, Spellwarden", 16, True, "defeat: enemy +10 (back to your Seeker zone)", seeker=True)


class Demanifest(unittest.TestCase):
    """049 R5 (Londriel seat): Demanifest returns the carrier M3 to its owner's hand. The enemy gains nothing; the
    owner loses the relic's 10 (the views show it). Not a defeat."""

    def setUp(self):
        m3 = _unit(
            "M3",
            "Conclave Artillerist",
            13,
            True,
            "defeat: enemy +4, you -10 (back to your hand)",
            carrier=True,
            att=["Everlasting Heart"],
        )
        ev = [
            "[OPP] E4 (Akhenzan Shieldmage):",
            "[spell] Red casts Demanifest (channel) on M3 (Conclave Artillerist) {walk=10 played}",
            "Red casts Demanifest on Conclave Artillerist.",
            "[OPP] action_choose_action -> cast Demanifest {walk=10}",
            "[OPP] action_select_spell_target -> M3 (Conclave Artillerist) (for Demanifest) {walk=10}",
            "[OPP] action_choose_action -> end activation end",
        ]
        entries = [
            _view(5, 22, 33, [LONDRIEL, m3], "Londriel, Spellwarden"),
            _answer("end activation", ev, 1),
            _view(5, 12, 33, [LONDRIEL], "Londriel, Spellwarden"),
        ]
        self.m = MG.mine(_rec(entries, "londriel", "polinore"))

    def test_the_enemy_gains_nothing_and_the_ledger_reconciles(self):
        t = self.m["ledger"]["totals"]
        self.assertEqual(t["opp"]["unit_defeat"], 0)
        self.assertEqual(t["opp"]["other"], 0)
        self.assertEqual(t["me"]["carrier_lost"], -10)
        self.assertTrue(self.m["ledger"]["reconciles"])

    def test_listed_as_returned_not_as_a_loss(self):
        ls = self.m["losses"]
        self.assertEqual(len(ls), 1)
        self.assertTrue(ls[0].get("returned_to_hand"))
        self.assertEqual(self.m["scalars"]["own_losses"], 0)
        self.assertEqual(self.m["scalars"]["losses_to_no_roll"], 0)
        self.assertEqual(ML._losses(self.m), [])


class PriceOfDevotion(unittest.TestCase):
    """016 R3 (Vorendal seat): Price of Devotion names the saved ally first and the sacrificed one second."""

    def test_the_sacrifice_is_an_own_sacrifice(self):
        m1 = _unit("M1", "Dead-at-Arms", 4, True, "defeat: enemy +3")
        m4 = _unit("M4", "Stitched Corpse", 8, True, "defeat: enemy +2")
        vor = _unit("M5", "Vorendal, the Dreadheart", 18, True, "defeat: enemy +10", seeker=True)
        ev = [
            "[swift] Red casts Price of Devotion on M1 (Dead-at-Arms), M4 (Stitched Corpse) {walk=4 played}",
            "Essence Binder (Muq'Tovor, Bodybreaker): Stitched Corpse was defeated -- Blue gains 3 echo (0 -> 3).",
            "[heal] M1 (Dead-at-Arms) 4 -> 9 (healed 5, Price of Devotion)",
        ]
        entries = [
            _view(3, 10, 19, [vor, m1, m4], "Vorendal, the Dreadheart", "player1"),
            _answer("target M4 (Stitched Corpse) (DEFEATED: +2 to the enemy)", ev, 1),
            _view(3, 10, 21, [vor, dict(m1, hp=9)], "Vorendal, the Dreadheart", "player1"),
        ]
        m = MG.mine(_rec(entries, "vorendal", "thundersteps", "player1"))
        (x,) = m["losses"]
        self.assertEqual((x["unit"], x["killed_by"]), ("M4", "own effect"))
        self.assertEqual(x["killer"], "own sacrifice (Price of Devotion)")
        self.assertEqual(m["ledger"]["totals"]["opp"]["unit_defeat"], 2)
        self.assertTrue(m["ledger"]["reconciles"])


class SeekerDefeat(unittest.TestCase):
    """033 (Thundersteps seat): the enemy Seeker (Griza, flagged `seeker` in the view; the view's `opp` names no
    Seeker) falls: booked as seeker_defeat, not unit_defeat."""

    def test_the_enemy_seeker_by_the_unit_flag(self):
        ts = _unit("M1", "Thundersteps", 20, True, "defeat: enemy +10 (back to your Seeker zone)", seeker=True)
        gz = _unit("E3", "Griza, Lingering Wound", 2, False, "defeat: you +10 (back to its Seeker zone)", seeker=True)
        ev = ["Red Thundersteps vs Griza, Lingering Wound — d20=15 + acc=5 = 20 vs def=16 → hit, damage=7"]
        entries = [
            _view(4, 20, 20, [ts, gz], "Thundersteps", "player1"),
            _answer("attack E3 (Griza, Lingering Wound)", ev, 1),
            _view(4, 30, 20, [ts], "Thundersteps", "player1"),
        ]
        t = MG.mine(_rec(entries, "thundersteps", "griza", "player1"))["ledger"]["totals"]["me"]
        self.assertEqual((t["seeker_defeat"], t["unit_defeat"]), (10, 0))

    def test_an_old_record_without_the_flag_still_matches_the_card(self):
        ts = _unit("M1", "Thundersteps", 1, True, "defeat: enemy +10 (back to your Seeker zone)")
        e1 = _unit("E1", "Cabra Mauler", 10, False, "defeat: you +4")
        ev = ["Blue Cabra Mauler vs Thundersteps — d20=15 + acc=3 = 18 vs def=12 → hit, damage=4"]
        entries = [
            _view(4, 20, 20, [ts, e1], "Thundersteps", "player1"),
            _answer("end activation", ev, 1),
            _view(4, 20, 30, [e1], "Thundersteps", "player1"),
        ]
        m = MG.mine(_rec(entries, "thundersteps", "griza", "player1"))
        self.assertEqual(m["ledger"]["totals"]["opp"]["seeker_defeat"], 10)
        self.assertTrue(m["losses"][0]["seeker"])


class GiftOfFlesh(unittest.TestCase):
    """082 R4 (In'Gor seat): Gift of Flesh on the own Bloodfeast Raptor (worth 8): the enemy gains half, 4."""

    def test_booked_once_at_half(self):
        rap = _unit("M4", "Bloodfeast Raptor", 4, True, "defeat: enemy +8")
        ev = [
            "[spell] Blue casts Gift of Flesh (channel) on M4 (Bloodfeast Raptor) {walk=5 played}",
            "Blue casts Gift of Flesh on Bloodfeast Raptor.",
            "[Chaotic Impulse] Blue reveals Boneclaw Raider from the top of its deck and discards it (not a spell; "
            "deck now 15)",
        ]
        entries = [
            _view(4, 6, 26, [rap], "In'Gor, the Spiritbound"),
            _answer("target M4 (Bloodfeast Raptor)", ev, 1),
            _view(4, 6, 30, [], "In'Gor, the Spiritbound"),
        ]
        m = MG.mine(_rec(entries, "ingor", "morrida"))
        t = m["ledger"]["totals"]["opp"]
        self.assertEqual((t["unit_defeat"], t["other"]), (4, 0))
        self.assertTrue(m["ledger"]["reconciles"])
        (x,) = m["losses"]
        self.assertEqual((x["worth"], x["killed_by"], x["killer"]), (4, "own effect", "Gift of Flesh"))


class EnemyEffects(unittest.TestCase):
    """080 (Morrida seat, Blue): Dire is always the engaged enemy's skill; Death Throes belong to the unit that fell,
    which is the target of the attack just before them (an own attacker's target: the enemy's Death Throes)."""

    def _one(self, label, events, hp=1, card="Fleshripper"):
        u = _unit("M5", card, hp, True, "defeat: enemy +6")
        e2 = _unit("E2", "Cursehost Boar", 9, False, "defeat: you +2")
        entries = [
            _view(3, 20, 20, [u, e2], "Countess Morrida Umberland"),
            _answer(label, events, 1),
            _view(3, 20, 26, [e2], "Countess Morrida Umberland"),
        ]
        (x,) = MG.mine(_rec(entries, "morrida", "ingor"))["losses"]
        return x

    def test_dire_is_not_own_effect(self):
        x = self._one("activate M5 (Fleshripper)", ["[damage] M5 (Fleshripper) lost 1 health to Dire"])
        self.assertEqual(x["killed_by"], "effect (no roll)")

    def test_the_enemys_death_throes_after_an_own_attack(self):
        ev = [
            "Blue Fleshripper vs Cursehost Boar — d20=19 + acc=3 = 22 vs def=11 → hit, damage=5",
            "[OPP] concurrent_trigger_order -> k2",
            "[damage] M5 (Fleshripper) lost 3 health to death_throes",
        ]
        x = self._one("attack E2 (Cursehost Boar)", ev, hp=3)
        self.assertEqual(x["killed_by"], "effect (no roll)")

    def test_own_death_throes_after_an_enemy_attack_stay_own(self):
        ev = [
            "Red In'Gor, the Spiritbound vs Fleshripper — d20=19 + acc=3 = 22 vs def=12 → hit, damage=5",
            "[damage] M5 (Dead-at-Arms) lost 4 health to death_throes",
        ]
        x = self._one("end activation", ev, hp=4, card="Dead-at-Arms")
        self.assertEqual(x["killed_by"], "own effect")


class SpellAttack(unittest.TestCase):
    """001 R2 (Vorendal seat): Rebounding Throw's attack is rolled (rules_checks_3 item 1): an attack, not no-roll."""

    def test_a_spells_attack_is_an_attack(self):
        u = _unit("M3", "Duskwood Prowler", 2, True, "defeat: enemy +7")
        ev = ["[damage] M3 (Duskwood Prowler) lost 2 health to Rebounding Throw's attack by E1 (Auric Evenhand)"]
        entries = [
            _view(2, 10, 10, [u], "Vorendal, the Dreadheart"),
            _answer("end activation", ev, 1),
            _view(2, 10, 17, [], "Vorendal, the Dreadheart"),
        ]
        m = MG.mine(_rec(entries, "vorendal", "auric"))
        (x,) = m["losses"]
        self.assertEqual(x["killed_by"], "attack")
        self.assertEqual(m["scalars"]["losses_to_no_roll"], 0)


class SpellAttackLine(unittest.TestCase):
    """S301 records: a spell's attack prints a normal attack line labelled "(Rebounding Throw attack)" before its
    damage line (build_record_gaps.md; recorder chat line format)."""

    def test_the_labelled_line_makes_an_attack_not_a_rider(self):
        u = _unit("M3", "Boneclaw Raider", 6, True, "defeat: enemy +6")
        ev = [
            "Red Boneclaw Raider vs Boneclaw Raider (Rebounding Throw attack) — d20=15 + acc=2 = 17 vs def=12 → hit, "
            "damage=6",
            "[damage] M3 (Boneclaw Raider) lost 6 health to an effect",
        ]
        entries = [
            _view(2, 10, 10, [u], "Thundersteps"),
            _answer("end activation", ev, 1),
            _view(2, 10, 16, [], "Thundersteps"),
        ]
        (x,) = MG.mine(_rec(entries, "thundersteps", "auric"))["losses"]
        self.assertEqual(x["killed_by"], "attack")


# rows as scripts/bot_match/recorder.lua writes them (S301 claim and swap rows; an older claim row has `unit` only)
CLAIM_NEW = {
    "game": 0,
    "kind": "claim",
    "owner": "player2",
    "points": 10,
    "round": 1,
    "seq": 161,
    "unit": "deployed_brighthold_custodian_2",
    "card": "Brighthold Custodian",
    "relic": "Guardian's Aegis",
    "husk": "husk_3",
}
CLAIM_OLD = {
    "game": 0,
    "kind": "claim",
    "owner": "player1",
    "points": 10,
    "round": 1,
    "seq": 159,
    "unit": "deployed_x_4",
}
SWAP = {
    "game": 0,
    "kind": "swap",
    "round": 4,
    "phase": "deploy",
    "seat": "player2",
    "card": "Guardian's Aegis",
    "card_type": "relic",
    "from_unit": "deployed_brighthold_custodian_2",
    "from_card": "Brighthold Custodian",
    "to_unit": "deployed_epher,_the_setting_sun_13",
    "to_card": "Epher, the Setting Sun",
}
ITEM_SWAP = dict(SWAP, card="Horned Helmet", card_type="attachment", to_unit="deployed_tragedy_of_greed_18")
DEFEAT_CUSTODIAN = {
    "card": "Brighthold Custodian",
    "kind": "defeat",
    "owner": "player2",
    "round": 4,
    "unit": "deployed_brighthold_custodian_2",
    "worth": 5,
    "killer": "deployed_farsight_ambusher_6",
}
DEFEAT_EPHER = {
    "card": "Epher, the Setting Sun",
    "carrier": True,
    "kind": "defeat",
    "owner": "player2",
    "round": 5,
    "unit": "deployed_epher,_the_setting_sun_13",
    "worth": 8,
    "killer": "deployed_cabra_mauler_5",
}


class RelicCarriers(unittest.TestCase):
    """033 (rules_checks_3 item 4): the Custodian claims Guardian's Aegis in R1, hands it to Epher at the R4 deploy
    swap, dies in R4 without it; Epher dies carrying it in R5."""

    def test_claims_and_the_carrier_at_death_follow_the_swap(self):
        r = MG.relic_track([CLAIM_OLD, CLAIM_NEW, ITEM_SWAP, SWAP, DEFEAT_CUSTODIAN, DEFEAT_EPHER], "player2")
        self.assertEqual(
            r["claims"],
            [
                {"round": 1, "side": "opp", "unit": "deployed_x_4", "card": None, "relic": None, "husk": None},
                {
                    "round": 1,
                    "side": "me",
                    "unit": "deployed_brighthold_custodian_2",
                    "card": "Brighthold Custodian",
                    "relic": "Guardian's Aegis",
                    "husk": "husk_3",
                },
            ],
        )
        self.assertEqual(r["swaps"], 1)
        self.assertEqual(
            [(d["card"], d["carrier"], d["relic"]) for d in r["deaths"]],
            [("Brighthold Custodian", False, None), ("Epher, the Setting Sun", True, "Guardian's Aegis")],
        )

    def test_the_recorder_file_is_compact_json(self):
        import json
        import tempfile

        with tempfile.TemporaryDirectory() as d:
            f = Path(d) / "game_0.jsonl"
            rows = [{"game": 0, "kind": "game", "p1": "thundersteps:hard"}, CLAIM_NEW, SWAP, DEFEAT_EPHER]
            f.write_text("\n".join(json.dumps(r, separators=(",", ":")) for r in rows) + "\n", encoding="utf-8")
            got = MG._record_rows(f)
        self.assertEqual([r["kind"] for r in got], ["claim", "swap", "defeat"])

    def test_mine_reads_the_rows_and_old_records_mine_without_them(self):
        u = _unit("M3", "Duskwood Prowler", 2, True, "defeat: enemy +7")
        entries = [_view(2, 10, 10, [u], "Vorendal, the Dreadheart"), _view(2, 10, 10, [u], "Vorendal, the Dreadheart")]
        rec = _rec(entries, "vorendal", "auric")
        self.assertIsNone(MG.mine(rec)["relics"])
        rec["record_rows"] = [CLAIM_NEW]
        self.assertEqual(MG.mine(rec)["relics"]["claims"][0]["side"], "me")


# --------------------------------------------------------------------------------------------------- the notes store


def seat_game(num, seat, seeker, enemy, win):
    return {
        "game": f"{num}_{seeker}_{enemy}_s9{num}_planp1/{seat}",
        "set": f"{num}_{seeker}_{enemy}_s9{num}_planp1",
        "seat": seat,
        "seeker": seeker,
        "enemy": enemy,
        "scalars": {"win": win, "mean_lead": 1.0},
    }


MINED = [
    seat_game("001", "player1", "liena", "jonru", 0),
    seat_game("001", "player2", "jonru", "liena", 1),
    seat_game("002", "player1", "jonru", "liena", 0),
    seat_game("002", "player2", "liena", "jonru", 1),
    seat_game("003", "player1", "liena", "jonru", 0),
    seat_game("004", "player2", "liena", "jonru", 1),
    seat_game("005", "player1", "liena", "jonru", 0),
    seat_game("006", "player1", "liena", "jonru", 0),
    seat_game("007", "player1", "liena", "jonru", 0),
]


def gnote(nid, own="liena", enemy="jonru", f=(), a=(), checked=None, **kw):
    n = {
        "id": nid,
        "text": f"{nid} text",
        "keys": {"own": own, "enemy": enemy, "effects": []},
        "source": "games",
        "games_seeker": own if own != "any" else kw.pop("games_seeker", None),
        "for_games": list(f),
        "against_games": list(a),
        "games_checked": checked if checked is not None else len(f) + len(a),
        "kind": "play",
        "status": "live",
    }
    n.update(kw)
    return n


class GamesEvidence(unittest.TestCase):
    def test_counts_and_win_rates_come_from_the_mined_seat_games(self):
        st = {"notes": [gnote("a", f=("001p1", "003p1", "005p1", "006p1", "007p1"), a=("002p2",))]}
        ML.attach_games(st, MINED)
        e = st["notes"][0]["evidence"]
        self.assertEqual((e["n_for"], e["n_against"], e["wins_for"], e["wins_against"]), (5, 1, 0, 1))
        self.assertEqual((e["wr_for"], e["wr_against"]), (0.0, 1.0))
        self.assertEqual((e["n_with"], e["n_without"]), (5, 1))  # the rank's size
        self.assertEqual(e["source"], "games")
        self.assertEqual(e["strength"], "weak")  # Wilson lower bound of 5 of 6: 0.44
        self.assertAlmostEqual(e["gain_lo"], round(ML.wilson_lo(5, 6) - 0.5, 3))
        st = {"notes": [gnote("b", f=("001p1", "003p1", "005p1", "006p1", "007p1"))]}
        ML.attach_games(st, MINED)
        # 5 of 5: Wilson 0.57, but S304: every game here has no seed (one seed half), so the halves do not agree
        self.assertEqual(st["notes"][0]["evidence"]["strength"], "weak")
        self.assertFalse(st["notes"][0]["evidence"]["halves_agree"])
        for i, g in enumerate(MINED):
            g["seed"] = i // 2  # 001p1 0, 003p1 2, 007p1 4 (even); 005p1 3, 006p1 3 (odd)
        try:
            ML.attach_games(st, MINED)
        finally:
            for g in MINED:
                g.pop("seed", None)
        self.assertEqual(st["notes"][0]["evidence"]["strength"], "strong")
        self.assertIsNone(st["notes"][0]["evidence"]["wr_against"])

    def test_a_tag_of_the_wrong_seat_or_unknown_is_left_out_and_listed(self):
        st = {"notes": [gnote("a", f=("001p1", "001p2", "099p1"), a=())]}
        ML.attach_games(st, MINED)
        e = st["notes"][0]["evidence"]
        self.assertEqual(e["n_for"], 1)
        self.assertEqual(e["wrong_seat"], ["001p2"])
        self.assertEqual(e["unknown"], ["099p1"])
        self.assertEqual(e["strength"], "weak")

    def test_a_game_in_both_lists_counts_in_neither(self):
        st = {"notes": [gnote("a", f=("001p1", "003p1"), a=("003p1",))]}
        ML.attach_games(st, MINED)
        e = st["notes"][0]["evidence"]
        self.assertEqual((e["n_for"], e["n_against"], e["mixed"]), (1, 0, ["003p1"]))

    def test_a_note_the_games_turn_against_is_retired_and_candidate_notes_are_untouched(self):
        cand = {"id": "c", "text": "t", "candidate": "x@all", "status": "live", "evidence": {"strength": "strong"}}
        bad = gnote("b", f=("002p2",), a=("001p1", "003p1", "005p1", "006p1", "007p1"))
        st = {"notes": [cand, bad]}
        ML.attach_games(st, MINED)
        self.assertEqual(st["notes"][0]["evidence"], {"strength": "strong"})
        self.assertEqual(st["notes"][1]["status"], "retired")

    def test_attach_from_candidates_leaves_the_games_notes_alone(self):
        n = gnote("a", f=("001p1",))
        st = {"notes": [n]}
        ML.attach(st, {"candidates": {}, "pairs": {}})
        self.assertEqual(n["status"], "live")
        self.assertNotIn("evidence", n)

    def test_render_fills_the_games_figures(self):
        n = gnote("a", f=("001p1", "003p1"), a=("002p2",), text="won {wr_for} of {n_for}; against {n_against}")
        ML.attach_games({"notes": [n]}, MINED)
        self.assertEqual(ML.render(n), "won 0% of 2; against 1")

    def test_deterministic(self):
        a = {"notes": [gnote("a", f=("005p1", "001p1"), a=("002p2",))]}
        b = {"notes": [gnote("a", f=("001p1", "005p1"), a=("002p2",))]}
        ML.attach_games(a, MINED)
        ML.attach_games(b, MINED)
        self.assertEqual(a["notes"][0]["evidence"], b["notes"][0]["evidence"])


def live(nid, gain_lo=0.2, n=10, **kw):
    note = {
        "id": nid,
        "text": f"{nid} fact",
        "keys": {"own": "liena", "enemy": "jonru", "effects": []},
        "source": "games",
        "kind": "play",
        "status": "live",
        "evidence": {"source": "games", "strength": "strong", "gain_lo": gain_lo, "n_with": n, "n_without": 1},
    }
    keys = kw.pop("keys", None)
    if keys:
        note["keys"].update(keys)
    note.update(kw)
    return note


class SelectRules(unittest.TestCase):
    def test_needs_cards_in_the_decks_of_this_game(self):
        st = {"notes": [live("a", needs_enemy=["Tormented Head"]), live("b", needs_own=["Trial of Stone"])]}
        r = ML.select(st, st, "liena", "jonru", effects=["enemy_card:Tormented Head"])
        self.assertEqual([n["id"] for n in r["picked"]], ["a"])
        r = ML.select(st, st, "liena", "jonru", effects=["enemy_card:Tormented Head", "own_card:Trial of Stone"])
        self.assertEqual([n["id"] for n in r["picked"]], ["a", "b"])
        self.assertEqual(ML.select(st, st, "liena", "jonru")["picked"], [])

    def test_at_most_one_passive_note_a_pick(self):
        st = {"notes": [live("p1", 0.3, leans="passive"), live("p2", 0.25, leans="passive"), live("x", 0.1)]}
        r = ML.select(st, st, "liena", "jonru")
        self.assertEqual([n["id"] for n in r["picked"]], ["p1", "x"])
        self.assertIn({"id": "p2", "passive_with": "p1"}, r["dropped"])
        self.assertIn("passive", ML.format_selection(r, "liena", "jonru", []))

    def test_a_pick_of_risks_only_takes_the_best_gain_note_in_place_of_its_weakest_risk(self):
        st = {
            "notes": [
                live("r1", 0.4, tone="risk"),
                live("r2", 0.3, tone="risk"),
                live("r3", 0.2, tone="risk"),
                live("g1", 0.1, tone="gain"),
                live("g2", 0.05, tone="both"),
            ]
        }
        r = ML.select(st, st, "liena", "jonru", limit=3)
        self.assertEqual([n["id"] for n in r["picked"]], ["r1", "r2", "g1"])
        self.assertIn({"id": "r3", "gain_side_for": "g1"}, r["dropped"])
        self.assertIn("gain side", ML.format_selection(r, "liena", "jonru", []))

    def test_with_no_strong_gain_note_a_well_supported_weak_one_fills_the_gain_side(self):
        # S307: a supported weak note of this matchup is shown on its own; the gain-side fill is for a Seeker-own one,
        # and "well supported" is SUPPORT_MIN (4) supporting games with 2:1 (g_thin: 3)
        weak_ok = live("g_ok", -0.09, n=6, tone="gain", keys={"enemy": "any"})
        weak_ok["evidence"].update({"strength": "weak", "n_with": 6, "n_without": 2})
        weak_thin = live("g_thin", 0.0, n=3, tone="gain", keys={"enemy": "any"})
        weak_thin["evidence"].update({"strength": "weak", "n_with": 3, "n_without": 0})
        st = {"notes": [live("r1", 0.4, tone="risk"), weak_thin, weak_ok]}
        r = ML.select(st, st, "liena", "jonru")
        self.assertEqual([n["id"] for n in r["picked"]], ["r1", "g_ok"])
        # 3 for and 2 against is not "well supported": nothing added
        weak_ok["evidence"].update({"n_with": 3, "n_without": 2})
        self.assertEqual([n["id"] for n in ML.select(st, st, "liena", "jonru")["picked"]], ["r1"])

    def test_a_pick_with_a_gain_note_is_left_as_it_is(self):
        st = {"notes": [live("r1", 0.4, tone="risk"), live("b", 0.3, tone="both"), live("g", 0.1, tone="gain")]}
        r = ML.select(st, st, "liena", "jonru", limit=2)
        self.assertEqual([n["id"] for n in r["picked"]], ["r1", "b"])

    def test_notes_with_their_own_games_are_not_capped_as_untested_pairs(self):
        st = {"notes": [live("a", 0.3), live("b", 0.2), live("c", 0.1)]}
        r = ML.select(st, st, "liena", "jonru")
        self.assertEqual([n["id"] for n in r["picked"]], ["a", "b", "c"])
        self.assertEqual(r["untested"], [])


class CheckGuards(unittest.TestCase):
    def test_unknown_effect_tag_when_tag_and_needed_card(self):
        n = live("a", keys={"effects": ["enemy:long_range_flyer"]}, when="the enemy has a flyer", needs_own=["Nope"])
        out = ML.check(
            {"notes": [n]},
            card_check=lambda t: ([], None),
            known_when=("deck_clock_favours_me",),
            card_names={"Trial of Stone"},
        )
        (r,) = out
        text = " | ".join(r["refusals"])
        self.assertIn("unknown effect tag 'long_range_flyer'", text)
        self.assertIn("unknown when", text)
        self.assertIn("needs a card not in the card data: 'Nope'", text)


class NotesViewDecks(unittest.TestCase):
    def setUp(self):
        NV.reset()

    def test_effects_for_carries_the_cards_and_pick_checks_needs(self):
        eff = NV.effects_for({"Trial of Stone": 2}, {"Tormented Head": 1}, ("Kar-Mamok",), ("Mad Jonru, Starving Maw",))
        self.assertIn("own_card:Trial of Stone", eff)
        self.assertIn("own_card:Kar-Mamok", eff)
        self.assertIn("enemy_card:Tormented Head", eff)
        st = {"notes": [live("a", needs_enemy=["Tormented Head"]), live("b", needs_enemy=["Lobotomy"])]}
        snap = {"store": st}
        self.assertEqual([n["id"] for n in NV.pick(snap, "liena", "jonru", eff)["picked"]], ["a"])

    def test_an_unknown_enemy_list_shows_no_note_that_needs_its_cards(self):
        eff = NV.effects_for({"Trial of Stone": 2}, None, (), ("Mad Jonru, Starving Maw",))
        st = {"notes": [live("a", needs_enemy=["Tormented Head"])]}
        self.assertEqual(NV.pick({"store": st}, "liena", "jonru", eff)["picked"], [])


if __name__ == "__main__":
    unittest.main()
