"""S300 fix round (planeval10 triage, groups D + E): the connector's Python and guide-text halves.

- item 5: the default Lobotomy order wakes the seat (never declines) when the activating enemy has a spell ability
  Lobotomy can strip while its side can still cast (hand, or a Runefold Legacy), or when damage with no attack roll
  can defeat the seat's Seeker or a relic carrier this round (Orders.quiet_risk); when the enemy's cards are unknown
  it asks.
- item 8: a seat whose lookups are switched OFF (cli refuses `threats` / `combos` for it) is not told to use them.
- items 6 / 7: the Thundersteps combo line gives the two cases; the Mindcage combo line what Single Minded costs.
- handbook additions: Speak no Evil and action abilities, Dual Spell's first channel, the runefold target step, the
  Everkeep order; the Jonru guide's Salvage the Flesh on Necrophage / Graft banishes.
- 3b: a BEST SHOTS / GAINS row that crosses Hazardous terrain or needs the free move first says so.

    python -m unittest scripts.agent_bridge.tests.test_s300_fix_round
"""

from __future__ import annotations

import os
import re
import sys
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import core as C  # noqa: E402
from core import Core, Orders  # noqa: E402
from test_eff import Script, menu  # noqa: E402
from test_s294_info_faults import lobotomy_window  # noqa: E402

SEEKERS = sorted(set(C.SEEKER_CARDS.values()))


def section(path: Path, key: str) -> str:
    for p in re.split(r"(?m)^(?=## )", path.read_text(encoding="utf-8")):
        if p.split("\n", 1)[0].strip().lower() == "## " + key:
            return p
    return ""


# ------------------------------------------------------------------------------------------- item 5: Lobotomy default


