"""Step 12 (community content in the plan, lookups and notes): the notes side.

1. The community condition tags (CONTENT_NOTES.md's meanings), computed by notes_view.community_tags from the seat's
   view, the decision and the enemy's piles; never by live_tags (a seat without the plan mode is unchanged).
2. The community effect tags (mine_lessons.COMMUNITY_EFFECT_TAGS: damage_prevent, hand_discard), outside EFFECT_TAGS
   (effects_for and deck_effect_tags unchanged), read by notes_view.community_effects.
3. The second store (notes_community.json, notes_view.community_snapshot) merged into the pick (notes_view.pick's
   `community`) under the shared limits; nothing of it without `community`.
4. notes_view.community_cond_log: which community condition tags are true at a decision, and which community notes are
   due (the trail-only cond_log row, both seats).

The fixture views are rows copied from recorded agent views (tests/fixtures/recorded_prompts.json.xz, games v43 / v44),
trimmed to the fields the conditions read, then moved or edited per case. S340 (fix round 3, decision 5): the view's
unit rows now carry `base_r` (lua/agent_view.lua, Movement.base_radius_of); `view` stamps each fixture row with its
card's real standee radius (BASE_R: scaleX * 0.4925 of scripts/bot_match/game.lua, the radius the headless world gives
the engine), so every "within 6 in" case is measured rim to rim as the engine measures it.

    python -m unittest tests.test_community_notes   (from scripts/agent_bridge)
"""

from __future__ import annotations

import copy
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import mine_lessons as ML  # noqa: E402
import notes_view as NV  # noqa: E402

COMMUNITY_FILE = HERE / "notes_community.json"


# ------------------------------------------------------------------------------------------------ real view rows
def _u(**kw):
    return kw


# v43 player2, decision 103 (R4 action, Sigrith vs Londriel): the husk_2 claim lists M2 and the Seeker M4
V43_103_UNITS = [
    _u(card="Akhenzan Shieldmage", engaged=False, hp=12, id="E5", max_hp=12, mine=False, rng=8,
       skills="Protection 1, Resistance 1", x=-0.9, z=3.7),
    _u(card="Akhenzan Shieldmage", carrier=True, engaged=False, hp=12, id="E1", max_hp=12, mine=False, rng=8,
       skills="Protection 1, Resistance 1, Regeneration 2", x=-3.6, z=5.1),
    _u(card="Armored Revenant", carrier=True, engaged=False, hp=12, id="M1", max_hp=12, mine=True, rng=0,
       skills="Cleave, Counterattack, Shield Wall 1, Defense 1, Essence Binder 3, Melee Expert 2", x=5.2, z=-0.5),
    _u(card="Armored Revenant", engaged=False, hp=10, id="M2", max_hp=12, mine=True, rng=0,
       skills="Cleave, Counterattack, Shield Wall 1, Defense 1", x=-3.2, z=-5.4),
    _u(active=True, card="Citadel Crossbowman", engaged=False, hp=8, id="M5", max_hp=8, mine=True, rng=8,
       skills="Ranged Expert 2, Reload", x=-2.1, z=-10.3),
    _u(card="Knight of Astaris", engaged=False, hp=10, id="M6", max_hp=12, mine=True, rng=0,
       skills="Protection 1, Shield Wall 1", x=5.2, z=1.7),
    _u(card="Sigrith Andravos", engaged=False, hp=13, id="M4", max_hp=18, mine=True, rng=0, seeker=True,
       skills="Aura of Fortitude, Heal 3, Smite", x=-6.5, z=-5.7),
    _u(card="Virtahn Battlecaster", engaged=False, hp=12, id="E2", max_hp=12, mine=False, rng=0,
       skills="Empower Spell, Spell Strike", x=-6.1, z=1.2),
    _u(card="Warden's Lancer", engaged=False, hp=10, id="E4", max_hp=10, mine=False, rng=0,
       skills="Riposte, Spell Strike", x=1.7, z=1.3),
]  # fmt: skip
V43_103_HUSKS = [
    {"blocked": ["M1 unit already has a relic", "M6 unit too far from husk"], "could": ["E5", "M2", "M6", "E2"],
     "enemy_rim": 0, "id": "husk_1", "key": "husk_1:-EcdD-", "mine": [], "mine_rim": 1.1, "theirs": ["E4"], "x": 3,
     "z": 2},
    {"blocked": [], "could": ["E5", "M5", "E2"], "enemy_rim": 5.8, "id": "husk_2", "key": "husk_2:C-cdDw",
     "mine": ["M2", "M4"], "mine_rim": 0.1, "theirs": [], "x": -5, "z": -6},
    {"by": "you", "by_seat": "player2", "id": "husk_3", "used": True},
    {"by": "enemy", "by_seat": "player1", "id": "husk_4", "used": True},
]  # fmt: skip
SHIELD = {"card": "Shield of Andravos", "cost": 4, "type": "swift",
          "text": "Prevent up to 10 damage that would be dealt to an ally from a single source."}  # fmt: skip

# v43 player2, decision 132 (R5 swift_reaction): E5's attack on M2 (a carrier), Shield of Andravos in hand, echo 7
V43_132_UNITS = [
    _u(active=True, card="Akhenzan Shieldmage", engaged=False, hp=11, id="E5", max_hp=12, mine=False, rng=8,
       skills="Protection 1, Resistance 1", x=-2.2, z=1.4),
    _u(card="Armored Revenant", carrier=True, engaged=False, hp=4, id="M2", max_hp=12, mine=True, rng=0,
       skills="Cleave, Counterattack, Shield Wall 1, Defense 1, Flying, Teleport", x=-3.2, z=-5.4),
    _u(card="Citadel Crossbowman", engaged=False, hp=8, id="M5", max_hp=8, mine=True, rng=8,
       skills="Ranged Expert 2, Reload", x=-2.1, z=-10.3),
    _u(card="Londriel, Spellwarden", engaged=False, hp=16, id="E6", max_hp=16, mine=False, rng=8, seeker=True,
       skills="Riposte, Spell Immunity", x=-2.6, z=4),
    _u(card="Sigrith Andravos", engaged=False, hp=16, id="M4", max_hp=18, mine=True, rng=0, seeker=True,
       skills="Aura of Fortitude, Heal 3, Smite", x=-6.5, z=-5.7),
    _u(card="Valcarist Priest", engaged=False, hp=8, id="E7", max_hp=8, mine=False, rng=6, skills="Heal 2, Pray 3",
       x=0.8, z=5.8),
    _u(card="Warden's Lancer", engaged=True, hp=6, id="E4", max_hp=10, mine=False, rng=0,
       skills="Riposte, Spell Strike", x=1.7, z=1.3),
]  # fmt: skip
V43_132_DECISION = {
    "type": "swift_reaction", "unit": "E5", "round": 5, "status": "decision", "own_activation": False,
    "info": "window: damage_about_to_be_dealt",
    "options": [{"card": "Shield of Andravos", "code": "1", "kind": "swift", "label": "cast Shield of Andravos (4)"},
                {"code": "2", "kind": "decline", "label": "decline"}],
    "stakes": {"attacker": "E5", "attacks_left": 0, "carrier": True, "cost": 5, "damage": 2, "echo": 7, "hp": 4,
               "lethal": False, "mine": True, "pending": 2, "pre_damage": True, "unit": "M2",
               "window": "damage_about_to_be_dealt", "worth": 5},
    "swift_window": {"kind": "damage", "mine": True},
}  # fmt: skip

