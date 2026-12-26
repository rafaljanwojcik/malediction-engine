"""Round 13b: core.py against the round-13 Lua side (lua/agent_view.lua, scripts/agent_bridge/bridge.lua) and the
engine's new prompts (docs/progress/phase_4i.md), on the Fake adapter.

    python -m unittest scripts.agent_bridge.tests.test_r13b
"""

from __future__ import annotations

import io
import sys
import unittest
from contextlib import redirect_stdout
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import cli  # noqa: E402
from core import HAND_GATED, PROMPT_HELP, Core, Orders, lua_hand_gated  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402
from test_r13 import two_seat, units, view  # noqa: E402

HIDDEN_SWIFT = "[OPP] swift_reaction -> decline"

# the Lua race facts as AB.race_deck_end builds them (both decks short at the R12 Refresh, 20-25)
DECIDED = {
    "round": 12,
    "net": 6,
    "text": "both decks come up short at the R12 Refresh: there the totals decide it (more mastery wins, equal is a "
    "draw): you 20, enemy 25: +6 net to be ahead there (+5 to draw)",
}
HELD = {
    "units": 2,
    "echo": 35,
    "cards": 9,
    "text": "at the R12 Refresh units, echo and cards still held score nothing: you hold 2 units in hand (Revalis "
    "Penitent 5, Greed 3), 35 echo, 9 cards",
}
SAME = (
    "the enemy reaching 40 before the R12 Refresh is the same result for you as that Refresh (a loss as things stand)"
)


def race(**me):
    r = {
        "me": dict(
            {
                "mastery": 20,
                "need": 20,
                "decided": DECIDED,
                "net_needed": 6,
                "attackable": [
                    {"target": "E12", "worth": 8, "carrier": True, "by": ["M10 charge", "M3"]},
                    {"target": "E3", "worth": 4, "by": ["M3 after a move"]},
                ],
                "attackable_rest": 2,
                "held": HELD,
                "defeats": [{"target": "E12", "worth": 8, "by": ["M10"]}],
            },
            **me,
        ),
        "opp": {"mastery": 25, "need": 15, "same_result": SAME},
    }
    return r


CLOCK_BOTH = {
    "me": {"deck": 6, "need": 2, "short_round": 12},
    "opp": {"deck": 6, "need": 2, "short_round": 12},
    "first_short": "both",
    "margin_rounds": 0,
    "both_short_round": 12,
}


def line(out: str, start: str) -> str:
    return next(x for x in out.splitlines() if x.startswith(start))


