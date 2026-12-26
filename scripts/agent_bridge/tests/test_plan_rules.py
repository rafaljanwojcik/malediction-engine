"""Plan rules (plan_rules.py, spec 2.4): the nine rule forms, the check of a step's facts against a rule, the once a
round nudge, and the six recorded losses each rule would have stopped.

The losses are fed the recorded shapes of the planeval games (tests/fixtures/plan_rules_losses.json.xz, packed from
planeval/games/<g>/out/<n>.txt and the trail lines named in each test).

python -m unittest scripts.agent_bridge.tests.test_plan_rules
"""

from __future__ import annotations

import json
import lzma
import re
import sys
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
import plan_rules as pr  # noqa: E402

FX = json.loads(lzma.decompress((HERE / "tests" / "fixtures" / "plan_rules_losses.json.xz").read_bytes()).decode())


def view_of(units: list) -> dict:
    return {"units": units}


def ok_rule(text: str) -> pr.Rule:
    r = pr.parse(text)
    assert isinstance(r, pr.Rule), r
    return r


class TestParse(unittest.TestCase):
    def test_every_form(self):
        cases = [
            ("keep 3 echo", 1, {"n": 3}),
            ("Keep 2 echo until R4 while Alekia stands", 1, {"n": 2, "until": 4, "target": "Alekia"}),
            ("Seeker hp >= 6", 2, {"subject": "Seeker", "n": 6}),
            ("M2 hp >= 4", 2, {"subject": "M2", "n": 4}),
            ("carriers no lone charge", 3, {"subject": "carriers", "n": 3}),
            ('M2 no lone charge 4"', 3, {"subject": "M2", "n": 4}),
            ("carriers out of reach of Alekia", 4, {"subject": "carriers", "target": "Alekia"}),
            ("Seeker out of reach of any", 4, {"subject": "Seeker", "target": "any"}),
            ("M3 risk below 30%", 5, {"subject": "M3", "n": 30}),
            ('Seeker within 6" of Tragedy of Greed', 6, {"subject": "Seeker", "n": 6, "target": "Tragedy of Greed"}),
            ("Griza within 6in of ally", 6, {"subject": "Griza", "n": 6, "target": "ally"}),
            ("Seeker within 6” of Tragedy of Greed", 6, {"n": 6, "target": "Tragedy of Greed"}),
            ("focus Polinore", 7, {"target": "Polinore", "subject": None}),
            ("focus E2 with Warden's Lancer", 7, {"target": "E2", "subject": "Warden's Lancer"}),
            ("bid at most 2", 8, {"n": 2}),
            ("claim with Cabra Mauler", 9, {"subject": "Cabra Mauler"}),
        ]
        for text, form, fields in cases:
            with self.subTest(text=text):
                r = pr.parse(text)
                self.assertIsInstance(r, pr.Rule, r)
                self.assertEqual(r.form, form)
                for k, v in fields.items():
                    self.assertEqual(getattr(r, k), v, k)

    def test_ten_non_rules_refused(self):
        bad = [
            "never feed the blob",
            "be aggressive",
            "keep echo",
            "protect Griza",
            "Seeker hp above six",
            "focus",
            "bid",
            "claim relics early",
            "stay together",
            "M2 within of M1",
        ]
        for text in bad:
            with self.subTest(text=text):
                r = pr.parse(text)
                self.assertIsInstance(r, str)
                self.assertIn("forms: keep <N> echo", r)
        self.assertEqual(
            pr.parse("never feed the blob"),
            '"never feed the blob" is no rule form; forms: keep <N> echo | <who> hp >= <N> | <who> no lone charge | '
            '<who> out of reach of <enemy> | <who> risk below <N>% | <who> within <N>" of <ally> | '
            "bid at most <N> | claim with <who>",  # S318: focus <enemy> retired, no longer listed
        )

    def test_nearest_form_is_named(self):
        self.assertIn("nearest: keep <N> echo [until R<n>] [while <enemy> stands]", pr.parse("keep echo"))
        self.assertIn('nearest: <who> within <N>" of <ally>', pr.parse("M2 within of M1"))
        self.assertIn("nearest: <who> hp >= <N>", pr.parse("Seeker hp above six"))

    def test_bad_numbers_and_targets(self):
        self.assertIsInstance(pr.parse("M3 risk below 0%"), str)
        self.assertIsInstance(pr.parse("M3 risk below 150%"), str)
        self.assertIsInstance(pr.parse("carriers out of reach of M2"), str)  # an own unit is no enemy

    def test_card_lists_check_names_when_given(self):
        enemy = ["Experiment 2, Alekia", "Chimer Fleshgrafter"]
        own = ["Woe-Caster Shaman", "Arcane Sentinel"]
        self.assertIsInstance(pr.parse("carriers out of reach of Alekia", own_cards=own, enemy_cards=enemy), pr.Rule)
        r = pr.parse("carriers out of reach of Alkia", own_cards=own, enemy_cards=enemy)
        self.assertIsInstance(r, str)
        self.assertIn("Alkia", r)
        self.assertIsInstance(pr.parse("Arcane Sentinels no lone charge", own_cards=own, enemy_cards=enemy), pr.Rule)
        self.assertIsInstance(pr.parse("Cabra Mauler no lone charge", own_cards=own, enemy_cards=enemy), str)

    def test_form_names(self):
        self.assertEqual(ok_rule("keep 3 echo").form_name, "keep_echo")
        self.assertEqual(ok_rule("claim with M3").form_name, "claim_with")


