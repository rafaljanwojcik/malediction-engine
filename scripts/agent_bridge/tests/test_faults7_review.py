"""The review round on the faults7 change (round-7 pilot triage): the Python findings P1-P19 (the reviewers' probes
reproduced each before its fix).

    python -m unittest scripts.agent_bridge.tests.test_faults7_review
"""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import Core, _zero_effects  # noqa: E402
from session import bot_level_name  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402


def view(**kw):
    v = json.loads(json.dumps(VIEW))
    v.update(kw)
    return v


def core_at(dec, more=(), view_data=None, on_answer=None, fake=Fake, **replies):
    ad = fake([dec, *more, menu(99)], on_answer)
    if view_data is not None:
        ad.view_data = view_data
    ad.query_reply.update(replies)
    c = Core(ad)
    c.wait_for_turn(1)
    return c, ad


def engaged(unit, enemy):
    return f"{unit} ends engaged with {enemy}: it gets a free hit when {unit} later moves away (rules 6.6)"


class NamedCheckMove(Fake):
    """check_move answers as the Lua side does: no engagement stop for the enemy the check names (`name`)."""

    ENEMY = "E4"

    def query(self, op, **kw):
        self.queries.append((op, kw))
        if op == "check_move":
            return (
                {"valid": True}
                if kw.get("name") == self.ENEMY
                else {"valid": True, "stops": [engaged("M1", self.ENEMY)]}
            )
        return self.query_reply.get(op, {})


class TestP2ReachSecondLegNamesItsTarget(unittest.TestCase):
    """['move to reach E4', 'end']: the free (Dash) leg was sent, then "STOPPED at step 2 ('move 0.6,6'): M1 ends
    engaged with E4", the free move spent."""

    OPTS = [
        {"code": "1", "label": "move", "kind": "move", "x": 1.0, "z": 2.0, "ap": 0},
        {"code": "2", "label": "attack E4 (Raider)", "kind": "attack", "target": "E4"},
        {"code": "3", "label": "end activation", "kind": "end"},
    ]

    def run_plan(self, nxt, attack_type="melee"):
        rp = {"x": 0.6, "z": 6.0, "dash": {"x": -4.7, "z": 7.0}, "text": "reach", "dash_stops": [], "final_stops": []}
        if attack_type:
            rp["attack_type"] = attack_type
        more = [menu(2, opts=self.OPTS), menu(3, opts=self.OPTS), menu(4, opts=self.OPTS)]
        c, ad = core_at(menu(1, opts=self.OPTS), more=more, fake=NamedCheckMove, reach_point=rp)
        return c.act(["move to reach E4", nxt]), ad

    def test_end_after_it_sends_both_legs(self):
        out, ad = self.run_plan("end")
        self.assertEqual([a[2] for a in ad.answers[:2]], [{"action": "move", "destination": [-4.7, 1.1, 7.0]},
                                                         {"action": "move", "destination": [0.6, 1.1, 6.0]}], out)  # fmt: skip
        self.assertNotIn("STOPPED at step 2", out)

    def test_a_code_after_it_sends_both_legs(self):
        out, ad = self.run_plan("2")
        self.assertNotIn("STOPPED at step 2", out)
        self.assertGreaterEqual(len(ad.answers), 2, out)

    def test_control_a_ranged_landing_keeps_the_check_unnamed(self):
        out, ad = self.run_plan("end", attack_type="ranged")
        names = [kw.get("name") for op, kw in ad.queries if op == "check_move" and kw.get("target") == [0.6, 6.0]]
        self.assertEqual(names, [None], out)


SPIRIT_OPTS = [
    {
        "code": "5",
        "label": "move toward E6 (gets there)",
        "kind": "move",
        "x": 3,
        "z": 3,
        "stops": [engaged("M1", "E6")],
    },
    {"code": "7", "label": "skill Spirit Master", "kind": "skill", "skill": "Spirit Master"},
    {"code": "8", "label": "end activation", "kind": "end"},
]