class TestDeckEnd(unittest.TestCase):
    """Item 1: race.me.decided / net_needed / attackable (+ attackable_rest) / held, race.opp.same_result, as one
    DECK END line under the clock (the deck alarm), not in the RACE line."""

    def test_one_block_under_the_clock(self):
        ad = Fake([menu(1)])
        ad.view_data = view(race=race(), me=dict(VIEW["me"], mastery=20), opp=dict(VIEW["opp"], mastery=25))
        out = Core(ad).wait_for_turn(1)
        de = line(out, "DECK END")
        # round 14 (review11d Q19): the rounds left to score are said in the bracket
        self.assertTrue(
            de.startswith(
                "DECK END (R12 Refresh; R2: 10 rounds left to score (R2-R11)): +6 net to be ahead there (+5 to draw)"
            ),
            de,
        )
        self.assertIn("attackable this round (worth: by): E12 8 carrier: M10 charge, M3; E3 4: M3 after a move", de)
        self.assertIn("(+2 enemy units not attackable)", de)
        self.assertIn("held then scores nothing: 2 units in hand (Revalis Penitent 5, Greed 3), 35 echo, 9 cards", de)
        self.assertIn("the enemy reaching 40 before it is the same result for you (a loss as things stand)", de)
        # not repeated in the RACE line (its defeats list too: the attackable list has every worth)
        rl = line(out, "RACE")
        self.assertNotIn("attackable", rl)
        self.assertNotIn("net needed", rl)
        self.assertNotIn("units worth", rl)
        self.assertNotIn("same result", rl)
        # the decided text's rule is the clock line's (not said twice)
        self.assertNotIn("more mastery wins", de)
        lines = out.splitlines()
        self.assertLess(lines.index(line(out, "RACE")), lines.index(de) + 2)

    def test_the_net_is_the_alarms_under_the_alarm(self):
        # AMENDED S319 (triage7 item 1): the DECK END block and the alarm only within 2 rounds of the deck end: R10
        # (was R6) for the R12 Refresh
        ad = Fake([dict(menu(1), round=10)])
        ad.view_data = view(
            round=10,
            me=dict(VIEW["me"], mastery=20),
            opp=dict(VIEW["opp"], mastery=25),
            clock=CLOCK_BOTH,
            race=race(),
        )
        c = Core(ad)
        c.mastery_by_round = {r: 20 for r in range(2, 10)}
        out = c.wait_for_turn(1)
        self.assertIn("+6 net needed to be ahead there", out)  # the alarm's
        de = line(out, "DECK END")
        self.assertNotIn("+6", de)
        # round 14 (review11d Q19): the rounds left to score are said in the bracket
        self.assertTrue(
            de.startswith("DECK END (R12 Refresh; R10: 2 rounds left to score (R10-R11)): attackable this round"), de
        )
        # the block comes right after the clock and its alarm
        lines = out.splitlines()
        self.assertTrue(lines[lines.index(de) - 1].startswith("!!! DECK: you and the enemy"), lines)

    def test_short_first_has_no_decided_and_none_attackable(self):
        held = dict(
            HELD,
            units=0,
            echo=3,
            cards=2,
            text="at the R9 Refresh units, echo and cards still held score nothing: you hold 0 "
            "units in hand, 3 echo, 2 cards",
        )
        rc = race(decided=None, net_needed=None, attackable=[], attackable_rest=3, held=held)
        ad = Fake([menu(1)])
        ad.view_data = view(race=rc)
        de = line(Core(ad).wait_for_turn(1), "DECK END")
        self.assertEqual(
            de,
            # round 14 (review11d Q19): the rounds left to score are said in the bracket
            "DECK END (R9 Refresh; R2: 7 rounds left to score (R2-R8)): no enemy unit attackable this round (3 enemy units) | held then scores nothing: "
            "3 echo, 2 cards | the enemy reaching 40 before it is the same result for you (a loss as things stand)",
        )

    def test_no_block_without_the_facts(self):
        ad = Fake([menu(1)])
        ad.view_data = view(race={"me": {"mastery": 3, "need": 37}, "opp": {"mastery": 5, "need": 35}})
        self.assertNotIn("DECK END", Core(ad).wait_for_turn(1))


class TestDeckStopUsesAttackable(unittest.TestCase):
    """Item 1: the 'end all' deck-alarm stop lists the other units from race.me.attackable (no reach query per
    unit) and the active unit's after-move attacks from the menu's after_move_attacks."""

    def test_no_reach_queries(self):
        cast = [
            {"code": "1", "label": "cast Barter", "kind": "spell", "card": "Barter"},
            {"code": "2", "label": "end activation", "kind": "end"},
        ]
        # AMENDED S319 (triage7 item 1): the DECK END block and the alarm only within 2 rounds of the deck end: R10
        # (was R6) for the R12 Refresh
        d = dict(menu(1, opts=cast), round=10, after_move_attacks=[{"target": "E3", "attack_type": "melee"}])
        ad = Fake([d])
        us = units(active="M1", more_mine=("M3", "M10"))
        ad.view_data = view(
            round=10,
            me=dict(VIEW["me"], mastery=20),
            opp=dict(VIEW["opp"], mastery=25),
            clock=CLOCK_BOTH,
            race=race(),
            units=us,
        )
        c = Core(ad)
        c.mastery_by_round = {r: 20 for r in range(2, 10)}
        c.wait_for_turn(1)
        out = c.act(["end all"])
        self.assertIn("STOPPED in 'end all' at M1 (2 AP): !!! DECK", out)
        self.assertIn("Attacks legal this round: M1: attack E3 after a move (melee)", out)
        self.assertIn("M10: charge E12", out)
        self.assertIn("M3: attack E12; attack E3 after a move", out)
        self.assertNotIn("reach", [q[0] for q in ad.queries])
        self.assertEqual(ad.answers, [])


