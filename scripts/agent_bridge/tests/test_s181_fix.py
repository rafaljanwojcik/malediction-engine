"""S181 fix round (REVIEW181_report.txt F1-F7, the owner's T-A .. T-G). The reviewer's repros (test_zz_rev181.py)
are ported here as R1-R5; the rest cover each caller and each new behaviour this round adds.

python -m unittest scripts/agent_bridge/tests/test_s181_fix.py
"""

from __future__ import annotations

import re
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import WINDOW_NAMES, Core, Orders  # noqa: E402
from test_core import Fake, menu, prompt  # noqa: E402

ROOT = Path(__file__).resolve().parents[3]
DEPLOY = [{"code": "1", "label": "I deploy first"}, {"code": "2", "label": "the opponent deploys first"}]
FIRST = [{"code": "1", "label": "I go first"}, {"code": "2", "label": "defer"}]
SEL = [{"code": "1", "label": "activate M3 (Knight)", "kind": "activate"}]
BUSY = "the game is busy"
END_ONLY = [{"code": "1", "label": "end activation", "kind": "end"}]


def at(dec, *more, **replies):
    ad = Fake([dec, *more])
    ad.query_reply.update(replies)
    c = Core(ad)
    c.wait_for_turn(1)
    return c, ad


class R1TypedMoveFailOpen(unittest.TestCase):
    """F1 / T-A (reviewer's R1): a typed move whose check query hits an adapter failure is SENT, as before S181 (the
    engine judges it), with or without '!'."""

    def test_forced_typed_move_is_sent_when_the_check_is_busy(self):
        for err in (BUSY, "the game is still computing this query (31 s so far: TTS is slow); ask again"):
            c, ad = at(menu(1), menu(2, ap=1), check_move={"error": err})
            out = c.act(["move 3,3!"])
            self.assertEqual(len(ad.answers), 1, (err, out))

    def test_plain_typed_move_is_sent_when_the_check_is_busy(self):
        c, ad = at(menu(1), menu(2, ap=1), check_move={"error": BUSY})
        out = c.act(["move 3,3"])
        self.assertEqual(len(ad.answers), 1, out)


class T_A_EveryFailOpenCaller(unittest.TestCase):
    """T-A: one test per _step_query caller that let the step go when its check failed (before S181)."""

    def test_shift(self):
        c, ad = at(menu(1), menu(2, ap=0), check_move={"error": "the query failed"})
        out = c.act(["shift 3,3"])
        self.assertEqual(len(ad.answers), 1, out)

    def test_the_toward_points_own_move_check(self):
        # the toward query answers; the move check of its point fails: sent (_hazard_check after 'move toward')
        tw = {"x": 2.0, "z": 3.0, "moved": 2.0, "hazard": 3}
        c, ad = at(menu(1), menu(2, ap=1), toward=tw, check_move={"error": BUSY})
        out = c.act(["move toward husk_1"])
        self.assertIn("check_move", [q[0] for q in ad.queries])
        self.assertEqual(len(ad.answers), 1, out)

    def test_granted_destination(self):
        d = prompt(1, "action_granted_move", [{"code": "1", "label": "decline", "kind": "decline"}])
        d["unit"] = "M1"
        c, ad = at(d, menu(2), check_move={"error": BUSY})
        out = c.act(["at 3,3"])
        self.assertEqual(ad.answers[0][2], {"destination": [3.0, 3.0]}, out)

    def test_typed_deploy_point(self):
        d = prompt(1, "deploy_place", [{"code": "1", "label": "place", "kind": "place", "x": 1.0, "z": 1.0}])
        c, ad = at(d, menu(2), check_place={"error": BUSY})
        out = c.act(["place 4,4"])
        self.assertEqual(len(ad.answers), 1, out)

    def test_the_dash_leg_of_move_to_reach(self):
        rp = {"x": 4.0, "z": 4.0, "dash": {"x": 2.0, "z": 2.0}}
        c, ad = at(menu(1), menu(2), menu(3), reach_point=rp, check_move={"error": BUSY})
        out = c.act(["move to reach E1"])
        self.assertGreaterEqual(len(ad.answers), 1, out)
        self.assertNotIn("could not work this step out", out)


