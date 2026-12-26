"""Round 12b, the Python side (review9 on games v11 / v12): Fake-adapter tests of core.py, the CLI / MCP `deck`
command and the handbook.

    python -m unittest scripts.agent_bridge.tests.test_r12b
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
import mcp_server  # noqa: E402
from adapter import ConsoleAdapter  # noqa: E402
from core import Core, handbook_text, seat_events  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402

WAIT_OPP = {"status": "waiting", "who": "opponent"}


def view(**kw):
    v = json.loads(json.dumps(VIEW))
    v.update(kw)
    return v


def clock_view(rnd, m, o, first="me", short=12, opp_short=14):
    ck = {
        "me": {"deck": 6, "need": 2, "short_round": short},
        "opp": {"deck": 10, "need": 2, "short_round": opp_short if first != "both" else short},
        "first_short": first,
        "margin_rounds": 0 if first == "both" else 2,
        "both_short_round": short if first == "both" else None,
    }
    return view(round=rnd, me=dict(VIEW["me"], mastery=m), opp=dict(VIEW["opp"], mastery=o), clock=ck)


def stale_core(ad, rnd=6, m=20):
    core = Core(ad)
    core.mastery_by_round = {r: m for r in range(2, rnd)}
    return core


class TestHandbook(unittest.TestCase):
    """Items 1, 2, 9: the handbook says what round 12 made true, the Frenzied FAQ, the new facts, `deck`."""

    def setUp(self):
        self.hb = handbook_text()

    def test_a_declined_window_is_shown_only_for_public_windows(self):
        # round 12: a hidden window (a swift ...) leaves no note; the old line promised one for every window
        self.assertNotIn("(a swift, a retaliation, an absorb)", self.hb)
        self.assertIn("retaliation, an absorb, Andravon's Protection", self.hb)
        self.assertIn("A hidden window (a swift", self.hb)

    def test_frenzied_quotes_the_faq(self):
        self.assertIn("can I play Channels before charging? A: Yes", self.hb)
        self.assertIn("such as Dash) before charging?", self.hb)
        self.assertIn("must charge an enemy if able", self.hb)
        self.assertNotIn("must activate before your others and must charge if able when not engaged", self.hb)

    def test_the_new_facts(self):
        for s in (
            "takes cards off your deck",  # tutors, searches, banishes shorten the deck
            "whole base",  # the board edge
            "has no path until they move",  # amended round 16: the advice half of the line went, the fact stays
            "not needed",  # optional follow-up steps
            # Griza run 4 (item 15): only a banish WITHOUT a defeat scores nothing (FAQ, MASTERY)
            "Banishing a unit without defeating it gives no mastery",
            "`deck`",
        ):
            self.assertIn(s, self.hb)


class TestDeckAlarmEndAll(unittest.TestCase):
    """Item 3: `end all!` stops once while the seat's own `!!! DECK` alarm is up and the unit still has a legal
    attack, charge or cast; the alarm says the mastery needed."""

    def _run(self, opts=None, first="me", m=20, o=25, plan=("end all!",)):
        ad = Fake([dict(menu(1, opts=opts), round=6), dict(prompt(2, "deploy_select", []), round=7)])
        # AMENDED S319 (triage7 item 1): a deck end more than 2 rounds away is one neutral clock line (no alarm), so the
        # short Refresh is R8 (was R12) for R6
        ad.view_data = clock_view(6, m, o, first=first, short=8, opp_short=10)
        core = stale_core(ad, 6, m)
        core.wait_for_turn(1)
        return core, ad, core.act(list(plan))

    def test_the_alarm_line_says_the_mastery_needed(self):
        _, _, out = self._run()
        self.assertIn("+20 needed before it (40 or more and ahead of the enemy's 25)", out)
        _, _, out2 = self._run(first="both", m=20, o=25)
        self.assertIn("+6 net needed to be ahead there (your gain minus the enemy's)", out2)

    def test_end_all_stops_once_with_the_facts(self):
        core, ad, out = self._run(plan=("end all",))
        self.assertEqual(ad.answers, [])
        self.assertIn("STOPPED in 'end all' at M1 (2 AP): !!! DECK", out)
        self.assertIn("you come up short at the R8 Refresh before the enemy", out)
        self.assertIn("mastery you 20, enemy 25", out)
        self.assertIn("+20 needed", out)
        # round 13 (review10b U8, review10a T8): only attacks count (the cast is no longer named), every unit listed
        self.assertIn("Attacks legal this round: M1: attack E1 (Knight) | none for your other units", out)
        out2 = core.act(["end all!"])
        self.assertNotIn("STOPPED", out2)
        self.assertEqual([a[0] for a in ad.answers], [1])

    def test_end_all_bang_ends_regardless_and_notes_the_alarm(self):
        # owner's ruling 2026-12-25: `end all!` ends every unit regardless, as the help text says; the deck alarm is
        # one note line in the reply, never a stop
        _core, ad, out = self._run()
        self.assertNotIn("STOPPED", out)
        self.assertEqual([a[0] for a in ad.answers], [1])
        note = next((ln.strip() for ln in out.split("\n") if ln.strip().startswith("(end all!: !!! DECK")), None)
        self.assertIsNotNone(note, out)
        self.assertIn("mastery you 20, enemy 25", note)
        self.assertIn("Attacks legal this round: M1: attack E1 (Knight)", note)

    def test_plain_end_all_stops_on_it_too(self):
        _, ad, out = self._run(plan=("end all",))
        self.assertIn("STOPPED in 'end all' at M1 (2 AP): !!! DECK", out)
        self.assertEqual(ad.answers, [])

    def test_no_alarm_no_stop(self):
        _, ad, out = self._run(m=30, o=20, first="opp")
        self.assertNotIn("!!! DECK", out.split("\n")[0])
        self.assertEqual([a[0] for a in ad.answers], [1])

    def test_a_cast_alone_is_not_enough_and_a_move_is_not(self):
        # round 13 (review10b U8, review10a T8): the stop came at a unit with only Barter / Call to Arms (deck-takers
        # that score nothing) and missed the unit with the charge: a cast alone no longer stops it
        cast_only = [
            {"code": "1", "label": "cast Fireball", "kind": "spell", "card": "Fireball"},
            {"code": "2", "label": "end activation", "kind": "end"},
        ]
        _, ad, out = self._run(opts=cast_only)
        self.assertNotIn("STOPPED", out)
        self.assertEqual([a[0] for a in ad.answers], [1])
        move_only = [
            {"code": "1", "label": "move", "kind": "move", "x": 1.0, "z": 2.0},
            {"code": "2", "label": "end activation", "kind": "end"},
        ]
        _, ad2, out2 = self._run(opts=move_only)
        self.assertNotIn("STOPPED", out2)
        self.assertEqual([a[0] for a in ad2.answers], [1])


class TestStepsNotNeeded(unittest.TestCase):
    """Item 4: a step naming an answer at a prompt that did not open is 'not needed', not an error."""

    def test_the_last_target_auto_resolved(self):
        blast = [
            {"code": "1", "label": "blast E10 (Kar-Mamok)"},
            {"code": "2", "label": "blast E5 (Paxos Gorehorn)"},
        ]
        ad = Fake([menu(1), prompt(2, "blast_order", blast), menu(3, ap=0)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["cast Fireball", "blast E10", "blast E5"])
        self.assertIn("step 3 'blast E5' not needed: blast_order did not open", out)
        self.assertIn("plan done", out)
        self.assertNotIn("STOPPED", out)

    def test_an_optional_reaction_answer_and_the_plan_goes_on(self):
        ad = Fake(
            [
                prompt(1, "swift_reaction", [{"code": "1", "label": "decline", "kind": "decline"}]),
                dict(menu(2, unit="M1"), unit_mine=True),
                menu(3, unit="M1", ap=0),
            ]
        )
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["decline", "do not distract", "attack E1"])
        self.assertIn("step 2 'do not distract' not needed: distract did not open", out)
        self.assertEqual([a[0] for a in ad.answers], [1, 2])
        self.assertIn("plan done", out)

    def test_an_action_step_still_stops(self):
        ad = Fake([menu(1), menu(2, ap=1)])
        core = Core(ad)
        # a granted charge's pick prompt lists "charge E9 ..." labels: still an action step, never skipped
        core.labels_seen["charge e9 (knight)"] = "action_granted_charge_pick"
        core.wait_for_turn(1)
        out = core.act(["move 1,2", "charge E9"])
        self.assertIn("STOPPED at step 2 ('charge E9')", out)
        self.assertNotIn("not needed", out)

    def test_the_first_step_at_the_shown_menu_still_stops(self):
        ad = Fake([menu(1)])
        core = Core(ad)
        core.labels_seen["do not distract"] = "distract"
        core.wait_for_turn(1)
        out = core.act(["do not distract"])
        self.assertIn("STOPPED at step 1", out)


class TestEndThenEndAllDistinct(unittest.TestCase):
    """Item 4: `end` then `end all!` in one plan: the reply names what each step ended."""

    def test_each_step_is_named(self):
        def m(i, u):
            return dict(menu(i, unit=u), round=2)

        sel = dict(prompt(2, "action_select_unit", [{"code": "1", "label": "activate M2"}]), round=2)
        ad = Fake([m(1, "M1"), sel, m(3, "M2"), dict(prompt(9, "deploy_select", []), round=3)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["end", "end all!"])
        self.assertIn("step 1 'end': M1's activation ended", out)
        self.assertIn("step 2 'end all!': every other unit of yours left this round ended: M2", out)
        self.assertEqual([a[0] for a in ad.answers], [1, 2, 3])


class TestRefusedStepState(unittest.TestCase):
    """Item 4: after a refused step the reply says the unit's state and what `end` does (no way back)."""

    def test_refused(self):
        def on_answer(dec, code, value, ad):
            return {
                "delivered": "attack E1",
                "error": "the engine did not carry it out (nothing changed)",
                "events": ["Frenzied: must charge an enemy first"],
                "next": menu(1),
            }

        ad = Fake([menu(1)], on_answer)
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["attack E1"])
        self.assertIn("REFUSED at step 1", out)
        self.assertIn("the engine said: Frenzied: must charge an enemy first", out)
        self.assertIn("M1 is still active with 2 AP", out)
        self.assertIn("'end' ends its activation with that AP unused", out)
        self.assertIn("no way back to the unit choice", out)

    def test_a_stopped_step_at_the_units_menu(self):
        ad = Fake([menu(1)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["charge E9"])
        self.assertIn("M1 is still active with 2 AP", out)


class TestWarningNoise(unittest.TestCase):
    """Item 5: the same casts are warned once a round; 'Undo no longer available' is dropped."""

    def _end(self, core, ad, i, unit, opts):
        ad.queue = [dict(menu(i, unit=unit, opts=opts), round=4)]
        core.wait_for_turn(1)
        return core.act(["end"])

    CASTS = [
        {"code": "1", "label": "cast Duplicate", "kind": "spell", "card": "Duplicate"},
        {"code": "2", "label": "cast Telekinesis", "kind": "spell", "card": "Telekinesis"},
        {"code": "9", "label": "end activation", "kind": "end"},
    ]

    def test_once_a_round_unless_the_set_changes(self):
        ad = Fake([])
        core = Core(ad)
        # amended round 17 (review14d M13): the after-the-end WARNING is dropped (it could change nothing)
        charge = [{"code": "3", "label": "charge E7", "kind": "charge", "target": "E7"}] + self.CASTS
        for i, (u, opts) in enumerate((("M1", self.CASTS), ("M2", self.CASTS), ("M3", charge)), 1):
            self.assertNotIn("WARNING", self._end(core, ad, i, u, opts))

    def test_undo_line_dropped(self):
        lines = ["Undo no longer available — something other than the move has happened.", "[damage] x"]
        self.assertEqual(seat_events(lines), ["[damage] x"])


class TestPointsAndNumbers(unittest.TestCase):
    """Item 6: a granted move takes the option's coordinates; bare numbers across consecutive prompts."""

    GRANTED = [
        {"code": "8", "label": 'move away from E13 (retreat: 18.1" from it after)', "x": 12.0, "z": -11.4},
        {"code": "9", "label": 'move away from E13 (retreat: 14.6" from it after)', "x": 13.7, "z": -6.7},
        {"code": "11", "label": "decline"},
    ]

    def _granted(self, step):
        ad = Fake([dict(prompt(1, "action_granted_move", self.GRANTED), unit="M3"), menu(2, unit="M3", ap=0)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act([step])
        return ad, out

    def test_coordinates_pick_the_listed_option(self):
        for step in ("13.7,-6.7", "at 13.7,-6.7", "@(13.7,-6.7)", "(13.7, -6.7)"):
            ad, out = self._granted(step)
            self.assertEqual(ad.answers[0][:2], (1, "9"), (step, out))

    def test_the_label_with_its_point(self):
        ad, _ = self._granted('move away from E13 (retreat: 14.6" from it after)@(13.7,-6.7)')
        self.assertEqual(ad.answers[0][:2], (1, "9"))

    def test_two_bare_numbers_across_consecutive_prompts(self):
        # AMENDED S320 (triage8 (e) / M1: a number written ahead picked by position in a list the seat never saw,
        # 013p2 l135, 000p2 l213): the second, unseen menu stops the plan and is shown
        a = prompt(1, "deadly_bargain_return", [{"code": "1", "label": "Knight"}, {"code": "2", "label": "Raider"}])
        a["prompt"] = "return a unit from your discard to your hand"
        b = prompt(2, "deadly_bargain_spirit", [{"code": "1", "label": "Shade"}, {"code": "2", "label": "none"}])
        b["prompt"] = "play a Spirit in place of the banished ally"
        ad = Fake([a, b, menu(3, ap=0)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["2", "1"])
        self.assertEqual([x[:2] for x in ad.answers], [(1, "2")])
        self.assertIn("(at deadly_bargain_return: return a unit from your discard to your hand)", out)
        self.assertIn("a menu you have not seen", out)
        self.assertIn("1=Shade", out)

    def test_a_bare_number_at_an_action_menu_is_still_refused(self):
        a = prompt(1, "deadly_bargain_return", [{"code": "1", "label": "Knight"}])
        ad = Fake([a, menu(2)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["1", "2"])
        self.assertEqual(len(ad.answers), 1)
        self.assertIn("a menu you have not seen", out)


class TestSpellOutcomes(unittest.TestCase):
    """Item 7: echo before and after a cancel; units moved by the plan's effects; a private line stays private."""

    def test_echo_after_a_cancel(self):
        dil = prompt(2, "action_select_spell_target", [{"code": "1", "label": "cancel"}])
        ad = Fake([menu(1), dil, menu(3)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["cast Fireball", "cancel"])
        self.assertIn("ECHO 4 -> 4 (nothing spent)", out)

    def test_echo_spent(self):
        def on_answer(dec, code, value, ad):
            ad.view_data = view(me=dict(VIEW["me"], echo=1))
            return None

        ad = Fake([menu(1), menu(2, ap=1)], on_answer)
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["cast Fireball"])
        self.assertIn("ECHO 4 -> 1 (spent 3)", out)

    def test_a_unit_pushed_by_the_cast(self):
        def on_answer(dec, code, value, ad):
            v = view(active={"id": "M1", "ap": 1, "reach": [{"id": "E1", "rim": 6.2}]})
            v["units"] = [VIEW["units"][0], dict(VIEW["units"][1], x=5.5, z=6)]
            ad.view_data = v
            return None

        ad = Fake([menu(1), menu(2, ap=1)], on_answer)
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["cast Fireball"])
        self.assertIn('MOVED since this plan began (other than M1): E1 (4,4) -> (5.5,6), now 6.2" from M1', out)

    def test_a_private_line_reaches_the_caster_only(self):
        secret = "Mind Harvest: player2's hand: Curse of Lethargy, Fleshripper"

        def on_answer(dec, code, value, ad):
            return {"delivered": "cast Fireball", "events": [], "private": [secret], "next": menu(2, ap=1)}

        ad1 = Fake([menu(1), menu(2, ap=1)], on_answer)
        c1 = Core(ad1, two_seat=True)
        c1.seat = "player1"
        c1.wait_for_turn(1)
        out = c1.act(["cast Fireball"])
        self.assertIn(f"PRIVATE (your seat only): {secret}", out)
        self.assertNotIn(secret, json.dumps(c1.summary()))
        # the other seat: a private line tagged for player1 that reached it anyway is dropped
        ad2 = Fake([dict(menu(5), seat="player2", events=[f"[private player1] {secret}", "[damage] E1 lost 2"])])
        c2 = Core(ad2, two_seat=True)
        c2.seat = "player2"
        out2 = c2.wait_for_turn(1)
        self.assertNotIn("Curse of Lethargy", out2)
        self.assertIn("[damage] E1 lost 2", out2)
        self.assertEqual(seat_events([f"[private player1] {secret}"], "player1"), [f"[private player1] {secret}"])
        self.assertEqual(seat_events([f"[private player1] {secret}"], None), [])


class TestThreatsAndBatching(unittest.TestCase):
    """Item 8: the ranged reach in `threats`; harm reported after the seat's last unit of the round is a line."""

    def test_ranged_reach(self):
        ad = Fake([menu(1)])
        ad.query_reply["threats"] = {
            "text": "THREATS ...",
            "ranged_reach": [{"id": "E4", "card": "Deadeye Archer", "rng": 10, "move_reach": 15}],
        }
        out = Core(ad).helper("threats")
        self.assertIn("THREATS ...", out)
        self.assertIn(
            'ENEMY RANGED REACH (rim to rim, the engine\'s range): E4 Deadeye Archer 10" (15" after one move)', out
        )
        ad.query_reply["threats"] = {"text": "THREATS ..."}
        self.assertEqual(Core(ad).helper("threats"), "THREATS ...")

    def test_harm_after_the_last_unit_is_a_line(self):
        def on_answer(dec, code, value, ad):
            v = view()
            v["units"] = [dict(VIEW["units"][0], hp=4), VIEW["units"][1]]
            ad.view_data = v
            return {"delivered": "end activation", "events": [], "next": dict(WAIT_OPP)}

        only_end = [{"code": "1", "label": "end activation", "kind": "end"}]
        nxt = dict(prompt(2, "deploy_select", [{"code": "1", "label": "done staging"}]), round=5)
        ad = Fake([dict(menu(1, opts=only_end), round=4, unit_mine=True), nxt], on_answer)
        core = Core(ad, two_seat=True)
        core.wait_for_turn(1)
        out = core.act(["end all"])
        self.assertNotIn("STOPPED", out)
        self.assertIn("(meanwhile the enemy: M1 took 6 damage)", out)


class TestDeckCommand(unittest.TestCase):
    """Item 9: the seat's own remaining deck as a sorted multiset."""

    def test_sorted_multiset(self):
        ad = Fake([menu(1)])
        ad.query_reply["deck"] = {"cards": ["Raider", "Fireball", "Raider", "Knight"]}
        out = Core(ad).state("deck")
        self.assertIn("YOUR DECK (4 cards; sorted by name, the order is hidden): Fireball; Knight; 2x Raider", out)
        ad.query_reply["deck"] = {"cards": [{"card": "Raider", "n": 2, "type": "unit", "cost": 4}, {"card": "Axe"}]}
        self.assertIn("(3 cards;", Core(ad).state("deck"))
        self.assertIn("Axe; 2x Raider (unit, 4)", Core(ad).state("deck"))

    def test_not_available(self):
        ad = Fake([menu(1)])
        self.assertIn("deck: not available", Core(ad).state("deck"))

        def boom(op, **kw):
            raise ValueError("unknown query 'deck'")

        ad.query = boom
        self.assertIn("deck: not available", Core(ad).state("deck"))

    def test_the_adapter_allows_it(self):
        self.assertEqual(ConsoleAdapter.query_request("deck"), {"op": "deck"})

    def test_cli_and_mcp(self):
        calls = []

        def fake_call(port, fn, args, tf):
            calls.append((fn, args))
            return "ok"

        out = io.TextIOWrapper(io.BytesIO(), encoding="utf-8")
        with mock.patch.object(cli, "call", fake_call), redirect_stdout(out):
            cli.main(["deck"])
        self.assertEqual(calls, [("state", {"detail": "deck"})])
        self.assertIn("deck", {t["name"] for t in mcp_server.TOOLS})
        srv = mcp_server.Server(out=io.StringIO())
        seen = []
        srv.session.call = lambda fn, args: seen.append((fn, args)) or "ok"
        srv.handle({"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "deck", "arguments": {}}})
        self.assertEqual(seen, [("state", {"detail": "deck"})])


class TestMinor(unittest.TestCase):
    """Item 10: review9's cheap minor rows on the Python side."""

    def test_chaotic_impulse_costs_echo(self):
        from core import PROMPT_HELP

        self.assertNotIn("for free", PROMPT_HELP["chaotic_impulse"])
        self.assertIn("paying its echo", PROMPT_HELP["chaotic_impulse"])
        self.assertIn("exhausted", PROMPT_HELP["distract"])
        self.assertIn("from your deck", PROMPT_HELP["call_the_fallen"])

    def test_no_clock_after_game_over(self):
        ad = Fake([menu(1)])
        ad.view_data = dict(clock_view(13, 20, 35), phase="game_over")
        out = Core(ad).wait_for_turn(1)
        self.assertNotIn("DECK CLOCK", out)

    def test_since_needs_the_same_total_through_the_round(self):
        # review9 B16(11): "since the start of R2" while mastery had been 10 in R3
        ad = Fake([menu(1)])
        # AMENDED S319 (triage7 item 1): a deck end more than 2 rounds away is one neutral clock line (no alarm), so the
        # short Refresh is R7 (was R12) for R5
        ad.view_data = clock_view(5, 20, 25, short=7, opp_short=9)
        core = Core(ad)
        core.mastery_by_round = {2: 20, 3: 20, 4: 20}
        core.mastery_seen = {2: {20}, 3: {20, 10}, 4: {20}}
        out = core.wait_for_turn(1)
        self.assertIn("since the start of R4", out)


if __name__ == "__main__":
    unittest.main()
