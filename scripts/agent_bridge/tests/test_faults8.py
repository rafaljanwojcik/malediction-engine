"""The faults of the Griza baseline on the fixed build (run 7, b7p: Griza vs the Normal bot's Polinore, seeds 1-10;
docs/dev/agent_bridge.md "The faults of the Griza baseline on the fixed build (2026-12-22)"): the items whose fix is in
core.py / threats.py. The views, `deck enemy` answers and move replies used are the recorded ones
(scripts/cache/seeker_runs/griza/games/b7p_s<seed>, req <n>), extracted into tests/fixtures/faults8_real.json.xz, some
fields varied where a case says so; the F6, F25 and gap 11 replies are built in the Lua side's shape (F25's units and
events from b7p_s2 CMD 100). The Lua halves are in spec/s281_view_faults8_spec.lua.

    python -m unittest scripts.agent_bridge.tests.test_faults8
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
import threats as T  # noqa: E402
from core import Core  # noqa: E402
from test_core import Fake, menu, prompt  # noqa: E402

FX = json.loads(lzma.decompress((HERE / "tests" / "fixtures" / "faults8_real.json.xz").read_bytes()).decode())
CASES = {c["id"]: c for c in FX["cases"]}


def case(cid: str) -> dict:
    return copy.deepcopy(CASES[cid])


def unit(v: dict, uid: str) -> dict:
    return next(u for u in v["units"] if u["id"] == uid)


def amenu(i: int, uid: str, rnd: int) -> dict:
    return {
        "status": "decision",
        "id": i,
        "type": "action_choose_action",
        "unit": uid,
        "own_activation": True,
        "unit_mine": True,
        "round": rnd,
        "options": [{"code": "1", "kind": "end", "label": "end activation", "ap": 0}],
    }


def core_for(v: dict, deck: dict | None = None, queue=()) -> Core:
    ad = Fake(list(queue))
    ad.view_data = v
    if deck is not None:
        ad.query_reply["deck"] = deck
    return Core(ad)


class Env(unittest.TestCase):
    def setUp(self):
        p = mock.patch.dict(os.environ, {})
        p.start()
        self.addCleanup(p.stop)
        for k in ("AGENT_BRIDGE_LOOKUPS", "AGENT_BRIDGE_HINTS_OFF", "AGENT_BRIDGE_GAME_PLAN", "AGENT_BRIDGE_LESSONS"):
            os.environ.pop(k, None)


class TestF2NoAttackEntryKeepsTheNoRollFact(Env):
    """F2 (b7p_s6 R5): M1 (carrier, hp 1) had "; not in the kill %: Liastrum Discharge (2) could finish it with no roll
    (+1 more)" on its attack line (s6:2072); after its move no attack reached it and the entry was a bare "M1: no attack
    reaches it" (s6:2122): the tail said once as an attack-line tail silenced the new entry's ", but ...". M1 then died
    to Liastrum Discharge."""

    def test_the_entry_after_the_attack_line_keeps_its_but(self):
        a, b = case("b7p_s6_R5_M1_tail"), case("b7p_s6_R5_M1_gone")
        c = core_for(a["view"], a["deck_enemy"])
        first = c._render(amenu(1, "M1", 5), full=False)
        self.assertIn("; not in the kill %: Liastrum Discharge (2) could finish it with no roll", first)
        c.adapter.view_data = b["view"]
        after = c._render(amenu(2, "M1", 5), full=False)
        self.assertIn("M1: no attack reaches it, but Liastrum Discharge (2) could finish it with no roll", after)

    def test_control_the_same_entry_again_is_not_repeated(self):
        a, b = case("b7p_s6_R5_M1_tail"), case("b7p_s6_R5_M1_gone")
        c = core_for(a["view"], a["deck_enemy"])
        c._render(amenu(1, "M1", 5), full=False)
        c.adapter.view_data = b["view"]
        c._render(amenu(2, "M1", 5), full=False)
        again = c._render(amenu(3, "M1", 5), full=False)
        self.assertNotIn(C.NR_SAY, again)


class TestF6RangedReachOfAnExhaustedShooter(Env):
    """F6 (b7p_s7 s7:1280 / s7:2627): "ENEMY RANGED REACH: E2 Momentum Weaver 10" (10" after one move)": the Lua side
    gives an activated shooter no move (AB.moves_left), so its reach equals its RNG, and the label said "after one
    move" all the same."""

    def reply(self, **e):
        return {"text": "THREATS ...", "ranged_reach": [dict({"id": "E2", "card": "Momentum Weaver", "rng": 10}, **e)]}

    def test_an_exhausted_shooter_has_no_move(self):
        ad = Fake([menu(1)])
        ad.query_reply["threats"] = self.reply(move_reach=10, exhausted=True)
        out = Core(ad).helper("threats")
        self.assertIn('E2 Momentum Weaver 10" (exhausted: no move this round)', out)
        self.assertNotIn("after one move", out)

    def test_no_move_left_before_its_attack(self):
        ad = Fake([menu(1)])
        ad.query_reply["threats"] = self.reply(move_reach=10)
        self.assertIn('E2 Momentum Weaver 10" (no move before its attack this round)', Core(ad).helper("threats"))

    def test_control_a_move_still_reads_after_one_move(self):
        ad = Fake([menu(1)])
        ad.query_reply["threats"] = self.reply(move_reach=16)
        self.assertIn('E2 Momentum Weaver 10" (16" after one move)', Core(ad).helper("threats"))


GRANT = [
    {"code": "1", "label": "move toward E7 (Spellbound Bahig'udjin) (0.6\" left)", "kind": "move", "x": 3.9, "z": 7.7},
    {"code": "11", "label": "shift X,Z", "kind": "shift_any"},
    {"code": "12", "label": "end the grant (end_granted)", "kind": "end"},
]


class TestF7LastWailMoveNotStoppedForTheHusk(Env):
    """F7 (b7p_s2 CMD 107, s2:2309): "STOPPED at step 1 ('move -4,7.3'): M1 leaves husk_5's 1" ... | AT THE LANDING:
    ... together kill 96%" for Griza acting through her Last Wail: she is removed right after that action, so she
    denies nothing at the End Phase and its exposure there is no risk; the stop cost a call."""

    def core_at(self, wail=True, stops=None):
        k = case("b7p_s2_wail_M1")
        v = k["view"]
        if not wail:
            unit(v, "M1")["wail"] = None
            unit(v, "M1")["hp"] = 1
        d = prompt(85, "action_granted_ap_choose", GRANT)
        d["unit"] = "M1"
        ad = Fake([d, menu(99)])
        ad.view_data = v
        ad.query_reply["check_move"] = dict(k["check_move"], **({"stops": stops} if stops is not None else {}))
        c = Core(ad)
        c.wait_for_turn(1)
        return c, ad

    def test_the_last_wail_move_is_sent(self):
        c, ad = self.core_at()
        out = c.act(["move -4,7.3"])
        self.assertNotIn("STOPPED", out)
        self.assertNotIn("AT THE LANDING", out)
        self.assertEqual(ad.answers[0][0], 85, out)

    def test_control_a_live_unit_still_stops(self):
        c, ad = self.core_at(wail=False)
        out = c.act(["move -4,7.3"])
        self.assertIn("STOPPED at step 1", out)
        self.assertIn("leaves husk_5's 1\"", out)
        self.assertEqual(ad.answers, [])

    # the recorded check_move's own exposure (b7p_s2 req 307), as the Lua stop entry carries such a figure
    EXPO = {"kind": "exposure", "text": "M1 at (-4,7.3): E3 melee x1 (charge), E7 melee x1 (charge) together kill 96%"}

    def test_its_exposure_stop_does_not_stop_it(self):
        # (review P19b) an exposure entry in the Lua stops is no stop for a unit removed right after this action
        c, ad = self.core_at(stops=[self.EXPO])
        out = c.act(["move -4,7.3"])
        self.assertNotIn("STOPPED", out)
        self.assertEqual(ad.answers[0][0], 85, out)

    def test_another_stop_still_stops_it_without_the_landing_exposure(self):
        # (review P19) a detour stop (b7p_s10's recorded words) still stops the Last Wail move; the landing's
        # exposure (the recorded `exposed` / `exposure`) is not shown with it
        c, ad = self.core_at(stops=list(S10_TOWARD["stops"]))
        out = c.act(["move -4,7.3"])
        self.assertIn("STOPPED at step 1", out)
        self.assertIn('more than 1.5x and 2" longer', out)
        self.assertNotIn("AT THE LANDING", out)
        self.assertNotIn("together kill 96%", out)
        self.assertEqual(ad.answers, [])
        c, ad = self.core_at(wail=False, stops=list(S10_TOWARD["stops"]))  # control: a live unit is shown it
        self.assertIn("AT THE LANDING", c.act(["move -4,7.3"]))


# b7p_s10 req 263: the `toward` reply of CMD 74's 'move toward 1.5,-3.5' (M7)
S10_TOWARD = {
    "closer": True,
    "gain": 1.7,
    "goal_after": 6,
    "goal_now": 7.6,
    "left": 6,
    "left_straight": 1.9,
    "moved": 5.7,
    "path_left": 11.7,
    "progress": 'this move ends at (7.5,-3.5), 6" from the goal in a straight line (now 7.6")',
    "stopped": 'speed 6.0"',
    "stops": [
        'M7\'s way there is 11.7" by path, 7.6" in a straight line (more than 1.5x and 2" longer); this move ends at '
        '(7.5,-3.5), 6" from the goal in a straight line (now 7.6")'
    ],
    "straight": 7.6,
    "via": {"x": 6.8, "z": -8.4},
    "x": 7.45441,
    "z": -3.51213,
}


class TestF17bTheDetourStopSaysItsProgressOnce(Env):
    """F17b (b7p_s10 s10:1854): "this step would land at (7.5,-3.5) (this move ends at (7.5,-3.5), 6" from the goal in
    a straight line (now 7.6")): M7's way there is ...; this move ends at (7.5,-3.5), 6" ... (now 7.6")": the Lua
    detour stop already carries the progress clause and core.py put it in front again."""

    def test_once(self):
        ad = Fake([menu(1, unit="M7"), menu(99)])
        ad.query_reply["toward"] = copy.deepcopy(S10_TOWARD)
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["move toward 1.5,-3.5"])
        self.assertIn("STOPPED at step 1", out)
        self.assertIn('more than 1.5x and 2" longer', out)
        self.assertEqual(out.count('6" from the goal in a straight line (now 7.6")'), 1, out)
        self.assertEqual(ad.answers, [])


