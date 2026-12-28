"""S303 leftovers of the planeval10 fix round (the connector's Python half).

- item 2: an option's label as printed ('cast Lobotomy (6)', its price tail '[3 + 3 Disruptor (E1)]' left out) is
  accepted as a plan step (g020p2: refused "not in hand" while the bare number worked).

    python -m unittest scripts.agent_bridge.tests.test_s303_leftovers
"""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import Core  # noqa: E402
from test_core import VIEW, Fake, menu  # noqa: E402
from test_s292_fixround import core_at  # noqa: E402


def swift_window():
    return {
        "status": "decision",
        "id": 69,
        "seat": "player2",
        "type": "swift_reaction",
        "window": "enemy_activation_start",
        "activating": {"id": "E1", "can_attack": ["M4", "M2"]},
        "options": [
            {"code": "1", "label": "cast Lobotomy (6) [3 + 3 Disruptor (E1)]", "kind": "swift", "card": "Lobotomy"},
            {"code": "2", "label": "decline", "kind": "decline"},
        ],
    }


class TestItem2PrintedLabel(unittest.TestCase):
    """g020p2 #69: 'cast Lobotomy (6)' refused 'not in hand'; '1' worked."""

    def match(self, step):
        return Core(Fake([]))._match_step(step, swift_window(), True)

    def test_the_label_without_its_price_tail(self):
        self.assertEqual(("1", None, None), self.match("cast Lobotomy (6)"))

    def test_the_whole_label(self):
        self.assertEqual(("1", None, None), self.match("cast Lobotomy (6) [3 + 3 Disruptor (E1)]"))

    def test_the_card_name_alone(self):
        self.assertEqual(("1", None, None), self.match("cast Lobotomy"))

    def test_a_cast_step_with_a_price_in_brackets_at_an_action_menu(self):
        d = {
            "status": "decision",
            "id": 5,
            "seat": "player1",
            "type": "action_choose_action",
            "unit": "M1",
            "options": [
                {"code": "4", "label": "cast Warana (2) [2 + 0]", "kind": "spell", "card": "Warana"},
                {"code": "5", "label": "end", "kind": "end"},
            ],
        }
        self.assertEqual("4", Core(Fake([]))._match_step("cast Warana (2)", d, True)[0])


class TestItem3ClaimRangeWithNoMove(unittest.TestCase):
    """g023p1 #60: M6 (Single Minded, attacked) was told 'one more move reaches claim range' and a plain 'end' would
    stop on it, while the menu offered no move (NOT OFFERED ... Single Minded: locked into attack)."""

    SHORT = [{"husk": "husk_5", "text": 'M6 has 2 AP; husk_5 is 4.8" away: one more move reaches claim range'}]

    def menu(self, gated=True, move=False):
        opts = [
            {"code": "1", "label": "cast Chimer Improvement", "kind": "swift", "card": "Chimer Improvement"},
            {"code": "2", "label": "end activation", "kind": "end"},
        ]
        if move:
            opts.insert(0, {"code": "3", "label": "move", "kind": "move", "x": 1.0, "z": 2.0})
        d = menu(60, unit="M6", ap=2, opts=opts)
        d["husk_short"] = self.SHORT
        if gated:
            d["gated"] = [
                {"label": "move toward husk_6", "kind": "move", "reason": "Single Minded: locked into attack"},
            ]
        return d

    def test_no_stop_and_no_line_when_the_engine_refuses_the_move(self):
        c = Core(Fake([]))
        d = self.menu()
        self.assertIsNone(c._husk_short_stop(["end"], 0, d))
        self.assertEqual([], c._husk_short_texts(d))

    def test_the_stop_stays_when_the_unit_can_move(self):
        c = Core(Fake([]))
        self.assertIn("husk_5 is 4.8", c._husk_short_stop(["end"], 0, self.menu(gated=False, move=True)))
        # a menu with no gated move keeps the stop as before (an older view, a menu whose move rows are elsewhere)
        self.assertIn("husk_5 is 4.8", c._husk_short_stop(["end"], 0, self.menu(gated=False)))


class TestItem5BangKeepsTheHuskRoute(unittest.TestCase):
    """g022p1 l112-113: 'move toward husk_6' stopped on the husks line's first move (12.89,-5.58); the same step with
    '!' then sent the one-move walk's landing (9.9,-5.8), a 28.8" way round, not the route's first move."""

    PF = {
        "x": 12.89,
        "z": -5.58,
        "moves": 2,
        "exposure": {"text": "EXPOSURE M5 at (12.9,-5.6): E6, E3 2 attacks, kills 1%"},
        "stops": [{"kind": "exposure", "text": "EXPOSURE M5 at (12.9,-5.6): next round kill 99%"}],
    }

    def test_the_bang_resend_goes_to_the_routes_first_move(self):
        tw = {"x": 9.9, "z": -5.8, "moved": 6.0, "plan_first": dict(self.PF)}
        c, ad = core_at(menu(1), more=[menu(2), menu(3)], toward=tw, check_move={"valid": True})
        out = c.act(["move toward husk_6"])
        self.assertEqual([], ad.answers, out)
        out = c.act(["move toward husk_6!"])
        self.assertEqual({"action": "move", "destination": [12.89, 1.1, -5.58]}, ad.answers[0][2], out)

    def test_a_bang_first_time_goes_to_the_routes_first_move_too(self):
        tw = {"x": 9.9, "z": -5.8, "moved": 6.0, "plan_first": dict(self.PF)}
        c, ad = core_at(menu(1), more=[menu(2)], toward=tw, check_move={"valid": True})
        out = c.act(["move toward husk_6!"])
        self.assertEqual({"action": "move", "destination": [12.89, 1.1, -5.58]}, ad.answers[0][2], out)


