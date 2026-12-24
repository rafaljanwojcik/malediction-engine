"""Fix round 4 (the 40-game Griza comparison, scripts/cache/seeker_runs/griza): the per-Seeker layer off by default,
the false heal_burst line, pact_line's net figure, one_defeat_to_40, the Griza guide, the standing orders / plan steps.

python -m unittest scripts.agent_bridge.tests.test_fix4
"""

from __future__ import annotations

import copy
import json
import os
import re
import sys
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import core as C  # noqa: E402
import decks  # noqa: E402
from core import STRATEGY_HEAD, Core, handbook_text  # noqa: E402
from test_core import Fake, menu  # noqa: E402
from test_strategy import On, hint_lines, view  # noqa: E402

CARD_DB = {
    c["name"]: c
    for c in json.loads((ROOT / "data" / "card_database.json").read_text(encoding="utf-8"))["cards"]
    if isinstance(c, dict) and c.get("name")
}
# what a heal reads like on a printed card ("An ally recovers 5 health", "Another ally recovers health equal to ...")
HEAL_WORDS = re.compile(r"\brecovers?\b[^.]*\bhealth\b")


class TestLayerOffByDefault(unittest.TestCase):
    """Item 1: the per-Seeker layer (round card, handbook notes, per-Seeker hints) is shown only when switched on."""

    def test_default_off_general_on(self):
        with mock.patch.dict(os.environ, {}):
            for k in ("AGENT_BRIDGE_STRATEGY", "AGENT_BRIDGE_NO_STRATEGY", "AGENT_BRIDGE_HINTS_OFF"):
                os.environ.pop(k, None)
            self.assertFalse(C.strategy_on())
            self.assertNotIn(STRATEGY_HEAD, handbook_text("griza"))
            c = Core(Fake([]))
            c.my_seeker = "griza"
            self.assertFalse(c.strategy)
            self.assertEqual({C.HINTS[n].group for n in c._hints_active()}, {"general"})
            lay = c.summary()["layers"]
            self.assertEqual((lay["general_hints"], lay["seeker_layer"]), (True, False))
            # the old switch changes nothing
            os.environ["AGENT_BRIDGE_NO_STRATEGY"] = "0"
            self.assertFalse(C.strategy_on())
            os.environ["AGENT_BRIDGE_STRATEGY"] = "1"
            self.assertTrue(C.strategy_on())
            self.assertIn(STRATEGY_HEAD, handbook_text("griza"))
            c = Core(Fake([]))
            c.my_seeker = "griza"
            self.assertIn("seeker", {C.HINTS[n].group for n in c._hints_active()})
            lay = c.summary()["layers"]
            self.assertEqual((lay["general_hints"], lay["seeker_layer"]), (True, True))
            os.environ["AGENT_BRIDGE_HINTS_OFF"] = "general"
            lay = c.summary()["layers"]
            self.assertEqual((lay["general_hints"], lay["seeker_layer"]), (False, True))


class TestHealBurstCards(On):
    """Item 2: Deadly Bargain was offered as a heal (h3p_s9 decision #105: "Deadly Bargain (2) heals M3 ... Essence
    Burst then deals 2"). Cause: data/card_effect_tags.json's `heal` tag also covers returning a unit from the discard
    ("return one unit from your discard to your hand"); the hint read the tag alone."""

    def test_every_griza_card_the_selection_names_heals(self):
        named = []
        for name in decks.TAGS["decks"]["griza"]:
            if C.heals_on_cast(name):
                named.append(name)
                self.assertRegex(CARD_DB[name]["ability_text"], HEAL_WORDS, name)
        self.assertIn("Somber Surrender", named)
        self.assertNotIn("Deadly Bargain", named)
        self.assertNotIn("Dilemma of Fate", named, "the opponent chooses its effect")

    def test_every_tagged_card_the_selection_names_heals(self):
        for name in decks.TAGS["cards"]:
            if C.heals_on_cast(name):
                self.assertRegex(C.card_text_of(name), HEAL_WORDS, name)
        for name in ("Deadly Bargain", "Death Undone"):
            self.assertIn("heal", decks.TAGS["cards"][name]["tags"], "the tag is broader than a heal")
            self.assertFalse(C.heals_on_cast(name), name)

    def test_the_recorded_line_is_gone(self):
        # the record's position (h3p_s9 #105): Deadly Bargain in hand, M3 wounded (4/14) engaged with E7 (hp 1)
        self.only("heal_burst")
        v = view()
        v["me"]["echo"] = 5
        v["me"]["legacy"] = {"card": "Ihreniv", "skills": [{"name": "Last Wail"}, {"name": "Essence Burst"}]}
        v["me"]["hand"] = [{"card": "Deadly Bargain", "type": "channel", "cost": 2}]
        v["units"][0].update(hp=4, max_hp=14, engaged=True, engaged_with=["E1"], x=0, z=0)
        v["units"][1].update(hp=1, max_hp=8, engaged=True, engaged_with=["M1"], x=1.2, z=0, defeat="defeat: you +3")
        self.assertEqual(hint_lines(self.core([menu(1)], v).wait_for_turn(1)), [])
        v["me"]["hand"] = [{"card": "Somber Surrender", "type": "swift", "cost": 2}]
        v["units"].append({"id": "M2", "card": "Custodian", "mine": True, "hp": 10, "max_hp": 10, "x": 6, "z": 6})
        got = hint_lines(self.core([menu(1)], v).wait_for_turn(1))
        self.assertEqual(len(got), 1)
        self.assertTrue(got[0].startswith("NOTE (play): Somber Surrender (2) heals M1"), got)


