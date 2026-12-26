"""The offline lessons miner (mine_lessons.py): candidate lessons measured from both seats' records, a notes store whose
evidence is computed (never typed, never summed across notes), retirement, the deterministic pick for one game with the
pair check (notes picked together interact), the card-facts hook, and the deck effect tags.

The seat-game fixtures below copy the shape of `mine_games.py` output (the fields `mined.json` really has: game, set,
seed, seeker, enemy, seat, game_plan, through, losses, scalars); the values are synthetic.

    python -m unittest scripts.agent_bridge.tests.test_mine_lessons
"""

from __future__ import annotations

import io
import json
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import mine_lessons as ML  # noqa: E402

LOSS_KEYS = {
    "hp_when_killing_activation_began": 8,
    "hurt_in_killing_activation": ["attack"],
    "name_shared": False,
    "risk_at_last_view_before_next_round": 0,
    "risk_at_last_view_before_this_or_next": 0,
    "risk_at_last_view_before_this_round": 0,
    "risk_where_left_next_round": 0,
    "risk_where_left_this_or_next": 0,
    "risk_where_left_this_round": 0,
}


def loss(card="Cabra Mauler", carrier=False, seeker=False, killed_by="attack", killer="Blue Deadeye Archer", rnd=2):
    d = dict(LOSS_KEYS)
    d.update(
        {
            "round": rnd,
            "unit": "M2",
            "card": card,
            "worth": 4,
            "carrier": carrier,
            "seeker": seeker,
            "killed_by": killed_by,
            "killer": killer,
        }
    )
    return d


def seat_game(
    idx,
    own="auric",
    enemy="vorendal",
    seat="player1",
    win=True,
    lead=5.0,
    carriers=0,
    seeker_dead=0,
    r1=(1, 1),
    bid_won=False,
    bid_cost=1,
    ended_by="mastery",
    losses=None,
    seed=None,
    plan=True,
):
    label = f"{idx:03d}_{own}_{enemy}_s{seed or 2000 + idx}_planp1"
    ls = list(losses or [])
    ls += [loss(carrier=True) for _ in range(carriers)]
    ls += [loss(card="Auric Evenhand", seeker=True) for _ in range(seeker_dead)]
    return {
        "game": f"{label}/{seat}",
        "set": label,
        "seed": seed or 2000 + idx,
        "seeker": own,
        "enemy": enemy,
        "seat": seat,
        "game_plan": plan,
        "lessons": plan,
        "through": {
            "result": "win" if win else "loss",
            "ended_by": ended_by,
            "rounds": 8,
            "mean_lead": lead,
            "final_margin": lead * 2,
        },
        "losses": ls,
        "scalars": {
            "win": 1 if win else 0,
            "mean_lead": lead,
            "final_margin": lead * 2,
            "own_carriers_lost": carriers,
            "me_relic_claims": 10,
            "own_seeker_defeats": seeker_dead,
            "r1_claims_me": r1[0],
            "r1_claims_opp": r1[1],
            "setup_bid_won": 1 if bid_won else 0,
            "setup_bid_cost": bid_cost,
            "setup_bid_cost_opp": 1,
            "me_husk_reclaims": 0,
            "losses_to_no_roll": 0,
            "seeker_low_exposed": 0,
            "echo_at_end": 5,
        },
    }


def manifest_for(games):
    labels = sorted({g["set"] for g in games})
    return {
        "games": [
            {"label": lab, "matchup": ":".join(lab.split("_")[1:3]), "seed": int(lab.split("_s")[1].split("_")[0])}
            for lab in labels
        ]
    }


def carrier_pool():
    """20 seat-games: 10 with no carrier lost (8 won), 10 with one or more lost (2 won)."""
    gs = []
    for i in range(10):
        gs.append(seat_game(i, win=i < 8, lead=10.0 if i < 8 else -5.0, carriers=0))
    for i in range(10, 20):
        gs.append(seat_game(i, win=i < 12, lead=-10.0, carriers=1 if i % 2 else 2))
    return gs