class T_A_StrictCallers(unittest.TestCase):
    """T-A: the two sites that printed "no legal move: <adapter failure>" and sent nothing keep the new sentence."""

    def test_move_to_reach(self):
        c, ad = at(menu(1), reach_point={"error": BUSY})
        out = c.act(["move to reach E1"])
        self.assertEqual(ad.answers, [])
        self.assertIn(f"the bridge could not work this step out ({BUSY}); nothing was sent", out)
        self.assertNotIn("no legal move", out)

    def test_move_toward(self):
        c, ad = at(menu(1), toward={"error": BUSY})
        out = c.act(["move toward husk_1"])
        self.assertEqual(ad.answers, [])
        self.assertIn(f"the bridge could not work this step out ({BUSY}); nothing was sent", out)


class R2PreActivateAfterASentStep(unittest.TestCase):
    """F3 / T-C (reviewer's R2)."""

    def test_pre_activate_stop_after_a_sent_step(self):
        c, ad = at(prompt(1, "action_first_activator", FIRST), prompt(2, "action_select_unit", SEL), menu(3, unit="M3"))
        out = c.act(["I go first", "activate M3", "cast Writhing Pain on E1"])
        self.assertEqual([a[0] for a in ad.answers], [1], out)
        self.assertIn("Writhing Pain is not in your hand", out)
        self.assertNotIn("nothing was sent", out)
        self.assertIn("this step was not sent: M3 not activated", out)

    def test_pre_activate_stop_at_step_one_keeps_nothing_was_sent(self):
        c, ad = at(prompt(1, "action_select_unit", SEL), menu(2, unit="M3"))
        out = c.act(["activate M3", "cast Writhing Pain on E1"])
        self.assertEqual(ad.answers, [])
        self.assertIn("nothing was sent: M3 not activated", out)


class R3MoveTowardBrackets(unittest.TestCase):
    """F4 / T-D (reviewer's R3) and every other tail the label carries as the agent reads it."""

    TOWARD = {"x": 2.0, "z": 3.0, "moved": 2.0}

    def routed(self, step):
        c, ad = at(menu(1, opts=END_ONLY), toward=self.TOWARD)
        out = c.act([step])
        tw = [kw.get("target") for op, kw in ad.queries if op == "toward"]
        return tw[:1], out

    def test_the_menu_label_with_its_hazard_tail(self):
        tw, out = self.routed('move toward E1 (Raider) (2.5" left) [crosses Hazardous 2]')
        self.assertEqual(tw, ["E1"], out)

    def test_the_options_line_as_printed(self):
        tw, out = self.routed('move toward E1 (Raider) (2.5" left) [crosses Hazardous 3]@(-8.9,6.3) [1AP]')
        self.assertEqual(tw, ["E1"], out)

    def test_a_repeated_label_tail(self):
        tw, out = self.routed("move toward E1 (Raider) (gets there) (#2 of that label)@(1,2) [1AP]")
        self.assertEqual(tw, ["E1"], out)

    def test_a_husk_label(self):
        tw, out = self.routed('move toward husk_3 (12.5" left)@(1,2) [1AP]')
        self.assertEqual(tw, ["husk_3"], out)

    def test_a_husk_with_a_name_is_refused(self):
        c, ad = at(menu(1, opts=END_ONLY), toward=self.TOWARD)
        out = c.act(["move toward husk_3 (Raider)"])
        self.assertEqual(ad.answers, [])
        self.assertIn("husk_3 is a husk, not Raider: nothing was sent", out)

    def test_wrong_name_refusal_names_the_unit_card(self):
        c, ad = at(menu(1, opts=END_ONLY), toward=self.TOWARD)
        out = c.act(["move to reach E1 (Knight) melee"])
        self.assertEqual(ad.answers, [])
        self.assertIn("E1 is Raider, not Knight: nothing was sent", out)

    def test_gets_there_bracket(self):
        tw, out = self.routed("move toward E1 (gets there)")
        self.assertEqual(tw, ["E1"], out)

    def test_an_own_unit_bracket(self):
        c, ad = at(menu(1, opts=END_ONLY), toward=self.TOWARD)
        out = c.act(["move toward M1 (Raider)"])
        self.assertEqual(ad.answers, [], out)
        self.assertIn("M1 is Knight, not Raider", out)

    def test_max_after_the_brackets(self):
        c, ad = at(menu(1, opts=END_ONLY), toward=self.TOWARD)
        c.act(["move toward E1 (Raider) max 3"])
        tw = [kw for op, kw in ad.queries if op == "toward"]
        self.assertEqual((tw[0].get("target"), tw[0].get("max")), ("E1", 3.0))