# v43 player2, decision 154 (R5 action_choose_action): the Seeker M4 offered a charge on E6, landing (-3.9, 2.7)
V43_154_UNITS = [
    _u(card="Armored Revenant", carrier=True, engaged=False, hp=12, id="M1", max_hp=12, mine=True, rng=0,
       skills="Cleave, Counterattack, Shield Wall 1, Defense 1", x=10.7, z=-8.8),
    _u(card="Citadel Crossbowman", engaged=False, hp=8, id="M5", max_hp=8, mine=True, rng=8,
       skills="Ranged Expert 2, Reload", x=1.8, z=-6.1),
    _u(card="Knight of Astaris", engaged=False, hp=10, id="M6", max_hp=12, mine=True, rng=0,
       skills="Protection 1, Shield Wall 1", x=4.1, z=1.3),
    _u(card="Knight of Astaris", engaged=False, hp=10, id="M7", max_hp=12, mine=True, rng=0,
       skills="Protection 1, Shield Wall 1", x=3.1, z=-0.5),
    _u(card="Londriel, Spellwarden", engaged=False, hp=16, id="E6", max_hp=16, mine=False, rng=8, seeker=True,
       skills="Riposte, Spell Immunity", x=-2.6, z=4),
    _u(active=True, card="Sigrith Andravos", engaged=False, hp=16, id="M4", max_hp=18, mine=True, rng=0,
       seeker=True, skills="Aura of Fortitude, Heal 3, Smite", x=-6.5, z=-5.7),
]  # fmt: skip
V43_154_DECISION = {
    "type": "action_choose_action", "unit": "M4", "unit_mine": True, "round": 5, "status": "decision",
    "options": [{"code": "1", "kind": "charge", "label": "charge E6 (flank landing)", "target": "E6", "x": -3.9,
                 "z": 2.7},
                {"code": "2", "kind": "move", "label": "move", "x": -4.6, "z": -1},
                {"code": "6", "kind": "end", "label": "end activation"}],
}  # fmt: skip

# v44 player1, decision 40 (R2 deploy_select, Griza vs In'Gor): In'Gor (E3) on the table, a Cursehost Boar beside it
V44_40_UNITS = [
    _u(card="Cursehost Boar", engaged=False, hp=6, id="E1", max_hp=6, mine=False, rng=0,
       skills="Clumsy, Death Throes 3, Dire 1", x=7.9, z=-4.2),
    _u(card="Disgraced Kinship", carrier=True, engaged=False, hp=10, id="M1", max_hp=10, mine=True, rng=0,
       skills="Onslaught, Flying, Phasing, Essence Binder 3, Melee Expert 2", x=-13.4, z=10.3),
    _u(card="Griza, Lingering Wound", carrier=True, engaged=False, hp=19, id="M3", max_hp=19, mine=True, rng=0,
       seeker=True, skills="Soul Sacrifice, Spirit Master, Regeneration 3, Max Health 5", x=-7.1, z=1.9),
    _u(card="In'Gor, the Spiritbound", engaged=False, hp=16, id="E3", max_hp=16, mine=False, rng=6, seeker=True,
       skills="Death's Whisper, Essence Binder 3, Regeneration 2", x=7.2, z=-2.5),
    _u(card="Soulwhisperer", carrier=True, engaged=False, hp=10, id="E2", max_hp=10, mine=False, rng=15,
       skills="Curse 3, Essence Binder 3, Pinpoint, Ranged Expert 2, Range 3", x=14.1, z=-10.1),
    _u(card="Tragedy of Greed", engaged=False, hp=8, id="M2", max_hp=8, mine=True, rng=0, skills="Jinx", x=-8.8,
       z=12.8),
]  # fmt: skip
V44_40_DECISION = {
    "type": "deploy_select", "round": 2, "status": "decision",
    "options": [{"card": "Brighthold Custodian", "code": "1", "kind": "answer", "label": "stage Brighthold Custodian"},
                {"code": "2", "kind": "answer", "label": "done staging"}],
}  # fmt: skip


# S340: each card's standee base radius (inches, to 0.01) as the engine reads it in the headless world
# (Game.base_radius_of: the seeker boxes' Models scaleX * 0.4925)
BASE_R = {
    "Akhenzan Shieldmage": 0.89, "Armored Revenant": 0.89, "Citadel Crossbowman": 0.59, "Knight of Astaris": 0.59,
    "Sigrith Andravos": 0.89, "Virtahn Battlecaster": 0.89, "Warden's Lancer": 0.89, "Londriel, Spellwarden": 0.89,
    "Valcarist Priest": 0.59, "Cursehost Boar": 0.59, "Disgraced Kinship": 1.18, "Griza, Lingering Wound": 0.89,
    "In'Gor, the Spiritbound": 0.89, "Soulwhisperer": 0.59, "Tragedy of Greed": 0.59,
}  # fmt: skip


def view(units, husks=(), rnd=5, phase="action", hand=(), echo=7):
    rows = copy.deepcopy(list(units))
    for u in rows:
        if u.get("card") in BASE_R and "base_r" not in u:
            u["base_r"] = BASE_R[u["card"]]
    return {
        "round": rnd,
        "phase": phase,
        "me": {"echo": echo, "hand": [dict(c) for c in hand], "seeker": None},
        "opp": {},
        "units": rows,
        "husks": copy.deepcopy(list(husks)),
        "race": {"me": {"carriers": []}, "opp": {"carriers": []}},
    }


def row(v, uid):
    return next(u for u in v["units"] if u["id"] == uid)


def drop(v, uid):
    v["units"] = [u for u in v["units"] if u["id"] != uid]
    return v


def tags(v, d=None, piles=None):
    return NV.community_tags(v, d, piles)


# ------------------------------------------------------------------------------------------------ 1. the words
class TestKnown(unittest.TestCase):
    PLAIN = (
        "enemy_seeker_unengaged",
        "swift_vs_small",
        "charge_lands_alone",
        "own_seeker_can_claim",
        "own_seeker_undeployed",
        "small_hand_answer_payable",
    )

    def test_known_and_worded(self):
        for t in self.PLAIN + ("enemy_key_unsupported:6", "enemy_key_unsupported:7", "enemy_key_alone:7",
                               "enemy_key_alone:10"):  # fmt: skip
            self.assertTrue(NV.cond_known(t), t)
            self.assertNotEqual(NV.cond_text(t), t, t)
        self.assertIn("7", NV.cond_text("enemy_key_unsupported:7"))
        self.assertIn("7", NV.cond_text("enemy_key_alone:7"))
        self.assertIn("reach", NV.cond_text("enemy_key_unsupported:6"))
        self.assertNotIn("reach", NV.cond_text("enemy_key_alone:7"))
        # fix round 3 (R9, decision 3): no `enemy_left:` of a community effect tag (it read the treated seat's cached
        # `deck enemy` answer); the prevention is the enemy's STARTING list, `keys.effects` enemy:damage_prevent
        for t in ("enemy_key_unsupported", "enemy_key_unsupported:0", "enemy_key_unsupported:x",
                  f"enemy_key_unsupported:{NV.COST_TOP + 1}", "enemy_key_alone", "enemy_key_alone:0",
                  f"enemy_key_alone:{NV.COST_TOP + 1}", "enemy_hit_alive_in_reach", "enemy_left:swarm",
                  "enemy_left:damage_prevent", "enemy_left:hand_discard"):  # fmt: skip
            self.assertFalse(NV.cond_known(t), t)
        # the existing kinds are as before
        self.assertTrue(NV.cond_known("enemy_left:spell_cancel"))

    def test_live_tags_never_makes_them(self):
        # a seat without the plan mode: the existing tags only (its replies and trail rows unchanged)
        v = view(V43_154_UNITS)
        live = NV.live_tags(v, V43_154_DECISION, {"enemy_left": {"Shield of Andravos": 1}})
        self.assertIn("charge_lands_alone", NV.community_tags(v, V43_154_DECISION))
        for t in live:
            self.assertNotIn(t.split(":", 1)[0], NV.COMMUNITY_WHEN_TEXT, t)
            self.assertFalse(t.startswith("enemy_key_unsupported"), t)
        self.assertNotIn("enemy_left:damage_prevent", live)
        self.assertNotIn("charge_lands_alone", live)


