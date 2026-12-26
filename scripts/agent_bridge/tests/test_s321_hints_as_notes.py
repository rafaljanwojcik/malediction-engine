"""S321 (step 8): the per-Seeker hints merged into the notes store; notes follow the board; the full-vs-bare and
full-vs-sheets arms.

1. Written notes (`source: "written"`, `origin`): matched without evidence, never weak, eligible, kept by `attach`,
   `check` wants them timed; a timed line says "a card or rule fact".
2. The condition vocabulary: the board conditions the hints fired on (any deck), the "<kind>:<arg>" ones, `check`'s
   KNOWN_COND, the words; the hints' prompts (Last Wail, a spell's amount) are decision kinds.
3. At a decision a note whose board condition holds comes before an unconditioned one.
4. eval_pairs: the arms full vs bare and full vs sheets: the command lines, briefs, the same seeds for both arms in one
   run folder, `analyze` by arm pairing with the behaviour measures.

    python -m unittest scripts.agent_bridge.tests.test_s321_hints_as_notes
"""

from __future__ import annotations

import contextlib
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import eval_pairs as E  # noqa: E402
import mine_lessons as ML  # noqa: E402
import notes_view as NV  # noqa: E402
from test_s298_notes_wiring import note, store  # noqa: E402

KW = {"token_dir": "T", "workdir_base": "W"}


def written(nid, text="A card fact.", decision=("activation",), cond=(), **kw):
    w = {"decision": list(decision)}
    if cond:
        w["cond"] = list(cond)
    n = {
        "id": nid,
        "text": text,
        "keys": {"own": "any", "enemy": "any", "effects": []},
        "kind": "play",
        "status": "live",
        "source": "written",
        "origin": "written",
        "when": w,
    }
    n.update(kw)
    return n


def run(argv) -> tuple[int, str, str]:
    out, err = io.TextIOWrapper(io.BytesIO(), encoding="utf-8"), io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        rc = E.main(argv)
    out.seek(0)
    return rc, out.read(), err.getvalue()


def view(**kw):
    v = {
        "round": 3,
        "phase": "action",
        "me": {"echo": 4, "hand": [], "legacy": {"card": "L", "skills": [{"name": "Last Wail"}]}},
        "opp": {"legacy": {"card": "O", "skills": [{"name": "Relentless Surge"}]}},
        "units": [],
        "race": {"me": {"carriers": []}, "opp": {"carriers": []}},
    }
    v.update(kw)
    return v


class TestWrittenNotes(unittest.TestCase):
    def test_matched_without_evidence_and_never_weak(self):
        n = written("w1", cond=["own_spirit_engaged"])
        st = store(n)
        r = ML.select(st, st, "griza", "thundersteps", (), {"own_spirit_engaged"}, decision="activation", rnd=2)
        self.assertEqual([x["id"] for x in r["picked"]], ["w1"])
        self.assertFalse(ML.is_weak(n))
        self.assertNotIn(ML.WEAK_MARK, ML.shown_text(n))
        r = ML.select(st, st, "griza", "thundersteps", (), set(), decision="activation", rnd=2)
        self.assertEqual(r["picked"], [], "its board condition does not hold")

    def test_never_in_the_plan_time_pick(self):
        st = store(written("w1"))
        self.assertEqual(ML.select(st, st, "griza", "thundersteps")["picked"], [])

    def test_attach_keeps_it(self):
        st = store(written("w1"))
        ML.attach(st, {"candidates": {}, "pairs": {}})
        self.assertEqual(st["notes"][0]["status"], "live")
        self.assertNotIn("evidence", st["notes"][0])

    def test_check_wants_it_timed_and_unmeasured(self):
        ok = written("w1", cond=["own_skill:Last Wail"])
        untimed = written("w2", decision=())
        untimed["when"] = {"cond": ["own_carrier"]}
        measured = written("w3", candidate="x@all")
        bad_origin = written("w4", origin="guessed")

        def card_ok(_t):
            return [], None

        out = {
            r["id"]: r["refusals"] for r in ML.check(store(ok, untimed, measured, bad_origin), card_ok, NV.KNOWN_COND)
        }
        self.assertNotIn("w1", out)
        self.assertTrue(any("needs `when.decision`" in x for x in out["w2"]))
        self.assertTrue(any("no candidate or games" in x for x in out["w3"]))
        self.assertTrue(any("origin" in x for x in out["w4"]))
        self.assertTrue(any("origin 'guessed'" in x for x in NV.validate_store(store(bad_origin))))

    def test_its_line_is_a_card_or_rule_fact(self):
        self.assertIn("a card or rule fact, not an order", NV.timed_line(written("w1"), "activation"))
        self.assertIn("a measured fact, not an order", NV.timed_line(note("m1", "A fact."), "activation"))

    def test_the_live_count_includes_it(self):
        self.assertEqual(NV._live_count(store(written("w1"), note("m1", "A fact."))), 2)


