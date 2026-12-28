"""S275: the figures at the moment of a decision carry what fifty recorded Griza games (run 4) showed the pilots kept
missing (docs/dev/seeker_guides_framework.md "Griza, run 4"; docs/dev/agent_bridge.md "Defeat figures").

  B  EXPOSURE's kill % counts attacks only: for the Seeker and relic carriers at risk, a tail names damage with no roll
     that could finish the unit (threats.unit_facts' no_roll class) with the save threats.py works out for it, once
     per unit per round unless the fact changes
  C  a lone denier (AB.sole_denier's "only denier" trait) the enemy can move by force this round (threats.py's forced
     class: Knockback / Pull from a unit that can attack it, a push / pull / swap spell it may play)
  A  (the Lua side, spec/s275_view_defeat_figures_spec.lua) the husk a carrier's defeat leaves: the texts reach the
     reply as the Lua side sends them

The real states are the recorded views and the game side's own `deck enemy` answers, extracted from the run-4 records
(scripts/cache/seeker_runs/griza/games/<arm>_s<seed>, req <n>) into tests/fixtures/defeat_figures_real.json.xz.

python -m unittest scripts.agent_bridge.tests.test_defeat_figures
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
from core import Core  # noqa: E402
from test_core import Fake  # noqa: E402

FX = json.loads(lzma.decompress((HERE / "tests" / "fixtures" / "defeat_figures_real.json.xz").read_bytes()).decode())
CASES = {c["id"]: c for c in FX["cases"]}


def case(cid: str) -> tuple[dict, dict]:
    c = copy.deepcopy(CASES[cid])
    return c["view"], c["deck_enemy"]


def core_for(v: dict, deck: dict | None) -> Core:
    ad = Fake([])
    ad.view_data = v
    if deck is not None:
        ad.query_reply["deck"] = deck
    return Core(ad)


def unit(v: dict, uid: str) -> dict:
    return next(u for u in v["units"] if u["id"] == uid)


def no_raisers(v: dict) -> dict:
    """S342 (step 12 A13): an enemy with Dual Spell or Empower Spell makes a carrier / the Seeker read at any health
    (Core._spell_raiser); the tests of "nobody at risk asks nothing" take those skills off the enemy's rows."""
    for u in v["units"]:
        if u.get("mine") is False and u.get("skills"):
            u["skills"] = ", ".join(s for s in str(u["skills"]).split(", ") if s not in ("Dual Spell", "Empower Spell"))
    return v


def menu(i: int, uid: str, rnd: int) -> dict:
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


class Env(unittest.TestCase):
    def setUp(self):
        p = mock.patch.dict(os.environ, {})
        p.start()
        self.addCleanup(p.stop)
        for k in ("AGENT_BRIDGE_LOOKUPS", "AGENT_BRIDGE_HINTS_OFF"):
            os.environ.pop(k, None)