class TestItem5LobotomySpellDamage(unittest.TestCase):
    """g019p1: E4 (Conclave Scholar: Empower Spell) activated with Jonru at 5 hp; the default declined Lobotomy
    ("it can attack nothing and has none of Protection, ..."), then Twin Flames + Empower Spell finished Jonru."""

    def orders(self, units=None, opp=None, risk=None):
        o = Orders()
        o.units = units or {}
        if opp is not None:
            o.opp = opp
        if risk is not None:
            o.quiet_risk = lambda d: risk
        return o

    SCHOLAR = {"E4": {"id": "E4", "skills": "Empower Spell, Essence Binder 2", "mine": False}}

    def test_a_spell_booster_with_cards_in_hand_wakes_you(self):
        o = self.orders(self.SCHOLAR, opp={"hand_size": 3})
        self.assertIsNone(o.apply(lobotomy_window({"id": "E4", "can_attack": []})))

    def test_each_spell_skill_wakes_you(self):
        for sk in ("Empower Spell", "Witchcraft", "Dual Spell", "Spell Focus", "Soul Sacrifice"):
            o = self.orders({"E4": {"skills": sk}}, opp={"hand_size": 1})
            self.assertIsNone(o.apply(lobotomy_window({"id": "E4", "can_attack": []})), sk)

    def test_a_runefold_legacy_with_an_empty_hand_wakes_you(self):
        opp = {"hand_size": 0, "legacy": {"card": "Polinore", "skills": [{"name": "Runefold Acquisition"}]}}
        o = self.orders(self.SCHOLAR, opp=opp)
        self.assertIsNone(o.apply(lobotomy_window({"id": "E4", "can_attack": []})))

    def test_unknown_enemy_cards_wake_you(self):
        o = self.orders(self.SCHOLAR)  # no view read yet: the enemy's hand is unknown
        self.assertIsNone(o.apply(lobotomy_window({"id": "E4", "can_attack": []})))

    def test_no_cards_and_no_runefold_declines_and_says_the_spell_skills(self):
        o = self.orders(self.SCHOLAR, opp={"hand_size": 0, "legacy": {"card": "Storm's Eye"}})
        r = o.apply(lobotomy_window({"id": "E4", "can_attack": []}))
        self.assertEqual(r[0], "9")
        self.assertIn("Empower Spell", r[1])
        self.assertIn("no-roll", r[1])

    def test_a_seeker_spell_booster_alone_is_not_a_reason(self):
        # Lobotomy chooses a NON-Seeker enemy: it cannot strip the activating Seeker's Empower Spell
        units = {"E1": {"skills": "Empower Spell, Dual Spell", "seeker": True}}
        o = self.orders(units, opp={"hand_size": 4})
        r = o.apply(lobotomy_window({"id": "E1", "can_attack": [], "seeker": True}))
        self.assertEqual(r[0], "9")

    def test_lethal_no_roll_damage_wakes_you_at_any_enemy_activation(self):
        risk = (("M1",), "M1 (your Seeker, hp 5) can be defeated this round by damage with no attack roll: Twin Flames")
        o = self.orders({"E2": {"skills": "Nimble"}}, opp={"hand_size": 2}, risk=risk)
        d = lobotomy_window({"id": "E2", "can_attack": []})
        self.assertIsNone(o.apply(d))
        # S322 (review): the wake says why (the risk) and what Lobotomy can do about it
        held = o.held.get(d.get("id")) or ""
        self.assertIn("Twin Flames", held)
        self.assertIn("non-Seeker", held)

    def test_syphon_wakes_you(self):
        # S322 (review): Syphon 2, "Whenever you play a spell during this unit's activation, you may discard a card. If
        # you do, reduce the cost of that spell by 2." (data/skill_taxonomy.json): a cast-cost reduction during the
        # unit's activation, as Spell Focus
        o = self.orders({"E4": {"skills": "Syphon 2"}}, opp={"hand_size": 4})
        self.assertIsNone(o.apply(lobotomy_window({"id": "E4", "can_attack": []})))

    def test_a_raising_risk_check_wakes_you(self):
        o = self.orders({"E2": {"skills": "Nimble"}}, opp={"hand_size": 0})

        def boom(d):
            raise RuntimeError("busy")

        o.quiet_risk = boom
        self.assertIsNone(o.apply(lobotomy_window({"id": "E2", "can_attack": []})))

    def test_the_old_quiet_case_still_declines(self):
        o = self.orders({"E2": {"skills": "Nimble"}}, opp={"hand_size": 2}, risk=None)
        o.quiet_risk = lambda d: None
        self.assertEqual(o.apply(lobotomy_window({"id": "E2", "can_attack": []}))[0], "9")

    def test_own_activation_unchanged(self):
        o = self.orders({"E3": {"skills": "Empower Spell"}, "E4": {"skills": ""}}, opp={"hand_size": 3})
        r = o.apply(lobotomy_window({"id": "M1", "own": True, "can_attack": ["E4"]}))
        self.assertEqual(r[0], "9")

    def test_core_hands_the_view_opp_to_the_orders_and_keeps_it_over_set(self):
        ad = Script([menu(1)], {})
        c = Core(ad)
        c.wait_for_turn(1)
        self.assertEqual(c.orders.opp.get("hand_size"), 4)
        c.orders.set("absorb never")
        self.assertEqual(c.orders.opp.get("hand_size"), 4)

    def test_the_handbook_names_the_new_wake(self):
        flat = re.sub(r"\s+", " ", (HERE / "HANDBOOK.md").read_text(encoding="utf-8"))
        part = flat[flat.index("Lobotomy-only") :][:300]
        self.assertIn("spell skill", part)
        self.assertIn("no-roll damage on your Seeker or carrier", part)


# ---------------------------------------------------------------------------------- item 8: the lookups' mentions