class TestPactLine(On):
    """Item 3: h3p_s6 L159 "Pact of Demise (2) on M4 and E3 ...: net -2 for you" with M4 a relic carrier: the -10 of the
    own carrier was left out. Verified (b3a_s8 L98: "DEFEATED: +4 to you; RELIC carrier: the enemy -10"): each defeat
    scores as usual, and a carrier's defeat costs its owner 10 and leaves a husk."""

    def pact_view(self):
        v = view()
        v["me"]["echo"] = 5
        v["me"]["legacy"] = {"card": "Ihreniv", "skills": [{"name": "Last Wail"}, {"name": "Essence Burst"}]}
        v["me"]["hand"] = [{"card": "Pact of Demise", "type": "channel", "cost": 2}]
        v["units"][0].update(hp=8, max_hp=10, engaged=True, engaged_with=["E1"], x=0, z=0, traits=["basic"],
                             defeat="defeat: enemy +6", carrier=True)  # fmt: skip
        v["units"][1].update(hp=8, max_hp=8, engaged=True, engaged_with=["M1"], x=1.2, z=0, traits=["basic"],
                             defeat="defeat: you +6, the enemy -10", carrier=True)  # fmt: skip
        v["race"] = {"me": {"carriers": [{"target": "E1", "text": "E1 carrier: if it falls, a husk at (1.2,0): ..."}]},
                     "opp": {"carriers": [{"target": "M1", "text": "M1 carrier: if it falls, a husk at (0,0): ..."}]}}  # fmt: skip
        return v

    def test_own_carrier_counts_its_minus_ten(self):
        # fix round 5 (review s4 F2): the view's mastery is 3 (test_core VIEW), so the own carrier costs 3, not 10;
        # the enemy (5 + 6 from M1's defeat first) loses the full 10. test_fix5.TestPactFloor has the recorded words
        self.only("pact_line")
        got = hint_lines(self.core([menu(1)], self.pact_view()).wait_for_turn(1))
        self.assertEqual(
            got,
            [
                "NOTE (play): Pact of Demise (2) on M1 and E1 (engaged): both defeated; you +6, the enemy +6; E1 "
                "carries a relic: the enemy -10, a husk at (1.2,0) where it stood; M1 carries a relic: you -3 (10, never "
                "below 0), a husk at (0,0) where it stood, for the enemy to claim too; net +7 for you"
            ],
        )

    def test_guide_text_is_verified(self):
        for text in (" ".join(decks.STRATEGY["griza"]["guide"]), (HERE / "DECKS.md").read_text(encoding="utf-8")):
            self.assertNotIn("(unverified)", text)
            self.assertNotIn("each side gains the other's cost", text)