class Candidates(unittest.TestCase):
    def test_carrier_condition_counts_and_rates(self):
        c = ML.compute_candidates(carrier_pool(), manifests=[manifest_for(carrier_pool())])
        cand = c["candidates"]["carriers_lost_0@all"]
        self.assertEqual((cand["n_with"], cand["n_without"]), (10, 10))
        self.assertEqual((cand["wins_with"], cand["wins_without"]), (8, 2))
        self.assertAlmostEqual(cand["wr_with"], 0.8)
        self.assertAlmostEqual(cand["wr_without"], 0.2)
        self.assertAlmostEqual(cand["diff"], 0.6)
        self.assertAlmostEqual(cand["lead_with"], (8 * 10 - 2 * 5) / 10)
        self.assertEqual(cand["strength"], "strong")
        lo, hi = cand["ci"]
        self.assertTrue(lo > 0 < hi)

    def test_scopes_own_enemy_matchup(self):
        c = ML.compute_candidates(carrier_pool())
        ids = set(c["candidates"])
        self.assertIn("carriers_lost_0@own:auric", ids)
        self.assertIn("carriers_lost_0@enemy:vorendal", ids)
        self.assertIn("carriers_lost_0@matchup:auric~vorendal", ids)

    def test_both_seats_counted(self):
        gs = [seat_game(i, seat="player1" if i % 2 else "player2", plan=bool(i % 2)) for i in range(12)]
        c = ML.compute_candidates(gs)
        self.assertEqual(c["seat_games"], 12)
        self.assertEqual(c["arms"], {"control": 6, "plan": 6})

    def test_small_cells_weak_and_level_r1_excluded(self):
        gs = [seat_game(0, r1=(2, 1)), seat_game(1, r1=(1, 2), win=False), seat_game(2, r1=(1, 1))]
        c = ML.compute_candidates(gs, min_cell=1)
        cand = c["candidates"]["r1_claims_ahead@all"]
        self.assertEqual((cand["n_with"], cand["n_without"]), (1, 1))  # the level game is in neither side
        self.assertEqual(cand["strength"], "weak")

    def test_manifest_filters_games(self):
        gs = carrier_pool()
        man = manifest_for(gs[:15])
        c = ML.compute_candidates(gs, manifests=[man])
        self.assertEqual(c["seat_games"], 15)
        self.assertEqual(c["skipped_not_in_manifest"], 5)

    def test_deck_out_is_descriptive_not_strong(self):
        gs = [seat_game(i, ended_by="empty_deck" if i < 6 else "mastery", win=i < 6 or i % 2 == 0) for i in range(16)]
        c = ML.compute_candidates(gs)
        cand = c["candidates"]["enemy_deck_ran_out@all"]
        self.assertTrue(cand["descriptive"])
        self.assertEqual(cand["strength"], "descriptive")

    def test_tables_killers_by_enemy(self):
        gs = [seat_game(i, losses=[loss(killer="Red Vorendal, the Dreadheart (skill attack)")]) for i in range(3)]
        c = ML.compute_candidates(gs)
        top = c["tables"]["killers_by_enemy"]["vorendal"]
        self.assertEqual(top[0], ["Vorendal, the Dreadheart", 3])
        own = [seat_game(0, losses=[loss(killer="Corpse Explosion", killed_by="own effect")])]
        own.append(seat_game(1, losses=[loss(killer="a spell (Unmake)", killed_by="spell (no roll)")]))
        self.assertEqual(ML.compute_candidates(own)["tables"]["killers_by_enemy"]["vorendal"], [["spell: Unmake", 1]])

    def test_carriers_lost_0_needs_a_claim(self):
        gs = carrier_pool()
        for g in gs[:4]:
            g["scalars"]["me_relic_claims"] = 0
        cand = ML.compute_candidates(gs)["candidates"]["carriers_lost_0@all"]
        self.assertEqual((cand["n_with"], cand["n_without"]), (6, 10))

    def test_interval_has_width_at_zero_and_full(self):
        gs = [seat_game(i, win=i < 5, carriers=0 if i < 5 else 1) for i in range(10)]
        lo, hi = ML.compute_candidates(gs)["candidates"]["carriers_lost_0@all"]["ci"]
        self.assertLess(lo, 1.0)
        self.assertGreater(hi - lo, 0.1)


