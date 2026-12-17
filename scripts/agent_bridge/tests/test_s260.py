"""S260: the connector's text faults seen in a recorded headless game (Sigrith v Auric, both Hard). The Lua side's
faults are in spec/s260_agent_text_faults_spec.lua.

2. "AFTER YOUR retaliation_offer ANSWER: E5 hp 13 -> 13 (unchanged)" while the retaliation hit for 5: the line was
   read while the opponent's own prompt (its Andravon's Protection) held the damage.
5. "ECHO 3 -> 2 (spent 1)" for a 2-echo Call to Arms: the plan's Pray (+1) came first and the line netted the two.
8. a move stopped for leaving a husk's 1" did not show the landing's exposure until resent with '!'.
9. the Divine Retribution prompt said "answer the damage your unit took": the legacy fires on a FULL prevention.

python -m unittest scripts.agent_bridge.tests.test_s260
"""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import Core  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402

WAIT_OPP = {"status": "waiting", "who": "opponent"}


def view(**kw):
    v = json.loads(json.dumps(VIEW))
    v.update(kw)
    return v


def with_echo(n):
    v = view()
    v["me"]["echo"] = n
    return v


def with_e1_hp(hp):
    v = view()
    for u in v["units"]:
        if u["id"] == "E1":
            u["hp"] = hp
    return v


def retaliation(i):
    d = prompt(i, "retaliation_offer", [{"code": "1", "label": "retaliate"}, {"code": "2", "label": "decline"}])
    d["stakes"] = {"unit": "E1", "mine": False, "hp": 6, "damage": 4, "lethal": False}
    return d


class TestFault2AfterLineWhileTheOpponentDecides(unittest.TestCase):
    def test_single_seat_the_unchanged_hp_is_not_called_the_outcome(self):
        def on_answer(dec, code, value, ad):
            return {"delivered": "retaliate", "events": [], "next": dict(WAIT_OPP)}

        ad = Fake([retaliation(1)], on_answer)
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["retaliate"])
        self.assertIn("AFTER YOUR retaliation_offer ANSWER: E1 hp 6 -> 6 (not settled yet", out)
        self.assertNotIn("(unchanged)", out)

    def test_two_seats_the_fold_reads_the_hp_at_the_next_decision(self):
        class FoldFake(Fake):
            answered = False

            def decision(self, timeout_s=50.0):
                if self.answered:
                    # the opponent's prompt was answered meanwhile: the retaliation's damage has landed
                    self.view_data = with_e1_hp(1)
                return super().decision(timeout_s)

        def on_answer(dec, code, value, ad):
            ad.answered = True
            return {"delivered": "retaliate", "events": [], "next": dict(WAIT_OPP)}

        ad = FoldFake([retaliation(1), menu(2)], on_answer)
        c = Core(ad, two_seat=True)
        c.seat = "player1"
        c.wait_for_turn(1)
        out = c.act(["retaliate"])
        self.assertIn(
            "AFTER YOUR retaliation_offer ANSWER: E1 hp 6 -> 1 (lost 5) (read at your next decision, after the "
            "opponent's play)",
            out,
        )
        self.assertNotIn("6 -> 6", out)

    def test_control_the_answer_settled_at_once_keeps_its_words(self):
        ad = Fake([retaliation(1), menu(2)])
        c = Core(ad)
        c.wait_for_turn(1)
        self.assertIn("E1 hp 6 -> 6 (unchanged)", c.act(["retaliate"]))


class TestFault5EchoBeforeAnOpenCast(unittest.TestCase):
    MENU = [
        {"code": "1", "label": "skill Pray", "kind": "skill", "skill": "Pray"},
        {"code": "2", "label": "cast Call to Arms", "kind": "spell", "card": "Call to Arms"},
        {"code": "3", "label": "end activation", "kind": "end"},
    ]

    def test_the_skill_and_the_cast_are_told_apart(self):
        mode = prompt(
            3,
            "action_select_spell_slot_mode",
            [{"code": "1", "label": "Equip it to an ally, free"}, {"code": "2", "label": "Add it to your hand"}],
        )
        tgt = prompt(4, "action_select_spell_target", [{"code": "1", "label": "target M1 (Knight)", "target": "M1"}])
        draw = prompt(5, "hammerhafts_heritage_draw", [{"code": "1", "label": "draw"}, {"code": "2", "label": "no"}])

        def on_answer(dec, code, value, ad):
            if dec and dec.get("id") == 1:
                ad.view_data = with_echo(4)  # Pray: +1
            if dec and dec.get("id") == 4:
                ad.view_data = with_echo(2)  # the cast resolves: it pays 2
            return None

        ad = Fake([menu(1, opts=self.MENU), menu(2, ap=1, opts=self.MENU), mode, tgt, draw], on_answer)
        ad.view_data = with_echo(3)
        c = Core(ad)
        c.wait_for_turn(1)
        out1 = c.act(["skill Pray", "cast Call to Arms"])
        self.assertIn("ECHO 3 -> 4 (gained 1 by the steps before the cast; the cast pays when it resolves)", out1)
        out2 = c.act(["1"])
        self.assertNotIn("ECHO", out2)
        out3 = c.act(["target M1"])
        self.assertIn("ECHO 4 -> 2 (spent 2)", out3)
        self.assertNotIn("3 -> 2", out3)


class TestFault8HuskStopCarriesTheLandingFacts(unittest.TestCase):
    WARN = 'M1 leaves husk_6\'s 1" (0.5" -> 2.3"): it no longer denies or claims it from there'
    EXPO = {"text": "EXPOSURE M1 at (1,2): rest of this round: E1 melee x1 = 1 attack, mean 3.0 dmg on hp 10"}

    def core_at(self, **replies):
        ad = Fake([menu(1), menu(99)])
        ad.query_reply.update(replies)
        c = Core(ad)
        c.wait_for_turn(1)
        return c, ad

    def test_a_typed_move_stop_shows_the_exposure_there(self):
        c, ad = self.core_at(check_move={"valid": True, "warning": self.WARN, "exposure": self.EXPO, "exposed": ["E1"]})
        out = c.act(["move 1,2"])
        self.assertIn("STOPPED at step 1", out)
        self.assertIn("leaves husk_6's 1\"", out)
        self.assertIn("AT THE LANDING: exposed there to: E1; M1 at (1,2): rest of this round: E1 melee x1", out)
        self.assertEqual(ad.answers, [])

    def test_a_move_toward_stop_shows_it_too(self):
        c, ad = self.core_at(toward={"x": 1.0, "z": 2.0, "moved": 4.0, "warning": self.WARN, "exposure": self.EXPO})
        out = c.act(["move toward E1"])
        self.assertIn("leaves husk_6's 1\"", out)
        self.assertIn("AT THE LANDING: M1 at (1,2): rest of this round", out)
        self.assertEqual(ad.answers, [])

    def test_control_no_landing_facts_no_tail(self):
        c, _ = self.core_at(check_move={"valid": True, "warning": self.WARN})
        self.assertNotIn("AT THE LANDING", c.act(["move 1,2"]))


class TestFault9DivineRetributionWords(unittest.TestCase):
    def test_the_prompt_says_the_damage_was_fully_prevented(self):
        c = Core(Fake([]))
        d = prompt(1, "divine_retribution", [{"code": "1", "label": "retribution"}, {"code": "2", "label": "decline"}])
        text = c._decision_text(d)
        self.assertIn(
            "you fully prevented the damage an enemy attack would have dealt to your unit (it took none)", text
        )
        self.assertNotIn("the damage your unit took", text)


if __name__ == "__main__":
    unittest.main()