class TestOneDefeatTo40(On):
    """Item 4 (triage faults3 #9; h3p_s1, h3p_s8)."""

    def setUp(self):
        super().setUp()
        self.only("one_defeat_to_40")

    def two_units(self):
        # h3p_s1 R5: the enemy 35/40; the cheapest own unit +3 (35 + 3 < 40), M2 +10 a game-losing liability
        v = view()
        v["opp"]["mastery"], v["me"]["mastery"] = 35, 26
        v["units"][0].update(defeat="defeat: enemy +3")
        v["units"].append({"id": "M2", "card": "Griza, Lingering Wound", "mine": True, "hp": 14, "max_hp": 14,
                           "x": 6, "z": 6, "defeat": "defeat: enemy +10"})  # fmt: skip
        return v

    def test_a_dearer_unit_than_the_cheapest(self):
        got = hint_lines(self.core([menu(1)], self.two_units()).wait_for_turn(1))
        self.assertEqual(
            got,
            [
                "NOTE: the enemy 35/40: one defeat of your M2 (Griza, Lingering Wound, +10) gives the enemy 45, 40 or "
                "more at the next End Phase if ahead then; not every unit: only M2 of yours reaches it"
            ],
        )

    def test_exempt_from_the_rounds_risk_cap(self):
        # h3p_s1 R6: three risks already shown that round (low_health x2, self_damage_reach) when it became true
        c = self.core([menu(1)], self.two_units())
        c.hints_round[("risk", 2)] = C.HINTS_PER_ROUND["risk"]
        got = hint_lines(c.wait_for_turn(1))
        self.assertEqual(len(got), 1)
        self.assertIn("one defeat of your M2", got[0])
        # the gain side (a win, not a loss) keeps the cap
        v = view()
        v["me"]["mastery"] = 36
        v["units"][1].update(defeat="defeat: you +4")
        c = self.core([menu(1)], v)
        c.hints_round[("risk", 2)] = C.HINTS_PER_ROUND["risk"]
        self.assertEqual(hint_lines(c.wait_for_turn(1)), [])

    def test_the_deploy_prompt(self):
        # h3p_s8 R8 (L198), 38-38: "1/2/3/4/5/6 Disgraced Kinship: its defeat gives the enemy 3: 38 -> 41; (40 or
        # more)" and no line marked it; the standing fact had fired in R7 already
        v = view(rnd=8)
        v["phase"] = "deploy"
        v["opp"]["mastery"], v["me"]["mastery"] = 38, 38
        v["units"][0].update(defeat="defeat: enemy +3")
        text = "its defeat gives the enemy 3: 38 -> 41; (40 or more)"
        opts = [{"code": str(i), "kind": "place", "card": "Disgraced Kinship", "label": f"place Disgraced Kinship@({x},-3.8)",
                 "text": text} for i, x in ((1, 11.4), (2, 11.2))] + [{"code": "3", "kind": "done", "label": "done"}]  # fmt: skip
        d = {"status": "decision", "id": 142, "seat": "player1", "type": "deploy_place", "options": opts}
        c = self.core([menu(1), d], v)
        first = hint_lines(c.wait_for_turn(1))
        self.assertEqual(len(first), 1, "the standing fact (M1 +3)")
        c.adapter.queue.pop(0)
        got = hint_lines(c.wait_for_turn(1))
        self.assertEqual(
            got,
            [
                "NOTE: the enemy 38/40: the Disgraced Kinship you are placing: its defeat gives the enemy 3 (38 -> 41), "
                "40 or more at the next End Phase if ahead then"
            ],
        )
        # a unit whose defeat does not reach it: nothing
        opts2 = copy.deepcopy(opts)
        for o in opts2:
            o["text"] = "its defeat gives the enemy 1: 38 -> 39" if o.get("text") else None
        d2 = dict(d, id=143, options=opts2)
        c = self.core([menu(1), d2], v)
        c.wait_for_turn(1)
        c.adapter.queue.pop(0)
        self.assertEqual(hint_lines(c.wait_for_turn(1)), [])


class TestGrizaGuide(unittest.TestCase):
    """Item 5 (triage faults3 #16): the facts the guide lacked, each checked against its card / skill text first."""

    SKILLS = json.loads((ROOT / "data" / "skill_taxonomy.json").read_text(encoding="utf-8"))

    def guide(self):
        return " ".join(decks.STRATEGY["griza"]["guide"])

    def test_the_texts_relied_on(self):
        lv = {n: " ".join(self.SKILLS[n]["levels"].values()) for n in
              ("Draining Presence", "Noxious Fumes", "Decaying", "Soul Sacrifice", "Spirit Master")}  # fmt: skip
        self.assertIn("cannot spend more than 1 AP", lv["Draining Presence"])
        self.assertIn("enemy within 6 inches activates, deal 2 damage to it", lv["Noxious Fumes"])
        self.assertIn("Whenever you activate this unit, deal 2 damage to it", lv["Decaying"])
        self.assertIn("whenever you play a spell", lv["Soul Sacrifice"])  # a swift is a spell
        self.assertIn("performs a melee attack using this unit's ACC, POW, and abilities", lv["Spirit Master"])
        self.assertIn("Draining Presence", [s["name"] for s in CARD_DB["Tragedy of the Wronged"]["skills"]])
        self.assertTrue({"Decaying", "Noxious Fumes"} <= {s["name"] for s in CARD_DB["Revalis Penitent"]["skills"]})
        self.assertIn("Banish a basic or elite ally you own", CARD_DB["Deadly Bargain"]["ability_text"])
        rules = (ROOT / "docs" / "reference" / "game_rules.md").read_text(encoding="utf-8")
        self.assertIn("Can be performed even if the unit is exhausted.", rules)  # 6.7 Extra Actions
        self.assertIn("A unit CAN be deployed engaged with an enemy.", rules)
        self.assertIn("Banishing without defeating does NOT give mastery.", rules)

    def test_the_facts_are_in_the_guide(self):
        g = self.guide()
        for words in (
            "Draining Presence",
            "Noxious Fumes",
            "Decaying",
            "a swift included",  # Soul Sacrifice
            "it can still activate",  # the Spirit used by Spirit Master
            "already exhausted",
            "deployed engaged",
            "not defeated",  # Deadly Bargain on a doomed unit
        ):
            self.assertIn(words, g, words)

    def test_the_card_stays_under_its_limit(self):
        self.assertLess(len(decks.STRATEGY["griza"]["card"]), 500)
        self.assertLessEqual(len(decks.STRATEGY["griza"]["card"]), 460)