class TestP3OnlyTheUnitsOwnMeleeDropsTheStop(unittest.TestCase):
    """['5', 'skill Spirit Master on M5, E6'] sent a move ending engaged with E6 (the Spirit attacks, not the mover)."""

    def run_plan(self, nxt, ap=2, opts=SPIRIT_OPTS):
        c, ad = core_at(menu(1, ap=ap, opts=opts), more=[menu(2, ap=max(ap - 1, 0), opts=opts)])
        return c.act(["5", nxt]), ad

    def test_spirit_master_keeps_the_stop(self):
        out, ad = self.run_plan("skill Spirit Master on M5, E6")
        self.assertEqual(ad.answers, [], out)
        self.assertIn("ends engaged with E6", out)

    def test_a_ranged_skill_keeps_the_stop(self):
        out, ad = self.run_plan("skill Bombardment on E6")
        self.assertEqual(ad.answers, [], out)

    def test_a_skill_of_either_kind_keeps_the_stop(self):
        out, ad = self.run_plan("skill Discharge Spell on E6")  # "performs an attack": melee or ranged
        self.assertEqual(ad.answers, [], out)

    def test_the_last_ap_spent_on_the_move_keeps_the_stop(self):
        out, ad = self.run_plan("skill Wild Strike on E6", ap=1)
        self.assertEqual(ad.answers, [], out)

    def test_a_two_ap_skill_after_a_paid_move_with_2_ap_keeps_the_stop(self):
        out, ad = self.run_plan("skill Smite on E6", ap=2)
        self.assertEqual(ad.answers, [], out)

    def test_control_an_own_melee_skill_with_the_ap_sends(self):
        out, ad = self.run_plan("skill Wild Strike on E6", ap=2)
        self.assertEqual(ad.answers[0][:2], (1, "5"), out)

    def test_control_a_free_listed_move_leaves_the_ap(self):
        opts = [dict(SPIRIT_OPTS[0], ap=0), *SPIRIT_OPTS[1:]]
        out, ad = self.run_plan("skill Wild Strike on E6", ap=1, opts=opts)
        self.assertEqual(ad.answers[0][:2], (1, "5"), out)

    def test_typed_move_names_no_target_for_spirit_master(self):
        c, ad = core_at(menu(1, opts=SPIRIT_OPTS), more=[menu(2, ap=1, opts=SPIRIT_OPTS)])
        c.act(["move 3,3", "skill Spirit Master on M5, E6"])
        self.assertEqual([kw.get("name") for op, kw in ad.queries if op == "check_move"], [None])

    def test_typed_move_with_the_last_ap_names_no_target(self):
        c, ad = core_at(menu(1, ap=1, opts=SPIRIT_OPTS), more=[menu(2, ap=0, opts=SPIRIT_OPTS)])
        c.act(["move 3,3", "attack E6"])
        self.assertEqual([kw.get("name") for op, kw in ad.queries if op == "check_move"], [None])