# ------------------------------------------------------------------------------------------------ 2. the tags
class TestEnemySeekerUnengaged(unittest.TestCase):
    def test_truth_table(self):
        base = view(V44_40_UNITS, rnd=2, phase="deploy")
        self.assertNotIn("enemy_seeker_unengaged", tags(base, V44_40_DECISION))  # the Boar 1.8 in from In'Gor
        alone = drop(copy.deepcopy(base), "E1")
        self.assertIn("enemy_seeker_unengaged", tags(alone, V44_40_DECISION))
        engaged = copy.deepcopy(alone)
        row(engaged, "E3")["engaged"] = True
        self.assertNotIn("enemy_seeker_unengaged", tags(engaged, V44_40_DECISION))
        # S340: the 6 in line, rim to rim (In'Gor 0.89 + the Boar 0.59: centres 7.48 apart)
        for dz, want in ((5.9, False), (7.4, False), (7.6, True)):
            v = copy.deepcopy(base)
            row(v, "E1").update(x=7.2, z=-2.5 + dz)
            self.assertEqual("enemy_seeker_unengaged" in tags(v), want, dz)
        # each unit's own radius: a bigger base on the Boar reaches In'Gor again
        v = copy.deepcopy(base)
        row(v, "E1").update(x=7.2, z=-2.5 + 7.6, base_r=1.2)
        self.assertNotIn("enemy_seeker_unengaged", tags(v))
        # a row with no radius (an older view): the engine's 0.75 in fallback (0.89 + 0.75: 7.6 apart is 5.96 rim)
        v = copy.deepcopy(base)
        row(v, "E1").update(x=7.2, z=-2.5 + 7.6)
        row(v, "E1").pop("base_r")
        self.assertNotIn("enemy_seeker_unengaged", tags(v))
        row(v, "E1").update(z=-2.5 + 7.7)
        self.assertIn("enemy_seeker_unengaged", tags(v))
        # an own unit near does not support it; a defeated (wail) or 0-health enemy does not either
        v = copy.deepcopy(alone)
        row(v, "M2").update(x=8.0, z=-2.5)
        self.assertIn("enemy_seeker_unengaged", tags(v))
        for k, val in (("hp", 0), ("wail", "pending")):
            v = copy.deepcopy(base)
            row(v, "E1")[k] = val
            self.assertIn("enemy_seeker_unengaged", tags(v), k)
        # the own Seeker alone is not the enemy's
        self.assertNotIn("enemy_seeker_unengaged", tags(drop(copy.deepcopy(base), "E3")))


def _keyed(t, kind):
    return sorted(x for x in t if x.startswith(kind + ":"))


class TestEnemyKeyAlone(unittest.TestCase):
    """fix round 3 (decision 4): `enemy_key_alone:N` is the deploy-time tag (Nar'Tak's guide): an enemy Seeker (at
    every N) or an enemy unit costing N or more with no other enemy unit within 6 in, rim to rim; no reach term."""

    def test_seeker_and_cost(self):
        base = view(V44_40_UNITS, rnd=2, phase="deploy")
        t = tags(base, V44_40_DECISION)
        # Soulwhisperer (cost 7) stands 7.4 in rim to rim from the Boar: alone; In'Gor has the Boar beside it
        self.assertIn("enemy_key_alone:7", t)
        self.assertIn("enemy_key_alone:6", t)
        self.assertNotIn("enemy_key_alone:8", t)
        # In'Gor alone: a Seeker counts whatever the cost
        v = drop(drop(copy.deepcopy(base), "E1"), "E2")
        self.assertIn("enemy_key_alone:10", tags(v))
        # nothing alone: no tag
        v = drop(copy.deepcopy(base), "E2")
        self.assertEqual(_keyed(tags(v), "enemy_key_alone"), [])
        # a cheap unit alone (the Boar, cost 2) is not a key unit at 6
        v = drop(drop(copy.deepcopy(base), "E3"), "E2")
        t = tags(v)
        self.assertNotIn("enemy_key_alone:6", t)
        self.assertIn("enemy_key_alone:2", t)
        self.assertNotIn("enemy_key_alone:3", t)
        # rim to rim: the Soulwhisperer (0.59) and the Boar (0.59), centres 7.18 apart, are 6.0 apart: neither alone
        v = drop(copy.deepcopy(base), "E3")
        row(v, "E2").update(x=7.9 + 7.18, z=-4.2)
        self.assertEqual(_keyed(tags(v), "enemy_key_alone"), [])
        row(v, "E2").update(x=7.9 + 7.1805)  # 6.0005 in: inside the engine's 0.001 in of float jitter
        self.assertEqual(_keyed(tags(v), "enemy_key_alone"), [])
        row(v, "E2").update(x=7.9 + 7.3)
        self.assertEqual(_keyed(tags(v), "enemy_key_alone"), [f"enemy_key_alone:{k}" for k in range(1, 8)])
        # no reach term: none of this needs a decision
        self.assertEqual(_keyed(tags(base), "enemy_key_alone"), _keyed(tags(base, V44_40_DECISION), "enemy_key_alone"))

    def test_own_units_do_not_count(self):
        v = view(V44_40_UNITS, rnd=2, phase="deploy")
        for u in v["units"]:
            u["mine"] = True
        self.assertEqual(_keyed(tags(v), "enemy_key_alone"), [])


# v43 player2 R4 (V43_103): the Crossbowman M5 acting; the Battlecaster E2 (cost 6) moved off its side, as a real
# action_choose_action menu offers it: attack / charge options name their `target`; the view's `active.reach` rows
REACH_D = {
    "type": "action_choose_action", "unit": "M5", "unit_mine": True, "round": 4, "status": "decision",
    "options": [{"ap": 1, "code": "1", "kind": "attack", "label": "attack E2 (Virtahn Battlecaster) ranged",
                 "target": "E2"},
                {"ap": 0, "code": "2", "kind": "move", "label": "move", "x": -2.1, "z": -6.0},
                {"ap": 0, "code": "7", "kind": "end", "label": "end activation"}],
}  # fmt: skip


