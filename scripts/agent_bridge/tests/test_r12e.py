"""Round 12e: core.py renders the Lua side's round 12c view facts (Fake-adapter tests), and one guarded console test
of a free placement point.

    python -m unittest scripts.agent_bridge.tests.test_r12e
    AGENT_BRIDGE_CONSOLE=1 python -m unittest scripts.agent_bridge.tests.test_r12e   (the console test too)
"""

from __future__ import annotations

import json
import os
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import NOT_TOGETHER, OPP_DECLINED, Core, seat_events  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402

CARRIER_E3 = (
    "E3 carrier: its defeat gives you +6, the enemy -10; a husk at (4,4): your claim there now NOT denied (nearest "
    'E1 (1.2" from the husk)); attackable this round by M1'
)
CARRIER_M2 = (
    "M2 carrier: its defeat gives the enemy +6, you -10 (42 -> 32, below 40); a husk at (1,1): an enemy claim there "
    'now DENIED by M1 (0.7" from the husk); attackable this round by E1 (leaving its engagement draws free hits from '
    "M5)"
)


def view(**kw):
    v = json.loads(json.dumps(VIEW))
    v.update(kw)
    return v


def race(me_carriers, opp_carriers, defeats=None):
    return {
        "me": {"mastery": 3, "need": 37, "claims": [], "defeats": defeats or [], "carriers": me_carriers},
        "opp": {"mastery": 42, "need": 0, "claims": [], "defeats": [], "carriers": opp_carriers},
    }


class TestRaceCarriers(unittest.TestCase):
    def render(self, rc):
        ad = Fake([menu(1)])
        ad.view_data = view(race=rc)
        return Core(ad).wait_for_turn(1)

    def lines(self, text, head):
        return next((ln for ln in text.splitlines() if ln.startswith(head)), "")

    def test_both_sides_carriers_on_one_line(self):
        out = self.render(race([{"target": "E3", "text": CARRIER_E3}], [{"target": "M2", "text": CARRIER_M2}]))
        ln = self.lines(out, "CARRIERS: ")
        # the enemy's carrier you can reach first, yours at risk after it
        self.assertEqual(ln, "CARRIERS: " + CARRIER_E3 + " | " + CARRIER_M2)
        self.assertNotIn("carrier:", self.lines(out, "RACE"))

    def test_a_carrier_is_not_listed_twice(self):
        d = [{"target": "E3", "worth": 40, "carrier": True, "by": ["M1"]}, {"target": "E1", "worth": 40, "by": ["M1"]}]
        rc = race([{"target": "E3", "text": CARRIER_E3}], [], defeats=d)
        out = self.render(rc)
        # amended round 17 (review14a J2): the defeat lists are their own line, RACE DEFEATS
        ln = self.lines(out, "RACE DEFEATS")
        self.assertIn(CARRIER_E3, out)
        self.assertNotIn("E3 40 carrier", ln)
        self.assertIn("E1 40: M1", ln)

    def test_the_reach_check_words_are_cut(self):
        t = "E3 carrier: its defeat gives you +6, the enemy -10; not attackable this round by the reach check"
        ln = self.lines(self.render(race([{"target": "E3", "text": t}], [])), "CARRIERS: ")
        self.assertTrue(ln.endswith("; not attackable this round"), ln)

    def test_shown_again_only_when_a_fact_changes(self):
        ad = Fake([menu(1)])
        ad.view_data = view(race=race([{"target": "E3", "text": CARRIER_E3}], []))
        c = Core(ad)
        c.wait_for_turn(1)
        # amended 2026-12-19 (fault triage 13: a stale husk spot read "as before"): the husk spot is a fact to the
        # inch; a point that stays within it, and a distance, are not
        nudged = CARRIER_E3.replace("(4,4)", "(4.2,3.8)").replace('1.2"', '1.6"')
        ad.view_data = view(race=race([{"target": "E3", "text": nudged}], []))
        self.assertNotIn("CARRIERS", c.state("brief"))  # a point within the inch and a distance only
        moved = CARRIER_E3.replace("(4,4)", "(4.5,3)").replace('1.2"', '1.6"')
        ad.view_data = view(race=race([{"target": "E3", "text": moved}], []))
        self.assertIn("CARRIERS: " + moved, c.state("brief"))  # the spot moved: shown again
        denied = moved.replace('NOT denied (nearest E1 (1.6" from the husk))', 'DENIED by E1 (0.6" from the husk)')
        self.assertNotEqual(denied, moved)
        ad.view_data = view(race=race([{"target": "E3", "text": denied}], []))
        self.assertIn("CARRIERS: " + denied, c.state("brief"))

    def test_empty_carriers_any_shape(self):
        for empty in ([], {}, None):
            out = self.render(race(empty, empty))
            self.assertNotIn("carrier:", out)
            self.assertNotIn("CARRIERS", out)