class TestF25AnOpenPromptsAttackIsNotALaterHit(Env):
    """F25 (b7p_s2 CMD 100): "AFTER YOUR distract ANSWER: M1 hp 10 -> 7 (the answered hit: 3 before its reductions
    (Resistance 1); then, in these events: 4 from a later attack (a hit))": the "later attack" is the one whose own
    distract prompt (DECISION #80, "CONTEXT: target M1, damage 3") is open in the same reply; it dealt nothing yet."""

    def test_the_pending_attack_is_left_out(self):
        from test_griza4_triage import DISTRACT_OPTS, _answer, _p

        st = {"unit": "M1", "hp": 10, "worth": 10, "carrier": True, "seeker": True, "damage": 3, "attacker": "E1"}
        d = _p(79, "distract", DISTRACT_OPTS, unit="M6", stakes=st, context="target M1, damage 3")
        nxt = _p(80, "distract", DISTRACT_OPTS, unit="M6", context="target M1, damage 3",
                 stakes=dict(st, hp=7))  # fmt: skip
        units = [
            {
                "id": "M1",
                "card": "Griza, Lingering Wound",
                "mine": True,
                "hp": 7,
                "max_hp": 14,
                "x": -1.1,
                "z": 5.2,
                "skills": "Soul Sacrifice, Spirit Master, Resistance 1",
            },  # fmt: skip
            {"id": "M6", "card": "Brighthold Custodian", "mine": True, "hp": 8, "max_hp": 8, "x": 0, "z": 5},
            {
                "id": "E1",
                "card": "Polinore, Prime Archivist",
                "mine": False,
                "hp": 7,
                "max_hp": 14,
                "x": 6.8,
                "z": 12.7,
            },
        ]
        events = [
            "Blue (enemy) Polinore, Prime Archivist vs Griza, Lingering Wound — d20=12 + acc=4 = 16 vs def=16 → hit, "
            "rolled damage 4; Resistance 1 applies",
            "[OPP] action_choose_action -> attack M1 (Griza, Lingering Wound)",
            "[OPP] die_roll -> d20 virtual d20",
        ]
        line = _answer(d, nxt, units, events, step="2")
        self.assertTrue(line.startswith("AFTER YOUR distract ANSWER: M1 hp 10 -> 7"), line)
        self.assertNotIn("later attack", line)

    def test_control_a_later_attack_with_no_open_prompt_is_said(self):
        from test_griza4_triage import DISTRACT_OPTS, WAIL_OPTS, _answer, _p

        st = {"unit": "M1", "hp": 10, "worth": 10, "damage": 3, "attacker": "E1"}
        d = _p(79, "distract", DISTRACT_OPTS, unit="M6", stakes=st, context="target M1, damage 3")
        nxt = _p(81, "action_select_unit", WAIL_OPTS)
        units = [
            {"id": "M1", "card": "Griza, Lingering Wound", "mine": True, "hp": 3, "max_hp": 14, "x": -1.1, "z": 5.2},
            {
                "id": "E1",
                "card": "Polinore, Prime Archivist",
                "mine": False,
                "hp": 7,
                "max_hp": 14,
                "x": 6.8,
                "z": 12.7,
            },
        ]
        events = [
            "Blue (enemy) Polinore, Prime Archivist vs Griza, Lingering Wound — d20=12 + acc=4 = 16 vs def=16 → hit, "
            "rolled damage 4",
            "[OPP] action_choose_action -> attack M1 (Griza, Lingering Wound)",
        ]
        line = _answer(d, nxt, units, events, step="2")
        self.assertIn("4 from a later attack (a hit)", line)