class TestClockAndDeploy(unittest.TestCase):
    def test_opening_draw_in_the_clock(self):
        ck = {
            "me": {"deck": 30, "need": 2, "short_round": 13, "opening_draw": 7},
            "opp": {"deck": 30, "need": 2, "short_round": 13, "opening_draw": 7},
            "first_short": "both",
            "both_short_round": 13,
        }
        ad = Fake([prompt(1, "mulligan", [{"code": "1", "label": "keep"}, {"code": "2", "label": "redraw"}])])
        ad.view_data = view(round=1, phase="setup", clock=ck)
        cl = line(Core(ad).wait_for_turn(1), "DECK CLOCK")
        # AMENDED S319 (triage7 item 1): at setup the R13 deck end is far: the neutral line keeps the opening draw
        self.assertIn("you deck 30 (7 drawn to the opening hand first)", cl)
        self.assertIn("enemy deck 30 (7 drawn to the opening hand first)", cl)
        self.assertNotIn("R13", cl)

    def test_place_near_says_its_note(self):
        d = dict(
            prompt(1, "deploy_place", [{"code": "1", "label": "done", "kind": "done"}]),
            staged=[{"idx": 1, "card": "Knight"}],
            staged_idx=1,
        )
        ad = Fake([d, prompt(2, "deploy_select", [{"code": "1", "label": "done staging"}])])
        ad.query_reply["place_near"] = {
            "x": 3.0,
            "z": 4.0,
            "staged_idx": 1,
            "card": "Knight",
            "nearest_enemy": {"id": "E2", "rim": 7.5},
            "note": 'nearest enemy E2 7.5" from this point (6" from M3); FRENZIED: at its activation it must charge',
        }
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["place near M3"])
        self.assertIn('(place near M3 at (3,4): nearest enemy E2 7.5" from this point (6" from M3); FRENZIED', out)
        self.assertEqual(ad.answers[0][2], {"staged_idx": 1, "position": [3.0, 4.0]})

    def test_deploy_point_texts_are_shown(self):
        opts = [
            {
                "code": "1",
                "label": "place Fleshripper",
                "kind": "place",
                "x": 1.0,
                "z": 2.0,
                "text": 'FRENZIED: it must charge at its activation if able; enemies within its SPD 6 + 1" here: E2',
            },
            {"code": "2", "label": "done", "kind": "done"},
        ]
        ad = Fake([prompt(1, "deploy_place", opts)])
        out = Core(ad).wait_for_turn(1)
        self.assertIn("  1 place Fleshripper: FRENZIED: it must charge at its activation if able; enemies within", out)

    def test_same_texts_share_one_line(self):
        fz = 'FRENZIED: it must charge at its activation if able; enemies within its SPD 6 + 1" here: E2'
        opts = [
            {
                "code": str(k),
                "label": "place Fleshripper",
                "card": "Fleshripper",
                "kind": "place",
                "x": k,
                "z": 2.0,
                "text": fz if k != 2 else "DEATH THROES here: x",
            }
            for k in (1, 2, 3)
        ] + [{"code": "4", "label": "done", "kind": "done"}]
        out = Core(Fake([prompt(1, "deploy_place", opts)])).wait_for_turn(1)
        self.assertIn(f"  1/3 Fleshripper: {fz}", out)
        self.assertIn("  2 Fleshripper: DEATH THROES here: x", out)
        self.assertEqual(out.count("FRENZIED"), 1)