class EffectScopes(unittest.TestCase):
    def test_effect_scopes_pool_seekers(self):
        enemies = ("jonru", "liena", "vorendal")
        gs = [seat_game(i, enemy=enemies[i % 3], carriers=0 if i % 2 else 1) for i in range(18)]
        c = ML.compute_candidates(gs, tags_by_seeker={"jonru": ["mill"], "liena": ["mill", "forced_charge"]})
        self.assertEqual(c["candidates"]["carriers_lost_0@enemy_has:mill"]["n_with"], 6)  # jonru + liena: 12 games
        self.assertNotIn(
            "carriers_lost_0@enemy_has:forced_charge", c["candidates"]
        )  # liena's games only: the same as enemy:liena
        self.assertIn("carriers_lost_0@enemy:liena", c["candidates"])
        self.assertNotIn("carriers_lost_0@enemy_has:mill", ML.compute_candidates(gs)["candidates"])


class Pairs(unittest.TestCase):
    def test_pair_cells(self):
        gs = []
        # carriers_lost_0 and own_seeker_defeated: both / A only / B only / neither, 6 each
        for i in range(24):
            a, b = i % 4 in (0, 1), i % 4 in (0, 2)
            gs.append(seat_game(i, carriers=0 if a else 1, seeker_dead=1 if b else 0, win=(i % 4 == 1)))
        c = ML.compute_candidates(gs, pair_min=5)
        self.assertEqual(c["pair_min"], 5)
        p = ML.pair_lookup(c, "carriers_lost_0@all", "own_seeker_defeated@all")
        self.assertIsNotNone(p)
        # cells keyed by (state of the first named candidate, state of the second)
        self.assertEqual(p[(True, True)]["n"], 6)
        self.assertEqual(p[(True, False)]["wins"], 6)
        self.assertEqual(p[(False, False)]["n"], 6)
        # the order of naming does not matter
        q = ML.pair_lookup(c, "own_seeker_defeated@all", "carriers_lost_0@all")
        self.assertEqual(q[(False, True)]["wins"], 6)

    def test_sparse_pairs_not_stored(self):
        # 16 seat-games, 4 in each cell: below pair_min 5 everywhere -> not stored; with pair_min 4 -> stored
        gs = [
            seat_game(i, carriers=0 if i % 4 in (0, 1) else 1, seeker_dead=1 if i % 4 in (0, 2) else 0, win=i % 4 == 1)
            for i in range(16)
        ]
        self.assertIn("own_seeker_defeated@all", ML.compute_candidates(gs, pair_min=5)["candidates"])
        c = ML.compute_candidates(gs, pair_min=5)
        self.assertIsNone(ML.pair_lookup(c, "carriers_lost_0@all", "own_seeker_defeated@all"))
        c = ML.compute_candidates(gs, pair_min=4)
        self.assertEqual(ML.pair_lookup(c, "carriers_lost_0@all", "own_seeker_defeated@all")[(True, True)]["n"], 4)

    def test_pairs_only_between_strong_candidates(self):
        gs = []
        for i in range(24):
            a, b = i % 4 in (0, 1), i % 4 in (0, 2)
            gs.append(seat_game(i, carriers=0 if a else 1, seeker_dead=1 if b else 0, win=(i % 4 == 1)))
        gs += [seat_game(100 + i, r1=(2, 1) if i % 2 else (1, 2), win=i % 3 == 0) for i in range(12)]
        c = ML.compute_candidates(gs, pair_min=5)
        self.assertEqual(c["candidates"]["r1_claims_ahead@all"]["strength"], "weak")
        self.assertIsNone(ML.pair_lookup(c, "carriers_lost_0@all", "r1_claims_ahead@all"))
        self.assertIsNotNone(ML.pair_lookup(c, "carriers_lost_0@all", "own_seeker_defeated@all"))
        self.assertEqual(c["pairs_between"], "strong candidates")

    def test_untested_when_needed_cell_small(self):
        # stored (one cell has 10) but the cell of both favoured states has 2: untested, not judged
        c = {"pair_min": 5, "pairs": {ML.pair_key("a@all", "b@all"): [[2, 0, 0], [10, 9, 0], [10, 5, 0], [10, 5, 0]]}}
        p, n = note("p", "a@all"), note("n", "b@all")
        self.assertEqual(ML._pair_verdict(c, p, n, 5), "untested")
        n["sign"] = "-"  # favours b false: the (True, False) cell, 10 seat-games, 90% = a alone's 75%+
        self.assertEqual(ML._pair_verdict(c, p, n, 5), "ok")