class TestHusksHeldBack(unittest.TestCase):
    HB = "E5 is in claim range of husk_5, held back only by M11 (hp 1; E5 can attack it this round)"

    def test_the_view_shows_held_back(self):
        h = {"id": "husk_5", "x": 2, "z": 3, "mine_rim": 4, "enemy_rim": 0.5, "could": ["E5"], "held_back": [self.HB]}
        ad = Fake([menu(1)])
        ad.view_data = view(husks=[h])
        out = Core(ad).wait_for_turn(1)
        ln = next(x for x in out.splitlines() if x.startswith("HUSKS"))
        self.assertIn("E5 held back only by M11 (hp 1; E5 can attack it this round)", ln)
        self.assertEqual(ln.count("husk_5"), 1)  # the husk is named once: its own segment

    def test_an_unexpected_text_is_shown_whole(self):
        odd = "E5 refused only by M11"
        h = {"id": "husk_5", "x": 2, "z": 3, "held_back": [odd]}
        ad = Fake([menu(1)])
        ad.view_data = view(husks=[h])
        self.assertIn(odd, Core(ad).wait_for_turn(1))

    def test_the_husks_query_passes_the_lua_lines(self):
        text = (
            "husk_5@(2,3): end-phase claims as things stand you - / enemy - | "
            + self.HB
            + "\nif carrier M2 falls: a husk at (4.1,-8.8): an "
            'enemy claim there now DENIED by M1 (0.7" from the husk)'
        )
        ad = Fake([menu(1)])
        ad.query_reply["husks"] = {"text": text}
        c = Core(ad)
        c.wait_for_turn(1)
        self.assertEqual(c.helper("husks"), text)


class TestReachFreeHits(unittest.TestCase):
    def test_after_move_and_charge_free_hits(self):
        ad = Fake([menu(1)])
        ad.query_reply["reach"] = {
            "ap": 2,
            "reach": [
                {
                    "id": "E1",
                    "rim": 5,
                    "why": "out of range",
                    "after_move": {"x": 1, "z": 2, "move": 3, "attack_type": "melee", "free_hits": ["E5", "E6"]},
                    "charge": True,
                    "charge_free_hits": ["E5"],
                },
                {"id": "E2", "rim": 9, "why": "out of range", "after_move": {"x": 3, "z": 2, "attack_type": "ranged"}},
            ],
        }
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.reach("M1")
        e1 = next(x for x in out.splitlines() if x.strip().startswith("E1"))
        e2 = next(x for x in out.splitlines() if x.strip().startswith("E2"))
        self.assertIn("melee attack [leaving draws free hits: E5, E6]", e1)
        self.assertIn("charge [leaving draws free hits: E5]", e1)
        self.assertNotIn("free hits", e2)

    def test_kill_plan_text_passes_through(self):
        t = (
            "kill plan on E5\n  1. M6: melee x1, a move to (1,2) (leaving its engagement draws free hits from E7); "
            "cumulative kill 40% with Persist used on its first lethal damage (96% if its owner does not use it)"
        )
        ad = Fake([menu(1)])
        ad.query_reply["kill_plan"] = {"text": t, "plan": [{"unit": "M6", "kill": 40, "kill_no_persist": 96}]}
        c = Core(ad)
        c.wait_for_turn(1)
        self.assertEqual(c.helper("kill_plan", "E5"), t)


