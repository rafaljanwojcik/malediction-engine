"""Unit tests for the agent bridge core against a scripted fake adapter.

python -m unittest discover -s scripts/agent_bridge/tests -v
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from adapter import GameAdapter  # noqa: E402
from core import Core  # noqa: E402


def menu(i, unit="M1", ap=2, opts=None):
    opts = opts or [
        {"code": "1", "label": "move", "kind": "move", "x": 1.0, "z": 2.0},
        {"code": "2", "label": "attack E1 (Knight)", "kind": "attack", "target": "E1"},
        {"code": "3", "label": "cast Fireball", "kind": "spell", "card": "Fireball"},
        {"code": "4", "label": "end activation", "kind": "end"},
    ]
    return {
        "status": "decision",
        "id": i,
        "seat": "player1",
        "type": "action_choose_action",
        "unit": unit,
        "ap": ap,
        "options": opts,
    }


def prompt(i, ty, opts):
    return {"status": "decision", "id": i, "seat": "player1", "type": ty, "options": opts}


VIEW = {
    "round": 2,
    "phase": "action",
    "me": {
        "seat": "player1",
        "mastery": 3,
        "echo": 4,
        "deck": 20,
        "hand": [{"card": "Fireball", "type": "channel", "cost": 3}],
    },
    "opp": {"seat": "player2", "mastery": 5, "echo": 2, "hand_size": 4, "deck": 18},
    "units": [
        {"id": "M1", "card": "Knight", "mine": True, "hp": 10, "max_hp": 12, "x": 1, "z": 1},
        {"id": "E1", "card": "Raider", "mine": False, "hp": 6, "max_hp": 12, "x": 4, "z": 4},
    ],
    "husks": [],
}


class Fake(GameAdapter):
    """A scripted game: `queue` is the decisions decision() returns in turn; `on_answer(dec, code, value)`
    returns the adapter's reply to an answer (its "next" decision included)."""

    def __init__(self, queue, on_answer=None):
        self.queue = list(queue)
        self.answers = []
        self.on_answer = on_answer
        self.view_data = dict(VIEW)
        self.views = []
        self.queries = []
        self.query_reply = {}

    def start(self):
        pass

    def decision(self, timeout_s=50.0):
        if not self.queue:
            return {"status": "waiting"}
        return self.queue[0]

    def answer(self, dec_id, code=None, value=None, timeout_s=50.0, auto=None):
        self.autos = getattr(self, "autos", []) + [auto]
        dec = self.queue.pop(0) if self.queue and self.queue[0].get("id") == dec_id else None
        self.answers.append((dec_id, code, value))
        if self.on_answer:
            r = self.on_answer(dec, code, value, self)
            if r is not None:
                return r
        nxt = self.queue[0] if self.queue else {"status": "waiting"}
        return {"delivered": code or value, "events": [], "next": nxt}

    def view(self, active=None, full=False):
        self.views.append((active, full))
        return self.view_data

    def query(self, op, **kw):
        self.queries.append((op, kw))
        return self.query_reply.get(op, {})

    def stop(self):
        pass