class TestKillParser(unittest.TestCase):
    def test_five_recorded_exposure_texts(self):
        want = [(92, 92), (27, 99), (2, 2), (None, 0), (0, 99)]
        for text, w in zip(FX["exposure_texts"], want, strict=True):
            with self.subTest(text=text[:60]):
                self.assertEqual(pr.kill_figures(text), w)

    def test_reply_form_next_round(self):
        # 002 trail line 48, the reply's EXPOSURE line for M2 after its charge
        t = (
            "M2: rest of this round: E5 melee x1 (charge) = 1 attack, mean 2.2 dmg on hp 9, together kill 0%; next "
            "round (their next activations) there: E1 melee x2, E5 melee x1 (charge) = 3 attacks, mean 6.5 dmg on hp 9,"
            " together kill 23% (kill %: if every listed enemy spends these attacks on it)"
        )
        self.assertEqual(pr.kill_figures(t), (0, 23))
        self.assertEqual(pr.kill_figures("no figures here"), (None, None))


class TestLosses(unittest.TestCase):
    """The six losses of spec 2.4, each at the step the rule would have stopped."""

    def test_002_carrier_lone_charge(self):
        g = FX["002"]
        self.assertEqual(g["plan"], ["activate M2", "charge E1", "end"])
        row = next(o for o in g["decision"]["options"] if o["label"].startswith("charge E1"))
        m = re.search(r'nearest yours (M\d+) \(([\d.]+)" from the husk\)', g["nearest_after"])
        facts = pr.charge_facts(row, unit="M2", step="charge E1", step_no=2, round_no=2)
        facts["allies"] = {m.group(1): float(m.group(2))}  # the rule_facts shape: rim to rim from the landing
        rule = ok_rule("carriers no lone charge")
        v = pr.check(rule, facts, view_of(g["units"]))
        self.assertIsNotNone(v)
        self.assertEqual(
            v.text,
            'M2 (Twinblades Skirmisher, carrier) would land at (6.7,-8.8) with no unit of yours within 3" '
            '(nearest: M1, 10.3")',
        )
        self.assertEqual(v.unit, "M2")
        # an ally within 3" passes; a unit that carries nothing is no subject
        self.assertIsNone(pr.check(rule, dict(facts, allies={"M1": 2.5}), view_of(g["units"])))
        self.assertIsNone(pr.check(rule, dict(facts, unit="M1"), view_of(g["units"])))
        # without the Lua distances, the view's positions (centre to centre) are used
        nofacts = dict(facts)
        nofacts.pop("allies")
        v2 = pr.check(rule, nofacts, view_of(g["units"]))
        self.assertIsNotNone(v2)
        self.assertIn("centre to centre", v2.text)

    def test_048_seeker_hp_payment(self):
        g = FX["048"]
        rule = ok_rule("Seeker hp >= 6")
        out = []
        for d in g["decisions"]:
            label = d["options"][0]["label"]
            facts = pr.sacrifice_facts(label, step=label, step_no=3, round_no=d["round"])
            out.append(pr.check(rule, facts, view_of(g["units"])))
        self.assertIsNone(out[0])  # R2 14 -> 11
        self.assertIsNone(out[1])  # R2 11 -> 8
        self.assertIsNotNone(out[2])  # R3 5 -> 2
        self.assertEqual(out[2].text, "this step takes M2 (Griza, Lingering Wound) to 2 hp (5 -> 2)")

    def test_075_keep_echo_at_stage(self):
        g = FX["075"]
        self.assertEqual(g["plan"][2], "stage Warden's Lancer")
        rule = ok_rule("keep 3 echo")
        d110, d111 = g["decisions"]
        # the echo before each stage: 20 at the R1 deploy, Londriel (10) staged first; at 111 the INFO says it
        echo111 = int(re.search(r"your echo (\d+)", d111["info"]).group(1))
        o110 = next(o for o in d110["options"] if o.get("card") == "Warden's Lancer")
        o111 = next(o for o in d111["options"] if o.get("card") == "Warden's Lancer")
        f110 = pr.stage_facts(o110, echo=10, step="stage Warden's Lancer", step_no=2, round_no=1)
        f111 = pr.stage_facts(o111, echo=echo111, step="stage Warden's Lancer", step_no=3, round_no=1)
        self.assertEqual(f111["cost"], 5)
        self.assertIsNone(pr.check(rule, f110, view_of([])))
        # S303: a stage before R3 is not reminded of by a rule that names no round (staging is where echo goes then)
        self.assertIsNone(pr.check(rule, f111, view_of([])))
        f111 = pr.stage_facts(o111, echo=echo111, step="stage Warden's Lancer", step_no=3, round_no=3)
        v = pr.check(rule, f111, view_of([]))
        self.assertIsNotNone(v)
        self.assertEqual(v.text, "this step leaves you 0 echo (stage Warden's Lancer, 5; echo 5 now)")

    def test_038_seeker_near_spirit_and_out_of_reach(self):
        g = FX["038"]
        near = ok_rule('Seeker within 6" of Tragedy of Greed')
        reach = ok_rule("Seeker out of reach of any")
        r1, r2 = g["r1"], g["r2"]
        self.assertEqual(r1["plan"][0], "move toward husk_1!")
        f1 = pr.move_facts(r1["toward"], unit="M3", step=r1["plan"][0], step_no=1, round_no=1)
        # the view's positions (no Lua distances in the record): centre to centre
        v = pr.check(near, f1, view_of(r1["units"]))
        self.assertIsNotNone(v)
        self.assertEqual(
            v.text,
            'M3 (Griza, Lingering Wound) would land 12.9" from the nearest Tragedy of Greed (M2) '
            '(centre to centre; rule: 6")',
        )
        # with the rule_facts distances (rim to rim)
        v = pr.check(near, dict(f1, allies={"M1": 7.5, "M2": 11.8}), view_of(r1["units"]))
        self.assertEqual(
            v.text, 'M3 (Griza, Lingering Wound) would land 11.8" from the nearest Tragedy of Greed (M2) (rule: 6")'
        )
        self.assertIsNone(pr.check(near, dict(f1, allies={"M2": 5.0}), view_of(r1["units"])))
        # R1's landing: nothing can attack it; R2's: E1 and E4 can charge her there
        self.assertIsNone(pr.check(reach, f1, view_of(r1["units"])))
        f2 = pr.move_facts(r2["toward"], unit="M3", step=r2["plan"][2], step_no=3, round_no=2)
        # S296: the landing's kill figure was 2%: a trivial threat, no reminder; with a real figure it is said
        self.assertIsNone(pr.check(reach, f2, view_of(r2["units"])))
        v = pr.check(reach, dict(f2, kill_now=45), view_of(r2["units"]))
        self.assertIsNotNone(v)
        self.assertEqual(
            v.text,
            "M3 (Griza, Lingering Wound) would land at (-2,13.5) where E1 (Bloodfrenzy Berserker), E4 (Tarok Beast) "
            "can attack it: kill 45% this round (exposed: E1, E4; only with a card: E2)",
        )
        # form 5 on the same landing: 2% this round and next (the 'each of' form)
        self.assertIsNone(pr.check(ok_rule("Seeker risk below 3%"), f2, view_of(r2["units"])))
        v = pr.check(ok_rule("Seeker risk below 2%"), f2, view_of(r2["units"]))
        self.assertEqual(v.text, "M3 (Griza, Lingering Wound) at (-2,13.5): kill 2% this round (rule: below 2%)")
        # the next round's figure alone, and none when no next round is played
        nx = dict(f2, kill_now=0, kill_next=43)
        v = pr.check(ok_rule("Seeker risk below 30%"), nx, view_of(r2["units"]))
        self.assertEqual(v.text, "M3 (Griza, Lingering Wound) at (-2,13.5): kill 43% next round (rule: below 30%)")
        self.assertIsNone(
            pr.check(ok_rule("Seeker risk below 30%"), dict(nx, no_next_round=True), view_of(r2["units"]))
        )

    def test_062_focus_polinore(self):
        g = FX["062"]
        rule = ok_rule("focus Polinore")
        m5 = g["m5"]
        self.assertEqual(m5["plan"], ["activate M5", "move toward M6", "move toward M6"])
        facts = pr.activation_facts(
            m5["plan"], unit="M5", offers=pr.offers_from(shots=m5["best_shots"]), step_no=1, round_no=5
        )
        # S318: the form is retired: a stored rule of it reminds of nothing; its check is kept and read below with
        # the form turned back on
        self.assertIsNone(pr.check(rule, facts, view_of(m5["units"])))
        with mock.patch.object(pr, "RETIRED_FORMS", frozenset()):
            self._focus_062(g, rule, m5, facts)

    def _focus_062(self, g, rule, m5, facts):
        v = pr.check(rule, facts, view_of(m5["units"]))
        self.assertIsNotNone(v)
        self.assertEqual(
            v.text,
            "M5 can attack E2 (Polinore, Prime Archivist) this round (ranged after a move: hit 50%, mean 2.6, "
            "kill 0%) and this activation does not",
        )
        # a plan that attacks the focus passes; another unit than the rule's 'with' passes
        good = ["activate M5", "move to reach E2 ranged", "attack E2"]
        self.assertIsNone(pr.check(rule, dict(facts, plan=good), view_of(m5["units"])))
        withl = ok_rule("focus Polinore with Warden's Lancer")
        self.assertIsNone(pr.check(withl, facts, view_of(m5["units"])))
        # M1's 'end!' while its menu offers 'charge E2'
        m1 = g["m1_end"]
        self.assertEqual(m1["plan"], ["end!"])
        offers = pr.offers_from(options=m1["decision"]["options"], unit="M1")
        fe = pr.end_facts(["M1"], offers=offers, step="end!", step_no=1, round_no=5)
        v = pr.check(rule, fe, view_of(m1["units"]))
        self.assertIsNotNone(v)
        self.assertEqual(
            v.text,
            "M1 can charge E2 (Polinore, Prime Archivist) this round (option 1: charge E2 (Polinore, Prime Archivist) "
            "(flank landing)) and 'end!' ends it without that",
        )
        # M1 is a Warden's Lancer: with the Lancer named it is the subject, so it still stops
        self.assertIsNotNone(pr.check(withl, fe, view_of(m1["units"])))
        self.assertIsNotNone(pr.check(ok_rule("focus E2 with M1"), fe, view_of(m1["units"])))

    def test_111_carrier_out_of_alekia_reach(self):
        g = FX["111"]
        self.assertEqual(g["plan"][1], "move toward -12.5,7")
        facts = pr.move_facts(g["toward"], unit="M2", step=g["plan"][1], step_no=2, round_no=3)
        rule = ok_rule("carriers out of reach of Alekia")
        # S296: the kill figure there was 0%: no reminder; a real figure is said
        self.assertIsNone(pr.check(rule, facts, view_of(g["units"])))
        v = pr.check(rule, dict(facts, kill_now=40, kill_next=40), view_of(g["units"]))
        self.assertIsNotNone(v)
        self.assertRegex(
            v.text,
            r"^M2 \(Woe-Caster Shaman, carrier\) would land at \(\S+\) where E2 \(Experiment 2, Alekia\) can attack "
            r"it: kill 40% this round \(exposed: E2; only with a card: E4, E6, E3\)$",
        )
        # form 5 would not have fired: the kill figure there was 0%
        self.assertIsNone(pr.check(ok_rule("carriers risk below 30%"), facts, view_of(g["units"])))
        self.assertIsNone(pr.check(ok_rule("carriers risk below 1%"), facts, view_of(g["units"])))