class TestP6OlderReachShapeJudgedOnce(unittest.TestCase):
    """The older reach_point shape (stops on the `dash` entry, none merged): _stops ran per leg, so a repeat danger on
    the landing said "so sent" beside a dash stop that sent nothing, and an Overwatch line could print twice."""

    OPTS = [{"code": "1", "label": "move", "kind": "move", "x": 1.0, "z": 2.0, "ap": 0},
            {"code": "3", "label": "end activation", "kind": "end"}]  # fmt: skip
    EXPO = {"text": "EXPOSURE M1 at (0.6,6): rest of this round: E2 ranged x2 = 2 attacks, together kill 60%",
            "kind": "exposure"}  # fmt: skip

    def test_a_repeat_landing_danger_is_not_said_sent_beside_a_dash_stop(self):
        rp = {"x": 0.6, "z": 6.0, "dash": {"x": -4.7, "z": 7.0, "stops": [engaged("M1", "E3")]}, "stops": [self.EXPO]}
        c, ad = core_at(menu(1, opts=self.OPTS), more=[menu(2, opts=self.OPTS)], reach_point=rp)
        c.stops_said.add((c.round_now, "M1", "exposure", ("0.6", "6")))
        out = c.act(["move to reach E4"])
        self.assertEqual(ad.answers, [], out)
        self.assertNotIn("so sent", out)
        self.assertIn("the free (Dash) leg: M1 ends engaged with E3", out)

    def test_overwatch_on_both_clean_legs_is_said_once(self):
        ow = ["E2 Overwatch: 1 reaction shot"]
        rp = {"x": 0.6, "z": 6.0, "dash": {"x": -4.7, "z": 7.0, "overwatch": ow}, "overwatch": ow}
        c, ad = core_at(menu(1, opts=self.OPTS), more=[menu(2, opts=self.OPTS), menu(3, opts=self.OPTS)],
                        reach_point=rp)  # fmt: skip
        out = c.act(["move to reach E4"])
        # verifier item 3: the shot's text itself, counted where it is printed (one event can hold it twice)
        self.assertEqual(out.count(ow[0]), 1, out)


class TestP1NotOfferedNamesACardOnce(unittest.TestCase):
    """v41-2-n754: "NOT OFFERED (no valid target now): Valorous Command (...), Rebounding Throw (...), Valorous Command,
    Rebounding Throw" (two copies of each in hand)."""

    def test_a_card_held_twice_is_named_once(self):
        m = menu(1)
        m["no_target"] = ["Valorous Command", "Rebounding Throw", "Valorous Command", "Rebounding Throw"]
        out = Core(Fake([m])).wait_for_turn(1)
        line = next(ln for ln in out.splitlines() if ln.startswith("NOT OFFERED (no valid target now)"))
        self.assertEqual(line.count("Valorous Command"), 1, line)
        self.assertEqual(line.count("Rebounding Throw"), 1, line)


class TestP4CastRefusalFiguresNotStale(unittest.TestCase):
    """['cast Fireball', 'cast Fireball']: step 2 said "printed cost 3, your echo 5", the echo read before step 1 paid."""

    def run_plan(self, plan, echo=5, cost=3):
        v = view()
        v["me"]["echo"] = echo
        v["me"]["hand"] = [{"card": "Fireball", "type": "channel", "cost": cost}]
        after = [{"code": "4", "label": "end activation", "kind": "end"}]
        c, ad = core_at(menu(1) if len(plan) > 1 else menu(1, opts=after), more=[menu(2, ap=1, opts=after)],
                        view_data=v)  # fmt: skip
        return c.act(plan)

    def test_after_a_sent_step_no_figures(self):
        out = self.run_plan(["cast Fireball", "cast Fireball"])
        self.assertIn("(Fireball is in your hand; not offered now)", out)
        self.assertNotIn("your echo 5", out)

    def test_an_affordable_card_is_not_said_affordable(self):
        out = self.run_plan(["cast Fireball"])
        self.assertIn("printed cost 3, your echo 5, yet a raised price or a rule keeps it off", out)

    def test_control_unaffordable_keeps_the_figures(self):
        out = self.run_plan(["cast Fireball"], echo=2)
        self.assertIn("Fireball is in your hand: printed cost 3, your echo 2; not offered now", out)