class TestOrdersIfLethalAtDeclaration(unittest.TestCase):
    """Item 6a: b3p_s9 / h3p_s9 R6 'swift Rush of Salvation if lethal' declined every window, the killing hit on M6
    included: Rush of Salvation's only window is "attack declared" ("As an opponent declares an attack against an
    ally"), where the record says "declared (not rolled yet: its damage is not known)"; no kill chance is printed
    there. The order is refused, naming what works."""

    def test_refused_with_what_works(self):
        o = C.Orders()
        out = o.set("swift Rush of Salvation if lethal")
        self.assertNotIn("rush of salvation", o.swift_if)
        self.assertEqual(o.lines, [])
        self.assertIn("REFUSED", out)
        self.assertIn("swift Rush of Salvation vs carrier", out)
        self.assertIn("swift Rush of Salvation if carrier", out)
        out = C.Orders().set("swift shifting winds if dmg>=4")
        self.assertIn("REFUSED", out)

    def test_what_works_is_kept(self):
        o = C.Orders()
        out = o.set("swift Rush of Salvation if carrier | seeker")
        self.assertNotIn("REFUSED", out)
        self.assertEqual(o.swift_if["rush of salvation"], [("carrier",), ("seeker",)])
        # a card whose window knows the damage keeps 'if lethal' (faults of runs 10-11, item 9: Somber Surrender was
        # the example here, but it has no reaction window at all: tests/test_faults9.py)
        o = C.Orders()
        self.assertNotIn("REFUSED", o.set("swift Ward of Valcaris if lethal"))
        self.assertIn("ward of valcaris", o.swift_if)


class TestNamedDoNotStep(unittest.TestCase):
    """Item 6c: h3a_s5 L77, a plan's 'do not ignore' at an unseen spell_immunity prompt on a carrier was stopped as "a
    generic step" (the stop itself told the agent to answer by name); the same text alone went through (L78). A 'do
    not ...' step that IS one of the prompt's own option labels names the prompt."""

    def imm(self, i):
        from test_core import prompt

        return dict(
            prompt(i, "spell_immunity", [{"code": "1", "label": "ignore"}, {"code": "2", "label": "do not ignore"}]),
            unit="M1",
            stakes={"unit": "M1", "hp": 8, "carrier": True},
        )

    def test_the_options_own_label_goes_through(self):
        from test_core import prompt

        sw = prompt(1, "swift_reaction", [{"code": "1", "label": "decline", "kind": "decline"}])
        ad = Fake([sw, self.imm(2)])
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["decline", "do not ignore"])
        self.assertEqual([a[1] for a in ad.answers], ["1", "2"], out)
        self.assertNotIn("generic step", out)

    # a plain 'decline' at such a prompt still stops: test_r14 TestQ4AndQ6 (kept as it was)


class TestSpiritMasterBeforeActivating(unittest.TestCase):
    """Item 6d: b3p_s5 L102, 'activate M2' was sent, then 'skill Spirit Master on M4, E3' was refused (M4, Epher,
    reached E3 only with its own Reach 3, which Spirit Master does not use): the activation was spent. Like an attack
    step, the plan now stops before activating when the view already says the Spirit is not engaged with the target."""

    def plan_view(self, engaged_with):
        v = view()
        v["units"] = [
            {"id": "M2", "card": "Griza, Lingering Wound", "mine": True, "seeker": True, "hp": 5, "max_hp": 14,
             "x": 13.8, "z": -13.8, "skills": "Soul Sacrifice, Spirit Master", "engaged_with": []},
            {"id": "M4", "card": "Epher, the Setting Sun", "mine": True, "hp": 19, "max_hp": 21, "x": 12.7,
             "z": -11.6, "traits": ["unique", "Spirit"], "engaged": bool(engaged_with), "engaged_with": engaged_with},
            {"id": "E3", "card": "Conclave Scholar", "mine": False, "hp": 7, "max_hp": 10, "x": 10.5, "z": -9.9,
             "engaged": bool(engaged_with), "engaged_with": ["M4"] if engaged_with else []},
        ]  # fmt: skip
        return v

    def run_plan(self, v):
        from test_core import prompt

        sel = prompt(77, "action_select_unit", [{"code": "1", "label": "activate M2 (Griza, Lingering Wound)"}])
        ad = Fake([sel])
        ad.view_data = v
        c = Core(ad)
        c.wait_for_turn(1)
        return ad, c.act(["activate M2", "skill Spirit Master on M4, E3"])

    def test_stops_before_activating(self):
        ad, out = self.run_plan(self.plan_view([]))
        self.assertEqual(ad.answers, [], out)
        self.assertIn("STOPPED before step 1", out)
        self.assertIn("M4 is not engaged with E3", out)

    def test_goes_on_when_engaged(self):
        ad, out = self.run_plan(self.plan_view(["E3"]))
        self.assertNotIn("STOPPED before step 1", out)
        self.assertEqual(len(ad.answers), 1, out)