class TestDamagePrevented(unittest.TestCase):
    NOTE = "this damage is already prevented (the window opened again for the same hit)"

    def test_no_lethal_claim_for_a_prevented_hit(self):
        st = {"unit": "M2", "hp": 3, "worth": 6, "damage": 5, "lethal": True, "mine": True, "damage_prevented": True}
        st["attacks_note"] = self.NOTE
        opts = [
            {"code": "1", "label": "cast Ward (1)", "kind": "swift", "card": "Ward"},
            {"code": "2", "label": "decline"},
        ]
        ad = Fake([dict(prompt(1, "swift_reaction", opts), stakes=st)])
        out = Core(ad).wait_for_turn(1)
        ln = next(x for x in out.splitlines() if x.startswith("AT STAKE"))
        self.assertNotIn("LETHAL", ln)
        self.assertNotIn("this defeat gives", ln)
        self.assertEqual(out.count(self.NOTE), 1)

    def test_orders_read_it_as_not_lethal(self):
        st = {"unit": "M2", "hp": 3, "damage": 5, "lethal": True, "damage_prevented": True, "cost": 1}
        opts = [
            {"code": "1", "label": "discard Boar (1)", "kind": "discard"},
            {"code": "2", "label": "decline", "kind": "decline"},
        ]
        c = Core(Fake([]))
        c.set_orders("andravon if prevents defeat")
        self.assertEqual(c.orders.apply(dict(prompt(1, "andravons_protection", opts), stakes=st))[0], "2")
        st2 = dict(st, damage_prevented=None)
        self.assertEqual(c.orders.apply(dict(prompt(1, "andravons_protection", opts), stakes=st2))[0], "1")


class TestEndsActivation(unittest.TestCase):
    TAIL = " (M11 is the active unit: this defeats it, which ends this activation; its 1 AP left are lost)"

    def tgt(self):
        return [
            {"code": "1", "label": "target M11 (Boar)" + self.TAIL, "kind": "target", "target": "M11",
             "ends_activation": True},
            {"code": "2", "label": "target E1 (Raider)", "kind": "target", "target": "E1"},
        ]  # fmt: skip

    def test_named_at_the_target_prompt(self):
        ad = Fake([prompt(1, "action_select_spell_target", self.tgt()), menu(2, ap=1)])
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["M11"])
        self.assertEqual(ad.answers, [])
        self.assertIn("M11 ends this activation", out)
        self.assertEqual(out.count(self.TAIL), 1)  # the fact once: in its option
        c.act(["M11!"])
        self.assertEqual([a[:2] for a in ad.answers], [(1, "1")])

    def test_the_cast_steps_target(self):
        cast = [{"code": "1", "label": "cast Corpse Explosion", "kind": "spell", "card": "Corpse Explosion"}]
        for step, n in (("cast Corpse Explosion on M11", 1), ("cast Corpse Explosion on M11!", 2)):
            ad = Fake([menu(1, opts=cast), prompt(2, "action_select_spell_target", self.tgt()), menu(3, ap=1)])
            c = Core(ad)
            c.wait_for_turn(1)
            out = c.act([step])
            self.assertEqual(len(ad.answers), n, out)
            if n == 1:
                self.assertIn("STOPPED at step 1's target", out)
                self.assertIn("M11 ends this activation", out)

    def test_another_target_is_not_stopped(self):
        ad = Fake([prompt(1, "action_select_spell_target", self.tgt()), menu(2, ap=1)])
        c = Core(ad)
        c.wait_for_turn(1)
        c.act(["E1"])
        self.assertEqual([a[:2] for a in ad.answers], [(1, "2")])