class TestCore(unittest.TestCase):
    def test_auto_answers_routine_and_single_option_prompts(self):
        ad = Fake(
            [
                prompt(1, "die_roll", [{"code": "1", "label": "d20"}, {"code": "2", "label": "reroll"}]),
                dict(prompt(2, "relic_claim_order", [{"code": "1", "label": "only answer"}]), forced=True),
                menu(3),
            ]
        )
        core = Core(ad)
        text = core.wait_for_turn(5)
        # S180: the number counts the decisions SHOWN to this seat (the two auto-answered ones take none)
        self.assertIn("DECISION #1", text)
        self.assertEqual(core.stats["auto_answers"], 2)
        self.assertEqual([a[0] for a in ad.answers], [1, 2])
        self.assertEqual(ad.autos, ["auto", "auto"])
        self.assertEqual(core.stats["wakeups"], 1)

    def test_a_single_option_the_bot_chose_is_never_auto_answered(self):
        # the bot's list held one answer (its own choice) but the engine has more: the agent decides
        ad = Fake([prompt(1, "damage_absorb", [{"code": "1", "label": "decline", "kind": "decline"}]), menu(2)])
        core = Core(ad)
        text = core.wait_for_turn(5)
        self.assertIn("DECISION #1 damage_absorb", text)
        self.assertEqual(ad.answers, [])

    def test_waiting(self):
        core = Core(Fake([]))
        self.assertIn("waiting", core.wait_for_turn(1))

    def test_plan_runs_to_the_end(self):
        ad = Fake(
            [
                menu(1),
                menu(2, ap=1),
                menu(3, ap=0),
                prompt(
                    4,
                    "action_select_unit",
                    [{"code": "1", "label": "activate M2"}, {"code": "2", "label": "activate M3"}],
                ),
            ]
        )
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["move 1,2", "attack E1", "end"])
        self.assertIn("plan done", out)
        self.assertEqual([a[1] for a in ad.answers], ["1", "2", "4"])
        # S180: the number counts the decisions SHOWN to this seat (a plan's inner steps take none)
        self.assertIn("DECISION #2 action_select_unit", out)

    def test_plan_stops_on_a_refusal_with_the_reason(self):
        def refuse(dec, code, value, ad):
            if code == "2":
                return {
                    "delivered": "attack E1",
                    "refused": True,
                    "reason": "[decision] target out of range, re-prompting",
                    "events": [],
                    "next": menu(9),
                }
            return None

        ad = Fake([menu(1), menu(2)], refuse)
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["attack E1", "end"])
        self.assertIn("REFUSED at step 1", out)
        self.assertIn("out of range", out)
        self.assertEqual(len(ad.answers), 1)
        self.assertIn("OPTIONS:", out)

    def test_plan_stops_at_an_unexpected_prompt(self):
        ad = Fake(
            [
                menu(1),
                prompt(2, "swift_window", [{"code": "1", "label": "decline"}, {"code": "2", "label": "cast Ward"}]),
                menu(3),
            ]
        )
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["move 1,2", "end"])
        self.assertIn("STOPPED before step 2", out)
        self.assertEqual(len(ad.answers), 1)
        self.assertIn("swift_window", out)

    def test_plan_stops_when_its_target_is_gone(self):
        opts = [
            {"code": "1", "label": "move", "kind": "move", "x": 1.0, "z": 2.0},
            {"code": "2", "label": "end activation", "kind": "end"},
        ]
        ad = Fake([menu(1, opts=opts)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["attack E2", "end"])
        self.assertIn("STOPPED at step 1", out)
        self.assertIn("no attack on E2", out)
        self.assertEqual(ad.answers, [])

    def test_a_cast_answers_its_own_target_prompt(self):
        tgt = prompt(
            2,
            "action_select_spell_target",
            [{"code": "1", "label": "E2", "target": "E2"}, {"code": "2", "label": "E1", "target": "E1"}],
        )
        ad = Fake([menu(1), tgt, menu(3), menu(4, ap=0)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["cast Fireball on E1", "end"])
        self.assertIn("plan done", out)
        self.assertEqual([(a[0], a[1]) for a in ad.answers], [(1, "3"), (2, "2"), (3, "4")])

    def test_a_plan_may_start_by_choosing_the_unit_to_activate(self):
        sel = prompt(
            1, "action_select_unit", [{"code": "1", "label": "activate M1"}, {"code": "2", "label": "activate M2"}]
        )
        ad = Fake(
            [
                sel,
                menu(2, unit="M2"),
                menu(3, unit="M2", ap=1),
                prompt(
                    4,
                    "action_select_unit",
                    [{"code": "1", "label": "activate M1"}, {"code": "2", "label": "activate M3"}],
                ),
            ]
        )
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["2", "attack E1", "end"])
        self.assertIn("plan done", out)
        self.assertEqual([(a[0], a[1]) for a in ad.answers], [(1, "2"), (2, "2"), (3, "4")])

    def test_a_plan_goes_on_through_prompts_its_next_step_names(self):
        first = prompt(
            1, "action_first_activator", [{"code": "1", "label": "I go first"}, {"code": "2", "label": "defer"}]
        )
        sel = prompt(
            2,
            "action_select_unit",
            [{"code": "1", "label": "activate M1 (Knight)"}, {"code": "2", "label": "activate M2 (Priest)"}],
        )
        ad = Fake(
            [
                first,
                sel,
                menu(3, unit="M2"),
                prompt(
                    4,
                    "action_select_unit",
                    [{"code": "1", "label": "activate M1 (Knight)"}, {"code": "2", "label": "activate M3"}],
                ),
            ]
        )
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["I go first", "activate M2", "end"])
        self.assertIn("plan done", out)
        self.assertEqual([(a[0], a[1]) for a in ad.answers], [(1, "1"), (2, "2"), (3, "4")])

    def test_a_positional_code_is_refused_once_the_menu_changed(self):
        sel = prompt(
            1, "action_select_unit", [{"code": "1", "label": "activate M1"}, {"code": "2", "label": "activate M2"}]
        )
        ad = Fake([sel, menu(2, unit="M1"), menu(3, unit="M1", ap=1)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["1", "2"])
        self.assertIn("STOPPED at step 2", out)
        self.assertIn("a menu you have not seen", out)
        self.assertEqual(len(ad.answers), 1)

    def test_a_target_prompt_is_never_auto_answered(self):
        tgt = prompt(1, "action_select_spell_target", [{"code": "1", "label": "cancel"}])
        ad = Fake([tgt])
        core = Core(ad)
        out = core.wait_for_turn(1)
        self.assertIn("DECISION #1 action_select_spell_target", out)
        self.assertEqual(core.stats["auto_answers"], 0)
        self.assertEqual(ad.answers, [])

    def test_the_terrain_comes_once_and_the_win_race_is_loud(self):
        v = dict(
            VIEW,
            opp=dict(VIEW["opp"], mastery=31),
            terrain=[
                {
                    "name": "Noxious Fleshgardens",
                    "x": 0,
                    "z": 0,
                    "r": 6,
                    "skills": ["Hazardous 3"],
                    "regions": [{"kind": "tall", "x": 1, "z": 2, "r": 1.5}],
                }
            ],
            husks=[
                {
                    "id": "husk_2",
                    "x": 3,
                    "z": 4,
                    "mine_rim": 5,
                    "enemy_rim": 0.4,
                    "mine": [],
                    "theirs": ["E1"],
                    "blocked": ["M1 enemy unit near husk"],
                }
            ],
        )
        ad = Fake([menu(1), menu(2, ap=1)])
        ad.view_data = v
        core = Core(ad)
        first = core.wait_for_turn(1)
        self.assertIn("Noxious Fleshgardens", first)
        self.assertIn("Hazardous 3", first)
        self.assertNotIn("ENEMY WINS", first)  # round 9: no finality label
        self.assertIn("ENEMY CAN CLAIM with E1", first)
        self.assertIn("blocked: M1 enemy unit near husk", first)
        self.assertEqual([f for _, f in ad.views], [True])
        out = core.act(["move 1,2"])
        self.assertNotIn("Noxious Fleshgardens", out)
        self.assertEqual([f for _, f in ad.views], [True, False])

    def test_every_prompt_is_explained(self):
        pr = prompt(
            1, "andravons_protection", [{"code": "1", "label": "discard Ward"}, {"code": "2", "label": "decline"}]
        )
        pr["about"], pr["about_text"] = "Andravon", "Prevent the damage ... (card text)"
        core = Core(Fake([pr]))
        out = core.wait_for_turn(1)
        self.assertIn("ASKED: Andravon's Protection", out)
        self.assertIn("ABOUT Andravon: Prevent the damage", out)

    def test_a_raw_move_point_is_sent_as_a_value(self):
        ad = Fake([menu(1), menu(2, ap=1)])
        core = Core(ad)
        core.wait_for_turn(1)
        core.act(["move 5.5,-3"])
        self.assertEqual(ad.answers[0][2], {"action": "move", "destination": [5.5, 1.1, -3.0]})

    def test_later_views_repeat_only_what_changed(self):
        ad = Fake([menu(1), menu(2, ap=1)])
        core = Core(ad)
        first = core.wait_for_turn(1)
        self.assertIn("E1 Raider", first)
        ad.view_data = dict(VIEW, units=[VIEW["units"][0], dict(VIEW["units"][1], hp=2)])
        out = core.act(["attack E1"])
        self.assertIn("E1 hp 2/12", out)
        self.assertNotIn("M1 Knight", out)

    # ---------------------------------------------------------------- round 3
    def test_activate_m1_never_names_m11(self):
        sel = prompt(
            1,
            "action_select_unit",
            [{"code": "1", "label": "activate M11 (Ogre)"}, {"code": "2", "label": "activate M1 (Knight)"}],
        )
        ad = Fake([sel, menu(2, unit="M1")])
        core = Core(ad)
        core.wait_for_turn(1)
        core.act(["activate M1"])
        self.assertEqual(ad.answers[0][1], "2")
        sel2 = prompt(1, "action_select_unit", [{"code": "1", "label": "activate M11 (Ogre)"}])
        sel2["options"].append({"code": "2", "label": "activate M2"})
        ad2 = Fake([sel2])
        core2 = Core(ad2)
        core2.wait_for_turn(1)
        out = core2.act(["activate M1"])
        self.assertIn("no option named", out)
        self.assertEqual(ad2.answers, [])

    def test_a_step_is_never_played_by_another_unit(self):
        # the cast ends M1's activation; the bot plays; M2 (the last unit) is auto-activated: 'move' must stop
        ad = Fake([menu(1, unit="M1"), menu(2, unit="M2")])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["cast Fireball", "move 1,2"])
        self.assertIn("M1's activation ended", out)
        self.assertEqual(len(ad.answers), 1)

    def test_an_auto_activated_unit_satisfies_its_activate_step(self):
        ad = Fake([menu(1, unit="M1"), menu(2, unit="M2"), menu(3, unit="M2", ap=1)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["end", "activate M2", "attack E1"])
        self.assertIn("already active", out)
        self.assertEqual([a[1] for a in ad.answers], ["4", "2"])

    def test_a_plan_stops_at_an_activation_boundary_when_the_enemy_struck(self):
        sel = prompt(
            2, "action_select_unit", [{"code": "1", "label": "activate M2"}, {"code": "2", "label": "activate M3"}]
        )

        def hit(dec, code, value, ad):
            if dec and dec["id"] == 1:
                return {"delivered": "end", "events": [], "alarm": ["M2 took 4 damage", "M3 engaged"], "next": sel}
            return None

        ad = Fake([menu(1, unit="M1"), sel, menu(3, unit="M2")], hit)
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["end", "activate M2", "end"])
        self.assertIn("the enemy acted against you: M2 took 4 damage; M3 engaged", out)
        self.assertEqual(len(ad.answers), 1)

    def test_end_all_ends_every_remaining_activation_and_stops_when_struck(self):
        def sel(i, a, b):
            x = prompt(i, "action_select_unit", [{"code": "1", "label": "activate " + a}])
            x["options"].append({"code": "2", "label": "activate " + b})
            x["round"] = 2
            return x

        def m(i, u):
            x = menu(i, unit=u)
            x["round"] = 2
            return x

        def queue():
            return [m(1, "M1"), sel(2, "M2", "M3"), m(3, "M2"), sel(4, "M3", "M4"), m(5, "M3")]

        dep = prompt(6, "deploy_select", [{"code": "1", "label": "stage Knight"}, {"code": "2", "label": "done"}])
        dep["round"] = 3
        ad = Fake(queue() + [dep])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act("end all!")
        self.assertEqual([a[0] for a in ad.answers], [1, 2, 3, 4, 5])
        # S180: the number counts the decisions SHOWN to this seat (the 'end all' answers take none)
        self.assertIn("DECISION #2 deploy_select", out)

        def hit(dec, code, value, ad):
            if dec and dec["id"] == 3:
                return {"delivered": "end", "events": [], "alarm": ["M1 defeated"], "next": ad.queue[0]}
            return None

        ad2 = Fake(queue(), hit)
        core2 = Core(ad2)
        core2.wait_for_turn(1)
        out2 = core2.act("end all!")
        self.assertIn("STOPPED in 'end all': the enemy acted against you: M1 defeated", out2)
        self.assertEqual([a[0] for a in ad2.answers], [1, 2, 3])

    def test_every_enemy_is_listed_in_every_view(self):
        ad = Fake([menu(1), menu(2, ap=1)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["move 1,2"])  # nothing changed
        # round 14 (review11d section 10, brief item 6): the whole roster at a round's first view, then only the
        # units that changed; nothing changed here, so no roster line
        self.assertNotIn("ENEMIES:", out)
        moved = [dict(VIEW["units"][0]), dict(VIEW["units"][1], x=5)]
        ad.view_data = dict(VIEW, units=moved)
        ad.queue = [menu(5), menu(6, ap=1)]
        core.cur = menu(5)
        self.assertIn("ENEMIES: E1 hp 6/12 @(5,4) | YOURS: as before (units not named: as in your last reply)",
                      core.act(["move 1,2"]))  # fmt: skip
        ad.view_data = dict(VIEW)
        # round 13 (efficiency, review10a/b): the HUSKS line is repeated while a husk is open; with none open (here
        # no husk at all) only when it changes
        self.assertNotIn("HUSKS", out)
        h = {"id": "husk_1", "x": 3, "z": 4, "mine_rim": 9, "enemy_rim": 4}
        ad.view_data = dict(VIEW, husks=[h])
        ad.queue = [menu(3), menu(4, ap=1)]
        # round 14: a new husk is shown when it appears; an unchanged open husk is not repeated
        self.assertIn("HUSKS: husk_1", core.wait_for_turn(1))
        self.assertNotIn("HUSKS", core.act(["move 1,2"]))

    def test_husks_used_and_could_claim_warnings(self):
        h2 = {"id": "husk_2", "x": 3, "z": 4, "mine_rim": 9, "enemy_rim": 4, "mine": [], "theirs": []}
        h2.update({"blocked": [], "could": ["E1"]})
        v = dict(VIEW, opp=dict(VIEW["opp"], mastery=38), husks=[{"id": "husk_1", "used": True, "by": "enemy"}, h2])
        ad = Fake([menu(1)])
        ad.view_data = v
        out = Core(ad).wait_for_turn(1)
        self.assertIn("claimed, used up: husk_1 (enemy)", out)
        self.assertIn("in claim range after moves: E1", out)
        self.assertNotIn("WINS", out)
        self.assertIn("a relic carrier or a Clumsy unit cannot claim", out)  # the full view

    def test_place_x_z_is_sent_as_a_point_and_place_near_asks_the_engine(self):
        opts = [{"code": "1", "label": "place Knight @(9.5,-0.2)", "kind": "place", "x": 9.5, "z": -0.2}]
        ad = Fake([prompt(1, "deploy_place", opts), prompt(2, "deploy_place", opts), menu(3)])
        core = Core(ad)
        core.wait_for_turn(1)
        core.act(["place 5.2,11"])
        self.assertEqual(ad.answers[0][2], {"staged_idx": 1, "position": [5.2, 11.0]})
        ad.query_reply["place_near"] = {"x": 9.5, "z": -0.2}
        core.act(["place near M3"])
        self.assertEqual(ad.answers[1][1], "1")
        self.assertEqual(ad.queries[-1], ("place_near", {"unit": "M3", "name": None}))

    def test_a_hazardous_move_is_said_avoided_or_stopped(self):
        ad = Fake([menu(1), menu(2, ap=1), menu(3, ap=0)])
        ad.query_reply["check_move"] = {"valid": True, "hazard": 3, "hp": 3}
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["move 5,5"])
        self.assertIn("crosses Hazardous 3 and M1 has 3 hp", out)
        self.assertEqual(ad.answers, [])
        out = core.act(["move 5,5!"])
        self.assertEqual(ad.answers[0][2], {"action": "move", "destination": [5.0, 1.1, 5.0]})
        ad.query_reply["check_move"] = {"valid": True, "hazard": 3, "hp": 3, "around": {"x": 6.0, "z": 4.0}}
        out = core.act(["move 5,5"])
        self.assertEqual(ad.answers[1][2], {"action": "move", "destination": [6.0, 1.1, 4.0]})
        self.assertIn("going around", out)

    def test_prompt_info_and_context_are_shown(self):
        pr = prompt(1, "deploy_select", [{"code": "1", "label": "stage Knight"}, {"code": "2", "label": "done"}])
        pr["info"] = "zone: within 6 of the corner (15,15). Units in hand: Rogarth (9): costs 9, echo 4"
        pr["context"] = "target E3, damage 3"
        pr["no_target"] = ["Rebounding Throw"]
        out = Core(Fake([pr])).wait_for_turn(1)
        self.assertIn("INFO: zone: within 6", out)
        self.assertIn("Rogarth (9): costs 9, echo 4", out)
        self.assertIn("CONTEXT: target E3, damage 3", out)
        self.assertIn("NOT OFFERED (no valid target now): Rebounding Throw", out)

    # ---------------------------------------------------------------- round 4: standing orders
    def _absorb(self, i, dmg, hp, cost, decides=False, lethal=False):
        d = prompt(
            i,
            "damage_absorb",
            [
                {"code": "1", "label": "absorb (Protection)", "kind": "absorb"},
                {"code": "2", "label": "decline", "kind": "decline"},
            ],
        )
        d["stakes"] = {"unit": "M2", "hp": hp, "damage": dmg, "cost": cost, "lethal": lethal, "decides": decides}
        return d

    def test_an_order_answers_a_covered_prompt_and_says_so(self):
        ad = Fake([self._absorb(1, 4, 9, 6), menu(2)])
        core = Core(ad)
        core.orders.set("absorb if saves 3 on cost 5")
        out = core.wait_for_turn(5)
        self.assertEqual(ad.answers[0][:2], (1, "1"))
        self.assertEqual(ad.autos, ["order"])
        self.assertIn("STANDING ORDERS DID: absorbed for M2", out)
        # S180: the number counts the decisions SHOWN to this seat (an order's answer takes none)
        self.assertIn("DECISION #1", out)

    def test_an_order_declines_what_its_rule_rejects(self):
        ad = Fake([self._absorb(1, 2, 9, 6), menu(2)])
        core = Core(ad)
        core.orders.set("absorb if saves 3 on cost 5")
        core.wait_for_turn(5)
        self.assertEqual(ad.answers[0][:2], (1, "2"))

    def test_with_no_orders_every_choice_wakes_the_agent(self):
        ad = Fake([self._absorb(1, 4, 9, 6), menu(2)])
        out = Core(ad).wait_for_turn(5)
        self.assertIn("DECISION #1 damage_absorb", out)
        self.assertEqual(ad.answers, [])

    def test_a_prompt_no_order_covers_wakes_the_agent(self):
        ad = Fake([self._absorb(1, 4, 9, 6), menu(2)])
        core = Core(ad)
        core.orders.set("retaliate always; push max")
        out = core.wait_for_turn(5)
        self.assertIn("DECISION #1 damage_absorb", out)
        self.assertEqual(ad.answers, [])

    def test_a_game_deciding_prompt_always_wakes_the_agent(self):
        ad = Fake([self._absorb(1, 9, 3, 9, decides=True, lethal=True), menu(2)])
        core = Core(ad)
        core.orders.set("absorb always")
        out = core.wait_for_turn(5)
        self.assertIn("DECISION #1 damage_absorb", out)
        self.assertNotIn("DECIDES", out)  # round 9: the stakes as facts, still waking the agent
        self.assertEqual(ad.answers, [])

    def test_a_swift_order_keeps_the_echo_reserve(self):
        def sw(i, echo):
            d = prompt(
                i,
                "swift_reaction",
                [
                    {
                        "code": "1",
                        "label": "cast Shield of Andravos (4)",
                        "kind": "swift",
                        "card": "Shield of Andravos",
                    },
                    {"code": "2", "label": "decline", "kind": "decline"},
                ],
            )
            d["stakes"] = {"unit": "M1", "seeker": True, "mine": True, "echo": echo, "damage": 6, "hp": 18}
            return d

        ad = Fake([sw(1, 7), sw(2, 5), menu(3)])
        core = Core(ad)
        core.orders.set("swift shield of andravos vs seeker; reserve 2")
        out = core.wait_for_turn(5)
        # 7-4 >= 2 casts; 5-4 < 2 cannot cast: round 14 (the guard) the order's decline of a window on the Seeker
        # woke the agent instead of declining. Amended in round 16 (review13a E10): 6 damage on an 18-hp Seeker is a
        # known, non-lethal hit: the guard no longer holds it, the order declines it
        self.assertEqual([a[1] for a in ad.answers], ["1", "2"])
        self.assertNotIn("ORDER HELD", out)
        self.assertIn("cast Shield of Andravos for M1", out)

    def test_orders_apply_to_a_prompt_inside_a_plan(self):
        ad = Fake([menu(1), self._absorb(2, 4, 9, 6), menu(3, ap=1)])
        core = Core(ad)
        core.orders.set("absorb if saves 3 on cost 5")
        core.wait_for_turn(5)
        out = core.act(["move 1,2", "attack E1"])
        self.assertIn("plan done", out)
        self.assertEqual([a[0] for a in ad.answers], [1, 2, 3])

    def test_bad_orders_are_named(self):
        out = Core(Fake([])).orders.set("absorb sometimes; reserve 3")
        self.assertIn("NOT UNDERSTOOD: absorb sometimes", out)
        self.assertIn("reserve 3", out)

    def test_ending_with_ap_and_a_legal_attack_warns(self):
        ad = Fake([menu(1), menu(2, unit="M2")])
        core = Core(ad)
        core.wait_for_turn(5)
        # amended round 17 (review14d M13): the after-the-end WARNING is dropped (it could change nothing)
        out = core.act(["end"])
        self.assertNotIn("ends with 2 AP while legal", out)

    def test_game_over_says_who_won_for_this_seat(self):
        over = {"status": "over", "winner": "player2", "reason": "mastery", "round": 7, "mastery": {}}
        ad = Fake([menu(1)])
        core = Core(ad)
        core.wait_for_turn(5)
        self.assertIn("YOU LOST", core._decision_text(over))
        self.assertIn("YOU WON", core._decision_text(dict(over, winner="player1")))

    # ---------------------------------------------------------------- round 5
    def test_end_all_stops_before_ending_a_unit_with_a_legal_attack(self):
        ad = Fake([menu(1, unit="M1"), menu(2, unit="M2")])
        core = Core(ad)
        core.wait_for_turn(5)
        out = core.act("end all")
        self.assertIn("STOPPED in 'end all' at M1 (2 AP): still legal attack E1 (Knight)", out)
        self.assertEqual(ad.answers, [])

    def test_orders_come_as_a_list_lines_semicolons_or_commas(self):
        o = Core(Fake([])).orders
        out = o.set(["absorb never", "retaliate always"])
        # round 14: each order is listed with the windows it covers
        self.assertIn("absorb never [damage_absorb prompts]; retaliate always [retaliation offers]", out)
        out = o.set("push max, claim first; legacy relentless_surge never\ndecline necrophage always")
        self.assertNotIn("NOT UNDERSTOOD", out)
        self.assertEqual(o.prompts, {"relentless_surge": "never", "necrophage": "never"})

    def test_a_legacy_order_declines_its_prompt(self):
        pr = prompt(1, "relentless_surge", [{"code": "1", "label": "discard Ward"}, {"code": "2", "label": "decline"}])
        ad = Fake([pr, menu(2)])
        core = Core(ad)
        core.orders.set("legacy relentless_surge never")
        out = core.wait_for_turn(5)
        self.assertEqual(ad.answers[0][:2], (1, "2"))
        self.assertIn("relentless_surge: decline (standing order)", out)

    def test_equip_by_name(self):
        opts = [
            {
                "code": "1",
                "label": "equip Shadow Shroud (2) on M1 (X)",
                "kind": "equip",
                "card": "Shadow Shroud",
                "target": "M1",
            },
            {
                "code": "2",
                "label": "equip Shadow Shroud (2) on M2 (Y)",
                "kind": "equip",
                "card": "Shadow Shroud",
                "target": "M2",
            },
            {"code": "3", "label": "done", "kind": "done"},
        ]
        ad = Fake([prompt(1, "deploy_equip_select", opts), menu(2)])
        core = Core(ad)
        core.wait_for_turn(5)
        core.act(["equip Shadow Shroud on M2"])
        self.assertEqual(ad.answers[0][1], "2")

    def test_a_charge_step_answers_its_own_target_prompt(self):
        tgt = prompt(
            2,
            "action_select_charge_target",
            [{"code": "1", "label": "E2", "target": "E2"}, {"code": "2", "label": "E1", "target": "E1"}],
        )
        opts = [
            {"code": "1", "label": "charge E1", "kind": "charge", "target": "E1"},
            {"code": "2", "label": "end", "kind": "end"},
        ]
        ad = Fake([menu(1, opts=opts), tgt, menu(3, ap=0)])
        core = Core(ad)
        core.wait_for_turn(5)
        out = core.act(["charge E1"])
        self.assertIn("plan done", out)
        self.assertEqual([(a[0], a[1]) for a in ad.answers], [(1, "1"), (2, "2")])

    def test_a_raw_move_step_says_where_the_unit_ended(self):
        def mv(dec, code, value, ad):
            return {
                "delivered": "value",
                "events": [],
                "moved_to": {"unit": "M1", "x": 5.5, "z": -3.0},
                "next": ad.queue[0],
            }

        ad = Fake([menu(1), menu(2, ap=1)], mv)
        core = Core(ad)
        core.wait_for_turn(5)
        out = core.act(["move 5.5,-3"])
        self.assertIn("M1 moved to (5.5,-3)", out)

    def test_a_public_effect_is_a_separate_possibility_and_still_warns(self):
        h = {"id": "husk_1", "x": 9, "z": -12, "mine_rim": 9, "enemy_rim": 11, "mine": [], "theirs": []}
        h.update({"blocked": [], "could": [], "could_with": ["E8 with Battle Cry (E5 in play)"]})
        v = dict(VIEW, opp=dict(VIEW["opp"], mastery=34), husks=[h])
        ad = Fake([menu(1)])
        ad.view_data = v
        out = Core(ad).wait_for_turn(1)
        self.assertIn("COULD with a public effect: E8 with Battle Cry", out)
        self.assertNotIn("COULD WIN", out)

    def test_place_uses_the_staged_index_the_prompt_names(self):
        pr = prompt(1, "deploy_place", [{"code": "1", "label": "place Berserker", "kind": "place", "x": 1.0, "z": 1.0}])
        pr["staged_idx"] = 2
        ad = Fake([pr, menu(2)])
        core = Core(ad)
        core.wait_for_turn(5)
        core.act(["place 5,6"])
        self.assertEqual(ad.answers[0][2], {"staged_idx": 2, "position": [5.0, 6.0]})

    def test_a_grant_the_target_cannot_use_stops_the_cast(self):
        d = menu(1)
        d["grant_warning"] = {"Fireball": "M3: no attack target now, only a move"}
        ad = Fake([d, menu(2, ap=1)])
        core = Core(ad)
        core.wait_for_turn(5)
        out = core.act(["cast Fireball"])
        self.assertIn("Fireball: M3: no attack target now, only a move", out)
        self.assertEqual(ad.answers, [])
        core.act(["cast Fireball!"])
        self.assertEqual(ad.answers[0][1], "3")

    def test_toward_says_how_far_short_and_offers_the_hazardous_point(self):
        ad = Fake([menu(1), menu(2, ap=1)])
        ad.query_reply["toward"] = {
            "x": 2.0,
            "z": 3.0,
            "moved": 6,
            "left": 2.5,
            "stopped": "speed 6",
            "hazard_alt": {"x": 3.0, "z": 4.0, "left": 0.5, "hazard": 3},
        }
        core = Core(ad)
        core.wait_for_turn(5)
        out = core.act(["move toward E1"])
        self.assertIn('2.5" short of the goal', out)
        self.assertIn("'move 3,4!'", out)

    def test_a_point_and_several_targets_answer_their_prompts(self):
        pos = prompt(
            1, "action_select_spell_slot_position", [{"code": "1", "label": "battlefield centre", "x": 0.0, "z": 0.0}]
        )
        tg = prompt(2, "action_select_spell_targets", [{"code": "1", "label": "E1", "target": "E1"}])
        ad = Fake([pos, tg, menu(3)])
        core = Core(ad)
        core.wait_for_turn(5)
        core.act(["at 4,5"])
        self.assertEqual(ad.answers[0][2], {"destination": [4.0, 5.0]})
        core.act(["targets E1, E2"])
        self.assertEqual(ad.answers[1][2], {"targets": ["E1", "E2"]})

    # ---------------------------------------------------------------- round 6
    def test_a_new_order_replaces_the_same_kind_and_the_full_list_is_shown(self):
        o = Core(Fake([])).orders
        o.set("push max; absorb if prevents defeat; absorb if saves 3 on cost 5")
        out = o.set("push none")
        self.assertEqual(o.push, "none")
        self.assertIn("push none", out)
        self.assertNotIn("push max", out)
        # round 14: each order is listed with the windows it covers
        self.assertIn("absorb if prevents defeat [damage_absorb prompts]; absorb if saves 3 on cost 5", out)
        out = o.set("push none")
        self.assertEqual(out.count("push none"), 1)
        out = o.set("absorb never")
        self.assertEqual(o.absorb, [("never",)])
        # round 18c (review16d X1): the listing says what is passed without orders (quiet points with nothing at stake)
        self.assertEqual(
            o.set("clear"),
            "STANDING ORDERS: none (every choice wakes you, except quiet points with nothing at stake: handbook, "
            "Standing orders)",
        )

    def _swift(self, i, cards):
        opts = [
            {"code": str(k + 1), "label": f"cast {c} (2)", "kind": "swift", "card": c} for k, c in enumerate(cards)
        ] + [{"code": str(len(cards) + 1), "label": "decline", "kind": "decline"}]
        d = prompt(i, "swift_reaction", opts)
        d["stakes"] = {"unit": "M1", "mine": True, "echo": 9, "damage": 3, "hp": 10}
        return d

    def test_swift_never_and_decline_swifts(self):
        ad = Fake([self._swift(1, ["Arcane Mirroring"]), menu(2)])
        core = Core(ad)
        core.orders.set("swift arcane mirroring never")
        core.wait_for_turn(5)
        self.assertEqual(ad.answers[0][1], "2")
        # a swift no order names still wakes the agent
        ad = Fake([self._swift(1, ["Arcane Mirroring", "Ward"]), menu(2)])
        core = Core(ad)
        core.orders.set("swift arcane mirroring never")
        self.assertIn("DECISION #1 swift_reaction", core.wait_for_turn(5))
        ad = Fake([self._swift(1, ["Arcane Mirroring", "Ward"]), menu(2)])
        core = Core(ad)
        core.orders.set("decline swifts")
        core.wait_for_turn(5)
        self.assertEqual(ad.answers[0][1], "3")

    def test_a_plan_goes_on_through_a_prompt_its_next_step_answers_with_a_value(self):
        stage = prompt(
            1, "deploy_select", [{"code": "1", "label": "stage Knight"}, {"code": "2", "label": "done staging"}]
        )
        place = prompt(2, "deploy_place", [{"code": "1", "label": "place Knight", "kind": "place", "x": 1.0, "z": 1.0}])
        place["staged_idx"] = 1
        ad = Fake(
            [
                stage,
                place,
                prompt(3, "deploy_select", [{"code": "1", "label": "done staging"}, {"code": "2", "label": "x"}]),
            ]
        )
        core = Core(ad)
        core.wait_for_turn(5)
        out = core.act(["stage Knight", "place 5,6", "done staging"])
        self.assertIn("plan done", out)
        self.assertEqual(ad.answers[1][2], {"staged_idx": 1, "position": [5.0, 6.0]})

    def test_a_cast_goes_on_to_its_point(self):
        pos = prompt(
            2, "action_select_spell_slot_position", [{"code": "1", "label": "battlefield centre", "x": 0.0, "z": 0.0}]
        )
        ad = Fake([menu(1), pos, menu(3, ap=1)])
        core = Core(ad)
        core.wait_for_turn(5)
        out = core.act(["cast Fireball", "at 4,5"])
        self.assertIn("plan done", out)
        self.assertEqual(ad.answers[1][2], {"destination": [4.0, 5.0]})

    def test_the_label_as_printed_with_its_point_is_a_step(self):
        place = prompt(
            1, "deploy_place", [{"code": "1", "label": "place Umberland Shade", "kind": "place", "x": 9.9, "z": -4.2}]
        )
        ad = Fake([place, menu(2)])
        core = Core(ad)
        core.wait_for_turn(5)
        core.act(["place Umberland Shade@(9.9,-4.2)"])
        self.assertEqual(ad.answers[0][1], "1")

    def test_odds_with_a_skill_of_two_words(self):
        ad = Fake([menu(1)])
        ad.query_reply["odds"] = {"text": "ok"}
        core = Core(ad)
        core.helper("odds", "M1", "E1", "with", "Wild", "Strike", "+", "Smite")
        self.assertEqual(ad.queries[-1], ("odds", {"unit": "M1", "target": "E1", "name": "Wild Strike + Smite"}))

    def test_deny_lines_and_denial_aware_win_lines(self):
        h = {"id": "husk_1", "x": 9, "z": -12, "mine_rim": 0.5, "enemy_rim": 9, "mine": ["M3"], "theirs": []}
        h.update({"blocked": [], "could": [], "deny_mine": ["E5 (engaging M3 after a charge)"]})
        v = dict(VIEW, me=dict(VIEW["me"], mastery=31), husks=[h])
        ad = Fake([menu(1)])
        ad.view_data = v
        out = Core(ad).wait_for_turn(1)
        self.assertIn("ENEMY CAN DENY your claim: E5 (engaging M3 after a charge)", out)
        self.assertNotIn("YOU WIN", out)

    def test_the_stakes_say_how_many_attacks_are_left(self):
        d = prompt(1, "swift_reaction", [{"code": "1", "label": "decline", "kind": "decline"}])
        d["stakes"] = {"unit": "M1", "hp": 9, "damage": 4, "attacks_note": "E1 has 1 more attack after this one"}
        self.assertIn("E1 has 1 more attack after this one", Core(Fake([d])).wait_for_turn(1))

    def test_a_cast_warning_stops_the_cast_unless_forced(self):
        d = menu(1)
        d["cast_warning"] = {"Fireball": "the attack it sets up has no line of sight to E1"}
        ad = Fake([d, menu(2, ap=1)])
        core = Core(ad)
        core.wait_for_turn(5)
        out = core.act(["cast Fireball"])
        self.assertIn("Fireball: the attack it sets up has no line of sight to E1", out)
        self.assertEqual(ad.answers, [])
        core.act(["cast Fireball!"])
        self.assertEqual(ad.answers[0][1], "3")

    def test_place_a_named_card_near_a_unit_with_its_warning(self):
        pr = prompt(1, "deploy_place", [{"code": "1", "label": "place Knight", "kind": "place", "x": 1.0, "z": 1.0}])
        pr["staged"] = [{"idx": 1, "card": "Knight"}, {"idx": 2, "card": "Rogarth, the Breaker"}]
        ad = Fake([pr, menu(2)])
        ad.query_reply["place_near"] = {"x": 3.0, "z": 4.0, "staged_idx": 2, "warning": "lands engaged with E2"}
        core = Core(ad)
        core.wait_for_turn(5)
        out = core.act(["place Rogarth, the Breaker near M1"])
        self.assertEqual(ad.queries[-1], ("place_near", {"unit": "M1", "name": "Rogarth, the Breaker"}))
        self.assertEqual(ad.answers[0][2], {"staged_idx": 2, "position": [3.0, 4.0]})
        self.assertIn("lands engaged with E2", out)

    def test_a_move_warning_is_shown(self):
        ad = Fake([menu(1), menu(2, ap=1)])
        ad.query_reply["toward"] = {"x": 2.0, "z": 3.0, "moved": 4, "warning": "M4 (ranged) ends engaged with E2"}
        core = Core(ad)
        core.wait_for_turn(5)
        self.assertIn("WARNING: M4 (ranged) ends engaged with E2", core.act(["move toward E1"]))

    def test_kill_plan_asks_the_bridge(self):
        ad = Fake([menu(1)])
        ad.query_reply["kill_plan"] = {"text": "KILL PLAN E3: M1 then M2, 64%"}
        core = Core(ad)
        self.assertIn("KILL PLAN E3", core.helper("kill_plan", "e3"))
        self.assertEqual(ad.queries[-1], ("kill_plan", {"target": "E3"}))

    def test_the_game_over_record_carries_this_seats_result(self):
        over = {"status": "over", "outcome": "win", "winner": "player2", "reason": "mastery", "round": 7}
        ad = Fake([menu(1), over])
        core = Core(ad)
        core.wait_for_turn(5)
        core.act(["end"])
        self.assertEqual(core.over["outcome"], "loss")
        self.assertNotIn("game_outcome", core.over)
        self.assertEqual((core.over["winner"], core.over["reason"]), ("player2", "mastery"))

    def test_a_point_step_is_never_sent_to_an_unrelated_prompt(self):
        sw = prompt(
            2,
            "swift_reaction",
            [
                {"code": "1", "label": "cast Ward (2)", "kind": "swift"},
                {"code": "2", "label": "decline", "kind": "decline"},
            ],
        )
        ad = Fake([menu(1), sw, menu(3, ap=1)])
        core = Core(ad)
        core.wait_for_turn(5)
        out = core.act(["move 1,2", "move 3,4"])
        self.assertIn("STOPPED before step 2: a new prompt needs a choice (swift_reaction)", out)
        self.assertEqual(len(ad.answers), 1)

    # ---------------------------------------------------------------- round 7
    def test_a_cut_plan_lists_every_step_not_carried_out(self):
        sw = prompt(
            2, "swift_reaction", [{"code": "1", "label": "decline", "kind": "decline"}, {"code": "2", "label": "x"}]
        )
        ad = Fake([menu(1), sw])
        core = Core(ad)
        core.wait_for_turn(5)
        out = core.act(["move 1,2", "attack E1", "end"])
        self.assertIn("NOT CARRIED OUT (2): 'attack E1' | 'end'", out)

    def test_a_plan_cut_by_the_opponent_says_so(self):
        ad = Fake(
            [menu(1)], lambda dec, code, value, ad: {"delivered": "end", "events": [], "next": {"status": "waiting"}}
        )
        core = Core(ad)
        core.wait_for_turn(5)
        core.act_wait_s = 0.5 if hasattr(core, "act_wait_s") else None
        out = core.act(["end", "activate M2", "end"])
        self.assertIn("STOPPED before step 2:", out)
        self.assertIn("NOT CARRIED OUT (2): 'activate M2' | 'end'", out)

    def test_pass_the_bid(self):
        opts = [
            {"code": "1", "label": "bid Ward (2)", "kind": "bid"},
            {"code": "2", "label": "pass the bid", "kind": "pass"},
        ]
        for word in ("pass the bid", "pass", "forfeit"):
            ad = Fake([prompt(1, "initiative_bid_holder", opts), menu(2)])
            core = Core(ad)
            core.wait_for_turn(5)
            core.act([word])
            self.assertEqual(ad.answers[0][1], "2", word)

    def test_a_prompt_order_matches_every_type_of_that_prompt(self):
        for ty in ("calderas_fist", "calderas_fist_attack", "action_granted_calderas_fist"):
            pr = prompt(1, ty, [{"code": "1", "label": "caldera +2"}, {"code": "2", "label": "decline"}])
            ad = Fake([pr, menu(2)])
            core = Core(ad)
            core.orders.set("decline calderas_fist always")
            core.wait_for_turn(5)
            self.assertEqual(ad.answers[0][1], "2", ty)

    def test_end_all_goes_on_through_a_prompt_an_order_answers(self):
        def sel(i):
            x = prompt(
                i, "action_select_unit", [{"code": "1", "label": "activate M2"}, {"code": "2", "label": "activate M3"}]
            )
            x["round"] = 2
            return x

        m1, m2 = menu(1, unit="M1", opts=[{"code": "1", "label": "end activation", "kind": "end"}]), None
        m1["round"] = 2
        cf = prompt(2, "calderas_fist", [{"code": "1", "label": "caldera +2"}, {"code": "2", "label": "decline"}])
        cf["round"] = 2
        m2 = menu(4, unit="M2", opts=[{"code": "1", "label": "end activation", "kind": "end"}])
        m2["round"] = 2
        ad = Fake(
            [
                m1,
                cf,
                sel(3),
                m2,
                dict(
                    prompt(5, "deploy_select", [{"code": "1", "label": "done"}, {"code": "2", "label": "x"}]), round=3
                ),
            ]
        )
        core = Core(ad)
        core.orders.set("decline calderas_fist always")
        core.wait_for_turn(5)
        out = core.act("end all")
        self.assertEqual([a[0] for a in ad.answers], [1, 2, 3, 4])
        self.assertIn("calderas_fist: decline (standing order)", out)

    def test_a_refused_move_says_where_the_unit_stayed(self):
        def refuse(dec, code, value, ad):
            return {
                "delivered": "value",
                "refused": True,
                "reason": "Invalid move",
                "events": [],
                "moved_to": {"unit": "M1", "x": 1.0, "z": 1.0},
                "next": ad.queue[0],
            }

        ad = Fake([menu(1), menu(2)], refuse)
        core = Core(ad)
        core.wait_for_turn(5)
        out = core.act(["move 9,9"])
        self.assertIn("M1 stayed at (1,1) REFUSED", out)

    def _clock(self, first, rnd=5, both=None, ini="player2", mastery=3):
        ck = {
            "me": {"deck": 3, "need": 2, "short_round": 7},
            "opp": {"deck": 9, "need": 2, "short_round": 10},
            "first_short": first,
            "margin_rounds": 3,
            "both_short_round": both,
            "initiative": ini,
        }
        return dict(VIEW, round=rnd, me=dict(VIEW["me"], mastery=mastery), clock=ck)

    def test_the_deck_clock_says_who_runs_short_first(self):
        ad = Fake([menu(1)])
        ad.view_data = self._clock("me")
        out = Core(ad).wait_for_turn(1)
        self.assertIn("DECK CLOCK (2/Refresh, no extra draws counted): you deck 3, short at the R7 Refresh", out)
        self.assertIn("you come up short first, 3 Refresh(es) before the enemy", out)
        self.assertNotIn("force the fight", out)
        self.assertIn("!!! DECK CLOCK", out)  # within two rounds

    def test_both_short_names_the_ruling_once(self):
        from core import BOTH_SHORT_RULE

        ad = Fake([menu(1)])
        ad.view_data = self._clock("both", both=7)
        out = Core(ad).wait_for_turn(1)
        # round 10 (owner ruling 2026-11-20): the rule, then both totals as facts; initiative decides nothing there
        self.assertIn(f"BOTH short at the R7 Refresh: {BOTH_SHORT_RULE} (mastery now: you 3, enemy 5)", out)
        self.assertNotIn("holds it now", out)

    def test_on_the_clock_and_not_scoring_for_two_rounds_is_loud(self):
        ad = Fake([menu(1), menu(2), menu(3)])
        core = Core(ad)
        ad.view_data = self._clock("me", rnd=3)
        core.wait_for_turn(1)
        ad.view_data = self._clock("me", rnd=5)
        out = core.act(["move 1,2"])
        self.assertIn(
            "!!! DECK: you come up short at the R7 Refresh before the enemy; your mastery has been 3 since the start of "
            "R3",
            out,
        )
        self.assertNotIn("attack or you lose", out)
        ad.view_data = self._clock("me", rnd=5, mastery=13)
        core2 = Core(Fake([menu(1)]))
        core2.mastery_by_round = {3: 3}
        core2.adapter.view_data = self._clock("me", rnd=5, mastery=13)
        # round 14 (review11d Q2): short first, the alarm is up whatever was scored lately (no "since" clause then)
        out2 = core2.wait_for_turn(1)
        self.assertIn("!!! DECK: you come up short at the R7 Refresh before the enemy. That Refresh", out2)

    def test_move_toward_never_spends_ap_on_no_closer_point(self):
        ad = Fake([menu(1)])
        ad.query_reply["toward"] = {"no_closer": True, "error": "every legal point is farther from husk_2"}
        core = Core(ad)
        core.wait_for_turn(5)
        out = core.act(["move toward husk_2"])
        self.assertIn("no closer point: every legal point is farther from husk_2 (nothing was spent)", out)
        self.assertEqual(ad.answers, [])

    def test_move_toward_all_runs_every_leg(self):
        ad = Fake([menu(1), menu(2, ap=1), menu(3, ap=0)])
        ad.query_reply["toward"] = {
            "legs": [{"x": 1.0, "z": 1.0, "moved": 5, "left": 6}, {"x": 2.0, "z": 3.0, "moved": 5, "left": 1}],
            "x": 2.0,
            "z": 3.0,
            "moves_left": 0,
        }
        core = Core(ad)
        core.wait_for_turn(5)
        out = core.act(["move toward husk_2 all"])
        self.assertEqual([a[2]["destination"] for a in ad.answers], [[1.0, 1.1, 1.0], [2.0, 1.1, 3.0]])
        self.assertIn("plan done", out)
        self.assertEqual(ad.queries[0][1].get("all"), True)

    def test_a_grant_warning_for_one_target_only_stops_that_target(self):
        d = menu(1)
        d["grant_warning_targets"] = {"Fireball": {"M3": "M3: no legal use of the grant"}}
        d["grant_notes"] = {"Fireball": "M6: only a move"}
        ad = Fake([d, menu(2, ap=1)])
        core = Core(ad)
        core.wait_for_turn(5)
        out = core.act(["cast Fireball on M3"])
        self.assertIn("M3: no legal use of the grant", out)
        self.assertEqual(ad.answers, [])
        ad2 = Fake(
            [
                dict(d),
                prompt(2, "action_select_spell_target", [{"code": "1", "label": "M6", "target": "M6"}]),
                menu(3, ap=1),
            ]
        )
        core2 = Core(ad2)
        core2.wait_for_turn(5)
        out2 = core2.act(["cast Fireball on M6"])
        self.assertIn("note: Fireball: M6: only a move", out2)
        self.assertEqual(ad2.answers[0][1], "3")

    def test_a_granted_move_sends_a_plain_point(self):
        g = prompt(1, "action_granted_ap_choose", [{"code": "1", "label": "end_granted", "kind": "end"}])
        g["unit"] = "M2"
        ad = Fake([g, menu(2)])
        core = Core(ad)
        core.wait_for_turn(5)
        core.act(["move -3,4"])
        self.assertEqual(ad.answers[0][2], {"destination": [-3.0, 4.0]})

    def test_a_granted_shift_sends_the_shift_action(self):
        # S151: a shift inside a grant must say it is a shift; a bare point would be taken as a move
        g = prompt(1, "action_granted_ap_choose", [{"code": "1", "label": "end_granted", "kind": "end"}])
        g["unit"] = "M2"
        ad = Fake([g, menu(2)])
        core = Core(ad)
        core.wait_for_turn(5)
        core.act(["shift -3,4"])
        self.assertEqual(ad.answers[0][2], {"action": "shift", "destination": [-3.0, 4.0]})

    def test_a_shift_step_is_checked_as_a_shift_and_never_rerouted(self):
        # S151 review U4 (a): the point is checked by the shift's own rule (check_move with shift), and a
        # move-path detour ('around') is never put in its place: a shift goes in a straight line
        g = prompt(1, "action_granted_ap_choose", [{"code": "1", "label": "end_granted", "kind": "end"}])
        g["unit"] = "M2"
        ad = Fake([g, menu(2)])
        ad.query_reply = {"check_move": {"valid": True, "hazard": 3, "hp": 9, "around": {"x": 7.0, "z": 7.0}}}
        core = Core(ad)
        core.wait_for_turn(5)
        core.act(["shift -3,4"])
        # AMENDED round 15 (review12c C2): a check at a granted prompt says so (`granted`), so the Lua side judges the
        # grant's own distance and core can stop an invalid granted point before it is sent
        self.assertIn(
            ("check_move", {"unit": "M2", "target": [-3.0, 4.0], "shift": True, "name": None, "granted": True}),
            ad.queries,
        )
        self.assertEqual(ad.answers[0][2], {"action": "shift", "destination": [-3.0, 4.0]})

    def test_a_granted_charge_picks_the_charge_option(self):
        g = prompt(
            1,
            "action_granted_ap_choose",
            [
                {"code": "1", "label": "charge E2 (Mashr) landing at (0.0,6.5)", "kind": "charge", "target": "E2"},
                {"code": "2", "label": "end_granted", "kind": "end"},
            ],
        )
        g["unit"] = "M2"
        ad = Fake([g, menu(2)])
        core = Core(ad)
        core.wait_for_turn(5)
        core.act(["charge E2"])
        self.assertEqual(ad.answers[0][1], "1")

    # ---------------------------------------------------------------- round 8
    def _view(self, mine, opp, **kw):
        return dict(VIEW, me=dict(VIEW["me"], mastery=mine), opp=dict(VIEW["opp"], mastery=opp), **kw)

    def test_the_end_warning_lists_only_what_would_do_something(self):
        opts = [
            {"code": "1", "label": "skill Heal", "kind": "skill", "skill": "Heal", "useful": False},
            {"code": "2", "label": "cast Enforce Balance", "kind": "spell", "card": "Enforce Balance"},
            {"code": "3", "label": "cast Ward", "kind": "swift", "card": "Ward"},
            {"code": "4", "label": "attack E1 (Knight)", "kind": "attack", "target": "E1"},
            {"code": "5", "label": "skill Pray", "kind": "skill", "skill": "Pray"},
            {"code": "6", "label": "end activation", "kind": "end"},
        ]
        v = dict(VIEW, me=dict(VIEW["me"], hand=[{"card": "Enforce Balance", "type": "swift", "cost": 3}]))
        ad = Fake([menu(1, opts=opts), menu(2, unit="M2")])
        ad.view_data = v
        core = Core(ad)
        core.wait_for_turn(5)
        # amended round 17 (review14d M13): the after-the-end WARNING is dropped (it could change nothing)
        out = core.act(["end"])
        self.assertNotIn("WARNING", out)
        # nothing useful left: no warning at all
        opts2 = [opts[0], opts[2], opts[5]]
        ad2 = Fake([menu(1, opts=opts2), menu(2, unit="M2")])
        core2 = Core(ad2)
        core2.wait_for_turn(5)
        self.assertNotIn("WARNING", core2.act(["end"]))

    def _heal(self):
        m = menu(
            1,
            opts=[
                {"code": "1", "label": "skill Heal M9 (Herald of Salvation)", "kind": "skill", "skill": "Heal"},
                {"code": "2", "label": "end activation", "kind": "end"},
            ],
        )
        tgt = prompt(
            2,
            "action_select_skill_target",
            [
                {"code": "1", "label": "target M1 (Knight)", "target": "M1"},
                {"code": "2", "label": "target M9 (Herald of Salvation)", "target": "M9"},
            ],
        )
        return Fake([m, tgt, menu(3, ap=1)])

    def test_a_skill_takes_its_named_target_with_or_without_on(self):
        # v03 p1 #295: "skill Heal M9 (Herald of Salvation)" (the menu's own label) opened the target prompt
        for step in ("skill Heal M9 (Herald of Salvation)", "skill Heal M9", "skill Heal on M9", "skill heal m9"):
            ad = self._heal()
            core = Core(ad)
            core.wait_for_turn(5)
            out = core.act([step, "end"])
            self.assertEqual([a[:2] for a in ad.answers[:2]], [(1, "1"), (2, "2")], (step, out))

    def test_a_forced_cast_with_a_named_target_answers_its_target_prompt(self):
        # v04 p2: "cast Forced March on E7!" still raised the target prompt
        d = menu(1)
        d["cast_warning"] = {"Fireball": "its SPD bonus lasts this activation"}
        tgt = prompt(2, "action_select_spell_target", [{"code": "1", "label": "target E7", "target": "E7"}])
        ad = Fake([d, tgt, menu(3, ap=1)])
        core = Core(ad)
        core.wait_for_turn(5)
        out = core.act(["cast Fireball on E7!", "end"])
        self.assertEqual([a[:2] for a in ad.answers[:2]], [(1, "3"), (2, "1")], out)
        self.assertIn("plan done", out)

    def test_place_a_named_card_never_places_the_prompts_first_staged_unit(self):
        # v04 p1 #205: two staged, the prompt about the first (the Totem); the step names the second
        opts = [{"code": "1", "label": "place Primal Totem", "kind": "place", "card": "Primal Totem", "x": 3.0}]
        opts[0].update(z=4.0, staged_idx=1)
        pr = prompt(1, "deploy_place", opts)
        pr["staged"] = [{"idx": 1, "card": "Primal Totem"}, {"idx": 2, "card": "Muq'Tovor"}]
        pr["staged_idx"] = 1
        ad = Fake([pr, menu(2)])
        ad.query_reply["place_near"] = {"x": 3.0, "z": 4.0}  # no staged_idx in the reply
        core = Core(ad)
        core.wait_for_turn(5)
        core.act(["place Muq'Tovor near M3"])
        self.assertEqual(ad.answers[0][1:], (None, {"staged_idx": 2, "position": [3.0, 4.0]}))

    def test_place_a_card_staged_twice_by_its_index(self):
        pr = prompt(1, "deploy_place", [{"code": "1", "label": "place Knight (staged 1)", "kind": "place"}])
        pr["staged"] = [{"idx": 1, "card": "Knight"}, {"idx": 2, "card": "Knight"}]
        ad = Fake([pr, menu(2)])
        ad.query_reply["place_near"] = {"x": 3.0, "z": 4.0, "staged_idx": 1}
        core = Core(ad)
        core.wait_for_turn(5)
        core.act(["place Knight (staged 2) near M3"])
        self.assertEqual(ad.queries[-1], ("place_near", {"unit": "M3", "name": "Knight"}))
        self.assertEqual(ad.answers[0][2], {"staged_idx": 2, "position": [3.0, 4.0]})

    def test_the_step_grammar_names_shift_and_the_grants_say_the_same_everywhere(self):
        from core import PROMPT_HELP, STEPS_LINE, handbook_text

        self.assertIn("'shift X,Z'", STEPS_LINE)
        self.assertIn("'charge E2'", PROMPT_HELP["action_granted_ap_choose"])
        self.assertIn("'shift X,Z'", PROMPT_HELP["action_granted_ap_choose"])
        hb = handbook_text("thundersteps")
        self.assertIn("Unstoppable Rush (4): an ally takes ONE action of up to 2 AP", hb)
        self.assertIn("a charge or a shift", hb.split("Unstoppable Rush (4)")[1].splitlines()[0])
        self.assertIn("a charge or a shift", handbook_text("griza").split("Last Wail:")[1].splitlines()[0])

    def test_a_declined_swift_window_names_what_it_declined(self):
        # review5 (c)19: "STANDING ORDERS DID: declined a swift window (None)"
        d = prompt(
            1,
            "swift_reaction",
            [
                {"code": "1", "label": "cast Ward (3)", "kind": "swift", "card": "Ward"},
                {"code": "2", "label": "decline", "kind": "decline"},
            ],
        )
        d["stakes"] = {"unit": "M1", "hp": 9, "damage": 2}
        ad = Fake([d, menu(2)])
        core = Core(ad)
        core.orders.set("decline swifts")
        out = core.wait_for_turn(5)
        self.assertIn("declined a swift window on M1 (Ward)", out)

    # ---------------------------------------------------------------- round 8: the bridge's fields

    def test_a_useless_skill_is_named_why_it_is_left_out(self):
        opts = [
            {"code": "1", "label": "skill Heal", "kind": "skill", "skill": "Heal", "useful": False},
            {"code": "2", "label": "attack E1 (Knight)", "kind": "attack", "target": "E1"},
            {"code": "3", "label": "end activation", "kind": "end"},
        ]
        opts[0]["why_not"] = "every ally in reach is at full health"
        ad = Fake([menu(1, opts=opts), menu(2, unit="M2")])
        core = Core(ad)
        core.wait_for_turn(5)
        # amended round 17 (review14d M13): the after-the-end WARNING is dropped (it could change nothing)
        out = core.act(["end"])
        self.assertNotIn("WARNING", out)

    def test_a_skill_step_picks_the_option_for_its_target(self):
        opts = [
            {"code": "1", "label": "skill Heal on M1 (Knight)", "kind": "skill", "skill": "Heal", "target": "M1"},
            {"code": "2", "label": "skill Heal on M9 (Herald)", "kind": "skill", "skill": "Heal", "target": "M9"},
            {"code": "3", "label": "skill Heal", "kind": "skill", "skill": "Heal"},
            {"code": "4", "label": "end activation", "kind": "end"},
        ]
        steps = ("skill Heal M9", "skill Heal on M9", "skill Heal on M9 (Herald)", "skill heal m9")
        for step in steps + ("skill Heal on M9 (Herald of Salvation)",):
            ad = Fake([menu(1, opts=opts), menu(2, ap=1)])
            core = Core(ad)
            core.wait_for_turn(5)
            core.act([step])
            self.assertEqual(ad.answers[0][1], "2", step)
        # a target with no option of its own: the plain skill, and its target prompt answered
        tgt = prompt(2, "action_select_skill_target", [{"code": "1", "label": "target M4", "target": "M4"}])
        ad = Fake([menu(1, opts=opts), tgt, menu(3, ap=1)])
        core = Core(ad)
        core.wait_for_turn(5)
        core.act(["skill Heal M4", "end"])
        self.assertEqual([a[1] for a in ad.answers[:2]], ["3", "1"])

    def test_place_a_staged_unit_by_the_start_of_its_name(self):
        pr = prompt(1, "deploy_place", [{"code": "1", "label": "place Primal Totem", "kind": "place"}])
        pr["staged"] = [{"idx": 1, "card": "Primal Totem"}, {"idx": 2, "card": "Muq'Tovor, the Devourer"}]
        ad = Fake([pr, menu(2)])
        ad.query_reply["place_near"] = {"x": 3.0, "z": 4.0}
        core = Core(ad)
        core.wait_for_turn(5)
        core.act(["place Muq'Tovor near M3"])
        self.assertEqual(ad.queries[-1], ("place_near", {"unit": "M3", "name": "Muq'Tovor, the Devourer"}))
        self.assertEqual(ad.answers[0][2], {"staged_idx": 2, "position": [3.0, 4.0]})
        # the start of a name, never a piece from its middle
        ad2 = Fake([dict(pr), menu(2)])
        ad2.query_reply["place_near"] = {"x": 3.0, "z": 4.0}
        core2 = Core(ad2)
        core2.wait_for_turn(5)
        self.assertIn("is not staged now", core2.act(["place Tovor near M3"]))

    def test_toward_names_the_own_blockers_once_and_the_route(self):
        ad = Fake([menu(1), menu(2, ap=1)])
        ad.query_reply["toward"] = {"x": 2.0, "z": 3.0, "moved": 5, "path_left": 9.5, "own_blockers": ["M4"]}
        core = Core(ad)
        core.wait_for_turn(5)
        out = core.act(["move toward E1"])
        self.assertIn('route 9.5" by path', out)
        self.assertIn("your own M4 lengthen the way: move M4 first", out)
        ad2 = Fake([menu(1), menu(2, ap=1)])
        ad2.query_reply["toward"] = {
            "x": 2.0,
            "z": 3.0,
            "moved": 5,
            "left": 2,
            "own_blockers": ["M4"],
            "stopped": 'speed 5"; your own M4 make the way 3.0" longer: move M4 first',
        }
        core2 = Core(ad2)
        core2.wait_for_turn(5)
        out2 = core2.act(["move toward E1"])
        self.assertEqual(out2.count("move M4 first"), 1, out2)

    def test_the_handbook_names_the_round_8_helper_words(self):
        from core import handbook_text

        hb = handbook_text()
        for words in ("ONLY AFTER step", "The scoreless middle", "move first", "Tempest Scepter's line", "rank"):
            self.assertIn(words, hb)

    def test_the_handbook_says_the_setup_bid_has_no_pass(self):
        from core import PROMPT_HELP, handbook_text

        self.assertIn("no pass", PROMPT_HELP["setup_bid"])
        self.assertIn("The setup bid has no pass", handbook_text())


if __name__ == "__main__":
    unittest.main()