class TestMoveReplies(unittest.TestCase):
    """Item 2: a nudged destination is said, also when a stop fires (the stops are judged at the landing)."""

    NUDGE = 'the engine moves your point (3,3) to (3.4,3.1) (nudged off a base it overlapped, 0.4" away)'

    def test_a_stop_names_the_nudge(self):
        ad = Fake([menu(1)])
        ad.query_reply["check_move"] = {
            "valid": True,
            "nudged": self.NUDGE,
            "landing": {"x": 3.4, "z": 3.1},
            "warning": self.NUDGE,
            "stops": ["the landing is within Overwatch range of E1"],
        }
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["move 3,3"])
        self.assertIn(f"STOPPED at step 1 ('move 3,3'): {self.NUDGE}; the landing is within Overwatch range of E1", out)
        self.assertEqual(ad.answers, [])

    def test_no_stop_the_nudge_is_a_warning_once(self):
        ad = Fake([menu(1), menu(2, ap=1)])
        ad.query_reply["check_move"] = {
            "valid": True,
            "nudged": self.NUDGE,
            "landing": {"x": 3.4, "z": 3.1},
            "warning": self.NUDGE + "; it ends engaged with E1",
        }
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["move 3,3"])
        self.assertEqual(out.count("nudged off a base"), 1, out)
        self.assertIn(f"WARNING: {self.NUDGE}; it ends engaged with E1", out)

    def test_a_shift_says_the_nudge(self):
        ad = Fake([menu(1), menu(2, ap=1)])
        ad.query_reply["check_move"] = {"valid": True, "nudged": self.NUDGE, "landing": {"x": 3.4, "z": 3.1}}
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["shift 3,3"])
        self.assertIn(f"({self.NUDGE})", out)


class TestSwapPrompts(unittest.TestCase):
    """Item 3: the deploy swap (engine S160): help lines, never auto-answered, hand-gated for the other seat."""

    EQUIP = [
        {"code": "1", "label": "equip Horned Helmet on M2 (Knight)", "kind": "equip", "card": "Horned Helmet"},
        {
            "code": "2",
            "label": 'swap attachments (two unengaged allies within 1" swap items / relics: rules 4.2)',
            "kind": "swap",
        },
        {"code": "3", "label": "done", "kind": "done"},
    ]
    SRC = [
        {"code": "1", "label": "swap from M2 (Knight; carries Horned Helmet)", "kind": "swap", "target": "M2"},
        {"code": "2", "label": "swap from M4 (Raider; carries none)", "kind": "swap", "target": "M4"},
        {"code": "3", "label": "cancel", "kind": "cancel"},
    ]
    TGT = [
        {
            "code": "1",
            "label": "swap with M4 (Raider): M2's Horned Helmet <-> M4's none",
            "kind": "swap",
            "target": "M4",
        },
        {"code": "2", "label": "cancel", "kind": "cancel"},
    ]

    def test_help_and_hand_gated(self):
        for ty in ("deploy_swap_source", "deploy_swap_target"):
            self.assertIn(ty, PROMPT_HELP)
            self.assertIn(ty, HAND_GATED)
            self.assertIn(ty, lua_hand_gated() or set())
        self.assertIn("swap", PROMPT_HELP["deploy_equip_select"])

    def test_never_auto_answered(self):
        c = Core(Fake([]))
        for ty, opts in (
            ("deploy_equip_select", self.EQUIP[1:]),
            ("deploy_swap_source", self.SRC[1:]),
            ("deploy_swap_target", self.TGT),
        ):
            d = dict(prompt(1, ty, opts), forced=True)
            self.assertFalse(c._routine(d), ty)
            # a list of one row (the engine's forced flag beside it) is still the seat's choice while a swap is open
            self.assertFalse(c._routine(dict(d, options=opts[:1])), ty)
        self.assertIsNone(Orders().apply(prompt(1, "deploy_swap_target", self.TGT)))

    def test_the_swap_by_its_labels(self):
        ad = Fake(
            [
                prompt(1, "deploy_equip_select", self.EQUIP),
                prompt(2, "deploy_swap_source", self.SRC),
                prompt(3, "deploy_swap_target", self.TGT),
                prompt(4, "deploy_equip_select", self.EQUIP),
            ]
        )
        c = Core(ad)
        out0 = c.wait_for_turn(1)
        self.assertIn("2=swap attachments", out0)
        out = c.act(["swap attachments", "swap from M2", "swap with M4"])
        self.assertEqual([a[:2] for a in ad.answers], [(1, "2"), (2, "1"), (3, "1")], out)
        # S180: the number counts the decisions SHOWN to this seat (the swap's pickers take none)
        self.assertIn("DECISION #2 deploy_equip_select", out)
        # 'target M4' names the listed row too, and 'cancel' the cancel row
        self.assertEqual(c._match_step("target M4", prompt(3, "deploy_swap_target", self.TGT), True)[0], "1")
        self.assertEqual(c._match_step("cancel", prompt(3, "deploy_swap_target", self.TGT), True)[0], "2")