class R4DeployAlias(unittest.TestCase):
    def test_defer_bang(self):
        c, ad = at(prompt(1, "deploy_order", DEPLOY))
        c.act(["defer!"])
        self.assertEqual([a[1] for a in ad.answers], ["2"])

    def test_first_activator_unseen_after_deploy_alias(self):
        c, ad = at(prompt(1, "deploy_order", DEPLOY), prompt(2, "action_first_activator", FIRST))
        out = c.act(["I go first", "I go first"])
        self.assertEqual([a[1] for a in ad.answers][:1], ["1"], out)


class R5ResonantGuardNote(unittest.TestCase):
    def win(self, i, info, cards=("Resonant Guard",)):
        opts = [{"code": str(k + 1), "label": f"cast {c} (2)", "kind": "swift", "card": c} for k, c in enumerate(cards)]
        opts.append({"code": str(len(cards) + 1), "label": "decline", "kind": "decline"})
        d = prompt(i, "swift_reaction", opts)
        d["info"] = info
        return d

    def test_x0_window_note_says_one_window(self):
        info = "Resonant Guard here: X = 0 (no channel or swift card in your discard): it prevents nothing"
        c, ad = at(self.win(1, info), menu(2))
        self.assertIn("declined 1 Resonant Guard window by hand", c.act(["decline"]))

    def test_x10_is_not_x0(self):
        info = "Resonant Guard here: X = 10 (channel and swift cards in your discard)"
        c, ad = at(self.win(1, info), menu(2))
        self.assertNotIn("declined", c.act(["decline"]))

    def test_two_cards_one_spent(self):
        info = "Resonant Guard here: X = 0 (none): it prevents nothing. Zap here: prevents 3"
        c, ad = at(self.win(1, info, ("Resonant Guard", "Zap")), menu(2))
        self.assertNotIn("declined", c.act(["decline"]))


class T_F_DeclinePathMarksSent(unittest.TestCase):
    """F6 / T-F (mutation P7): an 'end all' that declined an optional prompt sent that answer; a later stop says
    "this step was not sent"."""

    def test_after_an_end_all_decline(self):
        nec = prompt(
            1, "necrophage", [{"code": "1", "label": "banish X"}, {"code": "2", "label": "decline", "kind": "decline"}]
        )
        sel = prompt(2, "deploy_select", [{"code": "1", "label": "done staging"}])
        c, ad = at(nec, sel)
        out = c.act(["end all", "move toward E1 (Knight)"])
        self.assertEqual([a[0] for a in ad.answers], [1], out)
        self.assertIn("E1 is Raider, not Knight: this step was not sent", out)


class T_E_RefusedAnswerAfterASentStep(unittest.TestCase):
    """T-E's grep: the mod's own refusal "...; nothing was sent" for a later step of the plan says this step."""

    def test_refused_second_answer(self):
        def ans(dec, code, value, ad):
            if dec and dec["id"] == 2:
                return {"refused": True, "reason": "no staged unit 3; nothing was sent", "events": [], "next": dec}
            return None

        ad = Fake([menu(1), menu(2, ap=1)], on_answer=ans)
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["attack E1", "end"])
        self.assertIn("REFUSED at step 2 ('end'): no staged unit 3; this step was not sent", out)

    def test_refused_first_answer_keeps_nothing_was_sent(self):
        def ans(dec, code, value, ad):
            return {"refused": True, "reason": "no staged unit 3; nothing was sent", "events": [], "next": dec}

        ad = Fake([menu(1)], on_answer=ans)
        c = Core(ad)
        c.wait_for_turn(1)
        self.assertIn("REFUSED at step 1 ('end'): no staged unit 3; nothing was sent", c.act(["end"]))