LOSS = "YOUR 46 IS NOT SAFE: M2 carries a relic; its defeat costs you 10 (46 -> 36, below 40); the enemy has 12"


def race_view(**me):
    v = json.loads(json.dumps(VIEW))
    v["race"] = {"me": dict({"mastery": 46}, **me), "opp": {"mastery": 12}}
    return v


class TestItem6OwnLossQuiet(unittest.TestCase):
    """g007p2: "!!! YOUR 46 IS NOT SAFE" with no enemy able to attack the carrier. The Lua side (S301) sends that case
    as `own_loss_quiet` (no "!!!"); the line is printed as the plain fact, never with the alarm."""

    def test_the_quiet_key_prints_without_the_alarm(self):
        L = Core(Fake([]))._view_lines(race_view(own_loss_quiet={"quiet": True, "text": LOSS}))
        self.assertEqual(LOSS, L.get("own_loss"))

    def test_a_quiet_flag_on_the_plain_key_drops_the_alarm(self):
        L = Core(Fake([]))._view_lines(race_view(own_loss={"quiet": True, "text": "!!! " + LOSS}))
        self.assertEqual(LOSS, L.get("own_loss"))

    def test_the_alarm_stays_when_an_enemy_can_attack(self):
        L = Core(Fake([]))._view_lines(race_view(own_loss={"text": "!!! " + LOSS}))
        self.assertEqual("!!! " + LOSS, L.get("own_loss"))
        L = Core(Fake([]))._view_lines(race_view(own_loss={"text": LOSS}))
        self.assertEqual("!!! " + LOSS, L.get("own_loss"))


class TestItem7ThunderstepsReleasedLine(unittest.TestCase):
    """Triage item 6: DECKS.md (decks.py's output) gave 15 and the push as if for a graze too. Card text: "- If it
    scores a graze, it becomes a hit instead. - If it scores a hit, it becomes a critical hit instead. You may push
    the defender up to X inches" (the push in the second bullet: ruling R3.1)."""

    def test_the_released_guide_gives_both_cases(self):
        from test_s300_fix_round import TD_OLD, section, td_order

        for f in ("DECKS.md", "DECKS_TUNED.md"):
            s = section(HERE / f, "thundersteps")
            self.assertNotIn(TD_OLD, s, f)
            line = next(x for x in s.splitlines() if "Thunderous Devastation (4) before the charge" in x)
            td_order(self, line, f)


class TestItem8StaleExposureNamingADeadEnemy(unittest.TestCase):
    """Triage 10f (g016p1): at the active unit's menu another unit's changed EXPOSURE line is held ("changed too: M2");
    when the line the seat last saw names an enemy that is no longer on the board, it is reprinted at once."""

    def views(self, e2_alive_after):
        from test_eff import board

        v1 = board("a1", "rest of this round: E2 melee x2, E1 ranged x1")
        v1["units"].append({"id": "E2", "card": "Striga", "mine": False, "hp": 4, "max_hp": 12, "x": 6, "z": 6})
        v2 = board("b1", "rest of this round: E1 ranged x1")
        if e2_alive_after:
            v2["units"].append({"id": "E2", "card": "Striga", "mine": False, "hp": 4, "max_hp": 12, "x": 9, "z": 9})
        return v1, v2

    def reply(self, e2_alive_after):
        from test_eff import Script, unit_choice

        v1, v2 = self.views(e2_alive_after)
        c = Core(Script([unit_choice(1, ("M1", "M2")), menu(2)], {1: v1, 2: v2}))
        c.wait_for_turn(1)
        return c.act(["activate M1"])

    def test_a_line_naming_a_dead_enemy_is_reprinted(self):
        out = self.reply(False)
        self.assertIn("M2: rest of this round: E1 ranged x1", out)
        self.assertNotIn("changed too: M2", out)

    def test_a_line_whose_enemies_all_stand_is_still_held(self):
        out = self.reply(True)
        self.assertIn("changed too: M2", out)
        self.assertNotIn("M2: rest of this round: E1 ranged x1", out)


class TestItem11ShortChargeSaysItsLength(unittest.TestCase):
    """g021p2 R8: 'charge E6' from 1.1" away read "M8 moved to (8.8,-10)", its own point to a tenth."""

    def test_a_short_move_says_how_far(self):
        r = {"moved_to": {"unit": "M8", "x": 8.8, "z": -10, "moved": 0.1}}
        self.assertEqual('M8 moved 0.1" to (8.8,-10)', Core._said(r, None))

    def test_a_long_move_reads_as_before(self):
        r = {"moved_to": {"unit": "M8", "x": 8.8, "z": -10, "moved": 4.2}}
        self.assertEqual("M8 moved to (8.8,-10)", Core._said(r, None))
        r = {"moved_to": {"unit": "M8", "x": 8.8, "z": -10, "moved": 0, "stayed": True}}
        self.assertEqual("M8 moved to (8.8,-10)", Core._said(r, None))


if __name__ == "__main__":
    unittest.main()
