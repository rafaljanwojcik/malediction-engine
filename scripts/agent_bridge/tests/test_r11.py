"""Agent bridge round 11 (review8: the plan through an order-answered prompt, `state full`, `place <card> X,Z`,
`end` then `end all`, `rules` by the start of a name, the both-short alarm's gate). Fake-adapter tests of the core.

    python -m unittest scripts/agent_bridge/tests/test_r11.py
"""

from __future__ import annotations

import io
import json
import sys
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import cli  # noqa: E402
import core as _C  # noqa: E402
from core import Core, handbook_text  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402


def view(**kw):
    v = json.loads(json.dumps(VIEW))
    v.update(kw)
    return v


def select(i, *units):
    return prompt(
        i, "action_select_unit", [{"code": str(k + 1), "label": f"activate {u}"} for k, u in enumerate(units)]
    )


def surge(i, unit):
    d = prompt(
        i,
        "relentless_surge",
        [{"code": "1", "label": "discard Hunter's Sense"}, {"code": "2", "label": "decline", "kind": "decline"}],
    )
    d["unit"] = unit
    return d


class TestPlanThroughAnOrderAnsweredPrompt(unittest.TestCase):
    """Item 1 (review8 B2): v09 p1 #57, `activate M5` -> Relentless Surge (answered by the standing order) -> M5's
    own menu. The menu is the plan going on, not "a new prompt needs a choice"."""

    def test_the_units_menu_after_an_order_answered_legacy_prompt_continues_the_plan(self):
        ad = Fake(
            [select(1, "M5", "M6"), surge(2, "M5"), menu(3, unit="M5"), menu(4, unit="M5", ap=1), select(5, "M6")]
        )
        core = Core(ad)
        core.orders.set("legacy relentless_surge never")
        core.wait_for_turn(1)
        out = core.act(["activate M5", "move -3,-7.5", "end"])
        self.assertNotIn("a new prompt needs a choice", out)
        self.assertIn("plan done", out)
        self.assertEqual(
            ad.answers,
            [
                (1, "1", None),
                (2, "2", None),
                (3, None, {"action": "move", "destination": [-3.0, 1.1, -7.5]}),
                (4, "4", None),
            ],
        )

    def test_two_order_answered_prompts_in_between_still_continue(self):
        nec = prompt(3, "necrophage", [{"code": "1", "label": "use"}, {"code": "2", "label": "decline"}])
        ad = Fake([select(1, "M5"), surge(2, "M5"), nec, menu(4, unit="M5"), menu(5, unit="M5", ap=0)])
        core = Core(ad)
        core.orders.set("legacy relentless_surge never; decline necrophage always")
        core.wait_for_turn(1)
        out = core.act(["activate M5", "attack E1"])
        self.assertIn("plan done", out)
        self.assertEqual([a[0] for a in ad.answers], [1, 2, 3, 4])

    def test_without_the_order_the_legacy_prompt_still_stops_the_plan(self):
        ad = Fake([select(1, "M5"), surge(2, "M5"), menu(3, unit="M5")])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["activate M5", "move -3,-7.5"])
        self.assertIn("STOPPED before step 2: a new prompt needs a choice (relentless_surge)", out)

    def test_another_units_menu_after_the_prompt_still_stops(self):
        # the engine moved on to M6 (M5 could not act): never play M5's steps with M6
        ad = Fake([select(1, "M5", "M6"), surge(2, "M5"), menu(3, unit="M6")])
        core = Core(ad)
        core.orders.set("legacy relentless_surge never")
        core.wait_for_turn(1)
        out = core.act(["activate M5", "attack E1"])
        self.assertIn("STOPPED before step 2", out)
        self.assertEqual([a[0] for a in ad.answers], [1, 2])


class TestStateFull(unittest.TestCase):
    """Item 2 (review8 B10): the handbook's `state full` is accepted by the CLI (MCP: detail 'full')."""

    def _cli(self, *argv):
        calls = []

        def fake_call(port, fn, args, tf):
            calls.append((fn, args))
            return "ok"

        out = io.TextIOWrapper(io.BytesIO(), encoding="utf-8")  # main() reconfigures stdout
        with mock.patch.object(cli, "call", fake_call), redirect_stdout(out):
            cli.main(list(argv))
        return calls

    def test_state_forms(self):
        self.assertEqual(self._cli("state"), [("state", {"detail": "full"})])
        self.assertEqual(self._cli("state", "full"), [("state", {"detail": "full"})])
        self.assertEqual(self._cli("state", "brief"), [("state", {"detail": "brief"})])
        self.assertEqual(self._cli("state", "--brief"), [("state", {"detail": "brief"})])

    def test_the_handbook_names_it(self):
        self.assertIn("`state full`", handbook_text())