class TestItem8LookupsOffForTheSeat(unittest.TestCase):
    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()
        for k in ("AGENT_BRIDGE_LOOKUPS", "AGENT_BRIDGE_COMMUNITY", "AGENT_BRIDGE_GAME_PLAN", "AGENT_BRIDGE_LESSONS"):
            os.environ.pop(k, None)

    def tearDown(self):
        self._env.stop()

    def test_a_seat_with_the_lookups_off_is_not_pointed_at_them(self):
        for k in SEEKERS:
            for community in (None, "general", "seeker"):
                hb = C.handbook_text(k, strategy=False, live=False, lookups=False, community=community)
                self.assertNotIn("`threats", hb, (k, community))
                self.assertNotIn("`combos", hb, (k, community))
                self.assertIn("`odds <attacker> <target> [with <skill>]`, `husks`", hb, (k, community))

    def test_with_the_lookups_on_the_lines_stand_as_written(self):
        raw = (HERE / "HANDBOOK.md").read_text(encoding="utf-8")
        for k in ("griza", "jonru"):
            hb = C.handbook_text(k, strategy=False, live=False, lookups=True)
            self.assertIn(C._drop_live_only(raw, False).rstrip("\n"), hb)
            self.assertIn("`combos sheet` shows it again", hb)

    def test_no_seat_switch_keeps_them_the_commands_stay_open(self):
        # cli.check_request refuses `threats` / `combos` only for a seat whose own switch is off
        hb = C.handbook_text("griza", strategy=False, live=False)
        self.assertIn("`threats [unit]`", hb)
        self.assertIn("`combos sheet`", hb)

    def test_the_community_swaps_still_apply_with_the_lookups_off(self):
        _b, swaps = C.community_parts()
        hb = C.handbook_text("griza", strategy=False, live=False, lookups=False, community="general")
        for old, new in swaps:
            self.assertNotIn(old, hb)
            self.assertIn(new, hb)


# ---------------------------------------------------------------------------------- items 6 / 7: the deck guides


TD_OLD = "a graze becomes a hit, a hit a critical hit: POW 7 + 3"


def td_order(case, line, where):
    case.assertIn("15", line, where)
    case.assertIn("7 + 2 = 9", line, where)
    case.assertIn("no push", line, where)
    case.assertLess(line.index("15"), line.index("push up to the damage dealt"), where)
    case.assertLess(line.index("push up to the damage dealt"), line.index("7 + 2 = 9"), where)


class TestItem6Thundersteps(unittest.TestCase):
    """Card text: "- If it scores a graze, it becomes a hit instead. - If it scores a hit, it becomes a critical hit
    instead. You may push the defender up to X inches ..." (the push in the second bullet: ruling R3.1)."""

    def test_the_community_section_line_gives_both_cases(self):
        s = section(HERE / "DECKS_COMMUNITY.md", "thundersteps")
        self.assertNotIn(TD_OLD, s)
        line = next(x for x in s.splitlines() if "Thunderous Devastation (4) before the charge" in x)
        td_order(self, line, "DECKS_COMMUNITY.md")

    def test_the_tuned_block_gives_both_cases(self):
        # the tuned section's released part is DECKS.md's (test_s323_tuned_guide), whose Combos line (decks.py) gives the
        # two cases. S322 (review): stated once -- the tuned block's line points at it and adds only the How
        s = section(HERE / "DECKS_TUNED.md", "thundersteps")
        head, block = s.split("Signature combos (", 1)
        combos = next(x for x in head.splitlines() if "Thunderous Devastation (4) before the charge" in x)
        td_order(self, combos, "DECKS_TUNED.md")
        line = next(x for x in block.splitlines() if x.startswith("- Thunderous Devastation (4) before"))
        self.assertNotIn("7 + 2 = 9", line)
        self.assertIn("Combos line above", line)
        self.assertIn("How: ", line)
        self.assertLessEqual(len(line) - 2, 600)