class TestNoRollTail(Env):
    """B. b4p_s18 R5: carrier M1 at 2 hp; the enemy's Liastrum Discharge (Runefold reuse) killed it with no roll."""

    def test_b4p_s18_tail_on_the_exposure_line(self):
        v, deck = case("b4p_s18_R5_M1")
        old = core_for(v, deck)
        with mock.patch.object(Core, "_no_roll_tails", lambda self, v: {}):
            before = old._view_lines(v)["xp:M1"]
        c = core_for(v, deck)
        L = c._view_lines(v)
        tail = "; not in the kill %: Liastrum Discharge (3) could finish it with no roll (+1 more)"
        self.assertEqual(L["xp:M1"], before + tail)
        self.assertTrue(L["exposure"].endswith(tail) or tail + " | " in L["exposure"], L["exposure"])

    def test_b4p_s19_griza_at_2_hp(self):
        v, deck = case("b4p_s19_R6_M1")
        L = core_for(v, deck)._view_lines(v)
        self.assertTrue(L["xp:M1"].endswith("; not in the kill %: Liastrum Discharge (2) could finish it with no roll "
                                            "(+1 more)"), L["xp:M1"])  # fmt: skip

    def test_b4p_s10_no_attack_reaches_it(self):
        v, deck = case("b4p_s10_R3_M1")
        self.assertFalse(Core._exposure_text(unit(v, "M1")), "PRECONDITION: no EXPOSURE for M1")
        L = core_for(v, deck)._view_lines(v)
        self.assertEqual(L["xp:M1"], "M1: no attack reaches it, but Twin Flames (3) could finish it with no roll")

    def test_the_same_with_the_lookups_on(self):
        v, deck = case("b4p_s18_R5_M1")
        off = core_for(v, deck)._view_lines(v)["xp:M1"]
        on = core_for(v, deck)
        on.lookups = True
        self.assertEqual(on._view_lines(v)["xp:M1"], off)

    def test_nothing_at_risk_is_byte_identical_and_asks_nothing(self):
        v, deck = case("b4p_s18_R5_M1")
        no_raisers(v)
        unit(v, "M1")["hp"] = 6  # above half health (10)
        c = core_for(v, deck)
        with mock.patch.object(Core, "_no_roll_tails", lambda self, v: {}):
            want = core_for(v, deck)._view_lines(v)
        self.assertEqual(c._view_lines(v), want)
        self.assertEqual([q for q in c.adapter.queries if q[0] == "deck"], [])

    def test_health_above_every_source_no_tail(self):
        v, deck = case("b4p_s18_R5_M1")
        unit(v, "M1")["hp"] = 5  # half health: read, but Liastrum Discharge's 3 and Twin Flames' 3 fall short
        L = core_for(v, deck)._view_lines(v)
        self.assertNotIn(C.NR_SAY, L["xp:M1"])

    def test_a_busy_game_no_tail(self):
        v, _deck = case("b4p_s18_R5_M1")
        L = core_for(v, {"error": "the game is busy"})._view_lines(v)
        self.assertNotIn(C.NR_SAY, L["xp:M1"])

    def test_printed_once_a_round_unless_the_fact_changes(self):
        v, deck = case("b4p_s18_R5_M1")
        c = core_for(v, deck)
        rnd = v["round"]
        # (M1's own menu: its EXPOSURE line is shown there; the other units' changed lines wait)
        first = c._render(menu(1, "M1", rnd), full=False)
        self.assertIn(C.NR_SAY, first)
        # the same view again: nothing new
        again = c._render(menu(2, "M1", rnd), full=False)
        self.assertNotIn(C.NR_SAY, again)
        self.assertNotIn("M1: ", again)
        # its exposure changes in the same round: the line again, without the tail
        v2 = copy.deepcopy(v)
        u = unit(v2, "M1")
        u["exposure"] = {"text": u["exposure"]["text"].replace("together kill 99%", "together kill 98%")}
        c.adapter.view_data = v2
        moved = c._render(menu(3, "M1", rnd), full=False)
        self.assertIn("together kill 98%", moved)
        self.assertNotIn(C.NR_SAY, moved)
        # the fact changes (Resistance 1 takes a point off each source: "Liastrum Discharge (2)"): said again
        v3 = copy.deepcopy(v2)
        u3 = unit(v3, "M1")
        u3["skills"] = (str(u3.get("skills") or "") + ", Resistance 1").strip(", ")
        c.adapter.view_data = v3
        self.assertIn(C.NR_SAY, c._render(menu(4, "M1", rnd), full=False))
        # the next round: said again
        v4 = copy.deepcopy(v2)
        v4["round"] = rnd + 1
        c.adapter.view_data = v4
        self.assertIn(C.NR_SAY, c._render(menu(5, "M1", rnd + 1), full=False))

    def test_the_quiet_point_wake_reads_the_same(self):
        v, deck = case("b4p_s18_R5_M1")
        c = core_for(v, deck)
        c.view_now = v
        risk = c._quiet_no_roll({"round": v["round"]})
        self.assertEqual(risk[0], ("M1",))
        self.assertIn("Liastrum Discharge (3)", risk[1])

    def test_a_save_threats_knows_is_stated(self):
        # review finding 4 (probe p_protect): M5 with Protection 2 absorbs for M1 when within 1"; threats.unit_facts
        # marks both lethal sources `saved_by` M5, so the tail and the quiet-point wake say so
        v, deck = case("b4p_s18_R5_M1")
        o = unit(v, "M5")
        o["skills"] = (str(o.get("skills") or "") + ", Protection 2").strip(", ")
        c = core_for(v, deck)
        self.assertTrue(
            c._view_lines(v)["xp:M1"].endswith(
                '; not in the kill %: Liastrum Discharge (3) could finish it with no roll unless M5 stays within 1" '
                "(+1 more)"
            )
        )
        c.view_now = v
        self.assertEqual(
            c._quiet_no_roll({"round": v["round"]})[1],
            "M1 (RELIC carrier, hp 2) can be defeated this round by damage with no attack roll: Liastrum Discharge (3) "
            'unless M5 stays within 1", Twin Flames (3) unless M5 stays within 1"',
        )

    def test_the_source_nothing_saves_it_from_is_named_first(self):
        v, deck = case("b4p_s18_R5_M1")
        th = C._lookup_module("threats")
        real = th.unit_facts

        def facts(uid, d, view):
            f = real(uid, d, view)
            if uid == "M1":
                lethal = f["facts"]["no_roll"]["lethal"]
                lethal[0]["saved_by"] = [{"unit": "M5", "what": "Protection 2", "range": "1 inch", "hp": 9}]
            return f

        with mock.patch.object(th, "unit_facts", facts):
            L = core_for(v, deck)._view_lines(v)
        self.assertTrue(
            L["xp:M1"].endswith("; not in the kill %: Twin Flames (3) could finish it with no roll (+1 more)"),
            L["xp:M1"],
        )

    def test_one_name_two_sources_the_unsaved_one_counts(self):
        # fix round 2 (figures_verify2 R4e): two copies of the same card at the same amount, one with a save and one
        # without: the name is said once, with no save (the copy nothing saves it from finishes it anyway)
        v, deck = case("b4p_s18_R5_M1")
        th = C._lookup_module("threats")
        real = th.unit_facts
        a = {"unit": "M5", "what": "Protection 2", "range": "1 inch", "hp": 9}

        def facts(uid, d, view):
            f = real(uid, d, view)
            if uid == "M1":
                nr = f["facts"]["no_roll"]
                first = nr["lethal"][0]
                nr["lethal"] = [dict(first, saved_by=[a]), dict(first)]
            return f

        with mock.patch.object(th, "unit_facts", facts):
            L = core_for(v, deck)._view_lines(v)
        self.assertTrue(
            L["xp:M1"].endswith("; not in the kill %: Liastrum Discharge (3) could finish it with no roll"), L["xp:M1"]
        )

    def test_save_words(self):
        a = {"unit": "M5", "what": "Protection 2", "range": "1 inch", "hp": 9}
        self.assertEqual(Core._nr_cond({}), "")
        self.assertEqual(Core._nr_cond({"saved_by": [a]}), 'unless M5 stays within 1"')
        self.assertEqual(Core._nr_cond({"saved_by": [dict(a, range="3 inches")]}), 'unless M5 stays within 3"')
        self.assertEqual(
            Core._nr_cond({"area_saves": [{"unit": "M2", "what": "Ward", "level": 1, "range": "1 inch"}]}),
            'unless it stays within 1" of M2',
        )
        self.assertEqual(
            Core._nr_cond({"saved_by": [a], "area_saves": [{"unit": "M2", "range": "1 inch"}]}),
            'unless M5 stays within 1" (or another save)',
        )
        self.assertEqual(Core._nr_cond({"shield_only": 2}), "unless its Shielded 2 holds")

    def test_the_next_round_alone_says_it_again(self):
        # review B5: only the round moves on (same fact, same lines otherwise)
        v, deck = case("b4p_s18_R5_M1")
        c = core_for(v, deck)
        rnd = v["round"]
        self.assertIn(C.NR_SAY, c._render(menu(1, "M1", rnd), full=False))
        self.assertNotIn(C.NR_SAY, c._render(menu(2, "M1", rnd), full=False))
        v2 = copy.deepcopy(v)
        v2["round"] = rnd + 1
        c.adapter.view_data = v2
        self.assertIn(C.NR_SAY, c._render(menu(3, "M1", rnd + 1), full=False))

    def test_a_full_view_marks_it_said(self):
        # review B16: after a full view, the line printed again in the same round has no tail
        v, deck = case("b4p_s18_R5_M1")
        c = core_for(v, deck)
        rnd = v["round"]
        self.assertIn(C.NR_SAY, c._render(menu(1, "M1", rnd), full=True))
        v2 = copy.deepcopy(v)
        u = unit(v2, "M1")
        u["exposure"] = {"text": u["exposure"]["text"].replace("together kill 99%", "together kill 98%")}
        c.adapter.view_data = v2
        moved = c._render(menu(2, "M1", rnd), full=False)
        self.assertIn("together kill 98%", moved)
        self.assertNotIn(C.NR_SAY, moved)

    def test_the_hints_read_is_reused(self):
        # review B13: the hints' `deck enemy` answer for the same public state: not asked again
        v, deck = case("b4p_s18_R5_M1")
        c = core_for(v, {"error": "must not be asked"})
        op = v.get("opp") or {}
        c._low_deck = ((v.get("round"), op.get("hand_size"), op.get("deck"), op.get("discard_reuse")), deck)
        L = c._view_lines(v)
        self.assertIn(C.NR_SAY, L["xp:M1"])
        self.assertEqual([q for q in c.adapter.queries if q[0] == "deck"], [])

    def test_a_reconnect_shows_it_again(self):
        # review finding 7: the RECONNECTED full view carries the tail again
        v, deck = case("b4p_s18_R5_M1")
        c = core_for(v, deck)
        rnd = v["round"]
        c._check_new_game({"status": "decision", "link_epoch": 1})
        self.assertIn(C.NR_SAY, c._render(menu(1, "M1", rnd), full=False))
        self.assertNotIn(C.NR_SAY, c._render(menu(2, "M1", rnd), full=False))
        c._check_new_game({"status": "decision", "link_epoch": 2})
        out = c._render(menu(3, "M1", rnd), full=False)
        self.assertIn("RECONNECTED", out)
        self.assertIn(C.NR_SAY, out)

    def test_a_state_full_shows_it_again(self):
        v, deck = case("b4p_s18_R5_M1")
        c = core_for(v, deck)
        rnd = v["round"]
        c.cur = menu(1, "M1", rnd)
        self.assertIn(C.NR_SAY, c._render(c.cur, full=False))
        self.assertIn(C.NR_SAY, c._state("full"))