class TestP5SkillUsedOnlyInThisActivation(unittest.TestCase):
    """The 'used Pray earlier this activation' record was keyed (round, unit, skill): a unit Endless Rage refreshed
    activates again in the round, and the claim then read as the reason."""

    FIRST = [{"code": "1", "label": "skill Pray", "kind": "skill", "skill": "Pray"},
             {"code": "2", "label": "end activation", "kind": "end"}]  # fmt: skip
    AFTER = [{"code": "1", "label": "end activation", "kind": "end"}]

    def test_a_later_plan_with_fresh_ap_says_nothing(self):
        c, ad = core_at(menu(1, opts=self.FIRST), more=[menu(2, ap=1, opts=self.AFTER), menu(3, ap=2, opts=self.AFTER)])
        c.act(["skill Pray"])
        c.act(["end"])
        out = c.act(["skill Pray"])
        self.assertNotIn("earlier this activation", out)

    def test_an_end_then_the_unit_again_says_nothing(self):
        c, ad = core_at(menu(1, opts=self.FIRST), more=[menu(2, ap=1, opts=self.FIRST), menu(3, ap=2, opts=self.AFTER)])
        out = c.act(["skill Pray", "end", "skill Pray"])
        self.assertNotIn("earlier this activation", out)

    def test_more_ap_than_before_the_use_says_nothing(self):
        c, ad = core_at(menu(1, ap=1, opts=self.FIRST), more=[menu(2, ap=2, opts=self.AFTER)])
        out = c.act(["skill Pray", "skill Pray"])
        self.assertNotIn("earlier this activation", out)

    def test_control_the_same_plan_says_it(self):
        c, ad = core_at(menu(1, opts=self.FIRST), more=[menu(2, ap=1, opts=self.AFTER)])
        out = c.act(["skill Pray", "skill Pray"])
        self.assertIn("M1 used Pray earlier this activation", out)

    def test_a_later_plan_at_no_more_ap_says_nothing(self):
        # verifier item 4f: the record starts empty with each plan (a plan cannot tell an activation between); the
        # AP check alone would keep it here (1 AP <= the 2 before the use)
        c, ad = core_at(menu(1, opts=self.FIRST), more=[menu(2, ap=1, opts=self.AFTER), menu(3, ap=1, opts=self.AFTER)])
        c.act(["skill Pray"])
        out = c.act(["skill Pray"])
        self.assertNotIn("earlier this activation", out)

    def test_a_unit_selected_again_in_the_plan_says_nothing(self):
        # verifier item 4f: the activation ended without an 'end' step (its AP ran out) and the unit is selected
        # again (Endless Rage): the select_unit prompt starts a new activation's record
        sel = prompt(2, "action_select_unit", [{"code": "1", "label": "activate M1"}])
        c, ad = core_at(menu(1, opts=self.FIRST), more=[sel, menu(3, ap=1, opts=self.AFTER)])
        out = c.act(["skill Pray", "activate M1", "skill Pray"])
        self.assertEqual([a[:2] for a in ad.answers[:2]], [(1, "1"), (2, "1")], out)
        self.assertNotIn("earlier this activation", out)


class TestP7NoZeroShortfall(unittest.TestCase):
    def test_1_004_says_the_thousandth(self):
        w = Core._left_words({"claim_rim": 1.004}, "husk_1")
        self.assertIn('0.004" short', w)
        self.assertNotIn(' 0" short', w)

    def test_the_husks_line_too(self):
        v = view(husks=[{"id": "husk_6", "x": 2.4, "z": 6.1, "mine_rim": 1.004, "enemy_rim": 2.6}])
        c, ad = core_at(menu(1), view_data=v)
        self.assertIn('nearest: you 1.004" enemy 2.6"', c.state("full"))


def distract_after(evs, units):
    d = prompt(1, "distract", [{"code": "1", "label": "distract"}, {"code": "2", "label": "do not distract"}])
    d["unit"] = "M9"
    d["context"] = "target M7, damage 5"
    d["stakes"] = {"unit": "M7", "mine": True, "hp": 9, "worth": 5, "damage": 2, "attacker": "E3"}

    def on_answer(dec, code, value, ad):
        u2 = json.loads(json.dumps(units))
        u2[0]["hp"] = 4
        ad.view_data = view(units=u2)
        return {"delivered": "do not distract", "events": evs, "next": menu(2, unit="M2")}

    c, ad = core_at(d, view_data=view(units=units), on_answer=on_answer)
    return c.act(["do not distract"])