class TestItem7Mindcage(unittest.TestCase):
    """Single Minded: "During this unit's activation, it can only perform either move or attack actions."; engine
    Phases.action_gate_refusal refuses a skill under it (so Jonru's Graft); a Graft ally acts in the Graft user's
    activation (decisions.md, Mad Jonru stages 6-8)."""

    def line(self, f):
        s = section(HERE / f, "jonru")
        self.assertIn("Liastrum Mindcage (2) on Experiment 2", s, f)  # test_s323_tuned_guide's pin
        return next(x for x in s.splitlines() if x.startswith("- Under the Mindcage, Experiment 2"))

    def test_both_guides_say_line_of_effect_from_where_it_stands(self):
        for f in ("DECKS_TUNED.md", "DECKS_COMMUNITY.md"):
            line = self.line(f)
            self.assertIn("only where it already has line of effect to a target", line, f)
            self.assertIn("never a move and an attack in one activation", line, f)
            self.assertIn("repositions it", line, f)
            self.assertLessEqual(len(line) - 2, 600, f)

    def test_the_community_guide_names_graft_the_tuned_one_does_not(self):
        # test_s323_tuned_guide keeps "Graft" out of the tuned blocks (an unclear rule there). S322 (review): the
        # community section stacks on the tuned one: the tuned line verbatim, the Graft words a line of their own
        self.assertEqual(self.line("DECKS_COMMUNITY.md"), self.line("DECKS_TUNED.md"))
        s = section(HERE / "DECKS_COMMUNITY.md", "jonru")
        extra = next(x for x in s.splitlines() if "Graft SPD move" in x)
        self.assertIn("Not on Jonru himself: Single Minded turns off his Graft", extra)
        self.assertNotIn("Graft", self.line("DECKS_TUNED.md"))
        self.assertIn("On Jonru it turns off his AP skills", self.line("DECKS_TUNED.md"))

    def test_salvage_on_necrophage_and_graft_banishes(self):
        s = section(HERE / "DECKS_COMMUNITY.md", "jonru")
        self.assertIn("Necrophage and Graft banishes trigger Salvage the Flesh too", s)


# ----------------------------------------------------------------------------------------- handbook one-liners


class TestHandbookAdditions(unittest.TestCase):
    def setUp(self):
        self.hb = re.sub(r"\s+", " ", (HERE / "HANDBOOK.md").read_text(encoding="utf-8"))

    def test_speak_no_evil_stops_action_abilities(self):
        # FAQ (December 2026, magenta): "Action Abilities: An ability that costs AP." Teleport costs 2 AP; Knockback,
        # Pull 0 (lua/cards.lua SKILL_DB)
        self.assertIn("Speak no Evil stops spells and abilities that cost AP (Teleport)", self.hb)

    def test_dual_spell_first_channel_from_hand(self):
        self.assertIn("Dual Spell needs both channels from hand: a Runefold Acquisition cast is neither", self.hb)

    def test_runefold_target_is_its_own_step(self):
        self.assertIn("`runefold <card>` casts any card the runefold pick offers; its target is the next step", self.hb)

    def test_everkeep_order_named_at_the_prompt_line(self):
        i = self.hb.index("Everkeep Reliquary's trade prompt")
        # S333 step 11 (F43): with its command (`act` refuses an order form as a plan step)
        self.assertIn("`orders decline everkeep_reliquary always`", self.hb[i : i + 200])

    def test_the_community_swaps_still_stand_once(self):
        raw = (HERE / "HANDBOOK.md").read_text(encoding="utf-8")
        for old, _new in C.community_parts()[1]:
            self.assertEqual(raw.count(old), 1, old[:60])


# -------------------------------------------------------------------------------------- 3b: shot rows' route words


class TestItem3bRouteWords(unittest.TestCase):
    ROW = {"unit": "M2", "target": "E2", "via": "charge", "kind": "melee", "n": 1, "hit": 95, "kill": 95, "worth": 6}

    def test_hazard_and_dash_said_on_best_shots(self):
        g = dict(self.ROW, hazard={"enter": 3, "stay": 0, "lethal": True}, dash={"x": 1.5, "z": -2})
        s = Core._shot_texts({"shots": [g]})[0]
        self.assertIn("after the free move (Dash) to (1.5,-2)", s)
        self.assertIn("crosses Hazardous 3 (LETHAL to M2)", s)

    def test_gains_row_too(self):
        g = dict(self.ROW, via="move", move_x=11.5, move_z=-1, hazard={"enter": 3, "stay": 3})
        s = Core._gains_line([g], [])
        self.assertIn("crosses Hazardous 3", s)
        self.assertIn("ends in Hazardous (3 if it starts an activation there)", s)
        self.assertNotIn("LETHAL", s)

    def test_a_row_without_them_is_unchanged(self):
        self.assertNotIn("Hazardous", Core._shot_texts({"shots": [dict(self.ROW)]})[0])
        self.assertNotIn("Dash", Core._shot_texts({"shots": [dict(self.ROW)]})[0])


if __name__ == "__main__":
    unittest.main()