class TestDeployExcludes(unittest.TestCase):
    def decisions(self):
        first = [
            {"code": "1", "label": "place Knight", "kind": "place", "x": 1.0,
             "z": 1.0, "staged_idx": 1, "excludes": ["2"]},
            {"code": "2", "label": "place Boar", "kind": "place", "x": 1.5,
             "z": 1.0, "staged_idx": 2, "excludes": ["1"]},
            {"code": "3", "label": "place Boar", "kind": "place", "x": 5.0, "z": 5.0, "staged_idx": 2},
        ]  # fmt: skip
        second = [
            {"code": "1", "label": "place Boar", "kind": "place", "x": 1.5, "z": 1.0, "staged_idx": 1},
            {"code": "2", "label": "place Boar", "kind": "place", "x": 5.0, "z": 5.0, "staged_idx": 1},
        ]
        return [prompt(1, "deploy_place", first), prompt(2, "deploy_place", second), prompt(3, "deploy_select", [])]

    def test_the_second_excluded_point_stops(self):
        ad = Fake(self.decisions())
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["place 1,1", "place 1.5,1"])
        self.assertEqual([a[:2] for a in ad.answers], [(1, "1")], out)
        self.assertIn("STOPPED at step 2", out)
        self.assertIn("(1.5,1) and step 1's point cannot both be used", out)

    def test_bang_sends_it_and_another_point_goes_on(self):
        for step, code in (("place 1.5,1!", "1"), ("place 5,5", "2")):
            ad = Fake(self.decisions())
            c = Core(ad)
            c.wait_for_turn(1)
            out = c.act(["place 1,1", step])
            self.assertEqual([a[:2] for a in ad.answers], [(1, "1"), (2, code)], out)

    # the recorded deploy_place of Griza run 5 seed 10 (its first five options, as the game side sent them): the agent
    # planned option 1 then option 4, which 1 excludes, and learned it only from the stop (agent_trail DECISION #11-#12)
    N5P_S10 = [
        {"card": "Tragedy of the Wronged", "code": "1", "excludes": ["4", "16", "20"], "kind": "place",
         "label": "place Tragedy of the Wronged", "staged_idx": 2, "x": -11.7, "z": 11.7},
        {"card": "Tragedy of the Wronged", "code": "2", "excludes": ["16", "18", "20"], "kind": "place",
         "label": "place Tragedy of the Wronged", "staged_idx": 2, "x": -12.3, "z": 11.1},
        {"card": "Tragedy of the Wronged", "code": "3", "excludes": ["4", "16", "17", "20"], "kind": "place",
         "label": "place Tragedy of the Wronged", "staged_idx": 2, "x": -11.1, "z": 12.3},
        {"card": "Griza, Lingering Wound", "code": "4", "excludes": ["1", "3", "12", "17"], "kind": "place",
         "label": "place Griza, Lingering Wound", "staged_idx": 1, "x": -10.5, "z": 12.9},
        {"card": "Griza, Lingering Wound", "code": "21", "kind": "done", "label": "done"},
    ]  # fmt: skip

    def test_one_line_names_each_pair_once(self):
        # verifier: the per-option tags printed every pair twice (about 1,000 characters a menu); one line, each pair
        # once, under the lower option (only pairs of listed options)
        ad = Fake([prompt(20, "deploy_place", json.loads(json.dumps(self.N5P_S10)))])
        out = Core(ad).wait_for_turn(1)
        self.assertIn("OPTIONS: 1=place Tragedy of the Wronged@(-11.7,11.7) | 2=", out)
        self.assertNotIn("not with", out)
        self.assertIn("\nNOT TOGETHER (bases overlap): 1 with 4; 3 with 4\n", out)

    def test_the_recorded_menu(self):
        d = json.loads((Path(__file__).parent / "fixtures" / "deploy_excludes_n5p_s10.json").read_text("utf-8"))
        out = Core(Fake([d["decision"]])).wait_for_turn(1)
        line = next(ln for ln in out.split("\n") if ln.startswith("NOT TOGETHER"))
        self.assertTrue(line.startswith("NOT TOGETHER (bases overlap): 1 with 4,16,20; 2 with 16,18,20; 3 with "), line)
        self.assertLessEqual(len(line), 340, line)
        # one LISTING line (its prefix); the deploy help shown at the first deploy prompt names `NOT TOGETHER` too
        self.assertEqual(out.count(NOT_TOGETHER), 1)
        # every pair it names is a real pair, named once; the cut ones counted
        import re

        named = [(int(a), int(b)) for a, bs in re.findall(r"(\d+) with ([\d,]+)", line) for b in bs.split(",")]
        real = {
            tuple(sorted((int(o["code"]), int(x)))) for o in d["decision"]["options"] for x in o.get("excludes") or []
        }
        self.assertEqual(len(named), len(set(named)))
        self.assertTrue(set(named) <= real)
        more = re.search(r"\(\+(\d+) more pairs?\)", line)
        self.assertEqual(len(named) + (int(more.group(1)) if more else 0), len(real))

    def test_a_long_list_is_cut_with_its_count(self):
        opts = [{"code": str(i), "label": "place Boar", "kind": "place", "x": i, "z": 0, "staged_idx": 1,
                 "excludes": [str(j) for j in range(1, 41) if j != i]} for i in range(1, 41)]  # fmt: skip
        out = Core(Fake([prompt(1, "deploy_place", opts)])).wait_for_turn(1)
        line = next(ln for ln in out.split("\n") if ln.startswith("NOT TOGETHER"))
        self.assertLessEqual(len(line), 340)
        self.assertRegex(line, r"\(\+\d+ more pairs\)$")

    def test_no_line_without_excludes(self):
        ad = Fake([prompt(1, "deploy_place", [{"code": "1", "label": "place Boar", "kind": "place", "x": 5, "z": 5,
                                                "excludes": []}])])  # fmt: skip
        out = Core(ad).wait_for_turn(1)
        # no listing line (its prefix); the first-time deploy help may name `NOT TOGETHER` to explain the line
        self.assertNotIn(NOT_TOGETHER, out)
        self.assertNotIn("NOT TOGETHER (", out)