class TestP8TempestScepterPathHit(unittest.TestCase):
    """p1v_s1: "vs Stitched Corpse (Tempest Scepter) — d20=10 ... hit, rolled damage 3" then "[OPP] ... -> attack M6
    (Rogarth, the Breaker)": the [OPP] line names the declared attack's target, not the path's."""

    UNITS = [
        {"id": "M7", "card": "Stitched Corpse", "mine": True, "hp": 9, "max_hp": 9, "x": 1, "z": 1},
        {"id": "M6", "card": "Rogarth, the Breaker", "mine": True, "hp": 12, "max_hp": 16, "x": 2, "z": 1},
        {"id": "E3", "card": "Disciple of Anush-Vah", "mine": False, "hp": 8, "max_hp": 8, "x": 4, "z": 4},
    ]

    def test_a_later_path_hit_on_the_unit_is_said(self):
        evs = [
            "Blue (enemy) Disciple of Anush-Vah vs Rogarth, the Breaker — d20=20 + acc=1 = 21 vs def=14 → crit_hit, "
            "rolled damage 4",
            "Blue (enemy) Disciple of Anush-Vah vs Stitched Corpse (Tempest Scepter) — d20=10 + acc=1 = 11 vs def=8 → "
            "hit, rolled damage 3",
            "[OPP] action_choose_action -> attack M6 (Rogarth, the Breaker)",
        ]
        out = distract_after(evs, self.UNITS)
        self.assertIn("3 from a later attack (a hit)", out)

    def test_control_the_declared_attack_skips_the_path_line(self):
        units = json.loads(json.dumps(self.UNITS))
        units.append({"id": "M8", "card": "Stitched Corpse", "mine": True, "hp": 9, "max_hp": 9, "x": 3, "z": 1})
        evs = [
            "Blue (enemy) Disciple of Anush-Vah vs Stitched Corpse — d20=20 + acc=1 = 21 vs def=8 → hit, rolled damage 4",
            "Blue (enemy) Disciple of Anush-Vah vs Rogarth, the Breaker (Tempest Scepter) — d20=3 + acc=1 = 4 vs def=14 "
            "→ graze, rolled damage 1",
            "[OPP] action_choose_action -> attack M8 (Stitched Corpse)",
        ]
        out = distract_after(evs, units)
        self.assertNotIn("4 from a later attack", out)


def place(code, card, x, z, idx, excludes=()):
    o = {"card": card, "code": code, "kind": "place", "label": f"place {card}", "staged_idx": idx, "x": x, "z": z}
    if excludes:
        o["excludes"] = list(excludes)
    return o


class TestP9TypedPlacementKeepsTheExclusion(unittest.TestCase):
    """A typed position for another unit at a point the earlier placement excluded: the bases may differ in size."""

    SECOND = [
        place("5", "Auric Evenhand", -12.7, -13.9, 1, ["17"]),
        place("17", "Cabra Mauler", -13.9, -12.7, 3, ["5"]),
        {"code": "21", "kind": "done", "label": "done"},
    ]

    def third(self, opts):
        d = prompt(22, "deploy_place", opts + [{"code": "9", "kind": "done", "label": "done"}])
        d["staged"] = [{"card": "Twinblades Skirmisher", "idx": 1}, {"card": "Cabra Mauler", "idx": 2}]
        return d

    def run_plan(self, third_opts):
        c, ad = core_at(prompt(21, "deploy_place", self.SECOND), more=[self.third(third_opts)])
        out = c.act(["place Auric Evenhand@(-12.7,-13.9)", "place Twinblades Skirmisher -13.9,-12.7"])
        return out, ad

    def test_a_typed_point_not_listed_for_its_unit_stops(self):
        out, ad = self.run_plan([place("8", "Cabra Mauler", 5.0, 5.0, 2)])
        self.assertEqual([a[:2] for a in ad.answers], [(21, "5")], out)
        self.assertIn("cannot both be used", out)

    def test_control_listed_for_its_unit_there_goes(self):
        out, ad = self.run_plan([place("5", "Twinblades Skirmisher", -13.9, -12.7, 1)])
        self.assertEqual([a[:2] for a in ad.answers], [(21, "5"), (22, "5")], out)