class TestF25OnlyAPreDamagePromptOfThatAttackHoldsItBack(Env):
    """F25 fix round (review): any `swift_reaction` naming the unit counted as pending, so damage that had LANDED was
    dropped from the split. The distract answer below (stakes hp 10, damage 3) is followed by a later attack whose roll
    line rolled 4; the next decision varies. Only a distract / damage_absorb prompt on that attack, or a swift reaction
    at that attack's own hit_scored / damage_about_to_be_dealt window on that unit, holds its 4 back."""

    UNITS = [
        {"id": "M1", "card": "Griza, Lingering Wound", "mine": True, "hp": 3, "max_hp": 14, "x": -1.1, "z": 5.2},
        {"id": "M6", "card": "Brighthold Custodian", "mine": True, "hp": 8, "max_hp": 8, "x": 0, "z": 5},
        {"id": "E1", "card": "Polinore, Prime Archivist", "mine": False, "hp": 7, "max_hp": 14, "x": 6.8, "z": 12.7},
    ]
    EVENTS = [
        "Blue (enemy) Polinore, Prime Archivist vs Griza, Lingering Wound — d20=12 + acc=4 = 16 vs def=16 → hit, "
        "rolled damage 4",
        "[OPP] action_choose_action -> attack M1 (Griza, Lingering Wound)",
    ]
    RET = [
        {"code": "1", "label": "pass", "kind": "pass"},
        {"code": "2", "label": "cast Retribution", "kind": "swift", "card": "Retribution"},
    ]

    def line(self, ty, stakes, context, hp=3, opts=None):
        from test_griza4_triage import DISTRACT_OPTS, _answer, _p

        st = {"unit": "M1", "hp": 10, "worth": 10, "damage": 3, "attacker": "E1"}
        d = _p(79, "distract", DISTRACT_OPTS, unit="M6", stakes=st, context="target M1, damage 3")
        nxt = _p(80, ty, opts or self.RET, unit=stakes.get("unit"), context=context, stakes=stakes)
        units = [dict(u, hp=hp) if u["id"] == "M1" else u for u in self.UNITS]
        return _answer(d, nxt, units, self.EVENTS, step="2")

    def test_a_post_damage_retribution_window_keeps_the_landed_attack(self):
        # the reviewer's repro: hp 10 -> 3 (3 answered + 4 later); Retribution's damage_suffered window is open on M1
        st = {"unit": "M1", "hp": 3, "post_damage": True, "took": 4, "window": "damage_suffered"}
        self.assertIn("4 from a later attack", self.line("swift_reaction", st, "target M1, took 4"))

    def test_an_attack_declared_window_of_the_next_attack_keeps_it(self):
        # a swift at the NEXT attack's declaration, before its roll: the 4 rolled above has landed
        st = {"unit": "M1", "hp": 3, "window": "attack_declared", "attacker": "E1"}
        self.assertIn("4 from a later attack", self.line("swift_reaction", st, "target M1"))

    def test_a_spells_pre_damage_window_keeps_it(self):
        # a spell's damage_about_to_be_dealt on M1 (no attacker: the stakes name the spell): not that attack's window
        st = {"unit": "M1", "hp": 3, "window": "damage_about_to_be_dealt", "pre_damage": True, "damage": 3,
              "source": "Liastrum Discharge (spell, cast by E2)"}  # fmt: skip
        self.assertIn("4 from a later attack", self.line("swift_reaction", st, "target M1, damage 3"))

    def test_the_attacks_own_hit_window_holds_it_back(self):
        # the swift at the attack's hit_scored window on M1: its 4 has not landed (hp 10 -> 7, the answered 3 only)
        st = {"unit": "M1", "hp": 7, "window": "hit_scored", "pre_damage": True, "damage": 4, "attacker": "E1"}
        self.assertNotIn("later attack", self.line("swift_reaction", st, "target M1, damage 4", hp=7))

    def test_the_attacks_own_damage_window_holds_it_back(self):
        st = {"unit": "M1", "hp": 7, "window": "damage_about_to_be_dealt", "pre_damage": True, "damage": 4,
              "attacker": "E1"}  # fmt: skip
        self.assertNotIn("later attack", self.line("swift_reaction", st, "target M1, damage 4", hp=7))

    def test_an_absorb_prompt_on_that_attack_holds_it_back(self):
        st = {"unit": "M1", "hp": 7, "damage": 4, "attacker": "E1", "absorber": "M6", "window": None}
        opts = [{"code": "1", "label": "absorb"}, {"code": "2", "label": "decline"}]
        self.assertNotIn("later attack", self.line("damage_absorb", st, "target M1, damage 4", hp=7, opts=opts))

    def test_a_pre_damage_window_of_no_attack_keeps_it(self):
        # a damage_about_to_be_dealt window whose stakes name no attacker (and no source): not that attack's window
        st = {"unit": "M1", "hp": 3, "window": "damage_about_to_be_dealt", "pre_damage": True, "damage": 2}
        self.assertIn("4 from a later attack", self.line("swift_reaction", st, "target M1, damage 2"))

    def test_an_absorb_prompt_on_a_spells_damage_keeps_it(self):
        # Protection absorbing a spell's damage on M1 (the stakes name the spell): the attack's 4 has landed
        st = {"unit": "M1", "hp": 3, "damage": 3, "absorber": "M6", "source": "Liastrum Discharge (spell, cast by E2)"}
        opts = [{"code": "1", "label": "absorb"}, {"code": "2", "label": "decline"}]
        self.assertIn("4 from a later attack", self.line("damage_absorb", st, "target M1, damage 3", opts=opts))

    def test_another_prompt_type_naming_the_unit_keeps_it(self):
        # (review P21) a prompt that is no reaction on an attack (a retaliation offer naming M1) holds nothing back
        st = {"unit": "M1", "hp": 3, "attacker": "E1"}
        opts = [{"code": "1", "label": "retaliate"}, {"code": "2", "label": "decline"}]
        self.assertIn("4 from a later attack", self.line("retaliation_offer", st, "target M1", opts=opts))

    def test_a_reaction_prompt_on_another_unit_keeps_it(self):
        # (review P22) a distract prompt on M6's attack: M1's 4 has landed
        from test_griza4_triage import DISTRACT_OPTS

        st = {"unit": "M6", "hp": 8, "damage": 4, "attacker": "E1"}
        self.assertIn("4 from a later attack", self.line("distract", st, "target M6, damage 4", opts=DISTRACT_OPTS))