class TestNoAttackEntry(Env):
    """B. b4p_s10 R3: M1 no attack reaches; its own entry, said once (review finding 6: no "no enemy reach now")."""

    def test_said_once_and_not_gone(self):
        v, deck = case("b4p_s10_R3_M1")
        c = core_for(v, deck)
        rnd = v["round"]
        first = c._render(menu(1, "M1", rnd), full=False)
        self.assertIn("M1: no attack reaches it, but Twin Flames (3) could finish it with no roll", first)
        for i in (2, 3):
            out = c._render(menu(i, "M1", rnd), full=False)
            self.assertNotIn("no enemy reach now", out)
            self.assertNotIn(C.NR_SAY, out)
        # nor a DEFERRED "EXPOSURE" at a reaction prompt (every line seen first: a reply that is not a unit's menu)
        c2 = core_for(v, deck)
        self.assertIn(C.NR_SAY, c2._render(menu(1, "M1", rnd), full=False, asked=True))
        self.assertEqual(c2._deferred({}, c2._view_lines(v)), [])
        # the next round: said again
        v2 = copy.deepcopy(v)
        v2["round"] = rnd + 1
        c.adapter.view_data = v2
        self.assertIn("M1: no attack reaches it, but", c._render(menu(4, "M1", rnd + 1), full=False))

    def test_an_attack_reaching_it_later_is_printed(self):
        v, deck = case("b4p_s10_R3_M1")
        c = core_for(v, deck)
        rnd = v["round"]
        c._render(menu(1, "M1", rnd), full=False)
        c._render(menu(2, "M1", rnd), full=False)
        v2 = copy.deepcopy(v)
        unit(v2, "M1")["exposure"] = {
            "text": "EXPOSURE M1: rest of this round: E2 melee x1 (charge) = 1 attack, mean 2.0 dmg on hp 3, together "
            "kill 10% (kill %: if every listed enemy spends these attacks on it); its defeat: the enemy +7, you -10"
        }
        c.adapter.view_data = v2
        out = c._render(menu(3, "M1", rnd), full=False)
        self.assertIn("M1: rest of this round: E2 melee x1", out)