class TestPlaceCardAtPoint(unittest.TestCase):
    """Item 3 (review8 B10): v09 p1 #27 'place Bloodfrenzy Berserker -12.9,-10.5' was refused."""

    def _prompt(self):
        opts = [
            {"code": "1", "label": "place Primal Totem", "kind": "place", "x": 3.0, "z": 4.0, "staged_idx": 1},
            {"code": "2", "label": "done", "kind": "answer"},
        ]
        pr = prompt(1, "deploy_place", opts)
        pr["staged"] = [{"idx": 1, "card": "Primal Totem"}, {"idx": 2, "card": "Bloodfrenzy Berserker"}]
        pr["staged_idx"] = 1
        return pr

    def _act(self, step):
        ad = Fake([self._prompt(), menu(2)])
        core = Core(ad)
        core.wait_for_turn(1)
        return core.act([step]), ad

    def test_place_card_x_z(self):
        out, ad = self._act("place Bloodfrenzy Berserker -12.9,-10.5")
        self.assertEqual(ad.answers[0][1:], (None, {"staged_idx": 2, "position": [-12.9, -10.5]}), out)

    def test_place_card_at_x_z(self):
        out, ad = self._act("place Bloodfrenzy Berserker at -12.9,-10.5")
        self.assertEqual(ad.answers[0][1:], (None, {"staged_idx": 2, "position": [-12.9, -10.5]}), out)

    def test_place_card_at_bracketed_x_z(self):
        _, ad = self._act("place Bloodfrenzy at (-12.9, -10.5)")
        self.assertEqual(ad.answers[0][1:], (None, {"staged_idx": 2, "position": [-12.9, -10.5]}))

    def test_a_listed_point_of_the_named_card_is_its_option(self):
        _, ad = self._act("place Primal Totem 3,4")
        self.assertEqual(ad.answers[0][1], "1")

    def test_a_listed_point_of_another_card_is_never_taken(self):
        _, ad = self._act("place Bloodfrenzy Berserker 3,4")
        self.assertEqual(ad.answers[0][1:], (None, {"staged_idx": 2, "position": [3.0, 4.0]}))

    def test_a_card_not_staged_is_refused(self):
        out, ad = self._act("place Knight 3,4")
        self.assertEqual(ad.answers, [])
        self.assertIn("'Knight' is not staged now", out)

    def test_a_hazardous_custom_point_still_stops(self):
        ad = Fake([self._prompt(), menu(2)])
        ad.query_reply["check_place"] = {"hazard": 3}
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["place Bloodfrenzy Berserker -12.9,-10.5"])
        self.assertIn("is in Hazardous terrain", out)
        self.assertEqual(ad.answers, [])

    def test_the_handbook_names_the_forms(self):
        hb = (
            handbook_text()
            + "\n"
            + "\n".join(
                (_C.HELP_DEPLOY, _C.HELP_ITEMS, _C.HELP_END_ALL, _C.HELP_GRANT, _C.HELP_TARGETS, _C.HELP_ORDERS)
            )
        )  # S292 (H1): the syntax blocks moved out of HANDBOOK.md are shown at their prompts / the orders reply
        self.assertIn('"place <card> X,Z"', hb)
        self.assertIn('"place <card>@(X,Z)"', hb)