class TestMoveTowardHuskStop(unittest.TestCase):
    """Item 6f: b3p_s8 L34, the 'move toward husk_3' stop said the landing was "2.3\" from the goal in a straight line"
    (centre to centre) while it was in claim range (0.6\" rim to rim): the stop now says where the landing stands
    against the husk's claim range."""

    def test_the_stop_says_claim_range(self):
        ad = Fake([menu(24, unit="M2")])
        ad.query_reply["toward"] = {
            "x": 10, "z": -0.8, "goal_now": 4, "goal_after": 2.3, "claim_rim": 0.6, "moved": 2.4,
            "progress": 'this move ends at (10,-0.8), 2.3" from the goal in a straight line (now 4")',
            "denier_stop": "after this move M2 can no longer deny husk_4 this round (the end-phase claim by E5: +10 to "
            "the enemy; it is the last unit of yours that can): '!' moves anyway",
        }  # fmt: skip
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["move toward husk_3"])
        self.assertEqual(ad.answers, [], out)
        self.assertIn('it ends in claim range of husk_3 (0.6" rim to rim)', out)
        self.assertIn("2.3\" from the goal's centre", out)
        self.assertNotIn("from the goal in a straight line", out)


class TestSummaryCounts(unittest.TestCase):
    """Item 6e: b3p_s5's pilot counted "about 45" act calls, `summary` said 86; the trail holds 86 `act` rows, so the
    count was right and unexplained. `summary` now says what each counter counts."""

    def test_acts_are_act_calls(self):
        ad = Fake([menu(1), menu(2), menu(3)])
        c = Core(ad)
        c.wait_for_turn(1)
        c.act(["4"])
        c.act(["4"])
        s = c.summary()
        self.assertEqual(s["acts"], 2)
        self.assertIn("acts = act calls", s["counts"])
        self.assertIn("steps = answers", s["counts"])


# ---------------------------------------------------------------- the view builder's five items (fix round 4b)
def _p(i, ty, opts, **kw):
    from test_core import prompt

    return dict(prompt(i, ty, opts), **kw)


ABSORB_OPTS = [{"code": "1", "label": "absorb (Martyr's Vexillum)", "kind": "absorb"},
               {"code": "2", "label": "decline", "kind": "decline"}]  # fmt: skip


class TestCalderasFistFields(unittest.TestCase):
    """4b-1: the Lua rows' `fist` / `kill_nofist` and the stakes' `fist_lethal` / `protected_hp_after_fist` (b3a_s4:
    R7 "kill 100%" on E1 at hp 1, cancelled twice by Caldera's Fist; L98 "absorbed: M1 hp 6 -> 2 ... M1 survives",
    then the Fist's +2 and M1 died)."""

    def test_kill_words_say_both_figures(self):
        row = {"unit": "M4", "target": "E1", "kind": "melee", "n": 2, "hit": 55, "kill": 0, "kill_nofist": 100,
               "fist": 2, "mean": 8.3, "worth": 4}  # fmt: skip
        self.assertEqual(C._kill_words(row), "kill 0% with Caldera's Fist used (2 items on E1; 100% if not)")
        self.assertEqual(C._kill_words(dict(row, fist=None, kill_nofist=None)), "kill 0%")

    def test_the_at_stake_line_and_the_guard(self):
        # a swift window on the carrier: damage 4 on hp 6 is not lethal, the Fist's +2 makes it so
        st = {"unit": "M1", "hp": 6, "worth": 7, "carrier": True, "damage": 4, "attacker": "E1", "fist": 2,
              "fist_lethal": True, "mine": True, "window": "hit_scored"}  # fmt: skip
        d = _p(1, "swift_reaction", [{"code": "1", "label": "cast Rush of Salvation (3)", "kind": "swift",
                                       "card": "Rush of Salvation"}, {"code": "2", "label": "decline",
                                       "kind": "decline"}], stakes=st)  # fmt: skip
        ad = Fake([d])
        c = Core(ad)
        c.set_orders("decline swifts")
        out = c.wait_for_turn(1)
        self.assertEqual(ad.answers, [], "the guard wakes the agent: the Fist can make it lethal")
        self.assertIn("damage 4 (LETHAL if Caldera's Fist is used)", out)
        # an absorb an order would take: absorbed, M1 survives at 2, unless the Fist is used on the 4 past M3
        st3 = {"unit": "M1", "hp": 6, "damage": 5, "attacker": "E1", "absorber": "M3", "absorber_hp": 8, "absorbed": 1,
               "absorber_hp_after": 7, "protected_hp_after": 2, "protected_hp_after_fist": 0, "fist": 2, "mine": True}  # fmt: skip
        ad = Fake([_p(2, "damage_absorb", ABSORB_OPTS, unit="E1", stakes=st3)])
        c = Core(ad)
        c.set_orders("absorb always")
        out = c.wait_for_turn(1)
        self.assertEqual(ad.answers, [], out)
        self.assertIn("unless Caldera's Fist is used on the rest", out)
        # the absorb's own figure with the Fist (no protected_text sent)
        st2 = {"unit": "M1", "hp": 6, "damage": 6, "absorber": "M3", "absorber_hp": 2, "absorber_hp_after": 0,
               "protected_hp_after": 2, "protected_hp_after_fist": 0}  # fmt: skip
        self.assertEqual(
            Core._protected_text(st2),
            "; if absorbed: M1 hp 6 -> 2 (survives); with Caldera's Fist used on the rest: -> 0 (DEFEATED)",
        )