class T_G_D1EndGranted(unittest.TestCase):
    """D1: the give-up option reads "end the grant (end_granted)"; every form the agent sent before still answers it."""

    def grant(self, label):
        d = prompt(
            1,
            "action_granted_ap_choose",
            [
                {"code": "1", "label": "attack E1 (Raider)", "kind": "attack", "target": "E1"},
                {"code": "2", "label": label, "kind": "end_granted"},
            ],
        )
        d["unit"] = "M1"
        return d

    def test_forms(self):
        for label in ("end the grant (end_granted)", "end_granted"):
            for step in ("end_granted", "end the grant", "end granted", "end", "end the grant (end_granted)"):
                c, ad = at(self.grant(label), menu(2))
                out = c.act([step])
                self.assertEqual([a[1] for a in ad.answers], ["2"], (label, step, out))

    def test_asked_line(self):
        text = Core(Fake([self.grant("end the grant (end_granted)")])).wait_for_turn(1)
        self.assertIn("or 'end the grant' (end_granted) to give it up", text)

    def test_the_lua_label(self):
        src = (ROOT / "lua" / "agent_view.lua").read_text(encoding="utf-8")
        self.assertIn('"end the grant (end_granted)"', src)


class T_G_D2WindowNames(unittest.TestCase):
    """D2: one fixed table of plain window names, the same in agent_view.lua and core.py; the parser reads both."""

    def test_the_two_tables_are_one(self):
        src = (ROOT / "lua" / "agent_view.lua").read_text(encoding="utf-8")
        body = src[src.index("AB.WINDOW_NAMES = {") : src.index("}", src.index("AB.WINDOW_NAMES = {"))]
        lua = dict(re.findall(r'(\w+) = "([^"]+)"', body))
        self.assertEqual(lua, WINDOW_NAMES)
        self.assertEqual(len(WINDOW_NAMES), 12)

    def test_the_parser_reads_the_plain_name_and_the_id(self):
        for info, want in (
            ("window: enemy activation start. Dreadheart's Presence here: ...", "activation"),
            ("window: enemy_activation_start", "activation"),
            ("window: before damage is dealt", "reaction"),
        ):
            d = prompt(1, "swift_reaction", [{"code": "1", "label": "decline", "kind": "decline"}])
            d["info"] = info
            self.assertEqual(Orders.trigger_kind(d), want, info)

    def test_the_decline_note_names_the_window_in_words(self):
        d = prompt(
            1,
            "swift_reaction",
            [
                {"code": "1", "label": "cast Zap (2)", "kind": "swift", "card": "Zap"},
                {"code": "2", "label": "decline", "kind": "decline"},
            ],
        )
        d["stakes"] = {"window": "hit_scored", "unit": "M1"}
        c, ad = at(d, menu(2))
        c.set_orders("swift zap never")
        out = c.wait_for_turn(1)
        self.assertNotIn("hit_scored", out)


class T_G_D6NotConfirmed(unittest.TestCase):
    """D6 (LIVE07): the lost-answer line names the agent's own step and the option it was sent as."""

    def test_the_step_as_typed(self):
        def lost(dec, code, value, ad):
            return {
                "error": f"your answer (end activation) was not confirmed by the game: decision {dec['id']} is open "
                "again; read it and answer it again",
                "not_confirmed": "end activation",
                "events": [],
                "next": dec,
            }

        ad = Fake([menu(1)], on_answer=lost)
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["end"])
        self.assertIn("your answer 'end' (sent as 'end activation') was not confirmed by the game", out)


if __name__ == "__main__":
    unittest.main()