class TestGatedEnd(unittest.TestCase):
    def test_gated_field_without_info(self):
        opts = [{"code": "1", "label": "charge E1", "kind": "charge", "target": "E1"}]
        g = [{"label": "end activation", "kind": "end", "reason": "Frenzied: must charge an enemy"}]
        ad = Fake([dict(menu(1, opts=opts), gated=g)])
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["end"])
        self.assertEqual(ad.answers, [])
        self.assertIn("the engine refuses 'end' for M1 now (Frenzied: must charge an enemy)", out)

    def test_gated_wins_over_info(self):
        info = "NOT OFFERED (the engine refuses them now): end activation (old reason)"
        g = [{"label": "end activation", "kind": "end", "reason": "new reason"}]
        d = dict(menu(1, opts=[{"code": "1", "label": "charge E1", "kind": "charge"}]), gated=g, info=info)
        self.assertEqual(Core._end_refused(d), "new reason")


class TestActivationFields(unittest.TestCase):
    """The N11 order code reads the Lua side's names: swift_window {kind = "activation", unit}, activating {id, ...}."""

    OPTS = [
        {"code": "1", "label": "cast Dreadheart's Presence (2)", "kind": "swift", "card": "Dreadheart's Presence"},
        {"code": "2", "label": "decline", "kind": "decline"},
    ]

    def window(self, can):
        act = {
            "id": "E6",
            "card": "Raider",
            "seeker": True,
            "can_attack": can,
            "text": "E6 (Raider) is being activated",
        }
        st = {"echo": 6, "unit": "E6", "mine": False, "window": "enemy_activation_start"}
        st["activation"] = dict(act, unit="E6")
        st["activation"].pop("id")
        return dict(
            prompt(1, "swift_reaction", self.OPTS), swift_window={"kind": "activation", "unit": "E6"}, activating=act,
            stakes=st,
        )  # fmt: skip

    def core(self, orders):
        c = Core(Fake([]))
        c.set_orders(orders)
        return c

    def test_lua_names(self):
        w = self.window(["M2"])
        self.assertEqual(self.core("swift dreadheart's presence when e6 activates").orders.apply(w)[0], "1")
        self.assertEqual(self.core("swift dreadheart's presence when seeker activates").orders.apply(w)[0], "1")
        self.assertEqual(
            self.core("swift dreadheart's presence when any activates and can attack m2").orders.apply(w)[0], "1"
        )
        self.assertEqual(Core(Fake([])).orders.trigger_kind(w), "activation")

    def test_an_empty_reach_list_in_either_json_shape(self):
        for empty in ([], {}):
            w = self.window(empty)
            got = self.core("swift dreadheart's presence when any activates and can attack m2").orders.apply(w)
            self.assertEqual(got[0], "2", empty)  # no attack in reach: declined, not woken


class TestPublicLegacyLines(unittest.TestCase):
    PAID = "[OPP] andravons_protection -> discards Answer the Call: prevents 3 of 6 damage to E5 (Rogarth)  [revealed]"
    DR = "M2 takes 4 damage from a Divine Retribution attack by E5 (Rogarth) (graze, d20 7)"

    def test_seat_events_keep_both(self):
        for seat in ("player1", "player2", None):
            self.assertEqual(seat_events([self.PAID, self.DR], seat), [self.PAID, self.DR])
        self.assertIsNone(OPP_DECLINED.match(self.PAID))

    def test_they_reach_the_reply(self):
        def on_answer(dec, code, value, ad):
            if dec and dec["id"] == 1:
                return {"delivered": "attack E5", "events": [self.PAID, self.DR], "next": menu(2, ap=0)}
            return None

        ad = Fake([menu(1, opts=[{"code": "1", "label": "attack E5", "kind": "attack", "target": "E5"}])], on_answer)
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["attack E5"])
        self.assertIn(self.PAID, out)
        self.assertIn(self.DR, out)