class TestGap1BangBeforeAnyStopFartherInAStraightLine(Env):
    """Gap 1 (b7p_s6 CMD 101): 'move toward -11.5,13.5!' twice, the '!' written before any stop was shown: M3 (carrier,
    hp 1) walked a 26.4" detour (12.4" in a straight line) round its own units and ended 16.3" from the goal, farther
    than the 12.4" it started at, beside six enemies; the detour, own-blocker and husk-leave stops never showed. Now
    such a step stops ONCE even with '!' and says why; the same step sent again goes."""

    STEP = "move toward -11.5,13.5!"

    def core_at(self):
        k = case("b7p_s6_toward_M3")
        ad = Fake([menu(130, unit="M3"), menu(131, unit="M3", ap=1), menu(132, unit="M3", ap=0)])
        ad.view_data = k["view"]
        ad.query_reply["toward"] = k["toward1"]
        c = Core(ad)
        c.wait_for_turn(1)
        return c, ad

    def test_stopped_once_with_the_reason(self):
        c, ad = self.core_at()
        out = c.act([self.STEP, self.STEP])
        self.assertEqual(ad.answers, [], out)
        self.assertIn("STOPPED at step 1", out)
        self.assertIn('16.3" from the goal in a straight line (now 12.4")', out)
        self.assertIn("no stop was shown for this 'move toward' this round", out)
        self.assertNotIn("written before any stop was shown", out)
        self.assertIn("leaves husk_6's 1\"", out)

    def test_the_second_send_goes(self):
        c, ad = self.core_at()
        c.act([self.STEP])
        out = c.act([self.STEP])
        self.assertNotIn("STOPPED", out)
        self.assertEqual(ad.answers[0][0], 130, out)

    def test_control_a_bang_after_a_stop_was_shown_goes(self):
        c, ad = self.core_at()
        first = c.act(["move toward -11.5,13.5"])
        self.assertIn("STOPPED at step 1", first)
        out = c.act([self.STEP])
        self.assertNotIn("STOPPED", out)
        self.assertEqual(ad.answers[0][0], 130, out)

    def test_control_a_bang_on_a_nearer_landing_goes(self):
        c, ad = self.core_at()
        c.adapter.query_reply["toward"] = case("b7p_s6_toward_M3")["toward2"]  # 16.3" -> 14.3": nearer
        out = c.act([self.STEP])
        self.assertNotIn("STOPPED", out)
        self.assertEqual(len(ad.answers), 1, out)