class TestOtherForms(unittest.TestCase):
    def test_bid_at_most(self):
        d = FX["bid"]["decision"]
        rule = ok_rule("bid at most 3")
        by = {o["label"]: o for o in d["options"]}
        f5 = pr.bid_facts(by["bid Brighthold Custodian (5)"], step="bid Brighthold Custodian", round_no=2)
        v = pr.check(rule, f5, view_of([]))
        self.assertEqual(v.text, "this bid is Brighthold Custodian (5); your plan: at most 3")
        f3 = pr.bid_facts(by["bid Dilemma of Fate (3)"], step="bid Dilemma of Fate", round_no=2)
        self.assertIsNone(pr.check(rule, f3, view_of([])))
        self.assertIsNone(pr.check(rule, pr.bid_facts(by["pass"], step="pass", round_no=2), view_of([])))

    def test_claim_with(self):
        d = FX["claim"]["decision"]
        units = [
            {"id": "M2", "card": "Twinblades Skirmisher", "mine": True},
            {"id": "M3", "card": "Cabra Mauler", "mine": True},
        ]
        rule = ok_rule("claim with Cabra Mauler")
        o_m2 = next(o for o in d["options"] if o["label"].startswith("claim Guardian's Aegis for M2"))
        o_m3 = next(o for o in d["options"] if o["label"].startswith("claim Guardian's Aegis for M3"))
        f = pr.claim_facts(o_m2, d["options"], step="3", round_no=1)
        # S296: M2 claims at husk_1, M3 keeps its own claim at husk_2: nothing taken from the named unit
        self.assertIsNone(pr.check(rule, f, view_of(units)))
        same = [dict(o, husk="husk_1") for o in d["options"]]
        v = pr.check(rule, pr.claim_facts(dict(o_m2, husk="husk_1"), same, step="3", round_no=1), view_of(units))
        self.assertEqual(v.text, "M2 claims; your plan: Cabra Mauler carries (M2 is not it; option 4 claims with M3)")
        self.assertIsNone(pr.check(rule, pr.claim_facts(o_m3, d["options"], step="4", round_no=1), view_of(units)))

    def test_keep_echo_until_and_while(self):
        units = [{"id": "E2", "card": "Experiment 2, Alekia", "mine": False}]
        f = {"kind": "cast", "echo": 4, "cost": 3, "what": "cast Twin Flames", "round": 3}
        self.assertIsNotNone(pr.check(ok_rule("keep 2 echo"), f, view_of(units)))
        self.assertIsNone(pr.check(ok_rule("keep 2 echo until R3"), f, view_of(units)))
        self.assertIsNotNone(pr.check(ok_rule("keep 2 echo until R4"), f, view_of(units)))
        self.assertIsNotNone(pr.check(ok_rule("keep 2 echo while Alekia stands"), f, view_of(units)))
        self.assertIsNone(pr.check(ok_rule("keep 2 echo while Alekia stands"), f, view_of([])))
        # S296: a cast out of turn spends the reserve it was kept for: no reminder (a stage still has one)
        sw = dict(f, out_of_turn=True)
        self.assertIsNone(pr.check(ok_rule("keep 2 echo"), sw, view_of(units)))
        self.assertIsNotNone(pr.check(ok_rule("keep 2 echo"), dict(sw, kind="stage"), view_of(units)))

    def test_boundaries_pass(self):
        # exactly N left, exactly N hp, an ally exactly N" away, a kill exactly below N: no breach
        self.assertIsNone(pr.check(ok_rule("keep 3 echo"), {"kind": "stage", "echo": 8, "cost": 5}, view_of([])))
        units = [
            {"id": "M1", "card": "Griza, Lingering Wound", "mine": True, "seeker": True, "x": 0, "z": 0},
            {"id": "M2", "card": "Tragedy of Greed", "mine": True, "x": 0, "z": 6},
        ]
        f = {"kind": "sacrifice", "hp_change": {"M1": [9, 6]}}
        self.assertIsNone(pr.check(ok_rule("Seeker hp >= 6"), f, view_of(units)))
        ch = {"kind": "charge", "unit": "M1", "x": 0, "z": 0, "allies": {"M2": 3.0}}
        self.assertIsNone(pr.check(ok_rule("Seeker no lone charge"), ch, view_of(units)))
        self.assertIsNotNone(pr.check(ok_rule("Seeker no lone charge"), dict(ch, allies={"M2": 3.1}), view_of(units)))
        mv = {"kind": "move", "unit": "M1", "x": 0, "z": 0}
        self.assertIsNone(pr.check(ok_rule('Seeker within 6" of Tragedy of Greed'), mv, view_of(units)))
        self.assertIsNotNone(pr.check(ok_rule('Seeker within 5.9" of ally'), mv, view_of(units)))
        self.assertIsNone(
            pr.check(ok_rule("Seeker risk below 30%"), dict(mv, kill_now=29, kill_next=29), view_of(units))
        )
        # the engine's own is_within list, asked for the rule's inches, decides form 3
        aw = dict(ch, allies={"M2": 3.4}, allies_within={"M2": 3.4}, within=3)
        self.assertIsNone(pr.check(ok_rule("Seeker no lone charge"), aw, view_of(units)))
        # a 'move' is form 3's only when its landing is for a melee attack
        self.assertIsNone(pr.check(ok_rule("Seeker no lone charge"), dict(ch, kind="move", allies={}), view_of(units)))
        self.assertIsNotNone(
            pr.check(
                ok_rule("Seeker no lone charge"), dict(ch, kind="move", allies={}, melee_landing=True), view_of(units)
            )
        )

    def test_out_of_turn_checks_form_1_only(self):
        units = [{"id": "M1", "card": "Griza, Lingering Wound", "mine": True, "seeker": True}]
        f = {"kind": "sacrifice", "hp_change": {"M1": [5, 2]}, "out_of_turn": True}
        self.assertIsNone(pr.check(ok_rule("Seeker hp >= 6"), f, view_of(units)))
        self.assertIsNotNone(pr.check(ok_rule("Seeker hp >= 6"), dict(f, out_of_turn=False), view_of(units)))

    def test_gone_subject_is_inert_and_described(self):
        units = [{"id": "M1", "card": "Cabra Mauler", "mine": True}]
        rule = ok_rule("M4 hp >= 3")
        f = {"kind": "self_damage", "hp_change": {"M4": [5, 1]}}
        self.assertIsNone(pr.check(rule, f, view_of(units)))
        self.assertEqual(pr.describe(rule, view_of(units)), "M4 hp >= 3 (M4 gone)")
        r2 = ok_rule("Seeker out of reach of Armored Revenant")
        v = view_of([{"id": "E1", "card": "Armored Revenant", "mine": False}])
        self.assertEqual(pr.describe(r2, v), "Seeker out of reach of Armored Revenant (E1)")
        self.assertEqual(pr.describe(r2, view_of([])), "Seeker out of reach of Armored Revenant (not on the board)")

    def test_place_uses_the_card(self):
        # a unit being placed has no code yet: a card-name subject matches the staged card
        rule = ok_rule("Griza out of reach of any")
        f = {"kind": "place", "card": "Griza, Lingering Wound", "x": 1, "z": 2, "exposed": ["E3"], "seeker": True,
             "kill_now": 50}  # fmt: skip
        v = pr.check(rule, f, view_of([{"id": "E3", "card": "Tarok Beast", "mine": False}]))
        self.assertIsNotNone(v)
        self.assertIn("E3 (Tarok Beast)", v.text)
        self.assertIsNotNone(pr.check(ok_rule("Seeker out of reach of any"), f, view_of([])))
        self.assertIsNone(pr.check(ok_rule("carriers out of reach of any"), f, view_of([])))

    def test_check_all_and_the_reminder(self):
        units = [{"id": "M2", "card": "Twinblades Skirmisher", "mine": True, "carrier": True}]
        rules = [(1, ok_rule("carriers no lone charge")), (2, ok_rule("carriers out of reach of any"))]
        f = {"kind": "charge", "unit": "M2", "x": 6.7, "z": -8.8, "allies": {}, "exposed": ["E5"], "step": "charge E1",
             "kill_now": 50}  # fmt: skip
        hits = pr.check_all(rules, f, view_of(units + [{"id": "E5", "card": "Warfront Commander", "mine": False}]))
        self.assertEqual([n for n, _r, _v in hits], [1, 2])
        # S296: no stop text; each breach is one reminder line, the step sent
        t = pr.reminder_text(*hits[0])
        self.assertTrue(t.startswith('(plan rule 1 "carriers no lone charge": M2 (Twinblades Skirmisher, carrier)'))
        self.assertTrue(t.endswith("; sent)"))
        self.assertFalse(hasattr(pr, "stop_text"))