class TestEnemyKeyUnsupported(unittest.TestCase):
    """fix round 3 (R11, decision 4): `enemy_key_unsupported:N` is an enemy NON-Seeker unit costing N or more, with no
    other enemy unit within 6 in (rim to rim), that the acting unit of yours can reach THIS activation: a `target` of
    the decision's attack / charge options (or of a spell's target options), or an `active.reach` row of the acting
    unit that attacks now or charges."""

    def setUp(self):
        self.v = view(V43_103_UNITS, V43_103_HUSKS, rnd=4)
        row(self.v, "E2").update(x=-8.0, z=-14.0)  # 13+ in from E1 / E5 / E4

    def test_attack_target(self):
        t = tags(self.v, REACH_D)
        self.assertIn("enemy_key_unsupported:6", t)
        self.assertNotIn("enemy_key_unsupported:7", t)

    def test_charge_target_and_reach_rows(self):
        d = dict(REACH_D, options=[{"ap": 2, "code": "1", "kind": "charge", "label": "charge E2", "target": "E2",
                                    "x": -7.0, "z": -12.5}, REACH_D["options"][2]])  # fmt: skip
        self.assertIn("enemy_key_unsupported:6", tags(self.v, d))
        no_opt = dict(REACH_D, options=[REACH_D["options"][2]])
        for r, want in (({"id": "E2", "now": "ranged", "rim": 4.1}, True), ({"charge": True, "id": "E2", "rim": 7.0},
                        True), ({"id": "E2", "rim": 9.0, "threatens": True, "why": "out of range"}, False)):  # fmt: skip
            v = copy.deepcopy(self.v)
            v["active"] = {"ap": 2, "id": "M5", "reach": [r], "spd": 6}
            self.assertEqual("enemy_key_unsupported:6" in tags(v, no_opt), want, r)
        # another unit's reach rows (not the acting unit's) do not count
        v = copy.deepcopy(self.v)
        v["active"] = {"ap": 2, "id": "M2", "reach": [{"id": "E2", "now": "melee", "rim": 0.5}], "spd": 5}
        self.assertNotIn("enemy_key_unsupported:6", tags(v, no_opt))

    def test_spell_target(self):
        d = {"type": "action_select_spell_target", "unit": "M5", "round": 4, "status": "decision",
             "options": [{"code": "1", "kind": "target", "label": "target E2 (Virtahn Battlecaster)", "target": "E2"}]}  # fmt: skip
        self.assertIn("enemy_key_unsupported:6", tags(self.v, d))

    def test_false(self):
        cases = []
        cases.append(("no decision", self.v, None))
        cases.append(("not a target", self.v, dict(REACH_D, options=REACH_D["options"][1:])))
        # a skill option naming it is not an attack / charge / spell
        sk = {"ap": 1, "code": "6", "kind": "skill", "label": "skill Smite", "skill": "Smite", "target": "E2"}
        cases.append(("skill target", self.v, dict(REACH_D, options=[sk])))
        v = copy.deepcopy(self.v)
        row(v, "E5").update(x=-8.0, z=-7.5)  # 6.5 in centre to centre: 4.7 rim to rim
        cases.append(("supported", v, REACH_D))
        v = copy.deepcopy(self.v)
        row(v, "E2")["seeker"] = True
        cases.append(("a Seeker", v, REACH_D))
        cases.append(("an enemy acting", self.v, dict(REACH_D, unit="E4", unit_mine=False)))
        v = copy.deepcopy(self.v)
        row(v, "E2")["hp"] = 0
        cases.append(("defeated", v, REACH_D))
        for why, v, d in cases:
            self.assertEqual(_keyed(tags(v, d), "enemy_key_unsupported"), [], why)

    def test_the_seeker_reached(self):
        # the recorded charge on Londriel (V43_154): a Seeker is never `unsupported`, yet `alone` at every N
        t = tags(view(V43_154_UNITS), V43_154_DECISION)
        self.assertEqual(_keyed(t, "enemy_key_unsupported"), [])
        self.assertIn("enemy_key_alone:10", t)


class TestOwnSeekerUndeployed(unittest.TestCase):
    def test_truth_table(self):
        v = view(V44_40_UNITS, rnd=2, phase="deploy")
        self.assertNotIn("own_seeker_undeployed", tags(v, V44_40_DECISION))
        self.assertIn("own_seeker_undeployed", tags(drop(copy.deepcopy(v), "M3"), V44_40_DECISION))
        # the enemy Seeker off the table says nothing about the own one
        self.assertNotIn("own_seeker_undeployed", tags(drop(copy.deepcopy(v), "E3")))
        # setup: no units at all
        self.assertIn("own_seeker_undeployed", tags(view([], rnd=1, phase="setup")))


class TestOwnSeekerCanClaim(unittest.TestCase):
    def setUp(self):
        self.v = view(V43_103_UNITS, V43_103_HUSKS, rnd=4, hand=[SHIELD], echo=8)
        self.d = {"type": "action_choose_action", "unit": "M4", "unit_mine": True, "round": 4, "options": []}

    def test_true(self):
        self.assertIn("own_seeker_can_claim", tags(self.v, self.d))
        # by `could_mine` (claim reach after moves) too
        h = self.v["husks"][1]
        h["mine"], h["could_mine"] = [], ["M2", "M4"]
        self.assertIn("own_seeker_can_claim", tags(self.v, self.d))

    def test_false(self):
        cases = []
        d = dict(self.d, unit="M5")  # the acting unit is not the Seeker
        cases.append(("not the seeker", self.v, d))
        v = copy.deepcopy(self.v)
        v["husks"][1]["mine"] = ["M4"]  # no other claimer
        cases.append(("alone", v, self.d))
        v = copy.deepcopy(self.v)
        row(v, "M4")["carrier"] = True
        cases.append(("seeker carries", v, self.d))
        v = copy.deepcopy(self.v)
        row(v, "M2")["carrier"] = True
        cases.append(("other carries", v, self.d))
        v = copy.deepcopy(self.v)
        row(v, "M2")["skills"] = "Clumsy, Cleave"
        cases.append(("other clumsy", v, self.d))
        v = copy.deepcopy(self.v)
        v["husks"][1]["used"] = True
        cases.append(("husk used", v, self.d))
        v = copy.deepcopy(self.v)
        v["husks"][1]["mine"] = ["E2", "M4"]  # the other claimer is the enemy's
        cases.append(("enemy other", v, self.d))
        v = copy.deepcopy(self.v)
        v["husks"][1]["mine"], v["husks"][0]["mine"] = ["M4"], ["M2"]  # the other one is at another husk
        cases.append(("other husk", v, self.d))
        for why, v, d in cases:
            self.assertNotIn("own_seeker_can_claim", tags(v, d), why)

    def test_active_unit_without_decision_unit(self):
        v = copy.deepcopy(self.v)
        row(v, "M5").pop("active")
        row(v, "M4")["active"] = True
        self.assertIn("own_seeker_can_claim", tags(v, {"type": "action_choose_action", "options": []}))
        self.assertNotIn("own_seeker_can_claim", tags(self.v, {"type": "action_choose_action", "options": []}))


class TestChargeLandsAlone(unittest.TestCase):
    def test_truth_table(self):
        v = view(V43_154_UNITS)
        d = V43_154_DECISION
        self.assertIn("charge_lands_alone", tags(v, d))  # M7 7.7 in, M6 8.1 in from the landing (centres)
        # S340: rim to rim, the charger's own base at the landing (Sigrith 0.89) and M7's (0.59): centres 7.48 apart
        for dx, want in ((5.9, False), (7.4, False), (7.6, True)):
            w = copy.deepcopy(v)
            row(w, "M7").update(x=-3.9 + dx, z=2.7)
            self.assertEqual("charge_lands_alone" in tags(w, d), want, dx)
        # a bigger charger: its base at the landing reaches M7 again
        w = copy.deepcopy(v)
        row(w, "M7").update(x=-3.9 + 7.6, z=2.7)
        row(w, "M4")["base_r"] = 1.2
        self.assertNotIn("charge_lands_alone", tags(w, d))
        # an enemy near the landing does not count; the acting unit itself does not count
        w = copy.deepcopy(v)
        row(w, "M4").update(x=-3.0, z=2.0)
        self.assertIn("charge_lands_alone", tags(w, d))
        # no charge offered
        nd = dict(d, options=[o for o in d["options"] if o["kind"] != "charge"])
        self.assertNotIn("charge_lands_alone", tags(v, nd))
        self.assertNotIn("charge_lands_alone", tags(v))
        # one of two charges alone is enough; both supported: no
        two = dict(d, options=[*d["options"], {"code": "9", "kind": "charge", "target": "E6", "x": 3.5, "z": 0.5}])
        self.assertIn("charge_lands_alone", tags(v, two))
        w = copy.deepcopy(v)
        row(w, "M5").update(x=-3.0, z=3.5)
        self.assertNotIn("charge_lands_alone", tags(w, two))
        # an enemy unit acting (a reaction menu): not yours
        self.assertNotIn("charge_lands_alone", tags(v, dict(d, unit="E6", unit_mine=False)))