class TestF3bArcaneDiscountInTheNoRollRead(Env):
    """F3b (b7p_s4 R2): carrier M3 at 2/8 got no no-roll fact: Liastrum Discharge's printed 3 against the enemy's echo 2
    filed it as "later"; E4 then cast it for 2 on Starcast Halls (Arcane: a channel costs 1 less there; the game record's
    decisions show cost 2) and M3 died (-10)."""

    def test_the_discount_an_enemy_can_reach_counts(self):
        k = case("b7p_s4_R2_M3")
        c = core_for(k["view"], k["deck_enemy"])
        c._view_lines(dict(k["view"], terrain=k["terrain"]))  # a full view: its terrain is kept
        L = c._view_lines(k["view"])  # the partial view after it (no terrain field)
        self.assertTrue(
            L["xp:M3"].startswith(
                "M3: no attack reaches it, but Liastrum Discharge (3) could finish it with no roll if cast on Arcane "
                "terrain (E1 can reach Starcast Halls)"
            ),
            L["xp:M3"],
        )
        c.view_now = k["view"]
        risk = c._quiet_no_roll({"round": 2})
        self.assertEqual(risk[0], ("M3",))
        self.assertIn("Liastrum Discharge (3) if cast on Arcane terrain", risk[1])

    def test_control_no_arcane_piece_in_reach_no_fact(self):
        k = case("b7p_s4_R2_M3")
        far = [dict(t, skills=["Boosting"]) for t in k["terrain"]]
        c = core_for(k["view"], k["deck_enemy"])
        c._view_lines(dict(k["view"], terrain=far))
        self.assertNotIn("xp:M3", c._view_lines(k["view"]))

    def test_the_payable_rule(self):
        k = case("b7p_s4_R2_M3")
        v = dict(k["view"], terrain=k["terrain"])
        sr = T.sources(k["deck_enemy"], v)
        self.assertEqual(sr["arcane"], {"unit": "E1", "terrain": "Starcast Halls"})
        for u in v["units"]:
            if not u.get("mine"):
                u["exhausted"] = True
        self.assertIsNone(T.sources(k["deck_enemy"], v)["arcane"])  # nobody left to activate