def note(nid, cand, sign="+", own="any", enemy="any", effects=(), when=None, kind="play", status="live", text=None):
    n = {
        "id": nid,
        "text": text or f"note {nid}: seats with it won {{wr_with}} of {{n_with}}",
        "keys": {"own": own, "enemy": enemy, "effects": list(effects)},
        "candidate": cand,
        "sign": sign,
        "kind": kind,
        "status": status,
    }
    if when:
        n["when"] = when
    return n


def fake_cand(diff, n=40, wr_with=None, ci_half=0.1):
    ww = wr_with if wr_with is not None else 0.5 + diff / 2
    return {
        "n_with": n // 2,
        "n_without": n - n // 2,
        "wins_with": round(ww * (n // 2)),
        "wins_without": 0,
        "wr_with": ww,
        "wr_without": ww - diff,
        "lead_with": 1.0,
        "lead_without": -1.0,
        "diff": diff,
        "ci": [diff - ci_half, diff + ci_half],
        "strength": "strong" if abs(diff) > ci_half else "weak",
        "descriptive": False,
        "halves_agree": True,
    }


class Attach(unittest.TestCase):
    def test_evidence_copied_never_summed(self):
        cands = {"candidates": {"a@all": fake_cand(0.3)}, "pairs": {}, "pair_min": 5}
        store = {"notes": [note("n1", "a@all"), note("n2", "a@all")]}
        ML.attach(store, cands)
        e1, e2 = store["notes"][0]["evidence"], store["notes"][1]["evidence"]
        self.assertEqual(e1, e2)
        self.assertEqual(e1["n_with"] + e1["n_without"], 40)  # not 80
        self.assertAlmostEqual(e1["gain"], 0.3)

    def test_attach_twice_is_idempotent(self):
        cands = {"candidates": {"a@all": fake_cand(0.3)}, "pairs": {}, "pair_min": 5}
        store = {"notes": [note("n1", "a@all")]}
        ML.attach(store, cands)
        first = json.dumps(store, sort_keys=True)
        ML.attach(store, cands)
        self.assertEqual(json.dumps(store, sort_keys=True), first)

    def test_retire_when_evidence_turns(self):
        cands = {"candidates": {"a@all": fake_cand(-0.1), "b@all": fake_cand(0.2)}, "pairs": {}, "pair_min": 5}
        store = {"notes": [note("up", "a@all"), note("warn", "b@all", sign="-"), note("ok", "a@all", sign="-")]}
        ML.attach(store, cands)
        st = {n["id"]: n["status"] for n in store["notes"]}
        self.assertEqual(st, {"up": "retired", "warn": "retired", "ok": "live"})
        self.assertIn("against", store["notes"][0]["retired_reason"])

    def test_no_retire_on_few_games(self):
        cands = {"candidates": {"a@all": fake_cand(-0.1, n=6)}, "pairs": {}, "pair_min": 5}
        store = {"notes": [note("up", "a@all")]}
        ML.attach(store, cands)
        self.assertEqual(store["notes"][0]["status"], "live")

    def test_retire_missing_candidate(self):
        store = {"notes": [note("gone", "x@all")]}
        ML.attach(store, {"candidates": {}, "pairs": {}, "pair_min": 5})
        self.assertEqual(store["notes"][0]["status"], "retired")
        self.assertIn("no longer", store["notes"][0]["retired_reason"])

    def test_null_note(self):
        flat = fake_cand(0.0, n=240, ci_half=0.1)
        flat["strength"] = "weak"
        moved = fake_cand(0.3, n=240, ci_half=0.1)
        cands = {"candidates": {"flat@all": flat, "moved@all": moved}, "pairs": {}, "pair_min": 5}
        store = {"notes": [note("bid", "flat@all", sign="="), note("bid2", "moved@all", sign="=")]}
        ML.attach(store, cands)
        e = store["notes"][0]["evidence"]
        self.assertEqual(e["strength"], "strong")  # the interval stays within +-0.15
        self.assertAlmostEqual(e["gain_lo"], 0.05)
        self.assertEqual(store["notes"][0]["status"], "live")
        self.assertEqual(store["notes"][1]["status"], "retired")
        self.assertIn("difference appeared", store["notes"][1]["retired_reason"])

    def test_render_fills_numbers(self):
        n = note("n1", "a@all", text="no carrier lost: won {wr_with}; one or more lost: {wr_without} ({n} games)")
        n["evidence"] = ML.evidence_from(fake_cand(0.4, n=40, wr_with=0.75), "+")
        self.assertEqual(ML.render(n), "no carrier lost: won 75%; one or more lost: 35% (40 games)")


def store_for_select():
    cands = {
        "g1@all": fake_cand(0.40, n=200, ci_half=0.1),
        "g2@all": fake_cand(0.30, n=200, ci_half=0.1),
        "s1@own:jonru": fake_cand(0.50, n=20, ci_half=0.3),
        "e1@enemy:jonru": fake_cand(0.35, n=30, ci_half=0.2),
        "w1@all": fake_cand(0.05, n=40, ci_half=0.2),
    }
    notes = [
        note("g1", "g1@all"),
        note("g2", "g2@all"),
        note("s1", "s1@own:jonru", own="jonru"),
        note("e1", "e1@enemy:jonru", enemy="jonru", effects=["enemy:mill"]),
        note("w1", "w1@all"),
        note("conn", "g1@all", kind="connector"),
        note("old", "g1@all", status="retired"),
        note("when", "g2@all", when="deck_clock_favours_me"),
    ]
    store = {"notes": notes}
    c = {"candidates": cands, "pairs": {}, "pair_min": 5}
    ML.attach(store, c)
    return store, c


class Select(unittest.TestCase):
    def pick(self, **kw):
        store, c = store_for_select()
        args = {"own": "liena", "enemy": "jonru", "effects": ["enemy:mill"], "live": [], "limit": 5, "max_chars": 800}
        args.update(kw)
        return ML.select(store, c, **args)

    def ids(self, r):
        return [n["id"] for n in r["picked"]]

    def test_keys_and_kind_and_status(self):
        r = self.pick()
        ids = self.ids(r)
        self.assertNotIn("conn", ids)
        self.assertNotIn("old", ids)
        self.assertNotIn("s1", ids)  # own jonru, this game's own is liena
        self.assertIn("e1", ids)

    def test_effects_required_when_listed(self):
        r = self.pick(effects=["own:mill"])  # the note wants the enemy's mill
        self.assertNotIn("e1", self.ids(r))
        r = self.pick(effects=["enemy:mill"])
        self.assertIn("e1", self.ids(r))

    def test_when_gate(self):
        def seen(r):  # picked, or reached the pair check (it shares g2's fact and is g1's second untested partner)
            return self.ids(r) + [d["id"] for d in r["dropped"]]

        self.assertNotIn("when", seen(self.pick()))
        self.assertIn("when", seen(self.pick(live=["deck_clock_favours_me"])))
        store, c = store_for_select()
        store["notes"] = [n for n in store["notes"] if n["id"] in ("when", "e1")]
        r = ML.select(store, c, own="liena", enemy="jonru", effects=[], live=["deck_clock_favours_me"])
        self.assertEqual(self.ids(r), ["when"])

    def test_ranked_by_lower_bound(self):
        r = self.pick()
        # S304: the scope tier first (e1 is keyed to the enemy Seeker and an effect; g1, g2 are general), then the
        # lower bounds: g1 .30, g2 .20; w1 weak (not shown by default)
        self.assertEqual(self.ids(r), ["e1", "g1", "g2"])
        self.assertEqual(r["more"], 1)  # w1: matched, weak

    def test_limit_and_budget(self):
        r = self.pick(limit=2)
        self.assertEqual(self.ids(r), ["e1", "g1"])  # S304: e1's scope tier ranks it first
        self.assertEqual(r["more"], 2)
        one = len(ML.render_line(r["picked"][0]))
        r = self.pick(max_chars=one + 1)
        self.assertEqual(len(r["picked"]), 1)
        self.assertLessEqual(sum(len(ML.render_line(n)) + 1 for n in r["picked"]), one + 1)

    def test_deterministic(self):
        a = json.dumps(self.pick(), sort_keys=True)
        for _ in range(3):
            self.assertEqual(json.dumps(self.pick(), sort_keys=True), a)
        store, c = store_for_select()
        store["notes"].reverse()
        r = ML.select(store, c, own="liena", enemy="jonru", effects=["enemy:mill"], live=[], limit=5, max_chars=800)
        self.assertEqual(json.dumps(r, sort_keys=True), a)


def cells(tt, tf, ft, ff):
    """[n, wins, lead sum] per cell, (A, B) states in the order TT, TF, FT, FF."""
    return [list(x) for x in (tt, tf, ft, ff)]


class PairCheck(unittest.TestCase):
    def setUp(self):
        self.store, self.c = store_for_select()

    def run_pick(self, effects=("enemy:mill",)):
        return ML.select(
            self.store, self.c, own="liena", enemy="jonru", effects=list(effects), live=[], limit=5, max_chars=800
        )

    def test_works_against_is_dropped(self):
        # g1 alone (its recommended state True) wins 80%; with g2's recommended state too, 20% of 30
        self.c["pairs"][ML.pair_key("g1@all", "g2@all")] = cells((30, 6, 0), (70, 74, 0), (50, 20, 0), (50, 20, 0))
        self.c["pairs"][ML.pair_key("g1@all", "e1@enemy:jonru")] = cells((20, 16, 0), (10, 8, 0), (5, 2, 0), (5, 2, 0))
        r = self.run_pick()
        self.assertNotIn("g2", [n["id"] for n in r["picked"]])
        self.assertIn({"id": "g2", "works_against": "g1"}, r["dropped"])

    def test_good_pair_kept(self):
        self.c["pairs"][ML.pair_key("g1@all", "g2@all")] = cells((60, 50, 0), (40, 30, 0), (50, 20, 0), (50, 20, 0))
        r = self.run_pick()
        self.assertIn("g2", [n["id"] for n in r["picked"]])
        self.assertEqual(r["dropped"], [])

    def test_untested_limit_two_per_picked_note_same_scope(self):
        # no pair data at all: g1, g2, g3 general -> g2 and g3 kept as g1's two untested partners (S306: UNTESTED_MAX
        # 2), g4 would be a third: dropped; e1 is Seeker-specific: different scope from all, kept and reported
        self.c["candidates"]["g3@all"] = fake_cand(0.25, n=200, ci_half=0.1)
        self.c["candidates"]["g4@all"] = fake_cand(0.24, n=200, ci_half=0.1)
        self.store["notes"] += [note("g3", "g3@all"), note("g4", "g4@all")]
        ML.attach(self.store, self.c)
        r = self.run_pick()
        ids = [n["id"] for n in r["picked"]]
        self.assertEqual(ids, ["e1", "g1", "g2", "g3"])  # S304: e1's scope tier ranks it first
        self.assertIn({"id": "g4", "untested_with": "g1"}, r["dropped"])
        self.assertIn(["g1", "g2"], r["untested"])
        self.assertIn(["e1", "g1"], r["untested"])

    def test_same_fact_in_two_scopes_is_dropped(self):
        # lower bound .05, below g1's .30: the more specific note still carries the fact
        self.c["candidates"]["g1@enemy:jonru"] = fake_cand(0.3, n=30, ci_half=0.25)
        self.store["notes"].append(note("g1_vs_jonru", "g1@enemy:jonru", enemy="jonru"))
        ML.attach(self.store, self.c)
        r = self.run_pick()
        ids = [n["id"] for n in r["picked"]]
        self.assertIn("g1_vs_jonru", ids)
        self.assertNotIn("g1", ids)
        self.assertIn({"id": "g1", "repeats": "g1_vs_jonru"}, r["dropped"])

    def test_pair_key_symmetric(self):
        self.assertEqual(ML.pair_key("a", "b"), ML.pair_key("b", "a"))


class CardGuard(unittest.TestCase):
    def test_check_reports_refused(self):
        store = {"notes": [note("ok", "a@all", text="fine"), note("bad", "a@all", text="Vorendal's Helm of Wrath")]}

        def fake(text):
            return (["Helm of Wrath is a relic"], 1) if "Helm" in text else ([], 0)

        with mock.patch.object(ML, "_card_check", fake):
            out = ML.check(store)
        self.assertEqual([r["id"] for r in out], ["bad"])
        self.assertEqual(out[0]["refusals"], ["Helm of Wrath is a relic"])

    def test_check_uses_card_facts(self):
        import card_facts

        with mock.patch.object(card_facts, "check", return_value=(["x"], 1)) as m:
            out = ML.check({"notes": [note("n", "a@all", text="text")]})
        m.assert_called()
        self.assertEqual(out[0]["refusals"], ["x"])

    def test_check_flags_long_text(self):
        out = ML.check({"notes": [note("n", "a@all", text="x" * 260)]}, card_check=lambda t: ([], 0))
        self.assertTrue(out and "long" in out[0]["refusals"][0])


class EffectTags(unittest.TestCase):
    SKILLS = {
        "Mind Drain": {
            "levels": {
                "2": "Whenever an enemy engaged with this unit activates, its owner discards the top "
                "two cards of their deck."
            }
        },
        "Frenzied": {"levels": {"1": "if this unit is not engaged, it must charge an enemy if able."}},
        "Spell Immunity": {"levels": {"1": "Whenever a spell would affect this unit, it may ignore that spell."}},
        "Protection": {"levels": {"1": "this unit may absorb damage that would be dealt to a nearby ally."}},
    }
    CARDS = {
        "Leech": {"card_type": "unit", "skills": [{"name": "Mind Drain", "level": 2}]},
        "Beast": {"card_type": "unit", "skills": [{"name": "Frenzied", "level": 1}]},
        "Zap": {"card_type": "channel", "ability_text": "Deal 4 damage to an enemy."},
        "Ward": {"card_type": "swift", "ability_text": "As a spell is played, cancel it before resolving its effects."},
        "Guard": {"card_type": "unit", "skills": [{"name": "Spell Immunity", "level": 1}, {"name": "Protection"}]},
        "Boom": {
            "card_type": "channel",
            "ability_text": "Choose an ally you own. Deal 3 damage. That ally is defeated.",
        },
    }

    def test_tags_from_card_and_skill_text(self):
        tags = ML.deck_effect_tags({"Leech": 2, "Zap": 1}, self.CARDS, self.SKILLS)
        self.assertEqual(tags, ["mill", "no_roll_damage_spell"])
        tags = ML.deck_effect_tags(["Beast", "Ward", "Guard", "Boom"], self.CARDS, self.SKILLS)
        self.assertEqual(
            tags,
            [
                "damage_absorb",
                "forced_charge",
                "no_roll_damage_spell",
                "own_unit_sacrifice",
                "spell_cancel",
                "spell_immunity",
            ],
        )

    def test_unknown_card_ignored_and_list_short(self):
        self.assertEqual(ML.deck_effect_tags(["Nope"], self.CARDS, self.SKILLS), [])
        self.assertLessEqual(len(ML.EFFECT_TAGS), 15)
        self.assertGreaterEqual(len(ML.EFFECT_TAGS), 10)

    def test_real_repo_decks(self):
        data = ML.load_card_data()
        if not data["cards"]:
            self.skipTest("no card data")
        jonru = ML.seeker_tags("jonru", data)
        self.assertIn("mill", jonru)
        self.assertIn("fast_draw", jonru)
        self.assertIn("spell_immunity", ML.seeker_tags("londriel", data))
        self.assertIn("forced_charge", ML.seeker_tags("liena", data))
        self.assertIn("spell_tax", ML.seeker_tags("nartak", data))


class Cli(unittest.TestCase):
    def test_end_to_end(self):
        with tempfile.TemporaryDirectory() as d:
            d = Path(d)
            (d / "mined.json").write_text(json.dumps({"games": carrier_pool()}), encoding="utf-8")
            (d / "run.json").write_text(json.dumps(manifest_for(carrier_pool())), encoding="utf-8")
            out = d / "cand.json"
            self.assertEqual(
                ML.main(["candidates", str(d / "mined.json"), "--manifest", str(d / "run.json"), "--out", str(out)]), 0
            )
            written = json.loads(out.read_text(encoding="utf-8"))
            self.assertEqual(written["candidates"], ML.compute_candidates(carrier_pool())["candidates"])
            notes = {"notes": [note("n1", "carriers_lost_0@all")]}
            (d / "notes.json").write_text(json.dumps(notes), encoding="utf-8")
            self.assertEqual(ML.main(["attach", str(d / "notes.json"), str(out)]), 0)
            stored = json.loads((d / "notes.json").read_text(encoding="utf-8"))
            self.assertEqual(stored["notes"][0]["evidence"]["n_with"], 10)
            buf = io.StringIO()
            with redirect_stdout(buf):
                ML.main(
                    ["select", str(d / "notes.json"), "--candidates", str(out), "--own", "auric", "--enemy", "vorendal"]
                )
            self.assertIn("note n1", buf.getvalue())


if __name__ == "__main__":
    unittest.main()