class TestEndThenEndAll(unittest.TestCase):
    """Item 4 (review8 'end all inconsistent'): `end` directly followed by `end all[!]` acts as `end all[!]`."""

    def _queue(self):
        def m(i, u, opts=None):
            return dict(menu(i, unit=u, opts=opts), round=2)

        def s(i, *us):
            return dict(select(i, *us), round=2)

        dep = dict(prompt(9, "deploy_select", [{"code": "1", "label": "stage Knight"}]), round=3)
        return [m(1, "M1"), s(2, "M2", "M3"), m(3, "M2"), s(4, "M3"), m(5, "M3"), dep]

    def test_end_then_end_all_bang_ends_every_unit(self):
        ad = Fake(self._queue())
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["end", "end all!"])
        self.assertEqual([a[0] for a in ad.answers], [1, 2, 3, 4, 5])
        # round 12b: the two steps are reported apart (one run as before), each naming what it ended
        self.assertIn("step 1 'end': M1's activation ended", out)
        self.assertIn("step 2 'end all!': every other unit of yours left this round ended: M2, M3", out)
        self.assertIn("plan done", out)
        # S180: the number counts the decisions SHOWN to this seat (the plan's answers take none)
        self.assertIn("DECISION #2 deploy_select", out)

    def test_end_then_end_all_ends_this_unit_although_it_has_an_attack(self):
        # the plain 'end' names this unit: its legal attack does not stop it; the next unit's does
        ad = Fake(self._queue())
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["end", "end all"])
        self.assertEqual([a[0] for a in ad.answers], [1, 2])
        self.assertIn("STOPPED in 'end all' at M2 (2 AP): still legal attack E1", out)

    def test_end_then_other_steps_says_they_are_dropped_because_the_turn_passes(self):
        wait = {"status": "waiting", "who": "opponent"}
        ad = Fake([menu(1)], lambda dec, code, value, ad: {"delivered": "end activation", "events": [], "next": wait})
        core = Core(ad, two_seat=True)
        core.wait_for_turn(1)
        out = core.act(["end", "activate M2", "end"])
        # round 14 (review11d Q16(3)): one wording whatever the opponent now decides
        self.assertIn("STOPPED before step 2: the decision is the opponent's now", out)
        self.assertIn("steps after an 'end' are dropped", out)
        self.assertIn("NOT CARRIED OUT (2)", out)

    def test_the_handbook_says_it(self):
        self.assertIn("`end` directly followed by `end all`", handbook_text())


class TestRulesByStartOfName(unittest.TestCase):
    """Item 5 (review8 B10): `rules Runefold` found nothing while `rules Runefold Acquisition` worked."""

    def _core(self, known):
        ad = Fake([menu(1)])

        def query(op, **kw):
            ad.queries.append((op, kw))
            if op == "card" and kw.get("name") in known:
                return {"name": kw["name"], "type": "skill", "cost": "0 AP", "text": known[kw["name"]]}
            return {}

        ad.query = query
        return Core(ad), ad

    def test_a_unique_start_of_a_name_gives_its_text(self):
        core, ad = self._core({"Molech's Augury": "level 1: ..."})
        out = core.rules("Molech")
        self.assertIn("Molech's Augury (skill", out)
        self.assertEqual(ad.queries[-1], ("card", {"name": "Molech's Augury"}))

    def test_several_names_are_listed(self):
        core, _ = self._core({})
        out = core.rules("Runefold")
        self.assertIn("'Runefold' is the start of several names", out)
        for n in ("Runefold Acquisition", "Runefold Gauntlet", "Runefold Ward"):
            self.assertIn(n, out)

    def test_the_whole_name_still_goes_straight_to_the_engine(self):
        core, ad = self._core({"Runefold Acquisition": "You may play basic or elite spells from your discard pile"})
        out = core.rules("Runefold Acquisition")
        self.assertIn("Runefold Acquisition (skill", out)
        self.assertEqual(len(ad.queries), 1)

    def test_a_rule_word_still_finds_its_section(self):
        core, _ = self._core({})
        self.assertNotIn("start of several names", core.rules("Hazardous"))