class TestPlacementYawValue(unittest.TestCase):
    """Round 12d: adapter.check_value takes a finite yaw in a placement answer ({destination=[x, z], yaw=N}) only."""

    def test_placement_yaw(self):
        from adapter import check_value

        self.assertEqual(
            check_value({"destination": [10.2, 6], "yaw": 90}), {"destination": [10.2, 1.1, 6.0], "yaw": 90.0}
        )
        self.assertEqual(check_value({"position": [1, 2], "yaw": 0.5})["yaw"], 0.5)

    def test_yaw_elsewhere_or_not_finite(self):
        from adapter import BadValue, check_value

        for bad in (
            {"action": "move", "destination": [1, 2], "yaw": 0},  # a move carries no yaw
            {"yaw": 0},  # no point
            {"destination": [1, 2], "yaw": float("inf")},
            {"destination": [1, 2], "yaw": float("nan")},
            {"destination": [1, 2], "yaw": True},
            {"destination": [1, 2], "yaw": "90"},
        ):
            with self.assertRaises(BadValue, msg=repr(bad)):
                check_value(bad)


@unittest.skipUnless(os.environ.get("AGENT_BRIDGE_CONSOLE") == "1", "console games: set AGENT_BRIDGE_CONSOLE=1")
class TestFreePlacementConsole(unittest.TestCase):
    """A free placement point round-trips through the real console (AB.placement_answer); an engine refusal gives
    the engine's reason and leaves the prompt open. Seed 3: player1's first decision is turn:placement:terrain_1 with
    the bot's point 'terrain at 10,6 yaw 0' (its jitters checked), so (10.2, 6) yaw 0 is legal and not listed."""

    def game(self):
        from adapter import ConsoleAdapter

        ad = ConsoleAdapter(seed=3, record=False, workdir=tempfile.mkdtemp(prefix="ab_r12e_"))
        ad.start()
        c = Core(ad)
        c.wait_for_turn(50)
        self.assertTrue(str(c.cur.get("type")).startswith("turn:placement:terrain"), c.cur.get("type"))
        self.assertFalse(any("10.2" in str(o.get("label")) for o in c.cur.get("options") or []))
        return ad, c

    def placed(self, ad, c, step):
        n0 = len(ad.view(None, full=True).get("terrain") or [])
        out = c.act([step])
        self.assertNotIn("REFUSED", out)
        self.assertIn("Astarian Pathways @(10.2,6)", out)  # the TERRAIN list at the next placement prompt
        ter = ad.view(None, full=True).get("terrain") or []
        self.assertGreaterEqual(len(ter), n0 + 1, ter)  # (the bot's next piece may be down too)
        self.assertTrue(any(abs(t["x"] - 10.2) < 0.5 and abs(t["z"] - 6) < 0.5 for t in ter), ter)

    def test_free_point_and_refusal(self):
        ad, c = self.game()
        try:
            d0 = c.cur
            out = c.act(["999,999"])
            self.assertIn("REFUSED", out)
            # round 12d: the point printed as the Lua module prints one (AB.num), never 999.0 under Lua 5.4
            self.assertIn("the engine's placement check refuses (999,999): must be fully on", out)
            self.assertNotIn("None REFUSED", out)
            self.assertEqual(c.cur.get("type"), d0.get("type"))
            self.placed(ad, c, "10.2,6")
        finally:
            ad.stop()

    def test_free_point_with_yaw(self):
        # round 12d: adapter.py check_value takes the `yaw` core sends with 'X,Z yaw N' (it refused it as "unknown
        # answer field 'yaw'" before)
        ad, c = self.game()
        try:
            self.placed(ad, c, "10.2,6 yaw 0")
        finally:
            ad.stop()


if __name__ == "__main__":
    unittest.main()