WARD = {"card": "Neutralizing Ward", "cost": 3, "type": "swift",
        "text": "As a channel is played, cancel it before resolving its effects."}  # fmt: skip
DECLINE = {"code": "9", "kind": "decline", "label": "decline"}
SHIELD_OPT = V43_132_DECISION["options"][0]


def offering(d, card):
    """d with its swift option for `card` (the real option's shape), then decline."""
    return dict(d, options=[{"card": card, "code": "1", "kind": "swift", "label": f"cast {card} (3)", "text": "..."},
                            DECLINE])  # fmt: skip


def spell_window(unit, spell, ty, cost):
    """A swift_reaction at a spell-played window (lua/agent_view.lua prompt_info's lines joined by ". "), Neutralizing
    Ward offered."""
    return offering(
        {"type": "swift_reaction", "unit": unit, "round": 5, "status": "decision", "own_activation": False,
         "info": f'THE ENEMY IS CASTING {spell} ({ty}, {cost}); its targets are not shown in this window: "...". '
                 "window: spell played",
         "swift_window": {"kind": "spell"}},
        "Neutralizing Ward",
    )  # fmt: skip


class TestSwiftVsSmall(unittest.TestCase):
    def setUp(self):
        self.v = view(V43_132_UNITS, hand=[SHIELD], echo=7)
        # the same window, opened by the Valcarist Priest (cost 4) on the Crossbowman (no relic, not the Seeker)
        st = dict(V43_132_DECISION["stakes"], attacker="E7", unit="M5", carrier=None, cost=4, worth=4)
        self.d = dict(V43_132_DECISION, unit="E7", stakes=st)

    def test_recorded_window_is_not_small(self):
        # E5 (Akhenzan Shieldmage, cost 7) on M2, a relic carrier
        self.assertNotIn("swift_vs_small", tags(self.v, V43_132_DECISION))

    def test_true(self):
        self.assertIn("swift_vs_small", tags(self.v, self.d))
        # a counter instead of a prevention (offered as such); the proactive window too
        v = view(V43_132_UNITS, hand=[WARD])
        self.assertIn("swift_vs_small", tags(v, offering(self.d, "Neutralizing Ward")))
        self.assertIn("swift_vs_small", tags(self.v, dict(self.d, type="proactive_swift_window")))
        # no target named: allowed
        self.assertIn("swift_vs_small", tags(self.v, dict(self.d, stakes=None)))
        # an activation window: stakes.unit is the ACTIVATING enemy (not a target), never "yours"
        act = dict(self.d, info="window: enemy activation start",
                   stakes={"cost": 4, "echo": 7, "hp": 8, "lethal": False, "mine": False, "unit": "E7",
                           "window": "enemy_activation_start", "worth": 4},
                   swift_window={"activating": "E7", "kind": "activation"})  # fmt: skip
        self.assertIn("swift_vs_small", tags(self.v, act))

    def test_answer_must_be_offered(self):
        # R10: held and payable, but this window does not offer it (only a decline, or another swift): no
        self.assertNotIn("swift_vs_small", tags(self.v, dict(self.d, options=[DECLINE])))
        other = dict(self.d, options=[{"card": "Rush of Salvation", "code": "1", "kind": "swift",
                                       "label": "cast Rush of Salvation (3)", "text": "..."}, DECLINE])  # fmt: skip
        self.assertNotIn("swift_vs_small", tags(self.v, other))
        # the card named by a non-swift option does not count either
        self.assertNotIn("swift_vs_small", tags(self.v, dict(self.d, options=[dict(SHIELD_OPT, kind="discard"),
                                                                               DECLINE])))  # fmt: skip
        # two answers held, the offered one counts
        v = view(V43_132_UNITS, hand=[SHIELD, WARD], echo=7)
        self.assertIn("swift_vs_small", tags(v, offering(self.d, "Neutralizing Ward")))

    def test_spell_window_reads_the_spell(self):
        # R41: in a spell-played window the threat is the spell being cast (its cost), not the active unit's
        v = view(V43_132_UNITS, hand=[WARD], echo=7)
        small = spell_window("E5", "Healing Light", "channel", 2)  # the actor E5 costs 7: the spell is what counts
        self.assertIn("swift_vs_small", tags(v, small))
        big = spell_window("E7", "Entrap the Mind", "channel", 6)  # the actor E7 costs 4
        self.assertNotIn("swift_vs_small", tags(v, big))
        # the seat's OWN spell being countered is no enemy threat; an unnamed spell is not judged
        mine = dict(small, info=small["info"].replace("THE ENEMY IS CASTING", "YOU ARE CASTING"))
        self.assertNotIn("swift_vs_small", tags(v, mine))
        self.assertNotIn("swift_vs_small", tags(v, dict(small, info="window: spell played")))

    def test_false(self):
        lancer = dict(self.d, unit="E4", stakes=dict(self.d["stakes"], attacker="E4"))  # cost 5
        seeker = dict(self.d, stakes=dict(self.d["stakes"], unit="M4", seeker=True))
        carrier = dict(self.d, stakes=dict(self.d["stakes"], unit="M2"))  # its row is a carrier
        own_act = dict(self.d, unit="M5")
        enemy_seeker = dict(self.d, unit="E6")
        menu = dict(self.d, type="action_choose_action")
        # stakes naming the Seeker whose row the view does not list; a Seeker row whatever its card's cost; an answer
        # that is not a swift (no channel in the card data cancels or prevents: the view row's type is what is read)
        seeker_off = dict(self.d, stakes=dict(self.d["stakes"], unit="M9", seeker=True))
        v_seek = copy.deepcopy(self.v)
        row(v_seek, "E7")["seeker"] = True
        chan = view(V43_132_UNITS, hand=[dict(WARD, type="channel")])
        cases = [("seeker by stakes", self.v, seeker_off), ("seeker row", v_seek, self.d),
                 ("channel", chan, offering(self.d, "Neutralizing Ward")),
                 ("cost 5", self.v, lancer), ("seeker target", self.v, seeker), ("carrier target", self.v, carrier),
                 ("own unit", self.v, own_act), ("enemy seeker", self.v, enemy_seeker), ("not a swift", self.v, menu),
                 ("no answer", view(V43_132_UNITS, hand=[], echo=7), self.d),
                 ("unpaid", view(V43_132_UNITS, hand=[SHIELD], echo=3), self.d),
                 ("not an answer", view(V43_132_UNITS, hand=[{"card": "Rush of Salvation", "cost": 3,
                                                              "type": "swift", "text": "..."}]),
                  offering(self.d, "Rush of Salvation"))]  # fmt: skip
        for why, v, d in cases:
            self.assertNotIn("swift_vs_small", tags(v, d), why)