class TestBothShortAlarmGate(unittest.TestCase):
    """Item 6 (review8 B8): the both-short `!!! DECK` alarm fired from the first view at 0-0."""

    def _view(self, rnd, m, o, short=16):
        ck = {
            "me": {"deck": 23, "need": 2, "short_round": short},
            "opp": {"deck": 23, "need": 2, "short_round": short},
            "first_short": "both",
            "margin_rounds": 0,
            "both_short_round": short,
        }
        return view(round=rnd, me=dict(VIEW["me"], mastery=m), opp=dict(VIEW["opp"], mastery=o), clock=ck)

    def test_no_alarm_at_the_first_view(self):
        ad = Fake([menu(1)])
        # AMENDED S319 (triage7 item 1): the deck end's words only within 2 rounds of it; R3 short (was R16) for R1
        ad.view_data = self._view(1, 0, 0, short=3)
        out = Core(ad).wait_for_turn(1)
        self.assertNotIn("!!! DECK:", out)
        self.assertIn("BOTH short at the R3 Refresh", out, "the clock line keeps the fact")

    def test_no_alarm_while_mastery_rises(self):
        core = Core(Fake([menu(1)]))
        core.mastery_by_round = {3: 10, 4: 20}
        # round 14 (review11d Q2): BEHIND at a shared short Refresh the alarm is up whatever was scored lately; the
        # gate (no rise for two rounds) is kept for a LEVEL seat
        # AMENDED S319 (triage7 item 1): the deck end's words only within 2 rounds of it; R7 short (was R16) for R5
        core.adapter.view_data = self._view(5, 25, 30, short=7)
        self.assertIn("!!! DECK:", core.wait_for_turn(1))
        core2 = Core(Fake([menu(1)]))
        core2.mastery_by_round = {3: 10, 4: 20}
        core2.adapter.view_data = self._view(5, 25, 25, short=7)
        # AMENDED round 16 (review13d H1, the ten-round 20-20 standoff): LEVEL at a shared short Refresh gets the alarm
        self.assertIn("!!! DECK:", core2.wait_for_turn(1))

    def test_the_alarm_when_mastery_has_not_risen_for_two_rounds(self):
        # AMENDED S163 (live drive 1, L3): a LEVEL seat at a shared short Refresh gets no alarm whatever its recent
        # score (a draw as things stand: the clock line says it); BEHIND and stale, the alarm names the stale run
        core = Core(Fake([menu(1)]))
        core.mastery_by_round = {2: 20, 3: 20, 4: 20}
        # AMENDED S319 (triage7 item 1): the deck end's words only within 2 rounds of it; R7 short (was R16) for R5
        core.adapter.view_data = self._view(5, 20, 20, short=7)
        # AMENDED round 16 (review13d H1, the ten-round 20-20 standoff): LEVEL at a shared short Refresh gets the alarm
        self.assertIn("(+0 to draw)", core.wait_for_turn(1))
        core2 = Core(Fake([menu(1)]))
        core2.mastery_by_round = {2: 20, 3: 20, 4: 20}
        core2.adapter.view_data = self._view(5, 20, 22, short=7)
        out = core2.wait_for_turn(1)
        self.assertIn("!!! DECK: you and the enemy come up short at the R7 Refresh", out)
        self.assertIn("(you are behind; yours has been 20 since the start of R2)", out)

    def test_the_alarm_in_the_last_three_rounds_before_the_short_refresh(self):
        ad = Fake([menu(1)])
        # AMENDED S319 (triage7 item 1): the deck end's words only within 2 rounds of it; R14 (was R13, 3 rounds from R16)
        ad.view_data = self._view(14, 30, 31)
        self.assertIn("!!! DECK: you and the enemy come up short at the R16 Refresh", Core(ad).wait_for_turn(1))
        # AMENDED S163 (live drive 1, L3): no three-round gate for a LEVEL seat any more: level is a draw, no alarm
        # however close the Refresh (behind: always up)
        ad2 = Fake([menu(1)])
        ad2.view_data = self._view(14, 31, 31)
        # AMENDED round 16 (review13d H1, the ten-round 20-20 standoff): LEVEL at a shared short Refresh gets the alarm
        self.assertIn("!!! DECK:", Core(ad2).wait_for_turn(1))
        ad3 = Fake([menu(1)])
        ad3.view_data = self._view(1, 0, 0)  # 0-0 in round 1: nothing could score yet (the S163 first view)
        self.assertNotIn("!!! DECK:", Core(ad3).wait_for_turn(1))


class TestHandbookRound11(unittest.TestCase):
    """Item 7: the handbook's short factual additions."""

    def test_the_lines(self):
        hb = handbook_text()
        for s in (
            # S300: reworded "Dual Spell needs both channels from hand: a Runefold Acquisition cast is neither"
            "a Runefold Acquisition cast is neither",
            "Everkeep Reliquary's trade prompt can open in the middle of an attack",
            # amended round 16 (review13c G12): the line names Entrap the Mind and Teleport too
            'a swap (Amblis Transposition), a push (Heartstab Blast 2"), a pull',
            "a group attack is a sequence of single activations",
            # round 14: the advice line before the stop's fact went (handbook advice sweep); the fact stays
            "one more move would reach a husk's claim range",
        ):
            self.assertIn(s, hb)


if __name__ == "__main__":
    unittest.main()