class TestConditions(unittest.TestCase):
    def test_known_and_words(self):
        for t in ("own_carrier", "proxy_attack_in_reach", "in_hand:Pact of Demise", "own_carrier_hp_le:5",
                  "enemy_left:no_roll_damage_spell", "own_skill:Spirit Master"):  # fmt: skip
            self.assertIn(t, NV.KNOWN_COND, t)
        for t in ("own_carrier_hp_le:x", "own_carrier_hp_le:99", "enemy_left:nonsense", "in_hand:", "bogus", "x:y"):
            self.assertNotIn(t, NV.KNOWN_COND, t)
        self.assertEqual(NV.cond_text("in_hand:Pact of Demise"), "you hold Pact of Demise in hand")
        self.assertEqual(
            ML.when_problems({"decision": "activation", "cond": ["bogus:1"]}, NV.KNOWN_COND)[0][:12], "unknown when"
        )

    def test_hand_heal_trade_cancel(self):
        v = view(
            me={
                "echo": 3,
                "hand": [
                    {"card": "Somber Surrender", "cost": 3, "type": "swift"},
                    {"card": "Pact of Demise", "cost": 2, "type": "channel"},
                    {"card": "Dilemma of Fate", "cost": 9, "type": "channel"},
                ],
            }
        )
        t = NV.live_tags(v)
        for x in ("in_hand:Somber Surrender", "payable:Somber Surrender", "heal_payable", "trade_payable",
                  "spell_payable", "in_hand:Dilemma of Fate"):  # fmt: skip
            self.assertIn(x, t, x)
        self.assertNotIn("payable:Dilemma of Fate", t, "not payable at 3 echo")
        v["me"]["echo"] = 1
        t = NV.live_tags(v)
        self.assertNotIn("heal_payable", t)
        self.assertNotIn("trade_payable", t)

    def test_units_skills_carriers(self):
        units = [
            {
                "id": "M1",
                "mine": True,
                "card": "Tragedy of the Wronged",
                "hp": 3,
                "max_hp": 7,
                "engaged": True,
                "engaged_with": ["E1"],
                "traits": ["elite", "Spirit"],
                "skills": "Draining Presence 1, Phasing",
                "exposure": {"text": "EXPOSURE M1: ... together kill 85% (kill %: ...)"},
            },  # fmt: skip
            {
                "id": "M2",
                "mine": True,
                "card": "Griza, Lingering Wound",
                "hp": 14,
                "max_hp": 14,
                "seeker": True,
                "carrier": True,
                "active": True,
                "skills": "Spirit Master, Soul Sacrifice",
            },  # fmt: skip
            {
                "id": "E1",
                "mine": False,
                "card": "Boneclaw Raider",
                "hp": 4,
                "max_hp": 12,
                "carrier": True,
                "engaged": True,
                "att": ["Winged Sandals"],
                "skills": "Knockback",
            },  # fmt: skip
        ]
        race = {"me": {"carriers": [{"target": "E1", "by": []}]}, "opp": {"carriers": [{"target": "M2", "by": ["E1"]}]}}
        t = NV.live_tags(view(units=units, race=race))
        for x in ("own_unit:Tragedy of the Wronged", "own_skill:Draining Presence", "own_skill:Spirit Master",
                  "enemy_skill:Knockback", "enemy_att:Winged Sandals", "enemy_carrier_hp_le:4",
                  "enemy_carrier_hp_le:30", "own_wounded_engaged", "own_spirit_engaged", "enemy_carrier_engaged",
                  "active_carrier_threatened", "own_seeker_carrier", "own_unit_half_hp", "own_unit_kill_risk_80",
                  "own_skill:Last Wail", "enemy_skill:Relentless Surge"):  # fmt: skip
            self.assertIn(x, t, x)
        self.assertNotIn("enemy_carrier_hp_le:3", t)
        self.assertNotIn("own_carrier_wailing", t)
        units[0]["carrier"], units[0]["wail"] = True, True
        self.assertIn("own_carrier_wailing", NV.live_tags(view(units=units, race=race)))
        # another unit acting while the carrier is attackable: not this decision's carrier
        units[1]["active"], units[0]["active"] = False, True
        self.assertNotIn("active_carrier_threatened", NV.live_tags(view(units=units, race=race)))
        units[1]["active"], units[0]["active"] = True, False
        # a kill risk under 80%: no risk tag
        units[0]["exposure"] = {"text": "EXPOSURE M1: ... together kill 55% (kill %: ...)"}
        self.assertNotIn("own_unit_kill_risk_80", NV.live_tags(view(units=units, race=race)))
        # the active carrier no enemy can attack: not threatened
        race["opp"]["carriers"][0]["by"] = []
        self.assertNotIn("active_carrier_threatened", NV.live_tags(view(units=units, race=race)))

    def test_proxy_attack(self):
        shot = {"unit": "M2", "target": "E1", "skill": "Spirit Master", "through": "M1"}
        self.assertIn("proxy_attack_in_reach", NV.live_tags(view(me={"best_shots": {"shots": [shot]}})))
        self.assertNotIn(
            "proxy_attack_in_reach", NV.live_tags(view(me={"best_shots": {"shots": [dict(shot, doomed=True)]}}))
        )
        one = {"master": "M2", "spirit": "M1", "within": False, "one_move": True}
        self.assertIn("proxy_attack_in_reach", NV.live_tags(view(me={"spirit_master": [one]})))
        self.assertNotIn("proxy_attack_in_reach", NV.live_tags(view(me={"spirit_master": [dict(one, one_move=False)]})))

    def test_husks_reuse_prompt_piles(self):
        v = view(husks=[{"id": "h1", "could_mine": ["M1"]}], opp={"discard_reuse": "ENEMY DISCARD: ..."})
        t = NV.live_tags(v)
        self.assertIn("husk_claimable", t)
        self.assertIn("enemy_discard_reuse", t)
        d = {"type": "action_select_spell_target", "prompt": "Pact of Demise: choose a target"}
        self.assertIn("prompt_card:Pact of Demise", NV.live_tags(v, d))
        self.assertNotIn("prompt_card:Pact of Demise", NV.live_tags(v))
        p = {"enemy_left": {"Death's Call": 1}, "enemy_discard": ["Unmake"]}
        t = NV.live_tags(v, None, p)
        self.assertIn("enemy_left:no_roll_damage_spell", t)
        self.assertIn("enemy_discard:Unmake", t)

    def test_a_bad_row_never_raises(self):
        self.assertIsInstance(NV.live_tags(view(units=[{"id": "M1", "hp": "x", "max_hp": None, "exposure": 5}])), set)

    def test_the_hints_prompts_are_decision_kinds(self):
        self.assertEqual(NV.decision_kind("last_wail"), "last_wail")
        self.assertEqual(NV.decision_kind("action_select_spell_slot_number"), "spell_amount")
        for k in ("last_wail", "spell_amount"):
            self.assertIn(k, ML.DECISION_KINDS)
            self.assertIn(k, NV.KIND_LABEL)