class TestSmallHandAnswer(unittest.TestCase):
    def test_truth_table(self):
        t = "small_hand_answer_payable"
        self.assertIn(t, tags(view(V43_132_UNITS, hand=[SHIELD], echo=7)))
        rush = {"card": "Rush of Salvation", "cost": 3, "type": "swift", "text": "..."}
        ward = {"card": "Neutralizing Ward", "cost": 3, "type": "swift", "text": "..."}
        self.assertIn(t, tags(view(V43_132_UNITS, hand=[rush, ward], echo=3)))
        self.assertNotIn(t, tags(view(V43_132_UNITS, hand=[rush, ward, SHIELD], echo=7)))  # 3 cards
        self.assertNotIn(t, tags(view(V43_132_UNITS, hand=[SHIELD], echo=3)))  # not payable
        self.assertNotIn(t, tags(view(V43_132_UNITS, hand=[rush], echo=7)))  # no answer
        self.assertNotIn(t, tags(view(V43_132_UNITS, hand=[], echo=7)))


class TestNoPiles(unittest.TestCase):
    def test_piles_make_no_community_tag(self):
        # fix round 3 (R9, decision 3): the piles are the cached `deck enemy` answer only the treated seat's lookups
        # fill; no community tag reads them (the prevention is the enemy's starting list: keys.effects)
        v = view(V43_132_UNITS, hand=[SHIELD], echo=7)
        piles = {"enemy_left": {"Shield of Andravos": 1, "Drown in Oblivion": 1, "Neutralizing Ward": 2},
                 "enemy_discard": ["Ward of Valcaris"]}  # fmt: skip
        self.assertEqual(tags(v, V43_132_DECISION, piles), tags(v, V43_132_DECISION))
        self.assertFalse([t for t in tags(v, V43_132_DECISION, piles) if t.startswith("enemy_")])

    def test_bad_rows_never_raise(self):
        bad = {"round": "x", "me": {"hand": [{"card": 5}], "echo": None}, "units": [{"id": "E1", "x": "a"}, 7],
               "husks": [None, {"mine": "M1"}]}  # fmt: skip
        self.assertIsInstance(NV.community_tags(bad, {"type": "swift_reaction", "unit": "E1", "options": 3}), set)
        self.assertEqual(NV.community_tags(None), set())


# ------------------------------------------------------------------------------------------------ 3. effect tags
class TestEffectTags(unittest.TestCase):
    def test_exact_cards(self):
        d = ML.load_card_data()
        got = {t: set() for t in ML.COMMUNITY_EFFECT_TAGS}
        for name in d["cards"]:
            for t in ML.community_deck_tags([name], d["cards"], d["skills"]):
                got[t].add(name)
        self.assertEqual(
            got["damage_prevent"],
            {"Andravon", "Ward of Valcaris", "Shield of Andravos", "Price of Devotion", "Resonant Guard"},
        )
        # fix round 3 (R18, decision 7): only discards the discarding player does not choose, as printed: a random
        # card (Drown in Oblivion) or one the opponent chooses (Demand Confession, Whispers from the Epitaph). Not
        # Enforce Balance ("must discard one card at a time": the text names no chooser) and, until the owner answers
        # the rules question, not Jinx ("each opponent discards a card": Tragedy of Greed, Masarin Deathsinger)
        self.assertEqual(got["hand_discard"], {"Drown in Oblivion", "Demand Confession", "Whispers from the Epitaph"})

    def test_hand_discard_in_box_decks(self):
        # of the twelve box lists only Jonru's (Whispers from the Epitaph) holds it now; the others (Griza's Jinx,
        # Sigrith's Enforce Balance) no longer do
        tags_ = json.loads((HERE.parents[1] / "data" / "card_effect_tags.json").read_text(encoding="utf-8"))["decks"]
        have = sorted(k for k, dk in tags_.items() if "enemy:hand_discard" in NV.community_effects(None, dk))
        self.assertEqual(have, ["jonru"])

    def test_legacy_prevention_from_the_starting_list(self):
        # R9 (decision 3): Sigrith's Legacy Andravon prevents damage from the starting list on, Ward and Shield or not
        d = ML.load_card_data()
        self.assertEqual(d["cards"]["Andravon"]["card_type"], "legacy")
        sigrith = json.loads((HERE.parents[1] / "data" / "card_effect_tags.json").read_text(encoding="utf-8"))["decks"][
            "sigrith"
        ]
        bare = {k: v for k, v in sigrith.items() if k not in ("Ward of Valcaris", "Shield of Andravos", "Andravon")}
        self.assertNotIn("enemy:damage_prevent", NV.community_effects(None, bare))
        self.assertIn("enemy:damage_prevent", NV.community_effects(None, bare, (), ("Sigrith Andravos", "Andravon")))
        self.assertIn("enemy:damage_prevent", NV.community_effects(None, sigrith))

    def test_outside_effect_tags(self):
        self.assertFalse(set(ML.COMMUNITY_EFFECT_TAGS) & set(ML.EFFECT_TAGS))
        d = ML.load_card_data()
        deck = {"Shield of Andravos": 2, "Tragedy of Greed": 3}
        self.assertEqual(ML.deck_effect_tags(deck, d["cards"], d["skills"]), [])
        self.assertFalse([x for x in NV.effects_for(deck, deck) if "damage_prevent" in x or "hand_discard" in x])
        self.assertEqual(
            NV.community_effects({"Shield of Andravos": 2}, {"Drown in Oblivion": 3, "Rush of Salvation": 0}),
            ["own:damage_prevent", "enemy:hand_discard"],
        )
        self.assertEqual(NV.community_effects(None, {"Rush of Salvation": 2}, (), ("Griza, Lingering Wound",)), [])
        self.assertEqual(NV.community_effects(None, None, (), ("Andravon",)), ["enemy:damage_prevent"])

    def test_check_accepts_them(self):
        n = {"id": "x1", "text": "A fact.", "keys": {"own": "any", "enemy": "any", "effects": ["enemy:hand_discard"]},
             "kind": "play", "status": "live", "source": "written", "origin": "written",
             "when": {"decision": ["activation"], "cond": ["small_hand_answer_payable"]}}  # fmt: skip
        r = ML.check({"notes": [n]}, card_check=lambda t: ([], None), known_when=NV.KNOWN_COND)
        self.assertEqual(r, [])
        n["keys"]["effects"] = ["enemy:hand_discardx"]
        self.assertTrue(ML.check({"notes": [n]}, card_check=lambda t: ([], None), known_when=NV.KNOWN_COND))


# ------------------------------------------------------------------------------------------------ 4. the second store
def written(nid, decision=("activation",), cond=(), text="A card fact.", **kw):
    w = {"decision": list(decision)}
    if cond:
        w["cond"] = list(cond)
    n = {"id": nid, "text": text, "keys": {"own": "any", "enemy": "any", "effects": []}, "kind": "play",
         "status": "live", "source": "written", "origin": "written", "when": w}  # fmt: skip
    n.update(kw)
    return n


def snap_of(notes):
    return {"path": "x", "sha": "s", "store": {"notes": notes}, "n": len(notes), "live": len(notes)}