class TestGap3aNoRollSum(Env):
    """Gap 3a (b7p_s4 R5, s4:1994: "LOW HEALTH: your Seeker M2 at 5/14 ... 2 reachable in its discard: Liastrum Discharge
    x2" with no EXPOSURE tail: no ONE source was lethal; spells took Griza 11 -> 2 that round): the no-roll read sums what
    the enemy's discard reaches (its Legacy's Runefold Acquisition: printed cost + 1) within its echo and one channel per
    activation it has left (rules 7.1), as "up to N", when no source alone is lethal."""

    def test_the_recorded_state_no_sum_reaches_her(self):
        # echo 4 pays one Liastrum Discharge from the discard (3 + 1): 2, +1 Empower Spell once = 3 < 5
        k = case("b7p_s4_R5_M2")
        self.assertEqual(core_for(k["view"], k["deck_enemy"])._no_roll_risks(k["view"]), [])

    def test_two_casts_within_echo_reach_her(self):
        k = case("b7p_s4_R5_M2")
        v = k["view"]
        unit(v, "M2")["hp"] = 4
        v["opp"]["echo"] = 8
        c = core_for(v, k["deck_enemy"])
        L = c._view_lines(v)
        self.assertTrue(
            L["xp:M2"].endswith(
                "; not in the kill %: up to 5 damage (Liastrum Discharge x2 from its discard, its echo 8) could finish "
                "it with no roll"
            ),
            L["xp:M2"],
        )
        c.view_now = v
        self.assertIn("up to 5 damage (Liastrum Discharge x2 from its discard", c._quiet_no_roll({"round": 5})[1])

    def test_one_channel_per_activation_left(self):
        k = case("b7p_s4_R5_M2")
        v = k["view"]
        unit(v, "M2")["hp"] = 4
        v["opp"]["echo"] = 8
        v["opp"]["to_activate"] = 1
        self.assertEqual(core_for(v, k["deck_enemy"])._no_roll_risks(v), [])

    def test_hand_copies_are_not_summed(self):
        # the "still to come" copy (in its deck or hand, unseen) is no part of the sum: the two in its discard (2 + 2,
        # +1 Empower Spell once = 5) do not reach hp 6, and its echo 12 and 4 activations would pay a third (fix round:
        # the old case removed the discard reuse, so a sum counting hand copies could not have shown)
        k = case("b7p_s4_R5_M2")
        v = k["view"]
        unit(v, "M2")["hp"] = 6
        v["opp"]["echo"] = 12
        deck = k["deck_enemy"]
        self.assertEqual([c["left"] for c in deck["cards"] if c["card"] == "Liastrum Discharge"], [1])
        self.assertEqual(core_for(v, deck)._no_roll_risks(v), [])
        unit(v, "M2")["hp"] = 5  # control: the two from its discard
        self.assertIn("up to 5 damage", str(core_for(v, deck)._no_roll_risks(v)))

    def _arcane(self, terrain, echo, hp=5):
        k = case("b7p_s4_R5_M2")
        v = k["view"]
        unit(v, "M2")["hp"] = hp
        v["opp"]["echo"] = echo
        v["terrain"] = terrain
        return v, k["deck_enemy"]

    def test_one_arcane_piece_only_one_unit_reaches_discounts_one_channel(self):
        # (review) the discount is a caster's on the terrain in its own activation, one channel each: only E4 reaches
        # this piece, so one copy at 3 and one at 4 = 7 > echo 6: at most one copy, 2 + 1 = 3 < 5 (was "up to 5")
        v, deck = self._arcane([{"i": 9, "name": "Starcast Halls", "r": 1, "skills": ["Arcane"], "x": 20, "z": 4.8}], 6)
        sr = T.sources(deck, v)
        self.assertEqual(sr["arcane"], {"unit": "E4", "terrain": "Starcast Halls"})
        self.assertEqual(sr["arcane_n"], 1)
        self.assertEqual(core_for(v, deck)._no_roll_risks(v), [])

    def test_two_units_on_arcane_terrain_discount_two_channels(self):
        # the recorded terrain: E3, E4, E6, E7 can each reach a Starcast Halls: two copies at 3 = 6 within echo 6
        k = case("b7p_s4_R5_M2")
        v, deck = self._arcane(k["terrain"], 6)
        self.assertEqual(T.sources(deck, v)["arcane_n"], 4)
        out = core_for(v, deck)._no_roll_risks(v)
        self.assertIn("up to 5 damage (Liastrum Discharge x2 from its discard, its echo 6)", str(out))

    def test_the_active_enemy_units_channel_counts_when_it_has_none_yet(self):
        # one unit still to activate plus the active E3, which has not played a channel this activation: 2 casts
        k = case("b7p_s4_R5_M2")
        v = k["view"]
        unit(v, "M2")["hp"] = 4
        v["opp"]["echo"] = 8
        v["opp"]["to_activate"] = 1
        unit(v, "E3")["active"] = True
        unit(v, "E3")["channel_played"] = False
        self.assertEqual(T.sources(k["deck_enemy"], v)["acts"], 2)
        self.assertIn("up to 5 damage", str(core_for(v, k["deck_enemy"])._no_roll_risks(v)))
        unit(v, "E3")["channel_played"] = True  # its channel spent: one cast left
        self.assertEqual(core_for(v, k["deck_enemy"])._no_roll_risks(v), [])
        del unit(v, "E3")["channel_played"]  # an older game side: not known, not counted
        self.assertEqual(T.sources(k["deck_enemy"], v)["acts"], 1)