def ret_offer(i):
    # the game side's own_activation: the enemy's unit is the active one
    return dict(
        prompt(
            i,
            "retaliation_offer",
            [
                {"code": "1", "label": "retaliate", "kind": "retaliate"},
                {"code": "2", "label": "decline", "kind": "decline"},
            ],
        ),
        own_activation=False,
    )


class TestOwnRetaliationHiddenWindow(unittest.TestCase):
    """Item 3: the seat's OWN retaliation (during the enemy's activation) opens the opponent's attack window only
    when it holds a reaction swift: the reply must read the same whether it held one or not."""

    def _pair(self, after_window):
        outs = []
        sel = prompt(2, "action_select_unit", [{"code": "1", "label": "activate M2 (Knight)", "kind": "activate"}])
        for window in (True, False):
            q = [ret_offer(1)] + ([dict(sel, events=[HIDDEN_SWIFT] if window else [])] if after_window else [])
            c, ad = two_seat(q, {1} if window else set())
            ad.view_data = view(units=units(active=None, more_mine=("M2",)))
            c.wait_for_turn(1)
            out = c.act(["retaliate", "activate M2"])
            nxt = c.wait_for_turn(1)
            outs.append((out, nxt, [a[:2] for a in ad.answers]))
        return outs

    def test_the_enemy_activation_ends_and_my_turn_follows(self):
        (w, wn, wa), (n, nn, na) = self._pair(True)
        self.assertEqual(w, n)
        self.assertEqual(wn, nn)
        self.assertEqual(wa, na)
        # AMENDED efficiency pass: the act waits on for the seat's next decision in the same call (both cases alike:
        # the equalities above are the hidden-window guard); the wait after it then reads the same decision unchanged
        self.assertIn("WAITED (this act waited through the opponent's play", w)
        self.assertIn("DECISION #2 action_select_unit", w)
        self.assertNotIn("STATUS: waiting", w)
        self.assertIn("DECISION #2 action_select_unit", wn)

    def test_the_enemy_activation_goes_on(self):
        (w, wn, wa), (n, nn, na) = self._pair(False)
        self.assertEqual((w, wn, wa), (n, nn, na))
        self.assertIn("STATUS: waiting", w)

    def test_the_bot_opponent_is_unchanged(self):
        # one seat (the Normal bot (key `hard`) opponent): no hidden window to wait through, the next decision is shown at once
        sel = prompt(2, "action_select_unit", [{"code": "1", "label": "activate M2 (Knight)", "kind": "activate"}])
        ad = Fake([ret_offer(1), sel])
        ad.view_data = view(units=units(active=None, more_mine=("M2",)))
        c = Core(ad)
        c.wait_for_turn(1)
        self.assertIn("DECISION #2 action_select_unit", c.act(["retaliate"]))