class TestP10FreeMoveNotNamedDash(unittest.TestCase):
    """Hit and Run's free move goes before Dash (Actions.use_free_move); Single Minded keeps the AP too."""

    def test_dash_is_not_named(self):
        v = view()
        v["units"][0]["skills"] = "Dash"

        def on_answer(dec, code, value, ad):
            return {"delivered": "move", "moved_to": {"unit": "M1", "x": 1.0, "z": 2.0}, "events": [],
                    "next": ad.queue[0]}  # fmt: skip

        c, ad = core_at(menu(1), more=[menu(2, ap=2)], view_data=v, on_answer=on_answer)
        out = c.act(["move 1,2"])
        self.assertIn("(a free move, 2 AP left)", out)
        self.assertNotIn("Dash", out)


def grant(rows):
    d = prompt(80, "action_granted_move", [
        {"code": "1", "label": 'move toward husk_5 (4.4" left)', "kind": "move", "x": -8.3, "z": 11.5},
        *rows,
        {"code": "7", "label": "decline"},
    ])  # fmt: skip
    d["unit"] = "M6"
    d["ap"] = 2
    return d


def row(code, label):
    return {
        "code": code,
        "label": label,
        "kind": "move",
        "x": -5.0,
        "z": 3.0,
        "send": {"destination": [-5.0, 1.1, 3.0]},
    }


class TestP11GrantReachRow(unittest.TestCase):
    """At the grant, 'move to reach E1 melee' sent the ordinary reach_point spot; the old label was refused."""

    def run_step(self, step, rows):
        c, ad = core_at(grant(rows), reach_point={"x": 1.0, "z": 1.0, "text": "reach"})
        return c.act([step]), ad

    def test_the_new_label_form_takes_the_row(self):
        out, ad = self.run_step("move to reach E1 melee", [row("2", "move to reach E1 melee")])
        self.assertEqual(ad.answers[0][:2], (80, "2"), out)
        self.assertFalse([q for q in ad.queries if q[0] == "reach_point"])

    def test_the_old_label_typed_verbatim_takes_the_row(self):
        out, ad = self.run_step("move to reach E1 (melee)", [row("2", "move to reach E1 (melee)")])
        self.assertEqual(ad.answers[0][:2], (80, "2"), out)

    def test_the_kind_picks_between_two_rows(self):
        rows = [row("2", "move to reach E1 melee"), row("3", "move to reach E1 ranged")]
        out, ad = self.run_step("move to reach E1 ranged", rows)
        self.assertEqual(ad.answers[0][:2], (80, "3"), out)
        out, ad = self.run_step("move to reach E1", rows)
        self.assertEqual(ad.answers, [], out)
        self.assertIn("'move to reach E1 melee' or 'move to reach E1 ranged'", out)

    def test_the_rows_stop_holds(self):
        r = dict(row("2", "move to reach E1 melee"), stops=[{"text": "M6 leaves its engagement: E2 free hit, kill 60%",
                                                             "kind": "free_hit"}])  # fmt: skip
        out, ad = self.run_step("move to reach E1 melee", [r])
        self.assertEqual(ad.answers, [], out)
        self.assertIn("kill 60%", out)

    def test_control_no_row_for_the_enemy_asks_the_reach_point(self):
        out, ad = self.run_step("move to reach E2", [row("2", "move to reach E1 melee")])
        self.assertTrue([q for q in ad.queries if q[0] == "reach_point"], out)

    def test_a_bare_step_with_one_row_takes_it(self):
        # verifier item 4b: no kind typed and one grant row for the enemy: that row
        out, ad = self.run_step("move to reach E1", [row("2", "move to reach E1 melee")])
        self.assertEqual(ad.answers[0][:2], (80, "2"), out)
        self.assertFalse([q for q in ad.queries if q[0] == "reach_point"])