class TestF3bSwiftsHaveNoArcaneDiscount(Env):
    """F3b fix round (review P3): Arcane makes a CHANNEL cheaper, never a swift: b7p_s4 R2 (M3 at 2/8, the enemy's echo
    2) with a Retribution (printed 3) still to come stays "costs 3", while Liastrum Discharge (3) is payable on
    Arcane terrain."""

    def test_a_swift_keeps_its_price(self):
        k = case("b7p_s4_R2_M3")
        v = dict(k["view"], terrain=k["terrain"])
        deck = k["deck_enemy"]
        deck["cards"].append({"card": "Retribution", "cost": 3, "left": 1, "n": 1, "type": "swift"})
        nr = T.unit_facts("M3", deck, v)["facts"]["no_roll"]
        self.assertNotIn("Retribution", [s["card"] for s in nr["lethal"]])
        self.assertIn(
            ("Retribution", "costs 3, the enemy has 2 echo"), [(s["card"], s.get("why")) for s in nr["later"]]
        )
        self.assertIn("Liastrum Discharge", [s["card"] for s in nr["lethal"]])


class TestGap11HusksNearestJustOutsideDenyRange(Env):
    """Gap 11 (b7p_s6 s6:2548): "husk_6 ... nearest: you 1" enemy 0.5"; ENEMY CAN CLAIM with E10": the rounded rim hid
    that the nearest own unit stood just outside the 1" deny range; the Lua side now sends the rim to the thousandth
    and the reason (`mine_note`) when that unit denies nothing."""

    def husk(self, **kw):
        return dict(
            {"id": "husk_6", "x": -6.9, "z": 2.3, "enemy_rim": 0.5, "theirs": ["E10"], "key": "husk_6:-E----"}, **kw
        )

    def test_the_hundredths_and_the_reason(self):
        v = case("b7p_s6_R5_M1_gone")["view"]
        v["husks"] = [self.husk(mine_rim=1.04, mine_note='not within 1": denies nothing')]
        L = core_for(v)._view_lines(v)
        self.assertIn('nearest: you 1.04" (not within 1": denies nothing) enemy 0.5"', L["husks"])

    def test_control_no_note_no_change(self):
        v = case("b7p_s6_R5_M1_gone")["view"]
        v["husks"] = [self.husk(mine_rim=2.3)]
        self.assertIn('nearest: you 2.3" enemy 0.5"', core_for(v)._view_lines(v)["husks"])