def _units(*rows):
    return [dict(r) for r in rows]


class TestAfterLine(unittest.TestCase):
    """4b-2 / 4b-3: the AFTER line of a reaction answer."""

    def run_answer(self, d, nxt, view_after, events, step="1"):
        def on_answer(dec, code, value, ad):
            ad.view_data = view_after
            return {"delivered": code, "events": events, "next": nxt}

        ad = Fake([d], on_answer=on_answer)
        ad.view_data = view()
        ad.view_data["units"] = copy.deepcopy(view_after["units"])
        for u in ad.view_data["units"]:
            if u["id"] == d["stakes"]["unit"]:
                u["hp"] = d["stakes"]["hp"]
        c = Core(ad)
        c.wait_for_turn(1)
        return c.act([step])

    def test_absorb_then_a_last_wail_is_not_settled(self):
        # b3a_s4 L99: "AFTER YOUR damage_absorb ANSWER: M1 hp 6 -> 6 (unchanged); absorber M3 hp 2 -> 0", the next
        # decision M3's Last Wail; the damage past M3 and the queued Caldera's Fist came after it
        st = {"unit": "M1", "hp": 6, "worth": 7, "carrier": True, "damage": 6, "attacker": "E1", "absorber": "M3",
              "absorber_hp": 2, "fist": 2}  # fmt: skip
        d = _p(72, "damage_absorb", ABSORB_OPTS, unit="E1", stakes=st)
        wail = _p(73, "last_wail", [{"code": "1", "label": "last_wail: one action of up to 2 AP, then it is removed"},
                                    {"code": "2", "label": "decline (it is removed now)"}], unit="M3")  # fmt: skip
        after = view()
        after["units"] = _units(
            {"id": "M1", "card": "Tragedy of the Wronged", "mine": True, "hp": 6, "max_hp": 10, "x": 1, "z": 1},
            {"id": "M3", "card": "Brighthold Custodian", "mine": True, "hp": 1, "max_hp": 10, "x": 2, "z": 1},
            {"id": "E1", "card": "Auric Evenhand", "mine": False, "hp": 20, "max_hp": 20, "x": 3, "z": 1},
        )
        out = self.run_answer(d, wail, after, [])
        self.assertIn("AFTER YOUR damage_absorb ANSWER: M1 hp 6 -> 6 (not settled yet: this attack's damage is still "
                      "resolving", out)  # fmt: skip
        self.assertIn("Caldera's Fist may still be used on it", out)
        self.assertNotIn("(unchanged)", out)

    def test_distract_then_a_spell_is_said_apart(self):
        # h3p_s8 L147: "AFTER YOUR distract ANSWER: M6 hp 5 -> 1 (lost 4)": the distracted hit 1, then Twin Flames 3
        st = {"unit": "M6", "hp": 5, "worth": 5, "damage": 5, "attacker": "E2"}
        d = _p(108, "distract", [{"code": "1", "label": "distract"}, {"code": "2", "label": "do not distract"}],
               unit="M6", stakes=st)  # fmt: skip
        sel = _p(109, "action_select_unit", [{"code": "1", "label": "activate M1 (Tragedy of the Wronged)"}])
        after = view()
        after["units"] = _units(
            {"id": "M6", "card": "Brighthold Custodian", "mine": True, "hp": 1, "max_hp": 10, "x": 1, "z": 1},
            {"id": "M4", "card": "Brighthold Custodian", "mine": True, "hp": 2, "max_hp": 10, "x": 2, "z": 1},
            {"id": "E2", "card": "Polinore, Prime Archivist", "mine": False, "hp": 14, "max_hp": 14, "x": 3, "z": 1},
        )
        events = [
            "[spell] Blue (enemy) casts Twin Flames (channel) on M6 (Brighthold Custodian), M4 (Brighthold Custodian)",
            "Blue (enemy) casts Twin Flames on Brighthold Custodian, Brighthold Custodian.",
            "[damage] M6 (Brighthold Custodian) lost 3 health to a spell (Twin Flames)",
            "[damage] M4 (Brighthold Custodian) lost 3 health to a spell (Twin Flames)",
        ]
        out = self.run_answer(d, sel, after, events)
        self.assertIn("AFTER YOUR distract ANSWER: M6 hp 5 -> 1 (the distracted hit (a critical graze); then, in these "
                      "events: 3 to a spell (Twin Flames))", out)  # fmt: skip

    def test_distract_then_a_second_attack_is_said_apart(self):
        # b3a_s10 L95 (the record's line number): "AFTER YOUR distract ANSWER: M1 hp 7 -> 0 (lost 7)". Griza run 4
        # (item 2): the distracted hit's roll line (d20=17, hit 6) was in the reply BEFORE the prompt; both lines of
        # the answer's events are LATER attacks (a critical graze of 1, then a hit of 6), not the distracted one
        st = {"unit": "M1", "hp": 7, "worth": 10, "seeker": True, "damage": 6, "attacker": "E1"}
        d = _p(71, "distract", [{"code": "1", "label": "distract"}, {"code": "2", "label": "do not distract"}],
               unit="M6", stakes=st)  # fmt: skip
        wail = _p(72, "last_wail", [{"code": "1", "label": "last_wail: one action of up to 2 AP, then it is removed"},
                                    {"code": "2", "label": "decline (it is removed now)"}], unit="M1")  # fmt: skip
        after = view()
        after["units"] = _units(
            {"id": "M1", "card": "Griza, Lingering Wound", "mine": True, "hp": 0, "max_hp": 14, "x": 1, "z": 1},
            {"id": "E1", "card": "Astaris Battlemaster", "mine": False, "hp": 12, "max_hp": 12, "x": 2, "z": 1},
        )
        events = [
            "Blue (enemy) Astaris Battlemaster vs Griza, Lingering Wound (skill attack) \u2014 d20=1 + acc=3 = 4 vs "
            "def=16 \u2192 crit_graze, rolled damage 1",
            "Blue (enemy) Astaris Battlemaster vs Griza, Lingering Wound (skill attack) \u2014 d20=15 + acc=3 = 18 vs "
            "def=16 \u2192 hit, rolled damage 6",
        ]
        out = self.run_answer(d, wail, after, events)
        self.assertIn("AFTER YOUR distract ANSWER: M1 hp 7 -> 0 (the distracted hit (a critical graze); then, in these "
                      "events: 1 from a later attack (a critical graze); 6 from a later attack (a hit))", out)  # fmt: skip