class TestForcedTail(Env):
    """C. A lone denier the enemy can move by force this round."""

    def trait(self, v: dict, deck: dict | None, uid: str) -> str:
        """The unit's traits as printed (the "only denier" trait is one of them)."""
        return core_for(v, deck)._view_lines(v).get("tr:" + uid, "")

    def test_b4p_s5_knockback_of_an_attacker(self):
        # b4p_s5 R4: M3 alone held husk_5 back from E2, E6, E5; E8 (Momentum Weaver, Knockback 5) can attack it
        v, deck = case("b4p_s5_R4_M3")
        L = core_for(v, deck)._view_lines(v)
        self.assertIn(
            "(+10): the enemy 33 -> 46 (40 or more); it is a RELIC carrier too: you 12 -> 2; its own husk at (9.7,-2.5): "
            'enemy claim NOT denied (nearest yours M4 (1.1" from the husk)); forced movement can take it off: E8 '
            "Knockback 5",
            L["tr:M3"],
        )

    def test_a_pull_needs_a_ranged_attack(self):
        # E8's attack on M3 this round is a melee one ("E8 melee x1 (after a move)"): Pull ("scores a ranged hit") alone
        # cannot move it
        v, deck = case("b4p_s5_R4_M3")
        next(u for u in v["units"] if u["id"] == "E8")["skills"] = "Pull 5"
        t = self.trait(v, deck, "M3")
        self.assertNotIn("can take it off", t)
        self.assertNotIn("E8", t.split("forced movement")[-1] if "forced movement" in t else "")

    def test_heavy_ignores_it(self):
        v, deck = case("b4p_s5_R4_M3")
        u = unit(v, "M3")
        u["skills"] = (str(u.get("skills") or "") + ", Heavy").strip(", ")
        self.assertNotIn("forced movement", self.trait(v, deck, "M3"))

    def test_an_enemy_that_cannot_attack_it_this_round_does_not_count(self):
        v, deck = case("b4p_s5_R4_M3")
        unit(v, "M3")["exposure"] = None
        t = self.trait(v, deck, "M3")
        self.assertNotIn("can take it off", t)
        self.assertNotIn("Knockback", t)

    def test_b4p_s24_a_spell_it_may_play(self):
        v, deck = case("b4p_s24_R4_M2")
        t = self.trait(v, deck, "M2")
        self.assertIn("(+10): the enemy 13 -> 33; forced movement may take it off: Amblis Transposition", t)

    def test_l4p_s19_griza_the_lone_denier(self):
        v, deck = case("l4p_s19_M5")
        t = self.trait(v, deck, "M5")
        self.assertIn("is your only denier of", t)
        self.assertIn("; forced movement ", t)

    def test_no_piles_no_tail(self):
        v, _deck = case("b4p_s5_R4_M3")
        self.assertNotIn("forced movement", self.trait(v, {"error": "the game is busy"}, "M3"))

    def test_an_enemy_unit_trait_is_left_alone(self):
        # review C5: a trait the "only denier" pattern matches, on an enemy row: no tail, and no `deck enemy` for it
        v, deck = case("b4p_s5_R4_M3")
        no_raisers(v)
        v["opp"]["mastery"] = 20  # S342 (step 12 A4): at 33, M4's defeat (+8) alone ends the game: read at any health
        for u in v["units"]:
            if u.get("mine"):
                u["traits"] = [t for t in u.get("traits") or [] if not C.ONLY_DENIER.match(str(t))]
                if u.get("max_hp"):
                    u["hp"] = u["max_hp"]
        e = next(u for u in v["units"] if not u.get("mine"))
        e["traits"] = ["M9 is your only denier of 1 husk"]
        c = core_for(v, deck)
        L = c._view_lines(v)
        self.assertNotIn("forced movement", L.get("tr:" + e["id"], ""))
        self.assertEqual([q for q in c.adapter.queries if q[0] == "deck"], [])

    def test_another_only_trait_is_left_alone(self):
        # review C4: only the "only denier of" trait gets the tail
        v, deck = case("b4p_s5_R4_M3")
        u = unit(v, "M3")
        u["traits"] = [t for t in u["traits"] if not C.ONLY_DENIER.match(str(t))] + ["M3 is your only unit near it"]
        self.assertNotIn("forced movement", self.trait(v, deck, "M3"))

    def test_c_has_its_own_trigger(self):
        # review finding 5: with nobody at half health or less, the "only denier" trait alone reads `deck enemy` (once);
        # without that trait, nothing is asked and the lines are byte-identical
        v, deck = case("b4p_s5_R4_M3")
        no_raisers(v)
        v["opp"]["mastery"] = 20  # S342 (step 12 A4): at 33, M4's defeat (+8) alone ends the game: read at any health
        for u in v["units"]:
            if u.get("mine") and u.get("max_hp"):
                u["hp"] = u["max_hp"]
        c = core_for(v, deck)
        self.assertIn("forced movement can take it off", c._view_lines(v)["tr:M3"])
        self.assertEqual([q for q in c.adapter.queries if q[0] == "deck"], [("deck", {"name": "enemy"})])
        u = unit(v, "M3")
        u["traits"] = [t for t in u["traits"] if not C.ONLY_DENIER.match(str(t))]
        c2 = core_for(v, deck)
        with mock.patch.object(Core, "_forced_tail", lambda self, u, v: ""):
            want = core_for(v, deck)._view_lines(v)
        self.assertEqual(c2._view_lines(v), want)
        self.assertEqual([q for q in c2.adapter.queries if q[0] == "deck"], [])

    def test_the_each_of_form_names_the_attackers(self):
        # review C6: the Lua text's "each of this round and their next activations" form is a this-round part
        t = (
            "EXPOSURE M3: each of this round and their next activations: E8 melee x1 (after a move), E2 ranged x2 = 3 "
            "attacks, mean 5.0 dmg on hp 6, together kill 40% (kill %: ...); its defeat: the enemy +5"
        )
        self.assertEqual(Core._now_attack_kinds({"exposure": {"text": t}}), {"E8": {"melee"}, "E2": {"ranged"}})
        t2 = (
            "EXPOSURE M3: rest of this round: E8 melee x1 = 1 attack, mean 2.0 dmg on hp 6, together kill 5%; their "
            "next activations there: E9 ranged x2 = 2 attacks, mean 4.0 dmg on hp 6, together kill 20%"
        )
        self.assertEqual(Core._now_attack_kinds({"exposure": t2}), {"E8": {"melee"}})

    def forced(self, now: list, depends: list):
        th = C._lookup_module("threats")
        real = th.unit_facts

        def facts(uid, d, view):
            f = real(uid, d, view)
            if f is not None and uid == "M3":
                f = dict(f, facts=dict(f["facts"], forced={"now": now, "depends": depends}))
            return f

        return mock.patch.object(th, "unit_facts", facts)

    KB = {"kind": "table", "unit": "E8", "card": "Momentum Weaver", "where": "Knockback 5",
          "text": "When this unit scores a hit, push the target 5 inches."}  # fmt: skip
    SPELL = {"kind": "deck", "unit": None, "card": "Amblis Transposition", "text": "Swap two units."}

    def test_sure_is_named_before_maybe(self):
        # review C8: a Knockback holder that can attack it this round, and a spell the enemy may play: "can"
        v, deck = case("b4p_s5_R4_M3")
        with self.forced([self.SPELL], [self.KB]):
            t = self.trait(v, deck, "M3")
        self.assertIn("; forced movement can take it off: E8 Knockback 5", t)
        self.assertNotIn("Amblis", t)

    def test_the_rest_counted(self):
        # review C11: one named, the rest counted
        v, deck = case("b4p_s5_R4_M3")
        kb2 = dict(self.KB, where="Knockback 3", card="Other")
        with self.forced([self.KB, kb2], []):
            t = self.trait(v, deck, "M3")
        self.assertIn("; forced movement can take it off: E8 Knockback 5 (+1 more)", t)