class TestMergedPick(unittest.TestCase):
    def setUp(self):
        self.ours = snap_of([written("o1", text="Our card fact one.")])
        self.com = snap_of(
            [
                written("S7", cond=["enemy_seeker_unengaged"], text="Community fact seven.", community=True),
                written("S13", decision=["swift"], text="Community fact thirteen.", community=True),
                written("o1", text="A colliding community fact.", community=True),
                written("S99", text="Community fact ninety-nine.", community=True),
            ]
        )

    def ids(self, r):
        return [n["id"] for n in r["picked"]]

    def test_without_community_unchanged(self):
        a = NV.pick(self.ours, "sigrith", "griza", (), {"enemy_seeker_unengaged"}, decision="activation", rnd=2)
        b = NV.pick(self.ours, "sigrith", "griza", (), {"enemy_seeker_unengaged"}, decision="activation", rnd=2,
                    community=None)  # fmt: skip
        self.assertEqual(a, b)
        self.assertEqual(self.ids(a), ["o1"])

    def test_merged_under_the_shared_limit(self):
        live = {"enemy_seeker_unengaged"}
        r = NV.pick(self.ours, "sigrith", "griza", (), live, decision="activation", rnd=2, limit=5, community=self.com)
        self.assertEqual(sorted(self.ids(r)), ["S7", "S99", "o1"])  # S13 is a swift note; the colliding o1 is ours
        self.assertEqual(next(n for n in r["picked"] if n["id"] == "o1")["text"], "Our card fact one.")
        r = NV.pick(self.ours, "sigrith", "griza", (), live, decision="activation", rnd=2, limit=2, community=self.com)
        self.assertEqual(len(r["picked"]), 2)
        self.assertEqual(self.ids(r)[0], "S7")  # a note whose board condition holds comes first
        # its condition false: not picked
        r = NV.pick(self.ours, "sigrith", "griza", (), set(), decision="activation", rnd=2, community=self.com)
        self.assertNotIn("S7", self.ids(r))
        # skip reaches the community notes
        r = NV.pick(self.ours, "sigrith", "griza", (), live, decision="activation", rnd=2, community=self.com,
                    skip=["S7"])  # fmt: skip
        self.assertNotIn("S7", self.ids(r))

    def test_ours_wins_even_when_ours_is_not_due(self):
        ours = snap_of([written("o1", decision=["swift"], text="Our swift fact.")])
        r = NV.pick(ours, "sigrith", "griza", (), set(), decision="activation", rnd=2, community=self.com)
        self.assertNotIn("o1", self.ids(r))
        self.assertIn("S99", self.ids(r))

    def test_excludes_while_due(self):
        # R18 (decision 7): a note's `excludes` (ids) are left out of a pick where that note is due (keys, `when` and
        # cond hold), whether or not it is shown there itself; generic, no id written in the code
        hd = written("Hd", decision=["swift"], cond=["small_hand_answer_payable"], text="Community fact hd.",
                     keys={"own": "any", "enemy": "any", "effects": ["enemy:hand_discard"]}, excludes=["S13"],
                     community=True)  # fmt: skip
        com = snap_of([*self.com["store"]["notes"], hd])
        eff, live = ["enemy:hand_discard"], {"small_hand_answer_payable"}
        r = NV.pick(self.ours, "sigrith", "griza", eff, live, decision="swift", rnd=3, community=com)
        self.assertEqual(self.ids(r), ["Hd"])
        # Hd not due (its effect, its cond or its decision kind fails): S13 is shown
        for e, lv in (([], live), (eff, set())):
            r = NV.pick(self.ours, "sigrith", "griza", e, lv, decision="swift", rnd=3, community=com)
            self.assertEqual(self.ids(r), ["S13"], (e, lv))
        # due but skipped (shown already this round) or past the limit: S13 still stays out
        r = NV.pick(self.ours, "sigrith", "griza", eff, live, decision="swift", rnd=3, community=com, skip=["Hd"])
        self.assertEqual(self.ids(r), [])
        r = NV.pick(self.ours, "sigrith", "griza", eff, live, decision="swift", rnd=3, community=com, limit=1)
        self.assertEqual(self.ids(r), ["Hd"])
        # due means timed to THIS decision: at an activation the swift-timed Hd leaves S99 in
        hd3 = dict(hd, excludes=["S99"])
        r = NV.pick(self.ours, "sigrith", "griza", eff, live, decision="activation", rnd=3,
                    community=snap_of([*self.com["store"]["notes"], hd3]))  # fmt: skip
        self.assertIn("S99", self.ids(r))
        # the same field excludes one of OUR notes too (merged pick)
        ours = snap_of([written("o2", decision=["swift"], text="Our swift fact.")])
        hd2 = dict(hd, excludes=["o2"])
        r = NV.pick(ours, "sigrith", "griza", eff, live, decision="swift", rnd=3, community=snap_of([hd2]))
        self.assertEqual(self.ids(r), ["Hd"])
        # without `community` our pick is exactly as before (no note of ours carries `excludes`)
        r = NV.pick(ours, "sigrith", "griza", eff, live, decision="swift", rnd=3)
        self.assertEqual(self.ids(r), ["o2"])

    def test_plan_time_pick_has_none(self):
        r = NV.pick(self.ours, "sigrith", "griza", (), {"enemy_seeker_unengaged"}, community=self.com)
        self.assertEqual(self.ids(r), [])

    def test_community_snapshot_reads_and_freezes(self):
        NV.reset()
        with tempfile.TemporaryDirectory() as tdir:
            p = Path(tdir) / "c.json"
            p.write_text(json.dumps({"notes": [written("S7", community=True)]}), encoding="utf-8")
            with mock.patch.dict(os.environ, {NV.COMMUNITY_ENV: str(p)}):
                s = NV.community_snapshot()
                self.assertEqual([n["id"] for n in s["store"]["notes"]], ["S7"])
                p.write_text(json.dumps({"notes": []}), encoding="utf-8")
                self.assertIs(NV.community_snapshot(), s)
        NV.reset()
        with mock.patch.dict(os.environ, {}, clear=False):
            os.environ.pop(NV.COMMUNITY_ENV, None)
            self.assertEqual(Path(NV.community_snapshot()["path"]).name, "notes_community.json")
        NV.reset()