class TestEchoAcrossTheRefresh(unittest.TestCase):
    """4b-4: h3a_s8 L87 "ECHO 4 -> 12 (gained 8)" after the Pact of Demise cast that ended R4: the R5 Refresh's +10
    folded into the cast's line."""

    def test_the_cast_and_the_refresh_apart(self):
        v4 = view(rnd=4)
        v4["me"]["echo"] = 4
        v4["me"]["hand"] = [{"card": "Pact of Demise", "type": "channel", "cost": 2}]
        m = menu(65, unit="M5", opts=[{"code": "1", "label": "cast Pact of Demise", "kind": "spell",
                                       "card": "Pact of Demise"}, {"code": "2", "label": "end activation",
                                       "kind": "end"}])  # fmt: skip
        tgt = _p(67, "action_select_spell_target", [{"code": "1", "label": "target E1 (Twinblades Skirmisher)",
                                                      "target": "E1"}, {"code": "2", "label": "cancel"}],
                 unit="M5", about="Pact of Demise")  # fmt: skip
        dep = _p(68, "deploy_order", [{"code": "1", "label": "I deploy first"},
                                      {"code": "2", "label": "the opponent deploys first"}])  # fmt: skip
        v5 = view(rnd=5)
        v5["phase"] = "deploy"
        v5["me"]["echo"] = 12
        v5["me"]["hand"] = []
        state = {"n": 0}

        def on_answer(dec, code, value, ad):
            state["n"] += 1
            if dec and dec.get("id") == 67:
                ad.view_data = v5
                return {"delivered": code, "next": dep, "events": [
                    "[spell] Red casts Pact of Demise (channel) on M5 (Brighthold Custodian), E1 (Twinblades "
                    "Skirmisher)", "Red casts Pact of Demise on Brighthold Custodian, Twinblades Skirmisher."]}  # fmt: skip
            return None

        ad = Fake([m, tgt, dep], on_answer=on_answer)
        ad.view_data = v4
        c = Core(ad)
        c.wait_for_turn(1)
        c.act(["cast Pact of Demise"])
        out = c.act(["target E1"])
        self.assertIn("ECHO 4 -> 2 (spent 2: Pact of Demise), then 2 -> 12 (+10 after the cast: R4 ended and the R5 "
                      "Refresh came in this plan)", out)  # fmt: skip
        self.assertNotIn("(gained 8)", out)