class TestSwiftOrdersInRetaliationWindows(unittest.TestCase):
    """Item 3: an attack window raised by a retaliation names the retaliator (attacker_id of the trigger); the
    standing orders read the unit at stake, never the active unit."""

    def _win(self, unit="M1", mine=True, **st):
        return {
            "status": "decision",
            "id": 1,
            "type": "swift_reaction",
            "round": 3,
            "own_activation": True,
            "swift_window": {"kind": "attack", "mine": mine},
            "stakes": dict(
                {
                    "unit": unit,
                    "mine": mine,
                    "hp": 8,
                    "worth": 5,
                    "attacker": "E1",
                    "echo": 9,
                    "window": "attack_declared",
                    "attacks_note": "the attack: E1 melee (not its activation: a retaliation, free hit or granted "
                    "attack)",
                },
                **st,
            ),
            "options": [
                {"code": "1", "label": "cast Shield of Andravos (3)", "kind": "swift", "card": "Shield of Andravos"},
                {"code": "2", "label": "decline", "kind": "decline"},
            ],
        }

    def test_vs_and_if_orders(self):
        o = Orders()
        o.set("swift shield of andravos vs any")
        self.assertEqual(o.apply(self._win())[0], "1")
        # the seat's own retaliation: the unit at stake is the enemy's; a 'vs' order never casts for it
        self.assertEqual(o.apply(self._win(unit="E1", mine=False, attacker="M1"))[0], "2")
        o2 = Orders()
        o2.set("swift shield of andravos if lethal | dmg>=5")
        self.assertEqual(o2.apply(self._win())[0], "2")  # attack_declared: no damage yet
        self.assertIsNone(o2.apply(self._win(window="hit_scored", damage=6)))
        self.assertIsNone(o2.apply(self._win(window="hit_scored", damage=8, lethal=True)))
        o3 = Orders()
        o3.set("swift shield of andravos vs seeker")
        self.assertEqual(o3.apply(self._win())[0], "2")
        self.assertEqual(o3.apply(self._win(seeker=True))[0], "1")

    def test_the_window_renders_its_attacker(self):
        out = Core(Fake([self._win()])).wait_for_turn(1)
        self.assertIn("AT STAKE: M1 hp 8, worth 5, attacker E1; the attack: E1 melee (not its activation", out)


class TestOutOfTurnGrant(unittest.TestCase):
    """Item 3: a grant of the seat's own unit during the enemy's activation (Chaotic Impulse) is a normal decision
    with its own header; answering it does not wait through the enemy's activation."""

    def test_the_grant_renders_and_answers(self):
        g = dict(
            prompt(
                1,
                "action_granted_ap_choose",
                [
                    {"code": "1", "label": "attack E1 (Raider)", "kind": "attack", "target": "E1"},
                    {"code": "2", "label": "end_granted", "kind": "end"},
                ],
            ),
            unit="M1",
            ap=1,
            own_activation=False,
        )
        c, ad = two_seat([g], {1})
        ad.view_data = view(units=units(active=None))
        out0 = c.wait_for_turn(1)
        self.assertIn("DECISION #1 action_granted_ap_choose unit M1 ap left 1", out0)
        self.assertIn("ASKED: an effect grants your unit an action worth its AP budget", out0)
        out = c.act(["attack E1"])
        self.assertEqual([a[:2] for a in ad.answers], [(1, "1")])
        self.assertIn("STATUS: waiting", out)
        self.assertNotIn("no decision of yours within", out)


class TestEnemyDeckLuaShape(unittest.TestCase):
    """Item 4: the Lua reply {seeker, standard, cards, text} or {error}, through the CLI and MCP paths."""

    def test_the_lua_shape(self):
        ad = Fake([])
        ad.query_reply["deck"] = {
            "seeker": "Auric",
            "standard": True,
            "cards": [{"card": "Barter", "n": 2, "type": "channel", "cost": 1}],
            "text": "THE ENEMY'S STANDARD DECK LIST (Auric's printed 2-card list, public; ...): 2x Barter",
        }
        out = Core(ad).state("deck enemy")
        self.assertEqual(
            out,
            "ENEMY DECK LIST (the standard Auric deck as printed, 2 cards: what it was built from, not what is left, "
            "its order or its hand): 2x Barter (channel, 1)",
        )
        ad.query_reply["deck"] = {
            "error": "no enemy deck list: this game does not record whether the enemy plays a standard Seeker deck "
            "(a custom deck's list is hidden)"
        }
        self.assertTrue(Core(ad).state("deck enemy").startswith("enemy deck: not available (no enemy deck list: "))

    def test_the_cli_prints_it(self):
        orig = cli.call
        cli.call = lambda port, fn, a, tf=None: "ENEMY DECK LIST (x)" if a == {"detail": "deck enemy"} else "?"
        raw = io.BytesIO()
        buf = io.TextIOWrapper(raw, encoding="utf-8")
        try:
            with redirect_stdout(buf):
                cli.main(["deck", "enemy"])
                buf.flush()
        finally:
            cli.call = orig
        self.assertIn("ENEMY DECK LIST (x)", raw.getvalue().decode("utf-8"))


if __name__ == "__main__":
    unittest.main()