# ------------------------------------------------------------------------------------------------ 5. the cond log
class TestCondLog(unittest.TestCase):
    def setUp(self):
        self.com = snap_of(
            [
                written("S7", decision=["deploy", "activation"], cond=["enemy_seeker_unengaged"],
                        community=True),
                written("Pn", decision=["deploy"], cond=["own_seeker_undeployed", "enemy_key_alone:7"],
                        keys={"own": "nartak", "enemy": "any", "effects": []}, community=True),
                written("Hd", decision=["deploy"], cond=["small_hand_answer_payable"],
                        keys={"own": "any", "enemy": "any", "effects": ["enemy:hand_discard"]}, community=True),
            ]
        )  # fmt: skip

    def test_tags_and_due(self):
        v = drop(drop(view(V44_40_UNITS, rnd=2, phase="deploy"), "E1"), "M3")
        r = NV.community_cond_log(self.com, v, V44_40_DECISION, None, "nartak", "ingor", [])
        self.assertEqual(r["kind"], "deploy")
        self.assertEqual(r["round"], 2)
        self.assertIn("enemy_seeker_unengaged", r["tags"])
        self.assertIn("own_seeker_undeployed", r["tags"])
        self.assertIn("enemy_key_alone:7", r["tags"])
        self.assertNotIn("enemy_key_alone:6", r["tags"])  # only the tags the community notes name
        self.assertEqual(r["due"], ["Pn", "S7"])
        # another Seeker: Pn's keys do not match; Hd needs the enemy effect
        r = NV.community_cond_log(self.com, v, V44_40_DECISION, None, "griza", "ingor", [])
        self.assertEqual(r["due"], ["S7"])
        v2 = copy.deepcopy(v)
        v2["me"]["hand"], v2["me"]["echo"] = [SHIELD], 4
        r = NV.community_cond_log(self.com, v2, V44_40_DECISION, None, "griza", "ingor", ["enemy:hand_discard"])
        self.assertEqual(r["due"], ["Hd", "S7"])
        # a decision kind no note is timed to: tags still logged, nothing due
        r = NV.community_cond_log(self.com, v, {"type": "relic_claim", "options": []}, None, "nartak", "ingor", [])
        self.assertEqual(r["due"], [])
        self.assertIn("own_seeker_undeployed", r["tags"])

    def test_due_respects_excludes(self):
        hd = written(
            "Hd",
            decision=["swift"],
            cond=["small_hand_answer_payable"],
            excludes=["S13"],
            keys={"own": "any", "enemy": "any", "effects": ["enemy:hand_discard"]},
            community=True,
        )
        s13 = written("S13", decision=["swift"], community=True)  # fmt: skip
        v = view(V43_132_UNITS, hand=[SHIELD], echo=7)
        r = NV.community_cond_log(snap_of([s13, hd]), v, V43_132_DECISION, None, "a", "b", ["enemy:hand_discard"])
        self.assertEqual(r["due"], ["Hd"])
        r = NV.community_cond_log(snap_of([s13, hd]), v, V43_132_DECISION, None, "a", "b", [])
        self.assertEqual(r["due"], ["S13"])

    def test_piles_never_read(self):
        # R9 (decision 3): the row is the same with or without the treated seat's cached piles
        com = snap_of([written("X", decision=["deploy"], cond=["own_seeker_undeployed"], community=True)])
        v = drop(view(V44_40_UNITS, rnd=2, phase="deploy"), "M3")
        piles = {"enemy_left": {"Shield of Andravos": 1}, "enemy_discard": ["Ward of Valcaris"]}
        seen = []
        real = NV.live_tags

        def spy(view_, decision=None, piles=None):
            seen.append(piles)
            return real(view_, decision, piles)

        with mock.patch.object(NV, "live_tags", side_effect=spy):
            a = NV.community_cond_log(com, v, V44_40_DECISION, piles, "nartak", "ingor", [])
        b = NV.community_cond_log(com, v, V44_40_DECISION, None, "nartak", "ingor", [])
        self.assertEqual(a, b)
        self.assertEqual(seen, [None])

    def test_existing_tags_named_by_a_note(self):
        com = snap_of([written("B", decision=["deploy"], cond=["own_seeker_undeployed", "behind"], community=True)])
        v = drop(view(V44_40_UNITS, rnd=2, phase="deploy"), "M3")
        with mock.patch.object(NV, "live_tags", return_value={"behind", "ahead"}):
            r = NV.community_cond_log(com, v, V44_40_DECISION, None, "nartak", "ingor", [])
        self.assertEqual(r["tags"], ["behind", "own_seeker_undeployed"])
        self.assertEqual(r["due"], ["B"])

    def test_never_raises(self):
        self.assertEqual(NV.community_cond_log(None, None, None, None, None, None, None)["due"], [])
        r = NV.community_cond_log(self.com, {"units": 5, "round": "x"}, {"type": 3}, "bad", "a", "b", None)
        self.assertEqual(r["due"], [])


# ------------------------------------------------------------------------------------------------ 5b. the store check
class TestValidateCommunity(unittest.TestCase):
    """R8 (fix round 3): a community note naming a cond tag nothing computes, a pile tag, an effect tag nothing makes,
    or a bad `excludes` is REFUSED when the store is read (validate_store; the snapshot is then not used), never
    silently dead."""

    def problems(self, **kw):
        base = written("S1", decision=["activation"], cond=["enemy_seeker_unengaged"], community=True)
        base.update(kw)
        other = written("S2", decision=["swift"], community=True)
        return NV.validate_store({"notes": [base, other]})

    def test_sound(self):
        self.assertEqual(self.problems(), [])
        self.assertEqual(self.problems(excludes=["S2"]), [])
        self.assertEqual(self.problems(keys={"own": "any", "enemy": "any", "effects": ["enemy:damage_prevent",
                                                                                       "own:spell_cancel"]}), [])  # fmt: skip
        w = {"decision": ["deploy"], "rounds": [2, 2], "cond": ["own_seeker_undeployed", "enemy_key_alone:7"]}
        self.assertEqual(self.problems(when=w), [])

    def test_refused(self):
        cases = {
            "unknown cond": {"when": {"decision": ["activation"], "cond": ["enemy_hit_alive_in_reach"]}},
            "a string when": {"when": "enemy_hit_alive_in_reach"},
            "pile cond": {"when": {"decision": ["activation"], "cond": ["enemy_left:spell_cancel"]}},
            "discard pile cond": {"when": {"decision": ["activation"], "cond": ["enemy_discard:Ward of Valcaris"]}},
            "community pile cond": {"when": {"decision": ["activation"], "cond": ["enemy_left:damage_prevent"]}},
            "effect nothing makes": {"keys": {"own": "any", "enemy": "any", "effects": ["enemy:swarm"]}},
            "effect with no side": {"keys": {"own": "any", "enemy": "any", "effects": ["damage_prevent"]}},
            "effect of no side": {"keys": {"own": "any", "enemy": "any", "effects": ["any:damage_prevent"]}},
            "effects_all": {"keys": {"own": "any", "enemy": "any", "effects_all": ["enemy:ranged_units"]}},
            "excludes not a list": {"excludes": "S2"},
            "excludes itself": {"excludes": ["S1"]},
            "excludes an unknown id": {"excludes": ["S9"]},
        }
        for why, kw in cases.items():
            self.assertTrue(self.problems(**kw), why)

    def test_snapshot_refuses_the_store(self):
        NV.reset()
        with tempfile.TemporaryDirectory() as tdir:
            p = Path(tdir) / "c.json"
            bad = written("S1", decision=["activation"], cond=["enemy_hit_alive_in_reach"], community=True)
            p.write_text(json.dumps({"notes": [bad]}), encoding="utf-8")
            s = NV.community_snapshot(p)
            self.assertIn("enemy_hit_alive_in_reach", s["error"])
            self.assertEqual(s["store"]["notes"], [])
            self.assertTrue(NV.snapshot_problem(s))
        NV.reset()

    def test_our_notes_unchanged(self):
        # a note of ours (no `community`) is checked as before: its tags are mine_lessons.py check's business
        n = written("o1", decision=["activation"], cond=["some_future_tag"])
        self.assertEqual(NV.validate_store({"notes": [n]}), [])
        n["excludes"] = 5
        self.assertTrue(NV.validate_store({"notes": [n]}))  # the shape of `excludes` is checked for any note


# ------------------------------------------------------------------------------------------------ 6. the real store
class TestRealCommunityStore(unittest.TestCase):
    def test_sound_and_every_cond_known(self):
        st = json.loads(COMMUNITY_FILE.read_text(encoding="utf-8"))
        self.assertEqual(NV.validate_store(st), [])
        unknown = sorted(
            {(n["id"], t) for n in st["notes"] for t in (n.get("when") or {}).get("cond") or [] if not NV.cond_known(t)}
        )
        self.assertEqual(unknown, [])
        for n in st["notes"]:
            self.assertTrue(n.get("community"), n["id"])
            self.assertTrue(ML.timed(n), n["id"])

    def test_hand_discard_and_s13_never_together(self):
        # decision 7: when S-hand-discard is due, S13 is not shown at that decision (the store's `excludes`)
        st = json.loads(COMMUNITY_FILE.read_text(encoding="utf-8"))
        by = {n["id"]: n for n in st["notes"]}
        if "S-hand-discard" in by and "S13" in by:
            self.assertIn("S13", by["S-hand-discard"].get("excludes") or [])


if __name__ == "__main__":
    unittest.main()