def field_row(code, label, target, kind):
    """A grant reach row as the Lua side sends it: its enemy and attack kind as fields (agent_view reach_target /
    reach_kind)."""
    return dict(row(code, label), reach_target=target, reach_kind=kind)


class TestReachRowFields(unittest.TestCase):
    """Verifier item 5: the bridge selects a grant reach row by its reach_target / reach_kind fields, the label parse
    only for an older game side that sends neither."""

    def run_step(self, step, rows):
        c, ad = core_at(grant(rows), reach_point={"x": 1.0, "z": 1.0, "text": "reach"})
        return c.act([step]), ad

    def test_the_fields_pick_the_row_whatever_the_label(self):
        # labels the regex cannot read: the fields alone name the enemy and the kind
        rows = [field_row("2", "reach spot A", "E1", "melee"), field_row("3", "reach spot B", "E1", "ranged")]
        out, ad = self.run_step("move to reach E1 ranged", rows)
        self.assertEqual(ad.answers[0][:2], (80, "3"), out)
        self.assertFalse([q for q in ad.queries if q[0] == "reach_point"])

    def test_the_fields_win_over_the_label(self):
        # the label names E1 melee; the fields say E2 ranged: the step for E2 ranged takes the row
        rows = [field_row("2", "move to reach E1 melee", "E2", "ranged")]
        out, ad = self.run_step("move to reach E2 ranged", rows)
        self.assertEqual(ad.answers[0][:2], (80, "2"), out)
        self.assertFalse([q for q in ad.queries if q[0] == "reach_point"])

    def test_two_rows_by_field_and_a_bare_step_asks_which(self):
        rows = [field_row("2", "reach spot A", "E1", "melee"), field_row("3", "reach spot B", "E1", "ranged")]
        out, ad = self.run_step("move to reach E1", rows)
        self.assertEqual(ad.answers, [], out)
        self.assertIn("'move to reach E1 melee' or 'move to reach E1 ranged'", out)


def hit_window(**st):
    d = prompt(5, "damage_absorb", [{"code": "1", "label": "absorb"}, {"code": "2", "label": "decline"}])
    d["unit"] = "M2"
    d["stakes"] = dict({"unit": "M1", "mine": True, "hp": 5, "worth": 4, "damage": 3, "attacker": "E1"}, **st)
    return d


class TestP12RendAfterTheHit(unittest.TestCase):
    """L11: `lethal` stays the hit's own; the Lua stakes carry `rend` (a number) and `rend_lethal`."""

    def test_at_stake_says_the_rend_kill(self):
        out = Core(Fake([hit_window(rend=3, rend_lethal=True)])).wait_for_turn(1)
        self.assertIn("damage 3, then Rend 3 (LETHAL with the Rend)", out)
        self.assertNotIn("damage 3 (LETHAL)", out)

    def test_the_guard_wakes_on_the_rend_kill(self):
        ad = Fake([hit_window(rend=3, rend_lethal=True), menu(2)])
        c = Core(ad)
        c.orders.set("decline damage_absorb always")
        out = c.wait_for_turn(1)
        self.assertEqual(ad.answers, [], out)
        self.assertIn("the hit and the Rend after it are LETHAL to M1", out)

    def test_the_guard_names_the_carrier_on_the_rend_kill(self):
        ad = Fake([hit_window(rend=3, rend_lethal=True, carrier=True), menu(2)])
        c = Core(ad)
        c.orders.set("decline damage_absorb always")
        self.assertIn("M1 is your relic carrier", c.wait_for_turn(1))

    def test_control_an_older_game_side_reads_as_before(self):
        out = Core(Fake([hit_window()])).wait_for_turn(1)
        self.assertNotIn("Rend", out)
        self.assertNotIn("LETHAL", out)

    def test_control_a_lethal_hit_says_no_rend(self):
        out = Core(Fake([hit_window(damage=6, lethal=True, rend=3)])).wait_for_turn(1)
        self.assertIn("damage 6 (LETHAL)", out)
        self.assertNotIn("then Rend", out)