class TestExposureLabel(unittest.TestCase):
    """4b-5: b3p_s5, pilots read "their next activations there" figures as this round's threats."""

    def test_next_round_first(self):
        t = (
            "EXPOSURE (your units, changed; you are behind on mastery, 19 to 26): M4: rest of this round: E3 ranged x2 "
            "= 2 attacks, mean 5.1 dmg on hp 7, together kill 9%; their next activations there: E3 ranged x2, E8 "
            "ranged x1 (after a move), E2 ranged x2 = 5 attacks, mean 19.4 dmg on hp 7, together kill 99% (kill %: if "
            "every listed enemy spends these attacks on it); its defeat: the enemy +8"
        )
        out = C.scrub(t)
        self.assertIn("; next round (their next activations) there: E3 ranged x2, E8", out)
        self.assertEqual(C.scrub(out), out, "once")
        note = "(kill %: ...; 'their next activations' = next round, if it still stands there, not this round)"
        self.assertEqual(C.scrub(note), note, "the Lua note's quote stays")


class TestGainsRowFlags(unittest.TestCase):
    """4c-1 / 4c-2: GAINS rows' `leaves_husk` (AB.leaves_sole_husks text; h3a_s8: M1 the only denier of husk_6 by E2,
    E9, the enemy at 5) and `rend_left_out` (Rend priced in the plain figure, left out of the absorbed / Fist one)."""

    LEAVES = (
        "M1 leaves husk_6 (E2, E9 in claim range), which it alone holds back now: from there the enemy's claim there "
        "opens, +10 at the end phase (the enemy 5 -> 15) unless another unit of yours denies it then"
    )

    def row(self, **kw):
        g = {"unit": "M1", "target": "E2", "via": "move", "kind": "melee", "n": 1, "kill": 4, "mean": 3.1, "worth": 10}
        g.update(kw)
        return g

    def test_leaves_husk_on_the_row(self):
        out = Core._gains_line([self.row(leaves_husk=self.LEAVES)], [])
        self.assertIn(
            "; its move leaves husk_6 to the enemy's claim (E2, E9): +10 at the end phase (the enemy 5 -> 15)", out
        )
        self.assertNotIn("leaves husk_6", Core._gains_line([self.row()], []))

    def test_rend_left_out_says_nothing_now(self):
        # fix round 5: the view builder prices Rend in every figure and sends no `rend_left_out`; an older view's flag
        # adds no label
        g = self.row(rend=3, rend_left_out=True, absorbers=["E4"], kill=20, kill_unabsorbed=45)
        out = Core._gains_line([g], [])
        self.assertIn("kill 20% while E4 absorbs (45% if not)", out)
        self.assertNotIn("Rend", out)


class TestDistractSeriesSentence(unittest.TestCase):
    """4c-3: the Lua AB.more_attacks sentence (b3a_s10 R5: "E1 has 0 more attacks after this one" on the first of
    three Onslaught attacks) reaches the reply whole, once, at each attack of the series; no standing-order path reads
    an attack count (core.py never reads `attacks_left`)."""

    def note(self, k):
        left = 3 - k
        more = (
            f"; up to {left} more after this one, in this order ({', '.join(['M1'] * left)}); the series ENDS at the first "
            "of them that is gone or out of melee reach (no later one is attacked); then 0 AP left"
            if left
            else ", the last of the series; then 0 AP left"
        )
        return f"E1 is making an Onslaught series: this is attack {k} of 3 (targets M1, M1, M1){more}"

    def test_whole_once_each_time(self):
        opts = [{"code": "1", "label": "distract"}, {"code": "2", "label": "do not distract"}]
        ds = [
            _p(70 + k, "distract", opts, unit="M6", stakes={"unit": "M1", "hp": 7, "worth": 10, "seeker": True,
               "damage": 6, "attacker": "E1", "attacks_left": 3 - k, "attacks_note": self.note(k)})
            for k in (1, 2, 3)
        ]  # fmt: skip
        ad = Fake(list(ds))
        c = Core(ad)
        out = c.wait_for_turn(1)
        self.assertEqual(out.count(self.note(1)), 1, out)
        # fix round 5: the Lua AB.more_attacks sentence as it reads now (the series ends at the first target gone)
        self.assertIn(
            "this is attack 1 of 3 (targets M1, M1, M1); up to 2 more after this one, in this order (M1, M1)", out
        )
        for k in (2, 3):
            out = c.act(["do not distract"])
            self.assertEqual(out.count(self.note(k)), 1, out)
        self.assertNotIn("attacks_left", (HERE / "core.py").read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