class TestNudges(unittest.TestCase):
    def test_once_per_rule_per_round(self):
        nd = pr.Nudges()
        self.assertEqual(nd.decide(2, 1, step="charge E1", decision=25), "stop")
        self.assertEqual(nd.decide(2, 1, step="charge E1", decision=25), "again")
        self.assertEqual(nd.decide(2, 1, step="charge E3", decision=30), "again")
        self.assertEqual(nd.decide(2, 2, step="charge E3", decision=30), "stop")  # another rule
        self.assertEqual(nd.decide(3, 1, step="charge E1", decision=40), "stop")  # a new round stops again

    def test_override_is_the_stopped_step_sent_again(self):
        nd = pr.Nudges()
        nd.decide(2, 1, step="move toward husk_1", decision=27)
        o = nd.again_info(2, 1, "move toward husk_1!", 27)
        self.assertEqual(o, {"n": 1, "step": "move toward husk_1!", "nudge_decision": 27, "same_step": True,
                             "override": True})  # fmt: skip
        a = nd.again_info(2, 1, "charge E3", 31)
        self.assertFalse(a["override"])
        self.assertFalse(a["same_step"])
        # the same decision with another wording still overrides (nothing was sent in between)
        self.assertTrue(nd.again_info(2, 1, "3", 27)["override"])
        self.assertIsNone(nd.again_info(5, 1, "x", 1))

    def test_state_round_trip(self):
        nd = pr.Nudges()
        nd.decide(2, 1, step="charge E1", decision=25)
        nd2 = pr.Nudges.from_dict(json.loads(json.dumps(nd.to_dict())))
        self.assertEqual(nd2.decide(2, 1, step="charge E1", decision=25), "again")
        self.assertEqual(nd2.count(), 1)


if __name__ == "__main__":
    unittest.main()