class TestP15OldNormalName(unittest.TestCase):
    def test_reads_as_a_name(self):
        self.assertEqual(bot_level_name("normal"), "old Normal (key normal, not in the menu)")
        self.assertNotIn("dropped", f"against the {bot_level_name('normal')} bot")


class TestP17ZeroHealScrubTwoDeep(unittest.TestCase):
    def test_the_next_round_tail_keeps_the_scrub(self):
        t = ("M3 (on activation: Regeneration +2 (hp 9 -> 9); Decaying 2 (hp 9 -> 7; its activation next round defeats "
             "it (every unit activates each round) unless healed first)) next")  # fmt: skip
        out = _zero_effects(t)
        self.assertNotIn("Regeneration +2", out)
        self.assertIn("(every unit activates each round) unless healed first)) next", out)


class TestP18Glossary(unittest.TestCase):
    LINE = ('- **Hard**: the chat agent playing through the connector (Claude today; in-game text says "the agent" where '
            "other providers may plug in later); not a Lua bot.")  # fmt: skip

    def test_the_block_is_identical_in_the_four_pages(self):
        blocks = []
        for rel in (
            "docs/TODO.md",
            "docs/decisions.md",
            "docs/dev/agent_bridge.md",
            "docs/dev/seeker_guides_framework.md",
        ):
            text = (ROOT / rel).read_text(encoding="utf-8")
            self.assertIn(self.LINE, text, rel)
            i = text.index("- **Easy**: the scripted Lua bot")
            blocks.append([ln.strip() for ln in text[i:].splitlines()[:3]])
        self.assertTrue(all(b == blocks[0] for b in blocks), blocks)

    def test_stale_lines_gone(self):
        self.assertNotIn("the Hard bot's feeding", (ROOT / "docs/dev/agent_bridge.md").read_text(encoding="utf-8"))
        self.assertIn("Hard pairs Claude, which plays Blue", (ROOT / "docs/release/author_handoff.md").read_text(
            encoding="utf-8").replace("\n  ", " "))  # fmt: skip


class TestP19ThrowerStopOnANamedTarget(unittest.TestCase):
    """S259 stops the thrower row whose engaged enemies' free hits can defeat it (its `stops`); the step's own target
    ('cast Rebounding Throw on M2, E1') sent that row unchecked."""

    def test_the_named_thrower_stops(self):
        mn = menu(1, opts=[{"code": "2", "label": "cast Rebounding Throw [0AP] [2 echo]", "kind": "spell",
                            "card": "Rebounding Throw"}, {"code": "4", "label": "end activation", "kind": "end"}])  # fmt: skip
        fh = "M2 leaves its engagement: E3 gets a free hit, kill 55%; a thrower defeated first does not throw"
        ally = prompt(2, "action_select_spell_target", [
            {"code": "1", "label": "target M2 (Auric Evenhand)", "target": "M2", "stops": [{"text": fh, "kind": "free_hit"}]},
            {"code": "2", "label": "cancel"},
        ])  # fmt: skip
        c, ad = core_at(mn, more=[ally])
        out = c.act(["cast Rebounding Throw on M2, E1"])
        self.assertEqual([a[:2] for a in ad.answers], [(1, "2")], out)
        self.assertIn("kill 55%", out)
        self.assertIn("STOPPED at step 1's target", out)


if __name__ == "__main__":
    unittest.main()
