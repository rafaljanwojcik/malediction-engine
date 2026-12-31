"""S411: the Hard faults from the built-counter test game (2026-12-30), the connector's side.

1. A counter card's use line is never shown alone: the card's printed text stands beside it, in the COUNTER BRIEF and
   in the COUNTER CARD IN HAND reminder (the line for Nature's Wrath spoke of units "close together"; the card hits
   the units on ONE terrain piece).
2. The brief names its reader: the builder's `why` lines were written to the PLAYER about the player's own deck; the
   plan material's "its list is not known" no longer reads as a contradiction of the brief.
4. 'trigger order <ability> first' matches the trigger order row whatever character stands between the ability and
   its unit (the game's row read "Regeneration ? Bloodfrenzy Berserker [M1]": the em dash was lost on the way).

    python -m unittest scripts.agent_bridge.tests.test_s411_hard_faults
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import core as C  # noqa: E402
from core import Orders  # noqa: E402
from test_core import prompt  # noqa: E402
from test_game_plan import plan_core  # noqa: E402
from test_s409_counter import USES, Env, setup_deck  # noqa: E402

# the game's own use line for Nature's Wrath (the builder's answer in the 2026-12-30 test game)
NW_LINE = (
    "Cast it when two or more of their Knights or Priests stand close together: the splash goes past their absorbs."
)


def counter_switch(**over) -> dict:
    return C.resolve_style("mstats", "griza", setup_deck(**over))[1]


class TestCardTextBesideTheNote(Env):
    def test_the_brief_quotes_each_added_cards_text_before_its_note(self):
        text = "\n".join(C.counter_brief_lines(counter_switch()["deck"]))
        for card, note in USES.items():
            printed = C.card_text_of(card)
            line = next(ln for ln in text.split("\n") if ln.startswith(f"  - {card} (+"))
            # a spell's printed text; a unit with no text of its own (Tragedy of the Wronged): its type and skills
            want = f'CARD TEXT: "{printed}"' if printed else "CARD: unit, cost 7, skills Draining Presence, Phasing"
            self.assertIn(want, line)
            self.assertIn(f"BUILDER'S NOTE: {note}", line)
            self.assertLess(line.index("CARD"), line.index("BUILDER'S NOTE"), line)
        self.assertIn("the card text rules", text)

    def test_natures_wrath_shows_its_terrain_condition_beside_the_games_line(self):
        cards = dict(counter_switch()["deck"]["cards"])
        one = next(c for c, n in cards.items() if n >= 2 and c not in USES)
        cards[one] -= 1
        cards["Nature's Wrath"] = 1
        sw = counter_switch(cards=cards, uses=dict(USES, **{"Nature's Wrath": NW_LINE}))
        self.assertIn("Nature's Wrath", sw["deck"]["counter"]["uses"], "fixture: the line is kept")
        text = "\n".join(C.counter_brief_lines(sw["deck"]))
        line = next(ln for ln in text.split("\n") if ln.startswith("  - Nature's Wrath (+"))
        self.assertIn("Deal 2 damage to all units on that terrain piece.", line)
        self.assertIn(NW_LINE[:40], line)

    def test_the_hand_reminder_carries_the_card_text(self):
        import copy

        from test_game_plan import setup_case

        c = plan_core()
        c.trail = lambda *a: None
        c.set_style(counter_switch())
        d, v, _ = setup_case()
        v = copy.deepcopy(v)
        v["phase"] = "deploy"
        v["me"]["hand"] = [{"card": "Echo of Sarstan", "type": "swift", "cost": 3, "text": ""}]
        d = dict(d, id=3, type="deploy_order")
        lines = [ln for ln in c._counter_lines(d, v) if ln.startswith(C.COUNTER_HAND)]
        self.assertEqual(1, len(lines), lines)
        line = lines[0]
        self.assertIn(f'CARD TEXT: "{C.card_text_of("Echo of Sarstan")}"', line)
        self.assertIn(USES["Echo of Sarstan"], line)
        self.assertLess(line.index("CARD TEXT"), line.index(USES["Echo of Sarstan"]))

    def test_a_long_text_is_cut_but_never_left_out(self):
        long = max(USES, key=lambda k: len(C.card_text_of(k)))
        t = C.counter_card_text(long)
        self.assertTrue(t.startswith('CARD TEXT: "'))
        self.assertLessEqual(len(t), C.COUNTER_TEXT_MAX + len('CARD TEXT: ""'))


class TestTheReader(Env):
    def test_the_why_lines_are_labelled_as_the_players(self):
        text = "\n".join(
            C.counter_brief_lines(counter_switch(why=["Your four absorbs fold to splash damage."])["deck"])
        )
        line = next(ln for ln in text.split("\n") if "Your four absorbs" in ln)
        self.assertIn("What the builder told the PLAYER about the player's own deck", line)
        self.assertIn("mean your opponent", line)
        self.assertNotIn("What it aims at in this player's deck", text)

    def test_the_hidden_list_sentence_points_at_the_brief(self):
        hidden = {
            "piles": True,
            "cards": [],
            "standard": False,
            "seeker": "Polinore, Champion of the Jinx",
            "discard": [],
            "banished": [],
            "on_table": [],
            "reuse": [],
            "text": "THE ENEMY'S DECK: its deck list is unknown (an imported deck); its public zones only",
        }
        import os

        os.environ["AGENT_BRIDGE_GAME_PLAN"] = "1"
        c = plan_core(deck_enemy=hidden)
        c.trail = lambda *a: None
        c.set_style(counter_switch())
        c.wait_for_turn(1.0)
        enemy = c._plan_material("enemy")
        line = next(ln for ln in enemy.split("\n") if ln.startswith("THE ENEMY'S DECK"))
        self.assertIn("its list is not known", line, "the list itself stays hidden")
        self.assertIn("not shown to you", line)
        self.assertIn(f"your {C.COUNTER_HEAD}", line)
        self.assertIn("the deck the player showed there", line)
        # without a counter the sentence is today's
        c2 = plan_core(deck_enemy=hidden)
        c2.trail = lambda *a: None
        c2.set_style(C.resolve_style("mstats", "griza", None)[1])
        c2.wait_for_turn(1.0)
        line2 = next(ln for ln in c2._plan_material("enemy").split("\n") if ln.startswith("THE ENEMY'S DECK"))
        self.assertNotIn(C.COUNTER_HEAD, line2)


class TestTriggerOrderMatch(unittest.TestCase):
    # the game's row, verbatim (agent trail, R5 DECISION #64)
    GAME_ROWS = [
        {"code": "1", "label": "resolve next: Relentless Surge"},
        {"code": "2", "label": "resolve next: Regeneration ? Bloodfrenzy Berserker [M1]"},
    ]

    def test_the_games_row_is_answered_by_the_order(self):
        o = Orders()
        o.set("trigger order Regeneration first")
        got = o.apply(prompt(64, "concurrent_trigger_order", [dict(r) for r in self.GAME_ROWS]))
        self.assertIsNotNone(got, "the standing order did not answer the game's row")
        self.assertEqual("2", got[0])

    def test_the_auto_rule_reads_a_lost_dash_too(self):
        # the K12 rule (every trigger but one declined by an order): its key is Orders.trigger_key's
        from core import Core
        from test_core import Fake

        c = Core(Fake([]))
        c.orders.set("legacy regeneration never")
        got = c._auto_rule(prompt(64, "concurrent_trigger_order", [dict(r) for r in self.GAME_ROWS]))
        self.assertIsNotNone(got)
        self.assertEqual("1", got[0])

    def test_every_separator_form(self):
        for sep in ("—", "-", "?", "�", "--", "–"):
            with self.subTest(sep=sep):
                key = Orders.trigger_key(f"resolve next: Regeneration {sep} Cabra Mauler [M3]")
                self.assertEqual("regeneration", key)
        self.assertEqual("relentless_surge", Orders.trigger_key("resolve next: Relentless Surge"))
        self.assertEqual("relentless_surge", Orders.trigger_key("resolve next: Relentless Surge [M3]"))
        self.assertEqual("martyrs_vexillum", Orders.trigger_key("resolve next: Martyr's Vexillum - Cabra Mauler [M3]"))


if __name__ == "__main__":
    unittest.main()