class TestHuskTextsReachTheReply(Env):
    """A. The Lua side's husk words (AB.husk_left) are printed as sent."""

    def test_exposure_husk_clause_passes_through(self):
        v, deck = case("b4p_s18_R5_M1")
        u = unit(v, "M1")
        clause = ", and the husk it leaves: E3 can claim it this End Phase (+10): swing 27"
        u["exposure"] = {"text": u["exposure"]["text"] + clause}
        L = core_for(v, {})._view_lines(v)
        self.assertTrue(L["xp:M1"].endswith(clause), L["xp:M1"])
        # the attackers read from the line are unchanged by it
        self.assertNotIn("E3 can", " ".join(Core._attackers_of(u)))

    def test_last_wail_option_text(self):
        v, _deck = case("b4p_s18_R5_M1")
        d = {
            "status": "decision",
            "id": 9,
            "type": "action_granted_ap_choose",
            "unit": "M1",
            "round": v["round"],
            "options": [
                {"code": "1", "kind": "charge", "label": "charge E2 (Polinore) landing at (7.7,-1.3)", "x": 7.7,
                 "z": -1.3, "text": "its husk drops there: E2 can claim it this End Phase (+10)"},
                {"code": "2", "kind": "end_granted", "label": "end the grant (end_granted)",
                 "text": "its husk drops where it stands: no enemy reaches its claim range this round by its moves now"},
            ],
        }  # fmt: skip
        out = core_for(v, {})._render(d, full=False)
        self.assertIn("  1 charge E2 (Polinore) landing at (7.7,-1.3): its husk drops there: E2 can claim it", out)
        self.assertIn("its husk drops where it stands: no enemy reaches its claim range", out)


if __name__ == "__main__":
    unittest.main()