class TestBoardFirst(unittest.TestCase):
    def test_a_note_whose_condition_holds_comes_first(self):
        plain = note("a_plain", "A plain fact.", own="griza", when={"decision": ["activation"]}, strength="strong")
        held = note(
            "b_cond", "A board fact.", when={"decision": ["activation"], "cond": ["own_carrier"]}, strength="strong"
        )
        st = store(plain, held)
        r = ML.select(st, st, "griza", "thundersteps", (), {"own_carrier"}, limit=1, decision="activation", rnd=2)
        self.assertEqual([n["id"] for n in r["picked"]], ["b_cond"])
        # the plan-time order is untouched (no decision): the rank alone
        self.assertEqual(ML._rank_key(plain) < ML._rank_key(held), True)


class TestArms(unittest.TestCase):
    ROW = {"index": 0, "p1": "griza", "p2": "thundersteps", "seed": 9001, "plan_seat": "p1"}

    def test_serve_args(self):
        a = E.serve_args(dict(self.ROW, arm="full", against="bare"), notes_file="N", **KW)
        self.assertEqual(a[a.index("--game-plan-seat") + 1], "none")
        self.assertEqual(a[a.index("--lessons-seat") + 1], "p1")
        self.assertEqual(a[a.index("--lookups-seat") + 1], "p1")
        self.assertIn("_fvbp1", a[a.index("--workdir") + 1])
        s = E.serve_args(dict(self.ROW, arm="full", against="sheets"), notes_file="N", **KW)
        self.assertEqual(s[s.index("--lookups-seat") + 1], "both")
        self.assertEqual(s[s.index("--lessons-seat") + 1], "p1")
        self.assertIn("_fvsp1", s[s.index("--workdir") + 1])
        self.assertNotIn("--lookups", s)
        with self.assertRaises(ValueError):
            E.serve_args(dict(self.ROW, arm="full", against="bare"), **KW)  # no notes file
        with self.assertRaises(ValueError):
            E.arm_pairing("plan", "bare")

    def test_briefs(self):
        man = E.manifest(E.design([("griza", "thundersteps")], 1, seed=9001), None, arm="full", against="bare",
                         notes_file="N", **KW)  # fmt: skip
        g = man["games"][0]
        self.assertEqual(g["arm_pairing"], "full_vs_bare")
        self.assertEqual(g["seat_arms"], {"player1": "full", "player2": "bare"})
        full, bare = E.brief_text(g, "player1"), E.brief_text(g, "player2")
        self.assertIn("`threats`", full)
        self.assertIn("`combos`", full)
        self.assertIn("`lessons`", full)
        self.assertNotIn("`plan`", full)
        self.assertNotIn("`threats`", bare)
        self.assertNotIn("`combos`", bare)
        self.assertNotIn("`lessons`", bare)
        man = E.manifest(E.design([("griza", "thundersteps")], 1, seed=9001), None, arm="full", against="sheets",
                         notes_file="N", **KW)  # fmt: skip
        sh = E.brief_text(man["games"][0], "player2")
        self.assertIn("`threats`", sh)
        self.assertNotIn("`lessons`", sh)

    def test_both_arms_on_the_same_seeds_in_one_run(self):
        with tempfile.TemporaryDirectory() as td:
            nf = Path(td) / "notes.json"
            nf.write_text(json.dumps(store(note("m1", "A fact."))), encoding="utf-8")
            base = ["design", "griza:thundersteps=2", "--seed", "9001", "--notes-file", str(nf), "--arm", "full"]
            dirs = ["--token-dir", str(Path(td) / "T"), "--workdir-base", str(Path(td) / "W")]
            rc, _o, err = run([*base, "--against", "bare", *dirs, "--manifest", str(Path(td) / "m1.json")])
            self.assertEqual(rc, 0, err)
            # without --replay-seeds a second arm pairing gets new seeds (S302); with it, the first arm's seeds
            rc, _o, err = run([*base, "--against", "sheets", *dirs, "--manifest", str(Path(td) / "m0.json")])
            self.assertEqual(rc, 0, err)
            m0 = json.loads((Path(td) / "m0.json").read_text(encoding="utf-8"))
            self.assertEqual(sorted({g["seed"] for g in m0["games"]}), [9101, 9102])
            dirs[-1] = str(Path(td) / "W2")
            rc, _o, err = run([*base, "--against", "bare", *dirs, "--manifest", str(Path(td) / "m1.json")])
            self.assertEqual(rc, 0, err)
            rc, _o, err = run(
                [*base, "--against", "sheets", "--replay-seeds", *dirs, "--manifest", str(Path(td) / "m2.json")]
            )
            self.assertEqual(rc, 0, err)
            m1 = json.loads((Path(td) / "m1.json").read_text(encoding="utf-8"))
            m2 = json.loads((Path(td) / "m2.json").read_text(encoding="utf-8"))
            self.assertEqual([g["seed"] for g in m1["games"]], [g["seed"] for g in m2["games"]])
            self.assertFalse({g["port"] for g in m1["games"]} & {g["port"] for g in m2["games"]})
            # the same arm pairing again: its next pairings (new seeds), never its own seeds twice
            rc, out, err = run(
                [*base, "--against", "bare", "--replay-seeds", *dirs, "--manifest", str(Path(td) / "m3.json")]
            )
            self.assertEqual(rc, 0, err)
            m3 = json.loads((Path(td) / "m3.json").read_text(encoding="utf-8"))
            self.assertFalse({g["seed"] for g in m3["games"]} & {g["seed"] for g in m1["games"]})
            rc, _o, err = run([*base, "--against", "bare", "--replay-seeds", *dirs, "--pairing-base", "0"])
            self.assertEqual(rc, 2)
            self.assertIn("seeds used before: 9001, 9002", err)

    def test_analyze_both_arms(self):
        rows = E.design([("griza", "thundersteps")], 1, seed=9001)
        m1 = E.manifest(rows, None, arm="full", against="bare", notes_file="N", **KW)
        m2 = E.manifest(rows, None, arm="full", against="sheets", notes_file="N", **KW)
        mined = []
        for man, lead in ((m1, 4), (m2, 2)):
            a, b = man["games"]
            for lab, s1 in ((a["label"], lead), (b["label"], -lead)):
                conn = {
                    "notes_timed": [{"id": "w_proxy_attack", "took": True, "round": 2}],
                    "notes_per_round": {"2": 1},
                }
                mined.append({"game": f"{lab}/player1", "seat": "player1", "scalars": {"mean_lead_r2_on": s1},
                              "through": {"result": "win"}, "connector": conn if lab == a["label"] else {}})  # fmt: skip
                mined.append({"game": f"{lab}/player2", "seat": "player2", "scalars": {"mean_lead_r2_on": -s1},
                              "through": {"result": "win"}, "connector": conn if lab == b["label"] else {}})  # fmt: skip
        with tempfile.TemporaryDirectory() as td:
            mp, f1, f2 = Path(td) / "mined.json", Path(td) / "m1.json", Path(td) / "m2.json"
            mp.write_text(json.dumps({"games": mined}), encoding="utf-8")
            f1.write_text(json.dumps(m1), encoding="utf-8")
            f2.write_text(json.dumps(m2), encoding="utf-8")
            rc, out, err = run(["analyze", str(mp), "--manifest", str(f1), str(f2)])
            self.assertEqual(rc, 0, err)
            self.assertIn("=== full_vs_bare: full (notes, sheets, lookups) against bare", out)
            self.assertIn("=== full_vs_sheets: full (notes, sheets, lookups) against sheets", out)
            self.assertIn("full seat minus bare seat", out)
            self.assertIn("mean_lead_r2_on: +4.00 (1 pair)", out)
            self.assertIn("mean_lead_r2_on: +2.00 (1 pair)", out)
            self.assertIn("w_proxy_attack: shown 2, took 2 of 2", out)
            rc, out, _ = run(["stop", str(mp), "--manifest", str(f1), str(f2)])
            self.assertEqual(rc, 0)
            self.assertIn("full_vs_bare (", out)
            self.assertIn("full_vs_sheets (", out)

    def test_treated_by_recorded_arm(self):
        self.assertIs(E._treated({"arm": "full"}), True)
        for arm in ("bare", "sheets", "control"):
            self.assertIs(E._treated({"arm": arm}), False, arm)

    def test_pair_and_word(self):
        self.assertEqual(E.pair_of("griza_thundersteps_s9001_fvbp1"), "griza_thundersteps_s9001")
        self.assertEqual(E.word_of("000_griza_thundersteps_s9001_fvsp2"), "fvs")


if __name__ == "__main__":
    unittest.main()
